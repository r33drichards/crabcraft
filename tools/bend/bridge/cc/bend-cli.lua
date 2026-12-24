local argv = {...}
local command, source = argv[1], argv[2]
-- Also accept the file-first spelling of the upstream check and emit commands.
if command and command:match("%.bend$") then
  source = command
  if argv[2] == "--check-only" then command = "check"
  elseif argv[2] == "--verdict" then command = "verdict"
  elseif argv[2] == "-o" then command = "emit"; table.insert(argv, 3, "--out")
  elseif not argv[2] then command = "eval"
  else error("expected --check-only, --verdict or -o OUTPUT", 0) end
end
local flags = {
  check={}, verdict={}, eval={}, call={entry=true,args=true}, emit={out=true},
  run={entry=true,name=true,graph=true,args=true,method=true,gateway=true},
  build={entry=true,name=true,graph=true,out=true}
}
if not source or not flags[command] then
  print("bend-cli check|verdict|eval FILE.bend")
  print("bend-cli call FILE.bend [--entry FN] [--args ARRAY.json]")
  print("bend-cli emit FILE.bend --out NEW.{c,js,mjs,bendtt}")
  print("bend-cli run FILE.bend [--args FILE.json] [--method run|process] [--gateway NAME]")
  print("bend-cli build FILE.bend --out NEW_DIR")
  print("run/build accept --entry FN --name NAME --graph FILE.json")
  print("Add --verdict to require proof verification before execution or output")
  return
end

local opts, i = {}, 3
while i <= #argv do
  local key = argv[i]:match("^%-%-(%w+)$")
  local allowed = flags[command][key] or key == "compiler" or key == "kernel"
    or (key == "verdict" and command ~= "verdict" and command ~= "check")
  assert(allowed and opts[key] == nil, "unknown or duplicate option " .. argv[i])
  if key == "verdict" then opts.verdict = true
  else
    opts[key] = assert(argv[i+1], "missing value for " .. argv[i])
    i = i + 1
  end
  i = i + 1
end
assert(not opts.kernel or command == "verdict" or opts.verdict, "--kernel requires a verdict")
if command == "build" or command == "emit" then
  assert(opts.out, command .. " requires --out")
  assert(not fs.exists(opts.out), command == "build" and "output directory already exists" or "output file already exists")
end

local function read(path)
  local h = assert(fs.open(path, "rb"))
  local data = h.readAll()
  h.close()
  return data
end
local function write(path, data)
  local h = assert(fs.open(path, "wb"))
  h.write(data)
  h.close()
end
local json = require("crblib").json
local bend = require("bend")
local project = require("bend-files").read(source)
project.kernel, project.entry = opts.kernel, opts.entry
bend.load(opts.compiler)
if command == "verdict" or opts.verdict then
  assert(bend.verdict(project.source, project))
  print("ALL PROOFS CHECK")
  if command == "verdict" then return end
end
if command == "check" then
  bend.check(project.source, project)
  print("Bend check passed. Use verdict for BendTT verification.")
  return
elseif command == "eval" then
  print(bend.eval(project.source, project))
  return
elseif command == "call" then
  if opts.args then project.args = json.decode(read(opts.args)) end
  local _, text = bend.call(project.source, project)
  print(text)
  return
elseif command == "emit" then
  local text, outside = bend.emit(project.source, opts.out:match("%.([^.]+)$"), project)
  for _,warning in ipairs(outside or {}) do print("Out of scope: " .. warning) end
  write(opts.out, text)
  print("Wrote " .. opts.out)
  return
end

project.name = opts.name or fs.getName(source):gsub("%.bend$", "")
project.graph = opts.graph and json.decode(read(opts.graph))
local artifact = bend.compile(project.source, project)
if command == "build" then
  fs.makeDir(opts.out)
  for ext,data in pairs({wasm=artifact.wasm, wit=artifact.wit, json=artifact.schema, yml=artifact.manifest}) do
    write(fs.combine(opts.out, artifact.name .. "." .. ext), data)
  end
  print("Built " .. artifact.name .. " in " .. opts.out)
else
  local args = opts.args and json.decode(read(opts.args)) or {}
  local method = opts.method or (artifact.config.methods.run and "run" or "process")
  assert((method == "run" or method == "process") and artifact.config.methods[method], "unknown method")
  local output
  if opts.gateway then
    local pool = bend.deploy(artifact, opts.gateway)
    output = pool[method](args)
  else
    output = bend.run(artifact, method, args)
  end
  print(json.encode(output))
end
