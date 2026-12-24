"""storyboard.py 的单元测试：python tool/update_video/storyboard_test.py（在 fushi/ 下）。"""

import unittest

from storyboard import used_segments


class UsedSegments(unittest.TestCase):
    def test_layout_override(self):
        spec = {"segments": [{"type": "clip", "caption": "长", "on": {"vertical": {"caption": "短"}}}]}
        self.assertEqual(used_segments(spec, "vertical")[0]["caption"], "短")
        self.assertEqual(used_segments(spec, "horizontal")[0]["caption"], "长")

    def test_skip_on(self):
        spec = {"segments": [{"type": "card", "skipOn": ["vertical"]}]}
        self.assertEqual(used_segments(spec, "vertical"), [])
        self.assertEqual(len(used_segments(spec, "horizontal")), 1)


if __name__ == "__main__":
    unittest.main()
