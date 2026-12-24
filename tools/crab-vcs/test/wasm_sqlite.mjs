// Test helper: one JSON-encoded SQL string in, one SQLite reply out per line.
// Run with Node 22+ and a dedicated test directory for the guest's crab.db.
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { createInterface } from 'node:readline'
import { WASI } from 'node:wasi'

const [, , file, volume] = process.argv
if (!volume) throw Error('usage: node wasm_sqlite.mjs sqlite.wasm volume-directory')
const wasi = new WASI({ version: 'preview1', preopens: { '.': resolve(volume) } })
const { instance } = await WebAssembly.instantiate(readFileSync(file), wasi.getImportObject())
wasi.initialize(instance)
const { memory, crab_alloc, crab_invoke } = instance.exports
const name = Buffer.from('crab:sqlite/db@0.1.0#exec')
const fn = crab_alloc(name.length)
Buffer.from(memory.buffer).set(name, fn)

// The reactor has no free export. Reuse the argument buffer across calls.
let ptr, capacity = 0
function exec(sql) {
  if (typeof sql !== 'string') throw Error('expected SQL string')
  const data = Buffer.from(sql)
  const prefix = []
  let n = data.length
  while (n >= 128) {
    prefix.push((n & 127) | 128)
    n >>>= 7
  }
  prefix.push(n)
  const size = prefix.length + data.length
  if (size > capacity) {
    capacity = Math.max(512, capacity * 2, size)
    ptr = crab_alloc(capacity)
  }
  const args = Buffer.from(memory.buffer, ptr, size)
  args.set(prefix)
  args.set(data, prefix.length)
  const result = crab_invoke(fn, name.length, ptr, size)
  const mem = Buffer.from(memory.buffer) // guest call may have grown memory
  const reply = mem.subarray(result + 4, result + 4 + mem.readUInt32LE(result))
  // CrabCraft ABI status, then (on success) the WIT result tag, then ULEB string.
  let i = 0
  const failed = reply[i++] || reply[i++]
  let len = 0, factor = 1
  do {
    len += (reply[i] & 127) * factor
    factor *= 128
  } while (reply[i++] & 128)
  if (len !== reply.length - i) throw Error('bad SQLite reply length')
  const body = reply.toString('utf8', i)
  return failed ? { error: body } : JSON.parse(body)
}

for await (const line of createInterface({ input: process.stdin })) {
  try {
    console.log(JSON.stringify(exec(JSON.parse(line))))
  } catch (e) {
    console.log(JSON.stringify({ error: e.message }))
  }
}
