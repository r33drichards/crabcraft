#!/usr/bin/env python3
"""Test wget run and both Bend CLI paths using a staged release directory.

Use the CraftOS-PC setup in tools/bend/docs/crabcraft.md. Run one simulator
at a time. Only the HTTP transport is replaced with local release assets.
"""
import argparse
import json
import os
from pathlib import Path
import runpy
from shutil import copyfile, copytree, ignore_patterns
from tempfile import TemporaryDirectory


def simulate(assets, tag, full=False, verify_kernel=False):
    script = Path(__file__).resolve()
    root = Path(os.environ.get("CRABCRAFT_ROOT", script.parents[3])).resolve()
    home = Path.home()
    sim = runpy.run_path(str(root / "test/e2e_sim.py"))
    fixture = "local verifyKernel = " + json.dumps(verify_kernel) + "\n" + script.with_suffix(".lua").read_text()
    url = f"https://github.com/r33drichards/crabcraft/releases/download/{tag}/"
    nodes = []
    # The fourth computer is the only client allowed to upload to either worker.
    for index, (label, args) in enumerate([
        ("gateway", ["gateway"]), ("worker1", ["worker", "4"]),
        ("worker2", ["worker", "4"]), ("client", ["full"] if full else []),
    ]):
        setup = f"local base = {json.dumps(url)}\nlocal args = {{{', '.join(map(json.dumps, args))}}}\n"
        nodes.append({"label": label, "position": [index * 2, 0, 0],
                      "program": setup + fixture, "collect": label == "client"})

    # The simulator locates the ROM relative to HOME. Stage downloads on
    # a temporary read-only ROM and leave all four computer disks clean.
    with TemporaryDirectory() as directory:
        tmp = Path(directory)
        (tmp / "craftos2").symlink_to(home / "craftos2", target_is_directory=True)
        rom = tmp / "craftos2-rom"
        copytree(home / "craftos2-rom", rom, ignore=ignore_patterns(".git"))
        layer = rom / "rom/release"
        layer.mkdir()
        for asset in assets.iterdir():
            if asset.is_file():
                copyfile(asset, layer / asset.name)
        os.environ["HOME"] = str(tmp)
        try:
            timeout = 1200000 if verify_kernel else 600000 if full else 180000
            return json.loads(sim["run_sim"]({"nodes": nodes, "timeout_ms": timeout}))
        finally:
            os.environ["HOME"] = str(home)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("assets", type=Path, help="packaged release assets including install.lua")
    parser.add_argument("--full", action="store_true", help="test full installation and proof checking")
    parser.add_argument("--verify-kernel", action="store_true",
                        help="also verify the larger U32 arithmetic book before execution (implies --full)")
    parser.add_argument("--tag", default="v" + (Path(__file__).resolve().parents[3] / "VERSION").read_text().strip(),
                        help="release tag embedded in install.lua")
    args = parser.parse_args()
    if not (args.assets / "install.lua").is_file():
        parser.error("install.lua missing from release directory")
    result = simulate(args.assets.resolve(), args.tag, args.full or args.verify_kernel, args.verify_kernel)
    outputs = {node["label"]: node["output"] for node in result["nodes"]}
    if "PASS: local and distributed CLI" not in outputs["client"]:
        raise SystemExit(json.dumps(outputs, indent=2))
    print(outputs["client"], end="")


if __name__ == "__main__":
    main()
