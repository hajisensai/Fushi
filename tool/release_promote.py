#!/usr/bin/env python3
"""Turns the finished develop packages of this commit into a beta or a formal release.

Every push to develop already compiles all platforms. A release of the same commit differs
in its version name only, so the build job of a platform first asks this script for those
packages and compiles only when it gets none:

    release_promote.py <windows|macos|ios|linux|android> --version <name> --sequence <n>

Writes hit=true / hit=false to $GITHUB_OUTPUT. With hit=true the files are where the compile
steps would have left them, renamed (tool/release_relabel.py) and not signed yet: signing,
notarization, packaging and their checks are the same steps as after a compile.

What is accepted: artifacts of a run of this repository's own workflow file, started by a push
to develop (never a pull request or a fork), of exactly this commit, whose job for the
platform succeeded, with the digest GitHub recorded. Anything else, any error included, is
hit=false: the release is compiled as before. Whether the commit may be published at all
is not decided here but by the release gate (tool/release_gate.py), which both ways pass.

    release_promote.py latest

Prints the newest commit of develop that carries release-gate=success and has the packages
of every platform.

Environment: GITHUB_REPOSITORY, GITHUB_SHA, GH_TOKEN (gh), RUNNER_TEMP. Tests: tool/release_promote_test.py.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import zipfile
from typing import Any, Callable, Dict, List, NamedTuple, Sequence

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release_gate
import release_relabel as relabel
from release_relabel import RelabelError

ROOT = Path(__file__).resolve().parents[1]
Api = Callable[[str], Any]


class Source(NamedTuple):
    workflow: str
    jobs: Sequence[str]
    # Formatted with sha.
    artifacts: Sequence[str]


DESKTOP = "release-desktop.yml"
SOURCES: Dict[str, Sequence[Source]] = {
    "windows": (Source(DESKTOP, ("windows / windows",), ("release-tree-windows",)),),
    "macos": (Source(DESKTOP, ("macos / macos",), ("desktop-artifacts-macos",)),),
    "linux": (Source(DESKTOP, ("linux / linux",), ("desktop-artifacts-linux",)),),
    # `testflight`: App Store Connect takes one build number once, and the number is the
    # commit's. A promoted release uploads nothing there, so the develop run has to have.
    "ios": (Source(DESKTOP, ("ios / ios", "testflight"), ("desktop-artifacts-ios",)),),
    # The debug package is arm64 only; the other ABIs are compiled for this purpose.
    "android": (Source("release.yml", ("build / build",), ("fushi-debug-apk-{sha}",)),
                Source("android-candidates.yml", ("build / build",), ("fushi-apk-candidates-{sha}",))),
}
# ABI -> what Flutter adds to the version code of a --split-per-abi build, and where the develop
# build has the APK. arm64 is the debug package itself, built without a split (offset 0).
ANDROID_ABIS = {"armeabi-v7a": 1, "arm64-v8a": 2, "x86_64": 3}


class NotPromotable(Exception):
    """Why this release has to be compiled."""


def find_artifacts(api: Api, repo: str, sha: str, source: Source) -> List[Dict[str, Any]]:
    """The artifacts of the one trusted run, or NotPromotable."""
    runs = api(f"repos/{repo}/actions/workflows/{source.workflow}/runs"
               f"?event=push&branch=develop&head_sha={sha}&per_page=100")["workflow_runs"]
    why = "no develop run of this commit"
    for run in runs:
        # The query is a filter, this is the check.
        if not (run["event"] == "push" and run["head_branch"] == "develop" and run["head_sha"] == sha
                and run["path"] == f".github/workflows/{source.workflow}"
                and run["repository"]["full_name"] == repo
                and run["head_repository"]["id"] == run["repository"]["id"]):
            continue
        jobs = api(f"repos/{repo}/actions/runs/{run['id']}/jobs?per_page=100")["jobs"]
        green = {j["name"] for j in jobs if j["conclusion"] == "success"}
        missing = [name for name in source.jobs if name not in green]
        if missing:
            why = f"run {run['id']}: not green: {', '.join(missing)}"
            continue
        listed = api(f"repos/{repo}/actions/runs/{run['id']}/artifacts?per_page=100")["artifacts"]
        found = []
        for name in source.artifacts:
            name = name.format(sha=sha)
            match = [a for a in listed if a["name"] == name and not a["expired"]
                     and a["workflow_run"]["id"] == run["id"] and a["workflow_run"]["head_sha"] == sha
                     and re.fullmatch(r"sha256:[0-9a-f]{64}", a.get("digest") or "")]
            if len(match) != 1:
                why = f"run {run['id']}: {len(match)} usable artifacts named {name}"
                break
            found.append(match[0])
        else:
            return found
    raise NotPromotable(why)


def gh_download(repo: str, artifact: Dict[str, Any], target: Path) -> None:
    with open(target, "wb") as out:
        subprocess.run(["gh", "api", f"repos/{repo}/actions/artifacts/{artifact['id']}/zip"],
                       check=True, stdout=out, timeout=1800)


def unpack(archive: Path, artifact: Dict[str, Any], target: Path) -> None:
    digest = hashlib.sha256()
    with open(archive, "rb") as data:
        for block in iter(lambda: data.read(1 << 20), b""):
            digest.update(block)
    if f"sha256:{digest.hexdigest()}" != artifact["digest"]:
        raise NotPromotable(f"artifact {artifact['id']} does not have the recorded digest")
    with zipfile.ZipFile(archive) as z:
        for name in z.namelist():
            if name.startswith(("/", "\\")) or ".." in Path(name).parts or ":" in name:
                raise NotPromotable(f"artifact {artifact['id']}: unsafe path {name}")
        z.extractall(target)
    archive.unlink()


def one(folder: Path, name: str) -> Path:
    path = folder / name
    if not path.is_file():
        raise NotPromotable(f"{name} is not in the develop artifact: {sorted(p.name for p in folder.iterdir())}")
    return path


class Release(NamedTuple):
    old: str
    new: str
    sequence: int


def _replace(source: Path, target: Path) -> None:
    if target.is_dir():
        shutil.rmtree(target)
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.move(str(source), str(target))


def promote_windows(r: Release, got: Path, out: Path) -> None:
    relabel.relabel_tree(got, r.old, r.new)
    exe = one(got, "fushi.exe")
    exe.write_bytes(relabel.relabel_exe(
        exe.read_bytes(), f"{r.old}+{r.sequence}", f"{r.new}+{r.sequence}"))
    if os.name == "nt":
        # Read back the way the app and the Explorer do.
        script = "$v = (Get-Item -LiteralPath $env:PROMOTED_EXE).VersionInfo; $v.FileVersion + '|' + $v.ProductVersion"
        said = subprocess.run(["powershell", "-NoProfile", "-Command", script], check=True, capture_output=True,
                              text=True, env=dict(os.environ, PROMOTED_EXE=str(exe))).stdout.strip()
        if [part.strip() for part in said.split("|")] != [f"{r.new}+{r.sequence}"] * 2:
            raise NotPromotable(f"fushi.exe calls itself {said}")
    _replace(got, out / "fushi/build/windows/x64/runner/Release")


def promote_macos(r: Release, got: Path, out: Path) -> None:
    app = got / "app"
    # ditto keeps links, modes and extended attributes as the packing step wrote them.
    subprocess.run(["ditto", "-x", "-k", str(one(got, f"fushi-{r.old}-macos-arm64.zip")), str(app)], check=True)
    bundle = app / "fushi.app"
    relabel.relabel_tree(bundle, r.old, r.new)
    plist = one(bundle / "Contents", "Info.plist")
    plist.write_bytes(relabel.relabel_plist(plist.read_bytes(), r.old, r.new))
    # The stapled notarization ticket belongs to the old signature.
    (bundle / "Contents/CodeResources").unlink(missing_ok=True)
    _replace(bundle, out / "fushi/build/macos/Build/Products/Release/fushi.app")


def promote_ios(r: Release, got: Path, out: Path) -> None:
    ipa = got / f"fushi-{r.new}-ios.ipa"
    relabel.relabel_zip(one(got, f"fushi-{r.old}-ios.ipa"), ipa, r.old, r.new)
    _replace(ipa, out / "fushi/build/release-artifacts" / ipa.name)


def promote_linux(r: Release, got: Path, out: Path) -> None:
    bundle = got / f"fushi-{r.new}-linux-x64.tar.gz"
    relabel.relabel_tar(one(got, f"fushi-{r.old}-linux-x64.tar.gz"), bundle, r.old, r.new)
    _replace(bundle, out / "build/linux-dist" / bundle.name)


def android_version_code(sequence: int, offset: int) -> int:
    """fushi/android/app/build.gradle; tool/release_promote_test.py compares the two."""
    return 1_000_000_000 + 100 * sequence + offset


def build_tools() -> Path:
    versions = [p for p in (Path(os.environ["ANDROID_HOME"]) / "build-tools").iterdir()
                if re.fullmatch(r"[0-9]+(\.[0-9]+)*", p.name)]
    return max(versions, key=lambda p: [int(n) for n in p.name.split(".")])


def align_and_check(apk: Path, target: Path, name: str, code: int) -> None:
    tools = build_tools()
    # 16 KB pages for the libraries, as Gradle packs them. Signing comes after this.
    subprocess.run([str(tools / "zipalign"), "-f", "-P", "16", "4", str(apk), str(target)], check=True)
    badging = subprocess.run([str(tools / "aapt2"), "dump", "badging", str(target)], check=True,
                             capture_output=True, text=True, encoding="utf-8").stdout
    if f"versionCode='{code}' versionName='{name}'" not in badging.splitlines()[0]:
        raise NotPromotable(f"{target.name} calls itself {badging.splitlines()[0]}")


def promote_android(r: Release, got: Path, out: Path) -> None:
    apks = got / "apks"
    apks.mkdir()
    for abi, offset in ANDROID_ABIS.items():
        if abi == "arm64-v8a":
            debug = [p for p in got.glob("fushi-*-debug.apk") if p.name.startswith(f"fushi-{r.old}-")]
            if len(debug) != 1:
                raise NotPromotable(f"{len(debug)} debug APKs of {r.old}")
            source, built = debug[0], 0
        else:
            source, built = one(got, f"app-{abi}-release.apk"), offset
        with zipfile.ZipFile(source) as apk:
            abis = {n.split("/")[1] for n in apk.namelist() if n.startswith("lib/")}
        if abis != {abi}:
            raise NotPromotable(f"{source.name} carries {sorted(abis)}, expected {abi}")
        code = android_version_code(r.sequence, offset)
        loose = got / "loose.apk"
        relabel.relabel_apk(source, loose, r.old, r.new, android_version_code(r.sequence, built), code)
        align_and_check(loose, apks / f"app-{abi}-release.apk", r.new, code)
    _replace(apks, out / "fushi/build/app/outputs/flutter-apk")


PROMOTE = {"windows": promote_windows, "macos": promote_macos, "ios": promote_ios,
           "linux": promote_linux, "android": promote_android}


def released_as(version: str, sequence: int) -> Release:
    pubspec = (ROOT / "fushi/pubspec.yaml").read_text(encoding="utf-8")
    base = re.search(r"^version:\s*([0-9.]+)", pubspec, re.M)
    if base is None or version not in (base[1], f"{base[1]}-beta.{sequence}"):
        # A tag of its own: the numeric version fields are not those of the develop build.
        raise NotPromotable(f"{version} is not the beta or formal name of this commit")
    return Release(f"{base[1]}-debug.{sequence}", version, sequence)


def promote(platform: str, version: str, sequence: int, repo: str, sha: str, api: Api,
            download: Callable[[str, Dict[str, Any], Path], None], out: Path, temp: Path) -> None:
    release = released_as(version, sequence)
    artifacts = [a for source in SOURCES[platform] for a in find_artifacts(api, repo, sha, source)]
    work = Path(tempfile.mkdtemp(prefix="promote-", dir=temp))
    try:
        got = work / "got"
        for artifact in artifacts:
            print(f"develop artifact {artifact['name']} of run {artifact['workflow_run']['id']}")
            download(repo, artifact, work / "artifact.zip")
            unpack(work / "artifact.zip", artifact, got)
        PROMOTE[platform](release, got, out)
    finally:
        shutil.rmtree(work, ignore_errors=True)


def latest(repo: str, api: Api) -> str:
    for run in api(f"repos/{repo}/actions/workflows/{DESKTOP}/runs?event=push&branch=develop&per_page=50")["workflow_runs"]:
        sha = run["head_sha"]
        if not release_gate.sealed(api, repo, sha):
            continue
        try:
            for source in (s for sources in SOURCES.values() for s in sources):
                find_artifacts(api, repo, sha, source)
        except NotPromotable as why:
            print(f"{sha[:9]} passed the gate, but {why}", file=sys.stderr)
            continue
        return sha
    raise NotPromotable("no recent commit of develop has both the release gate and every package")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("platform", choices=(*PROMOTE, "latest"))
    parser.add_argument("--version")
    parser.add_argument("--sequence", type=int)
    args = parser.parse_args()
    repo = os.environ["GITHUB_REPOSITORY"]
    if args.platform == "latest":
        try:
            print(latest(repo, release_gate.gh_api))
            return 0
        except NotPromotable as why:
            print(why, file=sys.stderr)
            return 1
    hit = False
    try:
        promote(args.platform, args.version, args.sequence, repo, os.environ["GITHUB_SHA"],
                release_gate.gh_api, gh_download, ROOT, Path(os.environ["RUNNER_TEMP"]))
        hit = True
        print(f"::notice title=Promoted::{args.platform}: {args.version} is the develop build of this commit")
    except (NotPromotable, RelabelError) as why:
        print(f"::notice title=Compiling::{args.platform}: {why}")
    except (subprocess.SubprocessError, OSError, ValueError, LookupError, TypeError, struct.error,
            tarfile.TarError, zipfile.BadZipFile) as error:
        # The develop packages are a shortcut. Whatever is wrong with them, compiling is right.
        print(f"::warning title=Compiling::{args.platform}: cannot use the develop packages: {error!r}")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.write(f"hit={'true' if hit else 'false'}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
