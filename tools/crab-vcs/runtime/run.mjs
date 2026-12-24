// Run a trusted Clojure script through the bundled WASI guest on stdin.
import { WASI } from 'node:wasi'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const module = await WebAssembly.compile(readFileSync(new URL('./cljw.wasm', import.meta.url)))
const volume = mkdtempSync(join(tmpdir(), 'cljw-'))
try {
  const wasi = new WASI({ version: 'preview1', args: ['cljw', '-'],
    preopens: { '.': volume }, returnOnExit: true })
  // Some Node hosts report a generic error for positioned writes to pipes.
  // Report ESPIPE on stdout and stderr so Zig uses streaming writes.
  const imports = wasi.getImportObject()
  const host = imports.wasi_snapshot_preview1
  const pwrite = host.fd_pwrite
  host.fd_pwrite = (fd, ...rest) => fd === 1 || fd === 2 ? 70 : pwrite(fd, ...rest)
  const instance = await WebAssembly.instantiate(module, imports)
  process.exitCode = wasi.start(instance)
} finally {
  rmSync(volume, { recursive: true, force: true })
}
