"""storyboard.py 的单元测试：python tool/update_video/storyboard_test.py（在 fushi/ 下）。"""

import sys
import unittest
from pathlib import Path

from storyboard import used_segments

sys.path.insert(0, str(Path(__file__).parent / "film3d"))
from cuts import bounds  # noqa: E402


class UsedSegments(unittest.TestCase):
    def test_layout_override(self):
        spec = {"segments": [{"type": "clip", "caption": "长", "on": {"vertical": {"caption": "短"}}}]}
        self.assertEqual(used_segments(spec, "vertical")[0]["caption"], "短")
        self.assertEqual(used_segments(spec, "horizontal")[0]["caption"], "长")

    def test_skip_on(self):
        spec = {"segments": [{"type": "card", "skipOn": ["vertical"]}]}
        self.assertEqual(used_segments(spec, "vertical"), [])
        self.assertEqual(len(used_segments(spec, "horizontal")), 1)


class FilmCuts(unittest.TestCase):
    def test_draft_frames_match_length(self):
        """草稿隔帧渲：各块帧数加起来必须等于全片的一半，奇数起点也不许多出帧。"""
        starts, total = [0, 395, 589, 769, 949, 1215, 1387, 1547, 1873], 2253
        blocks = [b for sec in bounds(starts, total) for b in sec]
        self.assertEqual(blocks[0][0], 0)
        self.assertEqual(blocks[-1][1], total)
        self.assertTrue(all(p[1] == q[0] for p, q in zip(blocks, blocks[1:])))
        self.assertEqual(sum(len(range(a, z, 2)) for a, z in blocks), len(range(0, total, 2)))


if __name__ == "__main__":
    unittest.main()
