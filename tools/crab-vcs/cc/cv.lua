-- Trusted Rednet. The Clojure command plans SQL, the SQLite reactor executes it.
local op, args = select(1, ...), { select(2, ...) }
local usage = {
  install = "", projects = "", init = "PROJECT AUTHOR",
  branches = "PROJECT", tags = "PROJECT", head = "PROJECT BRANCH",
  log = "PROJECT BRANCH", files = "PROJECT REV", read = "PROJECT REV PATH",
  branch = "PROJECT NAME REV AUTHOR", tag = "PROJECT NAME REV",
  diff = "PROJECT REV REV", restore = "PROJECT BRANCH BASE SOURCE AUTHOR MESSAGE",
  commit = "PROJECT BRANCH BASE AUTHOR MESSAGE",
  checkout = "PROJECT REV NEW_DIRECTORY",
  deploy = "PROJECT REV ENTRY TARGETS", rollback = "PROJECT TARGETS",
  status = "PROJECT TARGETS", ship = "PROJECT BRANCH BASE AUTHOR MESSAGE ENTRY TARGETS",
}
local function help(cmd)
  print("cv " .. cmd .. " " .. usage[cmd] ..
    ((cmd == "commit" or cmd == "ship") and " [FILE ...] [--delete FILE ...]" or ""))
end
if not usage[op] then
  for cmd in pairs(usage) do help(cmd) end
  return
end

local function read(path)
  local f, err = fs.open(path, "rb")
  if not f then error(err or ("Cannot read " .. path), 0) end
  local data = f.readAll()
  f.close()
  return data or ""
end

-- Lua's %q does not emit Clojure string literals.
local function literal(s)
  return '"' .. s:gsub('[%c"\\]', function(c)
    if c == '"' or c == "\\" then return "\\" .. c end
    return ("\\u%04x"):format(c:byte())
  end) .. '"'
end

local function query(op, args)
  local params, destination = {}, nil
  for name in usage[op]:gmatch("%S+") do
    local s = args[#params + 1]
    if not s then help(op); error("Invalid arguments", 0) end
    if name == "NEW_DIRECTORY" then
      destination = shell.resolve(s)
      if fs.exists(destination) then error("Choose a new directory", 0) end
    elseif name == "REV" or name == "BASE" or name == "SOURCE" then
      if not s:match("^[1-9]%d*$") then error(name .. " must be a positive revision", 0) end
      params[#params + 1] = s
    else
      params[#params + 1] = literal(s)
    end
  end
  if op == "commit" then
    local files, deleting = {}, false
    for i = #params + 1, #args do
      local path = args[i]
      if path == "--delete" then
        if deleting or i == #args then help(op); error("Invalid arguments", 0) end
        deleting = true
      else
        local content = deleting and "nil" or literal(read(shell.resolve(path)))
        files[#files + 1] = literal(path) .. " " .. content
      end
    end
    if #files == 0 then help(op); error("Invalid arguments", 0) end
    params[#params + 1] = "{" .. table.concat(files, " ") .. "}"
  elseif #args ~= #params + (destination and 1 or 0) then
    help(op); error("Invalid arguments", 0)
  end

  local source = read(fs.combine(fs.getDir(shell.getRunningProgram()), "vcs.clj"))
  local expr = op == "install" and '(doseq [s schema] (println "CVSQL" s))'
    or '(println "CVSQL" (plan :' .. op .. ' ' .. table.concat(params, " ") .. '))'
  local output = require("clojure_client")(source .. "\n" .. expr .. "\n")
  local sql = type(output) == "string" and output:match("^%s*CVSQL (.+)")
  if not sql then error("Clojure returned no plan. " .. tostring(output), 0) end

  local db = require("sqlite_client")
  local rows
  repeat
    -- Only the fixed schema emits several plans. File contents can include CVSQL.
    local split = op == "install" and sql:find("\nCVSQL ", 1, true)
    local reply = db.exec(split and sql:sub(1, split - 1) or sql)
    if not reply.ok then error(reply.err or "SQLite failed", 0) end
    rows = assert(textutils.unserialiseJSON(reply.ok, { parse_null = true })).rows
    sql = split and sql:sub(split + 7)
  until not sql

  if (op == "checkout" or op == "files" or op == "diff") and rows[1] and rows[1][1] == "" then
    error("Revision does not belong to this project", 0)
  end

  return rows, destination
end

if op == "ship" or op == "deploy" or op == "status" or op == "rollback" then
  return require("cv-deploy").run(op, args, function(commitArgs)
    local rows = query("commit", commitArgs)
    if not rows[1] then error("Commit rejected. Check the branch head before shipping.", 0) end
    return rows[1][1]
  end)
end

local rows, destination = query(op, args)
if op == "checkout" then
  -- Refuse normalized paths, traversal and overwrites, including a directory
  -- created by another process while we were waiting for the network.
  if fs.exists(destination) then error("Choose a new directory", 0) end
  for _, row in ipairs(rows) do
    if fs.combine(destination, row[1]) ~= destination .. "/" .. row[1] then
      error("Invalid checkout path: " .. row[1], 0)
    end
  end
  fs.makeDir(destination)
  for _, row in ipairs(rows) do
    local path = fs.combine(destination, row[1])
    if fs.exists(path) then error("File already exists: " .. path, 0) end
    fs.makeDir(fs.getDir(path))
    local file = assert(fs.open(path, "wb"))
    file.write(row[2])
    file.close()
  end
  print("Checked out " .. #rows .. (#rows == 1 and " file in " or " files in ") .. destination)
elseif op == "install" then
  print("Schema ready")
elseif #rows == 0 then
  if op == "commit" or op == "restore" then
    error("Rejected. Check the branch head and revisions before retrying.", 0)
  elseif op == "init" or op == "branch" or op == "tag" then
    error("Rejected. Check for an existing name or missing source revision.", 0)
  else
    print("(no rows)")
  end
elseif op == "read" then
  write(rows[1][1])
elseif op == "files" then
  for _, row in ipairs(rows) do print(row[1]) end
else
  for _, row in ipairs(rows) do
    for i, v in ipairs(row) do row[i] = v == textutils.json_null and "-" or tostring(v) end
    print(table.concat(row, "  "))
  end
end
