# Compile Bend on a ComputerCraft computer

Use the **compact client** to build and run CrabCraft reactors, including
batches spread across workers. Choose the **full client** for local modules,
the complete pinned Base library, pure evaluation, source generation and
BendTT verification. Both clients use the same reactor backend.

## Install

Enable HTTP for installation and run one installer command from `/` in
the CraftOS shell. For the default compact client, run

```text
wget run https://github.com/r33drichards/crabcraft/releases/download/v0.6.0/install.lua
```

To try the full compiler on a computer with limited disk space, run

```text
wget run https://github.com/r33drichards/crabcraft/releases/download/v0.6.0/install.lua full
```

Choose the ending of the installer command according to your storage and
network. For example, replace `full` with `full --disk` for an offline
full client with a mounted drive.

| Installer arguments | Where the compiler lives | HTTP after installation |
| --- | --- | --- |
| None or `client` | Compressed `/compiler.deflate` on the computer | Offline |
| `client --disk` | Uncompressed `/disk/compiler.wasm` on a writable disk with about 2 MB free | Offline |
| `full` | `bend-stream.lua` fetches `bend-full.deflate` into RAM each time the compiler loads in a fresh process | Required |
| `full --disk` | `/disk/bend-full.deflate` on a writable disk with about 5 MB free | Offline |
| `full --local` | `/bend-full.deflate` on the computer with about 6 MB free for the installation | Offline |

The full client stores the proof kernel on the computer in all three modes.
Allow room on the computer for the runtime, scripts, examples and your own
files even when using a disk. Check `fs.getFreeSpace("/")` and
`fs.getFreeSpace("/disk")` in the Lua prompt. Server quotas vary.

The online loader checks the pinned release download's size and checksum
before decompression. Source files stay on the client. Each CraftOS CLI
launch starts a fresh process. [Reuse a compiler in Lua](#reuse-a-compiled-program-in-lua)
to share the loaded image across calls.

**Plan for startup and memory use.** In a CraftOS-PC test with release
downloads staged locally, `verdict proof.bend` took 59 seconds including
startup. Verifying and running the U32 arithmetic example took another
322 seconds with the compiler already loaded. A short program can depend
on a large arithmetic library. The full image expands in RAM and the
Lua runtime can use hundreds of megabytes of host memory. Server
performance, memory limits and watchdog behavior vary.

The installer prints the client ID and example commands. Rerunning it
preserves edited examples, reuses identical files and leaves `startup.lua`
untouched. If it reports a conflicting managed file or compiler image,
back it up and move it out of the search path before changing profiles or
versions. Without HTTP, use [manual installation](#manual-installation).

## Compile and run

Both profiles include [kernel.bend](../examples/kernel.bend), `single.json`
and `batch.json`. The example computes `3*x + 7`. Run these from `/`.

```text
bend-cli run kernel.bend --args single.json
bend-cli run kernel.bend --method process --args batch.json
bend-cli build kernel.bend --out compiled
```

The first command prints `22` for `{"x":5}`. The second prints
`[10,13,16,19,22]` for `{"x":[1,2,3,4,5]}`. The third writes
`kernel.wasm`, `kernel.wit`, `kernel.json` and `kernel.yml` to a **new**
directory. These are [standard CrabCraft files](crabcraft.md#build-and-deploy).
Edit the source and run the command again to compile your changes.

The default entry is `kernel`. For a closed program such as
[answer.bend](../examples/answer.bend), use `bend-cli run answer.bend --entry main`.
Use `--name my-app` to override the lower-case kebab-case filename stem.
The default method is scalar `run` when available and vector `process`
otherwise. Scalar parameters are named `x`, `y`, `z`, `w` in order.
For a graph, supply a JSON plan with `--graph` and use the parameter names
in the emitted WIT. Pass JSON arguments by filename.

## Full compiler commands

The full installer also provides [proof.bend](../examples/proof.bend) and
[greet.bend](../examples/greet.bend). Try the following in CraftOS.

```text
bend-cli check proof.bend
bend-cli verdict proof.bend
bend-cli eval greet.bend
bend-cli emit kernel.bend --out kernel.mjs
bend-cli run kernel.bend --args single.json --verdict
```

| Command | Result |
| --- | --- |
| `check` | Type-checks the source and its imports. Rejects holes, unfilled laws and dependencies on unsafe or user-supplied foreign definitions. Runs no kernel. |
| `verdict` | Requires complete BendTT elaboration and checks it in the separate [Lean-generated Wasm kernel](../bridge/kernel/README.md). Only success prints `ALL PROOFS CHECK`. |
| `eval` | Normalizes a pure `main` definition. The greeting example prints `"Hello, ComputerCraft!"`. |
| `call` | Calls a pure compiled export in QuickJS. The default entry is `main`. Arguments are positional and the result must be representable in JSON. |
| `emit` | Writes a new file. Choose `.c`, `.js`, `.mjs` or `.bendtt` by the output extension. |

For example, save `[5]` as `args.json` and run
`bend-cli call kernel.bend --entry kernel --args args.json` to print `22`.
This command takes a JSON array. The reactor commands use the named
argument objects shown in [Compile and run](#compile-and-run).

You can also write `bend-cli proof.bend --check-only`,
`bend-cli proof.bend --verdict`, `bend-cli greet.bend` or
`bend-cli kernel.bend -o kernel.mjs`. Choose a fresh output path for each
emission.

### Require verification before a build or run

Add `--verdict` to `run`, `build`, `eval`, `call` or `emit`. The CLI
checks the source and its imported definitions before executing the
requested action. A failed check, unsupported definition, missing kernel
or resource error stops that action. Use `--kernel PATH` with a verdict
to select a trusted kernel explicitly. Otherwise the loader tries
`bendtt.wasm` and then `/disk/bendtt.wasm`.

An ordinary `emit` to `.bendtt` can report definitions outside the kernel's
scope and write a partial book. Use `verdict` for a source-level proof.
That verdict covers the elaborated Bend declarations. Graph JSON, generated
machine code, worker scheduling and the Wasm runtime are outside its scope.

### Import local modules

Keep dependencies under the directory containing the entry file. For
example, put this definition in `lib/step.bend`.

```bend
import Base

def bump(n: U32) -> U32:
  U32.inc(n)
```

Save this entry as `main.bend` and run `bend-cli eval main.bend` to print `42`.

```bend
import Base
import ./lib/step.bend as Step

def main() -> U32:
  Step.bump(41)
```

The CLI gathers leading imports recursively. Aliases are local to each file.
A nested module may use `../` to reach a sibling inside the entry directory.
Cycles, duplicate aliases, absolute paths, hub packages and paths that leave
that directory are rejected. If `PROOF.bend` has a sibling `LAWS.bend`,
it must import the laws. In Lua, `require("bend-files").read(path)` returns
the `source`, entry `file` and optional `files` map for the same project.

## Run the same source on workers

Use a trusted modem network. The client and gateway must each be able to
reach every worker. Stop any existing daemons before installing. On the
**gateway** computer, run

```text
wget run https://github.com/r33drichards/crabcraft/releases/download/v0.6.0/install.lua gateway gw
```

On **each worker**, replace `4` with the computer ID printed during client
installation. Run `id` on the client to check it.

```text
wget run https://github.com/r33drichards/crabcraft/releases/download/v0.6.0/install.lua worker 4 gw
```

These commands start the gateway and workers immediately. The optional
gateway name defaults to `gw`. Each worker uses one directory slot without
mounted drives. After reboot or manual installation, start `gateway gw` on
the gateway and `bend-worker gw --slots 1 --compiler 4` on each worker,
again using the real client ID.

Wait for the workers to register, then run this batch on the **client**.

```text
bend-cli run kernel.bend --method process --args batch.json --gateway gw
```

The compiler stays local. The client sends the new Wasm over rednet to
all live workers, verifies their acknowledgements, then places replicas and
routes batches through the stock gateway. IDs and checksums do not
authenticate senders. See
[transfer and recovery](bendnet.md) for cache cleanup, timeouts and retries.

### Reuse a compiled program in Lua

Keep a Lua program running to reuse the compiler and the compiled reactor.
The CLI leaves deployments warm. Changing the source can create a new
deployment that needs free slots. Use `pool.remove()` when finished with a build, including any shared users
of the same replicas.

```lua
local bend = require("bend")
local compiler = bend.load() -- or bend.load("/disk2/compiler.wasm")
local h = assert(fs.open("kernel.bend", "rb"))
local source = h.readAll()
h.close()
local app = bend.compile(source, {name="kernel", entry="kernel"})
assert(bend.run(app, "run", {x=5}) == 22) -- local reactor

local pool, transfer = bend.deploy(app, "gw", {maxWorkers=2})
print("Installed", transfer.installed, "Reused", transfer.reused)
local out = pool.process{x={1,2,3,4,5}}
print(table.concat(out, ", "), pool.stats().workers)
pool.remove()
```

`bend.compile` also accepts `graph` as a decoded Lua table and
`optimize=false`. It returns `name`, binary `wasm`, `schema`, `wit`,
`manifest` and the cluster `config`. `bend.run` instantiates a fresh local
reactor per call. `bend.deploy` returns the [distributed pool](crabcraft.md#automatic-distribution)
and transfer counts. A scalar call uses one worker. Use `pool.process` for
parallel batches. Deploy again to publish to newly joined workers.

With the full compiler, the same Lua instance can verify and compile
a project. Keep `project.files` alongside the entry when you pass options.

```lua
local bend = require("bend")
local files = require("bend-files")
local proof = files.read("proof.bend")
assert(bend.verdict(proof.source, proof))
local app = files.read("kernel.bend")
app.name, app.entry = "kernel", "kernel"
assert(bend.verdict(app.source, app))
local reactor = bend.compile(app.source, app)
assert(bend.run(reactor, "run", {x=5}) == 22)
```

## Manual installation

Use the [v0.6.0 release assets](https://github.com/r33drichards/crabcraft/releases/tag/v0.6.0)
or a [built package](#build-the-compiler-image) with the runtime files below.
Place files at the filesystem root unless another path is shown. Rename
`wasmcraft.lua`, `gateway.lua`, `worker.lua` and `crb.lua` to remove the
`.lua` extension. Keep the extension on the other scripts.

| Computer | Files |
| --- | --- |
| Every client | `bend.lua`, `bend-cli.lua`, `bend-files.lua`, `crblib.lua`, `wasmcraft`, `crb`, `cluster.lua` and `bendnet.lua` |
| Compact client | Also `compiler.deflate` and `inflate.lua`, or just the raw `/disk/compiler.wasm` image |
| Full offline client | Also `inflate.lua`, `bendtt.lua`, `bendtt.wasm` and `bend-full.deflate` at `/` or `/disk` |
| Gateway | `gateway` |
| Each worker | `worker`, `wasmcraft`, `bend-worker.lua` and `bendnet.lua` |

Copy `kernel.bend`, `single.json`, `batch.json` and, for the full client,
`proof.bend` and `greet.bend` to run the examples. For a local build,
get the CrabCraft scripts from [dist](../../../dist/) and `wasmcraft.lua`
from the [pinned WasmCraft checkout](https://github.com/r33drichards/wasmcraft/tree/bebb0f7c2d13ed9ed2f14bd0efd3484180d5aad9/dist).

Use one trusted image per client. The compiler looks first for a full
image on the computer, including `bend-stream.lua`, then a full image on
`/disk`, then a compact image. Both raw `.wasm` and compressed `.deflate`
files work. Choose a different mount or image with
`--compiler /disk2/bend-full.deflate` or `bend.load(path)`. The streaming
loader comes from the release packaging step.

## Scope and implementation

* The compact compiler accepts single-file programs importing `Base`.
  Its [selected declarations](../bridge/bundle.mjs) cover the supported
  U32, Bool, Nat, List and Array operations.
* The full compiler includes the pinned Bend checker, complete Base library,
  local module loader and upstream backends. Use trusted source. In-game
  evaluation does not execute host I/O, foreign implementations or user
  imports of C and JavaScript. Emitting source for a supported program is
  separate from compiling or executing that output on another host.
* In both profiles `run` and `build` target the
  [Bend graph subset](https://github.com/r33drichards/bend-wasm/blob/b168add041cd86f3f6e5c5cdd59265ebc138f4ae/docs/language.md).
  A program can pass `check` or `eval` and still fall outside the reactor
  backend. The reactor accepts up to 4,096 items per local call. The pool
  can split larger vectors. Uploads are limited to 256 KiB per reactor.
* The compiler request limit is 64 KiB for compact and 256 KiB for full.
  The limit includes UTF-8 JSON escaping, imported sources, graph and any
  other compiler options. The kernel separately accepts up to 256 KiB of
  elaborated BendTT text. A small source can exceed this limit after
  elaboration.
* Each compiler image uses 64 MiB of Wasm linear memory. The proof kernel
  uses 32 MiB. Generated Lua, decoded instructions and tables of bytes
  use additional host memory. Large computations can exhaust memory,
  stack or execution time even when the input fits. See the
  [kernel's runtime limits](../bridge/kernel/README.md#what-runs-in-wasm).

The build saves the initialized QuickJS compiler as a Wasm snapshot.
Each request checks a fresh book. WasmCraft restores the image in chunks
and runs the compiler, proof kernel and generated reactors in separate
instances. The compiler exports `memory`, `bend_alloc` and `bend_compile`
and has no Wasm imports.

## Build the compiler image

For a development build, complete the [Node and Bend setup](../README.md#setup)
first. Run commands in `tools/bend` with `BEND_ROOT` set. Use Bash,
Python 3, `sha256sum`, an activated Emscripten SDK 5.0.7 and the official
[Lean 4.34.0 release](https://github.com/leanprover/lean4/releases/tag/v4.34.0)
on `PATH`. Keep Lean's headers, sources and licenses in its installation
tree. The scripts check the compiler layout, the Lean version and the
pinned kernel source.

Use a clean QuickJS checkout and choose a new output directory.

```sh
export QUICKJS_ROOT="$PWD/../../../quickjs"
git clone https://github.com/bellard/quickjs.git "$QUICKJS_ROOT"
git -C "$QUICKJS_ROOT" checkout 6daaa0f12ac4614ffe81376f6f86cc962d4693e7
bridge/build.sh build/bridge
```

The package includes raw and compressed compact and full compiler images,
the [BendTT kernel](../bridge/kernel/README.md), Lua scripts, examples
and license files. Keep the notices with redistributed images.
[Host-side checking](../README.md#check-a-file-and-verify-a-proof-on-the-host)
uses the Node CLI. For host verdicts, set `BENDTT` to a separately built
native executable. The in-game `bendtt.wasm` runs under WasmCraft.

## Compare proof verification with native Bend

After building both compiler profiles and the [native Lean executable](../bridge/kernel/README.md#build),
set `BEND_ROOT`, `BEND_BRIDGE_ROOT` and `BENDTT`. From `tools/bend`, run

```sh
node --stack-size=4400 tools/proof-parity.mjs
```

This runs each top-level file in the pinned upstream `tests/proof` directory
in a fresh Wasm instance on Node. It compares accept and reject outcomes
with the native path for every file that fits. In v0.6.0, 68 proofs passed,
37 files were rejected and two large examples exceeded the portable
compiler's resources. Those examples, `model_order.bend` and
`nat_literal_unfolds.bend`, receive no verdict. This comparison tests the
compiler and kernel images separately from the CraftOS-PC installation test.

## Simulated cluster benchmark

These measurements predate the move to `tools/bend`. The original reports
are from [bend-wasm at 3b6df0c](https://github.com/r33drichards/bend-wasm/tree/3b6df0c4da266a98c506dbb8ccf50d5dbaa552ee),
with [CrabCraft at e869cd1](https://github.com/r33drichards/crabcraft/tree/e869cd19c4d0914d3a0c5b995fd1ce8420b61c22)
and the WasmCraft revision in the installation instructions. They describe
the earlier compact compiler. Full compiler startup and proof checking
are outside this benchmark.

CraftOS-PC 2.8.4, reporting ComputerCraft 1.116.1, booted a client, a
gateway and two single-slot workers with simulated modems. The client loaded
`/disk/compiler.wasm` from an emulated drive in **1.225 s** and compiled all
three source files in that instance. Only the compiler was supplied as Wasm.
Every application was generated on the client. The default 17-second
CraftOS-PC watchdog remained enabled.

| Source and batch | Compile | Reactor | Deploy 1 / 2 | 1 worker | 2 workers | Speedup |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [Fork](../examples/fork.bend), 64 trees of depth 11 or 12 | 8.815 s | 2,144 B | 221 / 419 ms | 467 ms | 278 ms | 1.68× |
| [Kernel](../examples/kernel.bend), 4,096 words | 6.554 s | 2,079 B | 218 / 430 ms | 88 ms | 52 ms | 1.69× |
| [Traversal](../examples/traversal.bend), 4,096 words | 11.724 s | 1,977 B | 219 / 418 ms | 44 ms | 36 ms | 1.22× |

The worker columns are **median warm batch latency** for seven measured
calls after two warmups, timed with `os.epoch("utc")`. Timing includes
encoding, routing, worker execution and merging. Compilation starts after
reading the source. Each local smoke test runs before deployment. One-worker
placement installs the reactor on both workers, then uses one. Two-worker
placement resends the bytes and reuses both verified files. It does not
repeat compilation. The client checked all 54 batch results and the gateway
trace confirmed two outstanding requests for every measured dual-worker call.

The [disk report](evidence/computercraft-disk.json) records the samples,
timings, placements and replies. A [separate compact installation](evidence/computercraft-compact.json)
also passed all 54 calls and took 3.946 s to load and inflate. These are
single-network runs on a Linux host. Timing varies with host load. CraftOS-PC
backs the simulated floppy with host storage. Disk capacity and latency on
a Minecraft server may differ. For small jobs, compile once and reuse the reactor.

### Reproduce

Use the [CraftOS-PC setup](crabcraft.md#craftos-pc-cluster) and set
`WASMCRAFT_ROOT` as in the [Lua setup](crabcraft.md#lua-cluster).
Tests and simulations default to this CrabCraft checkout. Set
`CRABCRAFT_ROOT` to point at another checkout if needed.
Set `BEND_ROOT` as in the [host setup](../README.md#setup)
and optionally [set `BENDTT`](../README.md#check-a-file-and-verify-a-proof-on-the-host). Run the compiler and kernel tests with
the package built above.

```sh
export BEND_BRIDGE_ROOT="$PWD/build/bridge"
LUA=lua5.4 node --test test/bridge*.test.mjs test/full.test.mjs test/modules.test.mjs \
  test/native-check.test.mjs test/upstream-backends.test.mjs test/bendnet.test.mjs \
  test/inflate.test.mjs bridge/kernel/kernel.test.mjs
```

To exercise the release installer, set `CRAB_RELEASE_DIR` to a local
directory containing `install.lua` and its matching release assets. The
Lua test and the CraftOS-PC installer simulations serve these files
locally. Run one emulator at a time.

```sh
LUA=lua5.4 node --test test/install.test.mjs
python3 tools/install-sim.py "$CRAB_RELEASE_DIR"
python3 tools/install-sim.py "$CRAB_RELEASE_DIR" --full
```

The full test verifies the example theorem, checks an invalid proof stops
a build, evaluates a string program and exercises both local and distributed
runs. To also verify all the dependencies of the U32 arithmetic example
before its local run, replace `--full` with `--verify-kernel`. This longer
test allows 20 minutes for the whole cluster. Neither test changes the
computer watchdog.

The compact benchmark uses Python to start the simulation and verify traces.

```sh
python3 tools/bend-bridge-sim.py "$BEND_BRIDGE_ROOT" --disk --out disk.json --raw disk-log.json
python3 tools/bend-bridge-sim.py "$BEND_BRIDGE_ROOT" --compressed --out compact.json --raw compact-log.json
```

The simulator stages files through a temporary ROM. The disk run creates
an emulated drive, verifies its mount, copies the compiler onto the medium
and lets `bend.load()` find it. The compact run installs the compressed
image on the client computer. Both runs start workers without application
Wasm. Use `--program kernel` for a shorter run.
