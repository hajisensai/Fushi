"""Only reuse a library whose own inputs match, even on a prefix restore."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tool"))
import native_crates as registry

ABI = "arm64-v8a"


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()


def plan(root, env):
    # Unidentified runner/toolchain: compile normally without reading or writing. What compiles
    # these libraries is the NDK (its revision below) and the pinned Rust, not the image's own
    # compilers, so the image version is not in the key: hosted runners hand out two of them side
    # by side for days, and the reader then misses what the writer saved on the other.
    identity = {k: env.get(k) for k in ("ImageOS", "RUNNER_ARCH", "ANDROID_NDK_LATEST_HOME")}
    if not all(identity.values()):
        return None
    ndk = Path(identity["ANDROID_NDK_LATEST_HOME"]) / "source.properties"
    if not ndk.is_file():
        return None
    identity["ndk"] = ndk.read_text()
    for key in ("CC", "CXX", "CFLAGS", "CXXFLAGS", "RUSTFLAGS",
                "CARGO_ENCODED_RUSTFLAGS", "CARGO_BUILD_RUSTFLAGS", "RUSTC_WRAPPER"):
        identity[key] = env.get(key)
    # pins.sh includes cargo-ndk. Include the action and build driver too.
    identity["inputs"] = registry.tree_key(root, [
        ".github/actions/android-native-libs", ".github/actions/setup-fushi-rust",
        "tool/native_crates.py", "native/crates.json", "rust-toolchain.toml",
        ".cargo", "tool/vendored_binaries.json",
    ], strict=False)
    prefix = "android-arm64-v2-" + digest(identity) + "-"
    crates = registry.load(root)
    entries = {}
    for crate in registry.select(crates, android_local=True):
        source = registry.tree_key(root, registry.source_paths(root, crates, crate), strict=True)
        artifact = crate.platforms["android"].artifact
        path = Path(crate.dir, "prebuilt", "android", ABI, artifact).as_posix()
        entries[path] = digest([prefix, path, source])
    if not entries:
        raise ValueError("empty Android registry")
    return prefix, entries


def restore(root, cache, entries):
    hits = 0
    for path, key in entries.items():
        source = cache / key
        checksum = cache / (key + ".sha256")
        if (not source.is_file() or source.is_symlink() or not source.stat().st_size
                or not checksum.is_file() or checksum.is_symlink()):
            continue
        if hashlib.sha256(source.read_bytes()).hexdigest().encode() != checksum.read_bytes():
            print(f"::warning::Invalid Android cache checksum for {path}")
            continue
        dest = root / path
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, dest)
        hits += 1
        print("Reused", path)
    return hits


def stage(root, cache, entries):
    # A prefix hit may contain obsolete outputs. Never carry them into a new key.
    if cache.exists():
        cache.rename(cache.with_name(cache.name + "-previous"))
    cache.mkdir()
    for path, key in entries.items():
        source = root / path
        if source.is_symlink() or not source.is_file() or not source.stat().st_size:
            raise ValueError(f"Missing verified Android library: {path}")
        shutil.copyfile(source, cache / key)
        (cache / (key + ".sha256")).write_text(hashlib.sha256(source.read_bytes()).hexdigest())


def main(mode):
    temp = Path(os.environ["RUNNER_TEMP"])
    cache = temp / "android-arm64-libs"
    manifest = temp / "android-arm64-inputs.json"
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf8") as out:
        if mode == "plan":
            result = plan(ROOT, os.environ)
            if result is not None:
                prefix, entries = result
                manifest.write_text(json.dumps(entries))
                print("prefix=" + prefix, file=out)
                print("key=" + prefix + digest(entries), file=out)
        elif mode == "restore":
            entries = json.loads(manifest.read_text())
            hits = restore(ROOT, cache, entries)
            print(f"Android arm64: {hits}/{len(entries)} libraries reused")
            if hits == len(entries):
                print("complete=true", file=out)
        elif mode == "stage":
            stage(ROOT, cache, json.loads(manifest.read_text()))
        else:
            raise ValueError(mode)


if __name__ == "__main__":
    main(sys.argv[1])
