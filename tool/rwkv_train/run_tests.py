"""Run the unit tests in isolated mode: ``<venv>\\Scripts\\python.exe -I tool/rwkv_train/run_tests.py``.

``--no-skips`` (CI): a skipped test fails the run. Tests skip when the pinned age CLI cannot be downloaded
(offline) or off Windows; on CI that must not pass as green.
"""

import sys
import unittest
from pathlib import Path

here = Path(__file__).resolve().parent
sys.path.insert(0, str(here))
suite = unittest.defaultTestLoader.discover(str(here / "tests"), top_level_dir=str(here))
result = unittest.TextTestRunner(verbosity=1).run(suite)
sys.__stdout__.write(f"ran={result.testsRun} failures={len(result.failures)} errors={len(result.errors)} skipped={len(result.skipped)}\n")
if "--no-skips" in sys.argv[1:] and result.skipped:
    for test, reason in result.skipped:
        sys.__stdout__.write(f"skipped (not allowed with --no-skips): {test.id()}: {reason}\n")
    sys.exit(1)
sys.exit(0 if result.wasSuccessful() else 1)
