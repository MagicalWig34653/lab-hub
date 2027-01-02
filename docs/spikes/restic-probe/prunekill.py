#!/usr/bin/env python3
"""Card 79785115: kill `restic prune` mid-run on a local repository with invented data, then unlock, prune, check, restore.

    WORK=~/.cache/lh-restic-probe python3 -I docs/spikes/restic-probe/prunekill.py
"""
import os, shutil, subprocess as sp, time
D = os.path.join(os.path.expanduser(os.environ["WORK"]), "prunekill")
shutil.rmtree(D, ignore_errors=True); os.makedirs(D + "/src")
env = dict(os.environ, RESTIC_PASSWORD="invented", RESTIC_CACHE_DIR=D + "/cache", RESTIC_PROGRESS_FPS="0")
def r(*a, cwd=D):
    p = sp.run(["restic", "-r", D + "/repo", *a], env=env, capture_output=True, text=True, cwd=cwd, timeout=120)
    return p.returncode, (p.stdout + p.stderr).strip().splitlines()[-2:]
for i in range(120):
    open(f"{D}/src/f{i}", "wb").write(os.urandom(1_000_000))
r("init"); r("backup", "src")
for i in range(0, 120, 2):
    os.remove(f"{D}/src/f{i}")
r("backup", "src"); r("forget", "--keep-last", "1")
p = sp.Popen(["restic", "-r", D + "/repo", "prune", "--max-unused", "0", "--limit-upload", "4000", "--limit-download", "4000"], env=env, stdout=sp.DEVNULL, stderr=sp.DEVNULL)
time.sleep(7); print("killed while running:", p.poll() is None); p.kill(); p.wait()
print("locks", len(os.listdir(D + "/repo/locks")))
print("prune with stale lock", r("prune", "--max-unused", "0"))
print("unlock", r("unlock"))
print("check after abort", r("check"))
print("prune again", r("prune", "--max-unused", "0"))
print("check read-data", r("check", "--read-data"))
r("restore", "latest", "--target", D + "/out")
print("restored identical:", sp.run(["diff", "-rq", D + "/src", D + "/out/src"]).returncode == 0)
