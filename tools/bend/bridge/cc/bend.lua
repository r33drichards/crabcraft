-- The compiler and its output are two separate WasmCraft instances.
local lib = require("crblib")
local wc = assert(loadfile("wasmcraft"))()
local unpack = table.unpack or unpack
local compiler, metadata, reset
local M = {}

local function instantiate(bytes)
  return wc.instantiate(wc.load(bytes), {}, {mode="transpile"})
end

local function write(inst, allocator, s)
  local ptr = inst:call(allocator, #s)
  assert(ptr > 0, allocator .. " failed")
  inst.memory:storestr(ptr, s)
  return ptr
end

-- Both ABIs use a four-byte little-endian length. WasmCraft's loadstr
-- unpacks a Lua table, so keep each call below the host stack limit.
local function read(inst, ptr)
  local mem = inst.memory
  assert(ptr > 0 and ptr + 4 <= mem:bytelen(), "invalid reply pointer")
  local a,b,c,d = mem:loadstr(ptr, 4):byte(1, 4)
  local n = a + 256 * (b + 256 * (c + 256 * d))
  assert(ptr + 4 + n <= mem:bytelen(), "invalid reply length")
  local chunks = {}
  for i=0,n-1,128 do
    chunks[#chunks+1] = mem:loadstr(ptr + 4 + i, math.min(n-i, 128))
  end
  return table.concat(chunks)
end

local function pause()
  if os.queueEvent then
    os.queueEvent("bend_load")
    os.pullEvent("bend_load")
  end
end

-- WasmCraft stores bytes in memory.b. A dense Lua table for the full
-- snapshot would need tens of millions of entries. Keep its original
-- pages as immutable strings and store only the current request's writes.
local function overlay(memory, data)
  local pageSize, pages = 4096, {}
  for _,seg in ipairs(data) do
    assert(seg.mode == "active" and seg.offset[1].op == "i32.const", "invalid compiler segment")
    local base = seg.offset[1].v
    local page = base / pageSize
    assert(base >= 0 and base % pageSize == 0 and #seg.bytes == pageSize and not pages[page]
      and base + pageSize <= memory:bytelen(), "invalid compiler page")
    pages[page] = seg.bytes
  end
  local mt = {__index=function(_,addr)
    local page = pages[math.floor(addr/pageSize)]
    if page then return page:byte(addr%pageSize+1) or 0 end
    return 0
  end}
  return function() memory.b = setmetatable({}, mt) end
end

-- The compiler image contains only ordered, constant active segments and
-- no start function. Populate them in address order so Lua can grow the
-- backing table as a dense array. Yield between chunks for CC's watchdog.
local function restore(bytes)
  local module = wc.load(bytes)
  pause()
  local data = module.datas
  assert(not module.start, "unexpected compiler start function")
  module.datas = {}
  local inst = wc.instantiate(module, {}, {mode="transpile"})
  if #bytes > 4194304 then
    local fresh = overlay(inst.memory, data)
    fresh()
    return inst, fresh
  end
  local memory, pos, last = inst.memory, 0, 0
  local start = os.clock()
  for _,seg in ipairs(data) do
    assert(seg.mode == "active" and seg.offset[1].op == "i32.const", "invalid compiler segment")
    local base = seg.offset[1].v
    local stop = base + #seg.bytes
    assert(base >= pos and stop <= memory:bytelen(), "invalid compiler offset")
    while pos < stop do
      local n = math.min(65536, (pos < base and base or stop) - pos)
      if pos < base then
        memory:fill(pos, 0, n)
      else
        -- On CraftOS-PC, repeated string.byte calls on large strings
        -- are costly. Copy small slices even within a single turn.
        n = math.min(256, n)
        memory:storestr(pos, seg.bytes:sub(pos-base+1, pos-base+n))
      end
      pos = pos + n
      if pos - last >= 65536 then
        if os.clock() - start >= 0.5 then
          pause()
          start = os.clock()
        end
        last = pos
      end
    end
  end
  pause()
  return inst
end

function M.load(path)
  if not path then
    for _,candidate in ipairs({"bend-full.wasm", "bend-full.deflate", "bend-stream.lua",
                               "/disk/bend-full.wasm", "/disk/bend-full.deflate",
                               "compiler.wasm", "/disk/compiler.wasm", "compiler.deflate", "/disk/compiler.deflate"}) do
      if fs.exists(candidate) then path = candidate break end
    end
    assert(path, "place compiler.wasm on this computer or /disk, or specify its path")
  end
  if metadata and path == metadata.path then return metadata end
  local bytes
  local online = path == "bend-stream.lua"
  if online then
    bytes = require("bend-stream")()
  else
    local f = assert(fs.open(path, "rb"))
    bytes = f.readAll()
    f.close()
  end
  local size = #bytes
  if online or path:match("%.deflate$") then bytes = require("inflate")(bytes, 32 * 1024 * 1024) end
  compiler, reset = restore(bytes)
  -- Probe the maximum request size. Both profiles retain the same ABI.
  local full = compiler:call("bend_alloc", 262144) > 0
  metadata = {path=path, bytes=#bytes, diskBytes=size, memoryBytes=compiler.memory:bytelen(), full=full}
  return metadata
end

local function request(mode, source, opts)
  opts = opts or {}
  if not compiler then M.load() end
  assert(mode == "reactor" or metadata.full, "This command requires the full Bend compiler image")
  local input = lib.json.encode({mode=mode, source=source, file=opts.file, files=opts.files,
    entry=opts.entry, name=opts.name, graph=opts.graph, optimize=opts.optimize, args=opts.args})
  local limit = metadata.full and 262144 or 65536
  assert(#input <= limit, "compiler request exceeds " .. limit .. " bytes")
  -- The snapshot build checks that the stack pointer is the only
  -- mutable global. After a completed call discard the working heap.
  if reset then reset() end
  local ok, result = pcall(function()
    local ptr = write(compiler, "bend_alloc", input)
    local reply = read(compiler, compiler:call("bend_compile", ptr, #input))
    return lib.json.decode(reply)
  end)
  if not ok then
    -- A trap may leave the Wasm stack pointer partway through a call.
    compiler, metadata, reset = nil, nil, nil
    error(result, 0)
  end
  if result.error then error(result.error, 0) end
  return result
end

function M.check(source, opts)
  local result = request("check", source, opts)
  assert(result.checked == true, "missing Bend checker result")
  return result
end

-- The TypeScript elaborator only prepares the input. A missing kernel,
-- invalid response or rejected term must never count as a proof.
function M.verdict(source, opts)
  local result = request("verdict", source, opts)
  assert(type(result.text) == "string" and #result.text > 0, "missing BendTT input")
  local verify = require("bendtt").load(opts and opts.kernel)
  local pass, why = verify(result.text)
  assert(pass == true, why or "BendTT kernel failed")
  return true
end

function M.emit(source, format, opts)
  assert(format == "js" or format == "mjs" or format == "c" or format == "bendtt", "unsupported output format")
  local result = request(format, source, opts)
  return assert(result.text, "missing compiler output"), result.oos
end

function M.eval(source, opts)
  return (assert(request("eval", source, opts).text, "missing normal form"))
end

function M.call(source, opts)
  local result = request("call", source, opts)
  return result.value, result.text
end

function M.compile(source, opts)
  local result = request("reactor", source, opts)
  local bytes, parts = result.bytes, {}
  for i=1,#bytes,128 do
    parts[#parts+1] = string.char(unpack(bytes, i, math.min(i+127, #bytes)))
  end
  result.bytes, result.wasm = nil, table.concat(parts)
  result.schema = result.config.schema
  return result
end

local function word(n)
  assert(type(n) == "number" and n >= 0 and n < 4294967296 and n % 1 == 0, "expected U32")
end

-- Use CrabCraft's own schema and value codec even for an offline call.
function M.run(artifact, method, args)
  local addr = assert(artifact.config.methods[method], "unknown method")
  local schema = lib.schema.load(artifact.schema)
  local fn = schema.functions[addr]
  local values = {}
  for i,p in ipairs(fn.params) do
    local v = args and args[p.name]
    assert(v ~= nil, "missing argument " .. p.name)
    if p.type == "u32" then
      word(v)
    else
      assert(type(v) == "table" and #v <= artifact.config.maxItems, "expected bounded U32 list")
      local count = 0
      for k,x in pairs(v) do
        assert(type(k) == "number" and k % 1 == 0 and k >= 1 and k <= #v, "expected dense list")
        count = count + 1
        word(x)
      end
      assert(count == #v, "expected dense list")
    end
    values[i] = v
  end
  local params = lib.cmval.encode_params(schema.param_types(addr), values)
  local inst = instantiate(artifact.wasm)
  local np = write(inst, "crab_alloc", addr)
  local ap = #params > 0 and write(inst, "crab_alloc", params) or 0
  local reply = read(inst, inst:call("crab_invoke", np, #addr, ap, #params))
  if reply:byte(1) ~= 0 then error((lib.cmval.decode("string", reply, 2)), 0) end
  return (lib.cmval.decode(fn.result, reply, 2))
end

function M.deploy(artifact, gateway, opts)
  local net = require("bendnet")
  local file = net.filename(artifact.wasm)
  local transfer = net.publish(gateway, file, artifact.wasm, opts and opts.transfer)
  local config = {}
  for k,v in pairs(artifact.config) do config[k] = v end
  config.url = "file:" .. file
  config.prefix = artifact.name .. "-" .. file:sub(1, -6) .. "-"
  local cluster = require("cluster")(config)
  return cluster.connect(gateway, opts), transfer
end

return M
