"""Which objects a clone has, without asking where they came from.

The Python side of fushi/tool/test_flow/git_objects.dart, which says why: in a
partial clone git answers "is it here?" for a missing object by walking every
promisor pack (over 60 s in a big clone), GIT_NO_LAZY_FETCH or not. A
repository without any configuration that uses the clone's object directory
gives the same answer at once.
"""
from __future__ import annotations

import os
import subprocess
import tempfile
from pathlib import Path
from typing import Iterable, Set


def missing_objects(repo: str, ids: Iterable[str]) -> Set[str]:
    """Those of `ids` (full object ids) the clone at `repo` does not have.

    Raises CalledProcessError when git cannot tell."""
    asked = sorted(set(ids))
    if not asked:
        return set()
    objects = subprocess.run(
        ['git', '-C', repo, 'rev-parse', '--path-format=absolute',
         '--git-path', 'objects'],
        check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    ).stdout.rstrip(b'\r\n')
    with tempfile.TemporaryDirectory(prefix='git_objects_') as bare:
        # The least git takes for a repository.
        Path(bare, 'HEAD').write_text('ref: refs/heads/none\n', encoding='ascii')
        Path(bare, 'refs').mkdir()
        answer = subprocess.run(
            ['git', 'cat-file', '--batch-check=%(objectname)', '--buffer'],
            cwd=bare, input=('\n'.join(asked) + '\n').encode('ascii'),
            env=dict(os.environ, GIT_DIR=bare,
                     GIT_OBJECT_DIRECTORY=os.fsdecode(objects)),
            check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        ).stdout.decode('ascii', 'replace')
    return {line.split()[0] for line in answer.splitlines()
            if line.endswith(' missing')}
