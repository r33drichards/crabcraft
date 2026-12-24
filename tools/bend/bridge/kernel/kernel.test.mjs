import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';

const { BEND_BRIDGE_ROOT: pkg, BEND_ROOT: root, BENDTT, WASMCRAFT_ROOT: wc } = process.env;
const skip = !pkg || !existsSync(join(pkg, 'bendtt.wasm')) ? 'build the BendTT kernel in BEND_BRIDGE_ROOT' : false;

test('BendTT kernel on Wasm', { skip }, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'bendtt-'));
  t.after(() => rmSync(dir, {recursive: true, force: true}));
  const wasm = new WebAssembly.Module(readFileSync(join(pkg, 'bendtt.wasm')));
  assert.deepEqual(WebAssembly.Module.imports(wasm), []);
  const w = new WebAssembly.Instance(wasm).exports;
  const mem = Buffer.from(w.memory.buffer);
  function check(text) {
    const bytes = Buffer.from(text);
    mem.set(bytes, w.bendtt_alloc(bytes.length));
    const status = w.bendtt_check();
    const ptr = w.bendtt_error();
    const error = mem.toString('utf8', ptr, ptr + w.bendtt_error_len());
    if (status === 1) { assert.equal(error, ''); return null; }
    assert.equal(status, 0);
    assert.ok(error);
    return error;
  }

  const cases = [
    ['enum', 'x : <a, b> = .a\np : {x == .a : <a, b>} = {==}', null],
    ['false-equality', 'x : <a, b> = .a\np : {x == .b : <a, b>} = {==}', /In p:/],
    ['duplicate', 'x : <a> = .a\nx : <a> = .a', /a fresh name/],
    ['live', 'loop : <a> = loop', /calls that descend/],
    ['usage', 'bad : ∀x : <a> -> Σy : <a> -> <a> = λx => (x, x)', /affine live code/],
    ['parse', 'a : *1 = ?>', /parse error/]
  ];
  if (root) {
    const url = name => pathToFileURL(join(root, 'bend2', name)).href;
    const B = await import(url('bend.ts'));
    const ts = readFileSync(join(root, 'bend2/safe.ts'), 'utf8').replaceAll('./bend.ts', url('bend.ts'));
    const js = stripTypeScriptTypes(ts, {mode: 'transform'});
    const S = await import('data:text/javascript;base64,' + Buffer.from(js).toString('base64'));
    const examples = fileURLToPath(new URL('../../examples', import.meta.url));
    for (const [base, name] of [[examples, 'proof'], [examples, 'kernel'],
      [join(root, 'tests/proof'), 'add_comm'], [join(root, 'tests/proof'), 'length_append']]) {
      const book = B.book_nil();
      await B.book_load(book, join(base, name + '.bend'), '', new Map());
      B.book_valid(book);
      const out = join(dir, name + '.bendtt');
      assert.deepEqual(S.safe_emit(book, out), []);
      const text = readFileSync(out, 'utf8');
      assert.ok(text.length);
      cases.push([name, text, null]);
      if (name === 'add_comm') {
        cases.push(['mutated', text.replace(' == (add x1 x0)', ' == (add x1 x1)'), /In add_comm:/]);
      }
    }
  }

  const luaCases = [];
  for (const [name, text, expected] of [...cases, cases[0]]) {
    const error = check(text);
    if (expected) assert.match(error, expected, name);
    else assert.equal(error, null, name);
    const file = join(dir, name + '.bendtt');
    writeFileSync(file, text);
    writeFileSync(file + '.error', error ?? '');
    luaCases.push(name + '.bendtt');
    if (BENDTT) {
      const cli = spawnSync(BENDTT, [file], {encoding: 'utf8', timeout: 30000});
      if (cli.error) throw cli.error;
      assert.equal(cli.status, error === null ? 0 : 1, name);
      assert.equal(cli.stdout, error === null ? 'ALL PROOFS CHECK\n' : 'SOME PROOFS FAIL\n' + error + '\n', name);
    }
  }
  assert.throws(() => w.bendtt_alloc(262145), WebAssembly.RuntimeError);
  assert.throws(() => check(Buffer.from([0xff])), WebAssembly.RuntimeError);

  await t.test('WasmCraft reuses one kernel across valid and invalid books',
    {skip: !wc && 'set WASMCRAFT_ROOT'}, () => {
      for (const name of ['bendtt.lua', 'bendtt.wasm']) copyFileSync(join(pkg, name), join(dir, name));
      copyFileSync(join(wc, 'dist/wasmcraft.lua'), join(dir, 'wasmcraft'));
      const script = fileURLToPath(new URL('test.lua', import.meta.url));
      const run = spawnSync(process.env.LUA || 'lua5.4', [script, ...luaCases],
        {cwd: dir, encoding: 'utf8', timeout: 120000});
      if (run.error) throw run.error;
      assert.equal(run.status, 0, run.stdout + run.stderr);
      assert.match(run.stdout, /BendTT OK/);
    });
});
