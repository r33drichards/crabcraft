-- Lua 5.4, no third-party Lua packages. Pass the build parent directory.
-- Only ComputerCraft services are simulated. Each node runs its own unmodified
-- CrabCraft host modules and each worker loads the real WasmCraft bundle.
local builds = assert(arg[1], "expected build directory")
local workloads = { "traversal", "bloom", "answer", "kernel", "filter", "fib", "map-reduce" }

local function checkList(actual, expected)
  assert(type(actual) == "table" and #actual == #expected, "unexpected list length")
  for i, x in ipairs(expected) do assert(actual[i] == x, "unexpected word at " .. i) end
end

local simulate = assert(loadfile((arg[0]:match("^.*[/\\]") or "") .. "crabcraft-sim.lua"))
simulate({builds=builds, workloads=workloads, workers=2, slots=4}, function(client, wire, artifact, host)
  local warm, routed = wire.warm, wire.routed
  local c = client.env.require("client").connect("gw")
  assert(#c:list().workers == 2, "workers did not register")
  for count, name in ipairs(workloads) do
    for _, ext in ipairs({"yml", "json"}) do client.files[name .. "." .. ext] = artifact(name, ext) end
    assert(loadfile(host .. "crb.lua", "t", client.env))("deploy", name .. ".yml", "-g", "gw")
    -- Let the assignment and its heartbeat converge before reserving the
    -- next slot. A previous heartbeat may still describe that slot as free.
    local timer = client.env.os.startTimer(5)
    repeat local _, t = client.env.os.pullEvent("timer") until t == timer
    local list = c:list()
    assert(#list.workloads == count, "missing deployment: " .. name)
    for _, w in ipairs(list.workloads) do
      assert(w.state == "running" and warm[w.name] == w.worker, "failed placement: " .. w.name)
    end
  end

  local proxy = {}
  for _, name in ipairs(workloads) do
    local schema, err = c:schema(name)
    assert(schema == client.files[name .. ".json"], err or "schema mismatch for " .. name)
    proxy[name] = c:workload(name)
    local method = name == "answer" and "run" or "process"
    assert(proxy[name].__schema.functions["crab:" .. name .. "/compute@0.1.0#" .. method])
  end
  assert(proxy.traversal.process{x={1,2,3,4}} == 42)
  assert(proxy.answer.run{} == 42)
  assert(proxy.kernel.run{x=5} == 22)
  checkList(proxy.kernel.process{x={1,2}}, {10,13})
  checkList(proxy.bloom.process{keys={17,23,41,59}, queries={17,58,41,7}, widths={4,4,4,4}}, {1,0,1,0})

  -- Reject uneven inputs in the reactor, then reuse that very same slot.
  local ok, err = pcall(proxy.bloom.process, {keys={17}, queries={17,58}, widths={4}})
  assert(not ok and tostring(err):match("input lengths differ"), "unexpected reply: " .. tostring(err))
  checkList(proxy.bloom.process{keys={17,23,41,59}, queries={7,41,58,17}, widths={4,4,4,4}}, {0,1,0,1})
  assert(proxy.traversal.process{x={0xffffffff,0x7fffffff,0}} == 2147483651)
  assert(proxy.answer.run{} == 42)
  assert(proxy.kernel.run{x=0xffffffff} == 4)
  checkList(proxy.kernel.process{x={}}, {})
  -- A multi-byte list length and full-width U32 arguments exercise CMVAL.
  local words, results = {}, {}
  for i = 1, 130 do
    words[i] = 0xffffffff - i
    results[i] = (words[i] * 3 + 7) % 0x100000000
  end
  checkList(proxy.kernel.process{x=words}, results)
  checkList(proxy.filter.process{x={2,3,4,5,6}}, {3,5})
  checkList(proxy.fib.process{x={0,1,2,10}}, {0,1,1,55})
  ok, err = pcall(proxy.fib.run, {x=66})
  assert(not ok and tostring(err):match("maxDepth"), tostring(err))
  assert(proxy.fib.run{x=8} == 21)
  ok, err = pcall(proxy["map-reduce"].process, {x={1,2,3}})
  assert(not ok and tostring(err):match("power of two"), tostring(err))
  assert(proxy["map-reduce"].process{x={42,43,40,41}} == 18)

  -- Bypass the typed proxy to exercise invalid raw frames on the wire.
  local function raw(func, bytes)
    return c:request{type="invoke", name="kernel", func=func, params=bytes}
  end
  local bad = raw("missing", "")
  assert(not bad.ok and bad.err == "unknown function: missing", tostring(bad.err))
  bad = raw("crab:kernel/compute@0.1.0#run", string.char(128))
  assert(not bad.ok and bad.err:match("truncated"), tostring(bad.err))
  assert(loadfile(host .. "crb.lua", "t", client.env))("invoke", "kernel", "run", "x=5", "-g", "gw")
  assert(tonumber(client.lastPrint) == 22, "unexpected crb output: " .. tostring(client.lastPrint))
  assert(routed[2] and routed[3] and routed[2] + routed[3] == 21, "expected 21 routed calls")
  print("PASS: 7 warm reactors, 2 workers, 21 routed calls including five rejected inputs")
end)
