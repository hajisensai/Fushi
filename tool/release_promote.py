#!/usr/bin/env python3
"""Turns finished packages of this commit into a beta or a formal release.

A release differs from another build of its commit in the version name only, so the build job
of a platform first asks this script for such a build and compiles only when it gets none:

    release_promote.py <windows|macos|ios|linux|android[-<abi>]> --version <name> --sequence <n>

Writes hit=true / hit=false to $GITHUB_OUTPUT. With hit=true the files are where the compile
steps would have left them, renamed (tool/release_relabel.py) and not signed yet: signing,
notarization, packaging and their checks are the same steps as after a compile.

Whose packages, in this order:

  * for a formal release, the beta of this commit: what people tried out is what goes out, and
    while a beta is tried out pushes to develop build nothing (FUSHI_PAUSE_DEBUG_RELEASE);
  * the debug build that the push of this commit to develop made.

What is accepted: artifacts of a run of this repository's own workflow file (never a pull
request or a fork), of exactly this commit, whose job for the platform succeeded, with the digest
GitHub recorded. A beta run has to be over, green and published as well. That it is one is read
from its title: GitHub makes that of the `run-name` in the workflow file of the commit itself, and
only who may start workflows here can make a run of a `workflow_dispatch`. It is dispatched on
develop or on the ship- tag of the commit (fushi/tool/cloud_release.dart); another ref has caches
of its own, which its builds may have used. Anything else, any error included, is hit=false: the
release is compiled as before. Whether the commit may be published at all is not decided here but
by the release gate (tool/release_gate.py), which both ways pass.

The symbols of those packages come along and are put where a compile leaves them, so that the
release stores them for as long as its own; packages without them are not taken.

App Store Connect takes one build number once, and the number is the commit's. For ios the
script writes testflight=true when a run of this commit uploaded it: a release does not upload
again, compiled or not. Until then there is a build to upload, which a promoted package is not.

    release_promote.py ready <sha> --channel <beta|formal>

Prints what fushi/tool/cloud_release.dart chooses a commit by, as JSON: "gate" is passed, red
(no release.yml run of it can pass any more) or open; "packages" says why it would have to be
compiled, empty when every platform can be promoted. The two Android ABIs that only releases
have do not count: a beta compiles them in any case.

Environment: GITHUB_REPOSITORY, GITHUB_SHA, GH_TOKEN (gh), RUNNER_TEMP. Tests: tool/release_promote_test.py.
"""
import argparse
import functools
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
from typing import Any, Callable, Dict, List, NamedTuple, Sequence, Set

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release_gate
import release_relabel as relabel
from release_relabel import RelabelError

ROOT = Path(__file__).resolve().parents[1]
Api = Callable[[str], Any]


class Source(NamedTuple):
    workflow: str
    job: str
    # Formatted with sha and sequence. The package, then its symbols.
    artifacts: Sequence[str]


DESKTOP = "release-desktop.yml"
# A develop build is arm64 only; a release has an APK for each of these, of a job of its own.
# What Flutter adds to the version code of the APK of a --split-per-abi build.
ABI_OFFSET = {"armeabi-v7a": 1, "arm64-v8a": 2, "x86_64": 3}
EVERYWHERE: Dict[str, Source] = {
    "windows": Source(DESKTOP, "windows / windows",
                      ("desktop-artifacts-windows", "windows-dart-symbols-{sequence}")),
    "macos": Source(DESKTOP, "macos / macos", ("desktop-artifacts-macos",)),
    "linux": Source(DESKTOP, "linux / linux", ("desktop-artifacts-linux",)),
    "ios": Source(DESKTOP, "ios / ios", ("desktop-artifacts-ios",)),
}
PUSH: Dict[str, Source] = {
    **EVERYWHERE,
    "android": Source("release.yml", "build (combined) / build",
                      ("fushi-debug-apk-{sha}", "android-dart-symbols-{sequence}")),
}
BETA: Dict[str, Source] = {
    **EVERYWHERE,
    "android": Source("release.yml", "build (combined) / build",
                      ("fushi-beta-apk-{sha}", "android-dart-symbols-{sequence}")),
    "android-armeabi-v7a": Source("release.yml", "build (armeabi-v7a) / build",
                                  ("fushi-beta-apk-{sha}-armeabi-v7a", "android-dart-symbols-{sequence}-armeabi-v7a")),
    "android-x86_64": Source("release.yml", "build (x86_64) / build",
                             ("fushi-beta-apk-{sha}-x86_64", "android-dart-symbols-{sequence}-x86_64")),
}
# What publishes, in each workflow.
PUBLISH = {"release.yml": "publish-android", DESKTOP: "publish"}
TESTFLIGHT = "testflight"
SYMBOLS = {"windows": "fushi/build/windows-dart-symbols", "android": "fushi/build/android-dart-symbols"}


class NotPromotable(Exception):
    """Why this release has to be compiled."""


def runs_of(api: Api, repo: str, sha: str, workflow: str, query: str) -> List[Dict[str, Any]]:
    """The runs of this repository's own [workflow] for exactly this commit, newest first."""
    runs = api(f"repos/{repo}/actions/workflows/{workflow}/runs?{query}head_sha={sha}&per_page=100")["workflow_runs"]
    # The query is a filter, this is the check.
    return [run for run in runs
            if run["head_sha"] == sha and run["path"] == f".github/workflows/{workflow}"
            and run["repository"]["full_name"] == repo
            and run["head_repository"]["id"] == run["repository"]["id"]]


def green_jobs(api: Api, repo: str, run: Dict[str, Any]) -> Set[str]:
    jobs = api(f"repos/{repo}/actions/runs/{run['id']}/jobs?per_page=100")["jobs"]
    return {j["name"] for j in jobs if j["conclusion"] == "success"}


def push_runs(api: Api, repo: str, sha: str, workflow: str) -> List[Dict[str, Any]]:
    return [run for run in runs_of(api, repo, sha, workflow, "event=push&branch=develop&")
            if run["event"] == "push" and run["head_branch"] == "develop"]


def beta_runs(api: Api, repo: str, sha: str, workflow: str) -> List[Dict[str, Any]]:
    """Those that published the beta of this commit."""
    return [run for run in runs_of(api, repo, sha, workflow, "event=workflow_dispatch&")
            if run["event"] == "workflow_dispatch" and run["display_title"] == "Release beta"
            and run["head_branch"] in ("develop", f"ship-{sha[:12]}")
            and run["status"] == "completed" and run["conclusion"] == "success"
            and PUBLISH[workflow] in green_jobs(api, repo, run)]


class Origin(NamedTuple):
    """Where finished packages of a commit come from."""
    channel: str
    runs: Callable[[Api, str, str, str], List[Dict[str, Any]]]
    sources: Dict[str, Source]


ORIGINS = (Origin("beta", beta_runs, BETA), Origin("debug", push_runs, PUSH))


def origins(formal: bool) -> Sequence[Origin]:
    return ORIGINS if formal else ORIGINS[1:]


def on_testflight(api: Api, repo: str, sha: str) -> bool:
    """App Store Connect has the build of this commit, of whatever run."""
    return any(TESTFLIGHT in green_jobs(api, repo, run) for run in runs_of(api, repo, sha, DESKTOP, ""))


def find_artifacts(api: Api, repo: str, sha: str, sequence: int, platform: str, origin: Origin) -> List[Dict[str, Any]]:
    """The artifacts of the one trusted run, or NotPromotable."""
    source = origin.sources.get(platform)
    if source is None:
        raise NotPromotable(f"a {origin.channel} build does not have it")
    why = f"no {origin.channel} run of this commit"
    for run in origin.runs(api, repo, sha, source.workflow):
        if source.job not in green_jobs(api, repo, run):
            why = f"run {run['id']}: not green: {source.job}"
            continue
        listed = api(f"repos/{repo}/actions/runs/{run['id']}/artifacts?per_page=100")["artifacts"]
        found = []
        for name in source.artifacts:
            name = name.format(sha=sha, sequence=sequence)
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
        raise NotPromotable(f"{name} is not in the artifact: {sorted(p.name for p in folder.iterdir())}")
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


def uninstall_key() -> str:
    """FushiUninstallKey() of fushi.iss: Inno reads `{{` as one brace and `}}` as two."""
    script = (ROOT / "fushi/windows/installer/fushi.iss").read_text(encoding="utf-8")
    app = re.search(r"^AppId=\{(\{[0-9A-F-]+\}\})\s*$", script, re.M)
    if app is None:
        raise NotPromotable("fushi.iss has another kind of AppId")
    return "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\" + app[1] + "_is1"


def install(setup: Path, tree: Path) -> None:
    """The directory an installer was made of: nothing else unpacks one of Inno Setup."""
    # Waits for the installer only. /FUSHINORELAUNCH: the app does not start and writes nothing.
    subprocess.run([str(setup), "/VERYSILENT", "/SP-", "/SUPPRESSMSGBOXES", "/NORESTART", "/NOICONS",
                    "/FUSHINORELAUNCH", f"/DIR={tree}"], check=True, timeout=600)
    # A later step installs the finished package: that has to be a first installation.
    subprocess.run(["reg", "delete", uninstall_key(), "/f"], check=True, timeout=60)


def promote_windows(r: Release, got: Path, out: Path) -> None:
    tree = got / "tree"
    install(one(got, f"fushi-{r.old}-windows-setup.exe"), tree)
    # Written by the installation, not part of the package.
    for made in (*tree.glob("unins*"), tree / "data_root.bootstrap"):
        made.unlink(missing_ok=True)
    got = tree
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
    # An extension of another version than its app is not loaded.
    for contents in (bundle / "Contents", *sorted(bundle.glob("Contents/PlugIns/*.appex/Contents"))):
        plist = one(contents, "Info.plist")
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


def promote_android(r: Release, got: Path, out: Path, abi: str = "arm64-v8a") -> None:
    # The debug build is not split by ABI: no offset, and the commit in its name.
    split = "-debug." not in r.old
    found = [p for p in got.glob("*.apk") if p.name.startswith(f"fushi-{r.old}-")
             and (p.name == f"fushi-{r.old}-{abi}.apk" if split else p.name.endswith("-debug.apk"))]
    if len(found) != 1:
        raise NotPromotable(f"{len(found)} {abi} APKs of {r.old}")
    with zipfile.ZipFile(found[0]) as apk:
        abis = {n.split("/")[1] for n in apk.namelist() if n.startswith("lib/")}
    if abis != {abi}:
        raise NotPromotable(f"{found[0].name} carries {sorted(abis)}, expected {abi}")
    apks = got / "apks"
    apks.mkdir()
    code = android_version_code(r.sequence, ABI_OFFSET[abi])
    loose = got / "loose.apk"
    relabel.relabel_apk(found[0], loose, r.old, r.new, code if split else android_version_code(r.sequence, 0), code)
    align_and_check(loose, apks / f"app-{abi}-release.apk", r.new, code)
    _replace(apks, out / "fushi/build/app/outputs/flutter-apk")


PROMOTE = {"windows": promote_windows, "macos": promote_macos, "ios": promote_ios,
           "linux": promote_linux, "android": promote_android,
           **{f"android-{abi}": functools.partial(promote_android, abi=abi) for abi in ("armeabi-v7a", "x86_64")}}


def base_version(version: str, sequence: int) -> str:
    """The version number without the channel; [version] is the beta or formal name of this commit."""
    pubspec = (ROOT / "fushi/pubspec.yaml").read_text(encoding="utf-8")
    base = re.search(r"^version:\s*([0-9.]+)", pubspec, re.M)
    if base is None or version not in (base[1], f"{base[1]}-beta.{sequence}"):
        # A tag of its own: the numeric version fields are not those of the earlier build.
        raise NotPromotable(f"{version} is not the beta or formal name of this commit")
    return base[1]


def promote(platform: str, version: str, sequence: int, repo: str, sha: str, api: Api,
            download: Callable[[str, Dict[str, Any], Path], None], out: Path, temp: Path) -> str:
    """Returns the channel whose packages were taken."""
    base = base_version(version, sequence)
    if platform == "ios" and not on_testflight(api, repo, sha):
        raise NotPromotable("TestFlight does not have the build of this commit yet")
    reasons = []
    for origin in origins(formal=version == base):
        release = Release(f"{base}-{origin.channel}.{sequence}", version, sequence)
        try:
            artifacts = find_artifacts(api, repo, sha, sequence, platform, origin)
            take(platform, release, artifacts, repo, download, out, temp)
            return origin.channel
        except (NotPromotable, RelabelError) as why:
            reasons.append(f"{origin.channel}: {why}")
    raise NotPromotable("; ".join(reasons))


def take(platform: str, release: Release, artifacts: List[Dict[str, Any]], repo: str,
         download: Callable[[str, Dict[str, Any], Path], None], out: Path, temp: Path) -> None:
    work = Path(tempfile.mkdtemp(prefix="fushi_promote_", dir=temp))
    try:
        folders = []
        for artifact in artifacts:
            print(f"artifact {artifact['name']} of run {artifact['workflow_run']['id']}")
            download(repo, artifact, work / "artifact.zip")
            folders.append(work / artifact["name"])
            unpack(work / "artifact.zip", artifact, folders[-1])
        PROMOTE[platform](release, folders[0], out)
        if len(folders) > 1:
            _replace(folders[1], out / SYMBOLS[platform.split("-")[0]])
    finally:
        shutil.rmtree(work, ignore_errors=True)


def gate_of(api: Api, repo: str, sha: str) -> str:
    if release_gate.sealed(api, repo, sha):
        return "passed"
    red = False
    for run in api(f"repos/{repo}/actions/workflows/release.yml/runs?head_sha={sha}&per_page=100")["workflow_runs"]:
        jobs = api(f"repos/{repo}/actions/runs/{run['id']}/jobs?per_page=100")["jobs"]
        # What mark-publishable needs (release.yml).
        if any(re.match(r"(build|tests)( |$)", j["name"]) and j["conclusion"] in ("failure", "timed_out") for j in jobs):
            red = True
        elif run["status"] != "completed":
            return "open"
    return "red" if red else "open"


def ready(api: Api, repo: str, sha: str, sequence: int, formal: bool) -> Dict[str, str]:
    # Every platform asks for the same few lists.
    api = functools.lru_cache(maxsize=None)(api)
    missing = "" if on_testflight(api, repo, sha) else "ios: TestFlight does not have the build of this commit yet"
    for platform in PUSH:
        reasons = []
        for origin in origins(formal):
            try:
                find_artifacts(api, repo, sha, sequence, platform, origin)
                break
            except NotPromotable as why:
                reasons.append(f"{origin.channel}: {why}")
        else:
            missing = f"{platform}: {'; '.join(reasons)}"
            break
    return {"gate": gate_of(api, repo, sha), "packages": missing}


def sequence_of(sha: str) -> int:
    """tool/release_sequence.sh at [sha]; tool/release_promote_test.py compares the two."""
    count = subprocess.run(["git", "rev-list", "--count", sha], check=True, capture_output=True, text=True, cwd=ROOT)
    return int(count.stdout) + 2200


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("platform", choices=(*PROMOTE, "ready"))
    parser.add_argument("sha", nargs="?")
    parser.add_argument("--version")
    parser.add_argument("--sequence", type=int)
    parser.add_argument("--channel", choices=("beta", "formal"))
    args = parser.parse_args()
    repo = os.environ["GITHUB_REPOSITORY"]
    if args.platform == "ready":
        if args.sha is None or args.channel is None:
            parser.error("ready takes a commit and --channel")
        shallow = subprocess.run(["git", "rev-parse", "--is-shallow-repository"], check=True,
                                 capture_output=True, text=True, cwd=ROOT).stdout.strip()
        if shallow != "false":
            raise SystemExit("this is a shallow clone: the release sequence counts all commits")
        print(json.dumps(ready(release_gate.gh_api, repo, args.sha, sequence_of(args.sha), args.channel == "formal")))
        return 0
    sha = os.environ["GITHUB_SHA"]
    # The finished packages are a shortcut. (NotImplementedError, of an odd zip, is a RuntimeError.)
    # Whatever is wrong with them, compiling is right.
    trouble = (subprocess.SubprocessError, OSError, ValueError, LookupError, TypeError, RuntimeError, struct.error,
               tarfile.TarError, zipfile.BadZipFile)
    said = {"hit": False}
    if args.platform == "ios":
        try:
            said["testflight"] = on_testflight(release_gate.gh_api, repo, sha)
        except trouble as error:
            # Then it is uploaded: App Store Connect refuses a number that it has.
            said["testflight"] = False
            print(f"::warning title=TestFlight::cannot tell whether it has this build: {error!r}")
    try:
        channel = promote(args.platform, args.version, args.sequence, repo, sha,
                          release_gate.gh_api, gh_download, ROOT, Path(os.environ["RUNNER_TEMP"]))
        said["hit"] = True
        print(f"::notice title=Promoted::{args.platform}: {args.version} is the {channel} build of this commit")
    except NotPromotable as why:
        print(f"::notice title=Compiling::{args.platform}: {why}")
    except trouble as error:
        print(f"::warning title=Compiling::{args.platform}: cannot use the finished packages: {error!r}")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.writelines(f"{key}={'true' if value else 'false'}\n" for key, value in said.items())
    return 0


if __name__ == "__main__":
    sys.exit(main())
