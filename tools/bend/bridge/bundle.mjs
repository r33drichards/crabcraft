import { build } from 'esbuild';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { portableChecker } from 'bend-wasm/frontend';
import { capabilities } from 'bend-wasm/compiler';

const full = process.argv[3] === '--full';
const { root } = capabilities(process.env.BEND_ROOT, null);
const source = fs.readFileSync(path.join(root, 'bend2/base.bend'), 'utf8');
// Check the complete Base library once with the pinned compiler before
// selecting definitions needed by the first-order graph backend.
const B = await import(pathToFileURL(path.join(root, 'bend2/bend.ts')));
const book = B.book_nil();
B.parse_book(book, '/', source, '', Object.create(null));
for (const k of book.order) book.tlds[k].b = true;
B.book_valid(book);

function compactBase() {
  const include = new Set([
    'Nat', 'U32', 'Bool', 'List', 'Array', 'Pair', 'Sigma', 'Word', 'Word.Nil', 'Word.Con',
    'Bool.pick', 'Bool.to_u32', 'Bool.not', 'Bool.and', 'Bool.or', 'Bool.xor',
    'List.map', 'List.filter', 'List.filter.put', 'List.foldl', 'List.foldr',
    'Array.map', 'Array.map.seed', 'Array.map.at', 'Array.map.go',
    'Array.to_list', 'Array.to_list.go', 'Array.size', 'Array.get', 'Array.set', 'Array.new',
    ...'inc add sub mul div mod and or xor not shl shr shln shrn is_eq is_ne is_lt is_gt is_le is_ge is_even is_zero to_nat from_nat log2'.split(' ').map(x => 'U32.' + x)
  ]);
  const blocks = source.split(/(?=^(?:type|def|law) )/m);
  const base = blocks.filter(block => {
    const name = /^(?:type|def|law) ([\w.]+)/.exec(block)?.[1];
    return include.delete(name);
  }).map(block => block.replace(/^#.*$|^@unsafe$/gm, '').trim()).join('\n\n');
  if (include.size) throw Error('Missing Base declarations: ' + [...include].join(', '));

  return base;
}

const plugins = full ? [(await import('./upstream-build.mjs')).upstreamPlugin(root)] : [];
await build({
  entryPoints: [fileURLToPath(new URL(full ? './full.mjs' : './compiler.mjs', import.meta.url))],
  bundle: true, minify: true, format: 'iife', target: 'es2023',
  define: { BEND_BASE: JSON.stringify(full ? source : compactBase()) }, outfile: process.argv[2],
  plugins: [...plugins, { name: 'pinned-bend', setup(ctx) {
    ctx.onResolve({filter: /^bend-checker$/}, () => ({path:'checker', namespace:'bend'}));
    ctx.onLoad({filter: /.*/, namespace: 'bend'}, () => ({contents:portableChecker(root)}));
  }}]
});
