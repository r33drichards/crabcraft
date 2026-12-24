-- Run unmodified CrabCraft host modules and WasmCraft on independent Lua
-- environments. Only the ComputerCraft services and the clock are simulated.
-- Reloading this chunk creates a fresh gateway and fresh worker filesystems.
local config, scenario = ...
local builds = config.builds
local crab = os.getenv("CRABCRAFT_ROOT") or (arg[0]:match("^.*[/\\]") or "") .. "../../.."
local host = crab .. "/host/"
local workloads = config.workloads

local function read(path)
  local f = assert(io.open(path, "rb"))
  local bytes = f:read("a")
  f:close()
  return bytes
end

local bundle = read(assert(os.getenv("WASMCRAFT_ROOT")) .. "/dist/wasmcraft.lua")
local function artifact(name, suffix)
  return read(builds .. "/" .. name .. "/" .. name .. "." .. suffix)
end

-- Modem messages cross a machine boundary, including binary strings.
local function copy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, x in pairs(v) do out[k] = copy(x) end
  return out
end

local nodes, hosts, now = {}, {}, 0
local wire = { routed = {}, warm = {}, calls = {} }
local compiled, batch = {}, nil

-- Delay the indicated number of worker replies until all are in flight,
-- then forward them in reverse *request* order through the real gateway.
function wire.reverseNext(count)
  assert(not batch)
  batch = {size = count, ids = {}, replies = {}, received = 0}
  wire.reversed = false
end

local function route(from, to, msg, proto)
  assert(nodes[from].open and nodes[to].open)
  local function deliver()
    nodes[to].env.os.queueEvent("rednet_message", from, copy(msg), proto)
  end
  if msg.type == "invoke" and from == 1 then
    assert(to >= 2 and to <= config.workers + 1, "unexpected worker")
    wire.routed[to] = (wire.routed[to] or 0) + 1
    table.insert(wire.calls, to)
    if batch then table.insert(batch.ids, msg.id) end
  elseif msg.type == "invoke-reply" and wire.dropNext then
    wire.dropNext = false
    return true
  elseif msg.type == "invoke-reply" and batch then
    assert(to == 1 and not batch.replies[msg.id], "unexpected response")
    batch.replies[msg.id] = deliver
    batch.received = batch.received + 1
    if batch.received == batch.size then
      for i = batch.size, 1, -1 do batch.replies[batch.ids[i]]() end
      wire.reversed, batch = true, nil
    end
    return true
  end
  deliver()
  return true
end

local function node(label)
  local id = #nodes + 1
  local n = { files = {}, events = {}, timers = {}, label = label }
  nodes[id] = n
  local files = n.files
  local env = setmetatable({ package = {} }, { __index = _G })
  env._G = env
  local loaded = {}
  function env.require(name)
    if not loaded[name] then
      loaded[name] = assert(loadfile(host .. name .. ".lua", "t", env))(name) or true
    end
    return loaded[name]
  end
  function env.loadfile(path)
    return load(assert(files[path], path), "@" .. path, "t", env)
  end
  env.fs = {
    exists = function(path) return files[path] ~= nil end,
    makeDir = function(path) files[path] = true end,
    delete = function(path) files[path] = nil end,
    open = function(path, mode)
      if mode:sub(1, 1) == "w" then files[path] = "" end
      if not files[path] then return nil end
      return {
        write = function(data) files[path] = files[path] .. data end,
        readAll = function() return files[path] end, close = function() end
      }
    end
  }
  -- The host uses io.open for gateway discovery and its local id cache.
  env.io = { open = function(path, mode)
    local h = env.fs.open(path, mode)
    if not h then return nil end
    return { read = h.readAll, write = function(_, s) h.write(s) end, close = h.close }
  end }
  local seq = 0
  env.os = {
    getComputerLabel = function() return label end,
    getComputerID = function() return id end,
    -- The gateway prints integer seconds with %d, as on ComputerCraft.
    clock = function() return id == 1 and math.floor(now) or now end,
    time = function() return now end,
    epoch = function() return math.floor(now * 1000) end,
    cancelTimer = function(timer) n.timers[timer] = nil end,
    pullEvent = coroutine.yield, pullEventRaw = coroutine.yield,
    queueEvent = function(...) table.insert(n.events, table.pack(...)) end,
    startTimer = function(seconds)
      seq = seq + 1
      n.timers[seq] = now + seconds
      return seq
    end
  }
  function env.sleep(seconds)
    local timer = env.os.startTimer(seconds or 0)
    repeat local _, t = env.os.pullEvent("timer") until t == timer
  end
  env.os.sleep = env.sleep
  env.peripheral = { find = function(kind, fn)
    if kind == "modem" then fn("back") end
  end }
  env.rednet = {
    open = function(side) assert(side == "back"); n.open = true end,
    host = function(proto, name) hosts[proto .. ":" .. name] = id end,
    lookup = function(proto, name) return hosts[proto .. ":" .. (name or "gw")] end,
    send = function(to, msg, proto) return route(id, to, msg, proto) end,
    receive = function(proto, timeout)
      local timer = timeout and env.os.startTimer(timeout)
      while true do
        local ev, sender, msg, protocol = env.os.pullEvent()
        if ev == "rednet_message" and protocol == proto then
          if timer then n.timers[timer] = nil end
          return sender, msg, protocol
        elseif ev == "timer" and timer == sender then return nil end
      end
    end
  }
  function env.print(s)
    n.lastPrint = s
    print(label .. " | " .. s)
    assert(not s:match("task error:") and not s:match("FAILED"), s)
    local workload, count = s:match("worker: '([^']+)' transpiled (%d+) fns")
    if workload then
      assert(not s:match("%(%d+ interp%)"), s)
      assert(not compiled[workload] and tonumber(count) > 0, "unexpected warm cache: " .. workload)
      compiled[workload] = id
    end
    local name = s:match("worker: '([^']+)' %(reactor%) warm")
    if name then
      assert(compiled[name] == id and not wire.warm[name], "unexpected reactor load: " .. name)
      wire.warm[name] = id
    end
  end
  n.env = env
  return n
end

local function boot(n, fn, ...)
  n.thread = coroutine.create(fn)
  n.env.os.queueEvent(...)
end

local gateway = node("gw")
boot(gateway, assert(loadfile(host .. "gateway.lua", "t", gateway.env)), "gw")
for i = 1, config.workers do
  local worker = node("worker" .. i)
  worker.files.wasmcraft = bundle
  for _, name in ipairs(workloads) do worker.files[name .. ".wasm"] = artifact(name, "wasm") end
  boot(worker, assert(loadfile(host .. "worker.lua", "t", worker.env)), "gw", "--slots", tostring(config.slots))
end

local client = node("client")
boot(client, function()
  scenario(client, wire, artifact, host)
end)

-- Deliver queued events in turns. Jump the virtual clock only when all
-- computers are waiting. Bound the simulation so lost messages fail the test.
for _ = 1, 10000 do
  local idle = true
  for _, n in ipairs(nodes) do
    local ev = table.remove(n.events, 1)
    if ev then
      idle = false
      if not n.filter or n.filter == ev[1] then
        local ok, filter = coroutine.resume(n.thread, table.unpack(ev, 1, ev.n))
        if not ok then error(n.label .. ": " .. debug.traceback(n.thread, tostring(filter))) end
        if coroutine.status(n.thread) == "dead" then
          if n == client then return end
          error(n.label .. " stopped unexpectedly")
        end
        n.filter = filter
      end
    end
  end
  if idle then
    local deadline = math.huge
    for _, n in ipairs(nodes) do
      for _, t in pairs(n.timers) do deadline = math.min(deadline, t) end
    end
    assert(deadline < math.huge, "cluster deadlock")
    now = deadline
    for _, n in ipairs(nodes) do
      for timer, t in pairs(n.timers) do
        if t <= now then n.env.os.queueEvent("timer", timer); n.timers[timer] = nil end
      end
    end
  end
end
error("cluster exceeded event budget")
