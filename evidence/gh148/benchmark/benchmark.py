"""Compare local SQL engines with synthetic data. Python 3.10 or later, no extra packages."""

import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import platform
import select
import signal
import statistics
import subprocess
import tempfile
import time


def ms(start):
    return round((time.perf_counter() - start) * 1000, 3)


def measure(fn, repeats=1):
    times = []
    for _ in range(repeats):
        start = time.perf_counter()
        fn()
        times.append(ms(start))
    return {"ms": times, "median": statistics.median(times), "max": max(times)}


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def size(path):
    files = [path] if path.is_file() else [p for p in path.rglob("*") if p.is_file()]
    return {"bytes": sum(p.stat().st_size for p in files),
            "allocated": sum(p.stat().st_blocks * 512 for p in files)}


class Database:
    def __init__(self, root, duckdb, pg):
        self.root = root
        self.duckdb = duckdb
        self.pg = pg
        self.data = root / ("cluster" if pg else "events.duckdb")
        self.server = None
        self.env = {
            "HOME": str(root), "TMPDIR": str(root), "PATH": "/usr/bin:/bin",
            "LC_ALL": "C", "DUCKDB_AGENT_MODE": "0", "TZ": "UTC",
        }

    def command(self, readonly=False):
        if self.pg:
            return [self.pg / "psql", "-XqAt", "-w", "-v", "ON_ERROR_STOP=1",
                    "-h", self.root, "-p", "54321", "-U", "bench", "-d", "postgres"]
        flags = ["-readonly"] if readonly else []
        return [self.duckdb, "-no-agent", "-init", "/dev/null", "-bail", "-batch",
                "-list", "-noheader", *flags, self.data]

    def start_client(self, readonly=False):
        return subprocess.Popen(self.command(readonly), cwd=self.root, env=self.env,
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE)

    def once(self, sql, readonly=False, expect_error=None):
        preamble = "" if self.pg else "SET threads=1;\n"
        result = subprocess.run(self.command(readonly), cwd=self.root, env=self.env,
                                input=preamble + sql + "\n", text=True,
                                capture_output=True, timeout=45)
        if expect_error:
            check(result.returncode and expect_error in result.stderr.lower(),
                  f"Expected {expect_error}")
            return expect_error
        check(result.returncode == 0, result.stderr.replace(str(self.root), "<tmp>"))
        return result.stdout.strip()

    @contextmanager
    def client(self, readonly=False):
        process = self.start_client(readonly)
        try:
            client = Client(process)
            if not self.pg:
                client.query("SET threads=1;")
            yield client
        finally:
            if process.poll() is None:
                process.stdin.close()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
            process.stdout.close()
            process.stderr.close()

    def init(self):
        result = subprocess.run([self.pg / "initdb", "-D", self.data, "-U", "bench",
                                 "-A", "trust", "--locale=C", "--encoding=UTF8",
                                 "--no-instructions"], cwd=self.root, env=self.env,
                                capture_output=True, text=True, timeout=120)
        check(result.returncode == 0, result.stderr.replace(str(self.root), "<tmp>"))

    def start(self):
        check(self.server is None, "Already running")
        options = ["-D", self.data, "-h", "", "-k", self.root, "-p", "54321",
                   "-c", "unix_socket_permissions=0700", "-c", "shared_buffers=16MB",
                   "-c", "max_connections=8", "-c", "max_parallel_workers=0",
                   "-c", "max_parallel_workers_per_gather=0", "-c", "jit=off",
                   "-c", "fsync=on", "-c", "synchronous_commit=on"]
        with (self.root / "server.log").open("ab") as log:
            self.server = subprocess.Popen([self.pg / "postgres", *options], cwd=self.root,
                                           env=self.env, stdin=subprocess.DEVNULL,
                                           stdout=log, stderr=log, start_new_session=True)
        deadline = time.monotonic() + 45
        socket = self.root / ".s.PGSQL.54321"
        while time.monotonic() < deadline:
            if self.server.poll() is not None:
                log = (self.root / "server.log").read_text()
                raise RuntimeError(log[-1000:].replace(str(self.root), "<tmp>"))
            if socket.is_socket():
                probe = subprocess.run(self.command(), cwd=self.root, env=self.env, text=True,
                                       input="SELECT 1;\n", capture_output=True, timeout=10)
                if probe.returncode == 0:
                    check(probe.stdout.strip() == "1", "Wrong startup result")
                    check(self.once("SHOW listen_addresses;") == "", "TCP is enabled")
                    check(self.once("SHOW data_directory;") == str(self.data), "Wrong cluster")
                    return
            time.sleep(0.025)
        raise TimeoutError("Private PostgreSQL did not start")

    def stop(self, crash=False):
        process = self.server
        if process is None:
            return
        if process.poll() is None:
            process.send_signal(signal.SIGQUIT if crash else signal.SIGINT)
            try:
                process.wait(timeout=45)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait()
                raise
        self.server = None
        check(crash or process.returncode == 0, "Private PostgreSQL did not stop cleanly")


class Client:
    def __init__(self, process):
        self.process = process
        self.buffer = b""

    def send(self, sql):
        self.process.stdin.write((sql + "\nSELECT 'bench_done';\n").encode())
        self.process.stdin.flush()

    def receive(self):
        deadline = time.monotonic() + 45
        marker = b"bench_done\n"
        while marker not in self.buffer:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([self.process.stdout], [], [], remaining)[0]:
                raise TimeoutError("The SQL client did not respond")
            chunk = os.read(self.process.stdout.fileno(), 65536)
            check(chunk, "The SQL client exited before the end marker")
            self.buffer += chunk
        result, self.buffer = self.buffer.split(marker, 1)
        return result.decode().strip()

    def query(self, sql):
        self.send(sql)
        return self.receive()


def seed(client, rows):
    client.query("""
        CREATE TABLE tickets (
            id INTEGER PRIMARY KEY, repo INTEGER NOT NULL, status VARCHAR NOT NULL,
            due INTEGER NOT NULL, revision INTEGER NOT NULL, note VARCHAR NOT NULL
        );
        CREATE INDEX ticket_queue ON tickets(status, due, id);
        CREATE TABLE attempts (
            id INTEGER PRIMARY KEY, run_id INTEGER NOT NULL, step INTEGER NOT NULL,
            day INTEGER NOT NULL, worker INTEGER NOT NULL, status VARCHAR NOT NULL,
            wait_ms INTEGER NOT NULL CHECK (wait_ms >= 0),
            elapsed_ms INTEGER CHECK (elapsed_ms >= 0)
        );
        CREATE INDEX by_run ON attempts(run_id, step);
        INSERT INTO tickets SELECT i, i % 12,
            CASE WHEN i % 5 = 0 THEN 'queued' ELSE 'done' END,
            i % 31, 0, repeat('x', 80)
        FROM generate_series(1, 500) AS s(i);
    """)
    client.query(f"""
        INSERT INTO attempts
        SELECT i, floor((i - 1) / 20.0) + 1, (i - 1) % 20 + 1,
            i % 28, i % 4, CASE WHEN i % 19 = 0 THEN 'failed' ELSE 'done' END,
            (i * 503) % 60000, (i * 97) % 600000
        FROM generate_series(1, {rows}) AS s(i);
        ANALYZE;
    """)


QUEUE = "SELECT id, repo, due FROM tickets WHERE status='queued' ORDER BY due, id LIMIT 20;"
HISTORY = "SELECT step, status, elapsed_ms FROM attempts WHERE run_id=101 ORDER BY step;"
REPORT = """
    SELECT step, count(*), sum(wait_ms), sum(elapsed_ms), max(elapsed_ms),
        sum(CASE WHEN status = 'failed' THEN 1 ELSE 0 END)
    FROM attempts WHERE day BETWEEN 7 AND 27 GROUP BY step ORDER BY step;
"""


def sql_work(client, rows, repeats):
    result = {}
    result["seed"] = measure(lambda: seed(client, rows))
    outputs = {}
    for name, sql in [("queue", QUEUE), ("history", HISTORY), ("report", REPORT)]:
        outputs[name] = client.query(sql)
        result[name] = measure(lambda: check(client.query(sql) == outputs[name], name), repeats)
    check(len(outputs["queue"].splitlines()) == 20, "Wrong queue length")
    check(len(outputs["history"].splitlines()) == 20, "Wrong history length")
    check(len(outputs["report"].splitlines()) == 20, "Wrong report length")
    result["update"] = measure(lambda: client.query(
        "BEGIN; UPDATE tickets SET revision=revision+1 WHERE id=2; COMMIT;"), repeats)
    check(client.query("SELECT revision FROM tickets WHERE id=2;") == str(repeats), "Lost update")
    ids = iter(range(1300000, 1300000 + repeats))
    result["insert"] = measure(lambda: client.query(
        f"BEGIN; INSERT INTO attempts VALUES ({next(ids)}, 1, 1, 29, 1, 'done', 12, 100); COMMIT;"),
        repeats)
    result["upsert"] = measure(lambda: client.query(
        "BEGIN; INSERT INTO attempts VALUES (1000001, 1, 1, 29, 1, 'done', 12, 100) "
        "ON CONFLICT(id) DO UPDATE SET elapsed_ms=attempts.elapsed_ms + 1; COMMIT;"), repeats)
    check(client.query("SELECT elapsed_ms FROM attempts WHERE id=1000001;") == str(99 + repeats),
          "Lost event update")
    batch = """
        BEGIN;
        INSERT INTO attempts SELECT 1100000 + i, 1, 1, 29, 1, 'done', 12, 100
        FROM generate_series(1, 1000) AS s(i) ON CONFLICT(id) DO NOTHING;
        COMMIT;
    """
    result["batch_1000"] = measure(lambda: client.query(batch))
    client.query(batch)
    check(client.query("SELECT count(*) FROM attempts;") == str(rows + 1001 + repeats),
          "Duplicate events")
    client.query("BEGIN; UPDATE tickets SET revision=999 WHERE id=2; ROLLBACK;")
    check(client.query("SELECT revision FROM tickets WHERE id=2;") == str(repeats), "Rollback")
    client.query("INSERT INTO attempts VALUES (1200000, 1, 12, 29, 1, 'working', 0, NULL);")
    check(client.query("SELECT count(*), count(elapsed_ms) FROM attempts WHERE id=1200000;")
          == "1|0", "An open step has no duration")
    return result, outputs


def concurrency(db, first):
    claim = "UPDATE tickets SET status='working' WHERE id=5 AND status='queued' RETURNING id;"
    first.query("BEGIN;")
    check(first.query(claim) == "5", "First claim")
    if db.pg:
        with db.client() as second:
            check(second.query("SELECT status FROM tickets WHERE id=5;") == "queued",
                  "Read uncommitted state")
            second.send(claim)
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                if first.query("SELECT count(*) FROM pg_stat_activity WHERE wait_event_type='Lock';") == "1":
                    break
                time.sleep(0.02)
            else:
                raise TimeoutError("Second writer never waited on the row lock")
            first.query("COMMIT;")
            check(second.receive() == "", "Both clients claimed the ticket")
        return {"reader": "previous committed state", "writer": "waited, then claimed zero rows"}
    reader = db.once("SELECT status FROM tickets WHERE id=5;", readonly=True, expect_error="lock")
    writer = db.once(claim, expect_error="lock")
    first.query("COMMIT;")
    check(first.query(claim) == "", "Claimed twice")
    return {"reader": reader, "writer": writer}


def recovery(db):
    with db.client() as client:
        client.query("BEGIN; UPDATE tickets SET revision=42 WHERE id=3; COMMIT;")
        client.query("BEGIN; UPDATE tickets SET revision=43 WHERE id=3;")
        start = time.perf_counter()
        if db.pg:
            db.stop(crash=True)
            db.start()
        else:
            client.process.kill()
            client.process.wait(timeout=10)
            check(Path(str(db.data) + ".wal").is_file(), "No WAL to replay")
        value = db.once("SELECT revision FROM tickets WHERE id=3;")
        check(value == "42", "Lost the committed change or kept the open transaction")
        return {"ms": ms(start), "committed": 42, "open": 43, "recovered": int(value)}


def run(db, rows, repeats):
    result = {"load_before": list(os.getloadavg())}
    try:
        if db.pg:
            result["init"] = measure(db.init)
            result["first_server_start"] = measure(db.start)
            result["empty_disk"] = size(db.data)
        result["first_client"] = measure(lambda: check(db.once("SELECT 1;") == "1", "Startup"))
        result["version"] = db.once("SELECT version();")
        result["reopen_client"] = measure(lambda: db.once("SELECT 1;"), repeats)
        with db.client() as client:
            result["work"], outputs = sql_work(client, rows, repeats)
            result["concurrent"] = concurrency(db, client)
            client.query("CHECKPOINT;")
        db.once("INSERT INTO attempts VALUES (1400000, 1, 12, 29, 1, 'done', -1, 0);",
                expect_error="check constraint")
        check(db.once("SELECT count(*) FROM attempts WHERE id=1400000;") == "0",
              "Accepted a negative duration")
        result["negative_wait"] = "rejected"
        with db.client(readonly=True) as first, db.client(readonly=True) as second:
            start = time.perf_counter()
            first.send(REPORT)
            second.send(REPORT)
            check(first.receive() == outputs["report"] == second.receive(), "Readers disagree")
        result["two_readers"] = {"ms": ms(start), "result": "same report"}
        result["loaded_client"] = measure(lambda: check(
            db.once(REPORT, readonly=True) == outputs["report"], "Loaded report"), repeats)
        if db.pg:
            db.stop()
            starts = []
            for _ in range(3):
                start = time.perf_counter()
                db.start()
                starts.append(ms(start))
                db.stop()
            result["restart_server"] = {"ms": starts, "median": statistics.median(starts)}
        result["disk_after_checkpoint"] = size(db.data)
        if db.pg:
            db.start()
        result["recovery"] = recovery(db)
        result["load_after"] = list(os.getloadavg())
        return result, outputs
    finally:
        db.stop()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--duckdb", type=Path, required=True)
    parser.add_argument("--pg-bin", type=Path, required=True)
    parser.add_argument("--rows", type=int, default=50000)
    parser.add_argument("--repeats", type=int, default=11)
    args = parser.parse_args()
    check(5000 <= args.rows <= 500000 and 1 <= args.repeats <= 100, "Out of range")
    duckdb = args.duckdb.resolve(strict=True)
    pg = args.pg_bin.resolve(strict=True)
    result = {"system": platform.system(), "machine": platform.machine(),
              "cpu_count": os.cpu_count(), "rows": args.rows, "repeats": args.repeats,
              "utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="koba-bench-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        for name in ("pg", "duck"):
            (root / name).mkdir(mode=0o700)
        result["postgres"], pg_output = run(Database(root / "pg", None, pg), args.rows, args.repeats)
        result["duckdb"], duck_output = run(Database(root / "duck", duckdb, None), args.rows, args.repeats)
        check(pg_output == duck_output, "The engines disagree on the synthetic data")
    result["same_results"] = True
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
