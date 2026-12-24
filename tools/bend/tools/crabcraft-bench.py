#!/usr/bin/env python3
"""Benchmark generated traversal and fork clusters on fresh CraftOS-PC networks.

From tools/bend, use node bin/bend-crabcraft.mjs build to compile
examples/{traversal,fork}.bend into separate directories under build/crab.
See docs/crabcraft.md for the simulator setup.
Run python3 tools/crabcraft-bench.py build/crab --out bench.json
"""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import platform
import runpy
from statistics import median
import sys

WARMUPS, TRIALS = 2, 7
WIDTHS = (1, 2, 4)

# Observe gateway traffic independently of the generated client's stats.
# Keep events in RAM until a final ping, outside the measurement interval.
GATEWAY = """
do
  local send, receive = rednet.send, rednet.receive
  local trace = {}
  function rednet.send(to, msg, protocol)
    if protocol == "crabcraft" and msg.type == "invoke" then
      trace[#trace+1] = {to, msg.id, msg.name}
    end
    return send(to, msg, protocol)
  end
  function rednet.receive(...)
    local from, msg, protocol = receive(...)
    if protocol == "crabcraft" and type(msg) == "table" then
      if msg.type == "invoke-reply" then
        trace[#trace+1] = {from, msg.id, msg.ok}
      elseif msg.type == "ping" and msg.benchmark then
        emit("TRACE " .. textutils.serializeJSON(trace))
      end
    end
    return from, msg, protocol
  end
end
"""

CLIENT = """
local C = require("client").connect("gw", {attempts=8})
for i=1,20 do
  local listing = C:list()
  if listing.ok and #listing.workers == workers then break end
  assert(i < 20, "workers failed to register")
  sleep(0.5)
end
local clock = function() return os.epoch("utc") end
local start = clock()
local pool = M.connect("gw")
local setup = clock() - start
local list = C:list()
assert(list.ok and #list.workloads == workers, "incorrect replica count")
local placements = {}
for _, w in ipairs(list.workloads) do
  assert(w.state == "running" and w.worker, "replica not ready")
  placements[w.name] = w.worker
end

local x = {}
for i=1,n do
  -- Equal work per contiguous eighth of the fork batch. Vary the
  -- ordering within pairs so reassembling shards in arrival order fails.
  x[i] = name == "fork" and (11 + (i-1 + math.floor((i-1)/14)) % 2) or i
end
local inputs, timings = {x=x}, {}
for trial=1,repeats do
  local t = clock()
  local result = pool.process(inputs)
  timings[trial] = clock() - t

  if name == "traversal" then
    assert(result == 3*n*(n+3)/2, "bad reduction")
  else
    assert(#result == n, "wrong number of results")
    for i=1,n do
      assert(result[i] == 3 * 2^x[i], "bad fork result at index " .. i)
    end
  end
  local stats = pool.stats()
  assert(stats.workers == workers and stats.requests == workers and stats.waves == 1,
    "expected exactly one shard per worker")
end
assert(C:request({type="ping", benchmark=true}).ok, "gateway trace unavailable")
emit("RESULT " .. require("json").encode({setupMs=setup, timings=timings, placements=placements}))
"""


def verify(trace, placements, worker_ids):
    """Check each call for a successful round trip to every placed worker."""
    if sorted(placements.values()) != worker_ids:
        raise ValueError(f"Invalid placements: {placements}")
    width = 2 * len(worker_ids)
    if len(trace) != width * (WARMUPS + TRIALS):
        raise ValueError(f"Unexpected gateway trace length: {len(trace)}")
    peaks, counts = [], Counter()
    for i in range(0, len(trace), width):
        pending, replies, peak = {}, [], 0
        for worker, request, detail in trace[i:i + width]:
            if isinstance(detail, str):
                if placements.get(detail) != worker or request in pending:
                    raise ValueError("Misrouted or duplicate shard")
                pending[request] = worker
                peak = max(peak, len(pending))
            elif detail is True and pending.pop(request, None) == worker:
                replies.append(worker)
            else:
                raise ValueError("Missing or failed shard reply")
        if pending or sorted(replies) != worker_ids:
            raise ValueError(f"Expected one reply from each worker, got {replies}")
        if i >= WARMUPS * width:
            counts.update(replies)
        peaks.append(peak)
    return peaks[WARMUPS:], dict(sorted(counts.items()))


def run(sim, build, name, size, workers):
    folder = build / name
    binary = {name + ".wasm": (folder / (name + ".wasm")).read_bytes()}
    module = (folder / (name + "-cluster.lua")).read_text()
    client = (f"local name, n, workers, repeats = '{name}', {size}, {workers}, {WARMUPS + TRIALS}\n"
              + "local M = (function()\n" + module + "\nend)()\n" + CLIENT)
    nodes = [{"label": "gateway", "program": GATEWAY + sim["gateway_prog"]}]
    for i in range(workers):
        label = "w" + str(i + 1)
        nodes.append({"label": label, "program": sim["worker_prog"](label, binary, slots=1)})
    nodes.append({"label": "client", "program": sim["client_prog"](client), "collect": True})
    # Stagger modem attachment on the simulator's shared network before timing.
    for i, node in enumerate(nodes):
        node["position"] = [2 * i, 0, 0]
        node["program"] = f"sleep({i}/10)\nmath.randomseed(os.getComputerID())\n" + node["program"]
    data = json.loads(sim["run_sim"]({"nodes": nodes, "timeout_ms": 120000}))
    outputs = {node["label"]: node["output"].splitlines() for node in data["nodes"]}

    def read(label, prefix):
        for line in outputs[label]:
            if line.startswith(prefix):
                return json.loads(line[len(prefix):])
        raise RuntimeError(json.dumps(outputs, indent=2))

    result = read("client", "RESULT ")
    trace = read("gateway", "TRACE ")
    ids = sorted(node["id"] for node in data["nodes"] if node["label"].startswith("w"))
    peaks, counts = verify(trace, result["placements"], ids)
    timings = result.pop("timings")
    if len(timings) != WARMUPS + TRIALS or min(timings) <= 0:
        raise ValueError(f"Invalid timing samples: {timings}")
    result.update(workers=workers, requestsPerCall=sum(counts.values()) // TRIALS, wavesPerCall=1,
                  warmupMs=timings[:WARMUPS], samplesMs=timings[WARMUPS:],
                  measuredRepliesByWorker=counts, peakInFlight=peaks, medianMs=median(timings[WARMUPS:]))
    return result


def sweep(sim, build, name, size, rounds):
    # Each worker count takes the first, middle and last position once
    # per three rounds. Every run starts an independent simulator process.
    rows = []
    pooled = {width: [] for width in WIDTHS}
    for index in range(rounds):
        shift = index % len(WIDTHS)
        for workers in WIDTHS[shift:] + WIDTHS[:shift]:
            row = run(sim, build, name, size, workers)
            rows.append({"round": index + 1, **row})
            pooled[workers].extend(row["samplesMs"])
            print(f'{name}, round {index + 1}/{rounds}, {workers} worker(s): {row["medianMs"]} ms',
                  file=sys.stderr)

    baseline = median(pooled[1])
    aggregate = []
    for workers, samples in pooled.items():
        elapsed = median(samples)
        speedup = round(baseline / elapsed, 3)
        aggregate.append({"workers": workers, "measuredCalls": len(samples),
                          "medianMs": elapsed, "speedup": speedup})
        print(f"{name}, pooled, {workers} worker(s): {elapsed} ms, {speedup}x", file=sys.stderr)
    return {"aggregate": aggregate, "runs": rows}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path, help="parent of traversal/ and fork/")
    parser.add_argument("--out", type=Path, help="write JSON to this file instead of stdout")
    parser.add_argument("--rounds", type=int, default=3,
                        help="fresh networks per workload and worker count (default 3)")
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    # The simulation driver changes the working directory.
    build = args.build.resolve()
    output = args.out.resolve() if args.out else None
    root = Path(os.environ.get("CRABCRAFT_ROOT", Path(__file__).resolve().parents[3])).resolve()
    sim = runpy.run_path(str(root / "test/e2e_sim.py"))
    report = {
        "host": f"{platform.system()} {platform.machine()}",
        "environment": "CraftOS-PC, one gateway, one client, one slot per worker, new network per run",
        "rounds": args.rounds,
        "warmupsPerRun": WARMUPS,
        "measuredCallsPerRun": TRIALS,
        "timing": "Client os.epoch('utc') around pool.process including sharding, rednet and merge. "
                  "Excludes setup and verification. Every warmup and trial checked for correct results "
                  "and one successful RPC to each worker. Peak in flight counts outstanding gateway requests. "
                  "Aggregate medians pool measured calls across rounds. Speedup uses the one-worker median.",
        "workloads": {},
    }
    for name, size, description in (
        ("traversal", 4096, "Integers 1 through 4096. Sum of 3*(x+1), expected 25184256."),
        ("fork", 64, "32 pairs of depths 11 and 12. 393152 recursive calls. Each result is 3*2^depth."),
    ):
        report["workloads"][name] = {
            "inputs": size, "description": description,
            **sweep(sim, build, name, size, args.rounds),
        }
    text = json.dumps(report, indent=2)
    if output:
        output.write_text(text + "\n")
    else:
        print(text)


if __name__ == "__main__":
    main()
