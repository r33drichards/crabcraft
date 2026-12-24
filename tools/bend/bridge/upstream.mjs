import * as B from 'bend-checker';
import * as Comp from 'bend-upstream/comp';
import { safe_book } from 'bend-upstream/safe';
import { book_promises } from 'bend-upstream/promises';

// The same dependency traversal as bend2's --check-only, including uses
// through datatype fields, kinds and imported definitions.
export function checkPromises(book) {
  if (book.hols) throw Error('Incomplete book: ' + book.hols + ' TODO(s)');
  const bad = book_promises(book);
  if (bad.length) {
    throw Error('Definitions rely on unsafe or foreign code:\n' + bad.map(([why, names]) =>
      'defs that depend on ' + why + ': ' + names.map(B.name_key).join(', ')).join('\n'));
  }
}

function elaborate(book, strict) {
  if (strict) checkPromises(book);
  const { text, oos } = safe_book(book);
  if (!strict) return { text, oos: oos.map(([key, why]) => B.name_key(key) + ': ' + why) };
  if (oos.length) throw Error('BendTT: out of scope:\n'
    + oos.map(([key, why]) => '- ' + B.name_key(key) + ': ' + why).join('\n'));
  if (!text.trim()) throw Error('No BendTT declarations to check');
  // No verdict here. Only a successful, independent kernel run can give one.
  return { text };
}

function call(book, { entry = 'main', args = [] }) {
  if (typeof entry !== 'string' || !Array.isArray(args)) {
    throw Error('Expected a Bend entry name and an array of arguments');
  }
  const src = Comp.js_lib(book, true);
  const start = src.lastIndexOf('export default {\n');
  if (start < 0) throw Error('Invalid Bend JS module');
  const arity = Comp.callArity(entry);
  // Execute only the compiler-generated pure library in QuickJS. Neither
  // request arguments nor the entry name are interpolated into the code.
  const lib = new Function(src.slice(0, start) + 'return ' + src.slice(start + 'export default '.length))();
  if (!Object.hasOwn(lib, entry)) throw Error('No pure Bend export ' + entry);
  if (args.length !== arity) throw Error(entry + ' expects ' + arity + ' arguments');
  const value = lib[entry](...args);
  const text = JSON.stringify(value, (_, x) => {
    if (typeof x === 'function' || x === undefined || (typeof x === 'number' && !Number.isFinite(x))) {
      throw Error('Bend result is not a JSON value');
    }
    return x;
  });
  return { text, value };
}

export function upstream(book, request) {
  if (book.hols) throw Error('Incomplete book: ' + book.hols + ' TODO(s)');
  try {
    switch (request.mode) {
      case 'eval': {
        const main = book.tlds.main;
        if (main?.$ !== 'Def' || !main.v) throw Error('Expected a pure main definition');
        if (Comp.io_type(book) !== null) throw Error('Cannot execute IO in the portable compiler');
        return { text: B.term_show(B.term_lower(B.term_snf(book, main.v))) };
      }
      case 'call': return call(book, request);
      case 'js': return { text: Comp.js_book(book) };
      case 'mjs': return { text: Comp.js_lib(book, true) };
      case 'c': return { text: Comp.compile_book(book) };
      case 'bendtt': return elaborate(book, false);
      case 'verdict': return elaborate(book, true);
      default: throw Error('Unknown Bend backend ' + request.mode);
    }
  } finally {
    Comp.clearCodegen();
  }
}
