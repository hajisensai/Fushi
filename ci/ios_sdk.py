"""Check both the hosted iOS toolchain and the actual shipped bundle metadata."""

import argparse
from pathlib import Path
import plistlib
import re
import subprocess
import zipfile


MIN_MAJOR = 27


def check_version(version: str, label: str) -> None:
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", version) or int(version.split(".")[0]) < MIN_MAJOR:
        raise ValueError(f"{label}: expected {MIN_MAJOR} or later, got {version!r}")


def check_toolchain() -> None:
    # The xcode-27 image selects a stable default. Do not sort installed paths:
    # a newer release candidate can also have a plain numeric symlink.
    xcode = subprocess.check_output(["xcodebuild", "-version"], text=True)
    sdk = subprocess.check_output(
        ["xcrun", "--sdk", "iphoneos", "--show-sdk-version"], text=True
    ).strip()
    print(f"{xcode.strip()}\niPhoneOS SDK {sdk}")
    check_version(xcode.partition("\n")[0].removeprefix("Xcode "), "Xcode")
    check_version(sdk, "iPhoneOS SDK")


def check_ipa(path: Path) -> None:
    with zipfile.ZipFile(path) as ipa:
        root, = [name for name in ipa.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
        for name in ipa.namelist():
            if name != root and not re.fullmatch(r"Payload/[^/]+\.app/PlugIns/[^/]+\.appex/Info\.plist", name):
                continue
            info = plistlib.loads(ipa.read(name))
            sdk = str(info.get("DTSDKName", ""))
            xcode = str(info.get("DTXcode", ""))
            print(f"{path}:{name}: DTSDKName={sdk}, DTXcode={xcode}")
            if not sdk.startswith("iphoneos") or not re.fullmatch(r"[0-9]{4}", xcode):
                raise ValueError(f"{name}: missing or invalid device SDK / Xcode metadata")
            check_version(sdk.removeprefix("iphoneos"), name + " SDK")
            check_version(xcode[:2], name + " Xcode")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", nargs="?", type=Path)
    args = parser.parse_args()
    if args.ipa is None:
        check_toolchain()
    else:
        check_ipa(args.ipa)
