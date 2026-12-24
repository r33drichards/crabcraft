// Crabcraft v0, docs/WIRE.md sections 2, 4 and 5. The client derives RPC
// addresses from the resolved package, interface and function names.
const VERSION = '0.1.0';
const KEBAB = /^[a-z][a-z0-9]*(?:-[a-z0-9]+)*$/;
const keywords = new Set((
  'use type func u8 u16 u32 u64 s8 s16 s32 s64 f32 f64 char resource own borrow ' +
  'record flags variant enum bool string option result future stream error-context ' +
  'list map as from static interface tuple world import export package constructor include with async'
).split(' '));
const witId = name => keywords.has(name) ? '%' + name : name;

function parameterNames(inputs) {
  const used = new Set();
  return inputs.map((input, i) => {
    if (typeof input !== 'string') throw new Error('Crabcraft inputs must be names');
    const normalized = input.replace(/([a-z0-9])([A-Z])/g, '$1-$2').replace(/_+/g, '-').toLowerCase();
    let name = KEBAB.test(normalized) ? normalized : 'arg' + i;
    while (used.has(name)) name += '-arg';
    used.add(name);
    return name;
  });
}

function directory(baseUrl) {
  if (baseUrl == null) return '';
  // The host's subset of YAML strips # comments even inside quoted strings.
  const invalid = new Error('Crabcraft base URL must be an HTTP(S) directory without credentials, query or fragment');
  if (typeof baseUrl !== 'string' || !/^https?:\/\/[^/]/i.test(baseUrl) ||
      /[\s\\?#\x00-\x1f\x7f]/.test(baseUrl)) throw invalid;
  let url;
  try { url = new URL(baseUrl); } catch { throw invalid; }
  if (url.username || url.password) throw invalid;
  return url.href.replace(/\/*$/, '/');
}

// Render WIT and the compact wit-parser Resolve JSON from the same signatures.
// The only compound type is list<u32>, interned once at type index 0.
export function crabSchema({ name, baseUrl, inputs = [], mode, reduce = false, stages = [] }) {
  if (typeof name !== 'string' || !KEBAB.test(name)) {
    throw new Error('Crabcraft name must be lowercase kebab-case, e.g. my-guest');
  }
  if (!['nullary', 'scalar', 'vector'].includes(mode)) throw new Error('Unknown Crabcraft mode');
  if (!Array.isArray(inputs) || (inputs.length === 0) !== (mode === 'nullary')) {
    throw new Error('Invalid input count for Crabcraft ' + mode + ' mode');
  }
  const world = name === 'compute' ? 'compute-reactor' : name;
  const pkg = `crab:${name}@${VERSION}`;
  const instance = `crab:${name}/compute@${VERSION}`;
  const signatures = {};
  function add(fn, type, result, args = inputs) {
    signatures[fn] = {
      name: fn, kind: 'freestanding', params: parameterNames(args).map(name => ({ name, type })), result
    };
  }
  if (mode !== 'vector') add('run', 'u32', 'u32');
  if (mode !== 'nullary') add('process', 0, mode === 'vector' && reduce ? 'u32' : 0);
  for (const stage of stages) {
    if (typeof stage.name !== 'string' || !KEBAB.test(stage.name) || ['run', 'process'].includes(stage.name)
        || Object.hasOwn(signatures, stage.name)) {
      throw new Error('Invalid or duplicate Crabcraft stage name: ' + stage.name);
    }
    add(stage.name, 0, stage.steps.at(-1).op === 'reduce' ? 'u32' : 0, stage.inputs);
  }
  const functions = Object.keys(signatures).map(name => ({ name, address: instance + '#' + name }));
  const schema = JSON.stringify({
    worlds: [{ name: world, imports: {}, exports: { 'interface-0': { interface: { id: 0 } } }, package: 0 }],
    interfaces: [{ name: 'compute', types: {}, functions: signatures, package: 0 }],
    types: mode === 'nullary' && !stages.length ? [] : [{ name: null, kind: { list: 'u32' }, owner: null }],
    packages: [{ name: pkg, interfaces: { compute: 0 }, worlds: { [world]: 0 } }]
  });

  const witType = t => t === 0 ? 'list<u32>' : t;
  const declarations = Object.values(signatures).map(fn => {
    const args = fn.params.map(p => witId(p.name) + ': ' + witType(p.type));
    return `  ${witId(fn.name)}: func(${args.join(', ')}) -> ${witType(fn.result)};`;
  });
  const wit = [
    `package crab:${witId(name)}@${VERSION};`, '',
    'interface compute {', ...declarations, '}', '',
    `world ${witId(world)} {`, '  export compute;', '}', ''
  ].join('\n');

  // A local module path is worker-relative. The client reads the schema.
  const prefix = directory(baseUrl);
  const url = (prefix || 'file:') + name + '.wasm';
  const workload = ['true', 'false', 'null', 'yes', 'no', 'on', 'off'].includes(name) ? JSON.stringify(name) : name;
  const manifest = [
    'name: ' + workload, 'wasm: ' + url,
    'kind: reactor', 'schema: ' + prefix + name + '.json', ''
  ].join('\n');
  return { wit, schema, manifest, functions, url };
}
