import test from 'node:test';
import assert from 'node:assert/strict';
import { clusterClient, distribution } from '../src/crab-cluster.mjs';
import { crabSchema } from '../src/crab-schema.mjs';

const map = {id: 'm', op: 'map', fn: 'mix', inputs: ['x']};
const scan = {id: 's', op: 'scan', inputs: ['m'], combine: 'mul'};
const plan = steps => ({ inputs: ['x'], steps, output: steps.at(-1).id, arrayInputs: [] });

test('map chains and final scans, reductions and filters need one method per shard', () => {
  for (const step of [scan, { ...scan, op: 'reduce' },
    {id: 'f', op: 'filter', inputs: ['m'], fn: 'keep'}, { ...map, inputs: ['m'], id: 'z' }]) {
    const { stages, schedule, direct } = distribution(plan([map, step]));
    assert.deepEqual(stages, []);
    assert.deepEqual(schedule, [direct]);
    assert.equal(direct.method, 'process');
    assert.equal(direct.combine, step.combine);
    assert.equal(direct.op, step.op);
  }
});

test('nonterminal scans precede consumers and shared columns live through their last read', () => {
  const graph = plan([map, scan,
    {id: 'z', op: 'map', fn: 'f', inputs: ['s','s']},
    {id: 'r', op: 'reduce', fn: 'g', inputs: ['z','m'], combine: 'xor'}]);
  const { stages, schedule } = distribution(graph);
  assert.deepEqual(stages.map(s => s.inputs), [['x'], ['m'], ['s'], ['z','m']]);
  assert.deepEqual(stages[2].steps[0].inputs, ['s','s']);
  assert.deepEqual(schedule.map(s => s.method), stages.map(s => s.name));
  assert.deepEqual(schedule.map(s => s.release), [['x'], undefined, ['s'], ['m','z']]);
});

test('indexed stages rebase aliased operands into separate local columns', () => {
  for (const op of ['gather', 'scatter']) {
    const { stages, schedule } = distribution(plan([{ id: 'y', op, inputs: ['x','x'] }]));
    assert.deepEqual(stages[0].inputs, ['values','indices']);
    assert.deepEqual(stages[0].steps[0].inputs, stages[0].inputs);
    assert.deepEqual(schedule[0].inputs, ['x','x']);
    assert.deepEqual(schedule[0].release, ['x']);
    assert.ok(schedule[0].indexed);
  }
});

test('generated client isolates builds and URLs and embeds the original schema as data', () => {
  const graph = plan([map]);
  function generate(byte, baseUrl) {
    const name = 'my-guest';
    const api = crabSchema({ name, mode: 'scalar', inputs: ['x'], baseUrl });
    const lua = clusterClient(graph, { name, ...api }, Uint8Array.of(byte), distribution(graph));
    const match = lua.match(/decode\(\[(=+)\[(.*?)\]\1\]\)/);
    const config = JSON.parse(match[2]);
    assert.equal(config.url, api.url);
    assert.equal(config.schema, api.schema);
    assert.equal(config.methods.process, 'crab:my-guest/compute@0.1.0#process');
    assert.equal(config.maxItems, 4096);
    return config.prefix;
  }
  assert.equal(generate(1), generate(1));
  assert.notEqual(generate(1), generate(2));
  assert.notEqual(generate(1), generate(1, 'https://example.org/]=]/'));
});
