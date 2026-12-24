import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { inflateRawSync } from 'node:zlib';
import { capabilities } from 'bend-wasm/compiler';
import { compileCrabcraft } from '../src/crabcraft.mjs';

const {BEND_BRIDGE_ROOT: pkg, BEND_ROOT: root, BENDTT: kernel} = process.env;
const example = name => fileURLToPath(new URL('../examples/' + name, import.meta.url));
const full = pkg && join(pkg, 'bend-full.wasm');
const skip = (!full || !existsSync(full)) && 'set BEND_BRIDGE_ROOT to a built full package';

function load() {
  const bytes = readFileSync(full);
  const compact = join(pkg, 'bend-full.deflate');
  if (existsSync(compact)) assert.deepEqual(inflateRawSync(readFileSync(compact)), bytes);
  const module = new WebAssembly.Module(bytes);
  assert.deepEqual(WebAssembly.Module.imports(module), []);
  const api = new WebAssembly.Instance(module).exports;
  assert.deepEqual(Object.keys(api).sort(), ['bend_alloc', 'bend_compile', 'memory']);
  assert.ok(api.bend_alloc(262144));
  assert.equal(api.bend_alloc(262145), 0);
  return (mode, request) => {
    const data = Buffer.from(JSON.stringify({mode, ...request}));
    const ptr = api.bend_alloc(data.length);
    assert.ok(ptr);
    Buffer.from(api.memory.buffer).set(data, ptr);
    const out = api.bend_compile(ptr, data.length);
    assert.ok(out);
    const mem = Buffer.from(api.memory.buffer);
    const length = mem.readUInt32LE(out);
    assert.ok(out + 4 + length <= mem.length);
    return JSON.parse(mem.toString('utf8', out + 4, out + 4 + length));
  };
}

test('full QuickJS Wasm compiler handles independent requests in one instance', {skip}, async t => {
  const run = load();
  const proof = {
    file: 'PROOF.bend',
    source: 'import ./LAWS.bend as L\ndef L.exact():\n  {==}\n',
    files: {'LAWS.bend': 'import Base\nlaw exact:\n  {U32.add(20,22) == 42 : U32}\n'},
  };

  await t.test('full Base, local imports, normalization and compiled function calls', () => {
    const project = {
      source: 'import Base\nimport ./lib/text.bend as Text\n'
        + 'def main() -> String:\n  String.concat(["a", Text.flip("🦀b")])\n',
      files: {'lib/text.bend': 'import Base\ndef flip(x: String) -> String:\n  String.reverse(x)\n'},
    };
    assert.deepEqual(run('eval', project), {text:'"ab🦀"'});
    const call = {...project, entry:'lib/text:flip', args:['Hello 🦀']};
    assert.deepEqual(run('call', call), {value:'🦀 olleH', text:'"🦀 olleH"'});
    const io = {source:'import Base\ndef main() -> IO(Unit):\n  IO.print("hello")\n'};
    assert.match(run('eval', io).error, /IO/);
    assert.match(run('call', io).error, /IO|pure Bend export/);
    assert.match(run('call', {...call, args:[]}).error, /expects 1/);
    assert.deepEqual(run('call', project), {value:'ab🦀', text:'"ab🦀"'});
  });

  await t.test('law fills stay local and proof failures cannot return kernel input', () => {
    assert.equal(run('check', proof).checked, true);
    const valid = run('verdict', proof);
    assert.deepEqual(Object.keys(valid), ['text']);
    assert.match(valid.text, /LAWS\.exact : /);
    assert.deepEqual(run('bendtt', proof), {text:valid.text, oos:[]});
    const errors = [
      [{...proof, source:'import Base\n'}, /must import .\/LAWS\.bend/],
      [{...proof, source:'import .\/LAWS.bend as L\n'}, /1 TODO/],
      [{source:'import Base\n@unsafe\ndef lie() -> {1n == 0n : Nat}:\n  lie()\n'}, /@unsafe: lie/],
      [{source:'import Base\ndef bad() -> {1n == 0n : Nat}:\n  {==}\n'}, /expected : 1n[\s\S]*observed : 0n/],
      [{source:'import Base\ndef external() -> IO(Unit):\n  import "./fake.js"\n'}, /Foreign/],
    ];
    for (const [request, why] of errors) {
      for (const mode of ['check', 'verdict']) {
        const result = run(mode, request);
        assert.deepEqual(Object.keys(result), ['error']);
        assert.match(result.error, why);
      }
    }
    const partial = {source:'type Void is Type:\n  V{x: Void}\ndef refl(~x: Void) -> {x == x : Void}:\n  {==}\n'};
    assert.match(run('bendtt', partial).oos[0], /no model/);
    assert.match(run('verdict', partial).error, /out of scope/);
    assert.deepEqual(run('verdict', proof), valid);
  });

  await t.test('native BendTT checks the exact Wasm elaboration', {skip: !kernel && 'set BENDTT'}, t => {
    const {text} = run('verdict', proof);
    const dir = mkdtempSync(join(tmpdir(), 'crab-proof-'));
    t.after(() => rmSync(dir, {recursive:true, force:true}));
    const path = join(dir, 'proof.bendtt');
    const verify = source => {
      writeFileSync(path, source);
      const result = spawnSync(kernel, [path], {encoding:'utf8', timeout:30_000});
      if (result.error) throw result.error;
      return result;
    };
    const pass = verify(text);
    assert.equal(pass.status, 0, pass.stdout + pass.stderr);
    assert.equal(pass.stdout.trim(), 'ALL PROOFS CHECK');
    const changed = text.replace('== U32.lit42 : U32', '== U32.lit20 : U32');
    assert.notEqual(changed, text);
    const fail = verify(changed);
    assert.notEqual(fail.status, 0);
    assert.match(fail.stdout + fail.stderr, /SOME PROOFS FAIL/);
  });

  await t.test('Wasm emits the pinned C, JS and module sources byte for byte', {skip: !root && 'set BEND_ROOT'}, async () => {
    capabilities(root, null);
    const B = await import(pathToFileURL(join(root, 'bend2/bend.ts')));
    const Comp = await import(pathToFileURL(join(root, 'bend2/comp.ts')));
    const path = example('answer.bend');
    const book = B.book_nil();
    await B.book_load(book, path, '', new Map());
    B.book_valid(book);
    const request = {source:readFileSync(path, 'utf8')};
    assert.equal(run('c', request).text, Comp.compile_book(book));
    assert.equal(run('js', request).text, Comp.js_book(book));
    assert.equal(run('mjs', request).text, Comp.js_lib(book, true));
  });

  await t.test('graph reactors still match the original CrabCraft backend', {skip: !root && 'set BEND_ROOT'}, async () => {
    for (const name of ['pipeline', 'bloom']) {
      const path = example(name + '.bend');
      const source = readFileSync(path, 'utf8');
      const graph = JSON.parse(readFileSync(example(name + '.json'), 'utf8'));
      const expected = await compileCrabcraft(root, path, {name, graph});
      const got = run('reactor', {source, name, graph});
      assert.ok(got.bytes, got.error);
      assert.deepEqual(Uint8Array.from(got.bytes), expected.wasm);
      assert.equal(got.config.schema, expected.schema);
      assert.equal(got.wit, expected.wit);
      assert.equal(got.manifest, expected.manifest);
    }
  });
});
