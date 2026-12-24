-- Host filesystem adapters for exercising the real ComputerCraft loader.
package.path = "./?.lua;" .. package.path
local function read(path)
  local file = assert(io.open(path, "rb"))
  local bytes = file:read("*a")
  file:close()
  return bytes
end
fs = {
  exists = function(path) return path == "bendtt.wasm" or path == "/disk/bendtt.wasm" end,
  open = function(path, mode)
    assert(path == "bendtt.wasm" and mode == "rb", "local kernel should take precedence")
    return {readAll = function() return read(path) end, close = function() end}
  end
}
local verify = require("bendtt").load()
for _,path in ipairs({...}) do
  local ok, diagnosis = verify(read(path))
  local expected = read(path .. ".error")
  assert(ok == (expected == "") and (diagnosis or "") == expected, path)
end
assert(not pcall(verify, string.rep("x", 262145)))
print("BendTT OK")
