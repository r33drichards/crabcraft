import path from 'node:path';
import fs from 'node:fs';
import { compileFrontend } from 'bend-wasm/frontend';
import { entriesFor } from 'bend-wasm/plan';
import { clusterClient } from './crab-cluster.mjs';
import { emitCrabcraft } from './crab-plan.mjs';

export async function compileCrabcraft(root, file, options = {}) {
  const { entry = 'kernel', graph, name = path.parse(file).name } = options;
  const lowered = await compileFrontend(root, file, entriesFor(entry, graph), { oracle: false });
  const { plan, api, split, wasm } = emitCrabcraft(lowered, { ...options, name });
  const cluster = clusterClient(plan, {name, ...api}, wasm, split);
  return { name, wasm, cluster, ...api };
}

export function writeCrabcraft(dir, { name, wasm, wit, schema, manifest, cluster }) {
  fs.writeFileSync(path.join(dir, name + '-cluster.lua'), cluster);
  for (const [ext, content] of Object.entries({ wasm, wit, json: schema, yml: manifest })) {
    fs.writeFileSync(path.join(dir, name + '.' + ext), content);
  }
}
