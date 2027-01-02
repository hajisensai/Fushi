#!/usr/bin/env python3
"""Signs the iOS archive that was compiled without a certificate, and checks what is exported.

A release compiles the app once (`flutter build ipa --no-codesign`, _build-ios.yml). The
side-loading IPA is packed from that archive as it is; the App Store IPA is the same archive,
signed here and then exported by `xcodebuild -exportArchive`. Xcode used to compile the whole app
a second time only to put the signature on it.

`exportArchive` signs every bundle again, and takes the entitlements of each from the signature it
already has. So an archive without signatures would export an app without push, App Group or the
larger memory limit, and say nothing. That is why `sign` puts them on first and `check-ipa` reads
them back from the exported package.

    ios_sign_archive.py sign --archive <xcarchive> --identity <sha1> --keychain <path>
        --team <id> --app <profile> <entitlements> [--extension <bundle id> <profile> <entitlements>]...
        --record <json>
    ios_sign_archive.py check-ipa --record <json> <ipa>

An app extension without an `--extension` of its own is taken out of the archive: it cannot be
signed, and an unsigned one would sink the whole package. The side-loading IPA keeps it.
"""
import argparse
import json
from pathlib import Path, PurePosixPath
import plistlib
import shutil
import subprocess
import sys
import tempfile
from typing import Any, Callable, Dict, List, Optional, Sequence, Tuple

# Which entitlements a signature carries without the app asking: they name the app and its profile,
# and App Store Connect refuses a package without them.
IDENTITY_KEYS = ("application-identifier", "com.apple.developer.team-identifier", "get-task-allow",
                 "beta-reports-active")
NESTED_CODE = (".framework", ".dylib", ".appex", ".xpc", ".bundle")

Run = Callable[[Sequence[str]], bytes]
Signer = Tuple[Path, Path]  # provisioning profile, entitlements


class SignError(Exception):
    pass


def run(command: Sequence[str]) -> bytes:
    done = subprocess.run(list(command), stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    if done.returncode != 0:
        raise SignError(f"{' '.join(command[:2])} failed: {done.stderr.decode(errors='replace').strip()}")
    return done.stdout


def granted(value: Any, grant: Any) -> bool:
    """Whether a profile that holds <grant> covers <value> (a list: every entry; `X.*`: a prefix)."""
    if isinstance(value, list):
        grants = grant if isinstance(grant, list) else [grant]
        return all(any(granted(v, g) for g in grants) for v in value)
    if isinstance(value, str) and isinstance(grant, str) and grant.endswith("*"):
        return value.startswith(grant[:-1])
    return type(value) is type(grant) and value == grant


def signed_entitlements(wanted: Dict[str, Any], profile: Dict[str, Any], bundle_id: str, team: str) -> Dict[str, Any]:
    """What the signature of <bundle_id> must carry, or why it cannot."""
    grants = profile.get("Entitlements") or {}
    expected_id = f"{(profile.get('ApplicationIdentifierPrefix') or [team])[0]}.{bundle_id}"
    if grants.get("application-identifier") != expected_id:
        raise SignError(f"the profile is for {grants.get('application-identifier')}, the bundle is {expected_id}")
    if team not in (profile.get("TeamIdentifier") or []):
        raise SignError(f"the profile of {bundle_id} belongs to another team than {team}")
    for key, value in wanted.items():
        if "$(" in json.dumps(value):
            raise SignError(f"{bundle_id}: {key} still holds a build variable: {value}")
        if key in IDENTITY_KEYS:
            raise SignError(f"{bundle_id}: {key} comes from the profile, not from the entitlements file")
        if key not in grants or not granted(value, grants[key]):
            raise SignError(f"{bundle_id}: the profile does not grant {key} = {value}")
    return {**wanted, **{k: grants[k] for k in IDENTITY_KEYS if k in grants}}


def nested_code(app: Path) -> List[Path]:
    """Everything inside <app> that carries a signature of its own, the innermost first."""
    found = [p for p in app.rglob("*") if p.suffix in NESTED_CODE and not p.is_symlink() and _is_code(p)]
    return sorted(found, key=lambda p: (-len(p.relative_to(app).parts), p.as_posix()))


def _is_code(path: Path) -> bool:
    if path.suffix == ".dylib":
        return path.is_file()
    if not path.is_dir():
        return False
    # A resource bundle has no executable and is sealed by the bundle around it.
    info = path / "Info.plist"
    return path.suffix != ".bundle" or (info.is_file() and "CFBundleExecutable" in plistlib.loads(info.read_bytes()))


def bundle_info(bundle: Path) -> Dict[str, Any]:
    return plistlib.loads((bundle / "Info.plist").read_bytes())


def sign(archive: Path, identity: str, keychain: str, team: str, app_signer: Signer, extensions: Dict[str, Signer],
         call: Run = run) -> Dict[str, Any]:
    apps = sorted((archive / "Products" / "Applications").glob("*.app"))
    if len(apps) != 1:
        raise SignError(f"{archive} holds {len(apps)} apps, expected one")
    app = apps[0]
    left = dict(extensions)
    signers: Dict[Path, Signer] = {app: app_signer}
    for appex in sorted(app.rglob("*.appex")):
        bundle_id = bundle_info(appex)["CFBundleIdentifier"]
        signer = left.pop(bundle_id, None)
        if signer is None:
            print(f"no profile for {bundle_id}: {appex.name} is left out")
            shutil.rmtree(appex)
            shutil.rmtree(archive / "dSYMs" / f"{appex.name}.dSYM", ignore_errors=True)
        else:
            signers[appex] = signer
    if left:
        raise SignError(f"the archive has no extension {', '.join(sorted(left))}")

    bundles: Dict[str, Any] = {}
    command = ["codesign", "--force", "--sign", identity, "--keychain", keychain, "--timestamp=none"]
    with tempfile.TemporaryDirectory() as temp:
        for target in [*nested_code(app), app]:
            entitlements: List[str] = []
            if target in signers:
                profile_path, wanted_path = signers[target]
                info = bundle_info(target)
                carried = signed_entitlements(
                    plistlib.loads(wanted_path.read_bytes()),
                    plistlib.loads(call(["security", "cms", "-D", "-i", str(profile_path)])),
                    info["CFBundleIdentifier"], team)
                shutil.copyfile(profile_path, target / "embedded.mobileprovision")
                expanded = Path(temp) / f"{info['CFBundleIdentifier']}.plist"
                expanded.write_bytes(plistlib.dumps(carried))
                entitlements = ["--generate-entitlement-der", "--entitlements", str(expanded)]
                place = PurePosixPath("Payload") / target.relative_to(app.parent).as_posix()
                bundles[str(place)] = {
                    "entitlements": carried,
                    "version": info["CFBundleShortVersionString"],
                    "build": info["CFBundleVersion"],
                }
            call([*command, *entitlements, str(target)])
    call(["codesign", "--verify", "--deep", "--strict", str(app)])

    # What Xcode writes here when it signs the archive itself; exportArchive reads the team from it.
    info_path = archive / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    info.setdefault("ApplicationProperties", {}).update({"SigningIdentity": identity, "Team": team})
    info_path.write_bytes(plistlib.dumps(info))
    return bundles


def check_ipa(ipa: Path, bundles: Dict[str, Any], call: Run = run) -> None:
    """Fails when the exported package does not carry what the archive was signed with."""
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        # ditto keeps symlinks and modes, which the signature covers.
        call(["ditto", "-x", "-k", str(ipa), str(root)])
        found = {p.relative_to(root).as_posix() for p in [*root.glob("Payload/*.app"), *root.glob("Payload/**/*.appex")]}
        if found != set(bundles):
            raise SignError(f"{ipa.name} holds {sorted(found)}, the archive was signed for {sorted(bundles)}")
        for place, expected in bundles.items():
            bundle = root / place
            call(["codesign", "--verify", "--strict", str(bundle)])
            carried = plistlib.loads(call(["codesign", "-d", "--entitlements", "-", "--xml", str(bundle)]) or plistlib.dumps({}))
            # Xcode may add entries of the profile; it must not drop or change one of ours.
            wrong = {k: v for k, v in expected["entitlements"].items() if carried.get(k) != v}
            if wrong:
                raise SignError(f"{place}: the exported signature lacks {wrong}")
            info = bundle_info(bundle)
            if (info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (expected["version"], expected["build"]):
                raise SignError(f"{place}: exported as {info['CFBundleShortVersionString']} ({info['CFBundleVersion']}), "
                                f"archived as {expected['version']} ({expected['build']})")
            if not (bundle / "embedded.mobileprovision").is_file():
                raise SignError(f"{place}: no provisioning profile")
            print(f"{place}: {expected['version']} ({expected['build']}), {', '.join(sorted(carried))}")


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    modes = parser.add_subparsers(dest="mode", required=True)
    signing = modes.add_parser("sign")
    signing.add_argument("--archive", type=Path, required=True)
    signing.add_argument("--identity", required=True)
    signing.add_argument("--keychain", required=True)
    signing.add_argument("--team", required=True)
    signing.add_argument("--app", nargs=2, type=Path, required=True, metavar=("PROFILE", "ENTITLEMENTS"))
    signing.add_argument("--extension", nargs=3, action="append", default=[],
                         metavar=("BUNDLE_ID", "PROFILE", "ENTITLEMENTS"))
    signing.add_argument("--record", type=Path, required=True)
    checking = modes.add_parser("check-ipa")
    checking.add_argument("--record", type=Path, required=True)
    checking.add_argument("ipa", type=Path)
    args = parser.parse_args(argv)
    try:
        if args.mode == "sign":
            extensions = {i: (Path(p), Path(e)) for i, p, e in args.extension}
            bundles = sign(args.archive, args.identity, args.keychain, args.team, tuple(args.app), extensions)
            args.record.write_text(json.dumps(bundles, indent=1, sort_keys=True), encoding="utf-8")
        else:
            check_ipa(args.ipa, json.loads(args.record.read_text(encoding="utf-8")))
    except (SignError, OSError, KeyError, plistlib.InvalidFileException) as e:
        print(f"::error title=iOS signing::{e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
