-- Separate CraftOS-PC machines. No shared client files.
local id = os.getComputerID()
local function log(s)
  local f = assert(fs.open("/trace", "a"))
  f.writeLine(("%.2f #%d %s"):format(os.clock(), id, tostring(s)))
  f.close()
end
local function read(path)
  local h = assert(fs.open(path,"rb"))
  local s = h.readAll()
  h.close()
  return s or ""
end
local function save(path, value)
  local h = assert(fs.open(path,"wb"))
  h.write(value)
  h.close()
end
local engine = read("clj-engine")
local direct = engine == "wasmcraft" or engine == "session"
local function waitFor(sender, value)
  local who,msg = rednet.receive("test-sync", direct and 1200 or 180)
  assert(who == sender and msg == value, "waiting for " .. value .. ", got " .. tostring(msg))
end
local function signal(to, msg)
  assert(rednet.send(to,msg,"test-sync"))
end
local function command(program, args, expected, reject)
  local w = window.create(term.current(),1,1,130,40,false)
  local old = term.redirect(w)
  local ok = shell.execute(program, unpack(args))
  term.redirect(old)
  local lines = {}
  local _, height = w.getSize()
  for i=1,height do
    local line = w.getLine(i):gsub("%s+$","")
    if #line > 0 then lines[#lines+1] = line end
  end
  local result = table.concat(lines," | ")
  log(program .. " " .. table.concat(args," ") .. " -> " .. result)
  assert(ok ~= (reject or false), "unexpected exit status from " .. program .. " " .. args[1])
  if expected then assert(result:find(expected,1,true), "missing " .. expected .. " in " .. result) end
  return result
end
local function cv(args, expected, reject)
  return command("/cv", args, expected, reject)
end
local function clients()
  command("/crb", {"gen","clojure"}, "wrote")
  command("/crb", {"gen","sqlite"}, "wrote")
end
local function deploy()
  local c = dofile("crblib").client.connect("gw")
  local function running(name)
    for i=1,360 do
      local r = c:list()
      assert(r.ok, r.err)
      for _,w in ipairs(r.workloads) do
        if w.name==name and w.state=="running" then
          log(name.." running on worker "..w.worker)
          return
        end
      end
      sleep(0.5)
    end
    error("did not start "..name)
  end
  local r = c:deploy{name="sqlite",kind="reactor",wasm="file:sqlite.wasm",schema=read("sqlite.json")}
  assert(r.ok,r.err)
  running("sqlite")
  if engine=="session" then
    command("/crb", {"deploy","clojure-session.yml"}, "deployed 'clojure' (session)")
  elseif engine=="wasmcraft" then
    command("/crb", {"deploy","clojure.yml"}, "deployed 'clojure' (command)")
  else
    local j = c:deploy{name="clojure",kind="command",args={"-"},wasm="test:"..engine}
    assert(j.ok,j.err)
  end
  signal(4,"register")
  running("clojure")
end
-- Test-only adapter for external runtimes on the isolated emulator network.
local function relay()
  waitFor(2, "register")
  local proto = "crabcraft"
  local function advertise(kind)
    rednet.send(0, {type=kind,worker=engine, id="jvm",
      slots={{disk=engine,workload="clojure",state="running",used=0}}},proto)
  end
  advertise("register")
  local n = 0
  while true do
    local sender,m = rednet.receive(proto, 3)
    if not sender then advertise("heartbeat")
    elseif sender==0 and m.type=="invoke" and m.name=="clojure" then
      n=n+1
      log(m.id .. " -> Clojure (" .. #m.body .. " bytes)")
      save("request.tmp",m.body)
      fs.move("request.tmp", "request")
      while not fs.exists("reply") do sleep(0.05) end
      local result = read("reply")
      fs.delete("reply")
      if result:match("CV_AGENT_DONE") then log("Clojure entry output "..result:gsub("\n"," ")) end
      rednet.send(0,{type="invoke-reply", id=m.id, ok=true,result=result},proto)
      if n%4==0 then advertise("heartbeat") end
    end
  end
end

local original = "(def depth 12)\n"
local edited = "(def depth 24)\n"
-- A long-running release responds only after starting and receiving a real
-- modem event. Check the version by asking the app itself, not just the agent.
local program = [[
local f = assert(fs.open(shell.resolve("version.txt"), "r"))
local version = f.readAll()
f.close()
while true do
  local sender = rednet.receive("app-query")
  rednet.send(sender, version, "app-version")
end
]]
local function probe(who, value)
  assert(rednet.send(who, "version", "app-query"))
  local from,actual = rednet.receive("app-version", 5)
  assert(from==who and actual==value, "unexpected version: "..tostring(actual))
  log("App on #"..who.." answered "..actual)
end
local function releases()
  sleep(3)
  local fleet = "miner,spare"
  cv({"status","mining","miner"}, "revision=0 status=empty")
  save("app.lua",program)
  save("version.txt","v1")
  local first = cv({"ship","mining","main","5","Alex","Publish","app.lua",fleet,
    "app.lua","version.txt"}, "miner revision=6 status=running")
  assert(first:find("spare revision=6 status=running",1,true))
  probe(3,"v1")
  probe(5,"v1")
  save("version.txt","v2")
  cv({"ship","mining","main","5","Alex","Stale","app.lua",fleet,"version.txt"},
    "Commit rejected",true)
  assert(cv({"commit","mining","main","6","Alex","Upgrade","version.txt"})=="7")
  cv({"deploy","mining","7","app.lua","miner"},"revision=7 status=running previous=6")
  probe(3,"v2")
  probe(5,"v1")
  cv({"deploy","mining","7","missing.lua","miner"},"failed",true)
  save("bad.lua",'error("bad startup")')
  assert(cv({"commit","mining","main","7","Alex","Bad","bad.lua"})=="8")
  cv({"deploy","mining","8","bad.lua","miner"},"failed",true)
  cv({"status","mining","miner"},"revision=7 status=running previous=6")
  probe(3,"v2")
  cv({"rollback","mining","miner"},"revision=6 status=running previous=7")
  probe(3,"v1")
  assert(cv({"head","mining","main"})=="8")
  if engine=="session" then
    save("task.clj", [[
(when (resolve 'crab.vcs/plan) (throw (ex-info "Expected an independent session" {})))
(def job-result (+ 20 22))
(println job-result)]])
  else
    save("task.clj",'(println (+ 20 22))')
  end
  cv({"ship","mining","main","8","Alex","Clojure","task.clj","spare","task.clj"},
     "revision=9 status=stopped previous=6")
  if engine=="session" then
    local clj = dofile("crblib").client.connect("gw"):workload("clojure")
    assert(clj("(println job-result)", "agent-5")==42)
    assert(clj("(println (if (resolve 'job-result) 1 0))")==0)
    log("Clojure job retained 42 only in agent-5")
  end
  cv({"rollback","mining","spare"},"revision=6 status=running previous=9")
  probe(5,"v1")
  -- The unknown host must not hide a valid target's success.
  local partial = cv({"deploy","mining","7","app.lua","miner,absent"},"1 of 2 targets failed",true)
  assert(partial:find("miner revision=7",1,true))
  probe(3,"v2")
  signal(3,"reboot")
  waitFor(3,"restarted")
  sleep(3)
  cv({"status","mining","miner"},"revision=7 status=running previous=6")
  probe(3,"v2")
  cv({"rollback","mining","miner"},"revision=6 status=running previous=7")
  probe(3,"v1")
  log("PASS deployment")
end
local function agent(name)
  if engine=="session" then
    assert(shell.execute("/cv-agent", name, "2", "clojure"))
  else
    assert(shell.execute("/cv-agent", name, "2"))
  end
  error("agent exited")
end
local function sessions()
  local clj = dofile("crblib").client.connect("gw"):workload("clojure")
  local readMarker = "(println (if (resolve 'marker) (var-get (resolve 'marker)) 0))"
  assert(clj("(def marker 41)\n(println (inc marker))")==42)
  assert(clj(readMarker)==41)
  log("Main session retained its definition")
  -- More than one WASI read, with quotes, a backslash and the reply trailer.
  local message = string.rep("abc",1600)..' "hello" \\ end'
  assert(clj("(print "..textutils.serializeJSON(message)..")")==message)
  assert(clj([[(println "header") (println "OK")]])=="header\nOK\n")
  assert(clj("(println (if (nil? (read-line)) 1 0))")==1)
  log("Multiline response, large request and private stdin verified")
  local ok,err = pcall(clj, '(throw (ex-info "intentional" {}))')
  assert(not ok and tostring(err):find("intentional",1,true))
  assert(not pcall(clj, "(bad"))
  assert(clj(readMarker)==41)
  log("Recovered from runtime and syntax errors")
  assert(clj(readMarker,"other")==0)
  assert(clj("(def marker 8) (println marker)","other")==8)
  assert(clj(readMarker)==41 and clj(readMarker,"other")==8)
  log("Named sessions have independent definitions")
  command("/crb", {"reset","clojure","-s","other"}, "session 'other' reset")
  assert(clj(readMarker,"other")==0 and clj(readMarker)==41)
  log("Reset left main intact and recreated other cleanly")
  log("PASS sessions")
end
local function alex()
  sleep(2)
  deploy()
  clients()
  if fs.exists("sessions") then return sessions() end
  if fs.exists("smoke") then
    local answer = require("clojure_client")("(println (+ 20 22))")
    log("Clojure result "..tostring(answer))
    assert(tonumber(answer)==42)
    log("PASS command")
    return
  end
  if fs.exists("benchmark") then
    local function timed(args,expected)
      local start = os.clock()
      local result = cv(args,expected)
      log(("BENCH %s %.2f"):format(args[1], os.clock()-start))
      return result
    end
    signal(3,"prepare")
    timed({"install"}, "Schema ready")
    assert(timed({"init","mining","Alex"})=="1")
    save("app.lua",program)
    for base=1,4 do
      local version = "v"..base
      save("version.txt",version)
      local rev = tostring(base+1)
      local expected = "miner revision="..rev.." status=running"
      if base==4 then
        assert(timed({"commit","mining","main",tostring(base),"Alex","Publish",
          "app.lua","version.txt"})==rev)
        timed({"deploy","mining",rev,"app.lua","miner"},expected)
      else
        timed({"ship","mining","main",tostring(base),"Alex","Publish","app.lua",
          "miner","app.lua","version.txt"},expected)
      end
      probe(3,version)
    end
    log("PASS benchmark")
    return
  end
  if fs.exists("ship-test") then
    -- Direct guest check: use the real CLI, a new DB and a remote checkout.
    signal(3,"prepare")
    cv({"install"}, "Schema ready")
    assert(cv({"init","mining","Alex"})=="1")
    save("app.lua",program)
    save("version.txt","from-wasm")
    cv({"ship","mining","main","1","Alex","Direct","app.lua","miner",
      "app.lua","version.txt"}, "miner revision=2 status=running")
    probe(3,"from-wasm")
    log("PASS ship")
    return
  end
  cv({"install"}, "Schema ready")
  assert(cv({"init","mining","Alex"})=="1")
  assert(cv({"init","factory","Alex"})=="2")
  fs.makeDir("src")
  save("src/miner.clj",original)
  save("notes.txt","Alex's note\n")
  assert(cv({"commit","mining","main","1","Alex","Set depth","src/miner.clj","notes.txt"})=="3")
  signal(5,"prepared")
  signal(3,"published")
  waitFor(3,"edited")
  save("src/miner.clj","(def depth 35)\n")
  cv({"commit","mining","main","3","Alex","Outdated","src/miner.clj"},"Rejected",true)
  assert(cv({"head","mining","main"})=="4")
  cv({"diff","mining","3","4"},"modified")
  cv({"checkout","mining","4","synced"},"Checked out")
  assert(read("synced/src/miner.clj")==edited and not fs.exists("synced/notes.txt"))
  cv({"log","mining","main"},"Dig deeper")
  assert(cv({"restore","mining","main","4","3","Alex","Restore"})=="5")
  signal(3,"restored")
  waitFor(3,"verified")
  log("PASS sharing")
  releases()
end
local function sam()
  if fs.exists("ship-test") then
    waitFor(2,"prepare")
    clients()
    return agent("miner")
  end
  waitFor(2,"published")
  clients()
  assert(cv({"projects"})=="factory | mining")
  assert(cv({"head","factory","main"})=="2")
  cv({"checkout","factory","3","wrong"},"Revision does not belong",true)
  assert(not fs.exists("wrong"))
  cv({"checkout","mining","3","work"},"Checked out")
  assert(read("work/src/miner.clj")==original and read("work/notes.txt")=="Alex's note\n")
  shell.setDir("work")
  save("work/src/miner.clj",edited)
  assert(cv({"commit","mining","main","3","Sam","Dig deeper","src/miner.clj","--delete","notes.txt"})=="4")
  shell.setDir("")
  signal(2,"edited")
  waitFor(2,"restored")
  cv({"checkout","mining","5","recovered"},"Checked out")
  assert(read("recovered/src/miner.clj")==original and read("recovered/notes.txt")=="Alex's note\n")
  log("PASS restored")
  signal(2,"verified")
  parallel.waitForAny(function() agent("miner") end, function()
    waitFor(2, "reboot")
    save("resume-agent","yes")
    os.reboot()
  end)
end
local function main()
  log(os.version().." ".._VERSION.." pack="..type(string.pack).." bit32="..type(bit32))
  if not peripheral.isPresent("left") then assert(periphemu.create("left","modem")) end
  rednet.open("left")
  if id==3 and fs.exists("resume-agent") then
    log("Restarting agent from persisted release")
    signal(2,"restarted")
    return agent("miner")
  end
  if id==0 then
    for i=1,5 do assert(periphemu.create(i,"computer")); sleep(0.15) end
  end
  if id==0 or id==1 or (id==4 and direct) then
    if id==4 then waitFor(2,"register") end
    local native = term.current()
    local write = native.write
    local output = ""
    native.write=function(s) output=output..s; write(s) end
    local pos = native.setCursorPos
    native.setCursorPos=function(x,y)
      if #output>0 then log(output);output="" end
      pos(x,y)
    end
    if id==1 then sleep(1) end
    shell.execute(id==0 and "gateway" or "worker","gw")
    error("service exited")
  elseif id==2 then alex()
  elseif id==3 then sam()
  elseif id==4 then relay()
  else waitFor(2,"prepared"); clients(); agent("spare") end
end
local ok, why = pcall(main)
if not ok then log("FAIL "..tostring(why)) end
while true do sleep(10) end
