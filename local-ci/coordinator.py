#!/usr/bin/env python3
"""Operator-only, offline CI worker. Never deploys or fetches credentials."""
import argparse
import contextlib
import fcntl
import json
import os
from pathlib import Path, PurePosixPath
import re
import resource
import shutil
import time
import sqlite3
import stat
import subprocess
import tarfile
import uuid

SHA = re.compile(r"[0-9a-f]{40}\Z")
IMAGE = re.compile(r"[a-z0-9][a-z0-9._:/-]*@sha256:[0-9a-f]{64}\Z")
JOB = re.compile(r"[0-9a-f]{32}\Z")
LIMIT = 64 * 1024 * 1024
LOG_LIMIT = 4 * 1024 * 1024
MAX_JOBS = 128  # bounded history; archive explicitly before creating a new state directory
MIN_AVAILABLE_KIB = 1536 * 1024
MIN_FREE_BYTES = 3 * 1024**3
DOCKER = ["docker", "--host", "unix:///var/run/docker.sock"]
ENV = {"PATH": "/usr/local/bin:/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1",
       "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_NO_REPLACE_OBJECTS": "1",
       "GIT_TERMINAL_PROMPT": "0", "LANG": "C.UTF-8"}
# Require a nonempty suite: unittest's default CLI accepts zero tests as success.
SCRIPT = ('cp -R /source/. /work/; python3 -B -c '
          "'import sys,unittest; s=unittest.defaultTestLoader.discover(\"tests\","
          "\"test_*.py\"); n=s.countTestCases(); print(\"discovered_tests=\",n); "
          "sys.exit(2 if not n else 0 if unittest.TextTestRunner(verbosity=2).run(s).wasSuccessful() else 1)'")


def checked(job_id, sha, image):
    if not JOB.fullmatch(job_id) or not SHA.fullmatch(sha) or not IMAGE.fullmatch(image):
        raise ValueError("invalid job ID, commit SHA, or immutable image reference")


def cap(size):
    def apply():
        resource.setrlimit(resource.RLIMIT_FSIZE, (size, size))
    return apply


def command(args, timeout=30):
    return subprocess.check_output(args, env=ENV, stderr=subprocess.DEVNULL,
                                   timeout=timeout, text=True).strip()


def init(root):
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    st = root.stat()
    if root.is_symlink() or st.st_uid != os.getuid() or st.st_mode & 0o077:
        raise ValueError("state directory must be private and operator-owned")
    db = sqlite3.connect(root / "queue.sqlite3", timeout=10)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("""CREATE TABLE IF NOT EXISTS jobs (
        id TEXT PRIMARY KEY, repo TEXT NOT NULL, sha TEXT NOT NULL,
        image TEXT NOT NULL, state TEXT NOT NULL, detail TEXT NOT NULL DEFAULT '',
        created TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
        UNIQUE(repo,sha,image))""")
    db.execute("CREATE INDEX IF NOT EXISTS jobs_state_idx ON jobs(state)")
    return db


def enqueue(db, repo, sha, image):
    job_id = uuid.uuid4().hex
    checked(job_id, sha, image)
    repo = str(Path(repo).resolve(strict=True))
    if command(["git", "-C", repo, "rev-parse", "--verify", sha + "^{commit}"]) != sha:
        raise ValueError("commit not found in approved local checkout")
    db.execute("BEGIN IMMEDIATE")
    try:
        existing = db.execute("SELECT id FROM jobs WHERE repo=? AND sha=? AND image=?",
                              (repo, sha, image)).fetchone()
        if existing:
            db.commit()
            return existing["id"]
        if db.execute("SELECT COUNT(*) FROM jobs").fetchone()[0] >= MAX_JOBS:
            raise ValueError("state history limit reached; operator archival required")
        db.execute("INSERT INTO jobs(id,repo,sha,image,state) VALUES(?,?,?,?,'queued')",
                   (job_id, repo, sha, image))
        db.commit()
        return job_id
    except BaseException:
        db.rollback()
        raise


def claim(db):
    db.execute("BEGIN IMMEDIATE")
    try:
        job = db.execute("SELECT * FROM jobs WHERE state='queued' ORDER BY rowid LIMIT 1").fetchone()
        if job:
            db.execute("UPDATE jobs SET state='running' WHERE id=?", (job["id"],))
        db.commit()
        return job
    except BaseException:
        db.rollback()
        raise


def finish(db, job_id, state, detail):
    with db:
        db.execute("UPDATE jobs SET state=?,detail=? WHERE id=? AND state='running'",
                   (state, detail, job_id))


def extract(archive, dest):
    """Fail closed on links, special files, traversal, duplicates and oversized exports."""
    total = 0
    count = 0
    dest.mkdir(mode=0o755)
    dest.chmod(0o755)
    with tarfile.open(archive, "r:") as tar:
        for item in tar:
            count += 1
            total += item.size
            path = PurePosixPath(item.name)
            if (count > 20000 or total > LIMIT or not path.parts or path.is_absolute()
                    or ".." in path.parts or not (item.isdir() or item.isreg())):
                raise ValueError("unsafe or excessive git archive")
            target = dest.joinpath(*path.parts)
            if item.isdir():
                target.mkdir(parents=True, exist_ok=True)
                target.chmod(0o755)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                with tar.extractfile(item) as source, target.open("xb") as out:
                    while chunk := source.read(65536):
                        out.write(chunk)
                target.chmod(0o755 if item.mode & 0o111 else 0o644)
    for folder, dirs, _ in os.walk(dest):
        for name in dirs:
            (Path(folder) / name).chmod(0o755)


def export(repo, sha, dest):
    if command(["git", "-C", repo, "rev-parse", "--verify", sha + "^{commit}"]) != sha:
        raise ValueError("pinned commit missing")
    archive = dest.parent / "source.tar"
    with archive.open("xb") as out:
        subprocess.run(["git", "-C", repo, "archive", "--format=tar", sha],
                       env=ENV, stdout=out, stderr=subprocess.DEVNULL, check=True,
                       timeout=30, preexec_fn=cap(LIMIT))
    extract(archive, dest)
    archive.unlink()


def name_for(job_id):
    if not JOB.fullmatch(job_id):
        raise ValueError("invalid job ID")
    return "hoosh-local-ci-" + job_id


def cleanup(job_id):
    name = name_for(job_id)
    args = DOCKER + ["container", "ls", "-aq", "--filter", "name=^/" + name + "$"]
    if command(args):
        command(DOCKER + ["container", "rm", "-f", name])
    if command(args):
        raise RuntimeError("container cleanup not verified")


def docker_args(job, source):
    checked(job["id"], job["sha"], job["image"])
    if "," in str(source):
        raise ValueError("unsupported mount path")
    return DOCKER + ["run", "--rm", "--name", name_for(job["id"]), "--pull=never",
                     "--network=none", "--read-only", "--user=1001:1001",
                     "--cap-drop=ALL", "--security-opt=no-new-privileges",
                     "--pids-limit=128", "--memory=512m", "--memory-swap=512m",
                     "--cpus=1", "--log-driver=none",
                     "--tmpfs", "/tmp:rw,noexec,nosuid,nodev,size=128m",
                     "--tmpfs", "/work:rw,nosuid,nodev,size=256m,uid=1001,gid=1001,mode=0700",
                     "--mount", "type=bind,src=" + str(source) + ",dst=/source,readonly",
                     "--workdir=/work", "--env=HOME=/tmp", "--entrypoint=/bin/sh",
                     job["image"], "-ec", SCRIPT]


def capacity(root):
    """Fail closed before claiming a job if host headroom is inadequate."""
    available = None
    with open("/proc/meminfo", encoding="ascii") as info:
        for line in info:
            if line.startswith("MemAvailable:"):
                available = int(line.split()[1])
                break
    if available is None or available < MIN_AVAILABLE_KIB:
        return "memory"
    if shutil.disk_usage(root).free < MIN_FREE_BYTES:
        return "disk"
    return None


def clear_export(root, job_id):
    # The worker owns this private state directory. Only its exact job export
    # is eligible for deletion, and only after container cleanup is verified.
    path = root / ("export-" + job_id)
    if path.is_symlink() or (path.exists() and not path.is_dir()):
        raise RuntimeError("unsafe export path")
    if path.exists():
        shutil.rmtree(path)


@contextlib.contextmanager
def shared_admission():
    """Opt-in host-wide mutex, created by the operator, never by a job."""
    setting = os.environ.get("HOOSH_CI_SHARED_LOCK")
    if not setting:
        yield True
        return
    fd = os.open(setting, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022:
            raise RuntimeError("untrusted shared admission lock")
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            yield False
        else:
            yield True
    finally:
        os.close(fd)


def run_one(db, root):
    # Hold the shared lock through cleanup as well as execution. No busy retry.
    with shared_admission() as admitted:
        if not admitted:
            return "deferred:shared-worker"
        return _run_one(db, root)


def _run_one(db, root):
    # A worker must own the lock before reconciling interrupted jobs or claiming work.
    with (root / "worker.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        for old in db.execute("SELECT id FROM jobs WHERE state='running'").fetchall():
            cleanup(old["id"])
            clear_export(root, old["id"])
            finish(db, old["id"], "interrupted", "worker disappeared; no automatic retry")
        if not db.execute("SELECT 1 FROM jobs WHERE state='queued' LIMIT 1").fetchone():
            return None
        reason = capacity(root)
        if reason:
            return "deferred:" + reason
        job = claim(db)
        if job is None:
            return None
        state, detail = "failed", "internal error"
        started = time.monotonic()
        try:
            work = root / ("export-" + job["id"])
            work.mkdir(mode=0o700)
            source = work / "source"
            export(job["repo"], job["sha"], source)
            with (root / (job["id"] + ".log")).open("xb") as log:
                result = subprocess.run(docker_args(job, source), stdout=log,
                                        stderr=subprocess.STDOUT, env=ENV, timeout=300,
                                        preexec_fn=cap(LOG_LIMIT))
            state = "passed" if result.returncode == 0 else "failed"
            detail = "exit=" + str(result.returncode)
        except subprocess.TimeoutExpired:
            detail = "timeout"
        except (OSError, ValueError, subprocess.SubprocessError, tarfile.TarError) as exc:
            detail = type(exc).__name__
        finally:
            # Leave running state intact if Docker cleanup cannot be verified.
            cleanup(job["id"])
            clear_export(root, job["id"])
            finish(db, job["id"], state, detail + "; elapsed_ms=" +
                   str(round((time.monotonic() - started) * 1000)))
        return job["id"]


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", required=True, type=Path)
    sub = parser.add_subparsers(dest="action", required=True)
    add = sub.add_parser("enqueue")
    add.add_argument("--repo", required=True)
    add.add_argument("--sha", required=True)
    add.add_argument("--image", required=True)
    sub.add_parser("work-once")
    drain = sub.add_parser("drain")
    drain.add_argument("--max-jobs", type=int, default=3, choices=range(1, 11))
    sub.add_parser("status")
    args = parser.parse_args()
    root = args.state_dir.absolute()
    with contextlib.closing(init(root)) as db:
        if args.action == "enqueue":
            print(enqueue(db, args.repo, args.sha, args.image))
        elif args.action == "work-once":
            print(run_one(db, root) or "idle")
        elif args.action == "drain":
            for _ in range(args.max_jobs):
                outcome = run_one(db, root)
                print(outcome or "idle", flush=True)
                if outcome is None or outcome.startswith("deferred:"):
                    break
        else:
            print(json.dumps([dict(row) for row in db.execute("SELECT * FROM jobs ORDER BY rowid")],
                             indent=2))


if __name__ == "__main__":
    main()
