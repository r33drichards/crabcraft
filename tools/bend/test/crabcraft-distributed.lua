-- Exercise the generated coordinator as an ordinary ComputerCraft client.
-- Each scenario starts with three available workers and no deployments.
local builds = assert(arg[1], "expected build directory")
local simulate = assert(loadfile((arg[0]:match("^.*[/\\]") or "") .. "crabcraft-sim.lua"))

local function check(actual, expected)
  if type(expected) == "number" then
    assert(actual == expected, ("got %s, expected %s"):format(actual, expected))
    return
  end
  assert(type(actual) == "table" and #actual == #expected, "unexpected list length")
  for i, word in ipairs(expected) do
    assert(actual[i] == word, ("word %d: got %s, expected %s"):format(i, actual[i], word))
  end
end

local function scenario(name, exercise, options, slots)
  local count = options and options.maxWorkers or 3
  local config = {builds=builds, workloads={name}, workers=3, slots=slots or 1}
  simulate(config, function(client, wire, artifact, host)
    local file = name .. "-cluster.lua"
    local f = assert(io.open(builds .. "/" .. name .. "/" .. file, "rb"))
    local env = client.env
    if name == "traversal" then
      -- The release client has a single library and no loose host modules.
      local library = assert(loadfile(host .. "../dist/crblib.lua", "t", env))()
      env = setmetatable({require=function(id)
        assert(id == "crblib", "expected bundled client library")
        return library
      end}, {__index=env})
    end
    local module = assert(load(f:read("a"), "@" .. file, "t", env))()
    f:close()
    local c = client.env.require("client").connect("gw")
    assert(#c:list().workers == 3, "workers did not register")
    if config.slots > 1 then
      -- Expand a smaller pool. First-fit placement can fill both slots on
      -- the same worker before the next worker receives a replica.
      local first = module.connect("gw", {maxWorkers=1})
      check(first.run{x=5}, 22)
      assert(#c:list().workloads == 1)
    end
    local pool = module.connect("gw", options)
    local placed = c:list().workloads
    assert(#placed == count, "expected " .. count .. " deployed replicas")
    for _, w in ipairs(placed) do
      assert(w.state == "running" and wire.warm[w.name] == w.worker, "failed placement: " .. w.name)
    end
    if config.slots > 1 then
      local total = 0
      for _ in pairs(wire.warm) do total = total + 1 end
      assert(total > #placed, "first-fit duplicate cleanup did not run")
      assert(pool.refresh() == 3 and #c:list().workloads == 3)
    end
    -- Count actual gateway -> worker calls independently of pool.stats().
    local function call(method, args, expected, workers)
      local before = #wire.calls
      check(pool[method](args), expected)
      local stats, seen, distinct = pool.stats(), {}, 0
      for i = before + 1, #wire.calls do
        local id = wire.calls[i]
        if not seen[id] then seen[id] = true; distinct = distinct + 1 end
      end
      assert(distinct == workers, ("expected %d workers, observed %d"):format(workers, distinct))
      assert(stats.workers == distinct and stats.requests == #wire.calls - before, "incorrect shard stats")
      assert(#stats.workerIds == distinct)
      for _, id in ipairs(stats.workerIds) do assert(seen[id]); seen[id] = nil end
      assert(stats.waves >= 1 and stats.waves <= stats.requests, "incorrect wave count")
      return stats
    end
    exercise(pool, call, wire)
    -- A second connection must reuse warm replicas even with no free slots.
    if name == "kernel" then
      pool = module.connect("gw", options)
      call("run", {x=5}, 22, 1)
      assert(#c:list().workloads == count, "duplicate replicas")
    end
    if count == 1 and name == "kernel" then
      -- An independently managed deployment of the same binary must survive.
      assert(c:deploy{name="manual", kind="reactor", wasm="file:" .. name .. ".wasm",
        schema=artifact(name, "json")}.ok)
      client.env.sleep(1)
    end
    pool.remove()
    local left = c:list().workloads
    if count == 1 and name == "kernel" then
      assert(#left == 1 and left[1].name == "manual")
      assert(c:workload("manual").run{x=5} == 22)
    else
      assert(#left == 0, "replicas left behind")
    end
    print(("PASS: %s, %d replicas, %d routed calls"):format(name, count, #wire.calls))
  end)
end

scenario("kernel", function(_, call, wire)
  local x, y = {}, {}
  for i = 1, 23 do x[i], y[i] = i, 3 * i + 7 end
  -- A sequential implementation will time out. An implementation joining in
  -- arrival order will permute these uneven shards and fail the word checks.
  wire.reverseNext(3)
  local stats = call("process", {x=x}, y, 3)
  assert(wire.reversed and stats.waves == 1 and stats.requests == 3)
  call("process", {x={}}, {}, 1)
  call("run", {x=0xffffffff}, 4, 1)
end)

scenario("kernel", function(_, call)
  local x, y = {}, {}
  for i = 1, 4101 do x[i], y[i] = i, 3 * i + 7 end
  local stats = call("process", {x=x}, y, 1)
  assert(stats.waves >= 2 and stats.requests >= 2, "exceeded per-reactor input limit")
end, {maxWorkers=1})

scenario("kernel", function(pool, call, wire)
  wire.dropNext = true
  local ok, err = pcall(pool.process, {x={1,2,3}})
  assert(not wire.dropNext and not ok and tostring(err):match("timed out"), tostring(err))
  -- No stale or partial results may leak into the next call. More than
  -- three full 4096-word batches forces a second wave on a healthy pool.
  local x, y = {}, {}
  for i = 1, 12289 do x[i], y[i] = i, 3 * i + 7 end
  local stats = call("process", {x=x}, y, 3)
  assert(stats.requests >= 4 and stats.waves >= 2)
end, {maxWorkers=3, timeout=2}, 2)

scenario("answer", function(_, call)
  call("run", {}, 42, 1)
end, {maxWorkers=1})

scenario("permutation", function(_, call, wire)
  -- Destination 7 receives two writes within the first shard and more
  -- from remote shards. Out-of-bounds writes vanish and reads return zero.
  wire.reverseNext(3)
  call("process", {
    values={1,2,8,16,32,64,128,256,512,1024,2048},
    dest={7,7,10,99,7,0,0,2,7,10,0xffffffff},
    query={10,0,7,11,2,9,10,0xffffffff,7,0,2}
  }, {1032,192,547,0,256,0,1032,0,547,192,256}, 3)
end)

scenario("prefix", function(_, call)
  -- Products near 2^64 require exact low words even on double-only hosts.
  local x, expected, product = {}, {}, 1
  for i = 1, 31 do
    x[i] = 0xffffffff - i * 34442
    product = (product * x[i]) & 0xffffffff
    expected[i] = product
  end
  call("process", {x=x}, expected, 3)
end, {maxWorkers=3, chunkSize=4})

scenario("traversal", function(_, call)
  local x, sum = {}, 0
  for i = 1, 41 do
    x[i] = 0xffffffff - i
    sum = (sum + (x[i] + 1) * 3) & 0xffffffff
  end
  call("process", {x=x}, sum, 3)
  call("process", {x={}}, 0, 1)
end)

scenario("filter", function(_, call, wire)
  wire.reverseNext(3)
  call("process", {x={1,5,1,2,4,6,8,7,9,3,11}}, {1,5,1,7,9,3,11}, 3)
  call("process", {x={2,4,6,8,10,12}}, {}, 3)
end)

scenario("fib", function(pool, call)
  local ok, err = pcall(pool.process, {x={66,1,2,3,4,5}})
  assert(not ok and tostring(err):match("maxDepth"), tostring(err))
  call("process", {x={0,1,2,3,4,5,6,7,8,9,10}}, {0,1,1,2,3,5,8,13,21,34,55}, 3)
end)

scenario("map-reduce", function(pool, call)
  -- A non-power-of-two cannot become valid by cutting it into smaller arrays.
  assert(not pcall(pool.process, {x={42,43,44}}))
  local x, sum = {}, 0
  for i = 1, 32 do x[i] = i; sum = sum + 3 * (i ~ 42) end
  call("process", {x=x}, sum, 3)
end)

scenario("product", function(pool, call)
  assert(not pcall(pool.process, {x={1,2}, y={3}}))
  call("run", {x=0xffffffff,y=2}, 0xfffffffe, 1)
  call("process", {x={1,2,3,4,5,6,7},y={7,6,5,4,3,2,1}}, {7,12,15,16,15,12,7}, 3)
end)

scenario("pipeline", function(_, call)
  -- Every inclusive sum contributes to the final XOR, including prior shards.
  local x, y, carry, total = {}, {}, 0, 0
  for i = 1, 29 do
    x[i], y[i] = i * 1234567, 97 - i
    carry = (carry + (3 * x[i] + 7) * y[i]) & 0xffffffff
    total = total ~ carry
  end
  call("process", {x=x, y=y}, total, 3)
end)

scenario("bloom", function(_, call)
  -- Every positive query refers to a key from another six-element shard.
  -- Running the three complete Bloom filters independently returns all zeros.
  local keys, queries, widths, hits = {}, {}, {}, {}
  for i = 1, 18 do
    keys[i], widths[i] = i, 18
    local absent = (i - 1) % 3 == 0
    queries[i] = absent and 99 + i or ((i + 5) % 18) + 1
    hits[i] = absent and 0 or 1
  end
  call("process", {keys=keys, queries=queries, widths=widths}, hits, 3)
end)

print("PASS: automatic distribution across three workers")
