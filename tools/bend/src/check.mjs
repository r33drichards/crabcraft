import { readFileSync, realpathSync, existsSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { basename, dirname, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { capabilities } from 'bend-wasm/compiler';
import { promisesSource } from '../bridge/upstream-build.mjs';

// book_load can fetch hub packages. Check the complete local import graph
// before calling it. Stop at the first declaration so foreign bodies remain
// syntax for the checker, never files we read or code we run.
function localImports(input, visited = new Set()) {
  const file = realpathSync(input);
  if (visited.has(file)) return;
  visited.add(file);
  for (const raw of readFileSync(file, 'utf8').split('\n')) {
    const line = raw.trim();
    if (!line || line.startsWith('#')) continue;
    if (!/^import(\s|$)/.test(line)) break;
    const spec = /^import\s+(\S+)/.exec(line)?.[1];
    if (!spec || spec === 'Base') continue;
    if (!/^(?:\.\/)?(?:\.\.\/)*(?:[A-Za-z_][\w-]*\/)*[A-Za-z_][\w-]*\.bend$/.test(spec)) {
      throw Error('Expected Base or a relative local .bend import, no hub downloads: ' + spec);
    }
    localImports(resolve(dirname(file), spec), visited);
  }
}

// Only transform the pinned TypeScript. In particular, safe.ts uses a
// constructor parameter property, which Node's default type stripping rejects.
function loadTS(source, bendURL) {
  const code = source.replaceAll('from "./bend.ts"', () => 'from ' + JSON.stringify(bendURL));
  const js = stripTypeScriptTypes(code, {mode: 'transform'});
  return import('data:text/javascript;base64,' + Buffer.from(js).toString('base64'));
}

export async function checkFile(checkout, input, verdict = false) {
  const {root} = capabilities(checkout, null);
  const dir = join(root, 'bend2');
  const bendURL = pathToFileURL(join(dir, 'bend.ts')).href;
  const Bend = await import(bendURL);
  localImports(input);
  const seen = new Map();
  const book = Bend.book_nil();
  try {
    await Bend.book_load(book, input, '', seen);
    const laws = join(dirname(input), 'LAWS.bend');
    if (basename(input) === 'PROOF.bend' && existsSync(laws) && !seen.has(realpathSync(laws))) {
      throw Error('PROOF.bend must import ./LAWS.bend');
    }
    Bend.book_valid(book);
    if (book.hols) throw Error(book.hols + ' TODO' + (book.hols === 1 ? '' : 's') + ' found. Incomplete program or proof.');
    const main = readFileSync(join(dir, 'main.ts'), 'utf8');
    const {book_promises} = await loadTS(promisesSource(main), bendURL);
    const bad = book_promises(book);
    if (bad.length) {
      throw Error('Definitions rely on unsafe or foreign code:\n' + bad.map(([why, names]) =>
        'defs that depend on ' + why + ': ' + names.map(Bend.name_key).join(', ')).join('\n'));
    }
    if (!verdict) return;
    if (!book.order.some(k => !book.tlds[k].b)) throw Error('No BendTT declarations to check');
    // An unset BENDTT makes upstream build and cache a kernel automatically.
    // Keep the host command offline and use the explicitly selected binary.
    if (!process.env.BENDTT?.trim()) throw Error('Set BENDTT to the trusted native BendTT kernel executable');
    const Safe = await loadTS(readFileSync(join(dir, 'safe.ts'), 'utf8'), bendURL);
    const reason = Safe.safe_check(book);
    if (reason !== null) throw Error('BendTT verification failed\n' + reason);
  } catch (error) {
    if (error?.$ === 'Err') throw Error(Bend.err_show(error));
    throw error;
  }
}
