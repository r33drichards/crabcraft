-- Client startup, appended after the simulator has installed only the
-- compiler package, runtime libraries and example sources.
local function now() return os.epoch("utc") end

local function run()
  if bench.watchdog > 0 then config.set("abortTimeout", bench.watchdog) end
  local path = "/rom/bend-bridge/" .. bench.image
  if bench.disk then
    -- CraftOS-PC emulates a writable floppy using host storage. Its capacity
    -- does not impose CC:Tweaked's server-specific floppy size limit.
    assert(periphemu.create("left", "drive", 42))
    assert(disk.getID("left") == 42 and disk.getMountPath("left") == "disk")
    fs.copy(path, "/disk/" .. bench.image)
    path = "/disk/" .. bench.image
    assert(fs.getDrive(path) == "disk")
  elseif bench.image == "compiler.deflate" then
    fs.copy(path, bench.image)
    path = bench.image
  end
  sleep(2)
  local lib = require("crblib")
  local C = lib.client.connect("gw", {attempts=8})
  local bend = require("bend")
  local function waitFree()
    for i=1,30 do
      local listing = C:list()
      local workers = listing.workers
      if listing.ok and #listing.workloads == 0 and #workers == 2
        and workers[1].free == 1 and workers[2].free == 1 then return end
      sleep(0.25)
    end
    error("missing free workers")
  end
  waitFree()
  emit("Loading compiler")
  local start = now()
  local compiler = bend.load(path:match("^/rom/") and path or nil)
  local result = {host=_HOST, loadMs=now()-start, compilerBytes=compiler.bytes,
    compilerPath=path, compilerDiskBytes=fs.getSize(path), diskId=bench.disk and disk.getID("left") or nil,
    compilerMemoryBytes=compiler.memoryBytes, abortTimeoutMs=config.get("abortTimeout"), programs={}}
  emit("Loaded", result.loadMs, result.compilerMemoryBytes)
  assert(compiler.path == path and compiler.diskBytes == result.compilerDiskBytes,
    "unexpected compiler location")
  -- Logical file bytes on the client, including sources and dependencies.
  -- Simulator startup/output, external media and filesystem overhead excluded.
  result.clientFileBytes = fs.getDrive(path) == "hdd" and compiler.diskBytes or 0
  for _,file in ipairs(bench.files) do
    result.clientFileBytes = result.clientFileBytes + fs.getSize(file)
  end
  for index,name in ipairs(bench.programs) do
    local h = assert(fs.open(name .. ".bend", "rb"))
    local source = h.readAll()
    h.close()
    emit("Compiling", name, #source)
    sleep(0)
    start = now()
    local artifact = bend.compile(source, {name=name, entry="kernel"})
    local program = {name=name, compileMs=now()-start, sourceBytes=#source,
      wasmBytes=#artifact.wasm, runs={}}
    assert(artifact.wasm:sub(1,4) == "\0asm")
    emit("Compiled", name, program.compileMs, program.wasmBytes)
    start = now()
    if name == "traversal" then
      assert(bend.run(artifact, "process", {x={1,2,3,4}}) == 42)
    else
      assert(bend.run(artifact, "run", {x=5}) == (name == "fork" and 96 or 22))
    end
    program.localRunMs = now() - start
    program.filename = require("bendnet").filename(artifact.wasm)
    local n, x = bench.sizes[index], {}
    for i=1,n do x[i] = name == "fork" and (11 + (i-1 + math.floor((i-1)/14)) % 2) or i end
    local inputs = {x=x}
    program.inputs = n
    for workers=1,2 do
      waitFree()
      emit("Deploying", name, workers)
      start = now()
      local pool, transfer = bend.deploy(artifact, "gw", {maxWorkers=workers})
      local row = {deployMs=now()-start, placements={}, warmupMs={}, samplesMs={}, transfer=transfer}
      -- Publishing reaches both workers. Only placement width changes.
      assert(transfer.workers == 2 and transfer.installed == (workers == 1 and 2 or 0)
        and transfer.reused == (workers == 2 and 2 or 0), "unexpected rednet transfer")
      local listing = C:list()
      assert(listing.ok and #listing.workloads == workers, "wrong number of replicas")
      for _,w in ipairs(listing.workloads) do
        assert(w.state == "running" and w.worker and w.url == "file:"..program.filename,
          "expected the in-game compiler output on each worker")
        row.placements[w.name] = w.worker
      end
      for i=1,bench.warmups + bench.trials do
        start = now()
        local values = pool.process(inputs)
        local elapsed = now()-start
        local times = i <= bench.warmups and row.warmupMs or row.samplesMs
        times[#times+1] = elapsed
        local stats = pool.stats()
        assert(stats.workers == workers and stats.waves == 1 and stats.requests == workers)
        if name == "traversal" then
          assert(values == 3*n*(n+3)/2, "bad sum")
        else
          assert(#values == n, "wrong response length")
          for j=1,n do
            local expected = name == "fork" and (3 * 2^x[j]) or (3*x[j]+7)
            assert(values[j] == expected, "wrong output at " .. j)
          end
        end
      end
      program.runs[workers] = row
      pool.remove()
    end
    result.programs[index] = program
    emit("Verified", name)
  end
  assert(C:request({type="ping", benchmark=true}).ok)
  emit("RESULT " .. lib.json.encode(result))
end

local ok, err = pcall(run)
if not ok then emit("Client failed", err) end
done()
