#!/usr/bin/env python3
"""Bounded local CI scheduling from an operator-owned, exact-commit manifest."""
import argparse
import collections
import contextlib
import json
import os
from pathlib import Path
import stat
import tempfile
import time

import coordinator as ci

MAX_POLICY_BYTES = 65536
MAX_ADMISSIONS = 16


def load_policy(path):
    # The policy is a privilege boundary. Agent-supplied commands, refs, and
    # mutable images are not accepted. The owner controls parent directories.
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(stream.fileno())
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or info.st_mode & 0o077):
            raise ValueError("policy must be a private operator-owned regular file")
        raw = stream.read(MAX_POLICY_BYTES + 1)
    if len(raw) > MAX_POLICY_BYTES:
        raise ValueError("policy exceeds size limit")
    data = json.loads(raw)
    if (type(data) is not dict or set(data) != {"version", "max_jobs", "jobs"}
            or type(data["version"]) is not int or data["version"] != 1
            or type(data["max_jobs"]) is not int or not 1 <= data["max_jobs"] <= 3
            or type(data["jobs"]) is not list or len(data["jobs"]) > MAX_ADMISSIONS):
        raise ValueError("invalid policy schema")
    for item in data["jobs"]:
        if (type(item) is not dict or set(item) not in (
                    {"repo", "sha", "image"}, {"repo", "sha", "image", "profile"})
                or any(type(value) is not str for value in item.values())
                or not Path(item["repo"]).is_absolute()):
            raise ValueError("invalid admission")
        ci.checked("a" * 32, item["sha"], item["image"], item.get("profile", "python-tests"))
    return data


def summary(db):
    counts = dict(collections.Counter(
        row["state"] for row in db.execute("SELECT state FROM jobs")))
    # Deliberately omit paths, image names, raw logs, and private source.
    return {"schema": 1, "counts": counts, "total": sum(counts.values())}


def publish(root, report):
    # Atomic replacement; an interrupted writer cannot truncate last status.
    fd, filename = tempfile.mkstemp(prefix=".status-", dir=root)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            json.dump(report, stream, sort_keys=True)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(filename, root / "status.json")
    finally:
        if os.path.exists(filename):
            os.unlink(filename)


def tick(db, root, policy):
    started = time.monotonic()
    report = {"admissions": [], "outcomes": []}
    for item in policy["jobs"]:
        try:
            job = ci.enqueue(db, item["repo"], item["sha"], item["image"],
                             item.get("profile", "python-tests"))
            report["admissions"].append({"id": job, "accepted": True})
        except (OSError, ValueError, ci.subprocess.SubprocessError) as exc:
            # One stale checkout must not block other already-approved jobs.
            report["admissions"].append({"accepted": False, "error": type(exc).__name__})
    for _ in range(policy["max_jobs"]):
        try:
            result = ci.run_one(db, root)
        except BlockingIOError:
            report["outcomes"].append("worker_busy")
            break
        except (RuntimeError, OSError, ci.subprocess.SubprocessError) as exc:
            report["outcomes"].append("reconciliation_required:" + type(exc).__name__)
            break
        report["outcomes"].append(result or "idle")
        if result is None or result.startswith("deferred:"):
            break
    report.update(summary(db))
    report["timestamp_unix"] = int(time.time())
    report["elapsed_ms"] = round((time.monotonic() - started) * 1000)
    publish(root, report)
    return report


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", required=True, type=Path)
    parser.add_argument("--policy", required=True, type=Path)
    args = parser.parse_args()
    policy = load_policy(args.policy)
    root = args.state_dir.absolute()
    with contextlib.closing(ci.init(root)) as db:
        report = tick(db, root, policy)
    print(json.dumps(report, sort_keys=True))
    # Report infrastructure faults independently of successful subprocess exit.
    if any(x.startswith("reconciliation_required:") for x in report["outcomes"]):
        raise SystemExit(2)
    if any(not x["accepted"] for x in report["admissions"]):
        raise SystemExit(3)


if __name__ == "__main__":
    main()
