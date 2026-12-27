"""Build the JMdict word-key table (see ``fushi_rwkv_train/jmdict.py``).

    python -I tool/rwkv_train/build_jmdict_table.py <JMdict_e.gz> <out.tsv>

JMdict is © the Electronic Dictionary Research and Development Group, CC BY-SA 4.0
(https://www.edrdg.org/edrdg/licence.html). The table stays on the training machine.
"""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from fushi_rwkv_train.jmdict import table_rows  # noqa: E402


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    rows = sorted(set(table_rows(Path(argv[1]))))
    with open(argv[2], "w", encoding="utf-8", newline="\n") as f:
        f.writelines(f"{h}\t{r}\t{e}\n" for h, r, e in rows)
    print(f"{len(rows)} rows, {len({e for _, _, e in rows})} entries")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
