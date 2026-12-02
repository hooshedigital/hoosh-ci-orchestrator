import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import coordinator as ci
import scheduler as sc

IMAGE = "fixture.invalid/python@sha256:" + "a" * 64


class SchedulerTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        repo = self.root / "repo"
        repo.mkdir()
        def git(*args):
            return subprocess.check_output(["git", "-C", str(repo), *args],
                                           text=True, stderr=subprocess.DEVNULL).strip()
        git("init")
        git("config", "user.name", "Fixture")
        git("config", "user.email", "fixture@example.invalid")
        git("commit", "--allow-empty", "-m", "fixture")
        self.policy = {"version": 1, "max_jobs": 2,
                       "jobs": [{"repo": str(repo), "sha": git("rev-parse", "HEAD"),
                                 "image": IMAGE, "profile": "local-ci-tests"}]}
        self.file = self.root / "policy.json"
        self.state = self.root / "state"
        self.db = ci.init(self.state)
        self.addCleanup(self.db.close)

    def write(self, policy=None):
        self.file.write_text(json.dumps(self.policy if policy is None else policy))
        self.file.chmod(0o600)
        return self.file

    def test_strict_schema(self):
        self.assertEqual(sc.load_policy(self.write()), self.policy)
        for invalid in [dict(self.policy, version=True), dict(self.policy, max_jobs=4),
                        dict(self.policy, command="id"), dict(self.policy, jobs=[dict(
                            self.policy["jobs"][0], image="python:latest")]),
                        dict(self.policy, jobs=[dict(self.policy["jobs"][0], profile="../../etc/passwd")])]:
            with self.assertRaises(ValueError):
                sc.load_policy(self.write(invalid))

    def test_policy_permission_and_symlink(self):
        self.write().chmod(0o644)
        with self.assertRaises(ValueError):
            sc.load_policy(self.file)
        self.write()
        link = self.root / "link"
        link.symlink_to(self.file)
        with self.assertRaises(OSError):
            sc.load_policy(link)

    def test_idempotent_tick_and_private_status(self):
        with patch.object(ci, "capacity", return_value="memory"):
            one = sc.tick(self.db, self.state, self.policy)
            two = sc.tick(self.db, self.state, self.policy)
        self.assertEqual(one["admissions"], two["admissions"])
        self.assertEqual(two["counts"], {"queued": 1})
        self.assertEqual(two["outcomes"], ["deferred:memory"])
        data = (self.state / "status.json").read_text()
        self.assertNotIn(str(self.root), data)
        self.assertNotIn(IMAGE, data)
        self.assertEqual((self.state / "status.json").stat().st_mode & 0o777, 0o600)

    def test_batch_is_bounded_and_stops_when_busy(self):
        with patch.object(ci, "run_one", return_value="a" * 32) as worker:
            sc.tick(self.db, self.state, self.policy)
            self.assertEqual(worker.call_count, 2)
        with patch.object(ci, "run_one", side_effect=BlockingIOError):
            report = sc.tick(self.db, self.state, self.policy)
            self.assertEqual(report["outcomes"], ["worker_busy"])

    def test_reconciliation_failure_reported(self):
        with patch.object(ci, "run_one", side_effect=RuntimeError("private details")):
            report = sc.tick(self.db, self.state, self.policy)
        self.assertEqual(report["outcomes"], ["reconciliation_required:RuntimeError"])
        self.assertNotIn("private details", json.dumps(report))

    def test_stale_admission_does_not_block_queue(self):
        self.policy["jobs"].append(dict(self.policy["jobs"][0], sha="b" * 40))
        with patch.object(ci, "capacity", return_value="disk"):
            report = sc.tick(self.db, self.state, self.policy)
        self.assertEqual([x["accepted"] for x in report["admissions"]], [True, False])
        self.assertEqual(report["counts"], {"queued": 1})


if __name__ == "__main__":
    unittest.main()
