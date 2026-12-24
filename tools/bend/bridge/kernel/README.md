# BendTT for ComputerCraft

`bendtt.wasm` checks the UTF-8 **BendTT book** produced by Bend's
`safe_emit`. For a verdict on a `.bend` file, use the full compiler and
`bend-cli verdict proof.bend`. A source-level verdict also requires the
frontend to check the source and the elaborator to cover every definition.
Passing a partial book to the kernel checks only the definitions it contains.

With `wasmcraft`, `bendtt.lua` and `bendtt.wasm` installed on the computer,
Lua callers can check multiple books sequentially.

```lua
local check = require("bendtt").load()
assert(check("A : *1 = <a, b>\nx : A = .a\np : {x == .a : A} = {==}"))
local ok, why = check("x : <a> = .b")
assert(ok == false)
print(why)
```

`load(path)` uses the supplied path or looks for `bendtt.wasm` on the
computer first, then `/disk/bendtt.wasm`. Use a trusted kernel and runtime.
A rejected book returns `false, diagnostic`. A missing module, runtime trap
or resource failure raises an error. Discard a trapped instance.

## Build

Run host commands from `tools/bend`. Complete the [project setup](../../README.md#setup)
and activate Emscripten 5.0.7. Put the official
[Lean 4.34.0](https://github.com/leanprover/lean4/releases/tag/v4.34.0)
release's `bin` directory on `PATH`. Keep its bundled headers, Lean sources
and licenses together. The script uses Bash and `sha256sum`. The complete
`bridge/build.sh` package build already includes this step.

```sh
bridge/kernel/build.sh build/kernel-checker
export BEND_BRIDGE_ROOT="$PWD/build/kernel-checker"
node --test bridge/kernel/kernel.test.mjs
```

Set `WASMCRAFT_ROOT` and `LUA` as in the
[Lua setup](../../docs/crabcraft.md#lua-cluster) to run the same cases on
WasmCraft. For exact comparison with the official native CLI, set `BENDTT`
to its executable path before running the test. To build that CLI separately,
use the same Lean release in a new directory.

```sh
mkdir -p build/native-bendtt
cp "$BEND_ROOT/bend2/bendtt.lean" build/native-bendtt/
(cd build/native-bendtt && lean -c bendtt.c bendtt.lean && leanc -O3 -DNDEBUG bendtt.c -o bendtt)
export BENDTT="$PWD/build/native-bendtt/bendtt"
node --test bridge/kernel/kernel.test.mjs
```

The tests use the upstream elaborator for the example programs and proofs
of addition commutativity and append length. They also try a modified proof
statement, duplicate names, non-descending recursion, a repeated affine use
and malformed syntax, then check another valid book on the same instance.

## What runs in Wasm

1. The build checks the source digest and compiles the entire pinned
   [bendtt.lean](https://github.com/bendlang/bend/blob/4f99f4c19e1a91fd4c3a9377363d580171d4d40c/bend2/bendtt.lean),
   including its proofs, with `lean -c`. It compiles six standard library
   modules from the same Lean release. The upstream checkout stays untouched.
2. Emscripten links the generated `Book.parse` and `Book.check` entry points
   used by the native CLI. Dead code elimination drops the file-based CLI
   and unrelated declarations. The parser, checker, evaluator and termination
   test are all Lean-generated code.
3. [runtime.c](runtime.c) supplies memory, closure calls, strings, array
   operations and failure handling for that code. It uses Lean's object
   layout and scalar operations. The string hash selects buckets in the
   generated hash map. Keys compare by their bytes. The module imports
   nothing, and WasmCraft runs it in transpile mode.

The ABI accepts at most 262,144 bytes. Call `bendtt_alloc(n)`, write the
input there and call `bendtt_check()`. A result of 1 means success. For 0,
read `bendtt_error_len()` UTF-8 bytes from `bendtt_error()`. The next
allocation resets the arena and invalidates the previous result.

The port uses 32 MiB of fixed linear memory, including a 1 MiB C stack.
It reclaims allocations between checks, so an expensive book can exhaust
the arena even when its text fits. The runtime traps on unsupported closure
shapes or natural numbers beyond Lean's 31-bit scalar range. WasmCraft's
Lua tables and generated code need additional host memory. Lean checks
the original proofs at build time. The custom runtime and Wasm engine
remain part of the trusted execution environment.

Keep the generated Lean, Bend, Emscripten, musl and compiler-rt license
and attribution files with redistributed builds.
