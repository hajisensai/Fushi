#!/usr/bin/env bash
# Repo-wide `dart format` over every tracked Dart file we own.
#
#   bash tool/dart_format.sh check   # CI gate: exit 1 and list files if any is unformatted
#   bash tool/dart_format.sh fix     # format them in place
#
# Why a gate: until 2026-11-01 nearly half the tracked Dart files were never
# formatted, so every `dart format <touched file>` dragged unrelated reflows
# into diffs and merges. The whole tree was formatted once and this gate keeps
# it that way (main.yml / release.yml run it before analyze; guard
# fushi/test/build/dart_format_gate_guard_test.dart).
#
# Out of scope (never reformatted):
#   third_party/, references/       vendored upstream sources (kept byte-close to upstream)
#   ci/patches/                     patch payloads applied verbatim to the pub cache
#   packages/flutter_inappwebview_{linux,windows}/  forks rebased against upstream
#   *.g.dart / *.freezed.dart / *.mocks.dart        generator output
# Run after pub get — the workspace one AND tool/pub_get_standalone.sh (bootstrap
# does both): the formatter reads each package's language version from the
# nearest .dart_tool/package_config.json. A standalone package that was not
# resolved has none of its own, so its files fall under the root package
# `fushi_workspace` and get that package's language version (another style).
# The script checks this itself before formatting and exits 2 when a package
# in scope is not resolved (guards: fushi/test/build/dart_format_gate_guard_test.dart,
# fushi/test/build/standalone_packages_guard_test.dart).
set -euo pipefail

mode="${1:-}"
case "$mode" in
  check) extra=(--output=none --set-exit-if-changed) ;;
  fix) extra=() ;;
  *)
    echo "usage: bash tool/dart_format.sh check|fix" >&2
    exit 64
    ;;
esac

cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

out_of_scope=(
  ':(exclude)third_party/**'
  ':(exclude)references/**'
  ':(exclude)ci/patches/**'
  ':(exclude)packages/flutter_inappwebview_linux/**'
  ':(exclude)packages/flutter_inappwebview_windows/**'
)

list="$(mktemp)"
trap 'rm -f "$list"' EXIT
git ls-files -z -- '*.dart' \
  "${out_of_scope[@]}" \
  ':(exclude,glob)**/*.g.dart' \
  ':(exclude,glob)**/*.freezed.dart' \
  ':(exclude,glob)**/*.mocks.dart' >"$list"

if [ ! -s "$list" ]; then
  echo "dart_format: no Dart files selected (pathspec broken?)" >&2
  exit 1
fi

# Self-check: every package in scope is resolved. A workspace member
# (`resolution: workspace`) is covered by the root package_config.json, any
# other package (the root itself, and the ones tool/pub_get_standalone.sh
# lists) by its own. Without it the formatter would not fail: it would hand
# the package's files to the next package_config.json up the tree and format
# them at that package's language version -- a wrong verdict in `check`, a
# wrong rewrite in `fix`. So an unresolved package is refused here.
unresolved=()
while IFS= read -r -d '' pubspec; do
  dir="$(dirname "$pubspec")"
  if grep -qE '^resolution:[[:space:]]*workspace[[:space:]]*$' "$pubspec"; then
    config=.dart_tool/package_config.json
  else
    config="$dir/.dart_tool/package_config.json"
  fi
  if [ ! -f "$config" ]; then
    unresolved+=("$dir (no $config)")
  fi
done < <(git ls-files -z -- 'pubspec.yaml' '**/pubspec.yaml' "${out_of_scope[@]}")
if [ "${#unresolved[@]}" -ne 0 ]; then
  printf 'dart_format: package not resolved: %s\n' "${unresolved[@]}" >&2
  echo "::error title=dart format::Unresolved packages above: their files would be formatted at another package's language version. Run: flutter pub get && bash tool/pub_get_standalone.sh" >&2
  exit 2
fi

# Git for Windows routes Flutter's bin/dart through dart.bat. Prime
# its SDK once, then give the same bundled executable the read-only
# batches directly. Keep unknown launchers and all fixes on the original
# short serial command line; cmd.exe caps those at 8191 characters.
native_dart=
if [[ "$mode" == check && ( "$OSTYPE" == msys* || "$OSTYPE" == cygwin* ) ]]; then
  launcher="$(type -P dart || true)"
  bin="${launcher%/*}"
  if [[ "$launcher" == */dart && -f "$bin/dart.bat" && -f "$bin/internal/shared.bat" && -x "$bin/cache/dart-sdk/bin/dart.exe" ]]; then
    dart --version >/dev/null
    native_dart="$bin/cache/dart-sdk/bin/dart.exe"
  fi
fi

set +e
if [[ -n "$native_dart" ]]; then
  xargs -0 -s 24000 -P 4 "$native_dart" format "${extra[@]}" <"$list"
elif [[ "$mode" == check && "${RUNNER_OS:-}" == Linux ]]; then
  # Each read-only batch owns disjoint paths. GNU xargs waits for all
  # workers and returns nonzero if any invocation failed. Cap parallelism
  # so format checks do not consume all cores on larger runners.
  xargs -0 -s 24000 -P 4 dart format "${extra[@]}" <"$list"
else
  # Windows dart.bat runs through cmd.exe (8191 chars). Keep fixes serial.
  xargs -0 -s 7000 dart format "${extra[@]}" <"$list"
fi
status=$?
set -e
if [ "$mode" = check ] && [ "$status" -ne 0 ]; then
  echo "::error title=dart format::Unformatted Dart files above. Run: bash tool/dart_format.sh fix" >&2
fi
exit "$status"
