// Execute the bundle exactly once on native WebAssembly, then replace the
// initial data segments with the resulting heap. Code and table indices stay
// fixed, so captured JS functions and saved C function pointers remain valid.
import { readFileSync, writeFileSync } from 'node:fs';
import { strict as assert } from 'node:assert';

const [, , raw, script, output] = process.argv;
if (!output) throw Error('Usage: node snapshot.mjs runtime.wasm compiler.js compiler.wasm');
const input = readFileSync(raw);
const mod = new WebAssembly.Module(input);
assert.deepEqual(WebAssembly.Module.imports(mod), []);
const guest = new WebAssembly.Instance(mod).exports;
const stack = guest.emscripten_stack_get_current();
guest._initialize();
const data = readFileSync(script);
const p = guest.bend_alloc(data.length);
assert.ok(p, 'Unable to allocate compiler source');
const memory = Buffer.from(guest.memory.buffer);
memory.set(data, p);
const err = guest.bend_init(p, data.length);
if (err) throw Error(memory.toString('utf8', err + 4, err + 4 + memory.readUInt32LE(err)));
assert.equal(guest.emscripten_stack_get_current(), stack, 'Stack did not unwind');
assert.equal(guest.memory.buffer, memory.buffer, 'Memory size changed during initialization');

function leb(n, signed = false) {
  const bytes = [];
  while (n >= (signed ? 64 : 128)) {
    bytes.push((n & 127) | 128);
    n >>>= 7;
  }
  return Buffer.from([...bytes, n]);
}

function readLeb(bytes, cursor) {
  let n = 0, shift = 0;
  for (;;) {
    const b = bytes.readUInt8(cursor.i++);
    n += (b & 127) * (2 ** shift);
    if (!(b & 128)) return n;
    shift += 7;
    assert.ok(shift < 35, 'Invalid ULEB');
  }
}

// Avoid writing zero-filled heap/stack pages. WasmCraft stores each
// initialized byte in a Lua table, so coalesce only short zero runs.
function image(memory) {
  const segments = [];
  let start, end, count = 0;
  function finish() {
    if (start == null) return;
    segments.push(Buffer.from([0, 0x41]), leb(start, true), Buffer.from([0x0b]),
      leb(end - start), memory.subarray(start, end));
    count++;
    start = null;
  }
  // For the full compiler, hand WasmCraft ready-to-use read-only pages.
  // Each page stays a string. Blank pages implicitly read back as zero.
  if (process.argv[5] === "--pages") {
    const page = 4096;
    for (let i = 0; i < memory.length; i += page) {
      const block = memory.subarray(i, i + page);
      if (!block.some(Boolean)) continue;
      start = i;
      end = i + page;
      finish();
    }
    return Buffer.concat([leb(count), ...segments]);
  }
  for (let i = 0; i < memory.length; i++) {
    if (!memory[i]) continue;
    if (start != null && i - end > 128) finish();
    start ??= i;
    end = i + 1;
  }
  finish();
  return Buffer.concat([leb(count), ...segments]);
}

function publicExports(bytes) {
  const cursor = { i: 0 };
  const n = readLeb(bytes, cursor);
  const keep = [];
  for (let i = 0; i < n; i++) {
    const start = cursor.i;
    const len = readLeb(bytes, cursor);
    const name = bytes.toString('utf8', cursor.i, cursor.i + len);
    cursor.i += len + 1;
    readLeb(bytes, cursor);
    if (['memory', 'bend_alloc', 'bend_compile'].includes(name)) keep.push(bytes.subarray(start, cursor.i));
  }
  assert.equal(keep.length, 3);
  return Buffer.concat([leb(keep.length), ...keep]);
}

const parts = [input.subarray(0, 8)];
const cursor = { i: 8 };
let sawData = false, sawGlobals = false;
while (cursor.i < input.length) {
  const id = input[cursor.i++];
  const length = readLeb(input, cursor);
  let section = input.subarray(cursor.i, cursor.i + length);
  cursor.i += length;
  if (id === 6) {
    // This pinned Emscripten build has a single mutable stack pointer.
    // Refuse any additional global state that would require snapshotting.
    assert.deepEqual(section, Buffer.concat([Buffer.from([1, 0x7f, 1, 0x41]), leb(stack, true), Buffer.from([11])]));
    sawGlobals = true;
  }
  if (id === 7) section = publicExports(section);
  if (id === 12) continue; // no passive data indices, enforced by validation
  if (id === 8) throw Error('Unexpected start function');
  if (id === 11) { section = image(memory); sawData = true; }
  parts.push(Buffer.from([id]), leb(section.length), section);
}
assert.ok(sawData && sawGlobals, 'Unexpected runtime layout');
const wasm = Buffer.concat(parts);
// Instantiation validates the binary and applies its data segments, which
// must restore the complete image without running any guest code.
const restored = new WebAssembly.Instance(new WebAssembly.Module(wasm)).exports;
assert.ok(Buffer.from(restored.memory.buffer).equals(memory), 'Snapshot memory mismatch');
writeFileSync(output, wasm);
console.log(`Wrote ${output} (${wasm.length} bytes)`);
