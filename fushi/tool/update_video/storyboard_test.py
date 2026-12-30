"""storyboard.py 的单元测试：python tool/update_video/storyboard_test.py（在 fushi/ 下）。"""

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

from storyboard import from_film3d, used_segments

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "film3d"))
import film  # noqa: E402  只用标准库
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


class Film3d(unittest.TestCase):
    def test_platform_fields_survive(self):
        """3D 分镜里写的平台字段在发布包里照样生效。"""
        spec = json.loads((HERE / "film3d/sample.json").read_text(encoding="utf-8"))
        spec["pages"][0]["skipOn"] = ["xiaohongshu"]
        spec["pages"][1]["on"] = {"xiaohongshu": {"caption": "短"}}
        spec["features"][0]["skipOn"] = ["xiaohongshu"]
        spec["features"][1]["vertical"] = {"x": 0.2, "w": 0.5}
        kit = from_film3d(spec)
        total = len(spec["pages"]) + len(spec["features"])
        self.assertEqual(len(used_segments(kit, "bilibili")), total)
        used = used_segments(kit, "xiaohongshu")
        self.assertEqual(len(used), total - 2)
        self.assertEqual(spec["features"][0]["caption"][0]["text"], kit["segments"][len(spec["pages"])]["caption"])
        self.assertTrue(all(isinstance(s["caption"], str) for s in used))
        self.assertNotIn(spec["features"][0]["caption"][0]["text"], [s["caption"] for s in used])
        self.assertEqual(used[0]["caption"], "短")
        self.assertEqual([s["vertical"] for s in used if "vertical" in s], [{"x": 0.2, "w": 0.5}])
        first = kit["segments"][0]
        self.assertEqual((first["type"], first["file"]), ("clip", spec["pages"][0]["src"]))
        page = spec["pages"][0]
        self.assertAlmostEqual(first["to"], min(page["from"] + page["beats"] * spec["bgm"]["beat"], page["to"]))

    def test_atlas_key_follows_images(self):
        """同名换图、换图标都要重做封面图集；没变就沿用。"""
        with tempfile.TemporaryDirectory() as tmp:
            assets = Path(tmp)
            (assets / "posters").mkdir()
            (assets / "posters/posters.json").write_text('[{"file": "a.jpg"}, {"file": "b.jpg"}]', encoding="utf-8")
            files = [assets / "posters/a.jpg", assets / "posters/b.jpg", assets / "icon.png"]
            for f in files:
                f.write_bytes(b"1")
                os.utime(f, ns=(10**18, 10**18))
            spec = {"posters": "posters", "icon": "icon.png"}
            key = film.atlas_key(spec, assets)
            self.assertEqual(film.atlas_key(spec, assets), key)
            for f in files:
                f.write_bytes(b"22")
                os.utime(f, ns=(10**18, 10**18))
                changed = film.atlas_key(spec, assets)
                self.assertNotEqual(changed, key, f.name)
                key = changed
            os.utime(files[1], ns=(10**18 + 10**9, 10**18 + 10**9))
            self.assertNotEqual(film.atlas_key(spec, assets), key)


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
