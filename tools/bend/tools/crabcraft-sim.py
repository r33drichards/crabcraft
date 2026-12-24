#!/usr/bin/env python3
"""Run Bend artifacts in CraftOS-PC. See tools/bend/docs/crabcraft.md."""
import argparse
import json
import os
from pathlib import Path
import runpy


CLIENT = """
local C = require("client").connect("gw", {attempts=8})
for i = 1, 12 do
  local listing = C:list()
  if listing.ok and #listing.workers == 2 then break end
  assert(i < 12, "both workers must register before deployment")
  sleep(1)
end
local function deploy(name)
  crb("deploy", name .. ".yml", "-g", "gw")
  for i = 1, 30 do
    sleep(2)
    local listing = C:list()
    assert(listing.ok, listing.err)
    for _, w in ipairs(listing.workloads) do
      if w.name == name and w.state == "running" then
        emit(name .. " running on worker " .. tostring(w.worker))
        return assert(w.worker)
      end
    end
  end
  error("placement timed out for " .. name)
end
local first = deploy("traversal")
local second = deploy("bloom")
assert(first ~= second, "expected two distinct workers")

local sum = C:workload("traversal")
assert(sum.process{x={1,2,3,4}} == 42)
emit("traversal = 42")
local bloom = C:workload("bloom")
local inputs = {keys={17,23,41,59}, queries={17,58,41,7}, widths={4,4,4,4}}
assert(table.concat(bloom.process(inputs), ",") == "1,0,1,0")
emit("bloom = 1,0,1,0")
local ok, err = pcall(bloom.process, {keys={17}, queries={17,58}, widths={4}})
assert(not ok and tostring(err):match("input lengths differ"), tostring(err))
inputs.queries = {7,41,58,17}
assert(table.concat(bloom.process(inputs), ",") == "0,1,0,1")
assert(sum.process{x={}} == 0)
emit("typed calls and recovery after unequal input lengths passed")
-- Release the two slots for a single distributed workload.
assert(C:remove("traversal").ok and C:remove("bloom").ok)
for i = 1, 30 do
  local workers = C:list().workers
  if #workers == 2 and workers[1].free == 1 and workers[2].free == 1 then break end
  assert(i < 30, "workers did not drain")
  sleep(0.5)
end
assert(shell.run("distributed.lua"), "distributed client failed")
assert(fs.exists("distributed.ok"), "client did not complete")
assert(#C:list().workloads == 0, "replicas not removed")
emit("PASS: two workers, cross-shard Bloom queries, replica cleanup")
"""


# Run inside a regular shell environment with only the released crblib and
# generated module on disk. Each hit references a key from the other half.
DISTRIBUTED = """
local pool = require("bloom-cluster").connect("gw")
local hits = pool.process{keys={17,23,41,59}, queries={41,7,17,58}, widths={4,4,4,4}}
assert(table.concat(hits, ",") == "1,0,1,0")
assert(pool.stats().workers == 2)
pool.remove()
fs.open("distributed.ok", "w").close()
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path, help="directory containing traversal/ and bloom/")
    build = parser.parse_args().build.resolve()
    root = Path(os.environ.get("CRABCRAFT_ROOT", Path(__file__).resolve().parents[3])).resolve()
    # The simulation driver resolves its fixtures relative to the checkout.
    sim = runpy.run_path(str(root / "test/e2e_sim.py"))
    files = {
        "distributed.lua": DISTRIBUTED,
        "crblib.lua": (root / "dist/crblib.lua").read_text(),
        "bloom-cluster.lua": (build / "bloom/bloom-cluster.lua").read_text(),
    }
    bins = {}
    for name in ("traversal", "bloom"):
        for ext in ("json", "yml"):
            path = build / name / f"{name}.{ext}"
            files[path.name] = path.read_text()
        bins[name + ".wasm"] = (build / name / (name + ".wasm")).read_bytes()

    cli = (root / "host/crb.lua").read_text()
    client = sim["write_files_lua"](files, {}) + "\nlocal function crb(...)\n" + cli + "\nend\n" + CLIENT
    spec = {
        "timeout_ms": 150000,
        "nodes": [
            {"label": "gateway", "position": [0, 0, 0], "program": sim["gateway_prog"]},
            {"label": "worker1", "position": [2, 0, 0], "program": sim["worker_prog"]("w1", bins, slots=1)},
            {"label": "worker2", "position": [4, 0, 0], "program": sim["worker_prog"]("w2", bins, slots=1)},
            {"label": "client", "position": [6, 0, 0], "program": sim["client_prog"](client), "collect": True},
        ],
    }
    # Stagger modem attachment and seed independent message ID streams.
    # Rednet deduplicates by random message ID across all senders.
    for i, node in enumerate(spec["nodes"]):
        node["program"] = f"sleep({i}/10)\nmath.randomseed(os.getComputerID())\n" + node["program"]
    result = json.loads(sim["run_sim"](spec))
    outputs = {node["label"]: node["output"] for node in result["nodes"]}
    if "PASS: two workers" not in outputs.get("client", ""):
        raise SystemExit(json.dumps(result, indent=2))
    print(outputs["client"])


if __name__ == "__main__":
    main()
