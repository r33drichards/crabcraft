#!/bin/sh
set -eu
cd "$(dirname "$0")"
sh build.sh
engine=$(cd "${WASMCRAFT:-../../../wasmcraft}" && pwd)
cp "$engine/dist/wasmcraft.lua" build/wasmcraft
cp ../../dist/gateway.lua ../../dist/worker.lua ../../dist/crb.lua build/
cd build
java -cp "$engine/vendor/Cobalt-0.7.3.jar" "$engine/tools/CobaltRunner.java" ../sim.lua
