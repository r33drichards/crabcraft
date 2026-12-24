-- Collect only the local source files named in the leading import block.
-- Never pass a path taken directly from a Bend program to a filesystem API.
local M = {}
local LIMIT = 256 * 1024

local function resolve(file, spec)
  local parts = {}
  for part in file:gmatch("([^/]+)/") do parts[#parts+1] = part end
  assert(spec:sub(-5) == ".bend", "expected an import of a .bend file")
  local rest = spec:sub(1, -6):gsub("^%./", "")
  while rest:sub(1,3) == "../" do
    assert(#parts > 0, "import outside entry directory: " .. spec)
    table.remove(parts)
    rest = rest:sub(4)
  end
  for part in (rest .. "/"):gmatch("([^/]*)/") do
    assert(part:match("^[A-Za-z_][A-Za-z0-9_%-]*$"), "invalid local Bend import: " .. spec)
    parts[#parts+1] = part
  end
  return table.concat(parts, "/") .. ".bend"
end

function M.read(path)
  local root, entry = path:match("^(.-)([^/]+)$")
  assert(entry and entry:match("^[^/\\%z]+%.bend$"), "expected a .bend entry filename")
  local files, loading = {}, {}
  local remaining = LIMIT
  local function visit(file)
    assert(not loading[file], "an import cycle through " .. file)
    if files[file] then return end
    local name = root .. file
    if fs.getSize and fs.exists(name) then
      assert(fs.getSize(name) <= remaining, "Bend sources exceed 256 KiB")
    end
    local h = assert(fs.open(name, "rb"))
    local text = h.readAll()
    h.close()
    remaining = remaining - #text
    assert(remaining >= 0, "Bend sources exceed 256 KiB")
    files[file], loading[file] = text, true
    local aliases = {}
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
      line = line:gsub("^%s+", "")
      if line ~= "" and line:sub(1,1) ~= "#" then
        if not line:match("^import%s") then break end
        local spec, rest = line:match("^import%s+(%S+)(.*)$")
        if not (spec == "Base" and (rest:match("^%s*$") or rest:match("^%s*#"))) then
          local alias, tail
          if rest then alias, tail = rest:match("^%s+as%s+([A-Za-z_][A-Za-z0-9_]*)%s*(.*)$") end
          assert(tail and (tail == "" or tail:sub(1,1) == "#"),
                 "Only import Base needs no alias, use import <path> as <Name>")
          assert(not aliases[alias], "expected a fresh alias: " .. alias)
          aliases[alias] = true
          visit(resolve(file, spec))
        end
      end
    end
    loading[file] = nil
  end
  visit(entry)
  if entry == "PROOF.bend" and fs.exists(root .. "LAWS.bend") and not files["LAWS.bend"] then
    error("PROOF.bend must import ./LAWS.bend", 0)
  end
  local source = files[entry]
  files[entry] = nil
  return {file=entry, source=source, files=next(files) and files or nil}
end

return M
