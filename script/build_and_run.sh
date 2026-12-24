#!/usr/bin/env bash
set -euo pipefail

. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../tool/heavy_enter.sh"

script_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repository_root="$(cd "$script_directory/.." && pwd)"
flutter_project="$repository_root/fushi"
# The pinned version lives in fushi/.fvmrc (same pin as CI, guarded); do not copy it here.
pinned_flutter="$(sed -n 's/.*"flutter"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$flutter_project/.fvmrc")"
flutter_sdk="${FUSHI_FLUTTER_SDK:-${HOME}/fvm/versions/${pinned_flutter}}"
flutter="$flutter_sdk/bin/flutter"
configuration="debug"
show_logs=false
verify_only=false

usage() {
  cat <<'EOF'
usage: script/build_and_run.sh [--debug|--release] [--logs] [--verify]

Builds the macOS app, bundles the pinned Mihon runtime, and launches fushi.
Set FUSHI_FLUTTER_SDK to override the default Flutter SDK location.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug) configuration="debug" ;;
    --release) configuration="release" ;;
    --logs|--telemetry) show_logs=true ;;
    --verify) verify_only=true ;;
    --help|-h) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 64 ;;
  esac
  shift
done

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "macOS is required" >&2
  exit 1
fi

if [[ ! -x "$flutter" ]]; then
  echo "Flutter ${pinned_flutter} (fushi/.fvmrc) was not found at $flutter_sdk" >&2
  echo "Set FUSHI_FLUTTER_SDK to an installed Flutter SDK." >&2
  exit 1
fi

if [[ "$configuration" == "debug" ]]; then
  configuration_directory="Debug"
else
  configuration_directory="Release"
fi
app="$flutter_project/build/macos/Build/Products/$configuration_directory/fushi.app"

if [[ "$verify_only" == false ]]; then
  pkill -x fushi >/dev/null 2>&1 || true
  (
    cd "$flutter_project"
    heavy_run "$flutter" build macos "--$configuration"
  )

  mihon_cache="$repository_root/.dart_tool/mihon_bridge"
  case "$(uname -m)" in
    arm64) mihon_host_runtime="runtime-macos-arm64" ;;
    *) echo "unsupported macOS architecture: $(uname -m) (the macOS app ships arm64 only)" >&2; exit 1 ;;
  esac
  if [[ ! -f "$mihon_cache/m-extension-server.jar" || \
        ! -x "$mihon_cache/$mihon_host_runtime/bin/java" ]]; then
    bash "$repository_root/tool/mihon/build_desktop_runtime.sh" \
      "$mihon_cache" \
      "$repository_root/.dart_tool/mihon-downloads"
  fi
  mihon_bundle="$app/Contents/Resources/mihon_bridge"
  if [[ -e "$mihon_bundle" ]]; then
    mihon_backup="$mihon_bundle.backup.$$"
    mv "$mihon_bundle" "$mihon_backup"
  else
    mihon_backup=""
  fi
  if /usr/bin/ditto "$mihon_cache" "$mihon_bundle"; then
    if [[ -n "$mihon_backup" ]]; then
      rm -rf -- "$mihon_backup"
    fi
  else
    if [[ -n "$mihon_backup" && ! -e "$mihon_bundle" ]]; then
      mv "$mihon_backup" "$mihon_bundle"
    fi
    exit 1
  fi

  while IFS= read -r candidate; do
    if grep -q 'Mach-O' < <(file "$candidate"); then
      codesign --force --sign - --timestamp=none "$candidate"
    fi
  done < <(find "$mihon_bundle" -type f)
  bash "$repository_root/tool/mihon/verify_desktop_runtime.sh" "$mihon_bundle"

  codesign --force --deep --sign - \
    --preserve-metadata=identifier,entitlements,flags,runtime \
    "$app"
fi

if [[ ! -x "$app/Contents/MacOS/fushi" ]]; then
  echo "macOS app was not produced at $app" >&2
  exit 1
fi

case "$(uname -m)" in
  arm64) mihon_host_runtime="runtime-macos-arm64" ;;
  *) echo "unsupported macOS architecture: $(uname -m) (the macOS app ships arm64 only)" >&2; exit 1 ;;
esac
if [[ ! -f "$app/Contents/Resources/mihon_bridge/m-extension-server.jar" || \
      ! -x "$app/Contents/Resources/mihon_bridge/$mihon_host_runtime/bin/java" ]]; then
  echo "Mihon runtime is missing from $app" >&2
  exit 1
fi

codesign --verify --deep --strict "$app"

if [[ "$verify_only" == true ]]; then
  echo "verified $app"
  exit 0
fi

open -n "$app"

if [[ "$show_logs" == true ]]; then
  log stream --style compact --level info \
    --predicate 'process == "fushi"'
fi
