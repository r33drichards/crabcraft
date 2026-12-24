# Deploy Bend on CrabCraft

`bend-crabcraft` compiles a checked Bend program into a warm
[CrabCraft v0 reactor](../../../docs/WIRE.md).
The generated Lua client places replicas and distributes a single batch
over multiple ComputerCraft workers. The gateway and workers run stock
CrabCraft and WasmCraft. You can also deploy the same reactor as a single
workload with `crb`.

To edit, compile and run Bend source directly on a ComputerCraft client,
use the [in-game compiler](computercraft.md). The following instructions
build reactors on a development computer.

## Build and deploy

Complete the [Node and Bend setup](../README.md#setup) first. Run the host
commands in this guide from `tools/bend` with `BEND_ROOT` set.
The compiler emits the Wasm binary directly. Workers need only CrabCraft
and its WasmCraft runtime. These commands use a new directory for each build.

```sh
node bin/bend-crabcraft.mjs build examples/kernel.bend --out build/crab/kernel
```

Start a gateway, workers with free slots and a client following the
[CrabCraft quickstart](../../../README.md#in-game-quickstart).
Use `gateway gw` to name the gateway `gw` for the examples below.
Wait for workers to register with the gateway. For the local build,
distribute the files in `build/crab/kernel` as follows.

| File | Destination |
| --- | --- |
| `kernel.wasm` | Working directory of **every eligible worker**. The worker resolves `file:kernel.wasm` locally. |
| `kernel-cluster.lua` | Distributed client. Contains the schedule, deployment URL and schema. |
| `kernel.yml`, `kernel.json` | Single-worker client working directory. The CLI reads the manifest and sends the resolved WIT schema to the gateway. |
| `kernel.wit` | Reference interface for developers |
| `build.json` | Local toolchain record. Called `build-info.json` if the workload itself is named `build`. |

### Automatic distribution

Copy `kernel-cluster.lua` to the calling computer. Install CrabCraft's
[client library](../../../dist/crblib.lua) in the same directory. On a
ComputerCraft client with HTTP access, the following command downloads
the version used for the benchmarks.

```text
wget https://raw.githubusercontent.com/r33drichards/crabcraft/e869cd19c4d0914d3a0c5b995fd1ce8420b61c22/dist/crblib.lua crblib.lua
```

With a gateway named `gw`, create a Lua program in that directory.

```lua
local pool = require("kernel-cluster").connect("gw")
local x = {}
for i = 1, 12289 do x[i] = i end
local y = pool.process{x=x}
assert(#y == #x and y[1] == 10 and y[#x] == 36874)
local stats = pool.stats()
print(stats.workers, stats.requests, stats.waves)
assert(pool.run{x=5} == 22)
```

`connect` registers named replicas via the gateway. It waits for running
placements and selects one per distinct live computer. With three workers
the batch above uses six balanced shards in two waves. A single available
worker can process the whole batch over successive calls. A scalar `run`
or a one-element batch uses one worker. A closed program deploys one copy.

The distributed client embeds its schema, so you can skip `crb deploy`.
With `--base-url` the workers fetch the Wasm directly. Use an immutable
versioned URL or preload identical bytes on **every** eligible worker.
The client identifies a build by hashing the binary and URL and verifies
the registered URL, kind and schema on reconnection. The gateway cannot
attest to the actual bytes of a worker's local file.

**Pool lifetime.** Deployments persist in the gateway registry. Reconnecting
to the same build reuses its replicas. Call `pool.refresh()` to rediscover
placements after topology changes. Call `pool.remove()` to remove the
selected replicas when all callers of that build are finished. This includes
replicas reused from another connection. Separately named workloads are
unaffected. Use one synchronous caller per pool. A new batch can be submitted
after an error or timeout. The caller receives an error for the whole batch
and must explicitly retry if desired.

Pass an optional second argument, e.g.
`connect("gw", {maxWorkers=4, chunkSize=512})`.

| Option | Default | Meaning |
| --- | ---: | --- |
| `maxWorkers` | 32 | Upper bound on distinct worker computers used |
| `maxSlots` | 32 | Upper bound on new slot assignments attempted per discovery |
| `chunkSize` | 4096 | Maximum words per input per shard. Lower this for large messages or expensive kernels. |
| `timeout` | 120 | Seconds to wait for each placement or wave of replies |

CrabCraft assigns the first available slot. With several slots per computer,
discovery may temporarily deploy extra replicas to reach other computers.
It removes its temporary duplicates afterward. Set `maxSlots` to limit this
on shared clusters. `pool.stats()` describes the last call, including input
items, replica count, requests, waves and the distinct worker IDs from
the latest placement snapshot.

### Single-worker deployment

From the ComputerCraft client shell, deploy and check the placement.

```text
crb deploy kernel.yml
crb ls
```

When the workload is `running`, inspect the schema and invoke the scalar entry.

```text
crb schema kernel
crb invoke kernel run x=5
```

The kernel computes `3 * x + 7` and returns `22`. Add `-g gw` to select a
gateway named `gw` if there are multiple gateways.

For HTTP distribution, pass `--base-url https://example.org/artifacts/`
at build time and serve `kernel.wasm` and `kernel.json` at that directory.
Copy only the YAML to the client. The client fetches the JSON and workers
fetch the binary, so HTTP access must be enabled on both. The compiler
writes URLs into the manifest and does not upload files.

## Calling conventions

The [Bend subset](https://github.com/r33drichards/bend-wasm/blob/b168add041cd86f3f6e5c5cdd59265ebc138f4ae/docs/language.md)
and graph optimizer are shared with the
browser target. The default entry is `kernel`. Use `--entry NAME` to choose
a definition or `--graph FILE.json` to compose scalar functions. Pass
`--no-fusion` to keep each step separate. The workload name defaults to the
file stem. Use `--name my-guest` to choose a lowercase kebab-case identifier.

| Source | Export | Result |
| --- | --- | --- |
| Closed U32 entry, e.g. `answer.bend --entry main` | `run()` | `u32` |
| Scalar entry, one to four U32 or bounded Nat arguments | `run` with one `u32` per argument | `u32` |
| Same scalar entry, batched | `process` with one `list<u32>` per argument | `list<u32>` |
| List or Array traversal, or explicit graph | `process` with one `list<u32>` per input | `u32` for terminal reductions, otherwise `list<u32>` |

Addresses have the form `crab:kernel/compute@0.1.0#run`. Implicit parameters
are `x`, `y`, `z`, `w` in declaration order. Explicit graph inputs are
converted to WIT identifiers in graph order. See the emitted WIT for the
exact names, including any disambiguation.

Build the two workloads used in the CraftOS-PC simulation.

```sh
node bin/bend-crabcraft.mjs build examples/traversal.bend --out build/crab/traversal
node bin/bend-crabcraft.mjs build examples/bloom.bend \
  --graph examples/bloom.json --out build/crab/bloom
```

After deploying both manifests as above, call them from Lua with CrabCraft's
[`host/` modules](../../../host/) on the client module path. The simulation
uses the same proxy.

```lua
local cluster = require("client").connect("gw")
local traversal = cluster:workload("traversal")
assert(traversal.process{x={1,2,3,4}} == 42)
local bloom = cluster:workload("bloom")
local hits = bloom.process{
  keys={17,23,41,59}, queries={17,58,41,7}, widths={4,4,4,4}
}
assert(table.concat(hits, ",") == "1,0,1,0")
```

## How the compiler splits a graph

- Maps and zipped inputs use identical contiguous ranges. The client sends
  a wave of shard requests through rednet before collecting replies, checks
  request IDs, and reassembles results in input order. Filters stay stable.
- For reductions the client combines one partial result per shard using the
  original U32 operation. For inclusive scans it combines each local prefix
  with the preceding shards' total, including across waves.
- A map graph ending in a filter, scan or reduction normally takes one RPC
  per shard. If a scan feeds another step or an index crosses boundaries,
  the compiler adds `stage-N` WIT methods to the same reactor. These
  methods share scalar code and a single workspace. The client materializes
  intermediate vectors, releasing them after their last consumer.
- Gather and scatter use a dense set of local indices for each shard.
  The client packs referenced values for gathers and merges per-destination
  scatter results with bitwise OR. Invalid reads return zero, invalid writes
  disappear. This lets a Bloom query see keys sent to another worker.
- The one-shard fast path uses the full `process` method. The original
  `crb` interface remains available for direct calls. Communication and
  client memory can dominate graphs with many stages.

## Runtime bounds

- All lists in a batch must have equal length. Each reactor accepts at most
  4,096 words per list per call. The cluster client splits longer batches.
  Bend Array inputs also require a nonzero power of two. List reductions
  on empty inputs return the combiner identity. Rednet packet sizes and
  worker timeouts can impose lower practical limits.
- Each shard runs on one CPU. Tail recursion allows 4,096 iterations per
  lane. Binary recursion allows depth below 64 and 1,048,576 tasks per shard.
  Exceeding a bound returns a wire error. Smaller calls can use the same instance.
- The module imports nothing. It exports `memory`, `crab_alloc`, `crab_schema`
  and `crab_invoke`. The embedded schema matches the deployed JSON. The
  guest handles unsigned LEB128 words, list counts, dispatch and length-prefixed
  replies. Malformed inputs and unknown addresses produce status 1.
- Memory is fixed at build time. Separate request and reply regions keep the
  last result readable during the next allocation. The request arena holds
  at least 64 KiB and fits a maximum-size valid call even with five-byte words.
  An allocation beyond the arena resets the allocator and traps. The
  CrabCraft worker catches this as a worker error.

## Reproduce the tests

Run `node --test test/crab*.test.mjs` for the wire and schema tests.
Set `BEND_ROOT` for CLI integration and `WASM_TOOLS` to a `wasm-tools`
executable for comparison against `component wit --json` (tested with 1.251.0).
External tests report a skip when their inputs are absent.

### Lua cluster

Use Lua 5.4 and the pinned WasmCraft checkout. No Lua packages are required.
The tests and simulations use the current CrabCraft checkout by default.
Set `CRABCRAFT_ROOT` to an absolute path to use a different checkout.

```sh
export WASMCRAFT_ROOT="$HOME/wasmcraft"
git clone https://github.com/r33drichards/wasmcraft.git "$WASMCRAFT_ROOT"
git -C "$WASMCRAFT_ROOT" checkout bebb0f7c2d13ed9ed2f14bd0efd3484180d5aad9
LUA=lua5.4 node --test test/crabcraft-cluster.test.mjs
```

The test builds the workloads from source. It runs the actual `crb`,
client, gateway, worker and WasmCraft code with simulated files, timers and
rednet on four Lua nodes. It verifies warm placement, 21 routed calls,
five error responses and recovery. This includes malformed wire input,
recursion exhaustion and unsigned wraparound.

A second suite boots a gateway, three workers and a client per scenario.
It holds replies until all workers have a request in flight, delivers
them in reverse order and compares each word. It also covers a lost
reply, recovery, multi-slot placement and cleanup, large inputs, U32
overflow, isolated and dependent scans, and indexed operations across
shard boundaries.

### CraftOS-PC cluster

For full computer emulation, use Python 3 and CrabCraft's
[simulation driver](../../../test/e2e_sim.py).
The driver expects these paths under the invoking user's home directory.

- `~/craftos2/mcp/target/release/craftos-mcp` from
  [craftos2 at 3e99fae](https://github.com/r33drichards/craftos2/tree/3e99fae03678cc384292bccccd0720e8b3e98766)
  with its embedded emulator and Lua library built
- `~/craftos2-rom` from
  [the matching ROM](https://github.com/MCJack123/craftos2-rom/tree/e6f63a1b168a4e37c5b06b090003219085f638cf)
- `~/wasmcraft/dist/wasmcraft.lua` from the WasmCraft revision above.
  This driver uses the home directory even when `WASMCRAFT_ROOT` is set.

Use the local traversal and Bloom builds above.
Run one simulator at a time because the emulator shares a temporary directory.

```sh
python3 tools/crabcraft-sim.py build/crab
```

The test boots a gateway, two single-slot workers and a client. It uses
`crb deploy` with the generated files and checks that the workloads run on
distinct workers. It checks both results, rejects unequal Bloom inputs,
then calls both workloads again. It frees both slots, runs the generated
Bloom client with the released `crblib.lua` library in a CraftOS shell,
checks hits across both shards and verifies replica cleanup. The workers
use simulated directory slots.
Physical disks and HTTP distribution are outside the simulation.

## Distributed benchmark

These measurements predate the move to `tools/bend`. The original report
is from
[bend-wasm at 4ffdc62](https://github.com/r33drichards/bend-wasm/tree/4ffdc62998099eedb073942a5b2aa4a5b595280f)
with [CrabCraft at e869cd1](https://github.com/r33drichards/crabcraft/tree/e869cd19c4d0914d3a0c5b995fd1ce8420b61c22)
and the WasmCraft revision above.

The [raw report](evidence/crabcraft-distributed.json) records the following
median **client wall times** on a Linux x86-64 host running CraftOS-PC.
Each cell pools 21 measured calls from three fresh networks. Speedups
use the one-worker median for the same workload and generated client.

| Workload | 1 worker | 2 workers | 4 workers |
| --- | ---: | ---: | ---: |
| Recursive [fork](../examples/fork.bend), 64 trees | 546 ms | 311 ms (1.76×) | **186 ms (2.94×)** |
| [Traversal](../examples/traversal.bend), 4,096 words | 57 ms | **33 ms (1.73×)** | 50 ms (1.14×) |

The compute-heavy fork workload performs 393,152 recursive calls per
batch, split evenly between trees of depths 11 and 12. Four workers gave
the lowest median. Traversal computes a sum of `3 * (x + 1)` for the
integers 1 through 4,096. It ran fastest on two workers. With less work
per shard, extra messages can outweigh the reduction in computation.
The four-worker traversal medians varied from 38 to 63 ms across rounds.
Treat these figures as observations for this simulator and host. In-game
latency depends on server load, modems, and ComputerCraft scheduling.

To run the benchmark with the current compiler, use the CraftOS-PC setup
and the traversal build above, then build fork and run the benchmark.

```sh
node bin/bend-crabcraft.mjs build examples/fork.bend --out build/crab/fork
python3 tools/crabcraft-bench.py build/crab --out build/crab/benchmark.json
```

Each network boots a client, a gateway and one, two or four single-slot
workers. Worker counts rotate across rounds to vary which configuration
runs first. Two warmups precede seven timed calls per network. The client
uses `os.epoch("utc")` around `pool.process`, including encoding, rednet,
worker execution, decoding and assembly. Setup is recorded separately.
The driver checks every result outside the timed interval and traces the
gateway independently of client statistics. All 162 calls, including
warmups, produced the expected results. Across the 126 timed calls,
the gateway saw one successful request per worker per call and all
participating workers had requests in flight together. Use `--rounds 1`
for a shorter check.
