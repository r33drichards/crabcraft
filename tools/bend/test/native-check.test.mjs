import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../bin/bend-crabcraft.mjs', import.meta.url));
const root = process.env.BEND_ROOT && resolve(process.env.BEND_ROOT);
const kernel = process.env.BENDTT;
const skip = !root && 'set BEND_ROOT to the pinned Bend checkout';
const fixture = () => join(root, 'tests/proof/generic_constructor_dependent_function.bend');

function run(args, bendtt) {
  // No tests need access to the hub. Fail immediately if the loader tries it.
  const env = {...process.env, BEND_ROOT: root, BENDTT: bendtt, BEND_HUB: 'invalid://offline'};
  const result = spawnSync(process.execPath, [cli, ...args], {encoding:'utf8', timeout:30_000, env});
  if (result.error) throw result.error;
  return result;
}
function reject(args, reason, bendtt) {
  const result = run(args, bendtt);
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, reason);
}
function project(t) {
  const dir = mkdtempSync(join(tmpdir(), 'crab-check-'));
  t.after(() => rmSync(dir, {recursive:true, force:true}));
  return {dir, write(name, text) {
    const path = join(dir, name);
    writeFileSync(path, text);
    return path;
  }};
}

test('host proof commands require one input and reject deployment options', () => {
  for (const command of ['check', 'verdict']) {
    reject([command], /requires INPUT\.bend/);
    reject([command, 'a.bend', 'b.bend'], /Expected doctor, build, check or verdict/);
    reject([command, 'ignored.bend', '--out', 'unwanted'], /only --bend-root/);
  }
});

test('check resolves local imports, enforces the LAWS convention and never runs a kernel', {skip}, t => {
  const {dir, write} = project(t);
  const file = write('PROOF.bend', 'import Base\n');
  const laws = write('LAWS.bend', 'type One is Data:\n  One{}\nlaw same:\n  {One{} == One{} : One}\n');
  reject(['check', file], /must import .\/LAWS.bend/);
  reject(['check', laws], /1 TODO/);
  write('PROOF.bend', 'import ./LAWS.bend as L\ndef L.same():\n  {==}\n');
  const checked = run(['check', file, '--bend-root', root], join(dir, 'missing-kernel'));
  assert.equal(checked.status, 0, checked.stderr);
  assert.match(checked.stdout, /Bend check passed/);
  assert.doesNotMatch(checked.stdout, /ALL PROOFS CHECK/);
  assert.deepEqual(readdirSync(dir).sort(), ['LAWS.bend', 'PROOF.bend']);
});

test('host checks reject nested remote imports, invalid types, unsafe dependencies and foreign bodies',
  {skip}, t => {
    const {write} = project(t);
    const file = write('main.bend', 'import helper.bend as Helper\n');
    for (const remote of ['pkg@1.0.0.0/module.bend', '0x1234567890abcdef0123456789abcdef/module.bend']) {
      write('helper.bend', 'import Base\nimport ' + remote + ' as Hidden\n');
      reject(['check', file], /no hub downloads/);
    }
    write('main.bend', 'import Base\ndef bad() -> U32:\n  True{}\n');
    reject(['check', file], /expected : U32[\s\S]*observed : Bool/);
    write('main.bend', 'import Base\ndef foreign() -> IO(Unit):\n  import "./never-opened.js"\n');
    reject(['verdict', file], /foreign effects: foreign/);
    reject(['check', join(root, 'tests/check/unsafe_field.bend')], /@unsafe: boom, Box, uses/);
  });

test('verdict fails closed without declarations, supported elaboration or a responding kernel', {skip}, t => {
  const {dir, write} = project(t);
  const file = write('empty.bend', '# no declarations\n');
  reject(['verdict', file], /No BendTT declarations/);
  const oos = 'type Void is Type:\n  V{x: Void}\n\ndef refl(~x: Void) -> {x == x : Void}:\n  {==}\n';
  reject(['verdict', write('oos.bend', oos)], /out of scope/, join(dir, 'missing'));
  reject(['verdict', fixture()], /Set BENDTT/);
  reject(['verdict', fixture()], /BendTT infrastructure/, join(dir, 'missing'));
  if (process.platform !== 'win32') {
    // The upstream kernel protocol needs both exit status zero and its exact
    // success line. A silent executable exiting zero must not give a verdict.
    reject(['verdict', fixture()], /without a verdict/, 'true');
    reject(['verdict', fixture()], /BendTT infrastructure/, 'false');
  }
});

test('native Lean kernel accepts the pinned dependent constructor proof',
  {skip: skip || (!kernel && 'set BENDTT to the built native kernel')}, () => {
    const result = run(['verdict', fixture()], kernel);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout.trim(), 'ALL PROOFS CHECK');
  });
