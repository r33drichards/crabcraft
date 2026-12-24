-- Check the emitted .bendtt book, not the original .bend source. The result
-- is true on success or false, message on rejection. Missing kernels and
-- resource or runtime failures raise Lua errors, never proof verdicts.
local M = {}

function M.load(path)
  path = path or (fs.exists("bendtt.wasm") and "bendtt.wasm" or "/disk/bendtt.wasm")
  local f = assert(fs.open(path, "rb"), "Cannot open BendTT kernel " .. path)
  local bytes = f.readAll()
  f.close()
  local wc = assert(loadfile("wasmcraft"))()
  local inst = wc.instantiate(wc.load(bytes), {}, {mode="transpile"})
  local mem = inst.memory
  return function(text)
    assert(type(text) == "string", "Expected a .bendtt string")
    assert(#text <= 262144, "BendTT input exceeds 262144 bytes")
    local ptr = inst:call("bendtt_alloc", #text)
    assert(ptr > 0 and ptr + #text <= mem:bytelen(), "Invalid BendTT allocation")
    for i=1,#text,256 do mem:storestr(ptr+i-1, text:sub(i,i+255)) end
    local ok = inst:call("bendtt_check")
    if ok == 1 then return true end
    assert(ok == 0, "Invalid BendTT verdict")
    local err, n = inst:call("bendtt_error"), inst:call("bendtt_error_len")
    assert(err > 0 and n > 0 and err + n <= mem:bytelen(), "Invalid BendTT error")
    local chunks = {}
    for i=0,n-1,128 do chunks[#chunks+1] = mem:loadstr(err+i, math.min(128,n-i)) end
    return false, table.concat(chunks)
  end
end

return M
