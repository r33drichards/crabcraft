# Two-client IRC demo

A warm C++ reactor keeps client sessions and a channel membership per session.
The ComputerCraft client uses the schema-driven proxy to call `connect()` and
`exchange(id, line)`. An empty line polls for queued messages once a second
while idle. The editor continues accepting keystrokes during requests.

**Use only on a trusted test network.** IDs are sequential and unauthenticated.
Anyone with invocation access can act as another session. Direct messages have
no confidentiality guarantee. State disappears on restart. There are 16
sessions and 16 queued lines per session, with oldest dropped on overflow.
Use /quit to free a slot. Abandoned sessions have no timeout.

## Build and run the cluster test

Use Python 3, Zig 0.14.1 and JDK 21. From the CrabCraft repository root,
with sibling checkouts of InspIRCd and wasmcraft, run

```sh
git clone -b insp4 https://github.com/r33drichards/inspircd.git ../inspircd
git clone https://github.com/r33drichards/wasmcraft.git ../wasmcraft
git -C ../wasmcraft checkout --detach bebb0f7c2d13ed9ed2f14bd0efd3484180d5aad9
sh demo/irc/test.sh
```

Set INSPIRCD and WASMCRAFT to absolute checkout paths for other layouts.
Use `sh demo/irc/build.sh` to build without Java or wasmcraft.

The test boots the bundled gateway, worker, deployment CLI and two clients
on Cobalt 0.7.3. The harness simulates Rednet, time, disks and terminals.
It checks routing through the worker, terminal output, editing during chat,
nickname collisions, private messages, leaving, rejoining and disconnecting.
Virtual time does not measure in-game performance or model radio loss.

## Try it on ComputerCraft

With modems attached, put these files at each computer's root and run from there.

- Gateway with `dist/gateway.lua` runs `gateway gateway`.
- Worker with `dist/worker.lua`, `build/wasmcraft` and `build/irc.wasm` runs
  `worker gateway --slots 1`. Put irc.wasm on every eligible worker.
  The test copies wasmcraft into build. For a build-only install copy
  wasmcraft's dist/wasmcraft.lua as wasmcraft.
- Deployment computer with `dist/crb.lua`, `build/irc.yml` and `build/irc.json`
  runs `crb deploy irc.yml`. Check `crb ls` for running.
- Two clients with `build/chat.lua` run `chat Alice #cc gateway` and
  `chat Bob #cc gateway`. Type text and press Enter. Try `/msg Bob hello`,
  `/names`, `/nick Alicia`, `/part`, `/join #other`, `/help` and `/quit`.

Here build means demo/irc/build and dist is at the repository root.

## Source boundaries

prepare.py extracts the tokenizer, ASCII comparisons, name validators and
non-tag RFC parsing path from [InspIRCd](https://github.com/r33drichards/inspircd/tree/5d28cc2f527080e07efffe40fa0ad1853f96eee8)
under GPL-2.0-only. It replaces configuration with fixed limits and removes
logging and flood penalties. The reactor uses custom command handling and
routing. It has no TCP listener, daemon loop or dynamic modules. Keep the
upstream license and corresponding sources available when distributing builds.
The WIT, resolved schema and dispatch bindings are maintained by hand.
