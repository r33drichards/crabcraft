-- ComputerCraft client for crab:irc/server@0.1.0
local nick, channel, gateway = ...
if not nick then print("Usage: chat Alice #cc [gateway]"); return end
channel = channel or "#cc"
local input, room, history, queue = "", nil, {}, {}
local state, closing = "connecting", false
local function draw()
  local w,h=term.getSize()
  local color=term.isColor()
  local function row(y,s,fg,bg)
    if color then term.setBackgroundColor(bg or colors.black); term.setTextColor(fg or colors.white) end
    term.setCursorPos(1,y); term.clearLine(); term.write(s:sub(1,w))
  end
  row(1," IRC | "..nick.." | "..(room or state),colors.white,colors.blue)
  local y=h-1
  for i=#history,1,-1 do
    local s,fg=history[i][1],history[i][2]
    for j=math.floor((#s-1)/w)*w+1,1,-w do
      if y<2 then break end
      row(y,s:sub(j),fg); y=y-1
    end
    if y<2 then break end
  end
  for i=2,y do row(i,"") end
  local tail=input:sub(math.max(1,#input-w+4))
  row(h,"> "..tail,colors.white,colors.gray)
  term.setCursorPos(#tail+3,h); term.setCursorBlink(true)
end
local function log(s,fg)
  history[#history+1]={s:gsub("%c"," "),fg}
  if #history>80 then table.remove(history,1) end
end
local function same(a,b) return a and b and a:lower()==b:lower() end
local function display(line)
  local src,cmd,args=line:match("^:([^ ]+) (%S+) ?(.*)$")
  if not src then log(line); return true end
  local who=src:match("^[^!]+")
  local target,body=args:match("^(%S+) :(.*)$")
  if cmd=="PRIVMSG" then
    if same(target,nick) then log("[DM "..who.."] "..body,colors.magenta)
    else log("<"..who.."> "..body) end
  elseif cmd=="JOIN" then
    if same(who,nick) then room=args end
    log("+ "..who.." joined "..args,colors.lime)
  elseif cmd=="PART" or cmd=="QUIT" then
    if same(who,nick) then room=nil end
    log("- "..who.." "..(cmd=="PART" and "left "..args or "quit"),colors.orange)
  elseif cmd=="NICK" then log(who.." is now "..args:sub(2),colors.yellow)
  elseif cmd=="353" then log("Users: "..(args:match(" :(.*)") or args),colors.cyan)
  elseif cmd=="001" then log(body or args,colors.lime)
  elseif tonumber(cmd) and tonumber(cmd)>=400 then
    log(cmd.." "..(args:match(" :(.*)") or args),colors.red); return false
  elseif cmd~="366" then log(line) end
  return true
end
local proxy,id
local function send(line)
  if #line>510 or line:find("[\r\n%z]") then log("Invalid line or over 510 bytes",colors.red); return false end
  local data=proxy.exchange{id=id,line=line}
  local ok=true
  for s in data:gmatch("[^\r\n]+") do if not display(s) then ok=false end end
  return ok
end
local function submit(s)
  local cmd,arg=s:match("^/(%S+)%s*(.*)$")
  cmd=cmd and cmd:lower()
  local target,msg
  if cmd=="quit" then closing=true; return
  elseif cmd=="join" and arg:match("^#%S+$") then send("JOIN "..arg); return
  elseif cmd=="part" then if room then send("PART "..room) end; return
  elseif cmd=="names" then send("NAMES"); return
  elseif cmd=="nick" and arg:match("^%S+$") then
    if send("NICK "..arg) then nick=arg end; return
  elseif cmd=="msg" then target,msg=arg:match("^(%S+)%s+(.+)$")
  elseif s:sub(1,1)~="/" then
    if not room then log("Use /join #room first",colors.yellow); return end
    target,msg=room,s
  end
  if not target then log("/join #room  /part  /names  /nick name  /msg nick text  /quit",colors.cyan); return end
  if send("PRIVMSG "..target.." :"..msg) then
    log((same(target,room) and "<"..nick.."> " or "[to "..target.."] ")..msg,colors.lightBlue)
  end
end
local function network()
  proxy=crab.client.connect(gateway):workload("irc")
  id=proxy.connect()
  if not nick:match("^%S+$") or not send("NICK "..nick) then error("Choose another nickname",0) end
  assert(send("USER cc 0 * :ComputerCraft"),"Registration failed")
  state="online"
  log("Type /help for commands",colors.cyan)
  send("JOIN "..channel)
  while not closing do
    if #queue>0 then submit(table.remove(queue,1))
    else
      local timer=os.startTimer(1)
      repeat
        local ev,n=os.pullEvent()
        if ev=="timer" and n==timer then send(""); break end
      until closing or #queue>0
      os.cancelTimer(timer)
    end
  end
end
-- Keep the editor live while rednet.receive waits for gateway replies.
local job=coroutine.create(function()
  local ok,err=pcall(network)
  if id then pcall(function() proxy.exchange{id=id,line="QUIT :bye"} end) end
  if not ok then error(err,0) end
end)
local function run()
  local ev={}
  while true do
    local ok,filter=coroutine.resume(job,(table.unpack or unpack)(ev))
    if not ok then error(filter,0) end
    if coroutine.status(job)=="dead" then return end
    repeat
      draw()
      ev={os.pullEventRaw()}
      local e,k=ev[1],ev[2]
      if e=="char" or e=="paste" then input=(input..k:gsub("%c"," ")):sub(1,540)
      elseif e=="key" and k==keys.backspace then input=input:sub(1,-2)
      elseif e=="key" and k==keys.enter and #input>0 then
        if #queue<8 then queue[#queue+1]=input; input="" else log("Send queue full",colors.red) end
      elseif e=="terminate" then closing=true end
    until not filter or e==filter or e=="terminate"
  end
end
local ok,err=pcall(run)
term.setCursorBlink(false); term.setBackgroundColor(colors.black); term.setTextColor(colors.white)
term.clear(); term.setCursorPos(1,1)
if not ok then
  if history[#history] then print(history[#history][1]) end
  print("Disconnected: "..tostring(err))
else print("Disconnected") end
