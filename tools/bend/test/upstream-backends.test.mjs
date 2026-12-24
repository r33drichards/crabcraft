import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { runInNewContext } from 'node:vm';

const root = process.env.BEND_ROOT;
const repo = fileURLToPath(new URL('..', import.meta.url));
const pure = `import Base

def kernel(x: U32) -> U32:
  U32.add(U32.mul(x, 3), 7)

def main() -> U32:
  kernel(5)
`;
const io = 'import Base\n\ndef main() -> IO(Unit):\n  IO.print("hi")\n';

test('portable full compiler uses the pinned Bend emitters', {skip: !root && 'set BEND_ROOT'}, async t => {
  const tmp = mkdtempSync(join(tmpdir(), 'bend-upstream-'));
  t.after(() => rmSync(tmp, { recursive: true, force: true }));
  const bundle = join(tmp, 'full.js');
  execFileSync(process.execPath, [join(repo, 'bridge/bundle.mjs'), bundle, '--full']);
  const compile = runInNewContext(readFileSync(bundle, 'utf8') + '\nglobalThis.compile');
  const run = (mode, source, more = {}) => JSON.parse(compile(JSON.stringify({mode, source, ...more})));

  const pin = file => pathToFileURL(join(root, 'bend2', file)).href;
  const B = await import(pin('bend.ts'));
  const Comp = await import(pin('comp.ts'));
  // safe.ts has TS parameter properties. Transform them for Node and use the
  // original safe_emit file interface as an independent reference.
  const src = readFileSync(join(root, 'bend2/safe.ts'), 'utf8').replaceAll('./bend.ts', pin('bend.ts'));
  const js = stripTypeScriptTypes(src, {mode: 'transform'});
  const Safe = await import('data:text/javascript;base64,' + Buffer.from(js).toString('base64'));
  const load = async source => {
    const file = join(tmp, 'main.bend');
    writeFileSync(file, source);
    const book = B.book_nil();
    await B.book_load(book, file, '', new Map());
    B.book_valid(book);
    return book;
  };

  await t.test('C, script and module bytes match upstream, including Base effects', async () => {
    for (const source of [pure, io]) {
      const book = await load(source);
      assert.equal(run('js', source).text, Comp.js_book(book));
      assert.equal(run('mjs', source).text, Comp.js_lib(book, true));
      assert.equal(run('c', source).text, Comp.compile_book(book));
    }
  });

  await t.test('normalization and compiled library calls stay pure', () => {
    assert.deepEqual(run('eval', pure), {text:'22'});
    assert.deepEqual(run('call', pure, {entry:'kernel', args:[12]}), {text:'43', value:43});
    assert.match(run('call', pure, {entry:'kernel'}).error, /expects 1/);
    assert.match(run('call', pure, {entry:'constructor'}).error, /No pure Bend export/);
    assert.match(run('eval', io).error, /IO/);
    assert.match(run('call', io).error, /pure Bend export|IO/);
    assert.deepEqual(run('call', pure), {text:'22', value:22});
    const string = 'import Base\n\ndef main() -> String:\n  "héllo 🦀"\n';
    assert.equal(run('call', string).value, 'héllo 🦀');
  });

  await t.test('BendTT elaboration agrees with upstream and issues no verdict', async () => {
    const source = readFileSync(join(root, 'tests/proof/generic_constructor_dependent_function.bend'), 'utf8');
    const out = join(tmp, 'proof.bendtt');
    assert.deepEqual(Safe.safe_emit(await load(source), out), []);
    const text = readFileSync(out, 'utf8');
    assert.deepEqual(run('bendtt', source), {text, oos:[]});
    assert.deepEqual(run('verdict', source), {text});
  });

  await t.test('unsafe dependencies, partial elaborations and unfinished books cannot reach the kernel', () => {
    const unsafe = readFileSync(join(root, 'tests/check/unsafe_field.bend'), 'utf8');
    for (const mode of ['check', 'verdict']) {
      assert.match(run(mode, unsafe).error, /@unsafe: boom, Box, uses/);
    }
    const oos = 'type Void is Type:\n  V{x: Void}\n\ndef refl(~x: Void) -> {x == x : Void}:\n  {==}\n';
    assert.match(run('bendtt', oos).oos[0], /refl.*no model/);
    assert.match(run('verdict', oos).error, /out of scope/);
    assert.match(run('verdict', 'import Base\n\nlaw missing:\n  Nat\n').error, /TODO/);
    assert.match(run('verdict', '').error, /No BendTT declarations/);
  });
});
