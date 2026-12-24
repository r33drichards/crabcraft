# ClojureWasm guest

`cljw.wasm` is an unmodified build of [ClojureWasm v1.15.9](https://github.com/clojurewasm/ClojureWasm/tree/v1.15.9) for WASI Preview 1. The source is available under the [Eclipse Public License 2.0](EPL-2.0.txt) in the [upstream source archive](https://github.com/clojurewasm/ClojureWasm/archive/refs/tags/v1.15.9.tar.gz).

To rebuild with Zig 0.16.0, run the following from the extracted source directory.

```sh
zig build -Dtarget=wasm32-wasi -Doptimize=ReleaseSmall
```

The output is `zig-out/bin/cljw.wasm`. This is a command module. Give it a scratch directory mounted at `.`, the arguments `["cljw", "-"]` and a Clojure script on stdin. See the [upstream example](https://github.com/clojurewasm/ClojureWasm/blob/v1.15.9/docs/examples/wasm/clojure-guest/README.md).

For a local check with Node.js 22 or later, run these commands from the project root. Each invocation uses a fresh temporary directory. Use only trusted input. Node's WASI support is not a security sandbox.

```sh
echo '(println (+ 20 22))' | node --no-warnings runtime/run.mjs
(cat src/crab/vcs.clj && echo '(println (plan :head "mining" "main"))') | node --no-warnings runtime/run.mjs
```

## WasmCraft build

`cljw-cc.wasm` is the modified version for a single-threaded WasmCraft instance with private linear memory. Its source consists of the same upstream EPL-2.0 source archive plus the included [adapt.py](adapt.py) transformation, also made available under EPL-2.0. No changes are needed in CrabCraft, WasmCraft or the VCS client.

- The unmodified guest hit unsupported opcode `0xfe` in WasmCraft. The adapter lowers 188 atomic instructions to ordinary loads, stores and single-threaded helper functions. This conversion is only for this fixed binary with unshared memory. It cannot preserve synchronization between multiple threads.
- Positioned writes to stdout and stderr return `ESPIPE`, which lets Zig retry using ordinary stream writes. Other descriptors retain their original behavior.
- Large active data segments are split into adjacent 1 KiB pieces so CraftOS-PC can initialize linear memory faster. The contents and addresses remain unchanged.

To reproduce the adapted module, use Python 3.9+ and WABT 1.0.39 with `wasm2wat` and `wat2wasm` on the executable search path. The script verifies the original guest's SHA-256 and assumes its exact import layout. Run it from the project root with the bundled `runtime/cljw.wasm`.

```sh
python3 runtime/adapt.py
(cd runtime && sha256sum -c SHA256SUMS)
```

## Deploy in CraftOS-PC

Use a trusted, isolated network. Make sure the worker has enough disk space for both the source file and the workload copy. The test uses a 12,000,000-byte disk limit and a 120,000 ms CraftOS-PC abort timeout. The Lua engine also uses substantially more host memory than the size of the guest binary.

1. Bring up the CrabCraft gateway and the SQLite worker with one slot. Wait for SQLite to reach `running`.
2. Put `cljw-cc.wasm` in the root of a second worker, next to the `worker` program and the WasmCraft bundle named `wasmcraft`. Start that worker. Ensure it is the only free slot, or put the guest file on each eligible worker.
3. Copy [clojure.yml](../cc/clojure.yml) onto the management computer with `crb`. Deploy the command and wait for `crb ls` to show it running before generating its client.

```sh
crb deploy clojure.yml
crb ls
crb gen clojure clojure_client.lua
```

From the client computer's Lua prompt:

```lua
print(require("clojure_client")("(println (+ 20 22))"))
```

The reply is 42. The command workload instantiates a new interpreter on each request. Allow tens of seconds per invocation on the tested emulator. Follow the [main instructions](../README.md#run-from-computercraft) for SQLite and Crab VCS. A default small ComputerCraft disk will not hold the runtime.

## Persistent Clojure sessions

Use [clojure-session.yml](../cc/clojure-session.yml) in place of the command manifest. Both use the same `cljw-cc.wasm`. This mode keeps one interpreter in memory per named session. CrabCraft starts `main` at placement and creates other sessions on demand. Calls on a given name run in order. Warm-up takes tens of seconds on the tested machine. Use a trusted Rednet and make sure you have enough RAM for every active session.

### Install on the worker

1. Follow the disk, watchdog and SQLite setup above. On the Clojure worker place `worker`, `wasmcraft` and `cljw-cc.wasm` in the root.
2. CrabCraft 0.3.0 loads its session provider from a file called `picatlib` without an extension. Copy [clojure-session.lua](clojure-session.lua) to `/picatlib` on the worker. Prefer a dedicated worker. If the original Picat provider is present, preserve it as `/picat.lua` before installing the adapter. The adapter delegates other session workloads to that file. The tests cover Clojure only.
3. For the fast VCS path, copy the same [vcs.clj](../src/crab/vcs.clj) used by the clients to `/vcs.clj` on the worker. Without this copy, the interpreter still stays alive and the complete library is evaluated on each request.
4. Launch the worker from the root with `worker gw` or substitute your gateway name. Restart the worker if it already loaded a session provider. Ensure this worker has the only eligible free slot or prepare all eligible workers the same way.

### Deploy and use

Copy `cc/clojure-session.yml` to the management computer. If replacing an existing `clojure` command, stop its callers first. After confirming that workload holds no needed files, use `crb rm clojure` to free its slot. Leave the SQLite workload running. Both example manifests use the same name.

```sh
crb deploy clojure-session.yml
crb ls
```

Wait for `clojure` to say `running`. Generate clients on each development computer and target as in the [main setup](../README.md#run-from-computercraft). Use `cv` normally. The generated Clojure client calls `main`. Reserve that session for the shared planner. For a target that will run Clojure jobs, start `cv-agent miner 2 clojure`. The third argument selects the workload for a separate `agent-<computer ID>` session. Job definitions survive subsequent launches on that target. Reset the agent session when a clean environment is needed.

For interactive work use the released `crblib` proxy, which exposes named sessions and reset. Place `crblib` at the client root. From the ComputerCraft Lua prompt, run the following lines separately.

```lua
clj = dofile("/crblib").client.connect("gw"):workload("clojure")
clj("(def depth 41)", "mine")
print(clj("(println (inc depth))", "mine"))
print(clj.reset("mine"))
```

The second evaluation prints 42. Calls return printed output, with JSON values decoded by CrabCraft. Use `println` to return a value. Alternatively, run `crb reset clojure -s mine` at the shell. Reset idle sessions only. The released worker drops requests queued behind a reset. The next call pays the cold start again. The gateway can time out an individual request after about 120 seconds.

### Session behavior

- The provider starts `cljw -e` with a loop that reads one quoted script at a time. The guest coroutine suspends on the next WASI stdin read. WasmCraft scheduler yields pass through to the worker, allowing heartbeats. Scripts see empty stdin. Each script starts in `user` and can refer to vars defined by earlier scripts. Use qualified symbols for other namespaces.
- When the client sends an exact copy of the worker's library followed by a recognized plan or install expression, the first successful call loads the library. Consecutive matches evaluate just the expression in `crab.vcs`. A different library, unrelated script or error invalidates this shortcut. No SQL, branch head, checkout or deployment result is cached. The full script still crosses Rednet.
- Ordinary Clojure errors reach the caller and the loop continues. Side effects before an error remain. If the guest exits or traps, reset that name explicitly. Never blindly retry a write after a timeout.
- Persistence covers calls on the same live worker. Reset, cancellation, removal and worker restart discard interpreter state. History and files are in SQLite on its own volume. Each session has private WASM memory, but sessions on a workload share its volume. Anyone who can invoke the workload can use or reset a name. Names provide no access control.
