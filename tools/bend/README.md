# Bend 2 for CrabCraft

Use [Bend 2](https://github.com/bendlang/bend) on a ComputerCraft computer
or a development machine. Compile supported programs into [CrabCraft
reactors](../../docs/WIRE.md) and distribute batches across workers. You
can also check source files and verify proofs with the BendTT kernel.

## Start in ComputerCraft

For a compact offline client, enable HTTP for installation and run these
commands from `/` in the CraftOS shell. The example prints `22`.

```text
wget run https://github.com/r33drichards/crabcraft/releases/download/v0.6.0/install.lua
bend-cli run kernel.bend --args single.json
```

For local modules, the full Base library, pure evaluation, source emission
and proof verification, choose the **full** client during installation.

```text
wget run https://github.com/r33drichards/crabcraft/releases/download/v0.6.0/install.lua full
bend-cli verdict proof.bend
bend-cli eval greet.bend
```

The full client downloads the compressed compiler into memory on each
fresh launch. For offline use, choose `full --disk` or `full --local`.
Startup can take minutes and CraftOS-PC can need roughly 2 GB of host RAM.
See the [installation choices](docs/computercraft.md#install),
[full commands](docs/computercraft.md#full-compiler-commands) and
[worker setup](docs/computercraft.md#run-the-same-source-on-workers).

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

## Check a file and verify a proof on the host

```sh
node bin/bend-crabcraft.mjs check examples/proof.bend
```

`check` loads Base and local imports as requested, checks types and rejects
unfinished definitions and dependencies on unsafe or user-provided foreign
code. It runs neither the program nor the proof kernel. Hub downloads are
disabled. A `PROOF.bend` beside a `LAWS.bend` must import those laws.

For an independent verdict, build the [native BendTT executable](bridge/kernel/README.md#build)
from the same Bend checkout with Lean 4.34.0, then point `BENDTT` at that
trusted executable. The command below uses the build guide's output path.

```sh
export BENDTT="$PWD/build/native-bendtt/bendtt"
node bin/bend-crabcraft.mjs verdict examples/proof.bend
```

Only a complete elaboration and a successful kernel check produce
`ALL PROOFS CHECK`. A missing kernel or an unsupported definition fails
the command. The host CLI does not fetch or build a kernel automatically.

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

The reactor backend supports a [subset of Bend 2](https://github.com/r33drichards/bend-wasm/blob/b168add041cd86f3f6e5c5cdd59265ebc138f4ae/docs/language.md)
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
- [Compiler and installer tests](docs/computercraft.md#reproduce) cover the
  compact and full profiles. The [image build](docs/computercraft.md#build-the-compiler-image)
  also requires QuickJS, Emscripten and Lean.
- Set `BENDTT` as above to include native kernel comparisons. See the
  [Wasm kernel tests](bridge/kernel/README.md#build) for negative proof cases.
