// Emit the CrabCraft v0 reactor directly alongside the Bend graph. All
// instructions use the same i32 helpers as the graph compiler. No JS glue,
// WASI imports, runtime linker, or second Wasm instance on the worker.
import { assemble, graphModule, i32 } from 'bend-wasm/wasm';

const {
  constant: c, unsigned, get, set, tee, call, readGlobal: global, writeGlobal: put,
  LOAD, STORE, OPS: op, END, EXHAUSTED, OUTPUT_LENGTH
} = i32;
const IF = [0x04, 0x40], ELSE = 0x05, LOOP = [0x03, 0x40], BLOCK = [0x02, 0x40];
const RETURN = 0x0f, EQZ = 0x45, BYTE = [0x2d, 0, 0], STORE8 = [0x3a, 0, 0];
const repeat = [0x0c, 0], doneIf = [0x0d, 1];
const increment = id => [get(id), c(1), op.add, set(id)];
const text = value => Array.from(new TextEncoder().encode(value));
const lenbuf = bytes => [bytes.length & 255, bytes.length >>> 8 & 255,
  bytes.length >>> 16 & 255, bytes.length >>> 24, ...bytes];
export const MAX_ITEMS = 4096;

// A malformed u32 sets the read cursor to zero, outside the request region.
// Stop before a sixth byte, a fifth byte with bits above bit 31, or EOF.
function decoder(cursor, end) {
  const VALUE = 0, SHIFT = 1, B = 2;
  const malformed = [c(0), put(cursor), c(0), RETURN];
  return [
    LOOP,
      global(cursor), global(end), op.ge, IF, malformed, END,
      global(cursor), BYTE, set(B),
      global(cursor), c(1), op.add, put(cursor),
      get(SHIFT), c(28), op.eq, get(B), c(15), op.gt, op.and, IF, malformed, END,
      get(VALUE), get(B), c(127), op.and, get(SHIFT), op.shl, op.or, set(VALUE),
      get(B), c(128), op.lt, IF, get(VALUE), RETURN, END,
      get(SHIFT), c(7), op.add, set(SHIFT),
    repeat, END, 0x00
  ];
}

// write(value, dst) returns the first free byte after the ULEB128 word.
function encoder() {
  const VALUE = 0, DST = 1;
  return [
    LOOP,
      get(VALUE), c(128), op.lt, IF,
        get(DST), get(VALUE), STORE8, get(DST), c(1), op.add, RETURN,
      END,
      get(DST), get(VALUE), c(128), op.or, STORE8,
      get(VALUE), c(7), op.shr, set(VALUE), increment(DST),
    repeat, END, 0x00
  ];
}

function equalBytes() {
  const A = 0, B = 1, LEN = 2;
  return [
    BLOCK, LOOP,
      get(LEN), EQZ, doneIf,
      get(A), BYTE, get(B), BYTE, op.ne, IF, c(0), RETURN, END,
      increment(A), increment(B), get(LEN), c(1), op.sub, set(LEN),
    repeat, END, END, c(1)
  ];
}

export function compileReactor(plan, api, stages = []) {
  const { functions, globals, slots, runIndex, stageIndices } = graphModule(plan, { recover: true, stages });
  const exports = [['memory', 2, 0]], data = [];
  function variable(initial = 0) {
    return globals.push({ initial, mutable: true }) - 1;
  }
  function fn(arity, locals, code, name) {
    const index = functions.push({ arity, locals, code }) - 1;
    if (name) exports.push([name, 0, index]);
    return index;
  }

  // [graph slots | immutable schema, addresses and errors | reply | request]
  // A fresh crab_alloc must never clobber the previous reply. The graph
  // occupies a packed prefix at offset 0 even for multi-input programs.
  let next = slots * MAX_ITEMS * 4;
  function store(bytes) {
    const offset = next;
    next += bytes.length;
    data.push({offset, bytes});
    return offset;
  }
  function error(message) {
    const body = text(message);
    return store(lenbuf([1, ...unsigned(body.length), ...body]));
  }
  const schema = store(lenbuf(text(api.schema)));
  const stagePlans = new Map(stages.map(stage => [stage.name, stage]));
  const names = api.functions.map(({name, address}) => {
    const bytes = text(address);
    const entry = stagePlans.get(name) ?? plan;
    const list = name !== 'run';
    return {
      offset: store(bytes), len: bytes.length, index: stageIndices.get(name) ?? runIndex,
      columns: entry.broadcast ? 0 : entry.inputs.length,
      list, listResult: list && entry.steps.at(-1).op !== 'reduce'
    };
  });
  const badInput = error('invalid or truncated u32 encoding');
  const badRange = error('invalid request buffer');
  const trailing = error('unexpected trailing bytes');
  const badLength = error('input lengths differ');
  const tooLarge = error('batch exceeds ' + MAX_ITEMS + ' items');
  const badArray = error('Array length must be a nonzero power of two');
  const limits = ['maxIterations', 'maxDepth', 'maxTasks']
    .map(key => error('Bend recursion exceeded ' + key));
  const prefix = text('unknown function: ');
  const unknown = store(prefix);
  const reply = (next + 3) & ~3;
  // Allow five bytes per U32 and count. Also leave room to echo any
  // unknown address, even if it fills the entire request arena.
  const maxName = Math.max(...names.map(n => n.len));
  const maxColumns = Math.max(...names.map(n => n.columns));
  const capacity = Math.max(65536, (MAX_ITEMS * 5 + 5) * maxColumns + maxName);
  const request = reply + 4 + 1 + 5 + prefix.length + capacity;
  const pages = Math.ceil((request + capacity) / 65536);
  const bump = variable(request), cursor = variable(), end = variable();

  fn(0, 0, [c(schema)], 'crab_schema');
  // The ABI has no error result for allocation. On overflow reset the
  // arena and trap rather than returning a pointer the host might write to.
  fn(1, 0, [
    get(0), c(request + capacity), global(bump), op.sub, op.gt, IF,
      c(request), put(bump), 0x00,
    END,
    global(bump), global(bump), get(0), op.add, put(bump)
  ], 'crab_alloc');

  const read = fn(0, 3, decoder(cursor, end));
  const write = fn(2, 0, encoder());
  const equals = fn(3, 0, equalBytes());

  const NAME = 0, NAME_LEN = 1, ARGS = 2, ARGS_LEN = 3;
  const TOP = 4, LIST = 5, N = 6, COL = 7, I = 8, SRC = 9, DST = 10, WORD = 11;
  const ENTRY = 12, COLUMNS = 13, LIST_RESULT = 14;
  const reject = (test, ptr) => [test, IF, c(ptr), RETURN, END];
  const outside = (ptr, len) => [
    get(ptr), c(request), op.lt, get(ptr), get(TOP), op.gt, op.or,
    get(len), get(TOP), get(ptr), op.sub, op.gt, op.or
  ];
  const decode = [call(read), set(WORD), reject([global(cursor), EQZ], badInput)];
  const copy = [0xfc, 10, 0, 0]; // memory.copy, both addresses in memory 0
  const finish = [
    c(reply), get(DST), c(reply + 4), op.sub, STORE, c(reply), RETURN
  ];
  const invoke = [
    global(bump), set(TOP), c(request), put(bump), // reclaim even on an error
    reject(outside(NAME, NAME_LEN), badRange),
    get(ARGS_LEN), IF, reject(outside(ARGS, ARGS_LEN), badRange), END,
    c(-1), set(LIST),
    // One decoder and encoder serve all signatures. Select their shapes
    // together with the internal graph function for this address.
    names.map(({list, listResult, columns, index, offset, len}) => [
      get(NAME_LEN), c(len), op.eq, IF,
        get(NAME), c(offset), c(len), call(equals), IF,
          c(index), set(ENTRY), c(columns), set(COLUMNS),
          c(Number(list)), set(LIST), c(Number(listResult)), set(LIST_RESULT),
        END,
      END
    ]),
    get(LIST), c(-1), op.eq, IF,
      c(reply + 4), c(1), STORE8,
      get(NAME_LEN), c(prefix.length), op.add, c(reply + 5), call(write), set(DST),
      get(DST), c(unknown), c(prefix.length), copy,
      get(DST), c(prefix.length), op.add, set(DST),
      get(DST), get(NAME), get(NAME_LEN), copy,
      get(DST), get(NAME_LEN), op.add, set(DST), finish,
    END,
    get(ARGS), put(cursor), get(ARGS), get(ARGS_LEN), op.add, put(end),
    c(1), set(N),
    BLOCK, LOOP,
      get(COL), get(COLUMNS), op.ge, doneIf,
      get(LIST), IF,
        decode, reject([get(WORD), c(MAX_ITEMS), op.gt], tooLarge),
        get(COL), IF, reject([get(WORD), get(N), op.ne], badLength),
        ELSE, get(WORD), set(N), END,
      END,
      c(0), set(I),
      BLOCK, LOOP,
        get(I), get(N), op.ge, doneIf,
        decode, get(DST), get(WORD), STORE,
        get(DST), c(4), op.add, set(DST), increment(I),
      repeat, END, END,
      increment(COL),
    repeat, END, END,
    reject([global(cursor), global(end), op.ne], trailing)
  ];
  if (plan.arrayInputs.length) {
    // The original Array requires a power of two, but chunks may be ragged.
    invoke.push(get(ENTRY), c(runIndex), op.eq, IF,
      reject([get(N), EQZ, get(N), get(N), c(1), op.sub, op.and, op.or], badArray), END);
  }
  for (const index of [runIndex, ...stageIndices.values()]) {
    invoke.push(get(ENTRY), c(index), op.eq, IF, get(N), call(index), set(SRC), END);
  }
  invoke.push(
    limits.map((ptr, i) => reject([global(EXHAUSTED), c(i + 1), op.eq], ptr)),
    c(reply + 4), c(0), STORE8, c(reply + 5), set(DST),
    get(LIST_RESULT), IF, global(OUTPUT_LENGTH), get(DST), call(write), set(DST), END,
    c(0), set(I),
    BLOCK, LOOP,
      get(I), global(OUTPUT_LENGTH), op.ge, doneIf,
      get(SRC), LOAD, get(DST), call(write), set(DST),
      get(SRC), c(4), op.add, set(SRC), increment(I),
    repeat, END, END, finish
  );
  fn(4, 11, invoke, 'crab_invoke');
  return assemble({ functions, globals, exports, data, minPages: pages, maxPages: pages });
}
