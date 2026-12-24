# QuickJS compiler snapshot

The build embeds a JavaScript bundle that defines the synchronous function
`globalThis.compile(jsonString)` in a standalone Wasm module. The supplied
[compact bundle](../compiler.mjs) preloads selected Base definitions. The
[full bundle](../full.mjs) snapshots all of the checked Base library,
Bend's C and JavaScript emitters and the BendTT elaborator. A ComputerCraft host still decodes and instantiates the module,
but skips initializing QuickJS, evaluating the bundle and parsing Base.

## Build the snapshot alone

Use Bash, Git, Node 22.18+ with TypeScript stripping, esbuild and an activated
Emscripten SDK. Tested with Node 24.22.3, esbuild 0.27.3 and emcc 5.0.7
(`263db4cffa6f9fc2ec514a70abac81362ea41849`). Follow the
[project setup](../../README.md#setup) once for npm dependencies and the
clean Bend checkout. Run the commands below in `tools/bend` with
`BEND_ROOT` set. For a complete package with Lua programs, compressed
image and license files, use the
[package build](../../docs/computercraft.md#build-the-compiler-image) instead.

```sh
export QUICKJS_ROOT="$PWD/../../../quickjs"
git clone https://github.com/bellard/quickjs.git "$QUICKJS_ROOT"
git -C "$QUICKJS_ROOT" checkout 6daaa0f12ac4614ffe81376f6f86cc962d4693e7
mkdir -p build/snapshot
node bridge/bundle.mjs build/snapshot/compiler.js
bridge/quickjs/build.sh "$QUICKJS_ROOT" build/snapshot/compiler.js build/snapshot/compiler.wasm
```

Only run this build on trusted bundles. Rebuild after changing the compiler,
Base declarations or C runtime. The input bundle can be up to 8 MiB, subject
to the available heap.

## How it works

1. `build.sh` compiles pinned QuickJS and the C bridge. The fixed 64 MiB
   linear memory includes a 2 MiB stack. The bridge supplies an empty
   environment, a fixed clock and a failing file close. It has no imports.
   The build enables allocation size tracking through emmalloc so QuickJS
   can account for cyclic objects when scheduling garbage collection.
2. Node runs the initial module and calls `bend_init` once. QuickJS retains
   the compiler function and its environment, drops the input buffer and
   runs garbage collection.
3. `snapshot.mjs` checks that the sole Wasm global is the restored stack
   pointer. It preserves code and function indices, replaces active data
   segments with the initialized memory image and skips long zero runs.
   It drops setup exports and compares all memory bytes after reloading
   the finished module. This transformation assumes the Emscripten layout
   checked by the script.

## Host interface

The compact request limit is 65,536 bytes. The full image accepts up to
262,144 bytes. Write UTF-8 JSON including any escaping at the address returned by `bend_alloc(byteLength)`. Then call
`bend_compile(address, byteLength)`. A nonzero result points to a four-byte
little-endian unsigned length followed by that many UTF-8 JSON bytes.
A zero pointer means allocation or argument failure. Copy the reply before
the next compile. Reuse a single instance for sequential requests only.
The full image supports `check`, `verdict`, `eval`, `call`, `c`, `js`,
`mjs`, `bendtt` and the default `reactor` mode. The `verdict` request
prepares the complete BendTT book after dependency and scope checks.
**Only the separate [kernel](../kernel/README.md) can confirm the proof.**
The Lua client checks the kernel result. The full client keeps the
snapshot pages as immutable Lua strings and drops the memory writes
after each request. A trap invalidates the instance.

When using WasmCraft, read long replies in chunks to stay below Lua's
argument limit in `memory:loadstr`.

## Redistribution

Include QuickJS's `LICENSE` (MIT) with distributed binaries. Include the
upstream Bend `LICENSE` (Apache-2.0) and preserve applicable notices.
The bundle adapts the Bend checker by removing the Node loader and
TypeScript annotations. Include the Lean license and notices with the
full package. Retain applicable SDK
runtime notices, including Emscripten's `LICENSE`,
`system/lib/libc/musl/COPYRIGHT` and `system/lib/compiler-rt/LICENSE.TXT`
from the Emscripten tree.
