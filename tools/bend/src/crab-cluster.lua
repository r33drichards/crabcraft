-- The compiler prepends 'config' with the wire schema and graph schedule.
-- This module runs on the calling computer. All RPCs go through the gateway.
local client = bundled and lib.client or require("client")
local cm = bundled and lib.cmval or require("cmval")
local PROTO, MOD = "crabcraft", 4294967296
local listType = {kind="list", elem="u32"}
local M = {}

local function check(r)
  if not r.ok then error(r.err or "CrabCraft request failed", 0) end
  return r
end

local function positive(n, name)
  assert(type(n) == "number" and n > 0 and n % 1 == 0, name .. " must be a positive integer")
  return n
end

local function verify(C, w)
  assert(w.kind == "reactor" and w.url == config.url and C:schema(w.name) == config.schema,
         "incompatible replica " .. w.name)
end

-- CrabCraft places a name in one slot and may fill all slots of the same
-- computer first. Keep the first running copy per worker. Release temporary
-- duplicate placements once discovery is complete, even on failure.
local function place(C, limit, slots, timeout)
  local created, keep = {}, {}
  local function reserve()
    local listing = check(C:list())
    local live, free, used, names, replicas = {}, {}, {}, {}, {}
    local budget, target = 0, 0
    for _, w in ipairs(listing.workers) do
      if w.alive then
        live[w.id] = true
        free[w.id] = w.free
        budget = budget + w.free
      end
    end
    local function take(w)
      if live[w.worker] and w.state == "running" and not used[w.worker] and #replicas < limit then
        replicas[#replicas + 1] = w
        used[w.worker] = true
        keep[w.name] = true
      end
    end
    for _, w in ipairs(listing.workloads) do
      if w.name:sub(1, #config.prefix) == config.prefix and w.name:sub(#config.prefix + 1):match("^%d+$") then
        verify(C, w)
        names[w.name] = true
        take(w)
      end
    end
    for id in pairs(live) do
      if used[id] or free[id] > 0 then target = target + 1 end
    end
    target = math.min(target, limit)
    local index = 0
    for _ = 1, math.min(slots, budget) do
      if #replicas >= target then break end
      repeat index = index + 1 until not names[config.prefix .. index]
      local name = config.prefix .. index
      check(C:deploy{name=name, wasm=config.url, kind="reactor", schema=config.schema})
      created[#created + 1] = name
      local deadline = os.clock() + timeout
      local ready
      repeat
        for _, w in ipairs(check(C:list()).workloads) do
          if w.name == name and w.state == "running" then
            take(w)
            ready = true
            break
          end
        end
        if not ready then sleep(0.2) end
      until ready or os.clock() >= deadline
      assert(ready, "placement timed out for " .. name .. " from " .. config.url)
    end
    assert(#replicas > 0, "no running replicas or free CrabCraft worker slots")
    table.sort(replicas, function(a, b) return a.worker < b.worker end)
    return replicas
  end

  local ok, result = pcall(reserve)
  local cleanup
  for _, name in ipairs(created) do
    if not ok or not keep[name] then
      local r = C:remove(name)
      if not r.ok then cleanup = "could not remove " .. name .. ": " .. tostring(r.err) end
    end
  end
  if not ok then error(result, 0) end
  if cleanup then error(cleanup, 0) end
  return result
end

-- Lua 5.1 numbers can represent every U32 sum, but a full product can
-- exceed 53 bits. Only the low 16 bits of the cross terms contribute.
local function combine(op, a, b)
  if op == "add" then return (a + b) % MOD end
  if op == "mul" then
    local lo = a % 65536
    return (lo * b + (a - lo) * (b % 65536)) % MOD
  end
  if bit32 then return bit32["b" .. op](a, b) end
  -- Portable fallback for Lua hosts without ComputerCraft's bit32.
  local result, place = 0, 1
  for _ = 1, 32 do
    local x, y = a % 2, b % 2
    if (op == "xor" and x ~= y) or (op == "and" and x + y == 2) or
       (op == "or" and x + y > 0) then result = result + place end
    a, b, place = (a - x) / 2, (b - y) / 2, place * 2
  end
  return result
end

local function word(value)
  assert(type(value) == "number" and value >= 0 and value < MOD and value % 1 == 0, "expected U32")
  return value
end

local function parameters(args, scalar)
  local values, length = {}, nil
  for i, name in ipairs(config.params) do
    local v = args[name]
    if v == nil then v = args[i] end
    if scalar then
      word(v)
    else
      assert(type(v) == "table", "expected list for " .. name)
      length = length or #v
      assert(length == #v, "input lengths differ")
      local count = 0
      for k, x in pairs(v) do
        assert(type(k) == "number" and k >= 1 and k <= length and k % 1 == 0, "expected dense list")
        word(x)
        count = count + 1
      end
      assert(count == length, "expected dense list")
    end
    values[config.inputs[i]] = v
  end
  return values, length
end

local function partition(n, width, cap)
  local sizes = {}
  if config.array then
    local span = 1
    while span < n do span = span * 2 end
    assert(span == n, "Array length must be a nonzero power of two")
    -- Bisect the largest blocks, keeping every Wasm invocation a legal Array.
    while span > cap or (span > 1 and 2 * n / span <= width) do span = span / 2 end
    local blocks = n / span
    for i = 1, blocks do
      if span > 1 and i <= width - blocks then
        sizes[#sizes + 1] = span / 2
        sizes[#sizes + 1] = span / 2
      else sizes[#sizes + 1] = span end
    end
  else
    -- Balance the final wave too. An empty batch still calls the reactor
    -- once to obtain the correct reduction identity or an empty list.
    local waves = math.ceil(n / (cap * width))
    local count = math.max(1, math.min(n, waves * width))
    for i = 1, count do
      sizes[i] = math.floor(n / count) + (i <= n % count and 1 or 0)
    end
  end
  return sizes
end

-- Each shard can reference at most 'count' distinct global indices.
-- Assign each a dense local index. Pack the requested words for a gather,
-- or keep the reverse mapping for a scatter's partial ORs. The sentinel
-- count preserves out-of-range reads (zero) and writes (ignored).
local function indexed(action, vectors, first, count)
  local values, indices = vectors[action.inputs[1]], vectors[action.inputs[2]]
  local slots, targets, data, keys = {}, {}, {}, {}
  for i = 1, count do
    local global = indices[first + i - 1]
    if global < #values and not slots[global] then
      slots[global] = #targets
      targets[#targets + 1] = global + 1
    end
    keys[i] = slots[global] or count
  end
  for i = 1, count do
    if action.op == "scatter" then data[i] = values[first + i - 1]
    else data[i] = values[targets[i]] or 0 end
  end
  return cm.encode_params({listType, listType}, {data, keys}), targets
end

local function encode(action, vectors, first, count)
  if action.indexed then return indexed(action, vectors, first, count) end
  local types, args = {}, {}
  for i, id in ipairs(action.inputs) do
    local column = vectors[id]
    if action.method == "run" then
      types[i], args[i] = "u32", column
    else
      types[i] = listType
      if count == #column then args[i] = column
      else
        local slice = {}
        for j = 1, count do slice[j] = column[first + j - 1] end
        args[i] = slice
      end
    end
  end
  return cm.encode_params(types, args)
end

local function decode(action, bytes, count)
  local scalar = action.op == "reduce" or action.method == "run"
  local value, pos = cm.decode(scalar and "u32" or listType, bytes)
  assert(pos == #bytes + 1, "trailing bytes in shard result")
  if scalar then return word(value) end
  assert(#value == count or (action.op == "filter" and #value < count), "incorrect shard length")
  for _, n in ipairs(value) do word(n) end
  return value
end

function M.connect(gateway, options)
  local opts = options or {}
  local limit = positive(opts.maxWorkers or 32, "maxWorkers")
  local slots = positive(opts.maxSlots or 32, "maxSlots")
  local timeout = positive(opts.timeout or 120, "timeout")
  local cap = positive(opts.chunkSize or config.maxItems, "chunkSize")
  assert(cap <= config.maxItems, "chunkSize exceeds reactor batch limit")
  if not config.methods.process then limit = 1 end
  local C = client.connect(gateway, {attempts=8})
  local pool, replicas, stats, seen = {}, {}, {}, {}
  local nonce = ("bend:%d:%d:"):format(os.getComputerID(), math.random(1, 2147483646))
  local seq = 0

  function pool.refresh()
    replicas = place(C, limit, slots, timeout)
    return #replicas
  end

  function pool.remove()
    local current = {}
    for _, w in ipairs(check(C:list()).workloads) do current[w.name] = w end
    for _, r in ipairs(replicas) do
      if current[r.name] then verify(C, current[r.name]) end
    end
    for _, r in ipairs(replicas) do
      if current[r.name] then check(C:remove(r.name)) end
    end
    replicas = {}
  end

  function pool.stats() return stats end
  local function start(n)
    assert(#replicas > 0, "replicas removed, call refresh first")
    stats = {replicas=#replicas, items=n, workers=0, workerIds={}, requests=0, waves=0}
    seen = {}
  end

  -- Send an entire wave before waiting. The stock synchronous client would
  -- discard out-of-order replies. Correlate by gateway and per-invocation ID.
  local function dispatch(action, vectors, sizes)
    local out, carry, first = {}, nil, 1
    local scatter = action.indexed and action.op == "scatter"
    if scatter then
      for i = 1, stats.items do out[i] = 0 end
    end
    for base = 1, #sizes, #replicas do
      local pending, replies, targets = {}, {}, {}
      local width = math.min(#replicas, #sizes - base + 1)
      stats.waves = stats.waves + 1
      for i = 1, width do
        local replica, count = replicas[i], sizes[base + i - 1]
        seq = seq + 1
        local id = nonce .. seq
        pending[id] = i
        local params, mapping = encode(action, vectors, first, count)
        targets[i] = mapping
        assert(rednet.send(C.gw, {type="invoke", id=id, name=replica.name,
          func=config.methods[action.method], params=params}, PROTO), "rednet send failed")
        first = first + count
        stats.requests = stats.requests + 1
        if not seen[replica.worker] then
          seen[replica.worker] = true
          stats.workers = stats.workers + 1
          stats.workerIds[stats.workers] = replica.worker
        end
      end
      local deadline = os.clock() + timeout
      while next(pending) do
        local left = deadline - os.clock()
        assert(left > 0, "timed out waiting for " .. action.method .. " shards")
        local sender, msg = rednet.receive(PROTO, left)
        if sender == C.gw and type(msg) == "table" and pending[msg.id] and not msg.status then
          replies[pending[msg.id]] = msg
          pending[msg.id] = nil
        end
      end
      -- Drain all replies before reporting an error. Never publish partial
      -- results or apply a reduction twice if the network duplicates a reply.
      for i, reply in ipairs(replies) do
        local index = base + i - 1
        if not reply.ok then error(action.method .. " shard " .. index .. ": " .. tostring(reply.err), 0) end
        local value = decode(action, reply.result, sizes[index])
        if action.method == "run" then return value end
        if action.op == "reduce" then
          carry = carry and combine(action.combine, carry, value) or value
        elseif scatter then
          for j, dest in ipairs(targets[i]) do
            out[dest] = combine("or", out[dest], value[j])
          end
        else
          for _, x in ipairs(value) do
            out[#out + 1] = carry and combine(action.combine, carry, x) or x
          end
          if action.op == "scan" then carry = out[#out] end
        end
      end
    end
    if action.op == "reduce" then return carry end
    return out
  end

  if config.methods.run then
    function pool.run(args)
      local values = parameters(args or {}, true)
      start(1)
      return dispatch({method="run", inputs=#config.params > 0 and config.inputs or {}}, values, {1})
    end
  end

  if config.methods.process then
    function pool.process(args)
      local vectors, n = parameters(args, false)
      start(n)
      local sizes = partition(n, #replicas, cap)
      if #sizes == 1 then return dispatch(config.direct, vectors, sizes) end
      for _, action in ipairs(config.schedule) do
        vectors[action.output] = dispatch(action, vectors, sizes)
        for _, id in ipairs(action.release or {}) do vectors[id] = nil end
      end
      return vectors[config.direct.output]
    end
  end

  pool.refresh()
  return pool
end

return M
