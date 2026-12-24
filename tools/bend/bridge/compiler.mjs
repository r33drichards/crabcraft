// This bundle is evaluated once during snapshot creation. Only the pinned
// checker, the supported Base declarations and the portable backend survive.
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

const base = B.book_nil();
const parse = (book, text) => B.parse_book(book, '/', text, '', Object.create(null));
parse(base, BEND_BASE);
for (const name of base.order) {
  const def = base.tlds[name];
  def.b = true;
  // Scalar primitives are implemented by the backend. Only templates
  // require a body for specialization in a newly checked book.
  if (def.$ === 'Def' && !def.x && name !== 'Word' && name !== 'Pair') def.v = null;
}

globalThis.compile = function(input) {
  try {
    const { source, entry = 'kernel', name = 'program', graph, optimize = true } = JSON.parse(input);
    if (typeof source !== 'string') throw Error('Expected Bend source');
    const book = B.book_nil();
    const body = source.split('\n').map(line => {
      if (!/^\s*import\b/.test(line)) return line;
      if (!/^\s*import\s+Base\s*(#.*)?$/.test(line)) throw Error('Only import Base is supported');
      book.tlds = Object.create(base.tlds);
      book.ctrs = Object.create(base.ctrs);
      return '';
    }).join('\n');
    parse(book, body);
    B.book_valid(book);
    const ir = lower(B, book, entriesFor(entry, graph));
    const { plan, split, api, wasm } = emitCrabcraft(ir, { name, entry, graph, optimize });
    return JSON.stringify({
      name, bytes: Array.from(wasm), wit: api.wit, manifest: api.manifest,
      config: clusterConfig(plan, api, split)
    });
  } catch (err) {
    return JSON.stringify({ error: err?.$ === 'Err' ? B.err_show(err) : String(err) });
  }
};
