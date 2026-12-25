#!/usr/bin/env bash
# Build the patched libbluray (recipe.env + patches/) as a shared library into
# the unified FFmpeg's private Windows prefix. FFmpeg and libmpv both resolve
# libbluray from there instead of MSYS2's unpatched package, whose
# meta_parse() tears down the libxml2 DLL it shares with libavformat
# (BUG-6483). Options mirror MSYS2's mingw-w64-libbluray 1.5.0-1 PKGBUILD.
#
# Usage (MINGW64 shell): build_libbluray_msys2.sh <work-dir> <prefix>
#   <prefix>  mixed-style (C:/...): it is baked into the .pc file
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=recipe.env
source "${HERE}/recipe.env"

WORK="${1:?usage: build_libbluray_msys2.sh <work-dir> <prefix>}"
PREFIX="${2:?usage: build_libbluray_msys2.sh <work-dir> <prefix>}"

if [ -e "${WORK}" ]; then
  echo "build_libbluray_msys2: use a new work dir (${WORK} exists)" >&2
  exit 2
fi
mkdir -p "${WORK}"
WORK="$(cd "${WORK}" && pwd)"
SRC="${WORK}/libbluray-${LIBBLURAY_VERSION}"
tarball="${WORK}/$(basename "${LIBBLURAY_URL}")"

curl --fail --location --silent --show-error -o "${tarball}" "${LIBBLURAY_URL}"
got="$(sha256sum "${tarball}" | cut -d' ' -f1)"
if [ "${got}" != "${LIBBLURAY_SHA256}" ]; then
  echo "build_libbluray_msys2: SHA256 mismatch: ${got} != ${LIBBLURAY_SHA256}" >&2
  exit 3
fi
tar -xJf "${tarball}" -C "${WORK}"
# A repository of its own, so `git apply` cannot resolve the patch against an
# enclosing checkout (it would then silently skip every file).
git -C "${SRC}" init --quiet
for patch in "${HERE}"/patches/*.patch; do
  git -C "${SRC}" -c core.autocrlf=false apply "${patch}"
done
if grep -rn 'xmlCleanupParser' "${SRC}/src"; then
  echo "PATCH MISSING: libbluray still tears libxml2 down (BUG-6483)" >&2
  exit 4
fi

meson setup "${WORK}/build" "${SRC}" \
  --prefix="${PREFIX}" --libdir=lib --wrap-mode=nodownload \
  --auto-features=enabled --buildtype=release --default-library=shared \
  -Denable_tools=false -Dbdj_jar=disabled -Dlibxml2=enabled -Dfreetype=enabled
ninja -C "${WORK}/build"
ninja -C "${WORK}/build" install
mkdir -p "${PREFIX}/share/licenses/fushi-libbluray"
cp "${SRC}/COPYING" "${PREFIX}/share/licenses/fushi-libbluray/COPYING"
echo "build_libbluray_msys2: libbluray ${LIBBLURAY_VERSION} (+patches) -> ${PREFIX}"
