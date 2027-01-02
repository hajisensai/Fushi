#!/usr/bin/env bash
# Builds Fushi's patched Flutter Android engine (libflutter.so per ABI and
# mode) from ci/patches/flutter-engine/<version>/android/*.patch and packages
# it the way flutter_tools resolves an engine: one `<abi>_<mode>.jar` each,
# exactly what io.flutter:<abi>_<mode> is on download.flutter.io.
#
# Linux x64 only: the engine's DEPS fetches the Android toolchain on Linux and
# macOS hosts (`download_android_deps`), never on Windows. CI runs it on
# GitHub-hosted Linux: .github/workflows/flutter-engine-android.yml.
#
# Steps (run any subset, in this order):
#   sync      clone flutter/flutter at --flutter-version into <root>/flutter and
#             gclient-sync the engine sources (tens of GB)
#   patch     apply the patches in name order (an applied one is skipped)
#   build     gn + ninja, same configuration as the official artifacts
#   stage     check every libflutter.so carries the patches' symbols, then copy
#             each jar + its <module>.json to <root>/artifacts/<patch version>
#   manifest  merge the <module>.json files of --stage-dir into artifacts.json
#             (only needs the staged files, not the engine tree)
#
# Example (everything, release arm64 only):
#   tool/flutter_engine/build_patched_android_engine.sh --root ~/fe \
#     --patch-version hc-resize-1 --abis arm64_v8a --modes release
# Try it before publishing: `--steps manifest --base-url file://<stage dir>`,
# then build the app with FUSHI_FLUTTER_ANDROID_ENGINE_ARTIFACTS=<artifacts.json>.
set -euo pipefail

usage() {
  cat <<'USAGE'
usage: build_patched_android_engine.sh --patch-version NAME [--root DIR]
         [--flutter-version X.Y.Z] [--steps LIST] [--abis LIST] [--modes LIST]
         [--jobs N] [--stage-dir DIR] [--base-url URL]
  LIST is comma-separated.
  steps: sync,patch,build,stage,manifest (default: the first four)
  abis:  arm64_v8a,armeabi_v7a,x86_64    (default: all)
  modes: release,profile,debug           (default: all)
USAGE
}

die() {
  echo "build_patched_android_engine: $*" >&2
  exit 1
}

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
root=''
patch_version=''
flutter_version=''
steps='sync,patch,build,stage'
abis='arm64_v8a,armeabi_v7a,x86_64'
modes='release,profile,debug'
jobs=0
stage_dir=''
base_url=''

while [ $# -gt 0 ]; do
  case "$1" in
    -h | --help)
      usage
      exit 0
      ;;
  esac
  [ $# -ge 2 ] || die "$1 needs a value"
  case "$1" in
    --root) root="$2" ;;
    --patch-version) patch_version="$2" ;;
    --flutter-version) flutter_version="$2" ;;
    --steps) steps="$2" ;;
    --abis) abis="$2" ;;
    --modes) modes="$2" ;;
    --jobs) jobs="$2" ;;
    --stage-dir) stage_dir="$2" ;;
    --base-url) base_url="$2" ;;
    *) die "unknown option $1" ;;
  esac
  shift 2
done

check_list() { # name value allowed...
  local name="$1" value="$2" item
  shift 2
  [ -n "$value" ] || die "--$name is empty"
  for item in ${value//,/ }; do
    case " $* " in
      *" $item "*) ;;
      *) die "--$name '$item' is not one of: $*" ;;
    esac
  done
}
check_list steps "$steps" sync patch build stage manifest
check_list abis "$abis" arm64_v8a armeabi_v7a x86_64
check_list modes "$modes" release profile debug
[[ "$jobs" =~ ^[0-9]+$ ]] || die '--jobs is not a number'
# Part of a Maven version, a file name and a release tag.
[[ "$patch_version" =~ ^[a-z][a-z0-9-]*$ ]] ||
  die "--patch-version must match [a-z][a-z0-9-]* (got '$patch_version')"

wants() { [[ ",$steps," == *",$1,"* ]]; }

if [ -z "$flutter_version" ]; then
  flutter_version="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["flutter"])' "$repo/fushi/.fvmrc")"
fi
patch_dir="$repo/ci/patches/flutter-engine/$flutter_version/android"

if wants sync || wants patch || wants build || wants stage; then
  [ -n "$root" ] || die '--root is required'
  if [ "$(uname -s)-$(uname -m)" != 'Linux-x86_64' ]; then
    die 'the Android engine is built on Linux x64 (DEPS: download_android_deps)'
  fi
  mkdir -p "$root"
  root="$(cd "$root" && pwd)"
  shopt -s nullglob
  patches=("$patch_dir"/*.patch)
  shopt -u nullglob
  [ "${#patches[@]}" -gt 0 ] || die "no patches in $patch_dir"
fi
flutter="$root/flutter"
src="$flutter/engine/src"
export PATH="$root/depot_tools:$PATH"
export DEPOT_TOOLS_UPDATE=0
[ -n "$stage_dir" ] || stage_dir="$root/artifacts/$patch_version"

gn_cpu() {
  case "$1" in
    arm64_v8a) echo arm64 ;;
    armeabi_v7a) echo arm ;;
    x86_64) echo x64 ;;
  esac
}
out_name() { echo "fushi_android_$2_$1"; }

if wants sync; then
  if [ ! -d "$root/depot_tools" ]; then
    git clone --depth 1 https://chromium.googlesource.com/chromium/tools/depot_tools.git "$root/depot_tools"
    # DEPOT_TOOLS_UPDATE=0 skips the bootstrap that gclient's python needs.
    "$root/depot_tools/ensure_bootstrap"
  fi
  if [ ! -d "$flutter/.git" ]; then
    git clone --depth 1 --branch "$flutter_version" https://github.com/flutter/flutter.git "$flutter"
  else
    git -C "$flutter" fetch --depth 1 origin tag "$flutter_version"
    if [ "$(git -C "$flutter" rev-parse HEAD)" != "$(git -C "$flutter" rev-parse "$flutter_version^{commit}")" ]; then
      if [ -n "$(git -C "$flutter" status --porcelain --untracked-files=no)" ]; then
        die "$flutter has local changes; reverse the old patches before switching to $flutter_version"
      fi
      git -C "$flutter" checkout -q "$flutter_version"
    fi
  fi
  # engine/scripts/standard.gclient, minus what an Android build never reads.
  cat > "$flutter/.gclient" <<'GCLIENT'
solutions = [
  {
    "custom_deps": {},
    "custom_vars": {
      "download_fuchsia_deps": False,
      "setup_githooks": False,
    },
    "deps_file": "DEPS",
    "managed": False,
    "name": ".",
    "safesync_url": "",
    "url": "https://github.com/flutter/flutter.git",
  },
]
GCLIENT
  (cd "$flutter" && gclient sync --no-history -D)
fi

if wants patch; then
  for p in "${patches[@]}"; do
    if git -C "$flutter" apply --check --reverse "$p" 2>/dev/null; then
      echo "already applied: $(basename "$p")"
    else
      git -C "$flutter" apply --whitespace=nowarn "$p"
      echo "applied: $(basename "$p")"
    fi
  done
fi

if wants build; then
  ninja="$flutter/third_party/ninja/ninja"
  [ -x "$ninja" ] || die "$ninja is missing (run the sync step)"
  for mode in ${modes//,/ }; do
    for abi in ${abis//,/ }; do
      out="$(out_name "$abi" "$mode")"
      # The flags of the official builds (engine/src/flutter/ci/builders/
      # linux_android_{aot,debug}_engine.json), without Google's remote cache.
      gn_args=(--target-dir "$out" --runtime-mode "$mode" --android
        --android-cpu "$(gn_cpu "$abi")" --no-goma --no-rbe)
      [ "$mode" != debug ] || gn_args+=(--no-lto)
      job_args=()
      [ "$jobs" -eq 0 ] || job_args=(-j "$jobs")
      echo "==> gn + ninja $out"
      (cd "$src" && python3 ./flutter/tools/gn "${gn_args[@]}")
      "$ninja" -C "$src/out/$out" ${job_args[@]+"${job_args[@]}"} flutter/shell/platform/android:abi_jars
    done
  done
fi

if wants stage; then
  nm="$src/flutter/buildtools/linux-x64/clang/bin/llvm-nm"
  engine_version="$(tr -d '[:space:]' < "$flutter/bin/internal/engine.version")"
  mkdir -p "$stage_dir"
  for mode in ${modes//,/ }; do
    for abi in ${abis//,/ }; do
      module="${abi}_${mode}"
      out="$src/out/$(out_name "$abi" "$mode")"
      jar="$out/$module.jar"
      [ -f "$jar" ] || die "$jar is missing (run the build step)"
      "$nm" -C "$out/libflutter.so" > "$out/fushi-symbols.txt"
      for p in "${patches[@]}"; do
        symbol="$(sed -n 's/^Fushi-verify-symbol: //p' "$p")"
        [ -n "$symbol" ] || die "$(basename "$p") has no Fushi-verify-symbol line"
        grep -qF -- "$symbol" "$out/fushi-symbols.txt" ||
          die "$module does not contain $symbol: built without $(basename "$p")"
      done
      cp "$jar" "$stage_dir/$module.jar"
      python3 - "$stage_dir/$module" "$module" "$engine_version" "$patch_version" "${patches[@]}" <<'PY'
import hashlib, json, os, sys
base, module, engine, patch_version, *patches = sys.argv[1:]
with open(base + ".jar", "rb") as f:
    sha = hashlib.file_digest(f, "sha256").hexdigest()
meta = {
    "module": module,
    "engineVersion": engine,
    "patchVersion": patch_version,
    "patches": [os.path.basename(p) for p in patches],
    "sha256": sha,
    "size": os.path.getsize(base + ".jar"),
}
with open(base + ".json", "w", newline="\n") as f:
    json.dump(meta, f, indent=2)
    f.write("\n")
PY
      echo "staged: $stage_dir/$module.jar"
    done
  done
fi

if wants manifest; then
  [ -d "$stage_dir" ] || die "no $stage_dir (pass --root or --stage-dir)"
  [ -n "$base_url" ] || die '--base-url is required for the manifest step'
  python3 - "$stage_dir" "${base_url%/}" "$patch_version" <<'PY'
import glob, hashlib, json, os, sys
stage, base_url, patch_version = sys.argv[1:]
metas = []
for path in sorted(glob.glob(os.path.join(glob.escape(stage), "*_*.json"))):
    with open(path) as f:
        meta = json.load(f)
    with open(path[: -len(".json")] + ".jar", "rb") as f:
        sha = hashlib.file_digest(f, "sha256").hexdigest()
    if sha != meta["sha256"]:
        sys.exit(f"{meta['module']}.jar does not match its {os.path.basename(path)}")
    metas.append(meta)
if not metas:
    sys.exit(f"no staged modules in {stage}")
for key in ("engineVersion", "patchVersion", "patches"):
    if any(m[key] != metas[0][key] for m in metas):
        sys.exit(f"staged modules disagree on {key}")
if metas[0]["patchVersion"] != patch_version:
    sys.exit(f"staged modules are {metas[0]['patchVersion']}, not {patch_version}")
out = {
    "engineVersion": metas[0]["engineVersion"],
    "patchVersion": patch_version,
    "patches": metas[0]["patches"],
    "baseUrl": base_url,
    "modules": {
        m["module"]: {"sha256": m["sha256"], "size": m["size"]} for m in metas
    },
}
target = os.path.join(stage, "artifacts.json")
with open(target, "w", newline="\n") as f:
    json.dump(out, f, indent=2)
    f.write("\n")
print(open(target).read())
PY
fi
