"""Regression checks for the repository-level daily star counters."""

import datetime as dt
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from xml.etree import ElementTree

import gen_star_history_svg as chart


class StarHistoryTest(unittest.TestCase):
    def test_reads_only_repository_totals(self):
        with patch("urllib.request.urlopen", return_value=io.BytesIO(b'{"stargazers_count":42}')) as get:
            self.assertEqual(chart.fetch_star_count("owner/repo"), 42)
            self.assertEqual(get.call_args.args[0].full_url, "https://api.github.com/repos/owner/repo")

    def test_same_day_replaces_count_and_unstars_preserve_previous_peak(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "daily.csv"
            path.write_text("date,stars\n2026-12-01,100\n", encoding="utf-8")
            day = dt.date(2026, 12, 2)
            chart.record_total(path, day, 102)
            series = chart.record_total(path, day, 98)
            self.assertEqual([n for _, n in series], [100, 98])
            svg = chart.render_svg("owner/repo", series)
            ElementTree.fromstring(svg)
            self.assertIn(">98 stars</text>", svg)


if __name__ == "__main__":
    unittest.main()
