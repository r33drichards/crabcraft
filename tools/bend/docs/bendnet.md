# Send compiled Bend reactors to ComputerCraft workers

`bend.deploy` uses [Bendnet](../bridge/cc/bendnet.lua) to copy a compiled reactor
from the compiler computer to every live [CrabCraft](crabcraft.md) worker. The
gateway handles discovery and deployment as usual. The compiler sends the Wasm
bytes directly over rednet. Workers load the local file through CrabCraft's
`file:` URL support. No HTTP server or runtime download is needed.

## Set up the workers

Use an isolated modem network with trusted computers. Each worker needs a
direct rednet route to the compiler as well as a route to the gateway. Run
`id` on the compiler computer to find its computer ID.

1. Start the standard gateway. The following example uses gateway name `gw`
   and compiler ID `4`.
2. On **each** worker, put [bend-worker.lua](../bridge/cc/bend-worker.lua)
   and [bendnet.lua](../bridge/cc/bendnet.lua) at the filesystem root next to
   the stock `worker` or `worker.lua` and its WasmCraft runtime.
3. From the root, start the wrapper on each worker.

```text
bend-worker.lua gw --slots 1 --compiler 4
```

The wrapper runs the original worker alongside a listener using
`parallel.waitForAny`. It passes the gateway and slot options through to the
worker. To start automatically, put this line in the worker's `startup.lua`.

```lua
shell.run("bend-worker.lua", "gw", "--slots", "1", "--compiler", "4")
```

The wrapper requires a compiler ID unless you explicitly choose `--open` for
isolated tests. Rednet IDs can be spoofed. The ID filter reduces accidental
uploads and provides no authentication. Only grant access to computers you
trust to supply executable Wasm. The worker checks the reactor header, section
layout, exports and checksum. These checks cannot establish the safety or
validity of arbitrary Wasm instructions.

## Publish and run

On the compiler computer, follow the [compiler installation guide](computercraft.md#install),
including `bendnet.lua` and `cluster.lua` for worker access. With
[examples/kernel.bend](../examples/kernel.bend) in the same directory, run
the following Lua program.

```lua
local bend = require("bend")
local source = assert(fs.open("kernel.bend", "rb"))
local artifact = bend.compile(source.readAll(), {name="kernel"})
source.close()
local pool, transfer = bend.deploy(artifact, "gw", {
  transfer = {timeout=3, retries=2}
})
print("Installed", transfer.installed, "Reused", transfer.reused)
local values = pool.process({x={1,2,3,4}})
print(table.concat(values, ", ")) -- 10, 13, 16, 19
pool.remove()
```

For a custom deployment, call the transfer library before placing replicas.

```lua
local net = require("bendnet")
local filename = net.filename(artifact.wasm)
local report = net.publish("gw", filename, artifact.wasm)
local url = "file:" .. filename
```

`publish` uses the stock `crblib.client` or standalone `client` to get a
snapshot of live workers. It returns `workers` (count), `workerIds` (sorted),
`installed` and `reused` only when all have acknowledged. This includes busy
workers because CrabCraft can place replicas on them when slots free up.
`maxWorkers` limits placement. It has no effect on file distribution.
Run `bend.deploy` again if a new worker joins before placing replicas on it.

## Limits and recovery

- The maximum file size is 256 KiB. The sender waits for an acknowledgement
  after each 4 KiB chunk. The optional fourth argument to `publish` controls
  the per-attempt timeout in seconds (default 3, maximum 30) and extra retries
  per chunk (default 2, maximum 5). In `bend.deploy` these options live under
  `transfer`, independently of gateway and pool timeouts.
- Each worker buffers one transfer. Idle transfers expire after 60 seconds.
  Send one build at a time. A missing acknowledgement, worker rejection or
  empty worker list raises an error before placement. Check the worker wrapper,
  trusted ID, disk space and modem range, then retry. Workers that completed
  the previous transfer keep their files.
- Only filenames of the form `bend-<16 lowercase hex digits>.wasm` are accepted.
  Two rolling checksums derive the name from the reactor bytes. On a repeat
  publish, the worker compares the complete upload to the existing file and
  reuses it only if the bytes match. A different file at that path raises an
  error. The checksums serve deduplication and accidental corruption detection.
- New files are written to `.<filename>.part`, read back, then moved into place.
  After a power loss, inspect any stale partial file and remove it while the
  wrapper is stopped. `pool.remove()` removes replicas. Cached reactor files
  remain on disk until you delete them. Keep files referenced by active
  deployments.

After [setup](../README.md#setup), run the transfer tests from `tools/bend`
with `LUA=lua5.4 node --test test/bendnet.test.mjs`.
They use real compiler-generated reactors and simulate packet loss, corrupt
input and disk failure without a game installation.
