import assert from 'node:assert/strict';
import test from 'node:test';
import { spawnSync } from 'node:child_process';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const assets = process.env.CRAB_RELEASE_DIR;
test('released installer provisions all roles offline and preserves existing files', {
  skip: !assets && 'set CRAB_RELEASE_DIR to the generated release assets',
}, () => {
  const script = fileURLToPath(new URL('./install.lua', import.meta.url));
  const result = spawnSync(process.env.LUA || 'lua5.4', [script, resolve(assets)], {
    encoding: 'utf8', timeout: 60_000,
  });
  if (result.error) throw result.error;
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stdout, /Installer OK/);
});
