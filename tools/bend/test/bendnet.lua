-- Run one copy of bendnet.lua per computer. Lua coroutines simulate workers.
local dir = ...
local function read(file)
  local f = assert(io.open(dir .. "/" .. file, "rb"))
  local data = f:read("*a")
  f:close()
  return data
end
local small, large = read("small.wasm"), read("large.wasm")
assert(#small < 4096 and #large > 8192)
local function fails(text, fn, ...)
  local ok, err = pcall(fn, ...)
  assert(not ok and tostring(err):find(text, 1, true), tostring(err))
end
local function loadcc(path, env)
  return assert(loadfile("bridge/cc/" .. path .. ".lua", "t", setmetatable(env, {__index=_G})))
end

local now, pending, workers, packets = 0, {}, {}, {}
local clock = {clock=function() return now end}
local function worker(id)
  local w = {files={}, moves=0}
  workers[id] = w
  local fs = {
    exists=function(name) return w.files[name] ~= nil end,
    getSize=function(name) return #w.files[name] end,
    delete=function(name) w.files[name] = nil end,
    move=function(from, to)
      assert(not w.files[to])
      if w.full then error("disk full") end
      w.moves = w.moves + 1
      w.files[to], w.files[from] = assert(w.files[from]), nil
    end,
    open=function(name, mode)
      if mode == "rb" then
        return {readAll=function() return w.files[name] end, close=function() end}
      end
      assert(mode == "wb" and not w.files[name])
      return {write=function(data) w.files[name] = data end, close=function() end}
    end,
  }
  local rednet = {}
  function rednet.receive(protocol)
    assert(protocol == "bendnet/1")
    return coroutine.yield()
  end
  function rednet.send(to, m, protocol)
    assert(protocol == "bendnet/1" and to == 7)
    if w.drop == m.seq or w.silent then
      w.drop = nil
      return true
    end
    -- Stale or unrelated packets must never satisfy a live request.
    pending[#pending+1] = {99, {type="ack", id=m.id, seq=m.seq, ok=false}}
    pending[#pending+1] = {id, {type="ack", id=m.id, seq=m.seq-1, ok=false}}
    pending[#pending+1] = {id, m}
    return true
  end
  local net = loadcc("bendnet", {rednet=rednet, os=clock, fs=fs})()
  w.resume = coroutine.wrap(function() net.serve(7) end)
  w.resume()
  return w
end

local first, second = worker(11), worker(12)
local live = {{id=12, alive=true, free=0}, {id=11, alive=true, free=1},
              {id=13, alive=false}, {id=11, alive=true}}
local client = {}
function client.connect(gateway)
  assert(gateway == "gw")
  return {list=function() return {ok=true, workers=live} end}
end
local rednet = {}
function rednet.send(id, msg, protocol)
  assert(protocol == "bendnet/1")
  local w = assert(workers[id])
  packets[id] = (packets[id] or 0) + 1
  w.resume(7, msg)
  return true
end
function rednet.receive(protocol, timeout)
  assert(protocol == "bendnet/1" and timeout > 0)
  if #pending > 0 then return table.unpack(table.remove(pending, 1)) end
  now = now + timeout
end
local net = loadcc("bendnet", {rednet=rednet, os=clock,
  require=function(name) assert(name == "crblib"); return {client=client} end})()
local name, other = net.filename(large), net.filename(small)
assert(#name == 26 and name:match("^bend%-[a-f0-9]+%.wasm$") and name ~= other)

first.drop, second.drop = 1, math.ceil(#large / 4096)
local report = net.publish("gw", name, large)
assert(report.workers == 2 and report.installed == 2 and report.reused == 0)
assert(report.workerIds[1] == 11 and report.workerIds[2] == 12)
for id, w in pairs(workers) do
  assert(packets[id] == math.ceil(#large / 4096) + 1)
  assert(w.files[name] == large and w.moves == 1)
end
assert(now == 6)
assert(net.publish("gw", name, large).reused == 2)
assert(first.moves == 1 and second.moves == 1)

-- A failed worker leaves other successful installs reusable on the next call.
second.full = true
fails("disk full", net.publish, "gw", other, small)
assert(first.files[other] == small and not second.files[other])
for fn in pairs(second.files) do assert(fn == name) end
second.full = false
local retry = net.publish("gw", other, small)
assert(retry.reused == 1 and retry.installed == 1)
first.files[other] = ("!"):rep(#small)
fails("existing file differs", net.publish, "gw", other, small)
assert(first.files[other] == ("!"):rep(#small))
first.silent = true
local started, count = now, packets[11]
fails("no Bend ACK", net.publish, "gw", name, large, {timeout=0.25, retries=1})
assert(now == started + 0.5 and packets[11] == count + 2)
first.silent = false
assert(net.publish("gw", name, large).reused == 2)
local fake = "\0asm\1\0\0\0bad"
fails("incorrect Bend filename", net.publish, "gw", "../startup.lua", small)
fails("Wasm reactor", net.publish, "gw", net.filename(fake), fake)
fails("256 KiB", net.filename, ("!"):rep(262145))
live = {{id=11, alive=false}}
fails("no live", net.publish, "gw", name, large)

-- Exercise receiver checks without trusting validation on the sending side.
local target = worker(14)
local function put(sender, file, bytes, size, seq)
  target.resume(sender, {type="put", id="test", name=file, size=size or #bytes,
                         data=bytes, seq=seq or 1})
  local ack = pending[#pending]
  pending = {}
  return ack and ack[2]
end
assert(not put(8, other, small))
assert(not put(7, "../startup.lua", small).ok)
assert(not put(7, net.filename(fake), fake).ok)
local badExport = small:gsub("crab_invoke", "bad_export!")
assert(not put(7, net.filename(badExport), badExport).ok)
assert(not put(7, name, small).ok)
assert(not put(7, other, small, 262145).ok)
assert(not put(7, name, large:sub(4097,8192), #large, 2).ok)
assert(put(7, name, large:sub(1,4096), #large).ok)
now = now + 61
assert(not put(7, name, large:sub(4097,8192), #large, 2).ok)
assert(not next(target.files))
assert(put(7, other, small).ok and target.files[other] == small)

-- The startup wrapper must preserve upstream worker arguments.
local function wrapper(...)
  local forwarded, trust
  loadcc("bend-worker", {
    fs={exists=function(path) return path == "worker" end},
    parallel={waitForAny=function(a,b) a(); b() end},
    shell={run=function(...) forwarded=table.concat({...}," "); return true end},
    require=function(name)
      assert(name == "bendnet")
      return {serve=function(id) trust=id end}
    end,
  })(...)
  assert(forwarded == "worker gw --slots 1")
  return trust
end
assert(wrapper("gw", "--compiler", "7", "--slots", "1") == 7)
assert(wrapper("gw", "--slots", "1", "--open") == nil)
fails("select --compiler", wrapper, "gw")
fails("select --compiler", wrapper, "gw", "--compiler", "7", "--open")
fails("expected --compiler", wrapper, "gw", "--compiler", "-2")
fails("expected --compiler", wrapper, "gw", "--compiler")
print("Bendnet OK")
