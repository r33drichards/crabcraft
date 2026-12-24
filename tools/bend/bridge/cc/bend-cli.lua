local argv = {...}
local command, source = argv[1], argv[2]
if not source or (command ~= "run" and command ~= "build") then
  print("bend-cli run FILE.bend [--args FILE.json] [--method run|process] [--gateway NAME]")
  print("bend-cli build FILE.bend --out NEW_DIR")
  print("Both accept --entry FN --name NAME --graph FILE.json --compiler PATH")
  return
end

local allowed = {entry=true, name=true, graph=true, compiler=true}
if command == "build" then
  allowed.out = true
else
  allowed.args, allowed.method, allowed.gateway = true, true, true
end
local opts = {}
for i=3,#argv,2 do
  local key = argv[i]:match("^%-%-(%w+)$")
  assert(allowed[key] and not opts[key], "unknown or duplicate option " .. argv[i])
  opts[key] = assert(argv[i+1], "missing value for " .. argv[i])
end
if command == "build" then
  assert(opts.out, "build requires --out NEW_DIR")
  assert(not fs.exists(opts.out), "output directory already exists")
end

local function read(path)
  local h = assert(fs.open(path, "rb"))
  local data = h.readAll()
  h.close()
  return data
end

local json = require("crblib").json
local bend = require("bend")
local args = opts.args and json.decode(read(opts.args)) or {}
local graph = opts.graph and json.decode(read(opts.graph))
local text = read(source)
bend.load(opts.compiler)
local artifact = bend.compile(text, {
  name=opts.name or fs.getName(source):gsub("%.bend$", ""), entry=opts.entry, graph=graph
})
if command == "build" then
  fs.makeDir(opts.out)
  for ext,data in pairs({wasm=artifact.wasm, wit=artifact.wit, json=artifact.schema, yml=artifact.manifest}) do
    local h = assert(fs.open(fs.combine(opts.out, artifact.name .. "." .. ext), "wb"))
    h.write(data)
    h.close()
  end
  print("Built " .. artifact.name .. " in " .. opts.out)
else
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
