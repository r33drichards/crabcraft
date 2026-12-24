import { makePlan } from 'bend-wasm/plan';
import { crabSchema } from './crab-schema.mjs';
import { compileReactor, MAX_ITEMS } from './crab-reactor.mjs';

// A map DAG followed by at most one scan, filter or reduction can be run
// directly on each slice. In other graphs a scan feeds later computations,
// or indices address the whole vector. Materialize these edges globally.
export function distribution(plan) {
  const { steps, output, inputs } = plan;
  const terminal = steps.at(-1);
  const direct = { op: terminal.op, combine: terminal.combine, inputs, output, method: 'process' };
  const stages = [], schedule = [];
  const independent = steps.slice(0, -1).every(s => s.op === 'map') &&
    !['gather', 'scatter'].includes(terminal.op);
  if (independent) return { stages, schedule: [direct], direct };

  for (const step of steps) {
    const { op, id, combine } = step;
    const method = 'stage-' + (stages.length + 1);
    const action = { method, op, combine, output: id, inputs: step.inputs };
    if (op === 'gather' || op === 'scatter') {
      // The two operands may alias in the source graph. Rebased indices
      // and packed values are always distinct columns on the wire.
      action.indexed = true;
      const columns = ['values', 'indices'];
      stages.push({ name: method, inputs: columns, output: 'result',
        steps: [{ op, inputs: columns, id: 'result' }] });
    } else {
      // Repeated operands (e.g. f(x,x)) share the same vector on the wire.
      action.inputs = [...new Set(step.inputs)];
      stages.push({ name: method, inputs: action.inputs, steps: [step], output: id });
    }
    schedule.push(action);
  }
  // Drop intermediates immediately after their final consumer.
  const last = new Map();
  for (const action of schedule) for (const key of action.inputs) last.set(key, action);
  for (const [key, action] of last) (action.release ??= []).push(key);
  return { stages, schedule, direct };
}

export function clusterConfig(plan, api, { schedule, direct }) {
  const { schema, functions } = api;
  const methods = Object.fromEntries(functions.map(f => [f.name, f.address]));
  const signatures = JSON.parse(schema).interfaces[0].functions;
  const params = (signatures.process ?? signatures.run).params.map(p => p.name);
  return {
    schema, methods, params, inputs: plan.inputs, array: !!plan.arrayInputs.length,
    maxItems: MAX_ITEMS, schedule, direct
  };
}

// Both the Node CLI and the in-game compiler use this backend.
export function emitCrabcraft(lowered, options) {
  const { name, graph, baseUrl } = options;
  const plan = makePlan(lowered, options);
  const mode = plan.broadcast ? 'nullary' : graph || plan.collection ? 'vector' : 'scalar';
  const split = distribution(plan);
  const api = crabSchema({
    stages: split.stages,
    name, baseUrl, mode, inputs: plan.broadcast ? [] : plan.inputs,
    reduce: plan.steps.at(-1).op === 'reduce'
  });
  const wasm = compileReactor(plan, api, split.stages);
  return { plan, api, split, wasm };
}
