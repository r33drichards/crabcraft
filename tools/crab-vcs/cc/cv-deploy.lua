-- Trusted Rednet. Never retry a lost reply: a rollback may already have run.
local protocol = "crab-vcs-deploy/1"

local function targets(csv)
  local names, seen = {}, {}
  for name in (csv .. ","):gmatch("(.-),") do
    if not name:match("%S") or name:find("%c") or seen[name] then
      error("Expected distinct, nonempty target names separated by commas", 0)
    end
    names[#names + 1], seen[name] = name, true
  end
  return names
end

local function revision(s)
  local n = s:match("^[1-9]%d*$") and tonumber(s)
  if not n or n > 9007199254740991 then error("Expected a positive revision", 0) end
  return n
end

local function checkEntry(path)
  local p = "/" .. path .. "/"
  if path:find("[%c\\]") or p:find("//", 1, true) or p:find("/./", 1, true)
      or p:find("/../", 1, true) or not (path:match("%.lua$") or path:match("%.clj$")) then
    error("Entry must be a relative .lua or .clj file", 0)
  end
end

local function request(name, msg)
  local host = rednet.lookup(protocol, name)
  if not host then return nil, "not found" end
  if not rednet.send(host, msg, protocol) then return nil, "send failed" end
  -- A deploy can involve two Clojure evaluations and a SQLite checkout.
  local deadline = os.clock() + (msg.op == "status" and 15 or 720)
  while os.clock() < deadline do
    local from, r = rednet.receive(protocol, math.max(0.1, deadline - os.clock()))
    if not from then break end
    if from == host and type(r) == "table" and r.id == msg.id then
      if not r.ok then return nil, r.err or "request rejected" end
      if r.project ~= msg.project then return nil, "unexpected project" end
      return r
    end
  end
  return nil, "timeout, check status before retrying"
end

local function run(op, args, commitFn)
  local ship = op == "ship"
  if (ship and #args < 8) or (op == "deploy" and #args ~= 4)
      or ((op == "status" or op == "rollback") and #args ~= 2) then
    error("Invalid arguments for cv " .. op, 0)
  end
  local project = args[1]
  if not project:match("%S") or project:find("%z") then error("Invalid project", 0) end
  local msg = { op = ship and "deploy" or op, project = project }
  local names = targets(args[ship and 7 or #args])
  if msg.op == "deploy" then
    msg.entry = args[ship and 6 or 3]
    checkEntry(msg.entry)
    if ship then
      revision(args[3])
      local commit = { project, args[2], args[3], args[4], args[5] }
      for i = 8, #args do commit[#commit + 1] = args[i] end
      msg.revision = revision(tostring(commitFn(commit)))
      print("Committed revision " .. msg.revision)
    else
      msg.revision = revision(args[2])
    end
  end

  local opened = false
  peripheral.find("modem", function(name) rednet.open(name) opened = true end)
  if not opened then error("No modem attached", 0) end
  local batch = os.getComputerID() .. ":" .. os.epoch("utc") .. ":" .. math.random(1000000)
  local failed = 0
  for i, name in ipairs(names) do
    msg.id = batch .. ":" .. i
    local ok, r, err = pcall(request, name, msg)
    if ok and r then
      print(("%s revision=%s status=%s previous=%s"):format(name, r.revision, r.status, r.previous))
    else
      failed = failed + 1
      print(name .. " failed: " .. tostring(ok and err or r))
    end
  end
  if failed > 0 then error(failed .. " of " .. #names .. " targets failed", 0) end
end

return { run = run }
