# Compile Bend on a ComputerCraft computer

The client checks a `.bend` file and compiles it into a CrabCraft Wasm
reactor. After installation you can edit and run programs offline, or
distribute a batch to workers over rednet.

## Install

On the client, enable HTTP and run this command in the CraftOS shell from
`/`. You can [compile locally](#compile-and-run) with just this computer.

```text
wget run https://github.com/r33drichards/crabcraft/releases/download/v0.5.0/install.lua
```

The default client installation puts `compiler.deflate`, WasmCraft, `crb`,
`crblib.lua`, the client scripts and examples in `/`. It prints demo
commands and the computer ID you need for workers. To put the uncompressed
compiler on a mounted disk at `/disk/compiler.wasm`, append `client --disk`
to the install command. Allow 1.7 MB free on the disk.

Rerunning the installer keeps edited examples, reuses identical files and
refuses to overwrite conflicting managed files. It leaves `startup.lua`
untouched. Without HTTP, use the [manual installation](#manual-installation).

## Compile and run

The installer includes `kernel.bend`, `single.json` and `batch.json`. For a
manual installation, copy these from the package to the client. The example
computes `3*x + 7`. From `/` in the CraftOS shell, run

```text
bend-cli run kernel.bend --args single.json
bend-cli run kernel.bend --method process --args batch.json
bend-cli build kernel.bend --out compiled
```

The first command prints `22` for `{"x":5}`. The second prints
`[10,13,16,19,22]` for `{"x":[1,2,3,4,5]}`. The third writes
`kernel.wasm`, `kernel.wit`, `kernel.json` and `kernel.yml` to a **new**
directory. These are [standard CrabCraft files](crabcraft.md#build-and-deploy).
Edit the source on the computer and run the command again to compile your changes.

The default entry is `kernel`. For a closed program such as
[answer.bend](../examples/answer.bend), use `bend-cli run answer.bend --entry main`.
Use `--name my-app` to override the lower-case kebab-case filename stem.
The default method is scalar `run` when available and vector `process`
otherwise. Scalar parameters are named `x`, `y`, `z`, `w` in order.
For a graph, supply a JSON plan with `--graph` and use the parameter names
in the emitted WIT. Pass JSON arguments by filename.

## Run the same source on workers

Use a trusted modem network. The client and gateway must each be able to
reach every worker. Stop any existing daemons before installing. On the
**gateway** computer, run

```text
wget run https://github.com/r33drichards/crabcraft/releases/download/v0.5.0/install.lua gateway gw
```

On **each worker**, replace `4` with the computer ID printed during client
installation. Run `id` on the client to check it.

```text
wget run https://github.com/r33drichards/crabcraft/releases/download/v0.5.0/install.lua worker 4 gw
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

Each CLI launch starts a new compiler. Keep a Lua program running to reuse
it and amortize the load and compile cost. The CLI leaves deployments warm.
Changing the source can create a new deployment that needs free slots.
Use `pool.remove()` when finished with a build, including any shared users
of the same replicas.

```lua
local bend = require("bend")
local compiler = bend.load() -- or bend.load("/disk2/compiler.wasm")
local h = assert(fs.open("kernel.bend", "rb"))
local source = h.readAll()
h.close()
local app = bend.compile(source, {name="kernel", entry="kernel"})
assert(bend.run(app, "run", {x=5}) == 22) -- offline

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

## Manual installation

Copy the files below from a [built package](#build-the-compiler-image) and the Lua runtimes. Start from
the filesystem root on each computer. Only the client needs the compiler.

| Computer | Files at the filesystem root |
| --- | --- |
| Client | `bend.lua`, `bend-cli.lua`, `crblib.lua`, `wasmcraft`, and one compiler image as described below |
| Client using workers | Also `cluster.lua` and `bendnet.lua` |
| Gateway | Stock `gateway` |
| Each worker | Stock `worker`, `wasmcraft`, `bend-worker.lua` and `bendnet.lua` |

Choose **one** compiler image. The sizes below are for the current
`tools/bend` package. Check your own build before copying files.

* **Disk drive.** Put `compiler.wasm` on the disk as `/disk/compiler.wasm`.
  The image needs 1,617,031 bytes. Check `fs.getFreeSpace("/disk")`
  before copying. Disk limits depend on the server. If the mount is
  `/disk2`, pass `--compiler /disk2/compiler.wasm`.
* **Compact installation.** Put `compiler.deflate` and `inflate.lua` at the
  client root. The 659,213-byte compressed image expands directly in memory.
  This also works with `/disk/compiler.deflate` and a local `inflate.lua`.
  Allow extra space for the Lua runtimes, your sources and any saved builds.

The search order is `compiler.wasm`, `/disk/compiler.wasm`,
`compiler.deflate`, `/disk/compiler.deflate`. Use the explicit path option
when several images are installed. Treat compiler disks as executable code.

Get `crblib.lua`, `worker.lua` and `gateway.lua` from
[this repository's dist directory](../../../dist/) and `wasmcraft.lua` from
[WasmCraft](https://github.com/r33drichards/wasmcraft/tree/bebb0f7c2d13ed9ed2f14bd0efd3484180d5aad9/dist).
Drop the `.lua` suffix from `wasmcraft`, `worker` and `gateway`. On an
HTTP-enabled client these commands install the two runtime files used
for the benchmarks.

```text
wget https://raw.githubusercontent.com/r33drichards/crabcraft/e869cd19c4d0914d3a0c5b995fd1ce8420b61c22/dist/crblib.lua crblib.lua
wget https://raw.githubusercontent.com/r33drichards/wasmcraft/bebb0f7c2d13ed9ed2f14bd0efd3484180d5aad9/dist/wasmcraft.lua wasmcraft
```

## Scope and implementation

* The bridge supports single-file programs in the
  [Bend graph subset](https://github.com/r33drichards/bend-wasm/blob/b168add041cd86f3f6e5c5cdd59265ebc138f4ae/docs/language.md).
  The only import is `Base`. Its [selected declarations](../bridge/bundle.mjs)
  cover the supported U32, Bool, Nat, List and Array operations. Arbitrary
  packages, relative imports, I/O and foreign implementations are outside this
  target. Use trusted source files.
* The UTF-8 JSON request including escapes and graph is limited to 65,536
  bytes. The reactor supports up to 4,096 items per local call. The pool can
  split larger vectors. Rednet uploads are bounded to 256 KiB per reactor.
* The compiler has 32 MiB of Wasm linear address space. The Lua VM also
  stores decoded instructions, generated Lua and tables of memory bytes.
  Host heap use can substantially exceed 32 MiB. Test your server's available
  memory and watchdog with your workload.
* A [QuickJS snapshot](../bridge/quickjs/README.md) contains the pinned
  checker, the parsed Base subset and the same lowering, optimizer, reactor
  emitter and distribution planner as the Node target. The build checks the
  full upstream Base once. A fresh book is checked for each source.
  The compiler has no imports. Its only exports are `memory`, `bend_alloc`
  and `bend_compile`. WasmCraft restores its active data in chunks, then
  runs the compiler and emitted reactor as separate instances.

## Build the compiler image

Package the toolchain once on a development computer. Follow the
[Node and Bend setup](../README.md#setup) and activate Emscripten SDK
5.0.7. The snapshotter checks the SDK's Wasm layout. In Bash, from
`tools/bend` with `BEND_ROOT` set, choose a new output directory and run

```sh
export QUICKJS_ROOT="$PWD/../../../quickjs"
git clone https://github.com/bellard/quickjs.git "$QUICKJS_ROOT"
git -C "$QUICKJS_ROOT" checkout 6daaa0f12ac4614ffe81376f6f86cc962d4693e7
bridge/build.sh build/bridge
```

The package contains both images, the Lua programs, a runnable example and
license notices. Keep the notices with redistributed images. Install only
the files needed on each computer.

## Simulated cluster benchmark

These measurements predate the move to `tools/bend`. The original reports
are from [bend-wasm at 3b6df0c](https://github.com/r33drichards/bend-wasm/tree/3b6df0c4da266a98c506dbb8ccf50d5dbaa552ee),
with [CrabCraft at e869cd1](https://github.com/r33drichards/crabcraft/tree/e869cd19c4d0914d3a0c5b995fd1ce8420b61c22)
and the WasmCraft revision in the installation instructions.
That compiler image occupied 1,607,667 bytes on disk or 659,007 bytes
compressed. The compact client with runtimes and all three benchmark
sources used 899,811 logical bytes in the simulator.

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
Run one emulator at a time. The build and parity tests use Node on the host.
The benchmark uses Python to start the simulation and verify traces.

```sh
export BEND_BRIDGE_ROOT="$PWD/build/bridge"
LUA=lua5.4 node --test test/bridge*.test.mjs test/bendnet.test.mjs test/inflate.test.mjs
python3 tools/bend-bridge-sim.py "$BEND_BRIDGE_ROOT" --disk --out disk.json --raw disk-log.json
python3 tools/bend-bridge-sim.py "$BEND_BRIDGE_ROOT" --compressed --out compact.json --raw compact-log.json
```

The simulator stages files through a temporary ROM. The disk run creates
an emulated drive, verifies its mount, copies the compiler onto the medium
and lets `bend.load()` find it. The compact run installs the compressed
image on the client computer. Both runs start workers without application
Wasm. Use `--program kernel` for a shorter run.
