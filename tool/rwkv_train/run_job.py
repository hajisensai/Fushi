"""Entry point for ``python -I run_job.py ...`` (isolated mode: no PYTHONPATH, no cwd on sys.path).

The scheduled task runs the *deployed* copy (``<root>\\code\\run_job.py``), whose directory is write-protected
from non-elevated accounts, so only the reviewed, deployed package is importable here.
"""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from fushi_rwkv_train.__main__ import main  # noqa: E402

sys.exit(main())
