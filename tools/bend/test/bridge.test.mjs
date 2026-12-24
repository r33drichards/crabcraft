import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { inflateRawSync } from 'node:zlib';
import { compileCrabcraft } from '../src/crabcraft.mjs';

const { BEND_ROOT: root, BEND_BRIDGE_ROOT: pkg } = process.env;
const example = name => fileURLToPath(new URL('../examples/' + name, import.meta.url));
const read = name => readFileSync(example(name), 'utf8');

function instance() {
  const bytes = readFileSync(join(pkg, 'compiler.wasm'));
  assert.deepEqual(inflateRawSync(readFileSync(join(pkg, 'compiler.deflate'))), bytes);
  const module = new WebAssembly.Module(bytes);
  assert.deepEqual(WebAssembly.Module.imports(module), []);
  const api = new WebAssembly.Instance(module).exports;
  assert.deepEqual(Object.keys(api).sort(), ['bend_alloc', 'bend_compile', 'memory']);
  const mem = Buffer.from(api.memory.buffer);
  function compile(request) {
    const data = Buffer.from(typeof request === 'string' ? request : JSON.stringify(request));
    const ptr = api.bend_alloc(data.length);
    assert.ok(ptr);
    mem.set(data, ptr);
    const out = api.bend_compile(ptr, data.length);
    assert.ok(out);
    const n = mem.readUInt32LE(out);
    assert.ok(out + 4 + n <= mem.length);
    return JSON.parse(mem.toString('utf8', out + 4, out + 4 + n));
  }
  return { api, compile };
}

test('standalone compiler checks new source and isolates requests after errors',
  {skip: !pkg && 'set BEND_BRIDGE_ROOT to the built package'}, () => {
    const { api, compile } = instance();
    assert.equal(api.bend_alloc(65537), 0);
    assert.ok(api.bend_alloc(65536));
    assert.equal(api.bend_compile(0, 1), 0);
    assert.match(compile('{').error, /SyntaxError/);
    assert.match(compile({source:'import .\/private.bend'}).error, /Only import Base/);
    const program = body => 'import Base\n\ndef shifted(n: U32) -> U32:\n  ' + body + '\n';
    const build = body => compile({source:program(body), entry:'shifted', name:'probe'});
    assert.match(build('True{}').error, /expected : U32[\s\S]*observed : Bool/);
    const first = build('U32.add(n, 37)');
    assert.ok(first.bytes, first.error);
    assert.match(compile({source:program('n').replace('import Base', ''), entry:'shifted'}).error, /defined name/);
    assert.match(compile({source:read('kernel.bend'), entry:'shifted'}).error, /function shifted/);
    assert.match(compile({source:read('kernel.bend'), name:'INVALID'}).error, /kebab-case/);
    const second = build('U32.add(n, 38)');
    assert.notDeepEqual(first.bytes, second.bytes);
    assert.deepEqual(first, build('U32.add(n, 37)'));
    for (const [artifact, expected] of [[first, 42], [second, 43]]) {
      const reactor = new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(artifact.bytes))).exports;
      const mem = Buffer.from(reactor.memory.buffer);
      const addr = Buffer.from(artifact.config.methods.run);
      const fn = reactor.crab_alloc(addr.length);
      mem.set(addr, fn);
      const arg = reactor.crab_alloc(1);
      mem[arg] = 5;
      const ptr = reactor.crab_invoke(fn, addr.length, arg, 1);
      assert.equal(mem.readUInt32LE(ptr), 2);
      assert.deepEqual([...mem.subarray(ptr + 4, ptr + 6)], [0, expected]);
    }
  });

test('warm QuickJS snapshot matches the Node CrabCraft target byte for byte',
  {skip: (!pkg || !root) && 'set BEND_BRIDGE_ROOT and BEND_ROOT'}, async t => {
    const { compile } = instance();
    for (const name of ['kernel', 'answer', 'traversal', 'fork', 'fib', 'filter', 'map-reduce',
      'pipeline', 'bloom', 'countdown', 'filter-sum', 'bitmix']) {
      await t.test(name, async () => {
        const entry = name === 'fib' ? 'fib' : name === 'answer' ? 'main' : 'kernel';
        const graph = ['pipeline', 'bloom'].includes(name) ? JSON.parse(read(name + '.json')) : undefined;
        const file = name + '.bend';
        const request = {name, entry, graph, source:read(file)};
        const got = compile(request);
        assert.ok(got.bytes, got.error);
        const expected = await compileCrabcraft(root, example(file), {name, entry, graph});
        assert.deepEqual(Uint8Array.from(got.bytes), expected.wasm);
        assert.equal(got.config.schema, expected.schema);
        assert.equal(got.wit, expected.wit);
        assert.equal(got.manifest, expected.manifest);
        assert.deepEqual(got.config.methods, Object.fromEntries(expected.functions.map(f => [f.name, f.address])));
      });
    }
  });
