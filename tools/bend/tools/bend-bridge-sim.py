#!/usr/bin/env python3
"""Compile Bend source inside a simulated CraftOS client and benchmark CrabCraft.

Requires the CraftOS-PC setup in tools/bend/docs/crabcraft.md. Pass a built
compiler package. The default runs fork, kernel and traversal in one boot.
Run one simulator at a time.
"""
import argparse
import json
import os
from pathlib import Path
import runpy
from shutil import copyfile, copytree, ignore_patterns
from statistics import median
from tempfile import TemporaryDirectory


TOOLS = Path(__file__).resolve().parent
BENCH = runpy.run_path(str(TOOLS / "crabcraft-bench.py"))
EXAMPLES = {"fork": 64, "kernel": 4096, "traversal": 4096}
CLIENT_FILES = ["bend.lua", "bend-cli.lua", "bend-files.lua", "bendnet.lua", "cluster.lua", "crblib.lua", "wasmcraft"]
WORKER_FILES = ["worker", "bend-worker.lua", "bendnet.lua", "wasmcraft"]


def install(files):
    return f"""
math.randomseed(os.getComputerID())
periphemu.create('back','modem',NET,true)
rednet.open('back')
for _, name in ipairs({{{', '.join(json.dumps(name) for name in files)}}}) do
  fs.copy('/rom/bend-bridge/' .. name, name)
end
assert(#fs.find('*.wasm') == 0, 'unexpected preloaded Wasm binary')
"""


def simulate(package, programs, timeout, watchdog, disk, compressed):
    root = Path(os.environ.get("CRABCRAFT_ROOT", Path(__file__).resolve().parents[3])).resolve()
    home = Path.home()
    wasmcraft = Path(os.environ.get("WASMCRAFT_ROOT", home / "wasmcraft")).resolve()
    sim = runpy.run_path(str(root / "test/e2e_sim.py"))
    counts = [EXAMPLES[name] for name in programs]
    image = "compiler.deflate" if compressed else "compiler.wasm"
    nodes = [{"label": "gateway", "program": "math.randomseed(os.getComputerID())\n" +
              BENCH["GATEWAY"] + sim["gateway_prog"]}]
    for i in (1, 2):
        nodes.append({"label": f"worker{i}", "program": install(WORKER_FILES) + f"""
os.setComputerLabel('w{i}')
sleep(1)
assert(shell.run('bend-worker.lua', 'gw', '--slots', '1', '--compiler', '4'))
"""})
    files = CLIENT_FILES + [name + ".bend" for name in programs]
    if compressed:
        files.append("inflate.lua")
    config = {"programs": programs, "sizes": counts, "watchdog": watchdog,
              "image": image, "disk": disk, "files": files,
              "warmups": BENCH["WARMUPS"], "trials": BENCH["TRIALS"]}
    client = (install(files)
              + "local bench = textutils.unserializeJSON([[" + json.dumps(config) + "]])\n"
              + (TOOLS / "bend-bridge-sim.lua").read_text())
    nodes.append({"label": "client", "program": client, "collect": True})
    # Stagger modem attachment on the simulator's shared network before timing.
    for i, node in enumerate(nodes):
        node["position"] = [i * 2, 0, 0]
        node["program"] = f"sleep({i}/10)\n" + node["program"]

    # Stage files in a disposable ROM to avoid copying megabytes of base64
    # through the Lua interpreter. Only the client installs the compiler.
    # The simulation driver resolves the simulator and ROM relative to HOME.
    with TemporaryDirectory() as directory:
        tmp = Path(directory)
        (tmp / "craftos2").symlink_to(home / "craftos2", target_is_directory=True)
        rom = tmp / "craftos2-rom"
        copytree(home / "craftos2-rom", rom, ignore=ignore_patterns(".git"))
        layer = rom / "rom/bend-bridge"
        layer.mkdir()
        packaged = [image, "bend.lua", "bend-cli.lua", "bend-files.lua", "bendnet.lua", "bend-worker.lua", "cluster.lua"]
        if compressed:
            packaged.append("inflate.lua")
        for name in packaged:
            copyfile(package / name, layer / name)
        copyfile(root / "dist/crblib.lua", layer / "crblib.lua")
        copyfile(root / "dist/worker.lua", layer / "worker")
        copyfile(wasmcraft / "dist/wasmcraft.lua", layer / "wasmcraft")
        for name in programs:
            copyfile(TOOLS.parent / "examples" / (name + ".bend"), layer / (name + ".bend"))
        if list(rom.rglob("*.wasm")) != ([] if compressed else [layer / image]):
            raise ValueError("The compiler must be the only Wasm binary on the ROM")
        os.environ["HOME"] = str(tmp)
        try:
            return json.loads(sim["run_sim"]({"nodes": nodes, "timeout_ms": timeout * 1000}))
        finally:
            os.environ["HOME"] = str(home)


def report(data, programs):
    outputs = {node["label"]: node["output"].splitlines() for node in data["nodes"]}

    def read(node, prefix):
        for line in outputs[node]:
            if line.startswith(prefix):
                return json.loads(line[len(prefix):])
        raise RuntimeError(json.dumps(outputs, indent=2))

    result = read("client", "RESULT ")
    events = read("gateway", "TRACE ")
    expected_ids = {n["id"] for n in data["nodes"] if n["label"].startswith("worker")}
    if [row["name"] for row in result["programs"]] != programs:
        raise ValueError("Missing program results")
    for program in result["programs"]:
        if len(program["runs"]) != 2:
            raise ValueError("Expected one- and two-worker deployments")
        for width, row in enumerate(program["runs"], 1):
            ids = sorted(row["placements"].values())
            if (len(ids) != width or len(set(ids)) != width or not set(ids) <= expected_ids
                    or set(row["transfer"]["workerIds"]) != expected_ids):
                raise ValueError("Invalid worker placement")
            size = 2 * width * (BENCH["WARMUPS"] + BENCH["TRIALS"])
            peaks, counts = BENCH["verify"](events[:size], row["placements"], ids)
            events = events[size:]
            samples = row["samplesMs"]
            if len(samples) != BENCH["TRIALS"] or min(samples) <= 0:
                raise ValueError("Invalid timings")
            row.update(workers=width, requestsPerCall=sum(counts.values()) // BENCH["TRIALS"],
                       measuredRepliesByWorker=counts, peakInFlight=peaks,
                       medianMs=median(samples))
            row["speedup"] = round(program["runs"][0]["medianMs"] / row["medianMs"], 3)
    if events:
        raise ValueError("Unexpected extra gateway requests")
    result["timing"] = ("Client os.epoch('utc') in CraftOS-PC. One shared compiler boot. "
                        "Compilation starts after reading each source file. "
                        "Deployment includes rednet upload and placement. Warm calls time pool.process "
                        "including serialization, routing and merging. Output checks excluded.")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", type=Path)
    parser.add_argument("--program", action="append", choices=EXAMPLES, help="repeat for multiple examples")
    parser.add_argument("--timeout", type=int, default=1800, help="emulator timeout in seconds")
    parser.add_argument("--watchdog-ms", type=int, default=0,
                        help="override the CraftOS-PC watchdog in milliseconds (0 keeps default)")
    parser.add_argument("--disk", action="store_true",
                        help="install the compiler image on a CraftOS-PC disk drive mounted at /disk")
    parser.add_argument("--compressed", action="store_true",
                        help="install compiler.deflate on the client and inflate it in Lua")
    parser.add_argument("--out", type=Path, help="write JSON here instead of stdout")
    parser.add_argument("--raw", type=Path, help="save the original simulator response")
    args = parser.parse_args()
    programs = args.program or list(EXAMPLES)
    if len(set(programs)) != len(programs):
        parser.error("choose each program at most once")
    if not 1 <= args.timeout <= 86400:
        parser.error("--timeout must be between 1 and 86400 seconds")
    if not 0 <= args.watchdog_ms <= 3600000:
        parser.error("--watchdog-ms must be between 0 and 3600000")
    out = args.out.resolve() if args.out else None
    raw = args.raw.resolve() if args.raw else None
    data = simulate(args.package.resolve(), programs, args.timeout, args.watchdog_ms,
                    args.disk, args.compressed)
    if raw:
        raw.write_text(json.dumps(data, indent=2) + "\n")
    result = report(data, programs)
    text = json.dumps(result, indent=2)
    if out:
        out.write_text(text + "\n")
    else:
        print(text)


if __name__ == "__main__":
    main()
