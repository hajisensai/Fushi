"""Exact per-crate host binary reuse inside one runner/toolchain namespace."""
import hashlib
import json
import os
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tool"))
import native_crates as registry


COMMON = (
    "native/crates.json", "tool/native_crates.py", "tool/native_atomic.ps1",
    ".github/actions/host-test-libs", ".github/actions/setup-fushi-rust",
    ".cargo", "rust-toolchain.toml", "tool/vendored_binaries.json",
)
ENV = ("ImageOS", "ImageVersion", "RUNNER_ARCH", "CC", "CXX", "CFLAGS",
       "CXXFLAGS", "RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS")
RECEIPT = ".host-libraries.json"


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()


def plan(root, platform, pin, env):
    if not pin or not all(env.get(k) for k in ("ImageOS", "ImageVersion", "RUNNER_ARCH")):
        raise ValueError("missing host toolchain identity")
    common = registry.tree_key(root, COMMON, strict=True)
    identity = digest([platform, pin, common, {k: env.get(k, "") for k in ENV}])
    prefix = f"host-test-build-v2-{platform}-{identity}-"
    crates = registry.load(root)
    entries = {}
    for crate, plain, loaded in registry.host_test_libs(crates, platform, server=False):
        source = registry.crate_key(root, crates, crate, with_features=True)
        paths = list(dict.fromkeys([plain, loaded]))
        entries[crate.name] = {
            "key": digest([identity, crate.name, source, paths]),
            "paths": paths, "server": crate.server, "language": crate.language,
        }
    if not entries:
        raise ValueError("empty host library registry")
    return prefix, entries


def checksums(directory, paths):
    result = {}
    for path in paths:
        lib = directory / path
        if lib.is_symlink() or not lib.is_file() or not lib.stat().st_size:
            raise ValueError(f"invalid host library: {path}")
        result[path] = hashlib.sha256(lib.read_bytes()).hexdigest()
    return result


def record(directory, entries):
    # Called only after the build, upload and feature/ABI validation. This
    # metadata stays in the cache, not in the unit-test workflow artifact.
    receipt = {
        name: {"key": entry["key"], "sha256": checksums(directory, entry["paths"])}
        for name, entry in entries.items()
    }
    (directory / RECEIPT).write_text(json.dumps(receipt, sort_keys=True), encoding="utf8")


def hits(directory, entries):
    # A prefix match is just a candidate. Paths always come from the current
    # registry, never from the restored receipt. Both variants must match.
    receipt = directory / RECEIPT
    if receipt.is_symlink() or not receipt.is_file():
        return []
    try:
        data = json.loads(receipt.read_text(encoding="utf8"))
    except (OSError, ValueError):
        return []
    if not isinstance(data, dict):
        return []
    result = []
    for name, entry in entries.items():
        saved = data.get(name)
        if not isinstance(saved, dict) or saved.get("key") != entry["key"]:
            continue
        try:
            if saved.get("sha256") == checksums(directory, entry["paths"]):
                result.append(name)
        except (OSError, ValueError):
            pass  # A missing or unreadable pair is rebuilt by the caller.
    return result


def ready_languages(entries, matched):
    missing = {entry["language"] for name, entry in entries.items() if name not in matched}
    return sorted({entry["language"] for entry in entries.values()} - missing)


def partition(crates, platform, part):
    """Use the registry's audit flag and language, never individual crate names."""
    groups = {"audit-cpp": [], "rust": []}
    for crate, plain, loaded in registry.host_test_libs(crates, platform, server=False):
        group = "rust" if crate.language == "rust" and plain == loaded else "audit-cpp"
        groups[group].append((crate.name, plain, loaded))
    if part == "all":
        return all(groups.values()), []
    if part not in groups or not all(groups.values()):
        raise ValueError(f"invalid or empty host library partition: {part}")
    return True, groups[part]


def main(mode, *args):
    if mode == "verify-part":
        from verify_abi import verify_host_test_abis
        platform, part = args
        crates = registry.load(ROOT)
        _, selected = partition(crates, platform, part)
        if not selected:
            raise ValueError("verification requires a nonempty producer partition")
        names = {name for name, _, _ in selected}
        verify_host_test_abis(ROOT, [c for c in crates if c.name in names], platform, server=False)
        return
    if mode == "partition":
        can_split, selected = partition(registry.load(ROOT), *args)
        print(f"can_split={str(can_split).lower()}")
        print("selected=" + " ".join(name for name, _, _ in selected))
        print("files=" + " ".join(dict.fromkeys(path for _, p, q in selected for path in (p, q))))
        return
    temp = Path(os.environ["RUNNER_TEMP"])
    directory = temp / "host-test-libs-upload"
    spec = temp / "host-test-libs-plan.json"
    if mode == "plan":
        prefix, entries = plan(ROOT, *args, os.environ)
        spec.write_text(json.dumps(entries), encoding="utf8")
        print(f"cache_key={prefix}{digest(entries)}")
        print(f"cache_prefix={prefix}")
    elif mode == "restore":
        entries = json.loads(spec.read_text(encoding="utf8"))
        if "--server" in args:
            entries = {k: v for k, v in entries.items() if v["server"]}
        matched = hits(directory, entries)
        print(f"Verified {len(matched)}/{len(entries)} host library sets", file=sys.stderr)
        print("crates=" + " ".join(matched))
        for language in ready_languages(entries, matched):
            print(f"{language}_ready=true")
        if matched and len(matched) == len(entries):
            print("ready=true")
    elif mode == "record":
        record(directory, json.loads(spec.read_text(encoding="utf8")))
    else:
        raise ValueError(mode)


if __name__ == "__main__":
    main(*sys.argv[1:])
