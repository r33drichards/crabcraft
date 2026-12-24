import * as B from 'bend-checker';
import { lower } from 'bend-wasm/lower';
import { entriesFor } from 'bend-wasm/plan';
import { emitCrabcraft, clusterConfig } from '../src/crab-plan.mjs';
// Graph values are JSON data. Wasm names, WIT and wire errors are ASCII.
globalThis.structuredClone = x => JSON.parse(JSON.stringify(x));
globalThis.TextEncoder = class {
  encode(s) {
    if (/[^\x00-\x7f]/.test(s)) throw Error('Non-ASCII wire name');
    return Uint8Array.from(s, x => x.charCodeAt(0));
  }
};

export function reactor(book, { entry = 'kernel', name = 'program', graph, optimize = true }) {
  const ir = lower(B, book, entriesFor(entry, graph));
  const { plan, split, api, wasm } = emitCrabcraft(ir, { name, entry, graph, optimize });
  return JSON.stringify({
    name, bytes: Array.from(wasm), wit: api.wit, manifest: api.manifest,
    config: clusterConfig(plan, api, split)
  });
}
