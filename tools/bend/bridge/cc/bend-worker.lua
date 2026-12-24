-- Start from the root of a worker computer alongside the stock worker program.
-- bend-worker gw --slots 1 --compiler 4
local args, compiler, open = {...}
local i = 1
while i <= #args do
  if args[i] == "--compiler" then
    assert(not compiler, "duplicate --compiler")
    table.remove(args, i)
    compiler = tonumber(table.remove(args, i) or "")
    assert(compiler and compiler >= 0 and compiler % 1 == 0 and compiler <= 2147483647,
           "expected --compiler <computer ID>")
  elseif args[i] == "--open" then
    open = true
    table.remove(args, i)
  else
    assert(args[i] ~= "--install", "start bend-worker from startup.lua instead")
    i = i + 1
  end
end
assert((compiler and not open) or (open and not compiler),
       "select --compiler <computer ID> or --open on an isolated modem network")
local net = require("bendnet")
local path = fs.exists("worker") and "worker" or "worker.lua"
assert(fs.exists(path), "missing CrabCraft worker")
local unpack = table.unpack or unpack
parallel.waitForAny(function()
  if shell and shell.run then
    assert(shell.run(path, unpack(args)), "CrabCraft worker failed")
  else
    assert(loadfile(path))(unpack(args))
  end
end, function()
  net.serve(compiler)
end)
