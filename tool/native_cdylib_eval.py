"""P4 offline Windows x64 experiment. Leave prebuilt and production manifests alone."""

from __future__ import annotations

import ctypes
import hashlib
import json
import math
from pathlib import Path
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import tomllib

import native_crates

ROOT = Path(__file__).resolve().parents[1]
NATIVE = ROOT / "native"
TARGET = "x86_64-pc-windows-msvc"


def members() -> dict[str, native_crates.Crate]:
    return {
        c.name: c for c in native_crates.load(ROOT)
        if c.language == "rust" and c.dart_package
        and c.platforms["windows"].bundled_by == "app"
    }


def prepare(out: Path) -> Path:
    # Reuse the checked-in umbrella profile and re-exports. Restore desktop music.
    ios = NATIVE / "fushi_ios_umbrella"
    umbrella = out / "umbrella"
    umbrella.mkdir()
    shutil.copytree(ios / "src", umbrella / "src")
    shutil.copyfile(ios / "Cargo.lock", umbrella / "Cargo.lock")
    text = (ios / "Cargo.toml").read_text(encoding="utf-8")
    text = text.replace('crate-type = ["staticlib"]', 'crate-type = ["cdylib"]')
    text = text.replace('path = "../fushi_music", default-features = false',
                        'path = "../fushi_music"')
    text = text.replace('path = "../', f'path = "{NATIVE.as_posix()}/')
    config = tomllib.loads(text)
    if (set(config["dependencies"]) != set(members())
            or any(set(v) != {"path"} for v in config["dependencies"].values())
            or config["lib"]["crate-type"] != ["cdylib"]):
        raise ValueError("Revisit desktop/umbrella feature parity")
    (umbrella / "Cargo.toml").write_text(text, encoding="utf-8")
    # Resolve plugin-only dependencies from the local Cargo cache before timing.
    subprocess.run(["cargo", "tree", "--offline", "--target", TARGET, "--depth", "0"],
                   cwd=umbrella, check=True)
    return umbrella


def build(src: Path, target: Path, extra: list[str]) -> float:
    cmd = ["cargo", *extra, "--release", "--frozen", "--target", TARGET,
           "--target-dir", str(target)]
    log_path = target.parent / (target.name + ".log")
    start = time.perf_counter()
    with log_path.open("ab") as log:
        try:
            subprocess.run(cmd, cwd=src, stdout=log, stderr=subprocess.STDOUT, check=True)
        except subprocess.CalledProcessError:
            print(f"Cargo failed, see {log_path}", file=sys.stderr)
            raise
    return round(time.perf_counter() - start, 3)


def measure(out: Path) -> None:
    umbrella = prepare(out)
    report = {}
    for name in [*members(), "fushi_ios_umbrella"]:
        src = umbrella if name == "fushi_ios_umbrella" else NATIVE / name
        target = out / name
        args = (["rustc", "--lib", "--crate-type", "cdylib"]
                if name == "fushi_rwkv" else ["build"])
        print("Building", name, flush=True)
        seconds = build(src, target, args)
        report[name] = {
            "seconds": seconds, "bytes": Path(dll(out, name)).stat().st_size,
            "lock_sha256": hashlib.sha256((src / "Cargo.lock").read_bytes()).hexdigest(),
        }
        print(name, report[name], flush=True)
        (out / "build.json").write_text(json.dumps(report, indent=2), encoding="utf-8")
    probe(out)


def dll(out: Path, name: str) -> str:
    return str(out / name / TARGET / "release" / (name + ".dll"))


def scenarios(out: Path) -> dict[str, dict[str, list[str]]]:
    crates = members()
    combined = dll(out, "fushi_ios_umbrella")
    first = "fushi_compute"
    return {
        "split_all": {dll(out, n): [c.abi_symbol] for n, c in crates.items()},
        "umbrella_all": {combined: [c.abi_symbol for c in crates.values()]},
        "split_compute": {dll(out, first): [crates[first].abi_symbol]},
        "umbrella_compute": {combined: [crates[first].abi_symbol]},
    }


def child(out: Path, case: str) -> None:
    paths = scenarios(out)[case]
    versions = {}
    start = time.perf_counter_ns()
    libs = {path: ctypes.CDLL(path) for path in paths}
    loaded = time.perf_counter_ns()
    for path, symbols in paths.items():
        for symbol in symbols:
            versions[symbol] = getattr(libs[path], symbol)()  # C int32, no args
    checked = time.perf_counter_ns()
    print(json.dumps({"open_us": (loaded - start) / 1000,
                      "total_us": (checked - start) / 1000, "abi": versions}))


def dependencies(out: Path) -> dict:
    """Compare package/version pairs in the normal Windows edges, not linked code."""
    def packages(src: Path) -> set[str]:
        rows = subprocess.check_output(
            ["cargo", "tree", "--target", TARGET, "--frozen", "--edges", "normal",
             "--prefix", "none", "--format", "{p}"], cwd=src, encoding="utf-8")
        return {" ".join(row.split()[:2]) for row in rows.splitlines()}

    trees = {name: packages(NATIVE / name) for name in members()}
    split = set.union(*trees.values())
    combined = packages(out / "umbrella")
    return {
        "per_crate": {name: len(tree) for name, tree in trees.items()},
        "split_unique": len(split),
        "umbrella_unique": len(combined),
        "only_split": sorted(split - combined),
        "only_umbrella": sorted(combined - split),
    }


def probe(out: Path) -> None:
    sizes = json.loads((out / "build.json").read_text(encoding="utf-8"))
    for name in [*members(), "fushi_ios_umbrella"]:
        if Path(dll(out, name)).stat().st_size != sizes[name]["bytes"]:
            raise ValueError(f"Size mismatch: {name}")
    # Verify every bound name before the timed runs, including desktop plugins.
    crates = members()
    umbrella = ctypes.CDLL(dll(out, "fushi_ios_umbrella"))
    versions = {}
    counts = {}
    # The unmodified members may still emit cdylibs during the aggregate build.
    # Share its lock and profile for a secondary size comparison when available.
    intermediates = {}
    deps = Path(dll(out, "fushi_ios_umbrella")).parent / "deps"
    for name, crate in crates.items():
        split = ctypes.CDLL(dll(out, name))
        expected = native_crates.abi_expected_set(ROOT, crate)
        intermediate = deps / (name + ".dll")
        libs = [split, umbrella]
        if intermediate.is_file():
            intermediates[name] = intermediate.stat().st_size
            libs.append(ctypes.CDLL(str(intermediate)))
        for lib in libs:
            for symbol in expected:
                getattr(lib, symbol)
        counts[name] = len(expected)
        symbol = crate.abi_symbol
        versions[symbol] = getattr(split, symbol)()
        if any(getattr(lib, symbol)() != versions[symbol] for lib in libs[1:]):
            raise ValueError(f"ABI mismatch: {name}")

    cases = scenarios(out)
    samples = {case: [] for case in cases}
    for i in range(40):
        order = list(cases)
        offset = i % len(order)
        for case in order[offset:] + order[:offset]:
            paths = cases[case]
            result = json.loads(subprocess.check_output(
                [sys.executable, __file__, "--child", str(out), case]))
            expected = {s: versions[s] for group in paths.values() for s in group}
            if result.pop("abi") != expected:
                raise ValueError(f"ABI mismatch: {case}")
            samples[case].append(result)
    summary = {}
    for case, rows in samples.items():
        summary[case] = {}
        for key in ("open_us", "total_us"):
            values = sorted(row[key] for row in rows)
            summary[case][key] = {"median": statistics.median(values),
                                  "p95": values[math.ceil(0.95 * len(values)) - 1]}
    result = {"bindings": counts, "abi": versions, "summary": summary,
              "intermediate_dll_bytes": intermediates}
    print(json.dumps(result, indent=2))
    result["dependencies"] = dependencies(out)
    result["samples"] = samples
    (out / "probe.json").write_text(json.dumps(result, indent=2), encoding="utf-8")


if __name__ == "__main__":
    if len(sys.argv) >= 3 and sys.argv[1] in ("--child", "--probe"):
        work = Path(sys.argv[2]).resolve()
        if work.parent != ROOT / "build" or not work.name.startswith("p4-"):
            raise SystemExit("Use the p4-* folder printed by this script")
        if sys.argv[1] == "--probe" and len(sys.argv) == 3:
            probe(work)
        elif sys.argv[1] == "--child" and len(sys.argv) == 4:
            child(work, sys.argv[3])
        else:
            raise SystemExit("Unexpected arguments")
    elif len(sys.argv) == 1 and sys.platform == "win32":
        (ROOT / "build").mkdir(exist_ok=True)
        work = Path(tempfile.mkdtemp(prefix="p4-", dir=ROOT / "build"))
        print(work, flush=True)
        measure(work)
    else:
        raise SystemExit("Run on Windows x64: native_cdylib_eval.py [--probe OUTPUT_DIR]")
