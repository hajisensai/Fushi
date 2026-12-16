"""Only synthetic jobs and disposable files. No training, key generation or real runtime paths."""

import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from fushi_rwkv_train import jobs
from fushi_rwkv_train.paths import TrainPaths


class JobBoundaryTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.paths = TrainPaths(Path(tmp.name))
        self.directory = self.paths.jobs / "running"
        self.directory.mkdir(parents=True)
        self.job = self.directory / "20261216-150101-restore.json"
        self.outside = self.paths.root / "untouched.json"
        self.outside.write_bytes(b"synthetic sentinel")
        self.share = b'{"kind":"restore_identity","config":{"shares":["synthetic"]}}'

    def reject(self, path: Path) -> None:
        with mock.patch.object(jobs, "_run") as run:
            with self.assertRaises((ValueError, OSError)):
                jobs.run_job(self.paths, path)
            run.assert_not_called()
        self.assertEqual(self.outside.read_bytes(), b"synthetic sentinel")

    def test_outside_pending_nested_and_invalid_names_are_untouched(self) -> None:
        self.reject(self.outside)
        for path in (self.paths.jobs / "pending" / "a.json", self.directory / "nested" / "a.json",
                     self.directory / "a.txt", self.directory / ".json", self.directory / "a b.json"):
            path.parent.mkdir(exist_ok=True)
            path.write_bytes(self.share)
            self.reject(path)
            self.assertEqual(path.read_bytes(), self.share)
        self.reject(self.directory / ".." / ".." / self.outside.name)

    def test_hard_link_rejected_before_read(self) -> None:
        os.link(self.outside, self.job)
        with mock.patch.object(jobs, "_parse_job") as parse:
            self.reject(self.job)
            parse.assert_not_called()

    def test_link_and_redirected_directory(self) -> None:
        try:
            self.job.symlink_to(self.outside)
        except OSError as exc:
            # Windows may restrict symlink creation. Test reparse rejection even there.
            if getattr(exc, "winerror", None) != 1314:
                raise
            info = mock.Mock(st_mode=self.outside.stat().st_mode, st_nlink=1,
                             st_file_attributes=jobs.stat.FILE_ATTRIBUTE_REPARSE_POINT)
            with self.assertRaises(ValueError):
                jobs._check_file(info)
            return
        self.reject(self.job)
        self.job.unlink()
        self.directory.rmdir()
        self.directory.symlink_to(self.paths.root, target_is_directory=True)
        self.reject(self.directory / self.outside.name)

    def test_rejects_replacement_between_inspection_and_open(self) -> None:
        self.job.write_bytes(self.share)
        real_lstat = Path.lstat

        def inspect(path):
            before = real_lstat(path)
            if path == self.job:
                self.job.rename(self.directory / "before.json")
                self.job.write_bytes(b"replacement")
            return before

        with mock.patch.object(Path, "lstat", inspect):
            self.reject(self.job)
        self.assertEqual(self.job.read_bytes(), b"replacement")

    def test_scrubs_same_file_before_execution(self) -> None:
        self.job.write_bytes(self.share)
        original = self.job.stat()
        def check(paths, doc):
            self.assertEqual(doc["config"]["shares"], ["synthetic"])
            self.assertTrue(os.path.samestat(original, self.job.stat()))
            self.assertEqual(json.loads(self.job.read_bytes()), {"kind": "restore_identity", "scrubbed": True})
            return 0
        with mock.patch.object(jobs, "_run", side_effect=check):
            self.assertEqual(jobs.run_job(self.paths, self.job), 0)

    def test_malformed_and_oversize_scrubbed_without_dispatch(self) -> None:
        for body in (b"invalid", bytes(jobs.MAX_JOB_BYTES * 3 + 17), b'{"kind":"unknown"}'):
            self.job.write_bytes(body)
            self.reject(self.job)
            self.assertEqual(json.loads(self.job.read_bytes()), {"kind": "unknown", "scrubbed": True})

    def test_no_write_to_replacement_during_parse(self) -> None:
        self.job.write_bytes(self.share)
        moved = self.directory / "moved.json"
        def replace(raw):
            if os.name == "nt":
                with self.assertRaises(PermissionError):
                    self.job.rename(moved)
            else:
                self.job.rename(moved)
                self.job.write_bytes(b"replacement")
            raise ValueError("synthetic parse failure")
        with mock.patch.object(jobs, "_parse_job", side_effect=replace):
            self.reject(self.job)
        if os.name != "nt":
            self.assertEqual(self.job.read_bytes(), b"replacement")
        self.assertTrue(json.loads((self.job if os.name == "nt" else moved).read_bytes())["scrubbed"])

    def test_known_share_free_job_retained(self) -> None:
        doc = b'{"kind":"gpu_check"}'
        self.job.write_bytes(doc)
        with mock.patch.object(jobs, "_run", return_value=0):
            self.assertEqual(jobs.run_job(self.paths, self.job), 0)
        self.assertEqual(self.job.read_bytes(), doc)
