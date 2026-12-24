#!/usr/bin/env node
import fs from 'node:fs';
import path from 'node:path';
import { parseArgs } from 'node:util';
import { capabilities } from 'bend-wasm/compiler';
import { compileCrabcraft, writeCrabcraft } from '../src/crabcraft.mjs';

async function main() {
  const string = {type: 'string'};
  const { values, positionals } = parseArgs({ allowPositionals: true, options: {
    'bend-root': string, entry: string, graph: string, out: string, name: string,
    'base-url': string, 'no-fusion': {type: 'boolean'}, help: {type: 'boolean'}
  }});
  if (values.help || !positionals.length) {
    console.log(`bend-crabcraft doctor [--bend-root PATH]
bend-crabcraft check INPUT.bend [--bend-root PATH]
bend-crabcraft verdict INPUT.bend [--bend-root PATH]
bend-crabcraft build INPUT.bend --out NEW_DIRECTORY [--bend-root PATH]
  [--entry kernel | --graph FILE.json] [--no-fusion] [--name NAME] [--base-url URL]
Set BEND_ROOT to the pinned Bend checkout or pass --bend-root.
For verdict, set BENDTT to the trusted native BendTT kernel executable.`);
    return;
  }
  const [command, file, ...extra] = positionals;
  const checking = command === 'check' || command === 'verdict';
  if (extra.length || (!checking && !['doctor', 'build'].includes(command)) || (command === 'doctor' && file)) {
    throw new Error('Expected doctor, build, check or verdict. See --help.');
  }
  const root = values['bend-root'] ?? process.env.BEND_ROOT;
  if (checking) {
    if (!file || Object.keys(values).some(key => key !== 'bend-root')) {
      throw new Error(command + ' requires INPUT.bend and accepts only --bend-root PATH');
    }
    const { checkFile } = await import('../src/check.mjs');
    await checkFile(root, file, command === 'verdict');
    console.log(command === 'verdict' ? 'ALL PROOFS CHECK' : 'Bend check passed. Use verdict for BendTT verification.');
    return;
  }
  if (values.entry !== undefined && values.graph !== undefined) throw new Error('Choose either --entry or --graph');
  if (command === 'build' && (!file || !values.out)) throw new Error('build requires INPUT.bend and --out NEW_DIRECTORY');
  const info = {
    ...capabilities(root, null),
    target: 'CrabCraft v0 reactor', gpu: false, threads: 1
  };
  if (command === 'doctor') {
    console.log(JSON.stringify(info, null, 2));
    return;
  }

  const out = path.resolve(values.out);
  if (fs.existsSync(out)) throw new Error('Output already exists. Choose a new directory.');
  const graph = values.graph === undefined ? undefined : JSON.parse(fs.readFileSync(values.graph, 'utf8'));
  if (graph === null) throw new Error('Expected a graph object');
  const compiled = await compileCrabcraft(info.root, file, {
    entry: values.entry, graph, optimize: !values['no-fusion'], name: values.name, baseUrl: values['base-url']
  });
  fs.mkdirSync(path.dirname(out), {recursive: true});
  const temp = fs.mkdtempSync(path.join(path.dirname(out), '.bend-crabcraft-'));
  try {
    writeCrabcraft(temp, compiled);
    // A workload named "build" already uses build.json for its schema.
    const metadata = compiled.name === 'build' ? 'build-info.json' : 'build.json';
    fs.writeFileSync(path.join(temp, metadata), JSON.stringify(info, null, 2) + '\n');
    fs.renameSync(temp, out);
  } catch (error) {
    fs.rmSync(temp, {recursive: true, force: true});
    throw error;
  }
  console.log(`Built ${out}/${compiled.name}.{wasm,wit,json,yml} and ${compiled.name}-cluster.lua`);
  for (const fn of compiled.functions) console.log(fn.address);
}

main().catch(error => {
  console.error('bend-crabcraft: ' + (error?.message ?? String(error)));
  process.exitCode = 1;
});
