import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makePlan } from 'bend-wasm/plan';
import { compileReactor } from '../src/crab-reactor.mjs';
import { crabSchema } from '../src/crab-schema.mjs';

test('Bendnet distributes real Wasm to live workers and handles packet loss and bad input', t => {
  const cwd = fileURLToPath(new URL('..', import.meta.url));
  const dir = mkdtempSync(join(tmpdir(), 'bendnet-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const plan = makePlan({ functions: {kernel: {
    params: ['x'], body: {op: 'var', name: 'x'}, recursion: 'none',
  }}});
  const api = crabSchema({name: 'test', mode: 'scalar', inputs: plan.inputs});
  writeFileSync(join(dir, 'small.wasm'), compileReactor(plan, api));
  // Pad the JSON with insignificant whitespace for a multi-packet reactor.
  writeFileSync(join(dir, 'large.wasm'), compileReactor(plan, {...api, schema: api.schema + ' '.repeat(9000)}));
  const run = spawnSync(process.env.LUA || 'lua5.4', ['test/bendnet.lua', dir],
    {cwd, encoding: 'utf8', timeout: 10_000});
  if (run.error?.code === 'ENOENT' && !process.env.LUA) return t.skip('set LUA or install lua5.4');
  if (run.error) throw run.error;
  assert.equal(run.status, 0, run.stdout + run.stderr);
  assert.match(run.stdout, /Bendnet OK/);
});
