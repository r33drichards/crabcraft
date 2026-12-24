#!/usr/bin/env python3
"""Assemble immutable CrabCraft assets from the host bundles and a Bend build."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import zlib

ROOT = Path(__file__).resolve().parents[1]
ENGINE_SHA256 = "f2fc5f3d06502bfef1d91d86e01ada3e429d9845901bd1f34650940c6971ef61"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bridge", type=Path, help="output of tools/bend/bridge/build.sh")
    parser.add_argument("out", type=Path, help="new release staging directory")
    parser.add_argument("--wasmcraft", type=Path, default=os.environ.get("WASMCRAFT_ROOT"),
                        help="pinned WasmCraft checkout (defaults to WASMCRAFT_ROOT)")
    args = parser.parse_args()
    if not args.wasmcraft:
        parser.error("set WASMCRAFT_ROOT or pass --wasmcraft")
    version = "v" + (ROOT / "VERSION").read_text().strip()
    if not re.fullmatch(r"v\d+\.\d+\.\d+", version):
        raise ValueError("VERSION must contain a numeric release version")

    assets = {}

    def add(path, name=None):
        name = name or path.name
        if name in assets:
            raise ValueError("duplicate asset " + name)
        assets[name] = path.read_bytes()

    for name in ("gateway", "worker", "crb", "crblib", "cardlib"):
        add(ROOT / "dist" / (name + ".lua"))
    for name in ("gateway.lua", "worker.lua"):
        if f'local CRAB_VERSION = "{version[1:]}"'.encode() not in assets[name]:
            raise ValueError("regenerate dist with python3 tools/amalgamate.py")
    for directory, pattern in [("demo", "*.lua"), ("manifests", "*.yml"),
                               ("modules", "*.wasm"), ("wit", "*.json")]:
        for path in sorted((ROOT / directory).glob(pattern)):
            if directory == "wit" and path.name == "hello.json":
                continue  # fixture only, use the generated guest schema below
            add(path)
    for name in ("hello", "hello-go", "auth"):
        add(ROOT / "guest" / name / "gen/schema.json", name + ".json")
    add(ROOT / "TUTORIAL.md")
    # This legacy guest only exists in out/. Preserve its public download URL.
    add(ROOT / "out/hello-js.wasm")

    add(args.wasmcraft / "dist/wasmcraft.lua")
    if hashlib.sha256(assets["wasmcraft.lua"]).hexdigest() != ENGINE_SHA256:
        raise ValueError("expected WasmCraft bebb0f7c2d13ed9ed2f14bd0efd3484180d5aad9")
    names = ("compiler.wasm", "compiler.deflate", "bend-full.wasm", "bend-full.deflate",
             "bendtt.wasm", "bendtt.lua", "bend-files.lua", "proof.bend", "greet.bend", "bend.lua", "bend-cli.lua", "bend-worker.lua",
             "bendnet.lua", "cluster.lua", "inflate.lua", "kernel.bend", "single.json", "batch.json")
    for name in names:
        add(args.bridge / name)
    for name in ("NOTICE", "LICENSE-Bend", "LICENSE-QuickJS", "LICENSE-Emscripten",
                 "LICENSE-compiler-rt", "LICENSE-musl", "LICENSE-Lean", "LICENSES-Lean"):
        add(args.bridge / (name + ".txt"))
    for name in ("compiler", "bend-full"):
        if zlib.decompress(assets[name + ".deflate"], -15) != assets[name + ".wasm"]:
            raise ValueError("compressed compiler does not match " + name + ".wasm")

    full = assets["bend-full.deflate"]
    stream = (ROOT / "tools/bend/bridge/stream.lua.in").read_text()
    assets["bend-stream.lua"] = (stream.replace("@VERSION@", version)
                                 .replace("@SIZE@", str(len(full)))
                                 .replace("@ADLER@", str(zlib.adler32(full))).encode())
    files = [*names, "bend-stream.lua", "wasmcraft.lua", "crb.lua", "crblib.lua", "worker.lua", "gateway.lua"]
    manifest = "\n".join(
        f'  ["{name}"] = {{{len(assets[name])},{zlib.adler32(assets[name])}}},'
        for name in sorted(files)
    )
    template = (ROOT / "tools/bend/bridge/install.lua.in").read_text()
    assets["install.lua"] = template.replace("@VERSION@", version).replace("@ASSETS@", manifest).encode()
    assets["SHA256SUMS"] = "".join(
        f"{hashlib.sha256(data).hexdigest()}  {name}\n" for name, data in sorted(assets.items())
    ).encode()

    args.out.mkdir(parents=True)
    for name, data in assets.items():
        (args.out / name).write_bytes(data)
    print(f"Staged {len(assets)} assets for {version} in {args.out}")


if __name__ == "__main__":
    main()
