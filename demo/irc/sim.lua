-- Run the distributed programs unmodified. Each computer has its own globals,
-- files, display, coroutine and timers. Transport copies messages by value.
local function read(path)
  local h=assert(io.open(path,"rb")); local s=h:read("*a"); h:close(); return s
end
local function copy(v)
  if type(v)~="table" then return v end
  local r={}; for k,x in pairs(v) do r[k]=copy(x) end; return r
end
local hosts,nodes,events,routes={},{},{},{}
local now,seq=0,0
local function push(id,...) events[#events+1]={id,...} end
local function resume(n,...)
  local ok,f=coroutine.resume(n.co,...)
  if not ok then error(debug.traceback(n.co,tostring(f))) end
  n.filter=f
end
local function drain()
  local count=0
  while #events>0 do
    count=count+1; assert(count<2000,"event storm")
    local ev=table.remove(events,1)
    local n=assert(nodes[ev[1]])
    if coroutine.status(n.co)~="dead" and (not n.filter or n.filter==ev[2] or ev[2]=="terminate") then
      resume(n,table.unpack(ev,2))
    end
  end
end
local function tick()
  now=now+1
  for id=1,5 do
    local n=nodes[id]
    if n then
      local due={}
      for t,at in pairs(n.timers) do if now>=at then due[#due+1]=t end end
      table.sort(due)
      for _,t in ipairs(due) do n.timers[t]=nil; push(id,"timer",t) end
    end
  end
  drain()
end
local function boot(id,program,files,...)
  local n={files=files,timers={},rows={},out={},w=id==5 and 26 or 51,h=19}
  nodes[id]=n
  local env=setmetatable({package={path=""}}, {__index=_G}); env._G=env; env.bit32=bit32
  env.print=function(...)
    local args={...}; for i,v in ipairs(args) do args[i]=tostring(v) end
    local s=table.concat(args," "); print(now,id,s); n.out[#n.out+1]=s
    assert(not s:find("task error") and not s:find("FAILED:") and not s:find("Disconnected: "),s)
  end
  local function timer(delay) seq=seq+1; n.timers[seq]=now+delay; return seq end
  local function cancel(t) n.timers[t]=nil end
  local function pull(filter)
    local e={coroutine.yield(filter)}
    if e[1]=="terminate" then error("Terminated",0) end
    return table.unpack(e)
  end
  env.os={clock=function() return now end,getComputerID=function() return id end,
    startTimer=timer,cancelTimer=cancel,pullEvent=pull,pullEventRaw=coroutine.yield,
    queueEvent=function(...) push(id,...) end}
  env.peripheral={find=function(kind,fn) if kind=="modem" then fn("back") end end}
  env.rednet={
    open=function() n.open=true end,
    host=function(p,name) hosts[p]={name,id} end,
    lookup=function(p,name) local h=hosts[p]; if h and (not name or name==h[1]) then return h[2] end end,
    send=function(dst,m,p)
      assert(n.open and nodes[dst].open and p=="crabcraft")
      if m.type=="invoke" and id>=4 then
        assert(dst==1 and not routes[m.id]); routes[m.id]={id,1}
      elseif routes[m.id] then
        local r=routes[m.id]; r[#r+1]=dst
        if id==2 then assert(m.ok,m.err) end
      end
      push(dst,"rednet_message",id,copy(m),p); return true
    end,
    receive=function(p,timeout)
      local t=timeout and timer(timeout)
      while true do
        local e,s,m,proto=pull()
        if e=="rednet_message" and proto==p then if t then cancel(t) end; return s,m,proto end
        if e=="timer" and s==t then return nil end
      end
    end}
  local function open(path,mode)
    if mode:sub(1,1)=="w" then files[path]="" elseif not files[path] then return nil end
    return {readAll=function() return files[path] end,read=function() return files[path] end,
      close=function() end,write=function(a,b) files[path]=files[path]..(b or a) end}
  end
  env.fs={open=open,exists=function(p) return files[p]~=nil end,makeDir=function() end,
          delete=function(p) files[p]=nil end}
  env.io={open=open}
  env.loadfile=function(p) return load(assert(files[p]),"@"..p,"t",env) end
  env.keys={enter=28,backspace=14}
  env.colors={black=1,white=2,blue=3,gray=4,lime=5,cyan=6,yellow=7,red=8,lightBlue=9,orange=10,magenta=11}
  local x,y
  env.term={getSize=function() return n.w,n.h end,isColor=function() return id~=5 end,
    setTextColor=function() end,setBackgroundColor=function() end,setCursorBlink=function() end,
    setCursorPos=function(a,b) x,y=a,b; assert(x<=n.w and y<=n.h) end,
    clear=function() n.rows={} end,clearLine=function() n.rows[y]="" end,
    write=function(s) assert(x==1 and #s<=n.w); n.rows[y]=s end}
  n.co=coroutine.create(assert(load(read(program),"@"..program,"t",env)))
  resume(n,...); return n
end
local function screen(id) return table.concat(nodes[id].rows,"\n") end
local function expect(id,s)
  local v=screen(id)
  assert(v:find(s,1,true),"missing "..s.." on #"..id.."\n"..v)
  print("verified #"..id,s)
end
local function typeLine(id,s)
  push(id,"paste",s); push(id,"key",28)
end
boot(1,"gateway.lua",{},"gateway")
local worker=boot(2,"worker.lua",{wasmcraft=read("wasmcraft"),["irc.wasm"]=read("irc.wasm")},"gateway","--slots","1")
drain()
local admin=boot(3,"crb.lua",{["irc.yml"]=read("irc.yml"),["irc.json"]=read("irc.json")},"deploy","irc.yml")
drain()
assert(worker.files["slot1/workload.wasm"]==read("irc.wasm"))
assert(table.concat(admin.out):find("deployed"))
local a=boot(4,"chat.lua",{},"Alice","#cc")
local b=boot(5,"chat.lua",{},"Bob","#cc")
drain(); tick()
expect(4,"Bob joined #cc"); expect(5,"Users: Alice Bob")
push(5,"char","h"); push(5,"char","i"); push(5,"char","x"); push(5,"key",14)
typeLine(4,"hello Bob"); drain();tick()
expect(5,"<Alice> hello Bob"); expect(5,"> hi")
typeLine(5," Alice"); drain(); tick(); expect(4,"<Bob> hi Alice")
typeLine(4,"/msg Bob secret"); typeLine(5,"/msg Alice reply"); drain();tick()
expect(5,"[DM Alice] secret"); expect(4,"[DM Bob] reply")
for id=4,5 do print("SCREEN #"..id.."\n"..screen(id)) end
typeLine(5,"/nick Alice"); drain(); expect(5,"433 Nickname in use")
typeLine(5,"/part"); drain();tick(); expect(4,"Bob left #cc")
typeLine(4,"hidden"); typeLine(5,"/join #cc"); drain();tick()
assert(not screen(5):find("hidden")); expect(5,"Bob joined #cc")
typeLine(4,"/names"); drain(); expect(4,"Users: Alice Bob")
typeLine(5,"/quit"); drain();tick(); expect(4,"Bob quit")
typeLine(4,"/quit"); drain()
for _,n in ipairs({a,b}) do assert(coroutine.status(n.co)=="dead" and n.out[#n.out]=="Disconnected") end
local count=0
for _,r in pairs(routes) do
  assert(table.concat(r,",")==r[1]..",1,2,1,"..r[1],table.concat(r,","))
  count=count+1
end
assert(count>20)
print("PASS",count,"RPC round trips via gateway and worker")
