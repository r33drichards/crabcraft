// Adapted from bendlang/bend's bend2/bend.ts book_load and main.ts book_seed
// (Apache-2.0). This loader has no filesystem, hub or foreign-code provider.
const localFile = /^(?:[A-Za-z_][\w-]*\/)*[A-Za-z_][\w-]*\.bend$/;

function resolve(file, specifier) {
  const parts = file.split('/');
  parts.pop();
  let rest = specifier.replace(/^\.\//, '');
  while (rest.startsWith('../')) {
    if (!parts.length) return null;
    parts.pop();
    rest = rest.slice(3);
  }
  if (!localFile.test(rest)) return null;
  return [...parts, rest].join('/');
}

// Copy the mutable tables and specialization caches. The immutable terms in
// the checked Base image contain functions and cannot be JSON-cloned.
function seed(book, base) {
  for (const [name, def] of Object.entries(base.tlds)) book.tlds[name] = { ...def };
  Object.assign(book.ctrs, base.ctrs);
  for (const [name, cache] of Object.entries(base.tmps)) book.tmps[name] = new Map(cache);
  book.order = base.order.concat(book.order);
}

export function loadBook(B, base, { source, file = 'main.bend', files = {} }) {
  if (typeof source !== 'string') throw Error('Expected Bend source');
  if (typeof file !== 'string' || !/^[^/\\\0]+\.bend$/.test(file)) throw Error('Expected a .bend entry filename');
  if (!files || typeof files !== 'object' || Array.isArray(files)) throw Error('Expected a map of Bend files');

  const sources = new Map([[file, source]]);
  for (const [name, text] of Object.entries(files)) {
    const path = name.replace(/^\.\//, '');
    if (!localFile.test(path) || typeof text !== 'string') throw Error('Invalid local Bend file: ' + name);
    if (sources.has(path) && sources.get(path) !== text) throw Error('Conflicting sources for ' + path);
    sources.set(path, text);
  }
  const book = B.book_nil();
  let done = 0;
  const seen = new Map();
  function load(path, ns) {
    seen.set(path, 'loading');
    const text = sources.get(path);
    const lines = text.split('\n');
    const al = Object.create(null);
    for (let i = 0, at = 0; i < lines.length; i++) {
      const raw = lines[i], line = raw.trim(), start = at;
      at += raw.length + 1;
      if (!line || line.startsWith('#')) continue;
      if (!/^import(\s|$)/.test(line)) break;
      const match = /^import\s+(\S+)(?:\s+as\s+([A-Za-z_]\w*))?\s*(?:#.*)?$/.exec(line);
      const beg = start + raw.indexOf(match?.[1] ?? line);
      const span = { file: {str: text, ns, al}, beg, end: beg };
      const fail = (expected, observed) => {
        throw B.Err(book, B.ctx_nil(), expected, observed && "'" + observed + "'", span);
      };
      if (!match || (!match[2] && match[1] !== 'Base')) {
        fail("an import (Only import Base needs no alias, use 'import <path> as <Name>')", line);
      }
      lines[i] = '';
      const [, specifier, alias] = match;
      if (!alias) {
        if (!done) {
          seed(book, base);
          done = base.order.length;
        }
        continue;
      }
      if (!specifier.endsWith('.bend')) fail('an import of a .bend file', specifier);
      if (alias in al) fail('a fresh alias (' + alias + ' names an earlier import)', line);
      const target = resolve(path, specifier);
      if (!target) fail('a local .bend path inside the entry directory', specifier);
      if (!sources.has(target)) fail('no such file: ' + target);
      if (seen.get(target) === 'loading') fail('an import cycle through ' + target);
      al[alias] = target.slice(0, -5);
      if (!seen.has(target)) load(target, al[alias]);
    }
    const first = book.order.length;
    B.parse_book(book, '/' + path.slice(0, path.lastIndexOf('/') + 1), lines.join('\n'), ns, al);
    for (let i = first; i < book.order.length; i++) {
      if (book.tlds[book.order[i]].i) throw Error('Foreign definitions are unsupported in ' + path);
    }
    seen.set(path, 'loaded');
  }
  load(file, '');
  if (file === 'PROOF.bend' && sources.has('LAWS.bend') && !seen.has('LAWS.bend')) {
    throw Error('PROOF.bend must import ./LAWS.bend');
  }
  return { book, done };
}
