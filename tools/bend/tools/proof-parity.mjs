// Run explicitly after building both the full package and native BendTT.
// A fresh compiler per file mirrors CraftOS shell invocations.
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { capabilities } from 'bend-wasm/compiler';
import { checkFile } from '../src/check.mjs';

const { BEND_ROOT, BEND_BRIDGE_ROOT: pkg, BENDTT } = process.env;
assert(pkg && BENDTT, 'Set BEND_ROOT, BEND_BRIDGE_ROOT and BENDTT');
const {root} = capabilities(BEND_ROOT, null);
const dir = join(root, 'tests/proof');
const read = name => readFileSync(join(dir, name), 'utf8');
const image = name => new WebAssembly.Module(readFileSync(join(pkg, name)));
const compiler = image('bend-full.wasm'), kernel = image('bendtt.wasm');

function portable(file) {
  const files = {};
  // The only imports in this pinned directory are in its LAWS/PROOF pair.
  if (file === 'LAWS.bend' || file === 'PROOF.bend') {
    for (const path of ['app/greet.bend', 'app/main.bend', 'LAWS.bend']) {
      if (path !== file) files[path] = read(path);
    }
  }
  const input = Buffer.from(JSON.stringify({file, source: read(file), files, mode: 'verdict'}));
  const c = new WebAssembly.Instance(compiler).exports;
  const p = c.bend_alloc(input.length);
  assert(p, file + ' exceeds compiler input limit');
  const mem = Buffer.from(c.memory.buffer);
  mem.set(input, p);
  const result = c.bend_compile(p, input.length);
  assert(result, file + ' returned no reply');
  const reply = JSON.parse(mem.toString('utf8', result + 4, result + 4 + mem.readUInt32LE(result)));
  if (reply.error) {
    if (/out of memory|memory and recursion limits|stack overflow/i.test(reply.error)) return 'limit';
    return 'rejected';
  }
  const bytes = Buffer.from(reply.text);
  assert(bytes.length);
  const k = new WebAssembly.Instance(kernel).exports;
  const address = k.bendtt_alloc(bytes.length);
  assert(address);
  new Uint8Array(k.memory.buffer).set(bytes, address);
  const ok = k.bendtt_check();
  assert(ok === 0 || ok === 1);
  return ok ? 'accepted' : 'rejected';
}

const report = {accepted: [], rejected: [], limit: []};
for (const file of readdirSync(dir).filter(f => f.endsWith('.bend')).sort()) {
  const result = portable(file);
  if (result !== 'limit') {
    let native = 'accepted';
    try {
      await checkFile(root, join(dir, file), true);
    } catch (error) {
      if (error instanceof RangeError || /BendTT infrastructure|machine stack|out of memory/i.test(String(error))) throw error;
      native = 'rejected';
    }
    assert.equal(result, native, file);
  }
  report[result].push(file);
}
console.log(JSON.stringify(report, null, 2));
assert(report.accepted.length && report.rejected.length);
assert.deepEqual(report.limit, ['model_order.bend', 'nat_literal_unfolds.bend']);
