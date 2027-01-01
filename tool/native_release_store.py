"""The packaged Rust libraries of a desktop release build, reused one crate at a time.

One artifact of `.github/actions/native-artifact-store` per platform and build machine carries
all of them. Its name says what they have in common (compiler, runner image, build scripts:
names.sh); KEYS.json inside it says which source each library was built from. So a commit that
touches one crate compiles that one and takes the others from the last develop build.

    native_release_store.py restore <windows|macos|linux> <dir>
        Puts the libraries of <dir> that were built from this very source where the app build
        reads them, and prints the names of their crates, one per line.
    native_release_store.py stage <windows|macos|linux> <dir>
        Writes the whole set of this build, with its keys, into <dir> (emptied first).

The producer and SHA256SUMS of the artifact are checked by the action before this reads it.
"""
import argparse
import json
from pathlib import Path
import shutil
import sys
from typing import Dict, List, Tuple

sys.path.insert(0, str(Path(__file__).resolve().parent))
from native_crates import app_packaged_libs, crate_key, load, repo_root, select

KEYS = "KEYS.json"


def packaged(root: Path, platform: str) -> Dict[str, Tuple[str, str]]:
    """Repo-relative library -> (crate, source key) of what the app build of <platform> packages."""
    crates = load(root)
    # fushi_p2p has an entry of its own on the two platforms whose PR gates share it.
    apart = {"fushi_p2p"} if platform in ("windows", "macos") else set()
    libs = [(c, rel) for c, rel in app_packaged_libs(crates, platform) if c.name not in apart]
    expected = {c.name for c in select(crates, host_build=platform)} - apart
    if not libs or len({Path(rel).name for _, rel in libs}) != len(libs) or expected != {c.name for c, _ in libs}:
        raise ValueError(f"The packaged libraries of {platform} do not match its build set")
    return {rel: (c.name, crate_key(root, crates, c, False)) for c, rel in libs}


def _usable(path: Path) -> bool:
    return not path.is_symlink() and path.is_file() and path.stat().st_size > 0


def restore(root: Path, platform: str, store: Path) -> List[str]:
    keys = store / KEYS
    # Nothing restored, or an entry without keys: everything is compiled.
    if not _usable(keys):
        return []
    built_from = json.loads(keys.read_text(encoding="utf-8"))
    reused = []
    for rel, (crate, key) in packaged(root, platform).items():
        source = store / Path(rel).name
        if built_from.get(source.name) != key or not _usable(source):
            continue
        target = root / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
        reused.append(crate)
    return reused


def stage(root: Path, platform: str, store: Path) -> None:
    libs = packaged(root, platform)
    for rel in libs:
        if not _usable(root / rel):
            raise ValueError(f"Missing packaged library: {rel}")
    if store.exists():
        shutil.rmtree(store)
    store.mkdir(parents=True)
    for rel in libs:
        shutil.copyfile(root / rel, store / Path(rel).name)
    (store / KEYS).write_text(
        json.dumps({Path(rel).name: key for rel, (_, key) in libs.items()}, indent=1, sort_keys=True),
        encoding="utf-8",
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("mode", choices=("restore", "stage"))
    parser.add_argument("platform", choices=("windows", "macos", "linux"))
    parser.add_argument("store", type=Path)
    args = parser.parse_args()
    # Read by bash, on Windows too.
    sys.stdout.reconfigure(newline="\n")  # type: ignore[attr-defined]
    if args.mode == "stage":
        stage(repo_root(), args.platform, args.store)
        return
    for crate in restore(repo_root(), args.platform, args.store):
        print(crate)


if __name__ == "__main__":
    main()
