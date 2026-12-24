// This bundle is evaluated once during snapshot creation. Only the pinned
// checker, the supported Base declarations and the portable backend survive.
import * as B from 'bend-checker';
import { reactor } from './reactor.mjs';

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
    const request = JSON.parse(input);
    const { source } = request;
    if (request.mode && request.mode !== 'reactor') throw Error('This command requires the full compiler image');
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
    return reactor(book, request);
  } catch (err) {
    return JSON.stringify({ error: err?.$ === 'Err' ? B.err_show(err) : String(err) });
  }
};
