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


def registry() -> list[native_crates.Crate]:
    return native_crates.load(ROOT)


def aggregate() -> native_crates.Crate:
    """The one registry entry that links the others into a single library."""
    found = [c for c in registry() if c.aggregate]
    if len(found) != 1:
        raise ValueError("Expected exactly one aggregate library in native/crates.json")
    return found[0]


def members() -> dict[str, native_crates.Crate]:
    """Windows members packaged by the app; they must equal the aggregate's members."""
    crates = registry()
    desktop = {
        c.name: c for c in crates
        if c.language == "rust" and c.dart_package
        and c.platforms["windows"].bundled_by == "app"
    }
    linked = {c.name for c in native_crates.aggregate_members(crates, aggregate())}
    if set(desktop) != linked:
        raise ValueError("Revisit desktop/aggregate parity: " + str(set(desktop) ^ linked))
    return desktop


def prepare(out: Path) -> Path:
    """Write a desktop copy of the aggregate: every member by path, default features on.

    The manifest is generated from the registry. The checked-in aggregate only supplies
    the lock, the re-export source and the release profile (everything from `[profile`).
    """
    agg = aggregate()
    src_dir = NATIVE / agg.name
    umbrella = out / "umbrella"
    umbrella.mkdir()
    shutil.copytree(src_dir / "src", umbrella / "src")
    shutil.copyfile(src_dir / "Cargo.lock", umbrella / "Cargo.lock")
    original = (src_dir / "Cargo.toml").read_text(encoding="utf-8")
    profiles = original[original.index("[profile"):]
    deps = "".join(f'{name} = {{ path = "{(NATIVE / name).as_posix()}" }}\n'
                   for name in members())
    text = (f'[package]\nname = "{agg.name}"\nversion = "0.1.0"\nedition = "2021"\n'
            f'publish = false\n\n[lib]\ncrate-type = ["cdylib"]\n\n'
            f'[dependencies]\n{deps}\n{profiles}')
    config = tomllib.loads(text)
    if set(config["dependencies"]) != set(members()):
        raise ValueError("Generated manifest lost a member")
    (umbrella / "Cargo.toml").write_text(text, encoding="utf-8")
    # Resolve plugin-only dependencies from the local Cargo cache before timing.
    subprocess.run(["cargo", "metadata", "--offline", "--format-version", "1",
                    "--filter-platform", TARGET], cwd=umbrella, check=True,
                   stdout=subprocess.DEVNULL)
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
    for name in [*members(), aggregate().name]:
        src = umbrella if name == aggregate().name else NATIVE / name
        target = out / name
        # Same command for every library so the cold-build times are comparable.
        args = ["rustc", "--lib", "--crate-type", "cdylib"]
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
    combined = dll(out, aggregate().name)
    first = next(iter(crates))  # registry order: the first member stands for "one library only"
    return {
        "split_all": {dll(out, n): [c.abi_symbol] for n, c in crates.items()},
        "umbrella_all": {combined: [c.abi_symbol for c in crates.values()]},
        "split_first": {dll(out, first): [crates[first].abi_symbol]},
        "umbrella_first": {combined: [crates[first].abi_symbol]},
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
    for name in [*members(), aggregate().name]:
        if Path(dll(out, name)).stat().st_size != sizes[name]["bytes"]:
            raise ValueError(f"Size mismatch: {name}")
    # Verify every bound name before the timed runs, including desktop plugins.
    crates = members()
    umbrella = ctypes.CDLL(dll(out, aggregate().name))
    versions = {}
    counts = {}
    # The unmodified members may still emit cdylibs during the aggregate build.
    # Share its lock and profile for a secondary size comparison when available.
    intermediates = {}
    deps = Path(dll(out, aggregate().name)).parent / "deps"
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
