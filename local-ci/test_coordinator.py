import io
import fcntl
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import coordinator as ci

IMAGE = "example.invalid/python@sha256:" + "a" * 64


class CoordinatorTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        def git(*args):
            return subprocess.check_output(["git", "-C", str(self.repo), *args],
                                           stderr=subprocess.DEVNULL, text=True).strip()
        git("init")
        git("config", "user.email", "fixture@example.invalid")
        git("config", "user.name", "Fixture")
        (self.repo / "tracked.txt").write_text("approved")
        git("add", "tracked.txt")
        git("commit", "-m", "fixture")
        self.sha = git("rev-parse", "HEAD")
        (self.repo / "tracked.txt").write_text("modified")
        (self.repo / "untracked.txt").write_text("not approved")
        self.state = self.root / "state"
        self.db = ci.init(self.state)
        self.addCleanup(self.db.close)

    def test_exact_commit_export_excludes_worktree_changes(self):
        ci.export(str(self.repo), self.sha, self.root / "source")
        self.assertEqual((self.root / "source/tracked.txt").read_text(), "approved")
        self.assertFalse((self.root / "source/untracked.txt").exists())

    def test_duplicate_jobs_and_persistent_claim(self):
        ident = ci.enqueue(self.db, self.repo, self.sha, IMAGE)
        self.assertEqual(ci.enqueue(self.db, self.repo, self.sha, IMAGE), ident)
        self.assertEqual(ci.claim(self.db)["id"], ident)
        self.assertIsNone(ci.claim(self.db))
        ci.finish(self.db, ident, "passed", "exit=0")
        self.assertEqual(self.db.execute("SELECT state FROM jobs").fetchone()[0], "passed")

    def test_static_profiles_are_allowlisted_and_bound_to_receipt(self):
        self.assertIn('discover("local-ci"', ci.script_for("local-ci-tests"))
        self.assertIn('discover("tests"', ci.script_for("python-tests"))
        with self.assertRaises(ValueError):
            ci.script_for("../../etc/passwd")
        ident = ci.enqueue(self.db, self.repo, self.sha, IMAGE, "local-ci-tests")
        job = ci.claim(self.db)
        self.assertEqual(job["profile"], "local-ci-tests")
        (self.state / (ident + ".log")).write_text("discovered_tests= 23")
        evidence = ci.make_evidence(self.state, job, "exit=0")
        ci.finish(self.db, ident, "passed", "exit=0", evidence)
        receipt = ci.verified_receipt(self.db, self.state, ident)["receipt"]
        self.assertEqual(receipt["profile"], "local-ci-tests")

    def test_profile_conflict_for_same_immutable_job_identity_fails_closed(self):
        ci.enqueue(self.db, self.repo, self.sha, IMAGE, "python-tests")
        with self.assertRaises(ValueError):
            ci.enqueue(self.db, self.repo, self.sha, IMAGE, "local-ci-tests")

    def test_reject_mutable_image_and_invalid_sha(self):
        for sha, image in [(self.sha, "python:latest"), ("main", IMAGE)]:
            with self.assertRaises(ValueError):
                ci.enqueue(self.db, self.repo, sha, image)

    def test_reject_tar_traversal_and_symlinks(self):
        for index, name in enumerate(["../escape", "/absolute", "link"]):
            archive = self.root / ("bad" + str(index))
            with tarfile.open(archive, "w") as tar:
                info = tarfile.TarInfo(name)
                if name == "link":
                    info.type = tarfile.SYMTYPE
                    info.linkname = "/etc/passwd"
                    tar.addfile(info)
                else:
                    info.size = 1
                    tar.addfile(info, io.BytesIO(b"x"))
            with self.assertRaises(ValueError):
                ci.extract(archive, self.root / ("out" + str(index)))

    def test_docker_boundary(self):
        ci.enqueue(self.db, self.repo, self.sha, IMAGE)
        args = ci.docker_args(ci.claim(self.db), self.root / "source")
        for flag in ["--network=none", "--read-only", "--user=1001:1001",
                     "--cap-drop=ALL", "--pull=never", "--memory=512m"]:
            self.assertIn(flag, args)
        self.assertNotIn("--privileged", args)
        self.assertNotIn("--env-file", args)
        self.assertFalse(any("dst=/var/run/docker.sock" in x for x in args))

    def test_empty_suite_fails_closed(self):
        # Exercise the fixed payload with local Python (no Docker dependency).
        (self.root / "tests").mkdir()
        command = ci.script_for("python-tests").split("; ", 1)[1]
        result = subprocess.run(["/bin/sh", "-ec", command], cwd=self.root,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.assertEqual(result.returncode, 2, result.stdout)
        (self.root / "tests/test_fixture.py").write_text(
            "import unittest\nclass Test(unittest.TestCase):\n def test_ok(self): self.assertTrue(True)\n")
        result = subprocess.run(["/bin/sh", "-ec", command], cwd=self.root,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_shared_admission_defers_queued_job(self):
        lock = self.root / "shared.lock"
        lock.touch(mode=0o600)
        ident = ci.enqueue(self.db, self.repo, self.sha, IMAGE)
        # Simulate the root-owned file on unprivileged hosted CI fixtures.
        real_fstat = os.fstat
        from types import SimpleNamespace
        def root_fstat(fd):
            info = real_fstat(fd)
            return SimpleNamespace(st_mode=info.st_mode, st_uid=0)
        with lock.open("r") as holder, patch.dict(os.environ, {"HOOSH_CI_SHARED_LOCK": str(lock)}):
            fcntl.flock(holder, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with patch.object(ci.os, "fstat", side_effect=root_fstat):
                self.assertEqual(ci.run_one(self.db, self.state), "deferred:shared-worker")
        self.assertEqual(self.db.execute("SELECT state FROM jobs WHERE id=?", (ident,)).fetchone()[0], "queued")

    def test_shared_admission_missing_or_symlink_fails_closed(self):
        lock = self.root / "shared.lock"
        for path in [lock, self.root / "symlink"]:
            if path.name == "symlink":
                lock.touch()
                path.symlink_to(lock)
            with patch.dict(os.environ, {"HOOSH_CI_SHARED_LOCK": str(path)}):
                with self.assertRaises(OSError):
                    ci.run_one(self.db, self.state)

    def test_duplicate_admission_avoids_git_subprocess(self):
        ident = ci.enqueue(self.db, self.repo, self.sha, IMAGE)
        with patch.object(ci, "command", side_effect=AssertionError("duplicate must not run git")):
            self.assertEqual(ci.enqueue(self.db, self.repo, self.sha, IMAGE), ident)

    def test_receipt_requires_verified_pass_and_log(self):
        ident = ci.enqueue(self.db, self.repo, self.sha, IMAGE)
        job = ci.claim(self.db)
        log = self.state / (ident + ".log")
        log.write_text("test fixture passed")
        evidence = ci.make_evidence(self.state, job, "exit=0")
        with self.assertRaises(ValueError):
            ci.verified_receipt(self.db, self.state, ident)
        ci.finish(self.db, ident, "passed", "exit=0", evidence)
        result = ci.verified_receipt(self.db, self.state, ident)
        self.assertEqual(result["receipt"]["commit"], self.sha)
        self.assertEqual(result["receipt"]["production_deployed"], False)
        log.write_text("tampered")
        with self.assertRaises(ValueError):
            ci.verified_receipt(self.db, self.state, ident)

    def test_legacy_pass_without_receipt_is_not_verified(self):
        ident = ci.enqueue(self.db, self.repo, self.sha, IMAGE)
        ci.claim(self.db)
        ci.finish(self.db, ident, "passed", "legacy")
        with self.assertRaises(ValueError):
            ci.verified_receipt(self.db, self.state, ident)

    def test_receipt_digest_detects_changed_record(self):
        ident = ci.enqueue(self.db, self.repo, self.sha, IMAGE)
        job = ci.claim(self.db)
        (self.state / (ident + ".log")).write_text("fixture")
        ci.finish(self.db, ident, "passed", "exit=0",
                  ci.make_evidence(self.state, job, "exit=0"))
        with self.db:
            self.db.execute("UPDATE evidence SET receipt_json='{}' WHERE job_id=?", (ident,))
        with self.assertRaises(ValueError):
            ci.verified_receipt(self.db, self.state, ident)

    def test_capacity_defers_without_claiming(self):
        ident = ci.enqueue(self.db, self.repo, self.sha, IMAGE)
        with patch.object(ci, "capacity", return_value="memory"):
            self.assertEqual(ci.run_one(self.db, self.state), "deferred:memory")
        self.assertEqual(self.db.execute("SELECT state FROM jobs WHERE id=?", (ident,)).fetchone()[0], "queued")

    def test_history_bound_preserves_existing_deduplication(self):
        with patch.object(ci, "MAX_JOBS", 1):
            ident = ci.enqueue(self.db, self.repo, self.sha, IMAGE)
            self.assertEqual(ci.enqueue(self.db, self.repo, self.sha, IMAGE), ident)
            with self.assertRaises(ValueError):
                ci.enqueue(self.db, self.repo, self.sha, IMAGE[:-1] + "b")
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM jobs").fetchone()[0], 1)

    def test_interrupted_export_removed_only_after_container_cleanup(self):
        ident = ci.enqueue(self.db, self.repo, self.sha, IMAGE)
        ci.claim(self.db)
        export = self.state / ("export-" + ident)
        export.mkdir()
        (export / "source").write_text("fixture")
        with patch.object(ci, "cleanup", side_effect=RuntimeError("unavailable")):
            with self.assertRaises(RuntimeError):
                ci.run_one(self.db, self.state)
        self.assertTrue(export.exists())
        with patch.object(ci, "cleanup"):
            self.assertIsNone(ci.run_one(self.db, self.state))
        self.assertFalse(export.exists())
        self.assertEqual(self.db.execute("SELECT state FROM jobs").fetchone()[0], "interrupted")

    def test_cleanup_failure_prevents_new_claim(self):
        ci.enqueue(self.db, self.repo, self.sha, IMAGE)
        ci.claim(self.db)
        with patch.object(ci, "cleanup", side_effect=RuntimeError("unavailable")):
            with self.assertRaises(RuntimeError):
                ci.run_one(self.db, self.state)
        self.assertEqual(self.db.execute("SELECT state FROM jobs").fetchone()[0], "running")

    def test_interrupted_reconciliation_does_not_retry(self):
        ci.enqueue(self.db, self.repo, self.sha, IMAGE)
        ci.claim(self.db)
        with patch.object(ci, "cleanup"):
            self.assertIsNone(ci.run_one(self.db, self.state))
        self.assertEqual(self.db.execute("SELECT state FROM jobs").fetchone()[0], "interrupted")


if __name__ == "__main__":
    unittest.main()
