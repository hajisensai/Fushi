"""Run the unit tests in isolated mode: ``<venv>\\Scripts\\python.exe -I tool/rwkv_train/run_tests.py``."""

import sys
import unittest
from pathlib import Path

here = Path(__file__).resolve().parent
sys.path.insert(0, str(here))
suite = unittest.defaultTestLoader.discover(str(here / "tests"), top_level_dir=str(here))
result = unittest.TextTestRunner(verbosity=1).run(suite)
sys.__stdout__.write(f"ran={result.testsRun} failures={len(result.failures)} errors={len(result.errors)} skipped={len(result.skipped)}\n")
sys.exit(0 if result.wasSuccessful() else 1)
