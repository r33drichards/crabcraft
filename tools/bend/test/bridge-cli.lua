-- Start in the isolated computer root created by bridge-cli.test.mjs.
-- The compiler lives on the mounted disk, never in the current directory.
local function path(p)
  return (p:gsub("^/", ""))
end
fs = {}
function fs.exists(name)
  local f = io.open(path(name), "rb")
  if not f then return false end
  f:close()
  return true
end
function fs.open(name, mode)
  local f, err = io.open(path(name), mode)
  if not f then return nil, err end
  return {
    readAll=function() return f:read("*a") end,
    write=function(data) assert(f:write(data)) end,
    close=function() assert(f:close()) end,
  }
end
function fs.makeDir(name)
  assert(name == "outdir")
  assert(os.rename("new-directory", name))
end
function fs.combine(a, b) return a .. "/" .. b end
function fs.getName(name) return name:match("[^/]+$") end

local function read(name)
  local h = assert(fs.open(name, "rb"))
  local data = h.readAll()
  h.close()
  return data
end
local function fails(text, fn, ...)
  local ok, err = pcall(fn, ...)
  assert(not ok and tostring(err):find(text, 1, true), tostring(err))
end
local function cli(...)
  local output = {}
  local env = setmetatable({print=function(value) output[#output+1] = value end}, {__index=_G})
  assert(loadfile("bend-cli.lua", "t", env))(...)
  return table.concat(output, "\n")
end

local lib, bend = require("crblib"), require("bend")
local compiler = bend.load()
assert(compiler.path == "/disk/compiler.wasm")
assert(compiler.bytes == #read(compiler.path))
assert(bend.load(compiler.path) == compiler)
if fs.exists("/disk/compiler.deflate") then
  assert(require("inflate")(read("/disk/compiler.deflate")) == read(compiler.path))
end

local kernel = bend.compile(read("kernel.bend"), {name="kernel"})
assert(kernel.wasm:sub(1, 4) == "\0asm")
assert(bend.run(kernel, "run", {x=5}) == 22)
assert(bend.run(kernel, "run", {x=4294967295}) == 4)
local result = bend.run(kernel, "process", {x={0,1,2}})
assert(#result == 3 and result[1] == 7 and result[2] == 10 and result[3] == 13)
assert(#bend.run(kernel, "process", {x={}}) == 0)
fails("unknown method", bend.run, kernel, "missing", {})
fails("missing argument x", bend.run, kernel, "run", {})
fails("expected U32", bend.run, kernel, "run", {x=-1})
fails("expected U32", bend.run, kernel, "process", {x={0,0.5}})
fails("expected dense list", bend.run, kernel, "process", {x={key=1}})
local many = {}
for i=1,kernel.config.maxItems+1 do many[i] = i end
fails("expected bounded U32 list", bend.run, kernel, "process", {x=many})
fails("65536", bend.compile, (" "):rep(65536))
fails("Only import Base", bend.compile, "import Unknown\n")

-- The same compiler must recover after errors and produce repeatable artifacts.
cli("build", "kernel.bend", "--out", "outdir")
assert(read("outdir/kernel.wasm") == kernel.wasm)
assert(read("outdir/kernel.wit") == kernel.wit)
assert(read("outdir/kernel.json") == kernel.schema)
assert(read("outdir/kernel.yml") == kernel.manifest)
fails("output directory already exists", cli, "build", "kernel.bend", "--out", "outdir")
fails("build requires --out", cli, "build", "kernel.bend")
fails("unknown or duplicate", cli, "run", "kernel.bend", "--name", "a", "--name", "b")
assert(cli("run", "kernel.bend", "--args", "single.json") == "22")
local list = cli("run", "kernel.bend", "--args", "batch.json", "--method", "process")
assert(table.concat(lib.json.decode(list), ",") == "10,13,16,19,22")
assert(cli("run", "answer.bend", "--entry", "main", "--name", "my-answer",
           "--compiler", "/disk/compiler.wasm") == "42")
local input = assert(fs.open("inputs.json", "wb"))
input.write('{"x":[1,2,3],"y":[2,3,4]}')
input.close()
-- Inclusive sums are 20, 59 and 123. Their bitwise XOR is 84.
assert(cli("run", "pipeline.bend", "--args", "inputs.json", "--graph", "pipeline.json") == "84")
assert(bend.load() == compiler)
print("Bridge CLI OK")
