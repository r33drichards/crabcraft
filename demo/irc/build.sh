#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p build
python3 prepare.py "${INSPIRCD:-../../../inspircd}"
sdk=../../guest/hello-cpp/gen
zig c++ -target wasm32-wasi -mexec-model=reactor -mno-simd128 \
  -fno-exceptions -fno-rtti -std=c++17 -Oz -Wl,--export-memory \
  -Ibuild -I"$sdk" main.cpp "$sdk/crab.cpp" -o build/irc.wasm
{
  echo 'local crab=(function()'
  cat ../../dist/crblib.lua
  echo
  echo 'end)()'
  cat client.lua
} >build/chat.lua
cp irc.json irc.yml build/
