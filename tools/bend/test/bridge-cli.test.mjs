import assert from 'node:assert/strict';
import test from 'node:test';
import { spawnSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { crabSchema } from '../src/crab-schema.mjs';

const repo = fileURLToPath(new URL('..', import.meta.url));
const { BEND_BRIDGE_ROOT: bridge, WASMCRAFT_ROOT: wasm } = process.env;
const crab = process.env.CRABCRAFT_ROOT || join(repo, '../..');
const skip = !bridge || !wasm ? 'set BEND_BRIDGE_ROOT and WASMCRAFT_ROOT' : false;

test('the packaged ComputerCraft compiler builds and runs Bend offline through its Lua API and CLI',
  { skip }, t => {
    const root = mkdtempSync(join(tmpdir(), 'bend-bridge-'));
    t.after(() => rmSync(root, { recursive: true, force: true }));
    mkdirSync(join(root, 'disk'));
    mkdirSync(join(root, 'new-directory'));
    const copy = (from, name, to = name) => copyFileSync(join(from, name), join(root, to));
    copy(wasm, 'dist/wasmcraft.lua', 'wasmcraft');
    copy(crab, 'dist/crblib.lua', 'crblib.lua');
    copy(bridge, 'compiler.wasm', 'disk/compiler.wasm');
    for (const file of ['bend.lua', 'bend-cli.lua', 'bend-files.lua', 'kernel.bend', 'single.json', 'batch.json']) copy(bridge, file);
    if (existsSync(join(bridge, 'compiler.deflate'))) {
      copy(bridge, 'compiler.deflate', 'disk/compiler.deflate');
      copy(bridge, 'inflate.lua');
    }
    for (const file of ['answer.bend', 'pipeline.bend', 'pipeline.json']) copy(join(repo, 'examples'), file);
    const run = spawnSync(process.env.LUA || 'lua5.4', [join(repo, 'test/bridge-cli.lua')],
      {cwd: root, encoding: 'utf8', timeout: 120_000});
    if (run.error) throw run.error;
    assert.equal(run.status, 0, run.stdout + run.stderr);
    assert.match(run.stdout, /Bridge CLI OK/);

    // Verify the package's output independently with Node's Wasm runtime.
    const path = ext => join(root, 'outdir', 'kernel.' + ext);
    const api = crabSchema({name: 'kernel', mode: 'scalar', inputs: ['x']});
    assert.equal(readFileSync(path('yml'), 'utf8'), api.manifest);
    assert.equal(readFileSync(path('wit'), 'utf8'), api.wit);
    assert.equal(readFileSync(path('json'), 'utf8'), api.schema);
    const reactor = new WebAssembly.Instance(new WebAssembly.Module(readFileSync(path('wasm')))).exports;
    const start = reactor.crab_schema();
    const length = new DataView(reactor.memory.buffer).getUint32(start, true);
    assert.equal(Buffer.from(reactor.memory.buffer, start + 4, length).toString(), api.schema);
  });
