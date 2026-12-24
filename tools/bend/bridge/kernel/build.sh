#!/usr/bin/env bash
# Build with the official Lean v4.34.0 release and an activated Emscripten SDK.
set -euo pipefail
: "${BEND_ROOT:?set BEND_ROOT to the pinned bendlang/bend checkout}"
here="$(cd "$(dirname "$0")" && pwd)"
out="${1:-build/bridge}"
prefix="$(lean --print-prefix)"
sdk="$(em-config EMSCRIPTEN_ROOT)"
if [[ "$(lean --short-version)" != 4.34.0 ]]; then
  echo "Expected Lean v4.34.0" >&2
  exit 1
fi
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
cp "$BEND_ROOT/bend2/bendtt.lean" "$tmp/bendtt.lean"
(
  cd "$tmp"
  echo '776bfba6f08e9cbebb26fb3d43fa892b80d1d74b0a57698db4bc5d6b5db5b567  bendtt.lean' | sha256sum -c -
  # Compile the entire unmodified source, including all proofs.
  lean -c bendtt.c bendtt.lean
)

# Use Lean's ordinary allocator path with a request-scoped malloc. Keep
# changes local to this build, including the copy of Lean's config header.
mkdir -p "$tmp/include/lean"
sed '/^#define LEAN_MIMALLOC/d' "$prefix/include/lean/config.h" > "$tmp/include/lean/config.h"
flags=(-Oz -DNDEBUG -Dmalloc=bendtt_arena -I"$tmp/include" -I"$prefix/include")
emcc "${flags[@]}" -c "$tmp/bendtt.c" -o "$tmp/bendtt.o"
emcc "${flags[@]}" -c "$here/runtime.c" -o "$tmp/runtime.o"
for module in Init/Prelude Init/GetElem Init/Data/List/Basic Init/Data/String/Defs Init/Data/ByteArray/Basic Init/Data/Ord/Basic; do
  name="${module//\//_}"
  lean --root="$prefix/src/lean" -c "$tmp/$name.c" "$prefix/src/lean/$module.lean"
  emcc "${flags[@]}" -c "$tmp/$name.c" -o "$tmp/$name.o"
done
emcc -Oz --no-entry -sSTANDALONE_WASM=1 -sINITIAL_MEMORY=33554432 -sSTACK_SIZE=1048576 \
  -sFILESYSTEM=0 "$tmp"/*.o -o "$tmp/bendtt.wasm"
node --input-type=module - "$tmp/bendtt.wasm" <<'JS'
import fs from 'node:fs';
import assert from 'node:assert/strict';
const m = new WebAssembly.Module(fs.readFileSync(process.argv[2]));
assert.deepEqual(WebAssembly.Module.imports(m), []);
const w = new WebAssembly.Instance(m).exports;
for (const [input, expected] of [['x : <a> = .a', 1], ['x : <a> = .b', 0], ['y : <b> = .b', 1]]) {
  new Uint8Array(w.memory.buffer).set(Buffer.from(input), w.bendtt_alloc(input.length));
  assert.equal(w.bendtt_check(), expected);
}
JS
mkdir -p "$out"
cp "$tmp/bendtt.wasm" "$here/bendtt.lua" "$out/"
cp "$prefix/LICENSE" "$out/LICENSE-Lean.txt"
cp "$prefix/LICENSES" "$out/LICENSES-Lean.txt"
cp "$BEND_ROOT/LICENSE" "$out/LICENSE-Bend.txt"
cp "$sdk/LICENSE" "$out/LICENSE-Emscripten.txt"
cp "$sdk/system/lib/libc/musl/COPYRIGHT" "$out/LICENSE-musl.txt"
cp "$sdk/system/lib/compiler-rt/LICENSE.TXT" "$out/LICENSE-compiler-rt.txt"
echo "BendTT kernel and loader in $out"
