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
  assert(#args == 0, "server exited")
  assert(fs.exists("compiler.deflate") and not fs.exists("compiler.wasm"), "expected compact install")
  assert(fs.getSize("compiler.deflate") == fs.getSize("/rom/release/compiler.deflate"),
    "incomplete compiler download")
  assert(#fs.find("*.wasm") == 0, "unexpected prebuilt guest")

  local function cli(expected, ...)
    last = nil
    assert(shell.run("bend-cli", "run", "kernel.bend", ...), "CLI failed")
    assert(last == expected, "expected " .. expected .. ", got " .. tostring(last))
  end
  cli("22", "--args", "single.json")
  cli("[10,13,16,19,22]", "--gateway", "gw", "--method", "process", "--args", "batch.json")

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
