# Crab VCS

When using a CrabCraft checkout, run the commands in this guide from `tools/crab-vcs/` unless they are for a ComputerCraft computer.

Share small Clojure and ComputerCraft text projects through a single CrabCraft SQLite workload. Each project gets a main branch, immutable numbered snapshots, history, branches and tags. Clients can read a revision, compare two trees, check out a copy, or restore an earlier tree as a new revision. This is a custom version store. Git remotes, Git objects and automatic merges are outside its scope.

[Clojure WASM runtime](runtime/README.md) · [ComputerCraft setup](#run-from-computercraft) · [Commit and deploy](#commit-and-deploy-over-rednet) · [Session benchmarks](test/craftos/README.md#recorded-benchmark)

## Choose your Clojure runtime

- **For repeated commits and deployments** use [persistent sessions](runtime/README.md#persistent-clojure-sessions). A shared interpreter keeps the Clojure planner warm across clients. A separate named session can run Clojure jobs for each deployment target.
- **For one-shot calls inside CraftOS-PC** use [cljw-cc.wasm](runtime/cljw-cc.wasm) with [clojure.yml](cc/clojure.yml). This single-threaded build of ClojureWasm 1.15.9 works with the released WasmCraft Lua engine. It is slow to start and needs more disk space than a default ComputerCraft computer. See the [installation guide](runtime/README.md#deploy-in-craftos-pc).
- **On a WASI host** use the original [cljw.wasm](runtime/cljw.wasm). To test it locally with Node 22+, run `echo '(println (+ 20 22))' | node --no-warnings runtime/run.mjs` from the extracted folder.
- **On a JVM** use the optional JDBC demo below. ComputerCraft clients do not require Java.

On CraftOS-PC 2.8.3 a two-file `cv ship` to one Rednet target took a median **0.68 seconds** with a warm session and matching `vcs.clj`, **6.15 seconds** with the session alone, and **84.60 seconds** in command mode. The first live response including Clojure setup took 50.40 seconds with library reuse. [Timings, limitations and logs](test/craftos/README.md#recorded-benchmark)

## Try it on your desktop

From the extracted directory, use the Clojure CLI with Java 17 or later.

```sh
clojure -M:local demo.clj
clojure -M:test
```

The demo uses an in-memory database. For persistent projects start `clojure -M:local` and try this on a new database.

```clojure
(require '[crab.vcs :as vcs] '[crab.local :as local])
(def conn (java.sql.DriverManager/getConnection "jdbc:sqlite:projects.db"))
(def exec (local/jdbc-exec conn))
(vcs/install! exec)
(def cv (partial vcs/call exec))

(def base (cv :init "mining" "Alex"))
(cv :init "factory" "Sam")
(def saved (cv :commit "mining" "main" base "Alex" "Set depth"
               {"src/miner.clj" "(def depth 12)\n"}))
(cv :projects)
(cv :checkout "mining" saved)
(cv :log "mining" "main")
(.close conn)
```

On the next run, open the same database, recreate the functions and use `(cv :head "mining" "main")` to find the current revision. Keep the revision you actually checked out as your base while editing.

## Run from ComputerCraft

Use a **trusted network**. The standard SQLite workload accepts arbitrary SQL. Anyone able to invoke it can read or change every project. Both Clojure modes run source code supplied by clients. Project names and authors provide organization only. Use a dedicated workload and keep backups of the stopped worker's volume, including `crab.db`. The database lives on that disk and does not follow a rescheduled workload.

1. Start the [CrabCraft gateway and worker](https://github.com/r33drichards/crabcraft#in-game-quickstart). Use one SQLite workload for all clients. If you already have one, skip deployment. Otherwise copy `cc/sqlite.yml` onto the client and run `crb deploy sqlite.yml`.
2. For persistent sessions, follow the [session installation](runtime/README.md#persistent-clojure-sessions) and continue at step 3. For the one-shot runtime, give a second worker a local copy of `runtime/cljw-cc.wasm`. With that worker providing the free slot, run `crb deploy clojure.yml` from a computer with [the manifest](cc/clojure.yml). Wait for both workloads to show as running in `crb ls`. You can also use an existing command workload that evaluates a complete script on stdin and returns clean stdout. It must support multiple forms, namespaces, clojure.string and the core forms in `src/crab/vcs.clj`.
3. On each client copy the Lua files from `cc/` and `src/crab/vcs.clj` into the root directory together with the two generated clients. Run the following in that directory. Substitute the actual workload names on the left, keeping the output filenames. Use the same gateway for all clients.

```sh
crb gen clojure clojure_client.lua
crb gen sqlite sqlite_client.lua
cv install
cv projects
```

`cv install` creates the schema once per shared database. It is safe to repeat. After generating clients, you can test evaluation in the ComputerCraft Lua prompt with `print(require("clojure_client")("(println 123)"))`. Look for 123. If a runtime uses a reactor or a different input format, adapt the `require("clojure_client")(source ...)` line in `cv.lua` to its evaluation API. The script expects a response starting with `CVSQL `. No JVM or JDBC dependency is used by the bridge.

### Work from two computers

These numbers assume an empty database. Always use the revision printed by the preceding command. IDs are global across all projects. Run commits from the directory containing the files, using an absolute path to the CLI if needed.

```sh
cv init mining Alex
cv init factory Sam
cv commit mining main 1 Alex "First miner" miner.clj
cv tag mining stable 3
```

On the second computer, copy the snapshot into a **new** directory. Edit the local copy before committing.

```sh
cv head mining main
cv checkout mining 3 work
cd work
edit miner.clj
/cv commit mining main 3 Sam "Dig deeper" miner.clj
/cv diff mining 3 4
/cv log mining main
```

Here `/cv` assumes the CLI was installed in the root. If Alex also commits against revision 3 after Sam, SQLite rejects Alex's stale write. Alex can inspect `cv diff mining 3 4`, check out 4 into another folder, reconcile the edits and commit against 4. Do not blindly retry with the newest ID. If a request times out, check the log before retrying.

```sh
cv branch mining experimental 4 Alex
cv branches mining
cv tags mining
cv files mining 4
cv read mining 4 miner.clj
cv restore mining main 4 3 Alex "Return to stable"
```

`cv commit` accepts several relative files followed by an optional `--delete path1 path2`. Omitted files are unchanged. Checkout refuses existing directories and writes no running startup files outside the requested folder. A disk error can leave a partial copy. Review files before running them.

## Commit and deploy over Rednet

Use `cv ship` to commit and deploy together, or `cv deploy` to select an existing revision. The target fetches a snapshot from the same SQLite workload and starts the selected program. A normal `cv commit` only saves the revision.

### Setup

1. Install the client files and generate both clients on each sending and receiving computer as described above. Put `cv.lua`, `cv-agent.lua`, `cv-deploy.lua`, `vcs.clj`, `clojure_client.lua`, `sqlite_client.lua` and `crblib` in the root directory of each. The generated clients can also fetch `crblib` on first use with HTTP enabled.
2. On the sending computer, run `id` and note its numeric ID. The examples use 2.
3. On a target with a modem run `cv-agent miner 2` for command mode or `cv-agent miner 2 clojure` for session mode. On a second target run `cv-agent spare 2`. For startup after reboot, include `shell.execute("/cv-agent", "miner", "2")` in the first target's startup script and use the other name on the second. In session mode, include the extra `"clojure"` argument on both. The agent runs in the foreground. Use distinct names. Each target is dedicated to the first project successfully deployed to it.
4. Use only trusted computers and reviewed programs. The sender ID filter is not authentication. Rednet does not authenticate its messages. Deployed Lua code runs with the target computer's full ComputerCraft permissions.

### Example

On the sender, create `app.lua` in your project directory. This example reads a relative file, then answers Rednet queries.

```lua
local f = assert(fs.open(shell.resolve("version.txt"), "r"))
local version = f.readAll()
f.close()
while true do
  local sender = rednet.receive("app-query")
  rednet.send(sender, version, "app-version")
end
```

Create `version.txt` containing `v1`. In the following example, revision 5 is the checked-out base from the previous walkthrough. Replace the numbers with the IDs your commands returned. The arguments after the target list are files to commit, so include the entry file if it is new or changed.

```sh
cv ship mining main 5 Alex "Publish" app.lua miner,spare app.lua version.txt
cv status mining miner,spare
```

Edit `version.txt` to say `v2`, then try a staged rollout. Here only `miner` gets the new version.

```sh
cv commit mining main 6 Alex "Upgrade" version.txt
cv deploy mining 7 app.lua miner
cv status mining miner,spare
cv rollback mining miner
```

For a Clojure job, create `task.clj` containing `(println (+ 20 22))` and ship it from the current branch head.

```sh
cv ship mining main 7 Alex "Run task" task.clj spare task.clj
```

### Execution and failure behavior

- A Lua entry runs on the target with the release directory as its working directory. The agent acknowledges a successful first yield or normal completion. Long-running programs must yield. A failure after startup changes status to `stopped`. Check application health separately.
- A Clojure entry runs once per launch. With the session workload argument, the agent uses a persistent interpreter named `agent-<computer ID>`. Without it, the agent uses the generated client, which always calls the default interpreter. Only the entry source is sent for evaluation. Sibling files on the target are not mounted into the remote evaluator. The agent appends a completion marker, displays stdout on the target and reports `stopped` after a successful job. On reboot the agent starts the active Lua entry again and skips completed Clojure jobs.
- A stale base stops `ship` before deployment. A successful commit remains in history even if deployment fails. Target updates are sequential and independent. A missing entry or immediate startup error leaves the old app selected. An unavailable target produces a nonzero exit and a per-target report. Check `cv status` before retrying a timed-out request.
- Rollback switches to the previous local release without moving the branch head. It restarts that entry and can repeat a Clojure job. It cannot reverse external effects. Keep application data separate from the release. Old checkouts remain under `/cv-releases`. When freeing space, preserve both manifests and their referenced directories.
- This deploys project files to ComputerCraft agents. The underlying SQLite and Clojure workloads are still managed separately with CrabCraft.

## Use from Clojure

The portable file is [src/crab/vcs.clj](src/crab/vcs.clj). Supply a function `exec` that accepts one SQL string and returns a vector of row vectors, raising errors on SQL or network failure. Call `(vcs/install! exec)` followed by `(def cv (partial vcs/call exec))`. With a native CrabCraft binding, invoke the [SQLite guest](https://github.com/r33drichards/crabcraft/blob/master/guest/sqlite-c/main.c) at `crab:sqlite/db@0.1.0#exec`, unwrap the WIT result, decode the successful JSON and return its `rows`. A runtime without outgoing calls can use the Lua bridge above. It sends the library and one expression to Clojure, then sends the resulting SQL to SQLite.

| Clojure call after the function name | Result |
|---|---|
| `:projects` | Project names |
| `:init p author` | Initial revision on main |
| `:branches p`, `:tags p` | Map from name to revision |
| `:head p branch` | Current revision or nil |
| `:commit p branch base author message changes` | New revision. The changes map pairs paths with text or nil for deletion |
| `:branch p name source author` | New branch revision with source as its parent |
| `:tag p name revision` | Tagged revision. Tag names cannot be reused in a project |
| `:files p revision`, `:read p revision path` | Paths or one file's content. A missing file returns nil |
| `:checkout p revision` | Map from path to text |
| `:diff p before after` | Map from changed path to added, modified or deleted |
| `:log p branch` | Newest first with id, parent, author and message |
| `:restore p branch base source author message` | New revision with the source tree and base as its parent |

A rejected write throws an exception with `:type :rejected`. Each write is one SQL statement with a conditional insert. A trigger applies the file changes and deduplicates identical content in the same transaction. Branch heads come from the newest row for that project and branch. No transaction stays open between RPCs.

## Limits and verification

Use small NUL-free text files and relative paths. Each checkout returns an entire snapshot in one reply. Large messages, long histories, WASM memory and disk quotas can limit practical project size. Snapshots share file contents but store their own path lists. There is no garbage collection or user authentication.

The automated suite checks desktop SQLite, simultaneous writers and optionally the actual SQLite WASM guest using Node 22+ with WASI. For the latter, run from this directory on a machine with Node and Clojure installed.

```sh
curl -fL https://github.com/r33drichards/crabcraft/releases/latest/download/sqlite.wasm -o sqlite.wasm
CRAB_SQLITE_WASM="$PWD/sqlite.wasm" clojure -M:test
```

The [full persistent-session run](test/craftos/session-full.log) passed the two-client and two-target tests with ClojureWasm and SQLite both inside CraftOS-PC. [Named session tests](test/craftos/sessions.log) verified persistence across calls, error recovery, isolation and reset. A new Clojure job session has a cold start cost. The first `.clj` ship to a fresh target session took 34.76 seconds in the full test.

The packaged [Rednet test](test/craftos/README.md) ran in CraftOS-PC 2.8.3 with the released CrabCraft 0.3.0 gateway, SQLite 3.53.2 WASM worker, two development clients and two deployment targets. One client also became a target. The [original recorded run](test/craftos/result.log) includes the expected rejection cases. For that run the command worker forwarded Clojure source to the original ClojureWasm guest on a Node WASI host. The [direct command check](test/craftos/wasmcraft-smoke.log) ran the adapted guest inside a second standard CrabCraft worker without a JVM or Node. The [direct ship test](test/craftos/wasmcraft-ship.log) exercised schema installation, project creation, commit, remote checkout and Lua application startup with both ClojureWasm and SQLite running inside CraftOS-PC. The remote application answered `from-wasm`. The ship command took about 88 seconds. Performance and compatibility in Minecraft may differ.
