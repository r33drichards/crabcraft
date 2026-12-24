// Prechecking the complete upstream prelude at snapshot time avoids spending
// minutes parsing and checking it in Lua on every invocation.
import * as B from 'bend-checker';
import { loadBook } from './modules.mjs';
import { upstream, checkPromises } from './upstream.mjs';
import { reactor } from './reactor.mjs';

const base = B.book_nil();
B.parse_book(base, '/', BEND_BASE, '', Object.create(null));
for (const k of base.order) base.tlds[k].b = true;
B.book_valid(base);
if (base.hols) throw Error('Incomplete Base');

globalThis.fullCompiler = true;
globalThis.compile = function(input) {
  try {
    const request = JSON.parse(input);
    const { mode = 'reactor' } = request;
    const { book, done } = loadBook(B, base, request);
    B.book_valid(book, done);
    if (book.hols) {
      throw Error(book.hols + ' TODO' + (book.hols === 1 ? '' : 's') + ' found. Incomplete program or proof.');
    }
    if (mode === 'reactor') return reactor(book, request);
    if (mode === 'check') {
      checkPromises(book);
      return JSON.stringify({ checked: true, definitions: book.order.length - done });
    }
    // 'verdict' only prepares the kernel input. Only a separate, successful
    // BendTT invocation on those bytes can issue a proof verdict.
    return JSON.stringify(upstream(book, request));
  } catch (err) {
    if (err?.$ === 'Err') return JSON.stringify({error: B.err_show(err)});
    const error = String(err);
    return JSON.stringify({error: !err || error === '[unsupported type]'
      ? 'Compiler failed to complete this request. Check memory and recursion limits.' : error});
  }
};
