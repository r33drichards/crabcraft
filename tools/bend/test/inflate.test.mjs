import test from 'node:test';
import assert from 'node:assert/strict';
import { constants, deflateRawSync } from 'node:zlib';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const cwd = fileURLToPath(new URL('..', import.meta.url));
test('Lua DEFLATE loader matches zlib and bounds memory for the compiler snapshot', t => {
  const dir = mkdtempSync(join(tmpdir(), 'bend-inflate-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  let count = 0;
  const valid = (bytes, options, kind) => {
    const data = deflateRawSync(bytes, options);
    assert.equal((data[0] >> 1) & 3, kind);
    writeFileSync(join(dir, ++count + '.deflate'), data);
    writeFileSync(join(dir, count + '.raw'), bytes);
  };
  const binary = Buffer.alloc(196609);
  for (let i = 0; i < binary.length; i++) binary[i] = (i * i + (i >> 3)) & 255;
  valid(Buffer.alloc(0), {}, 1);
  valid(binary, { level: 0 }, 0);
  valid(binary, { strategy: constants.Z_FIXED }, 1);
  valid(binary, { level: 9 }, 2);
  valid(Buffer.alloc(4 * 1024 * 1024, 255), { level: 9 }, 2);

  const invalid = [
    Buffer.alloc(0), Buffer.of(7), Buffer.of(1, 1, 0, 0, 0), Buffer.of(3, 0, 0),
    deflateRawSync(binary).subarray(0, -1),
    deflateRawSync(Buffer.alloc(4 * 1024 * 1024 + 1))
  ];
  invalid.forEach((bytes, i) => writeFileSync(join(dir, i + '.bad'), bytes));

  const script = join(dir, 'check.lua');
  writeFileSync(script, `
local inflate = assert(loadfile("bridge/cc/inflate.lua"))()
local function read(path)
  local f = assert(io.open(arg[1] .. "/" .. path, "rb"))
  local bytes = f:read("*a")
  f:close()
  return bytes
end
local yields, queued
function os.queueEvent(name) assert(not queued); queued = name end
function os.pullEvent(name) assert(queued and name == queued); queued = nil; yields = yields + 1 end
for i = 1, ${count} do
  yields = 0
  local bytes = inflate(read(i .. ".deflate"))
  assert(bytes == read(i .. ".raw"), "data mismatch " .. i)
  assert(not queued and yields == math.floor(#bytes / 65536))
end
for i = 0, ${invalid.length - 1} do
  local ok, err = pcall(inflate, read(i .. ".bad"))
  assert(not ok, "accepted invalid stream " .. i)
  if i == ${invalid.length - 1} then assert(err:match("4 MiB"), err) end
end
`);
  const result = spawnSync(process.env.LUA || 'lua5.4', [script, dir], { cwd, timeout: 30000, encoding: 'utf8' });
  if (result.error?.code === 'ENOENT' && !process.env.LUA) return t.skip('set LUA or install lua5.4');
  if (result.error) throw result.error;
  assert.equal(result.status, 0, result.stdout + result.stderr);
});
