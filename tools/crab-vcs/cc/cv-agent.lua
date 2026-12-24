-- Run at boot on a trusted Rednet. One active project per target.
local name, sender, sessionWorkload = ...
sender = tonumber(sender)
assert(name and sender and sender >= 0 and sender % 1 == 0,
  "Usage: cv-agent <name> <allowed-sender-id> [session-workload]")
local protocol, root = "crab-vcs-deploy/1", "/cv-releases"
local opened = false
peripheral.find("modem", function(side) rednet.open(side) opened = true end)
assert(opened, "No modem attached")
rednet.host(protocol, name)
fs.makeDir(root)

local function read(path)
  local f = assert(fs.open(path, "rb"))
  local content = f.readAll()
  f.close()
  return content or ""
end

-- Alternate manifests. A failed write never overwrites the current pointer.
local state = { generation = 0 }
local function manifest(n) return root .. "/state" .. (n % 2) end
for i = 0, 1 do
  if fs.exists(manifest(i)) then
    local s = textutils.unserialize(read(manifest(i)))
    if s and s.generation > state.generation then state = s end
  end
end

local function persist(nextState)
  local path = manifest(nextState.generation)
  local data = textutils.serialize(nextState)
  local f = assert(fs.open(path, "wb"))
  f.write(data)
  f.close()
  assert(read(path) == data, "Could not persist active release")
end

-- Only resume the app for events matching its last os.pullEvent filter.
-- Save its working directory across yields without changing the agent's.
local app
local function step(job, ...)
  local cwd = shell.dir()
  shell.setDir(job.cwd)
  local ok, value = coroutine.resume(job.co, ...)
  job.cwd = shell.dir()
  shell.setDir(cwd)
  if not ok then error(value, 0) end
  if coroutine.status(job.co) == "dead" then
    assert(value, "Lua entry failed")
    return nil
  end
  job.filter = value
  return job
end

local function start(release)
  local path = release.dir .. "/" .. release.entry
  assert(fs.exists(path) and not fs.isDir(path), "Entry file missing")
  if release.entry:match("%.clj$") then
    -- Keep job definitions out of the VCS planner's main session. The
    -- generated 0.3.0 client only exposes main, so use the named proxy here.
    local source = read(path) .. '\n(println "CV_AGENT_DONE")\n'
    local output
    if sessionWorkload then
      local clj = dofile("/crblib").client.connect():workload(sessionWorkload)
      output = clj(source, "agent-" .. os.getComputerID())
    else
      output = require("clojure_client")(source)
    end
    local result = type(output) == "string" and output:match("^(.*)CV_AGENT_DONE%s*$")
    assert(result, "Clojure entry did not complete")
    write(result)
    return nil
  end
  return step({ cwd = release.dir, co = coroutine.create(function()
    -- A yielded shell.execute would leave a frame on the agent's shell
    -- stack when a new release replaces its coroutine. Own this app's env.
    local view = setmetatable({ getRunningProgram = function() return fs.combine(path) end },
                              { __index = shell })
    local env = { shell = view, arg = { [0] = path }, multishell = multishell }
    env.require, env.package = require("cc.require").make(env, fs.getDir(path))
    return os.run(env, path)
  end) })
end

local function checkout(m, dir)
  local rev, entry = m.revision, m.entry
  assert(type(rev) == "number" and rev >= 1 and rev <= 9007199254740991 and rev % 1 == 0,
    "Invalid revision")
  assert(type(entry) == "string" and not entry:find("[%c\\]")
    and (entry:match("%.lua$") or entry:match("%.clj$")), "Invalid entry path")
  local p = "/" .. entry .. "/"
  assert(not (p:find("//", 1, true) or p:find("/./", 1, true) or p:find("/../", 1, true)),
    "Expected a relative entry with no traversal")
  assert(shell.execute("/cv", "checkout", m.project, ("%.0f"):format(rev), dir)
    and fs.isDir(dir), "Checkout failed")
  return { revision = rev, entry = entry, dir = dir }
end

local function change(m)
  local fresh = m.op == "deploy"
  local n = state.generation + 1
  while fs.exists(root .. "/" .. n) do n = n + 1 end
  local dir = root .. "/" .. n
  local ok, err = pcall(function()
    local release = fresh and checkout(m, dir) or assert(state.previous, "No previous release")
    local nextState = { generation = state.generation + 1, project = m.project, active = release,
      previous = state.active, request = m.id }
    local candidate = start(release)
    persist(nextState)
    state, app = nextState, candidate
  end)
  if not ok then
    if fresh and fs.exists(dir) then fs.delete(dir) end
    error(err, 0)
  end
end

local function handle(m)
  assert(type(m.project) == "string" and m.project:match("%S") and not m.project:find("%z"),
    "Invalid project")
  assert(not state.project or m.project == state.project, "Target belongs to another project")
  if m.op == "status" or m.id == state.request then return end
  assert(m.op == "deploy" or m.op == "rollback", "Unknown operation")
  change(m)
end

local function serve()
  while true do
    local from, m = rednet.receive(protocol)
    if from == sender and type(m) == "table" and type(m.id) == "string" then
      local ok, err = pcall(handle, m)
      local a = state.active
      rednet.send(from, { id = m.id, ok = ok, err = err and tostring(err),
        project = state.project or m.project, revision = a and a.revision or 0,
        previous = state.previous and state.previous.revision or 0, entry = a and a.entry or "",
        status = app and "running" or a and "stopped" or "empty" }, protocol)
    end
  end
end

local function supervise()
  while true do
    local event = table.pack(os.pullEvent())
    if app and (not app.filter or app.filter == event[1]) then
      local ok, nextJob = pcall(step, app, table.unpack(event, 1, event.n))
      app = ok and nextJob or nil
      if not ok then printError(nextJob) end
    end
  end
end

-- Do not repeat completed remote jobs on boot.
if state.active and state.active.entry:match("%.lua$") then
  local ok, job = pcall(start, state.active)
  if ok then app = job else printError(job) end
end
parallel.waitForAny(supervise, serve)
