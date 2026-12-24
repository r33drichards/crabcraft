# Repeat the Rednet integration test

The test starts a new, disposable world with six machines inside one headless CraftOS-PC 2.8.3 instance. Each machine has its own filesystem and emulated modem. HTTP is disabled in the emulator. There is no Minecraft server.

| ID | Role |
|---|---|
| 0 | Released CrabCraft gateway |
| 1 | Released worker running SQLite WASM in WasmCraft, with a persistent directory slot |
| 2 | Alex's development computer and deployment sender |
| 3 | Sam's development computer, then the miner target |
| 4 | Clojure command or session worker, selected by CLJ_ENGINE |
| 5 | Second deployment target named spare |

The two clients run the bundled CLI through the CraftOS shell. They generate clients with the released `crb gen` command. Both checkout and the SQLite writes traverse the gateway over Rednet. The release test runs a real Lua application that responds to version queries. It checks two targets, a selective upgrade, stale commits, failed starts, rollback, a one-shot Clojure job, a missing target and a target reboot.

## Recorded runs

- [Full session suite](session-full.log) ran both guests in CraftOS-PC. It exercised sharing, two deployments, failures, rollback and reboot. A deployed Clojure job left 42 in `agent-5` and no job variable in `main`. That first Clojure job took 34.76 seconds to ship including startup of its new session. The benchmark below uses a Lua app.
- [Session checks](sessions.log) verified retained variables, multiline messages, errors, named-session isolation and reset with the same in-emulator worker.
- [Previous full suite](result.log) used the unmodified WASI guest with Node as its host.
- [Direct ship](wasmcraft-ship.log) ran Clojure and SQLite inside CraftOS-PC. The sender committed two files and the second computer checked out revision 2 and replied with the version from the release. The combined ship command took about 88 seconds. This run deployed the same binary and arguments via the CrabCraft client API with the worker filename `cljw.wasm`. The current harness uses the equivalent YAML, which names the adapted file `cljw-cc.wasm`.
- [Direct command](wasmcraft-smoke.log) deployed the included YAML and tested a Clojure call inside CraftOS-PC. A single evaluation from a warm worker took about 39 seconds.
- [Previous comparison](jvm.log) ran the same full suite with the older JVM adapter.
- [Tiny-CLJ experiment](tiny-clj-smoke.log) ran a separate experimental, reduced Tiny-CLJ module. It could evaluate addition but did not have the core forms required by Crab VCS. This module is not part of the package.

## Recorded benchmark

CraftOS-PC 2.8.3 ran three fresh worlds in sequence using the same `cljw-cc.wasm`, WasmCraft, CrabCraft 0.3.0 and SQLite guest. Source and target were separate emulated computers. The Lua app was 208 bytes and its version file was 2 bytes. Each configuration produced the same five SQLite revisions and eight checked-out files. The program on the target returned v1 through v4 over Rednet.

| Seconds on the sender | [One-shot](command-benchmark.log) | [Session, reload library](reload-benchmark.log) | [Session, reuse library](session-benchmark.log) |
|---|---:|---:|---:|
| Register to ready | 12.06 | 43.71 | 42.17 |
| Install schema | 45.39 | 7.50 | 7.21 |
| Init project | 46.52 | 3.35 | 0.32 |
| Ship 1 | 97.30 | 6.15 | 0.68 |
| Ship 2 | 84.60 | 4.83 | 0.72 |
| Ship 3 | 81.98 | 6.29 | 0.65 |
| **Median ship** | **84.60** | **6.15** | **0.68** |
| Standalone commit | 40.81 | 4.67 | 0.41 |
| Standalone deploy | 48.35 | 2.47 | 0.17 |
| Registration through first live reply | 201.28 | 60.73 | 50.40 |

A persistent interpreter alone reduced median ship time by 92.7% (13.8×). Reusing the VCS definitions as well reduced it by 99.2% (124.4×). Including cold Clojure setup, the first working release arrived about 4× sooner. The two session modes take longer to reach ready because the interpreter starts before the worker accepts a request. These are small, single-target emulator measurements. Larger projects, new named sessions and actual Minecraft servers may have different costs.

Run `python3 compare.py command-benchmark.log session-benchmark.log` from this directory to recalculate the speedups from the bundled logs. Substitute `reload-benchmark.log` for the session-only comparison. See [benchmark instructions](#benchmarking-commit-and-deploy) to reproduce the tests.

## Runtime choices

| CLJ_ENGINE | Execution on computer 4 |
|---|---|
| `wasi` (default) | A test worker forwards the complete Clojure script through a file queue to the original `runtime/cljw.wasm` in Node's WASI host. The JVM is not involved. |
| `wasmcraft` | A released CrabCraft worker runs `runtime/cljw-cc.wasm` directly in the emulator. All application execution stays inside CraftOS-PC. The Python driver configures the machines and collects logs. |
| `session` | The same in-emulator guest and released worker with the bundled session provider installed as `picatlib`. The worker gets an exact copy of `vcs.clj` unless `CV_CACHE=off`. |
| `jvm` | Legacy test adapter using `relay.clj`. It checks the library source, reads the plan arguments as EDN and accepts one fixed application. This mode needs Java and a Clojure classpath. |

Use only trusted test code and assets. The Node WASI mode runs the supplied script. HTTP is disabled in the test world, but Node's WASI host is not a sandbox for untrusted input.

## Linux setup

Use Python 3.9+, CraftOS-PC and Node 22+ for the default suite. From the Crab VCS project root (`tools/crab-vcs/` in a CrabCraft checkout), create an empty asset directory and obtain the published bundles. The checksums in this directory identify the exact files used in the recorded test. If a newer release differs, check the version before using it.

```sh
export ASSETS="$(mktemp -d)"
for file in crb.lua crblib.lua gateway.lua worker.lua sqlite.json sqlite.wasm
do
  curl -fL "https://github.com/r33drichards/crabcraft/releases/download/v0.3.0/$file" -o "$ASSETS/$file"
done
curl -fL https://github.com/r33drichards/wasmcraft/releases/latest/download/wasmcraft.lua -o "$ASSETS/wasmcraft.lua"
sums="$PWD/test/craftos/SHA256SUMS"
(cd "$ASSETS" && sha256sum -c "$sums")
export CRAFTOS="$(command -v craftos)"
python3 test/craftos/run.py
```

For the upstream [CraftOS-PC 2.8.3 Linux AppImage](https://github.com/MCJack123/craftos2/releases/tag/v2.8.3), an alternative is to extract the verified image using `./CraftOS-PC.x86_64.AppImage --appimage-extract` and point `CRAFTOS` at the absolute path to `squashfs-root/AppRun`. This is the configuration used in the recorded run.

## Test commands

```sh
# Full two-client, two-target suite with the original WASI guest
python3 test/craftos/run.py

# Direct execution inside CraftOS-PC, using the adapted module
CLJ_ENGINE=wasmcraft CV_SUITE=smoke python3 test/craftos/run.py
CLJ_ENGINE=wasmcraft CV_SUITE=ship python3 test/craftos/run.py

# Named sessions and the full two-client deployment test, both inside CraftOS-PC
CLJ_ENGINE=session CV_SUITE=sessions python3 test/craftos/run.py
CLJ_ENGINE=session CV_SUITE=full python3 test/craftos/run.py

# Optional comparison with JVM Clojure
CLJ_ENGINE=jvm CLJ_CP="$(clojure -Spath)" python3 test/craftos/run.py
```

The smoke test checks that the generated Clojure client gets 42 back from the gateway. The ship test installs the schema, initializes a project and ships an application to another computer, then asks the deployed program to report the version from a file in its checkout. The full test includes the rollback, failure and reboot checks. `CLJW_WASM` can override the bundled guest. Avoid running the unadapted module in WasmCraft, which lacks atomic instructions.

The runner prints the unique state directory and exits nonzero on failure. It leaves a combined `result.log`, individual `computer/<id>/trace` files and the SQLite database under `computer/1/slot1/`. Each timestamp is local uptime, which resets when computer 3 reboots. The errors for cross-project checkout, stale edits, missing files, bad startup and an unavailable target are intentional assertions.

## Benchmarking commit and deploy

With the same `ASSETS` and `CRAFTOS` settings as above, run these commands from the project root, one at a time. No external interpreter or relay participates in any benchmark. Each run creates a new world with an empty SQLite database. The first configuration uses the command worker and its built-in transpile cache. The second keeps Clojure running and reuses the VCS library. The third keeps Clojure running and reloads the VCS library for each request.

```sh
CLJ_ENGINE=wasmcraft CV_SUITE=benchmark python3 test/craftos/run.py >command.log
CLJ_ENGINE=session CV_SUITE=benchmark CV_CACHE=on python3 test/craftos/run.py >session.log
CLJ_ENGINE=session CV_SUITE=benchmark CV_CACHE=off python3 test/craftos/run.py >reload.log
python3 test/craftos/compare.py command.log session.log
python3 test/craftos/compare.py command.log reload.log
```

Pass two stopped world directories in place of the two log paths to also check SQLite integrity, revision history and the exact contents of all eight checked-out files. The runner prints the directory after `State` in each log.

The timer uses computer 2's `os.clock()` around each CLI invocation. The sender installs the schema, initializes project `mining` and then runs three `cv ship` commands. It resubmits a small Lua version server and a changing `version.txt` on every release. The remote agent checks out each new revision from SQLite, replaces the previous app and acknowledges startup. The fourth release measures `cv commit` and `cv deploy` individually. Each live version check over Rednet happens after the command timer stops. The comparison requires all four replies in order. Standalone timings are single observations.

The registration-to-first-reply interval starts at the management client's deployment confirmation. It includes Clojure placement, interpreter startup, client generation, schema installation, project initialization, the first ship and its live probe. The gateway and SQLite already run at that point. The measured deploy target starts a Lua app. A first Clojure job in a new agent session also needs to start its own interpreter.

The `sessions` suite exercises persistent definitions, multiline and multi-read scripts, empty guest stdin, syntax and runtime errors, isolation and reset. The `full` suite in session mode also verifies that the deployed Clojure job leaves its result only in the target's named session.
