-- CrabCraft 0.3.0's session provider hook is named "picatlib". Install this
-- file under that name beside worker and wasmcraft. See runtime/README.md.
local wc = dofile("wasmcraft")
local waiting = {}
local driver = [=[
(loop []
  (if-let [line (read-line)]
    (do (try (with-in-str "" (load-string (read-string line)))
             (print "\nOK\n")
             (catch Throwable e (println "\nERROR" (pr-str (ex-message e)))))
        (flush)
        (recur))
    (System/exit 0)))
]=]

local function read(path)
  local file = assert(fs.open(path, "rb"))
  local data = file.readAll()
  file.close()
  return data or ""
end

-- One quoted string per line. A script may contain any number of forms,
-- newlines and quotes. The driver's own *in* stays private.
local function frame(body)
  return '"' .. body:gsub('[%c"\\]', function(c)
    if c == '"' or c == "\\" then return "\\" .. c end
    return ("\\u%04x"):format(c:byte())
  end) .. '"\n'
end

-- Only the decoder output and transpiled Lua source are reusable. Every
-- session gets independent WASI descriptors, linear memory, vars and stack.
local bytes, module, cache
local function session(opts)
  local meta = textutils.unserializeJSON(read(opts.root .. "/crab-meta.json"))
  if not (meta.args and meta.args[1] == "clojure") then
    assert(fs.exists("picat.lua"), "Non-Clojure session needs original picat.lua")
    return dofile("picat.lua").session(opts)
  end
  if bytes ~= opts.module then
    local decoded = wc.load(opts.module)
    bytes, module, cache = opts.module, decoded, {}
  end
  local output, input, pos = {}, "", 1
  local function stdin(n)
    if n == 0 then return "" end
    if pos > #input then
      input, pos = coroutine.yield(waiting), 1
    end
    local chunk = input:sub(pos, pos + n - 1)
    pos = pos + #chunk
    return chunk
  end
  local function write(s) output[#output + 1] = s end
  local host = wc.wasi.make({
    args = { "cljw", "-e", driver }, stdin = stdin, write = write, writeerr = write,
    fs = wc.hostfs(opts.root), root = opts.root,
  })
  local instance = wc.instantiate(module, { wasi_snapshot_preview1 = host },
    {mode = opts.mode, chunk_cache = cache})
  local guest = coroutine.create(function() instance:call("_start") end)

  -- A yield for a WasmCraft scheduler event must be forwarded to the
  -- worker. Only the next stdin request marks a response boundary.
  local function advance(line)
    assert(guest, "Clojure session closed. Reset it before retrying.")
    output = {}
    local ok, event = coroutine.resume(guest, line)
    while ok and event ~= waiting and coroutine.status(guest) ~= "dead" do
      ok, event = coroutine.resume(guest, coroutine.yield(event))
    end
    local result = table.concat(output)
    output, input = {}, ""
    if not ok or event ~= waiting then
      guest = nil
      local why = type(event) == "table" and event[wc.wasi.EXIT]
        and ("exit " .. tostring(event.code)) or tostring(event)
      error("Clojure session terminated (" .. why .. "). Reset required. " .. result, 0)
    end
    return result
  end
  advance(nil) -- run the interpreter to its first read before advertising ready

  -- Optional fast path for the exact library the client prepends to a plan.
  -- An edit or any unrelated script invalidates it. SQL is always recomputed.
  local prefix = fs.exists("vcs.clj") and (read("vcs.clj") .. "\n")
  local loaded = false
  local handle = {}
  function handle:run(body)
    local expr = prefix and body:sub(1, #prefix) == prefix and body:sub(#prefix + 1)
    local vcs = expr and (expr == '(doseq [s schema] (println "CVSQL" s))\n'
      or expr:match('^%(println "CVSQL" %(plan :%a+ [^\n]*%)%)\n$') ~= nil)
    if vcs and loaded then body = "(in-ns 'crab.vcs)\n" .. expr end
    loaded = false
    local result = advance(frame(body))
    if result:sub(-4) ~= "\nOK\n" then
      error(result:match('\nERROR ([^\n]*)\n$') or "Incomplete Clojure response", 0)
    end
    loaded = vcs
    return result:sub(1, -5)
  end
  function handle:close()
    -- No background process. Dropping the suspended coroutine releases the
    -- entire guest without running user code during cancel, reset or drain.
    guest, instance, input, output = nil, nil, nil, nil
  end
  return handle
end

return {session = session}
