import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import test from 'node:test';
import { crabSchema } from '../src/crab-schema.mjs';
import { compileReactor, MAX_ITEMS } from '../src/crab-reactor.mjs';
import { makePlan } from 'bend-wasm/plan';

const variable = name => ({ op: 'var', name });
const literal = value => ({ op: 'const', value });
const functions = {
  kernel: { params: ['v'], body: { op: 'add', args: [variable('v'), literal(1)] } },
  odd: { params: ['v'], body: { op: 'and', args: [variable('v'), literal(1)] } },
  last: { params: ['a', 'b', 'c', 'd'], body: variable('d') }
};
const columns = ['x', 'otherColumn', 'type', 'z'];
const stages = [
  { name: 'stage-1', inputs: columns, output: 'out', steps: [
    { op: 'map', id: 'out', inputs: columns, fn: 'last' }
  ] },
  { name: 'stage-2', inputs: ['x'], output: 'out', steps: [
    { op: 'map', id: 'next', inputs: ['x'], fn: 'kernel' },
    { op: 'scan', id: 'out', inputs: ['next'], combine: 'add' }
  ] },
  { name: 'stage-3', inputs: ['x'], output: 'out', steps: [
    { op: 'filter', id: 'out', inputs: ['x'], fn: 'odd' }
  ] },
  { name: 'stage-4', inputs: ['x'], output: 'out', steps: [
    { op: 'reduce', id: 'out', inputs: ['x'], fn: 'kernel', combine: 'add' }
  ] }
];
const word = n => n < 128 ? [n] : [128 | (n & 127), ...word(n >>> 7)];
const list = xs => [...word(xs.length), ...xs.flatMap(word)];

function fixture(mode = 'scalar') {
  const closed = { params: [], body: literal(42) };
  const plan = makePlan({ functions: { ...functions, closed } }, {
    entry: mode === 'nullary' ? 'closed' : 'kernel',
    graph: mode === 'vector' ? stages[3] : undefined
  });
  if (mode === 'vector') plan.arrayInputs = ['x'];
  const api = crabSchema({ name: 'calc', mode, inputs: plan.broadcast ? [] : plan.inputs,
    reduce: mode === 'vector', stages });
  const wasm = compileReactor(plan, api, stages);
  const module = new WebAssembly.Module(wasm);
  assert.deepEqual(WebAssembly.Module.imports(module), []);
  const guest = new WebAssembly.Instance(module).exports;
  assert.deepEqual(Object.keys(guest).sort(), ['crab_alloc', 'crab_invoke', 'crab_schema', 'memory']);
  const mem = Buffer.from(guest.memory.buffer);
  function read(ptr) {
    return mem.subarray(ptr + 4, ptr + 4 + mem.readUInt32LE(ptr));
  }
  function write(data) {
    const ptr = guest.crab_alloc(data.length);
    mem.set(data, ptr);
    return [ptr, data.length];
  }
  function call(name, args = []) {
    const addr = Buffer.from('crab:calc/compute@0.1.0#' + name);
    const reply = [...read(guest.crab_invoke(...write(addr), ...write(args)))];
    assert.equal(read(guest.crab_schema()).toString(), api.schema);
    return reply;
  }
  return { api, wasm, call };
}

test('one warm guest handles mixed stage shapes and the original entry points', () => {
  const { call } = fixture();
  assert.deepEqual(call('run', [4]), [0, 5]);
  assert.deepEqual(call('stage-1', [1, 4, 1, 5, 1, 6, 1, 7]), [0, ...list([7])]);
  assert.deepEqual(call('stage-2', list([1, 2, 3])), [0, ...list([2, 5, 9])]);
  assert.deepEqual(call('stage-3', list([1, 4, 9, 2, 9])), [0, ...list([1, 9, 9])]);
  assert.deepEqual(call('stage-4', list([3, 4])), [0, 9]);
  assert.deepEqual(call('stage-3', list([])), [0, 0]);
  assert.deepEqual(call('stage-4', list([])), [0, 0]);
  assert.deepEqual(call('process', list([1, 2])), [0, ...list([2, 3])]);
  assert.deepEqual(call('run', [7]), [0, 8]);
});

test('stage capacity includes wider inputs, resets after errors, and keeps the schema intact', () => {
  const { call } = fixture();
  const column = list(Array(MAX_ITEMS).fill(0xffffffff));
  const all = Array(4).fill(column).flat();
  assert.deepEqual(call('stage-1', all), [0, ...column]);
  assert.equal(call('stage-1', [1, 0, 0, 0, 0])[0], 1);
  assert.equal(call('stage-1', [0])[0], 1);
  assert.equal(call('stage-2', word(MAX_ITEMS + 1))[0], 1);
  assert.deepEqual(call('stage-1', [0, 0, 0, 0]), [0, 0]);
  assert.deepEqual(call('stage-4', list([0xffffffff])), [0, 0]);
});

test('stages accept ragged chunks independently of the main Array and nullary signatures', () => {
  const vector = fixture('vector'), closed = fixture('nullary');
  const three = list([1, 2, 3]);
  assert.equal(vector.call('process', three)[0], 1);
  assert.deepEqual(vector.call('stage-4', three), [0, 9]);
  assert.deepEqual(vector.call('stage-2', three), [0, ...list([2, 5, 9])]);
  assert.deepEqual(vector.call('process', list([1, 2])), [0, 5]);
  assert.deepEqual(closed.call('stage-3', three), [0, ...list([1, 3])]);
  assert.deepEqual(closed.call('run'), [0, 42]);
});

test('stage schemas expose normalized ordered names, result shapes, and a matching deployment URL', () => {
  const { api } = fixture();
  const methods = JSON.parse(api.schema).interfaces[0].functions;
  assert.deepEqual(Object.keys(methods), ['run', 'process', ...stages.map(s => s.name)]);
  assert.deepEqual(methods['stage-1'].params.map(p => p.name), ['x', 'other-column', 'type', 'z']);
  assert.equal(methods['stage-3'].result, 0);
  assert.equal(methods['stage-4'].result, 'u32');
  assert.equal(api.url, 'file:calc.wasm');
  const remote = crabSchema({ name: 'calc', mode: 'nullary', stages, baseUrl: 'https://example.org/bin' });
  assert.equal(remote.url, 'https://example.org/bin/calc.wasm');
  assert.ok(remote.manifest.includes('wasm: ' + remote.url + '\n'));
  for (const name of ['run', 'process', 'stage-1', 'stage 9']) {
    assert.throws(() => crabSchema({ name: 'calc', mode: 'nullary', stages: [...stages, { ...stages[0], name }] }),
      /stage name/);
  }
});

const tools = process.env.WASM_TOOLS;
test('wasm-tools validates stage modules and resolves their WIT exactly', { skip: !tools }, () => {
  for (const mode of ['nullary', 'scalar', 'vector']) {
    const { api, wasm } = fixture(mode);
    execFileSync(tools, ['validate'], { input: wasm });
    const resolved = execFileSync(tools, ['component', 'wit', '--json'], { input: api.wit });
    assert.equal(api.schema, JSON.stringify(JSON.parse(resolved)));
  }
});
