#!/usr/bin/env python3
"""Tests of tool/push_range_base.py (offline; run by ci-config-gate.yml)."""
import unittest

import push_range_base as p

# develop, oldest first: one letter per push head.
ORDER = "ABCDEF"


def run(head, conclusion, event="push", branch="develop"):
    return {
        "id": ORDER.index(head) + 1,
        "head_sha": head,
        "conclusion": conclusion,
        "event": event,
        "head_branch": branch,
    }


def base(runs, *, this="F", before="E"):
    def api(path):
        if "/compare/" in path:
            head, tip = path.rsplit("/", 1)[1].split("...")
            order = ORDER.index(tip) - ORDER.index(head)
            return {"status": "ahead" if order > 0 else "behind" if order else "identical"}
        assert "workflows/w.yml/runs?branch=develop&event=push" in path, path
        return {"workflow_runs": sorted(runs, key=lambda r: -r["id"])}

    return p.push_base(api, "o/r", "w.yml", "develop", str(ORDER.index(this) + 1), before)[0]


class PushRangeBase(unittest.TestCase):
    def test_own_range_when_the_previous_push_was_examined(self):
        self.assertEqual(base([run("D", "success"), run("E", "success")]), "E")

    def test_replaced_pushes_are_covered(self):
        runs = [run("B", "success"), run("C", "cancelled"), run("D", "cancelled"), run("E", "cancelled")]
        self.assertEqual(base(runs), "B")

    def test_a_red_run_examined_its_range_a_timed_out_one_did_not(self):
        self.assertEqual(base([run("C", "failure"), run("D", "timed_out"), run("E", None)]), "C")

    def test_a_rerun_of_an_old_run_keeps_its_range(self):
        runs = [run("B", "success"), run("C", "cancelled"), run("D", "failure"), run("F", "success")]
        self.assertEqual(base(runs, this="D", before="C"), "B")

    def test_other_events_and_branches_do_not_count(self):
        runs = [run("C", "success"), run("D", "success", event="workflow_dispatch"), run("E", "success", branch="main")]
        self.assertEqual(base(runs), "C")

    def test_first_run_and_new_branch(self):
        self.assertEqual(base([]), "E")
        self.assertEqual(base([run("C", "success")], before="0" * 40), "0" * 40)

    def test_an_api_error_is_not_swallowed(self):
        def broken(path):
            raise OSError("down")

        with self.assertRaises(OSError):
            p.push_base(broken, "o/r", "w.yml", "develop", "9", "E")


if __name__ == "__main__":
    unittest.main()
