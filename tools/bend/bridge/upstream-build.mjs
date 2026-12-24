// Adapters for the pinned bend2 sources (Apache-2.0). The portable
// compiler has neither a host filesystem nor a child process API.
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { join } from 'node:path';

function section(source, first, after) {
  const start = source.indexOf(first);
  const end = source.indexOf(after, start + first.length);
  if (start < 0 || end < 0) throw Error('Unexpected Bend source layout at ' + first);
  return source.slice(start, end);
}

// Share the CLI's dependency walk without executing main.ts's CLI, plugin
// registration, or update checks. Both host and portable checks use it.
export function promisesSource(main) {
  return 'import * as Bend from "./bend.ts";\n'
    + section(main, 'function book_promises(', '// cli_say writes')
    + '\nexport { book_promises };';
}

function compiler(read) {
  let source = read('comp.ts');
  // comp.ts embeds these helpers in the JS it generates. Capture their source
  // before minification or snapshotting changes Function.prototype.toString.
  for (const [name, file] of [['Bend.f32_round', 'bend.ts'], ['char_new', 'comp.ts']]) {
    const header = 'function ' + name.split('.').at(-1) + '(';
    const helper = stripTypeScriptTypes(section(read(file), header, '\n}') + '\n}');
    source = source.replace('${' + name + '}', () => '${' + JSON.stringify(helper) + '}');
  }

  // Embed only the fixed effect implementations declared by Base. These are
  // output text for the C and JS backends. No request may supply host code.
  const effects = Object.create(null);
  for (const [, name] of read('base.bend').matchAll(/^\s*import "\.\/effs\/([\w.-]+\.(?:c|js))"/gm)) {
    effects[name] ??= read('effs/' + name);
  }
  const fs = `
    const effects = ${JSON.stringify(effects)};
    const fs = {
      realpathSync(path) {
        const name = path.split('/').at(-1);
        if (!Object.hasOwn(effects, name)) throw Error('Unknown Base effect ' + name);
        return name;
      },
      readFileSync(name) { return effects[name]; }
    };
  `;
  source = source.replace('import * as fs from "node:fs";', () => fs)
    .replace(section(source, 'export function io_run(', '// File\n'), '')
    .replace('function effect_src(k: Name, tld: Bend.Def & { i: string[] }): void {',
      '$&\n  if (!tld.b) throw Error("Foreign effect source is unavailable: " + k);');
  return source + `
    // Query the exact live arity computed by js_lib. Don't run any source
    // containing foreign effects, even if it came from the pinned Base.
    export function callArity(k) {
      if (FL.effs.size) throw Error("Cannot execute IO in the portable compiler");
      return fun_of(k).lays.length;
    }
    export function clearCodegen() {
      FL = undefined;
      PROBES.length = 1;
    }
  `;
}

export function upstreamPlugin(root) {
  const read = file => readFileSync(join(root, 'bend2', file), 'utf8');
  return {
    name: 'portable-bend-backends',
    setup(ctx) {
      ctx.onResolve({ filter: /^bend-upstream\/(comp|safe|promises)$/ }, ({ path }) =>
        ({ path: path.split('/')[1], namespace: 'bend-upstream' }));
      ctx.onLoad({ filter: /.*/, namespace: 'bend-upstream' }, ({ path }) => {
        let source;
        if (path === 'comp') {
          source = compiler(read);
        } else if (path === 'safe') {
          // Only elaboration. The actual kernel is a separate stage.
          source = section(read('safe.ts'), 'import * as B from "./bend.ts";', '// Kernel\n')
            + '\nexport { safe_book };';
        } else {
          source = promisesSource(read('main.ts'));
        }
        return { loader: 'ts', contents: source.replaceAll('from "./bend.ts"', 'from "bend-checker"') };
      });
    }
  };
}
