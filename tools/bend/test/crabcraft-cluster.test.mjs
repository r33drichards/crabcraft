import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const cwd = fileURLToPath(new URL('..', import.meta.url));
const root = process.env.BEND_ROOT;
const crab = process.env.CRABCRAFT_ROOT || resolve(cwd, '../..');
const wasm = process.env.WASMCRAFT_ROOT;
const skip = !root || !wasm ? 'set BEND_ROOT and WASMCRAFT_ROOT' : false;

test('CrabCraft gateway and warm WasmCraft workers', { skip }, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'bend-crabcraft-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const env = { ...process.env, CRABCRAFT_ROOT: resolve(crab), WASMCRAFT_ROOT: resolve(wasm) };
  function run(command, args) {
    const result = spawnSync(command, args, { cwd, env, encoding: 'utf8', timeout: 60_000 });
    if (result.error) throw result.error;
    assert.equal(result.status, 0, result.stdout + result.stderr);
    return result.stdout;
  }
  function build(name, source, ...extra) {
    run(process.execPath, ['bin/bend-crabcraft.mjs', 'build', 'examples/' + source + '.bend',
      '--bend-root', resolve(root), '--out', join(dir, name), ...extra]);
  }
  for (const name of ['traversal', 'kernel', 'filter', 'map-reduce']) build(name, name);
  build('answer', 'answer', '--entry', 'main');
  build('fib', 'fib', '--entry', 'fib');
  build('bloom', 'bloom', '--graph', 'examples/bloom.json');
  const lua = process.env.LUA || 'lua5.4';
  await t.test('YAML deployment and typed calls via two simulated workers', () => {
    const output = run(lua, ['test/crabcraft-cluster.lua', dir]);
    assert.match(output, /PASS: 7 warm reactors, 2 workers, 21 routed calls/);
  });
  await t.test('automatic sharding, concurrent dispatch and global joins via three workers', () => {
    build('pipeline', 'pipeline', '--graph', 'examples/pipeline.json');
    build('product', 'pipeline', '--entry', 'product', '--name', 'product');
    for (const [name, inputs, steps] of [
      ['permutation', ['values', 'dest', 'query'], [
        {id: 'table', op: 'scatter', inputs: ['values', 'dest']},
        {id: 'result', op: 'gather', inputs: ['table', 'query']}
      ]],
      ['prefix', ['x'], [{id: 'result', op: 'scan', combine: 'mul', inputs: ['x']}]]
    ]) {
      const graph = join(dir, name + '.json');
      writeFileSync(graph, JSON.stringify({ inputs, steps, output: 'result' }));
      build(name, 'kernel', '--name', name, '--graph', graph);
    }
    const output = run(lua, ['test/crabcraft-distributed.lua', dir]);
    assert.match(output, /PASS: automatic distribution across three workers/);
  });
});
