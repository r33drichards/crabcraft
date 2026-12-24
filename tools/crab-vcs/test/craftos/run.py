"""Boot a new offline CraftOS-PC world. See test/craftos/README.md."""
import json
import os
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
ASSETS = Path(os.environ["ASSETS"]).resolve()


MODE = os.environ.get("CV_SUITE", "full")
if MODE not in ("smoke", "ship", "benchmark", "sessions", "full"):
    raise SystemExit("CV_SUITE must be smoke, ship, benchmark, sessions or full")
ENGINE = os.environ.get("CLJ_ENGINE", "wasi")
if ENGINE not in ("jvm", "wasi", "wasmcraft", "session"):
    raise SystemExit("CLJ_ENGINE must be jvm, wasi, wasmcraft or session")


if MODE == "sessions" and ENGINE != "session":
    raise SystemExit("CV_SUITE=sessions requires CLJ_ENGINE=session")
DIRECT = ENGINE in ("wasmcraft", "session")
GUEST = Path(os.environ.get("CLJW_WASM", ROOT / "runtime" / (
    "cljw-cc.wasm" if DIRECT else "cljw.wasm"))).resolve()


def prepare(state):
    nodes = [state / "computer" / str(i) for i in range(6)]
    (state / "config").mkdir()
    config = dict(abortTimeout=120000, computerSpaceLimit=12000000,
                  checkUpdates=False, http_enable=False, snooperEnabled=False)
    (state / "config/global.json").write_text(json.dumps(config))
    for dest in nodes:
        dest.mkdir(parents=True)
        shutil.copy(HERE / "startup.lua", dest)
        (dest / "clj-engine").write_text(ENGINE)
    if MODE in ("smoke", "sessions", "benchmark"):
        (nodes[2] / MODE).touch()
    if MODE in ("ship", "benchmark"):
        for dest in (nodes[2], nodes[3]):
            (dest / "ship-test").touch()
    shutil.copy(ASSETS / "gateway.lua", nodes[0] / "gateway")
    for name in ("worker.lua", "wasmcraft.lua", "sqlite.wasm"):
        shutil.copy(ASSETS / name, nodes[1] / name.removesuffix(".lua"))
    if DIRECT:
        for name in ("worker.lua", "wasmcraft.lua"):
            shutil.copy(ASSETS / name, nodes[4] / name.removesuffix(".lua"))
        shutil.copy(GUEST, nodes[4] / "cljw-cc.wasm")
        if ENGINE == "session":
            shutil.copy(ROOT / "runtime/clojure-session.lua", nodes[4] / "picatlib")
            if os.environ.get("CV_CACHE", "on") != "off":
                shutil.copy(ROOT / "src/crab/vcs.clj", nodes[4])
            shutil.copy(ROOT / "cc/clojure-session.yml", nodes[2])
        else:
            shutil.copy(ROOT / "cc/clojure.yml", nodes[2])
    for dest in (nodes[2], nodes[3], nodes[5]):
        for name in ("crb", "crblib"):
            shutil.copy(ASSETS / (name + ".lua"), dest / name)
        shutil.copy(ASSETS / "sqlite.json", dest)
        shutil.copy(ROOT / "src/crab/vcs.clj", dest)
        for script in (ROOT / "cc").glob("*.lua"):
            shutil.copy(script, dest)
    return nodes


def watch(state, nodes, processes):
    offsets = [0] * len(nodes)
    expected = {"PASS sharing", "PASS restored", "PASS deployment"}
    if ENGINE == "session":
        expected.add("Clojure job retained 42 only in agent-5")
    elif not DIRECT:
        expected.add("Clojure entry output 42 CV_AGENT_DONE")
    deadline = time.monotonic() + (3600 if DIRECT else 300)
    with (state / "result.log").open("w") as result:
        while time.monotonic() < deadline:
            for proc, log in processes:
                if proc.poll() is not None:
                    raise RuntimeError(f"Early exit. See {log}")
            for i, dest in enumerate(nodes):
                trace = dest / "trace"
                if not trace.exists():
                    continue
                data = trace.read_text(errors="replace")
                for line in data[offsets[i]:].splitlines(keepends=True):
                    if not line.endswith("\n"):
                        break
                    offsets[i] += len(line)
                    print(line, end="", flush=True)
                    result.write(line)
                    if "FAIL" in line:
                        raise SystemExit(1)
                    if MODE == "smoke" and "PASS command" in line:
                        return
                    if MODE in ("sessions", "benchmark", "ship") and f"PASS {MODE}" in line:
                        return
                    expected = {test for test in expected if test not in line}
            if MODE == "full" and not expected:
                return
            time.sleep(0.1)
    raise SystemExit("Timed out waiting for CraftOS-PC tests")


def main():
    state = Path(tempfile.mkdtemp(prefix="rednet-", dir=os.environ.get("RUNS"))).resolve()
    print("State:", state, flush=True)
    nodes = prepare(state)
    processes = []
    services = []
    if ENGINE == "jvm":
        services.append((["java", "-cp", os.environ["CLJ_CP"] + os.pathsep + "src",
                          "clojure.main", str(HERE / "relay.clj"), str(nodes[4])], "clj.log"))
    elif ENGINE == "wasi":
        services.append((["node", "--no-warnings", str(HERE / "wasi-worker.mjs"),
                          str(GUEST), str(nodes[4])], "clj.log"))
    craft = [os.environ["CRAFTOS"], "--headless", "-d", str(state), "-i", "0"]
    services.append((craft, "craftos.log"))
    try:
        for command, filename in services:
            log = state / filename
            with log.open("wb") as stream:
                proc = subprocess.Popen(command, cwd=ROOT, stdout=stream,
                                        stderr=subprocess.STDOUT,
                                        env=dict(os.environ, SDL_AUDIODRIVER="dummy"))
                processes.append((proc, log))
        watch(state, nodes, processes)
    finally:
        for proc, _ in processes:
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()


if __name__ == "__main__":
    main()
