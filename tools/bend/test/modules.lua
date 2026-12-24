-- No host reads through the mocked ComputerCraft filesystem. Return one real
-- crblib JSON request to JS so the reader and checker exercise the same graph.
local read = assert(loadfile("bridge/cc/bend-files.lua"))().read
local encode = assert(loadfile("../../dist/crblib.lua"))().json.encode
local root = "/disk/project/"
local source = {
  ["main.bend"] = "# entry\r\n\r\nimport ./lib-a/client.bend as C  # first\r\n" ..
    "import shared.bend as Second\ndef main() -> U32:\n  Second.bump(C.answer())\n",
  ["lib-a/client.bend"] = "import ../shared.bend as S\ndef answer() -> U32:\n  S.bump(40)\n",
  ["shared.bend"] = "import Base # bundled\ndef bump(x: U32) -> U32:\n  U32.inc(x)\n",
  ["unused.bend"] = "never read",
}
local seen, handles = {}, 0
local function localPath(path)
  assert(path:sub(1,#root) == root and not path:find("..", 1, true), "outside project")
  return path:sub(#root+1)
end
fs = {
  exists = function(p) return source[localPath(p)] ~= nil end,
  getSize = function(p) return #source[localPath(p)] end,
  open = function(p, mode)
    assert(mode == "rb")
    local key = localPath(p)
    seen[key] = (seen[key] or 0) + 1
    if not source[key] then return nil, "missing file " .. key end
    handles = handles+1
    return {readAll=function() return source[key] end, close=function() handles=handles-1 end}
  end,
}
local request = read(root .. "main.bend")
assert(request.file == "main.bend" and request.source == source["main.bend"])
assert(request.files["lib-a/client.bend"] == source["lib-a/client.bend"])
assert(request.files["shared.bend"] == source["shared.bend"] and seen["shared.bend"] == 1)
assert(not seen["unused.bend"] and not request.files["main.bend"] and handles == 0)
local function fails(name, why)
  local ok, err = pcall(read, root .. name)
  assert(not ok and tostring(err):find(why, 1, true), tostring(err))
  assert(handles == 0)
end
source["main.bend"] = "import Base\ndef f() -> U32:\n  1\n# import ../../ignored.bend as I"
assert(not read(root .. "main.bend").files)
source["main.bend"] = 'import Base\ndef f() -> IO(Unit):\n  import "../code.js"'
assert(not read(root .. "main.bend").files)
for _, bad in ipairs({"/disk/escape", "nested/../name", "dir//sub", "pkg@1.2.3.4/name",
                       "0x123/module", "hidden\\path", "nested/./mod"}) do
  source["main.bend"] = "import " .. bad .. ".bend as M"
  fails("main.bend", "invalid local Bend import")
end
source["main.bend"] = "import ../escape.bend as X"
fails("main.bend", "outside entry directory")
source["main.bend"] = "import ./lib-a/client.bend as X"
source["lib-a/client.bend"] = "import ../../outside.bend as A"
fails("main.bend", "outside entry directory")
source["lib-a/client.bend"] = "import ../main.bend as A"
fails("main.bend", "import cycle")
source["main.bend"] = "import shared.bend as Q\nimport shared.bend as Q"
fails("main.bend", "fresh alias")
source["main.bend"] = "import missing.bend as Missing"
fails("main.bend", "missing file missing.bend")
source["PROOF.bend"], source["LAWS.bend"] = "import Base", ""
fails("PROOF.bend", "must import ./LAWS.bend")
source["PROOF.bend"] = "import ./LAWS.bend as L"
assert(read(root .. "PROOF.bend").files["LAWS.bend"] == "")
source["main.bend"] = "import ./huge.bend as H"
source["huge.bend"] = (" "):rep(256 * 1024)
fails("main.bend", "exceed 256 KiB")
assert(not seen["huge.bend"])
print(encode(request))
