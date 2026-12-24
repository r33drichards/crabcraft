#!/usr/bin/env bash
# Build on a development machine once. Only the output files go in-game.
set -euo pipefail
: "${BEND_ROOT:?set BEND_ROOT to the pinned bendlang/bend checkout}"
: "${QUICKJS_ROOT:?set QUICKJS_ROOT to the pinned bellard/quickjs checkout}"
here="$(cd "$(dirname "$0")" && pwd)"
out="${1:-build/bridge}"
sdk="$(em-config EMSCRIPTEN_ROOT)"
tmp="$(mktemp -d)"
trap 'rm -f "$tmp/compiler.js" "$tmp/full.js"; rmdir "$tmp"' EXIT
mkdir -p "$(dirname "$out")"
mkdir "$out"
node "$here/bundle.mjs" "$tmp/compiler.js"
node "$here/bundle.mjs" "$tmp/full.js" --full
"$here/quickjs/build.sh" "$QUICKJS_ROOT" "$tmp/compiler.js" "$out/compiler.wasm" "$tmp/full.js" "$out/bend-full.wasm"
node --input-type=module - "$out" <<'JS'
import fs from 'node:fs';
import { deflateRawSync } from 'node:zlib';
for (const name of ['compiler', 'bend-full']) {
  const file = process.argv[2] + '/' + name;
  fs.writeFileSync(file + '.deflate', deflateRawSync(fs.readFileSync(file + '.wasm'), {level: 9}));
}
JS
cp "$here"/cc/*.lua "$out/"
{
  echo 'return function(config)'
  echo 'local bundled, lib = pcall(require, "crblib")'
  cat "$here/../src/crab-cluster.lua"
  echo
  echo 'end'
} > "$out/cluster.lua"
cp "$here/../examples/"{kernel,proof,greet}.bend "$out/"
"$here/kernel/build.sh" "$out"
echo '{"x":5}' > "$out/single.json"
echo '{"x":[1,2,3,4,5]}' > "$out/batch.json"
cp "$here/NOTICE.txt" "$out/"
cp "$BEND_ROOT/LICENSE" "$out/LICENSE-Bend.txt"
cp "$QUICKJS_ROOT/LICENSE" "$out/LICENSE-QuickJS.txt"
cp "$sdk/LICENSE" "$out/LICENSE-Emscripten.txt"
cp "$sdk/system/lib/libc/musl/COPYRIGHT" "$out/LICENSE-musl.txt"
cp "$sdk/system/lib/compiler-rt/LICENSE.TXT" "$out/LICENSE-compiler-rt.txt"
echo "ComputerCraft package in $out"
