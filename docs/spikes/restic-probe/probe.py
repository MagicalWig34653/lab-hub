#!/usr/bin/env python3
"""Card 79785115: trial of restic for LAB hub backups with invented data only.

No Docker: a throwaway PostgreSQL 17, sshd (SFTP) and rclone (S3, SFTP with password) on 127.0.0.1, everything in WORK.
Needs restic, rclone and postgresql@17 from Homebrew. Run from the repository root:
    WORK=~/.cache/lh-restic-probe nice python3 -I docs/spikes/restic-probe/probe.py [section ...]
Sections (default: all, in this order): growth restore retention faults secrets. Results go to WORK/results.json.
`growth` pauses after BUDGET seconds (default 420) and continues with the next call; keep KEEP=1 until it is done.
`restore`, `faults` and `secrets` need the repository and the database that `growth` leaves behind.
"""
import getpass, hashlib, json, os, pickle, random, re, shutil, signal, socket, subprocess as sp, sys, threading, time
from datetime import datetime, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
WORK = Path(os.environ["WORK"]).expanduser().resolve()
PGBIN = Path("/opt/homebrew/opt/postgresql@17/bin")
PG_PORT, SSH_PORT, S3_PORT, PASSWORD_PORT = 13986, 13987, 13988, 13989
PG, PG2 = "main", "empty"  # two separate database servers
FILES_MB, ROWS, RUNS = 200, 150_000, 30
MB = 1024 * 1024
RESULTS = WORK / "results.json"
results = json.loads(RESULTS.read_text()) if RESULTS.exists() else {}
ENV = dict(os.environ, RESTIC_PASSWORD="invented-probe-password", RESTIC_CACHE_DIR=str(WORK / "cache"),
           RESTIC_PROGRESS_FPS="0")


def save(key, value):
    results[key] = value
    RESULTS.write_text(json.dumps(results, indent=1))
    print(key, json.dumps(value), flush=True)


def run(cmd, env=None, check=True, **kw):
    r = sp.run([str(c) for c in cmd], env=env or ENV, capture_output=True, text=True, **kw)
    if check and r.returncode:
        raise RuntimeError(f"{cmd}\n{r.stdout[-2000:]}\n{r.stderr[-2000:]}")
    return r


def timed(cmd, env=None, check=True, **kw):
    """Seconds, peak RSS in MB (macOS /usr/bin/time -l) and the completed process."""
    t = time.time()
    r = run(["/usr/bin/time", "-l", *cmd], env=env, check=check, **kw)
    rss = re.search(r"(\d+)\s+maximum resident set size", r.stderr)
    return round(time.time() - t, 1), round(int(rss.group(1)) / MB) if rss else None, r


def du(path):
    return sum(f.stat().st_size for f in Path(path).rglob("*") if f.is_file())


def mb(n):
    return round(n / MB, 1)


# ---- PostgreSQL with invented data ---------------------------------------
def pg_port(name):
    return PG_PORT if name == PG else PG_PORT - 1


def pg(name, tool):
    return [str(PGBIN / tool), "-h", "127.0.0.1", "-p", str(pg_port(name)), "-U", "postgres"]


def psql(server, db, sql=None, stdin=None):
    cmd = pg(server, "psql") + ["-X", "-q", "-A", "-t", "-v", "ON_ERROR_STOP=1", "-d", db]
    r = sp.run(cmd, input=stdin if stdin is not None else sql, capture_output=True, text=True)
    if r.returncode:
        raise RuntimeError(r.stderr[-2000:])
    return r.stdout.strip()


def stop_pg(name):
    if (WORK / "pg" / name).exists():
        run([PGBIN / "pg_ctl", "-D", WORK / "pg" / name, "-m", "immediate", "stop"], check=False)


def start_pg(name):
    data = WORK / "pg" / name
    stop_pg(name)
    shutil.rmtree(data, ignore_errors=True)
    run([PGBIN / "initdb", "-D", data, "-U", "postgres", "--auth=trust", "-E", "UTF8", "--locale=C"])
    # stdout must not be a pipe: the server would keep it open
    sp.run([PGBIN / "pg_ctl", "-D", data, "-l", WORK / f"pg-{name}.log", "-w", "-o",
            f"-p {pg_port(name)} -c listen_addresses=127.0.0.1 -c unix_socket_directories=''", "start"],
           check=True, stdout=sp.DEVNULL, env=dict(os.environ, LC_ALL="C"))


WORDS = ("invoice delivery order amount net gross tax due customer supplier contract offer reminder receipt account "
         "payment discount article quantity unit price total period service maintenance rental insurance project").split()


def sentence(rng, n):
    return " ".join(rng.choice(WORDS) + (str(rng.randrange(1000)) if rng.random() < .15 else "") for _ in range(n))


TENANT = "00000000-0000-0000-0000-000000000001"


class Data:
    """The same documents twice: database `withfiles` (OBJECT_STORE=db) and `rows` + a directory (volume)."""

    def __init__(self):
        self.rng = random.Random(1)
        self.files = WORK / "files"
        self.next_row = 0

    def create(self):
        for db in ("withfiles", "rows"):
            psql(PG, "postgres", f"CREATE DATABASE {db}")
            psql(PG, db, "CREATE TABLE entries (id bigint PRIMARY KEY, created timestamptz DEFAULT now(), title text, body text, cents bigint);"
                 "CREATE TABLE object_chunks (tenant_id uuid NOT NULL, sha256 text NOT NULL, seq integer NOT NULL, data bytea NOT NULL,"
                 " created_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY (tenant_id, sha256, seq));")
        self.add(ROWS, FILES_MB * MB)

    def add(self, rows, bytes_):
        text = "".join(f"{i}\t{sentence(self.rng, 4)}\t{sentence(self.rng, 25)}\t{self.rng.randrange(10**7)}\n"
                       for i in range(self.next_row, self.next_row + rows))
        self.next_row += rows
        for db in ("withfiles", "rows"):
            psql(PG, db, stdin="COPY entries (id, title, body, cents) FROM stdin;\n" + text + "\\.\n")
        chunks, done = [], 0
        while done < bytes_:
            # Scans and PDFs are already compressed, so random bytes are the honest worst case.
            blob = os.urandom(min(self.rng.randrange(100_000, 3_000_000), max(bytes_ - done, 100_000)))
            done += len(blob)
            h = hashlib.sha256(blob).hexdigest()
            p = self.files / TENANT / h[:2] / h
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(blob)
            chunks += [f"{TENANT}\t{h}\t{i}\t\\\\x{blob[i * MB:(i + 1) * MB].hex()}\n" for i in range((len(blob) + MB - 1) // MB)]
            if len(chunks) > 40 or done >= bytes_:
                psql(PG, "withfiles", stdin="COPY object_chunks (tenant_id, sha256, seq, data) FROM stdin;\n" + "".join(chunks) + "\\.\n")
                chunks = []

    def day(self):
        self.add(300, 2 * MB)
        for db in ("withfiles", "rows"):
            psql(PG, db, f"UPDATE entries SET cents = cents + 1, title = title || ' paid' WHERE id % 750 = {self.next_row % 750}")

    def fingerprint(self, server, db):
        return psql(server, db, "SELECT (SELECT count(*) || ' ' || sum(hashtext(e::text)::bigint) FROM entries e) || ' ' ||"
                    " (SELECT count(*) || ' ' || coalesce(sum(hashtext(sha256 || seq || md5(data))::bigint), 0) FROM object_chunks)")


def dump(db, out, z0=True):
    out.parent.mkdir(parents=True, exist_ok=True)
    t = time.time()
    with open(out, "wb") as f:
        sp.run(pg(PG, "pg_dump") + ["-Fc", "--no-owner", *(["-Z0"] if z0 else []), "-d", db], stdout=f, check=True)
    return round(time.time() - t, 1)


def sha(path):
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def layout(directory):
    """The layout deploy/restore.sh expects: db.dump, objects/, manifest.sha256, manifest.hash."""
    names = ["db.dump"] + sorted(str(p.relative_to(directory)) for p in (directory / "objects").rglob("*") if p.is_file())
    (directory / "manifest.sha256").write_text("".join(f"{sha(directory / n)}  {n}\n" for n in names))
    (directory / "manifest.hash").write_text(sha(directory / "manifest.sha256") + "\n")


def restic(repo, *args, **kw):
    return run(["restic", "-r", repo, *args], **kw)


def backup(repo, source, *extra, env=None):
    seconds, rss, r = timed(["restic", "-r", repo, "backup", "--json", "--host", "lab-hub", "--tag", "install-a", *extra, "."],
                            env=env, cwd=source)
    summary = [json.loads(l) for l in r.stdout.splitlines() if '"summary"' in l][-1]
    return dict(seconds=seconds, peak_rss_mb=rss, added_mb=mb(summary["data_added_packed"]), snapshot=summary["snapshot_id"][:8])


def growth():
    """Resumable: stops after BUDGET seconds and continues with the next call (run with KEEP=1 until it is done)."""
    started, state = time.time(), WORK / "state.pkl"
    if state.exists():
        first, data, today = pickle.loads(state.read_bytes())
    else:
        start_pg(PG)
        data, first, today = Data(), 1, {"db": 0, "volume": 0}
        data.create()
    src = {m: WORK / "server" / m for m in ("db", "volume", "default")}  # the one backup that stays on the server
    repo = {m: WORK / "repo" / m for m in src}
    for r in repo.values():
        if not (r / "config").exists():
            restic(r, "init")
    for i in range(first, RUNS + 1):
        if time.time() - started > float(os.environ.get("BUDGET", 420)):
            print(f"paused before backup {i}", flush=True)
            return
        if i > 1:
            data.day()
        row = {}
        # db: everything in the dump, without compression of its own
        row["db_dump_seconds"] = dump("withfiles", src["db"] / "db.dump")
        row["db_local_mb"] = mb(du(src["db"]))
        row["db"] = backup(repo["db"], src["db"])
        # volume: dump of the rows plus a copy of the files
        dump("rows", src["volume"] / "db.dump")
        shutil.copytree(data.files, src["volume"] / "objects", dirs_exist_ok=True)
        row["volume_local_mb"] = mb(du(src["volume"]))
        row["volume"] = backup(repo["volume"], src["volume"])
        # what one copy costs today: pg_dump with its default compression, files copied as they are
        today_dump = WORK / "today" / "db.dump"
        row["today_dump_seconds"] = dump("withfiles", today_dump, z0=False)
        today["db"] += today_dump.stat().st_size
        row["today_db_copy_mb"] = mb(today_dump.stat().st_size)
        rows_dump = WORK / "today" / "rows.dump"
        dump("rows", rows_dump, z0=False)
        row["today_volume_copy_mb"] = mb(rows_dump.stat().st_size + du(data.files))
        today["volume"] += rows_dump.stat().st_size + du(data.files)
        if i <= 10:  # control: restic over the compressed dump
            src["default"].mkdir(parents=True, exist_ok=True)
            shutil.copy(today_dump, src["default"] / "db.dump")
            row["default"] = backup(repo["default"], src["default"])
        if i in (1, 10, RUNS):
            row["repo_db_mb"] = mb(du(repo["db"]))
            row["repo_volume_mb"] = mb(du(repo["volume"]))
            if i <= 10:
                row["repo_default_dump_mb"] = mb(du(repo["default"]))
            row["today_db_total_mb"] = mb(today["db"])
            row["today_volume_total_mb"] = mb(today["volume"])
        save(f"growth_{i:02}", row)
        state.write_bytes(pickle.dumps((i + 1, data, today)))
    for level in ("off", "max"):
        r = WORK / "repo" / level
        shutil.rmtree(r, ignore_errors=True)
        restic(r, "init")
        save(f"compression_{level}", backup(r, src["db"], "--compression", level))
        shutil.rmtree(r)
    save("cache_mb", mb(du(WORK / "cache")))
    for m in ("db", "volume"):
        s, rss, _ = timed(["restic", "-r", repo[m], "check", "--read-data"])
        save(f"check_read_data_{m}", dict(seconds=s, peak_rss_mb=rss))
    # Thinning out: remove 25 of 30 snapshots on a copy, watch the space the prune needs on top.
    copy = WORK / "repo" / "prune"
    shutil.rmtree(copy, ignore_errors=True)
    shutil.copytree(repo["db"], copy)
    before, peak, stop = du(copy), [0], threading.Event()

    def sample():
        while not stop.is_set():
            try:
                peak[0] = max(peak[0], du(copy))
            except FileNotFoundError:
                pass
            time.sleep(.05)
    t = threading.Thread(target=sample)
    t.start()
    s, rss, _ = timed(["restic", "-r", copy, "forget", "--keep-last", "5", "--group-by", "host,tags", "--prune"])
    stop.set()
    t.join()
    save("prune_30_to_5", dict(before_mb=mb(before), peak_mb=mb(peak[0]), after_mb=mb(du(copy)), seconds=s, peak_rss_mb=rss))
    shutil.rmtree(copy)
    layout(src["db"])
    layout(src["volume"])
    (WORK / "fingerprint").write_text(json.dumps({"db": data.fingerprint(PG, "withfiles"), "volume": data.fingerprint(PG, "rows")}))


# ---- SFTP and S3 ----------------------------------------------------------
LEGACY = "lab-hub-20261231-030000Z"
servers_running = {}


def wait_port(port):
    for _ in range(120):
        try:
            socket.create_connection(("127.0.0.1", port), 1).close()
            return
        except OSError:
            time.sleep(.5)
    raise RuntimeError(f"port {port} not open")


def serve(name, cmd, port):
    log = open(WORK / f"{name}.log", "w")
    servers_running[name] = sp.Popen([str(c) for c in cmd], stdout=log, stderr=log, start_new_session=True)
    wait_port(port)


def stop_server(name):
    """Only process groups this script started (sshd forks one process per connection)."""
    p = servers_running.pop(name, None)
    if p:
        os.killpg(p.pid, signal.SIGKILL)
        p.wait()


def start_servers():
    """Fresh SFTP and S3 servers; returns {name: (repo, env, restic options)}."""
    for name in list(servers_running):
        stop_server(name)
    d = WORK / "servers"
    shutil.rmtree(d, ignore_errors=True)
    (d / "sftp" / LEGACY).mkdir(parents=True)
    (d / "s3" / "bucket").mkdir(parents=True)
    # A copy made by today's upload lies next to the repository and must survive everything.
    (d / "sftp" / LEGACY / "db.dump").write_text("legacy")
    for key in ("host_key", "user_key"):
        run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", d / key])
    (d / "sshd_config").write_text(
        f"Port {SSH_PORT}\nListenAddress 127.0.0.1\nHostKey {d}/host_key\nAuthorizedKeysFile {d}/user_key.pub\n"
        f"PidFile {d}/sshd.pid\nStrictModes no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n"
        "Subsystem sftp /usr/libexec/sftp-server\n")
    serve("sftp", ["/usr/sbin/sshd", "-D", "-e", "-f", d / "sshd_config"], SSH_PORT)
    serve("s3", ["rclone", "serve", "s3", "--config", "/dev/null", "--addr", f"127.0.0.1:{S3_PORT}",
                 "--auth-key", "probe,probe-secret", d / "s3"], S3_PORT)
    known = d / "known_hosts"
    known.write_text(f"[127.0.0.1]:{SSH_PORT} " + (d / "host_key.pub").read_text())
    ssh = (f"ssh -F /dev/null -p {SSH_PORT} -o UserKnownHostsFile={known} -o StrictHostKeyChecking=yes "
           f"-o IdentitiesOnly=yes -i {d / 'user_key'} {getpass.getuser()}@127.0.0.1 -s sftp")
    s3env = dict(ENV, AWS_ACCESS_KEY_ID="probe", AWS_SECRET_ACCESS_KEY="probe-secret")
    return {"sftp": (f"sftp:{getpass.getuser()}@127.0.0.1:{d}/sftp/restic", ENV, ["-o", f"sftp.command={ssh}"]),
            "s3": (f"s3:http://127.0.0.1:{S3_PORT}/bucket/restic", s3env, [])}


def snapshots(repo, env, opts):
    return json.loads(restic(repo, *opts, "snapshots", "--json", env=env).stdout or "[]") or []


def restore():
    servers = start_servers()
    want = json.loads((WORK / "fingerprint").read_text())
    for name, (repo, env, opts) in servers.items():
        restic(repo, *opts, "init", env=env)
        row = {}
        for mode in ("db", "volume"):
            row[f"upload_{mode}"] = backup(repo, WORK / "server" / mode, "--tag", mode, *opts, env=env)
        row["second_upload_unchanged"] = backup(repo, WORK / "server" / "db", "--tag", "db", *opts, env=env)
        for mode in ("db", "volume"):
            # empty server: new PostgreSQL, empty directory, nothing but target, password and deploy/restore.sh
            start_pg(PG2)
            psql(PG2, "postgres", "CREATE DATABASE labhub")
            out = WORK / "restored"
            shutil.rmtree(out, ignore_errors=True)
            s, rss, _ = timed(["restic", "-r", repo, *opts, "--no-cache", "restore", "latest", "--tag", mode, "--target", out], env=env)
            objects = WORK / "restored-objects"
            shutil.rmtree(objects, ignore_errors=True)
            args = ["--objects", objects] if mode == "volume" else []
            t = time.time()
            run([ROOT / "deploy" / "restore.sh", out, "--db", "labhub", *args],
                env=dict(os.environ, PATH=f"{PGBIN}:{os.environ['PATH']}", DB_HOST="127.0.0.1", DB_PORT=str(pg_port(PG2)),
                         DB_NAME="labhub", DB_USER="postgres", DB_PASSWORD="unused", LH_SPACE_RESERVE_MB="100"))
            got = Data().fingerprint(PG2, "labhub")
            same_files = None
            if mode == "volume":
                same_files = {p.name: sha(p) for p in objects.rglob("*") if p.is_file()} == \
                             {p.name: sha(p) for p in (WORK / "files").rglob("*") if p.is_file()}
            row[f"restore_{mode}"] = dict(fetch_seconds=s, peak_rss_mb=rss, restore_sh_seconds=round(time.time() - t, 1),
                                          rows_and_chunks_identical=got == want[mode], files_identical=same_files)
        save(f"server_{name}", row)
    stop_pg(PG2)


def retention():
    """Invented history of 500 days, then the staged policy, a clock jumping forward and back, and foreign snapshots."""
    src, repo = WORK / "tiny", WORK / "repo" / "retention"
    shutil.rmtree(repo, ignore_errors=True)
    src.mkdir(exist_ok=True)
    restic(repo, "init")
    now = datetime(2027, 1, 1, 12, 0)
    ages = [h / 24 for h in range(0, 14 * 24, 6)] + list(range(14, 75)) + list(range(75, 501, 5))

    def snap(when, host="lab-hub", tag="install-a"):
        (src / "f").write_text(when.isoformat() + host)
        restic(repo, "backup", "--time", when.strftime("%Y-%m-%d %H:%M:%S"), "--host", host, "--tag", tag, ".", cwd=src)
    for age in sorted(ages, reverse=True):
        snap(now - timedelta(days=age))
    snap(now - timedelta(days=100), host="other-host", tag="install-b")
    within = ["--keep-within", "7d", "--keep-within-daily", "1m", "--keep-within-monthly", "1y"]
    counted = ["--keep-within", "7d", "--keep-daily", "30", "--keep-monthly", "12"]
    own = ["--host", "lab-hub", "--tag", "install-a", "--group-by", "host,tags"]

    def plan(policy):
        g = json.loads(restic(repo, "forget", "--dry-run", "--json", *own, *policy).stdout)
        keep = [s for x in g for s in (x["keep"] or [])]
        return dict(keep=len(keep), remove=sum(len(x["remove"] or []) for x in g),
                    oldest_kept=min(s["time"][:10] for s in keep), newest_kept=max(s["time"][:10] for s in keep))
    save("retention_snapshots", len(ages))
    save("retention_within", plan(within))
    save("retention_counted", plan(counted))
    snap(now + timedelta(days=730))
    save("clock_two_years_ahead_within", plan(within))
    save("clock_two_years_ahead_counted", plan(counted))
    future = [s["short_id"] for s in json.loads(restic(repo, "snapshots", "--json").stdout) if s["time"].startswith("2028-12")]
    restic(repo, "forget", *future)
    snap(datetime(2000, 1, 1, 0, 0))
    after = plan(counted)
    after["snapshot_of_reset_clock_kept"] = after["oldest_kept"].startswith("2000")
    save("clock_reset_to_2000_counted", after)
    seconds, _, _ = timed(["restic", "-r", repo, "forget", *own, *within, "--prune"])
    left = json.loads(restic(repo, "snapshots", "--json").stdout)
    save("retention_applied", dict(seconds=seconds, left_own=sum(s["hostname"] == "lab-hub" for s in left),
                                   foreign_left=sum(s["hostname"] == "other-host" for s in left),
                                   check_ok=restic(repo, "check", check=False).returncode == 0))


# ---- Things going wrong ---------------------------------------------------
def kill_after(cmd, env, seconds, cwd=None):
    p = sp.Popen([str(c) for c in cmd], env=env, cwd=cwd, stdout=sp.DEVNULL, stderr=sp.DEVNULL)
    time.sleep(seconds)
    running = p.poll() is None
    p.send_signal(signal.SIGKILL)
    p.wait()
    return running


def last_line(r):
    lines = [l for l in (r.stderr + r.stdout).splitlines() if l.strip() and "maximum resident" not in l]
    return " | ".join(lines[-2:])[:240]


def faults():
    servers = start_servers()
    repo, env, opts = servers["sftp"]
    restic(repo, *opts, "init", env=env, check=False)
    small = WORK / "tiny"
    small.mkdir(exist_ok=True)
    (small / "f").write_text("x")
    backup(repo, small, *opts, env=env)
    before = len(snapshots(repo, env, opts))

    big = WORK / "big"
    big.mkdir(exist_ok=True)
    (big / "blob").write_bytes(os.urandom(120 * MB))
    running = kill_after(["restic", "-r", repo, *opts, "--limit-upload", "4000", "backup", "."], env, 12, cwd=big)
    row = dict(killed_while_running=running, snapshots_before=before, snapshots_after=len(snapshots(repo, env, opts)),
               locks_left=len(restic(repo, *opts, "list", "locks", "--no-lock", env=env).stdout.split()))
    r = restic(repo, *opts, "check", env=env, check=False)
    row["check_with_stale_lock"] = [r.returncode, last_line(r)]
    r = restic(repo, *opts, "unlock", env=env, check=False)
    row["unlock"] = [r.returncode, last_line(r)]
    row["next_backup"] = backup(repo, big, *opts, env=env)
    row["check_after"] = restic(repo, *opts, "check", "--read-data", env=env, check=False).returncode
    save("abort_during_backup", row)

    # abort during prune: forget the big snapshot, kill while packs are rewritten/removed
    (big / "blob2").write_bytes(os.urandom(60 * MB))
    backup(repo, big, *opts, env=env)
    (big / "blob").unlink()
    backup(repo, big, *opts, env=env)
    restic(repo, *opts, "forget", "--keep-last", "1", "--group-by", "", env=env)
    running = kill_after(["restic", "-r", repo, *opts, "--limit-download", "3000", "--limit-upload", "3000", "prune",
                          "--max-unused", "0"], env, 10)
    row = dict(killed_while_running=running)
    r = restic(repo, *opts, "prune", env=env, check=False)
    row["prune_without_unlock"] = [r.returncode, last_line(r)]
    restic(repo, *opts, "unlock", env=env)
    row["prune_after_unlock"] = restic(repo, *opts, "prune", env=env, check=False).returncode
    row["check_read_data_after"] = restic(repo, *opts, "check", "--read-data", env=env, check=False).returncode
    save("abort_during_prune", row)

    save("legacy_copy_untouched", (WORK / "servers" / "sftp" / LEGACY / "db.dump").read_text() == "legacy")

    stop_server("sftp")
    t = time.time()
    try:
        r = restic(repo, *opts, "backup", ".", env=env, check=False, cwd=small, timeout=400)
        save("target_down_sftp", dict(exit=r.returncode, seconds=round(time.time() - t, 1), message=last_line(r)))
    except sp.TimeoutExpired:
        save("target_down_sftp", dict(exit=None, seconds=400, message="still retrying when stopped"))
    stop_server("s3")
    repo3, env3, _ = servers["s3"]
    t = time.time()
    try:
        r = restic(repo3, "backup", ".", env=env3, check=False, cwd=small, timeout=400)
        save("target_down_s3", dict(exit=r.returncode, seconds=round(time.time() - t, 1), message=last_line(r)))
    except sp.TimeoutExpired:
        save("target_down_s3", dict(exit=None, seconds=400, message="still retrying when stopped"))


def secrets():
    repo = WORK / "repo" / "db"
    row = {}
    for label, env in (("wrong_password", dict(ENV, RESTIC_PASSWORD="not-it")),
                       ("no_password", {k: v for k, v in ENV.items() if k != "RESTIC_PASSWORD"})):
        r = restic(repo, "restore", "latest", "--target", WORK / "nothing", env=env, check=False, stdin=sp.DEVNULL)
        row[label] = [r.returncode, last_line(r)]
    row["nothing_written"] = not (WORK / "nothing").exists()
    second = WORK / "second-password"
    second.write_text("invented-recovery-password\n")
    restic(repo, "key", "add", "--new-password-file", second)
    r = restic(repo, "snapshots", env=dict(ENV, RESTIC_PASSWORD="invented-recovery-password"), check=False)
    row["second_password_opens"] = r.returncode == 0
    save("passwords", row)

    # password over SSH (targets without key): the askpass way the app image already uses
    serve("password", ["rclone", "serve", "sftp", "--config", "/dev/null", "--addr", f"127.0.0.1:{PASSWORD_PORT}",
                       "--user", "probe", "--pass", "probe-secret", WORK / "tiny"], PASSWORD_PORT)
    askpass = WORK / "askpass.sh"
    askpass.write_text('#!/bin/sh\nprintf "%s\\n" "$LH_SSH_PASSWORD"\n')
    askpass.chmod(0o700)
    ssh = (f"ssh -F /dev/null -p {PASSWORD_PORT} -o UserKnownHostsFile={WORK / 'known_password'} -o StrictHostKeyChecking=accept-new "
           "-o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 probe@127.0.0.1 -s sftp")
    env = dict(ENV, SSH_ASKPASS=str(askpass), SSH_ASKPASS_REQUIRE="force", LH_SSH_PASSWORD="probe-secret")
    r = restic("sftp:probe@127.0.0.1:restic-pw", "-o", f"sftp.command={ssh}", "init", env=env, check=False,
               stdin=sp.DEVNULL, start_new_session=True)
    save("sftp_with_password_login", [r.returncode, last_line(r)])


if __name__ == "__main__":
    WORK.mkdir(parents=True, exist_ok=True)
    wanted = sys.argv[1:] or ["growth", "restore", "retention", "faults", "secrets"]
    try:
        for name in wanted:
            started = time.time()
            globals()[name]()
            if name == "growth" and f"growth_{RUNS:02}" not in results:
                break
            save(f"section_{name}_seconds", round(time.time() - started))
    finally:
        if "KEEP" not in os.environ:
            stop_pg(PG)
            stop_pg(PG2)
        for name in list(servers_running):
            stop_server(name)
