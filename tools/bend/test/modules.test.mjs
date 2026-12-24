import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { capabilities } from 'bend-wasm/compiler';
import { portableChecker } from 'bend-wasm/frontend';
import { loadBook } from '../bridge/modules.mjs';

const cwd = fileURLToPath(new URL('..', import.meta.url));
const root = process.env.BEND_ROOT;
const skip = !root && 'set BEND_ROOT to the pinned checkout';
let checker;
async function setup() {
  capabilities(root, null);
  // Use the same filesystem-free checker as the QuickJS image.
  const source = Buffer.from(portableChecker(root)).toString('base64');
  const B = await import('data:text/javascript;base64,' + source);
  const base = B.book_nil();
  B.parse_book(base, '/', readFileSync(join(root, 'bend2/base.bend'), 'utf8'), '', Object.create(null));
  for (const k of base.order) base.tlds[k].b = true;
  B.book_valid(base);
  const check = request => {
    try {
      const {book, done} = loadBook(B, base, request);
      B.book_valid(book, done);
      return {book, done};
    } catch (err) {
      if (err?.$ === 'Err') throw Error(B.err_show(err));
      throw err;
    }
  };
  return {B, base, check};
}

test('ComputerCraft gathers only local dependencies and preserves the package on the wire', async t => {
  const result = spawnSync(process.env.LUA || 'lua5.4', ['test/modules.lua'], {cwd, encoding:'utf8'});
  if (result.error?.code === 'ENOENT' && !process.env.LUA) return t.skip('set LUA or install lua5.4');
  if (result.error) throw result.error;
  assert.equal(result.status, 0, result.stderr);
  const request = JSON.parse(result.stdout);
  assert.deepEqual(Object.keys(request.files).sort(), ['lib-a/client.bend', 'shared.bend']);
  if (root) {
    const {B, check} = await (checker ??= setup());
    const {book, done} = check(request);
    assert.deepEqual(book.order.slice(done), ['shared:bump', 'lib-a/client:answer', 'main']);
    assert.equal(B.term_show(B.term_lower(B.term_snf(book, book.tlds.main.v))), '42');
  }
});

test('portable loader matches the pinned on-disk Bend module checker', {skip}, async t => {
  const {B, base, check} = await (checker ??= setup());
  const upstream = await import(pathToFileURL(join(root, 'bend2/bend.ts')));
  const dir = join(root, 'tests/import');
  const read = file => readFileSync(join(dir, file), 'utf8');
  for (const [file, dependency] of [
    ['alias_file_name.bend', 'alias_lib.bend'],
    ['base_family_file.bend', 'Word.bend'],
    ['binder_named_def.bend', 'binder_named_def_lib.bend'],
    ['hyphen_dir.bend', 'has-hyphen/lib.bend'],
    ['tmpl_chain.bend', 'tmpl_chain_lib.bend'],
  ]) await t.test(file, async () => {
    const {book, done} = check({file, source: read(file), files: {[dependency]:read(dependency)}});
    const expected = upstream.book_nil();
    await upstream.book_load(expected, join(dir, file), '', new Map());
    upstream.book_valid(expected);
    assert.equal(done, base.order.length);
    assert.equal(book.hols, 0);
    assert.deepEqual(book.order, expected.order);
    assert.deepEqual(Object.keys(book.tlds).sort(), Object.keys(expected.tlds).sort());
    for (const name of book.order.slice(done)) {
      const def = book.tlds[name];
      for (const field of ['T', 'v']) if (def[field]) {
        const actual = B.term_key(B.term_lower(def[field]));
        const want = upstream.term_key(upstream.term_lower(expected.tlds[name][field]));
        assert.equal(actual, want, name + '.' + field);
      }
    }
  });
});

test('module aliases fill imported laws and enforce PROOF.bend sibling imports', {skip}, async () => {
  const {check} = await (checker ??= setup());
  const file = 'PROOF.bend';
  const files = {'LAWS.bend':'import Base\nlaw exact:\n  {U32.add(20,22) == 42 : U32}\n'};
  assert.throws(() => check({file, files, source:'import Base'}), /must import .\/LAWS\.bend/);
  const source = 'import ./LAWS.bend as L\n';
  const filled = check({file, files, source: source + 'def L.exact():\n  {==}\n'});
  assert.equal(filled.book.hols, 0);
  assert.deepEqual(filled.book.order.slice(filled.done), ['LAWS:exact', 'LAWS:exact']);
  assert.equal(check({file, files, source}).book.hols, 1, 'prior fill leaked into a new request');
});

test('Base visibility and specialization caches are isolated across requests', {skip}, async () => {
  const {base, check} = await (checker ??= setup());
  const source = 'import Base\nimport Base\ndef main() -> List<U32>:\n  List.map(~U32, ~U32, ~U32.inc, [1,2])';
  const a = check({source}), b = check({source});
  assert.equal(a.done, base.order.length);
  assert.equal(a.book.order.length, base.order.length+1);
  assert.notEqual(a.book.tlds['U32.inc'], b.book.tlds['U32.inc']);
  assert.equal(a.book.tmps['List.map'].size, 1);
  assert.notEqual(a.book.tmps['List.map'], b.book.tmps['List.map']);
  assert.equal(base.tmps['List.map'], undefined);
  assert.equal(check({source:'type Only is Data:\n  Here{}'}).done, 0);
  assert.throws(() => check({source:'def main() -> U32:\n  7'}), /U32/);
});

test('imports refuse invalid aliases, cycles, foreign bodies and paths outside the project', {skip}, async () => {
  const {check} = await (checker ??= setup());
  const load = (source, files = {}) => check({source, files});
  assert.throws(() => load('import ./x.bend'), /as <Name>/);
  assert.throws(() => load('import ./missing.bend as M'), /no such file: missing.bend/);
  assert.throws(() => load('import ./x.bend as A\nimport x.bend as A', {'x.bend':''}), /fresh alias/);
  assert.throws(() => load('import ./x.bend as X', {'x.bend':'import main.bend as M'}), /import cycle/);
  assert.throws(() => load('import x.bend as X', {'x.bend':'a','./x.bend':'b'}), /Conflicting/);
  assert.throws(() => load('import ./x.bend as X', {
    'x.bend':'import Base\ndef hidden() -> IO(Unit):\n  import "./effs/write.js"',
  }), /Foreign definitions/);
  assert.throws(() => load('import ./x.c as C'), /import of a .bend file/);
  for (const path of ['../secret', '/absolute', 'hub@1.0.0.0/main', '0x124/mod',
    'lib/../other', 'lib//other', 'lib\\other', 'lib/./other']) {
    assert.throws(() => load('import ' + path + '.bend as M'), /inside the entry directory/);
  }
  assert.throws(() => load('import sub/mod.bend as M',
    {'sub/mod.bend':'import ../../secret.bend as S'}), /inside the entry directory/);
});
