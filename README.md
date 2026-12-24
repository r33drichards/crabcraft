# crabcraft

Wasm orchestration for ComputerCraft — more Kubernetes than Lambda.

Deploy `.wasm` workloads (compiled from **any language** that targets
wasm32-wasip1 and speaks the [crab ABI](docs/WIRE.md)) onto a cluster of
in-game computers. A **gateway** runs the control loop (registration,
placement, rescheduling, routing); **workers** are computers with disk drives
— one workload per disk, the disk is the volume; **clients** get schema-driven
typed proxies generated at runtime from WIT interfaces. Execution is
[wasmcraft](https://github.com/r33drichards/wasmcraft) (pure-Lua wasm engine):
modules are **transpiled at deploy time** and served warm.

Interfaces are defined in [WIT](https://component-model.bytecodealliance.org/design/wit.html);
the wire format implements a subset of the
[wRPC](https://github.com/bytecodealliance/wrpc/blob/main/SPEC.md) model
(component-model value encoding, synchronous root frames) over rednet.
Workloads can call each other by name through the mesh (`crabcraft.call`).

## Worked language lanes (all e2e-tested on a simulated cluster)

| Lane | Source | Artifact | Kind |
|---|---|---|---|
| Rust | `guest/hello` (+ `guest/crab-sdk`) | `hello.wasm` 88 KB | reactor (typed WIT) |
| Go | `guest/hello-go` (TinyGo) | `hello-go.wasm` 97 KB | reactor (typed WIT) |
| C + SQLite | `guest/sqlite-c` | `sqlite.wasm` 740 KB | reactor; db persists on the volume |
| Rust mesh | `guest/caller` | `caller.wasm` 90 KB | reactor; calls other workloads |
| C++ | `guest/hello-cpp` (zig c++) | `hello-cpp.wasm` 43 KB | reactor (typed WIT) |
| TypeScript | `guest/hello-ts` (AssemblyScript) | `hello-ts.wasm` 19 KB | reactor (typed WIT) |
| Bend 2 | [tools/bend/examples/kernel.bend](tools/bend/examples/kernel.bend) | `kernel.wasm` 2 KB | reactor with a Lua client for distributed batches |
| Clojure | [tools/crab-vcs](tools/crab-vcs/) | `cljw-cc.wasm` 3.5 MB | command or persistent named session |

[Crab VCS](tools/crab-vcs/README.md) stores project snapshots in the SQLite
workload and deploys revisions to ComputerCraft targets over Rednet.
Follow the [session setup](tools/crab-vcs/runtime/README.md#persistent-clojure-sessions)
to keep the Clojure interpreter and project library warm between calls.

**Write your own guest:** [docs/GUESTS.md](docs/GUESTS.md) — `crabgen`
scaffolds a complete guest from a WIT file in Rust, Go, C++, or TypeScript
(`cargo run -p crabgen -- new my-mod --lang go`); you write one impl file.

Try the [two-client IRC demo](demo/irc/) for a stateful C++ reactor with a ComputerCraft chat client and a simulated cluster test.

## Try Bend 2 on one computer

Run one installer from `/` in an HTTP-enabled CraftOS shell. Choose the
**full client** for the complete Base library, local modules, pure Bend
programs and independent proof verification. The compiler loads into RAM
over HTTPS on each launch. Append `--disk` to keep it on a mounted drive
with 5 MB free for offline use.

```text
wget run https://github.com/r33drichards/crabcraft/releases/download/v0.6.0/install.lua full
bend-cli check proof.bend
bend-cli verdict proof.bend
bend-cli eval greet.bend
```

Only `verdict` rechecks the elaborated book in the [BendTT kernel](tools/bend/bridge/kernel/README.md).
Add `--verdict` to a full-client run or build to require that check first.

The **compact client** fits on a fresh 1 MB computer. It compiles
supported kernels and runs them offline. The example prints `22`.

```text
wget run https://github.com/r33drichards/crabcraft/releases/download/v0.6.0/install.lua
bend-cli run kernel.bend --args single.json
```

Both clients use the [same graph subset](tools/bend/docs/computercraft.md#scope-and-implementation)
for distributed Wasm. Read the [installation guide](tools/bend/docs/computercraft.md#install)
for storage options, memory requirements and upgrade precautions.

To split a batch across workers, use the
[Bend gateway and worker installer](tools/bend/docs/computercraft.md#run-the-same-source-on-workers).
You can also [compile Bend on a development machine](tools/bend/README.md).

## In-game quickstart

Gateway (computer + modem):
```
wget https://github.com/r33drichards/crabcraft/releases/latest/download/gateway.lua gateway
gateway --install
gateway
```

Workers (computer + modem + disk drive with a floppy; repeat per node):
```
wget https://github.com/r33drichards/crabcraft/releases/latest/download/worker.lua worker
worker --install
worker
```
The worker fetches the wasmcraft engine on first run, registers its disks as
slots, and recovers workloads from disk after reboots.

Client (pocket computer with wireless modem, or any computer):
```
wget https://github.com/r33drichards/crabcraft/releases/latest/download/crb.lua crb
```

Deploy SQLite from a manifest:
```yaml
# sqlite.yml
name: sqlite
wasm: https://github.com/r33drichards/crabcraft/releases/latest/download/sqlite.wasm
kind: reactor
schema: https://github.com/r33drichards/crabcraft/releases/latest/download/sqlite.json
```
```
crb deploy sqlite.yml
crb ls
crb invoke sqlite exec CREATE TABLE pets(name,kind)
crb invoke sqlite exec INSERT INTO pets VALUES('ferris','crab')
crb invoke sqlite exec SELECT * FROM pets
```
The database file lives on whichever worker's floppy the scheduler picked —
survives reboots, travels with the disk.

## Tests

- `test/check.sh` — the dev gate: rustfmt (`-p crabgen` only; guest `gen/`
  code is generated and not rustfmt-stable), clippy `-D warnings`,
  `cargo test --workspace`, and `crabgen check` (generated-code freshness).
  Run it before committing; it fetches its own toolchain via nix-shell.
- `host/cmval_selftest.lua`, `host/cmval_vectors.lua` — codec round-trips +
  golden-vector parity with the Rust SDK (run on lua5.4 and Cobalt)
- `host/hello_smoke.lua`, `host/sqlite_smoke.lua` — guests on the engine (Cobalt)
- `test/e2e_sim.py` — full cluster in the CraftOS-PC simulator: gateway + 2
  workers + client; deploy/reconcile/reschedule, typed invokes, cross-module
  mesh, the guest examples under `guest/`, sqlite volume persistence. **10/10.**
- [Bend tests](tools/bend/README.md#tests) cover generated reactors, the
  in-game compiler and multi-worker calls in Lua and CraftOS-PC.
- [Crab VCS tests](tools/crab-vcs/test/craftos/README.md) cover named Clojure
  sessions, shared projects, deployment and rollback in CraftOS-PC.
- `python3 test/e2e_crabgen.py go rust cpp ts` — the full crabgen developer
  workflow per lane (scaffold, build, deploy, invoke; then WIT evolution with
  check/regen) in the same simulator. **40/40** (~26 min).
