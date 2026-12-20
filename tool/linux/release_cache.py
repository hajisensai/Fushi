"""Stage or install the exact plain Linux prebuilt set inside the release container.

The workflow authenticates the producer and checks SHA256SUMS first. Never
extract an artifact over the checkout, or glob a prebuilt directory that may
also contain test-only libraries, stamps or unrelated files.
"""
import argparse
from pathlib import Path
import shutil
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from native_crates import app_packaged_libs, load, repo_root, select


def release_paths(root):
    crates = load(root)
    libs = app_packaged_libs(crates, "linux")
    expected = {crate.name for crate in select(crates, host_build="linux")}
    paths = {Path(rel).name: root / rel for _, rel in libs}
    if not paths or len(paths) != len(libs) or expected != {c.name for c, _ in libs}:
        raise ValueError("Linux release libraries do not match the build set")
    return paths


def check_files(directory, names):
    if directory.is_symlink() or {p.name for p in directory.iterdir()} != set(names):
        raise ValueError("Unexpected Linux cache contents")
    for name in names:
        source = directory / name
        if source.is_symlink() or not source.is_file() or not source.stat().st_size:
            raise ValueError(f"Invalid Linux cache file: {source}")


def transfer(root, restore):
    paths = release_paths(root)
    if restore:
        source = root / "build/linux-native-cache/rust"
        check_files(source, paths)
        for name, target in paths.items():
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source / name, target)
    else:
        stage = root / "build/linux-native-staged"
        stage.mkdir(parents=True, exist_ok=False)
        for name, path in paths.items():
            if path.is_symlink():
                raise ValueError(f"Unexpected symlink: {path}")
            shutil.copyfile(path, stage / name)
        check_files(stage, paths)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("restore", "stage"))
    transfer(repo_root(), parser.parse_args().mode == "restore")
