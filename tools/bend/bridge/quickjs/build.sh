#!/usr/bin/env bash
# Usage: build.sh QUICKJS_CHECKOUT compiler.js compiler.wasm [full.js full.wasm]
set -euo pipefail
pin=6daaa0f12ac4614ffe81376f6f86cc962d4693e7
if (( $# != 3 && $# != 5 )); then
  echo "usage: $0 QUICKJS_CHECKOUT compiler.js compiler.wasm [full.js full.wasm]" >&2
  exit 2
fi
here="$(cd "$(dirname "$0")" && pwd)"
qjs="$1"
if [[ "$(git -C "$qjs" rev-parse HEAD)" != "$pin" || -n "$(git -C "$qjs" status --porcelain)" ]]; then
  echo "Expected clean bellard/quickjs checkout at $pin" >&2
  exit 1
fi
tmp="$(mktemp -d)"
trap 'rm -f "$tmp/runtime.wasm" "$tmp/quickjs.c"; rmdir "$tmp"' EXIT
# QuickJS assumes that Emscripten malloc cannot report usable sizes.
# emmalloc can. Account for actual allocations so that cyclic terms from
# previous requests trigger GC before the fixed Wasm heap fills up.
python3 - "$qjs/quickjs.c" "$tmp/quickjs.c" <<'PYTHON'
from pathlib import Path
import sys
src = Path(sys.argv[1]).read_text()
old = "#elif defined(__EMSCRIPTEN__)\n    return 0;"
assert src.count(old) == 1, "unexpected QuickJS allocator"
Path(sys.argv[2]).write_text('#include <malloc.h>\n' + src.replace(
    old, "#elif defined(__EMSCRIPTEN__)\n    return malloc_usable_size((void *)ptr);"))
PYTHON
emcc -Oz --no-entry -DNDEBUG -D_GNU_SOURCE -DCONFIG_STACK_CHECK=1 \
  '-DCONFIG_VERSION="2026-06-04"' -sSTANDALONE_WASM=1 -sINITIAL_MEMORY=67108864 \
  -sSTACK_SIZE=2097152 -sMALLOC=emmalloc -sABORTING_MALLOC=0 -sFILESYSTEM=0 \
  -Wl,--wrap=__wasi_clock_time_get,--wrap=__wasi_fd_close \
  -Wl,--wrap=__wasi_environ_get,--wrap=__wasi_environ_sizes_get \
  -I"$tmp" -I"$qjs" "$here/bridge.c" "$here/quickjs-standalone.c" "$here/wasi.c" \
  "$qjs/libregexp.c" "$qjs/libunicode.c" "$qjs/cutils.c" "$qjs/dtoa.c" \
  -o "$tmp/runtime.wasm"
node "$here/snapshot.mjs" "$tmp/runtime.wasm" "$2" "$3"
if (( $# == 5 )); then
  node "$here/snapshot.mjs" "$tmp/runtime.wasm" "$4" "$5" --pages
fi
