// Offline CraftOS-PC test worker. Only use with trusted test fixtures.
// The Clojure source arrives unchanged. Each call gets a fresh WASI instance.
import { WASI } from 'node:wasi'
import { readFileSync, renameSync, existsSync, mkdirSync, closeSync,
         openSync, unlinkSync } from 'node:fs'
import { setTimeout as sleep } from 'node:timers/promises'
import { resolve } from 'node:path'

const [, , guest, directory] = process.argv
const module = await WebAssembly.compile(readFileSync(guest))
const scratch = resolve(directory, 'volume')
mkdirSync(scratch, {recursive: true})
const file = name => resolve(directory, name)
const request = file('request')
console.log('Compiled', guest)
while (true) {
  while (!existsSync(request)) await sleep(10)
  const input = openSync(request, 'r')
  const out = openSync(file('reply.tmp'), 'w')
  const err = openSync(file('stderr'), 'w')
  try {
    const wasi = new WASI({
      version: 'preview1', args: ['cljw', '-'], preopens: {'.': scratch},
      stdin: input, stdout: out, stderr: err, returnOnExit: true,
    })
    const instance = await WebAssembly.instantiate(module, wasi.getImportObject())
    const code = wasi.start(instance)
    if (code) throw Error('Guest exit ' + code + ': ' + readFileSync(file('stderr'), 'utf8'))
  } finally {
    closeSync(input)
    closeSync(out)
    closeSync(err)
  }
  unlinkSync(request)
  renameSync(file('reply.tmp'), file('reply'))
}
