-- Push the local compiler's reactor directly to each worker before deployment.
-- This is a trusted-modem protocol. Computer IDs and checksums are not secrets.
local M = {}
local PROTOCOL = "bendnet/1"
local LIMIT, CHUNK, TTL = 256 * 1024, 4096, 60

-- Keep every intermediate below 2^53, including on double-only Lua machines.
-- Format in 16-bit halves for ComputerCraft's signed integer conversions.
function M.filename(bytes)
  assert(type(bytes) == "string" and #bytes <= LIMIT, "expected at most 256 KiB of Wasm")
  local a, b = 1, 7
  for i = 1, #bytes do
    local x = bytes:byte(i)
    a = (a * 65599 + x) % 4294967291
    b = (b * 65587 + x) % 4294967279
  end
  return ("bend-%04x%04x%04x%04x.wasm"):format(
    math.floor(a / 65536), a % 65536, math.floor(b / 65536), b % 65536)
end

-- Check the container emitted by compileReactor. No imports, start function,
-- custom sections or extra exports. WasmCraft still owns instruction validation.
local function reactor(bytes)
  if bytes:sub(1, 8) ~= "\0asm\1\0\0\0" then return false end
  local pos = 9
  local function uleb()
    local value, place = 0, 1
    for _ = 1, 3 do
      local c = bytes:byte(pos)
      if not c then return nil end
      pos = pos + 1
      value = value + (c % 128) * place
      if c < 128 then return value end
      place = place * 128
    end
  end
  for _, section in ipairs({1, 3, 5, 6, 7, 10, 11}) do
    if bytes:byte(pos) ~= section then return false end
    pos = pos + 1
    local len = uleb()
    if not len or len == 0 or pos + len > #bytes + 1 then return false end
    local stop = pos + len
    if section == 7 then
      if uleb() ~= 4 then return false end
      for _, key in ipairs({"memory", "crab_schema", "crab_alloc", "crab_invoke"}) do
        if uleb() ~= #key or bytes:sub(pos, pos + #key - 1) ~= key then return false end
        pos = pos + #key
        if bytes:byte(pos) ~= (key == "memory" and 2 or 0) then return false end
        pos = pos + 1
        if not uleb() then return false end
      end
      if pos ~= stop then return false end
    end
    pos = stop
  end
  return pos == #bytes + 1
end

local function matches(path, bytes)
  if fs.getSize(path) ~= #bytes then return false end
  local file = assert(fs.open(path, "rb"))
  local ok, data = pcall(file.readAll)
  file.close()
  return ok and data == bytes
end

local function install(name, bytes)
  assert(reactor(bytes), "expected a Bend Wasm reactor")
  assert(M.filename(bytes) == name, "checksum mismatch")
  if fs.exists(name) then
    assert(matches(name, bytes), "existing file differs")
    return "reused"
  end
  -- Keep partial files out of the file: URL namespace. Never replace an
  -- existing destination, including on a retry after a lost final ACK.
  local tmp = "." .. name .. ".part"
  assert(not fs.exists(tmp), "stale partial file " .. tmp)
  local file = assert(fs.open(tmp, "wb"))
  local ok, err = pcall(function()
    local written, reason = pcall(file.write, bytes)
    file.close()
    assert(written, reason)
    assert(matches(tmp, bytes), "incomplete write")
    fs.move(tmp, name)
  end)
  if not ok then
    if fs.exists(tmp) then fs.delete(tmp) end
    error(err, 0)
  end
  return "installed"
end

local function integer(n, min, max)
  return type(n) == "number" and n >= min and n <= max and n % 1 == 0
end

-- One bounded, stop-and-wait upload per worker. Duplicate chunks are ACKed
-- without appending. After completion retain only the last chunk for retries.
function M.serve(compiler)
  assert(compiler == nil or integer(compiler, 0, 2147483647), "invalid compiler ID")
  local active
  local function accept(sender, m)
    assert(type(m.name) == "string" and #m.name == 26 and m.name:match("^bend%-[a-f0-9]+%.wasm$"),
           "invalid filename")
    assert(integer(m.size, 8, LIMIT) and integer(m.seq, 1, math.ceil(m.size / CHUNK))
      and type(m.data) == "string" and #m.data == math.min(CHUNK, m.size - (m.seq - 1) * CHUNK),
      "invalid chunk")
    local now = os.clock()
    if active and now - active.last >= TTL then active = nil end
    if not active or active.sender ~= sender or active.id ~= m.id then
      assert(m.seq == 1, "restart upload")
      assert(not active or active.done or active.sender == sender, "worker busy")
      active = {sender=sender, id=m.id, name=m.name, size=m.size, seq=0, chunks={}}
    end
    local s = active
    assert(s.name == m.name and s.size == m.size, "transfer changed")
    if m.seq == s.seq then
      assert(m.data == s.data, "chunk changed")
      s.last = now
      return s.done or "next"
    end
    assert(not s.done and m.seq == s.seq + 1, "unexpected chunk")
    s.last, s.seq, s.data, s.chunks[m.seq] = now, m.seq, m.data, m.data
    if m.seq * CHUNK < m.size then return "next" end
    active = nil
    s.done = install(m.name, table.concat(s.chunks))
    s.chunks = nil
    active = s
    return s.done
  end
  while true do
    local sender, m = rednet.receive(PROTOCOL, active and TTL or nil)
    if not sender then
      active = nil
    elseif (compiler == nil or compiler == sender) and type(m) == "table" and m.type == "put"
        and type(m.id) == "string" and #m.id <= 32 and integer(m.seq, 1, LIMIT / CHUNK) then
      local ok, status = pcall(accept, sender, m)
      rednet.send(sender, {type="ack", id=m.id, seq=m.seq, ok=ok, status=tostring(status)}, PROTOCOL)
    end
  end
end

local function send(worker, m, timeout, retries)
  for _ = 1, retries + 1 do
    if rednet.send(worker, m, PROTOCOL) then
      local deadline = os.clock() + timeout
      while true do
        local remaining = deadline - os.clock()
        if remaining <= 0 then break end
        local id, r = rednet.receive(PROTOCOL, remaining)
        if not id then break end
        if id == worker and type(r) == "table" and r.type == "ack" and r.id == m.id
            and r.seq == m.seq then
          if r.ok ~= true then error("worker #" .. worker .. ": " .. tostring(r.status), 0) end
          return r.status
        end
      end
    end
  end
  error("no Bend ACK from worker #" .. worker .. " for chunk " .. m.seq, 0)
end

function M.publish(gateway, name, bytes, options)
  options = options or {}
  local timeout, retries = options.timeout or 3, options.retries or 2
  assert(type(timeout) == "number" and timeout > 0 and timeout <= 30, "invalid transfer timeout")
  assert(integer(retries, 0, 5), "invalid transfer retries")
  assert(name == M.filename(bytes), "incorrect Bend filename")
  assert(reactor(bytes), "expected a Bend Wasm reactor")
  local bundled, lib = pcall(require, "crblib")
  local client = bundled and lib.client or require("client")
  local listing = client.connect(gateway):list()
  assert(listing.ok, listing.err or "CrabCraft discovery failed")
  local ids, seen = {}, {}
  for _, w in ipairs(listing.workers) do
    if w.alive and not seen[w.id] then
      ids[#ids+1], seen[w.id] = w.id, true
    end
  end
  assert(#ids > 0, "no live CrabCraft workers")
  table.sort(ids)
  local report = {workers=#ids, workerIds=ids, installed=0, reused=0}
  for _, worker in ipairs(ids) do
    local id = math.random(1, 99999999) .. "-" .. math.random(1, 99999999)
    for offset = 1, #bytes, CHUNK do
      local m = {type="put", id=id, name=name, size=#bytes, seq=1 + (offset-1) / CHUNK,
                 data=bytes:sub(offset, offset + CHUNK - 1)}
      local status = send(worker, m, timeout, retries)
      if offset + CHUNK <= #bytes then
        assert(status == "next", "unexpected chunk ACK")
      else
        assert(status == "installed" or status == "reused", "missing install ACK")
        report[status] = report[status] + 1
      end
    end
  end
  return report
end

return M
