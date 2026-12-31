import io
import os
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest import mock

import ci_shard_reuse as r

PARTS = [0, 1, 2]
CUT = ["--job=affected-tests", "--parts=[0, 1, 2]"]
D = r.inputs_digest(PARTS, "--a  --b", ["lib/b.dart", "lib/a.dart", ""])


def status(context="affected-tests/1-of-3", state="success", login="owner", inputs=D):
    return {"context": context, "state": state, "creator": {"login": login},
            "description": f"inputs={inputs} cloud 3 suites"}


class Test(unittest.TestCase):
    def out(self, argv, statuses):
        env = {"FLAGS": "--a --b", "GITHUB_REPOSITORY": "o/r", "HEAD_SHA": "f" * 40}
        read = mock.Mock(side_effect=statuses if isinstance(statuses, Exception) else None,
                         return_value=statuses)
        said = io.StringIO()
        with mock.patch.dict(os.environ, env), mock.patch.object(r, "read_statuses", read), \
                redirect_stdout(said), redirect_stderr(io.StringIO()):
            os.environ.pop("GITHUB_OUTPUT", None)
            r.main(argv)
        return said.getvalue()

    def plan(self, statuses):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "list")
            with open(path, "w", encoding="utf-8") as f:
                f.write("lib/a.dart\nlib/b.dart\n")
            return self.out(["plan", *CUT, "--prefix=p", f"--files={path}"], statuses)

    def test_the_digest_is_of_the_flags_and_the_set_of_files(self):
        self.assertEqual(D, r.inputs_digest(PARTS, "--a --b", ["lib/a.dart", "lib/b.dart", "lib/b.dart"]))
        self.assertNotEqual(D, r.inputs_digest(PARTS, "--a", ["lib/a.dart", "lib/b.dart"]))
        self.assertNotEqual(D, r.inputs_digest([0, 2, 1], "--a --b", ["lib/a.dart", "lib/b.dart"]))
        self.assertNotEqual(D, r.inputs_digest(PARTS, "--a --b", ["lib/a.dart"]))
        # shared_jobs_test.dart has the same line: both sides must agree.
        self.assertEqual(
            r.inputs_digest(["x", 1], "--gate=0 --list", ["fushi/lib/é.dart", "a b.dart", "\U0001f600", "\uff21"]),
            "8bac87cafe0d1872")

    def test_the_green_ones_are_left_out(self):
        self.assertEqual(self.plan([status()]), f"p_left=[0, 2]\np_inputs={D}\n")
        every = [status(f"affected-tests/{i}-of-3") for i in range(3)]
        self.assertIn("p_left=[]\n", self.plan(every))

    def test_what_does_not_count(self):
        for s in (
            status(state="failure"),
            status(login="github-actions[bot]"),
            {**status(), "creator": None},
            status(inputs="0" * 16),
            {**status(), "description": None},
            status("affected-tests/1-of-6"),
            status("affected-tests/7-of-3"),
            status("unit-tests/1-of-3"),
            status("affected-tests/01-of-3"),
        ):
            self.assertIn("p_left=[0, 1, 2]\n", self.plan([s]), s)

    def test_no_answer_runs_everything(self):
        for e in (subprocess.CalledProcessError(1, "gh"), KeyError("context")):
            self.assertIn("p_left=[0, 1, 2]\n", self.plan(e))
            self.assertEqual(self.out(["shard", *CUT, "--part=1", f"--inputs={D}"], e), "run=true\n")

    def test_a_shard(self):
        ask = ["shard", *CUT, "--part=1", f"--inputs={D}"]
        self.assertEqual(self.out(ask, [status()]), "run=false\n")
        self.assertEqual(self.out(ask, []), "run=true\n")
        self.assertEqual(self.out(["shard", *CUT, "--part=1", "--inputs="], [status()]), "run=true\n")
        self.assertEqual(self.out(["shard", *CUT, "--part=0", f"--inputs={D}"], [status()]), "run=true\n")


if __name__ == "__main__":
    unittest.main()
