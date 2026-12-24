-- Each node runs the ROM's wget with the same pinned release URL. Supply
-- only files from that release and preserve binary HTTP response semantics.
local function asset(url)
  if url:sub(1, #base) ~= base then return end
  local name = url:sub(#base + 1)
  if not name:match("^[%w_.%-]+$") then return end
  local path = "/rom/release/" .. name
  if fs.exists(path) and not fs.isDir(path) then return path end
end

_G.http = {
  checkURL = function(url)
    if asset(url) then return true end
    return false, "unknown release URL " .. url
  end,
  get = function(url, headers, binary)
    local path = asset(url)
    if not path then return nil, "unknown release URL " .. url end
    if path:match("%.deflate$") then assert(binary, "expected binary download") end
    local f = assert(fs.open(path, binary and "rb" or "r"))
    f.getResponseCode = function() return 200, "OK" end
    return f
  end,
}

local last
local stdout, stderr = print, printError
function _G.print(...)
  last = tostring((...))
  emit(...)
  return stdout(...)
end
function _G.printError(...)
  emit("ERROR", ...)
  return stderr(...)
end

local function run()
  local id = os.getComputerID()
  local watchdog = config.get("abortTimeout")
  math.randomseed(id)
  sleep((id-1)/10) -- stagger modem attachment on the shared network
  assert(periphemu.create("back", "modem", NET, true))
  assert(shell.run("wget", "run", base .. "install.lua", table.unpack(args)))
  local full = args[1] == "full"
  assert(full or #args == 0, "server exited")
  if full then
    assert(fs.exists("bendtt.wasm") and fs.exists("bend-stream.lua"))
    assert(not fs.exists("bend-full.deflate") and not fs.exists("compiler.wasm"))
  else
    assert(fs.exists("compiler.deflate") and not fs.exists("compiler.wasm"), "expected compact install")
    assert(fs.getSize("compiler.deflate") == fs.getSize("/rom/release/compiler.deflate"),
      "incomplete compiler download")
    assert(#fs.find("*.wasm") == 0, "unexpected prebuilt guest")
  end

  -- Exercise repeated requests in one instance for the large image. The
  -- compact test launches a new CraftOS program for each invocation.
  local function cli(expected, ...)
    last = nil
    local start = os.epoch("utc")
    if full then assert(loadfile("bend-cli.lua", nil, _ENV))(...)
    else assert(shell.run("bend-cli", ...), "CLI failed") end
    assert(last == expected, "expected " .. expected .. ", got " .. tostring(last))
    emit("Elapsed (ms)", (...), os.epoch("utc") - start)
  end
  if full then
    cli("ALL PROOFS CHECK", "verdict", "proof.bend")
    cli("Bend check passed. Use verdict for BendTT verification.", "proof.bend", "--check-only")
    cli('"Hello, ComputerCraft!"', "eval", "greet.bend")
    local file = assert(fs.open("bad.bend", "wb"))
    file.write("import Base\ndef bad() -> {1n == 2n : Nat}: {==}\n")
    file.close()
    local ok, why = pcall(assert(loadfile("bend-cli.lua", nil, _ENV)), "build", "bad.bend", "--verdict", "--out", "bad")
    assert(not ok and tostring(why):match("expected") and not fs.exists("bad"), tostring(why))
    emit("PASS: rejected invalid proof before build")
  end
  if verifyKernel then
    -- U32.add and U32.mul pull arithmetic proofs into the book. This
    -- check can take several minutes even for the tiny sample input.
    cli("22", "run", "kernel.bend", "--args", "single.json", "--verdict")
  else
    cli("22", "run", "kernel.bend", "--args", "single.json")
  end
  cli("[10,13,16,19,22]", "run", "kernel.bend", "--gateway", "gw", "--method", "process", "--args", "batch.json")

  local listing = require("crblib").client.connect("gw"):list()
  assert(listing.ok and #listing.workloads == 2, "expected two replicas")
  local seen = {}
  for _,w in ipairs(listing.workloads) do
    assert(w.state == "running" and w.worker and not seen[w.worker], "invalid placement")
    seen[w.worker] = true
    emit("Placed", w.name, w.worker)
  end
  assert(config.get("abortTimeout") == watchdog, "watchdog changed")
  emit("Default watchdog (ms)", watchdog)
  emit("PASS: local and distributed CLI")
end

local ok, err = pcall(run)
if not ok then emit("FAILED", err) end
done()
