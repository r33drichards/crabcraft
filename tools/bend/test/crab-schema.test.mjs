import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import test from 'node:test';
import { crabSchema } from '../src/crab-schema.mjs';

const constant = { name: 'answer', mode: 'nullary' };
const scalar = { name: 'add-2', mode: 'scalar', inputs: ['lhs', 'rhs'] };
const vector = { name: 'compute', mode: 'vector', inputs: ['xs'] };
const reduce = { ...vector, name: 'sum', reduce: true };
const escaped = { ...scalar, name: 'world', inputs: ['firstName', 'first_name', 'type', '_', 'arg3'] };

test('nullary Crabcraft reactor exports only run with a primitive result', () => {
  const { wit, schema, functions, manifest } = crabSchema(constant);
  assert.deepEqual(functions, [{ name: 'run', address: 'crab:answer/compute@0.1.0#run' }]);
  assert.match(wit, /run: func\(\) -> u32;/);
  assert.deepEqual(JSON.parse(schema), {
    worlds: [{ name: 'answer', imports: {}, exports: { 'interface-0': { interface: { id: 0 } } }, package: 0 }],
    interfaces: [{ name: 'compute', types: {}, functions: {
      run: { name: 'run', kind: 'freestanding', params: [], result: 'u32' }
    }, package: 0 }],
    types: [],
    packages: [{ name: 'crab:answer@0.1.0', interfaces: { compute: 0 }, worlds: { answer: 0 } }]
  });
  assert.equal(manifest, 'name: answer\nwasm: file:answer.wasm\nkind: reactor\nschema: answer.json\n');
});

test('scalar and batched calls share parameter order and intern list<u32> once', () => {
  const { wit, schema, functions } = crabSchema(scalar);
  const resolved = JSON.parse(schema);
  const { run, process } = resolved.interfaces[0].functions;
  assert.deepEqual(functions.map(f => f.address), ['crab:add-2/compute@0.1.0#run', 'crab:add-2/compute@0.1.0#process']);
  assert.deepEqual(resolved.types, [{ name: null, kind: { list: 'u32' }, owner: null }]);
  assert.deepEqual(run.params, [{ name: 'lhs', type: 'u32' }, { name: 'rhs', type: 'u32' }]);
  assert.deepEqual(process.params, [{ name: 'lhs', type: 0 }, { name: 'rhs', type: 0 }]);
  assert.equal(process.result, 0);
  assert.match(wit, /process: func\(lhs: list<u32>, rhs: list<u32>\) -> list<u32>;/);
});

test('vector entry exports process only and reductions have a scalar result', () => {
  for (const spec of [vector, reduce]) {
    const { wit, schema, functions } = crabSchema(spec);
    assert.deepEqual(functions.map(f => f.name), ['process']);
    const { process } = JSON.parse(schema).interfaces[0].functions;
    assert.equal(process.params[0].type, 0);
    assert.equal(process.result, spec.reduce ? 'u32' : 0);
    assert.ok(wit.includes('process: func(xs: list<u32>) -> ' + (spec.reduce ? 'u32' : 'list<u32>') + ';'));
  }
});

test('WIT escapes reserved names and keeps normalized arguments distinct', () => {
  const { wit, schema, functions } = crabSchema(escaped);
  assert.match(wit, /^package crab:%world@0\.1\.0;/);
  assert.match(wit, /%type: u32/);
  assert.equal(functions[0].address, 'crab:world/compute@0.1.0#run');
  assert.deepEqual(JSON.parse(schema).interfaces[0].functions.run.params.map(p => p.name),
    ['first-name', 'first-name-arg', 'type', 'arg3', 'arg3-arg']);
});

test('manifest quotes YAML scalar names, validates URLs and joins both paths', () => {
  for (const name of ['true', 'false', 'null']) {
    assert.ok(crabSchema({ ...scalar, name }).manifest.startsWith('name: "' + name + '"\n'));
  }
  for (const baseUrl of ['https://example.com/dist', 'https://example.com/dist/']) {
    assert.equal(crabSchema({ ...constant, baseUrl }).manifest,
      'name: answer\nwasm: https://example.com/dist/answer.wasm\nkind: reactor\nschema: https://example.com/dist/answer.json\n');
  }
  for (const name of ['UPPER', 'a--b', '../x', 'x-', '2', 'a\n', 'a.b', '']) {
    assert.throws(() => crabSchema({ ...constant, name }), /kebab/);
  }
  for (const baseUrl of ['file:path', 'https://a/b#c', 'http://x?y', 'https://u:p@x', 'http://x\n', 'http://']) {
    assert.throws(() => crabSchema({ ...constant, baseUrl }), /base URL/);
  }
});

const tools = process.env.WASM_TOOLS;
test('Crabcraft resolved schemas match wasm-tools component wit --json', { skip: !tools }, () => {
  for (const spec of [constant, scalar, vector, reduce, escaped]) {
    const { wit, schema } = crabSchema(spec);
    const resolved = execFileSync(tools, ['component', 'wit', '--json'], { input: wit, encoding: 'utf8' });
    assert.equal(schema, JSON.stringify(JSON.parse(resolved)));
  }
});
