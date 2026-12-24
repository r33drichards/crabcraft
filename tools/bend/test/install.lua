-- Execute the exact release installer with a private ComputerCraft filesystem.
-- HTTP only serves assets from the local release directory.
local root = assert(..., "expected release assets directory")
local version = assert(io.open((arg[0]:match("^.*[/\\]") or "") .. "../../../VERSION", "r"))
local base = "https://github.com/r33drichards/crabcraft/releases/download/v" .. version:read("l") .. "/"
version:close()
local cache = {}
local function asset(name)
  assert(name:match("^[%w_.%-]+$"), "unexpected asset name " .. name)
  if not cache[name] then
    local f = assert(io.open(root .. "/" .. name, "rb"))
    cache[name] = f:read("a")
    f:close()
  end
  return cache[name]
end
local installer = asset("install.lua")
local function path(p) return (p:gsub("^/+", ""):gsub("/+$", "")) end
local function copy(t)
  local c = {}
  for k,v in pairs(t) do c[k] = v end
  return c
end
local function same(actual, expected)
  for k,v in pairs(expected) do assert(actual[k] == v, "missing or different " .. k) end
  for k in pairs(actual) do assert(expected[k], "unexpected " .. k) end
end
local function corrupt(bytes)
  return string.char((bytes:byte(1) + 1) % 256) .. bytes:sub(2)
end

local function computer(disk)
  local m = {files={}, capacity={hdd=1000000, disk=disk}}
  local fs, http, shell = {}, {}, {}
  function fs.isDir(p) return path(p) == "" or (path(p) == "disk" and disk ~= nil) end
  function fs.exists(p) return fs.isDir(p) or m.files[path(p)] ~= nil end
  function fs.isReadOnly() return m.readOnly or false end
  function fs.getSize(p) return #assert(m.files[path(p)]) end
  function fs.getDrive(p)
    p = path(p)
    if disk and (p == "disk" or p:match("^disk/")) then return "disk" end
    return "hdd"
  end
  function fs.getFreeSpace(p)
    local drive = fs.getDrive(p)
    local n = m.capacity[drive]
    for file, bytes in pairs(m.files) do
      if fs.getDrive(file) == drive then n = n - math.max(500, #bytes) end
    end
    return n
  end
  function fs.move(from, to)
    from, to = path(from), path(to)
    assert(not fs.exists(to), "destination exists")
    if m.failMove == to then error("simulated move failure") end
    m.files[to], m.files[from] = assert(m.files[from]), nil
    assert(fs.getFreeSpace(to) >= 0, "simulated storage exhausted")
  end
  function fs.delete(p) m.files[path(p)] = nil end
  local function handle(fields)
    m.handles = m.handles + 1
    fields.close = function()
      assert(fields.close, "double close")
      fields.close = nil
      m.handles = m.handles - 1
    end
    return fields
  end
  function fs.open(p, mode)
    p = path(p)
    if mode == "rb" or mode == "r" then
      if not m.files[p] then return nil, "no such file" end
      return handle({readAll=function() return m.files[p] end})
    end
    assert(mode == "wb" or mode == "w", "unexpected fs mode")
    if not fs.isDir(p:match("^(.*)/") or "") then return nil, "missing directory" end
    m.writes = m.writes + 1
    m.files[p] = ""
    return handle({write=function(bytes)
      if m.shortWrite == p then bytes = bytes:sub(1,-2) end
      m.files[p] = m.files[p] .. bytes
      assert(fs.getFreeSpace(p) >= 0, "simulated storage exhausted")
    end})
  end
  function http.get(url, _, binary)
    if type(url) == "table" then url, binary = url.url, url.binary end
    assert(url:sub(1, #base) == base, "unexpected release URL " .. url)
    local name = url:sub(#base+1)
    local data = asset(name)
    m.requests[#m.requests+1] = name
    if name == m.fail then return nil, "simulated HTTP failure" end
    if name == m.corrupt then data = corrupt(data) end
    if name == "compiler.wasm" or name == "compiler.deflate" then
      assert(binary, "compiler image requires binary HTTP")
    end
    return handle({readAll=function() return data end, getResponseCode=function() return 200 end})
  end
  function shell.setDir(p) assert(path(p) == "") end
  function shell.run(...)
    assert(not m.launch, "launched twice")
    m.launch = table.concat({...}, " ")
    return true
  end
  function m:run(...)
    self.handles, self.writes, self.requests, self.launch = 0, 0, {}, nil
    local env = setmetatable({
      fs=fs, http=http, shell=shell, print=function() end, printError=function() end,
      os={getComputerID=function() return 4 end, queueEvent=function() end, pullEvent=function() end},
    }, {__index=_G})
    local chunk = assert(load(installer, "@install.lua", "t", env))
    local ok, message = pcall(chunk, ...)
    assert(self.handles == 0, "installer leaked handles")
    if not ok then error(message, 0) end
  end
  function m:reject(expected, ...)
    local before = copy(self.files)
    local ok, message = pcall(self.run, self, ...)
    assert(not ok, "unexpected installer success")
    assert(not self.launch, "started a role after a failed install")
    assert(self.handles == 0, "installer leaked handles")
    same(self.files, before)
    assert(tostring(message):find(expected, 1, true), tostring(message))
  end
  return m
end

local function check(m, files)
  local expected, requested = {}, {}
  for _, file in ipairs(files) do
    local name = file:match("[^/]+$")
    if not name:find(".", 1, true) then name = name .. ".lua" end
    expected[file] = asset(name)
    requested[name] = true
  end
  same(m.files, expected)
  assert(#m.requests == #files, "expected one request per installed file")
  for _, name in ipairs(m.requests) do
    assert(requested[name], "duplicate or unexpected download " .. name)
    requested[name] = nil
  end
end

local client = {"crb", "crblib.lua", "wasmcraft", "bend-cli.lua", "bend.lua", "bend-files.lua",
                "cluster.lua", "bendnet.lua", "kernel.bend", "single.json", "batch.json"}
local compact, onDisk = copy(client), copy(client)
table.insert(compact, "inflate.lua")
table.insert(compact, "compiler.deflate")
table.insert(onDisk, "disk/compiler.wasm")

local m = computer()
m:run()
check(m, compact)
assert(not m.launch)
local last = m.requests[#m.requests]
local original = copy(m.files)
m:run("client")
same(m.files, original)
assert(m.writes == 0 and #m.requests == 0, "repeat install reloaded existing files")
for _, name in ipairs({"kernel.bend", "single.json", "batch.json"}) do
  m.files[name] = "my edited " .. name
end
local edited = copy(m.files)
m:run("client")
same(m.files, edited)
assert(m.writes == 0 and #m.requests == 0, "repeat install reloaded user examples")
m.files["bend.lua"] = corrupt(m.files["bend.lua"])
m:reject("Different /bend.lua", "client")

m = computer(2000000)
m:run("client", "--disk")
check(m, onDisk)
assert(not m.launch)
for _,name in ipairs({"compiler.wasm","disk/compiler.wasm"}) do
  m = computer(2000000)
  m.files[name] = "stale compiler"
  m:reject("would override", "client")
  assert(#m.requests == 0)
end
computer():reject("Mount a writable disk", "client", "--disk")
m = computer(2000000)
m.readOnly = true
m:reject("Mount a writable disk", "client", "--disk")
computer(1000):reject("free bytes on /disk", "client", "--disk")
m = computer()
m.capacity.hdd = 10000
m:reject("free bytes on /", "client")
assert(m.writes == 0 and #m.requests == 0, "low space should fail before writing files")

-- The last response must be checked before any files become visible.
for fault, diagnostic in pairs({fail="Download failed for ", corrupt="Invalid download for "}) do
  m = computer()
  m[fault] = last
  m:reject(diagnostic .. last, "client")
  assert(m.requests[#m.requests] == last and m.writes == 0)
end

-- Roll back both staging and commit failures, keeping any user data.
m = computer()
m.files["kernel.bend"] = "a work in progress"
m.shortWrite = "compiler.deflate.crab-part"
m:reject("Write failed for compiler.deflate", "client")
m.shortWrite, m.failMove = nil, "compiler.deflate"
m:reject("simulated move failure", "client")
m.failMove = nil
m.files["compiler.deflate.crab-part"] = "leftover"
m:reject("Check leftover", "client")

-- The full client keeps its kernel on the computer. A default HTTP
-- installation fetches the compiler into memory on demand.
local full = copy(client)
for _,name in ipairs({"inflate.lua","bendtt.lua","bendtt.wasm","proof.bend","greet.bend"}) do
  table.insert(full,name)
end
local online = copy(full)
table.insert(online,"bend-stream.lua")
m = computer()
m:run("full")
check(m, online)
assert(not m.files["bend-full.deflate"])
local response, closed = asset("bend-full.deflate"), false
local get = assert(load(m.files["bend-stream.lua"], "@bend-stream.lua", "t",
  setmetatable({http={get=function(url, _, binary)
    assert(url == base .. "bend-full.deflate" and binary)
    return {readAll=function() return response end, close=function() closed = true end}
  end}}, {__index=_G})))()
assert(get() == response and closed)
response,closed = corrupt(response), false
assert(not pcall(get) and closed, "invalid compiler image accepted")
m:reject("Different compiler installation", "full", "--local")
m = computer(6000000)
m:run("full","--disk")
local drive = copy(full)
table.insert(drive,"disk/bend-full.deflate")
check(m, drive)
computer(1000000):reject("free bytes on /disk","full","--disk")
computer():reject("free bytes on /","full","--local")
m = computer()
m.capacity.hdd = 6000000
m:run("full","--local")
table.insert(full,"bend-full.deflate")
check(m, full)

for _, group in ipairs({{}, {"my-gateway"}}) do
  local name = group[1] or "gw"
  m = computer()
  m:run("gateway", table.unpack(group))
  check(m, {"gateway"})
  assert(m.launch == "gateway " .. name, m.launch)
  m = computer()
  m:run("worker", "4", table.unpack(group))
  check(m, {"worker", "wasmcraft", "bend-worker.lua", "bendnet.lua"})
  assert(m.launch == "bend-worker.lua " .. name .. " --slots 1 --compiler 4", m.launch)
end
computer():reject("Expected client", "worker")
computer():reject("Invalid gateway name", "gateway", "bad name")
for _, id in ipairs({"", "-1", "1.5", "invalid", "2147483648"}) do
  m = computer()
  m:reject("Expected client", "worker", id)
  assert(#m.requests == 0, "bad compiler ID should fail before downloading")
end
print("Installer OK")
