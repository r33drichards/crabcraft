"""Compare completed CV_SUITE=benchmark logs using the sender's clock."""
import argparse
import re
import sqlite3
from pathlib import Path
from statistics import median


def check_world(state):
    """Read a stopped test world's actual SQLite snapshots and target files."""
    root = state / "computer"
    db = root / "1/slot1/crab.db"
    conn = sqlite3.connect(db.resolve().as_uri() + "?mode=ro&immutable=1", uri=True)
    try:
        if conn.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
            raise ValueError(f"SQLite integrity failure in {state}")
        revs = conn.execute("SELECT id, project, branch, parent FROM cv_rev ORDER BY id")
        if revs.fetchall() != [(n, "mining", "main", n - 1 or None) for n in range(1, 6)]:
            raise ValueError(f"Unexpected revision chain in {state}")
        files = conn.execute(
            "SELECT rev, path, body FROM cv_file JOIN cv_blob ON blob = cv_blob.id ORDER BY rev, path"
        ).fetchall()
    finally:
        conn.close()
    app = (root / "2/app.lua").read_bytes()
    expected = [(n + 1, path, body) for n in range(1, 5)
                for path, body in [("app.lua", app), ("version.txt", f"v{n}".encode())]]
    if [(rev, name, body.encode()) for rev, name, body in files] != expected:
        raise ValueError(f"Saved files differ from the input in {state}")
    for rev, name, body in expected:
        target = root / "3/cv-releases" / str(rev - 1) / name
        if target.read_bytes() != body:
            raise ValueError(f"Incorrect checkout in {target}")
    print(f"{state.name} passed SQLite integrity, revision and checkout checks")
    return expected


def measurements(path, kind):
    if path.is_dir():
        path = path / "result.log"
    text = path.read_text()
    if f"deployed 'clojure' ({kind})" not in text or "#2 PASS benchmark" not in text:
        raise ValueError(f"{path} is not a completed {kind} benchmark")
    probes = re.findall(r"#2 App on #3 answered (v\d+)", text)
    if probes != ["v1", "v2", "v3", "v4"]:
        raise ValueError(f"{path} is missing live application checks")
    entries = re.findall(r"#2 BENCH (\w+) ([\d.]+)", text)
    if [key for key, _ in entries] != ["install", "init", "ship", "ship", "ship", "commit", "deploy"]:
        raise ValueError(f"Unexpected benchmark sequence in {path}")
    times = [float(v) for _, v in entries]
    if min(times) <= 0:
        raise ValueError(f"Timer resolution is insufficient in {path}")

    def stamp(pattern):
        return float(re.search(r"^([\d.]+) #2 " + pattern, text, re.M)[1])

    start = stamp(r"/crb deploy clojure")
    ready = stamp(r"clojure running on worker 4")
    shipped = stamp(r"App on #3 answered v1")
    print(f"{path.name} ship times in seconds", times[2:5])
    return {
        "Registered to ready": ready - start,
        "Install": times[0],
        "Init": times[1],
        "Ship (median of 3)": median(times[2:5]),
        "Commit (1)": times[5],
        "Deploy (1)": times[6],
        "Registered to v1 reply": shipped - start,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", type=Path)
    parser.add_argument("session", type=Path)
    args = parser.parse_args()
    if args.command.is_dir() and args.session.is_dir():
        if check_world(args.command) != check_world(args.session):
            raise ValueError("Benchmark inputs differ between worlds")
    before = measurements(args.command, "command")
    after = measurements(args.session, "session")
    print(f"{'Step':23} {'Command':>9} {'Session':>9} {'Speedup':>9} {'Time saved':>12}")
    for step, a in before.items():
        b = after[step]
        print(f"{step:23} {a:8.2f}s {b:8.2f}s {a/b:8.2f}x {1-b/a:12.1%}")


if __name__ == "__main__":
    main()
