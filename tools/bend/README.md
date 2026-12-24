# Bend 2 for CrabCraft

Compile [Bend 2](https://github.com/bendlang/bend) programs into
[CrabCraft reactors](../../docs/WIRE.md). Each build includes a typed WIT
interface and a Lua client that splits batches across workers and combines
their results.

To compile directly in ComputerCraft, use the
[v0.5.0 installer](docs/computercraft.md#install). It sets up the compiler,
WasmCraft and examples in one command. You can then edit and run `.bend`
files offline or [send the resulting Wasm](docs/computercraft.md#run-the-same-source-on-workers)
to workers over rednet.

The setup below builds guests on a development machine. Workers need only
CrabCraft and WasmCraft.

## Setup

Use Git, Node 22.18+ with TypeScript stripping enabled and npm. From the
CrabCraft repository root, run `cd tools/bend`. Run all host commands in
this guide and its linked Bend guides from **`tools/bend`**.

```sh
npm ci
export BEND_ROOT="$PWD/../../../upstream-bend"
git clone https://github.com/bendlang/bend.git "$BEND_ROOT"
git -C "$BEND_ROOT" checkout 4f99f4c19e1a91fd4c3a9377363d580171d4d40c
node bin/bend-crabcraft.mjs doctor
```

Keep the Bend checkout clean. If you already have this revision, set
`BEND_ROOT` to its absolute path and skip the clone and checkout. The single
`npm ci` installs the pinned [bend-wasm](https://github.com/r33drichards/bend-wasm)
compiler library and esbuild for packaging the in-game compiler. The host
CLI also accepts `--bend-root PATH` to override `BEND_ROOT`.

## Build a guest

```sh
node bin/bend-crabcraft.mjs build examples/kernel.bend --out build/kernel
```

If you previously ran `node bin/bend-wasm.mjs build ... --target crabcraft`,
switch to `node bin/bend-crabcraft.mjs build ...` here. Omit `--target`.
The other build flags and output formats are unchanged. Existing reactors
and in-game `bend-cli` commands still work.

Choose a new output directory for each build. The [example](examples/kernel.bend)
computes `3 * x + 7`. Copy `kernel.wasm` to each eligible worker and
`kernel.yml` and `kernel.json` to a client. On a
[running cluster](../../README.md#in-game-quickstart), use the CraftOS shell
to deploy the guest and check its status.

```text
crb deploy kernel.yml
crb ls
```

Once the workload is running, `crb invoke kernel run x=5` returns `22`.
For multiple workers, use the generated `kernel-cluster.lua` with
[`crblib.lua`](../../dist/crblib.lua) instead. The
[deployment guide](docs/crabcraft.md) covers replica placement, HTTP
distribution, graph inputs, runtime limits and benchmarks.

The compiler supports a [subset of Bend 2](https://github.com/r33drichards/bend-wasm/blob/b168add041cd86f3f6e5c5cdd59265ebc138f4ae/docs/language.md)
shared with the browser backend. See the local examples for a
[recursive traversal](examples/traversal.bend), a [filter](examples/filter.bend)
and a [Bloom filter](examples/bloom.bend) with a [graph](examples/bloom.json).

## Tests

Run `npm test` with `BEND_ROOT` set. Tests that need optional tools or
artifacts report skips when prerequisites are missing. The tests and
simulators use this checkout by default. Set `CRABCRAFT_ROOT` to test
against a different CrabCraft checkout.

- [Wire, schema and cluster tests](docs/crabcraft.md#reproduce-the-tests)
  include Lua 5.4, WasmCraft and CraftOS-PC instructions.
- [Compiler tests](docs/computercraft.md#reproduce) compare in-game output
  with the host build and run both disk and compressed installations in
  CraftOS-PC.
