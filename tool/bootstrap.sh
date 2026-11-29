#!/usr/bin/env bash
set -euo pipefail

# One-command setup for a fresh checkout. Collapses the manual pre-build steps
# (flutter pub get -> apply pub-cache patches) into a single entry point so
# "git clone + tool/bootstrap.sh + flutter build" works.
#
# Use this when you are NOT going through `melos bootstrap` (which runs the same
# follow-up steps via its post hook). CI invokes `flutter pub get` +
# `ci/apply-patches.sh` + the .github/actions/gen-i18n action directly and
# does not need this wrapper.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

# Prebuilt third-party binaries (libmpv / ANGLE / libplacebo / FFmpegKit / LunaHook / jogamp ...)
# are not in git: tool/vendored_binaries.json pins them, this restores + verifies them
# (cached under ~/.cache/fushi/vendored-binaries; honours HTTPS_PROXY).
echo "==> vendored binaries"
if command -v python3 >/dev/null 2>&1 && python3 -c '' >/dev/null 2>&1; then
  python3 tool/vendored_binaries.py fetch
else
  python tool/vendored_binaries.py fetch
fi

echo "==> flutter pub get (fushi/)"
(cd fushi && flutter pub get)

# Packages outside the workspace resolution (the analyzer plugin): list and
# reasons in the script.
bash tool/pub_get_standalone.sh

echo "==> Applying pub-cache patches"
bash ci/apply-patches.sh

# fushi/lib/i18n/strings.g.dart is not tracked: generate it from the i18n json
# (stamped, a no-op when nothing changed).
echo "==> Generating i18n (fushi/tool/gen_i18n.dart)"
# The SDK pub get just used (flutter on PATH), not some other dart on PATH.
"$(dirname "$(command -v flutter)")/dart" fushi/tool/gen_i18n.dart
# A later branch switch / merge deletes or outdates it again: post-checkout /
# post-merge hooks regenerate it (marked block, existing hook lines kept).
echo "==> git hooks (tool/git_hooks/install.sh)"
sh tool/git_hooks/install.sh

# 原生库是 app 与 flutter test 的硬依赖：CMake / Xcode / Gradle 缺库直接构建失败（Debug 也一样），测试成片报库不可用。
# 备哪些由登记表 native/crates.json 派生，本脚本不列名字，两种用途各取一份清单：
# - 开发 / 测试主机（默认）：`tool/native_crates.py list --host-local <平台>` = 下面那份随包清单 + flutter test 加载的
#   `host_test_lib`（Rust crate 与 C++ 的词典引擎 fushidicts）。
# - 出发布包（FUSHI_RELEASE_NATIVE=1，调用方是 tool/linux/build_bundle.sh）：`list --host-build <平台>` = 本平台
#   `required: always` 且 app 构建直接打包其 prebuilt 的库（`bundled_by: app`）。只当测试库用的 prebuilt 不编：fushidicts
#   进包的那份由 app 的 CMake / Xcode 阶段从源码编，这里再编一份既不进包、又多一次 C++ 全量编译和一个失败点。
# 按主机平台各跑一次登记表 build.<平台> 写的脚本；清单里有 Rust crate 而没有 cargo 就失败，C++ 库缺 cmake / 编译器时由它自己的脚本报错。
# （Windows 的 tool/native_libs.ps1 读同一份登记表，还会复用兄弟 worktree 的同源码产物；这里只编。）
# 登记表的 test_features（测试专用的 cargo feature，例：原始 SQL 通道 raw_sql）与 id_audit（另编一份带 ID 审计的库给调试构建 /
# 测试宿主，不随包）经 `tool/native_crates.py build-env` 变成构建脚本读的环境变量（<CRATE>_FEATURES / <CRATE>_ID_AUDIT_VARIANT，
# 变量名由 crate 名派生，`native_crates.py check` 核对各 build_* 脚本确实读它）。这份库同时给 flutter test 与本机 flutter run /
# build 用，所以本机自己编的 app 带测试 feature（与 tool/native_libs.ps1 同口径）。出发布包的调用方（tool/linux/build_bundle.sh）
# 设 FUSHI_RELEASE_NATIVE=1：除了换清单，build-env --release 把 feature 显式置空（不继承调用方环境里的值），并在出包前核对。
# 显式跳过：FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE=1（之后手动跑对应的 build_* 脚本）。
py=python3
python3 -c '' >/dev/null 2>&1 || py=python
case "$(uname -s)" in
  Darwin) platform=macos ;;
  *) platform=linux ;;
esac
if [ "${FUSHI_RELEASE_NATIVE:-}" = 1 ]; then
  native_crates="$("$py" tool/native_crates.py list --host-build "$platform" | tr '\n' ' ')"
else
  native_crates="$("$py" tool/native_crates.py list --host-local "$platform" | tr '\n' ' ')"
fi
if [ -n "${FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE:-}" ]; then
  echo "WARNING: skipped native/{${native_crates% }} (required); run native/<crate>/build_<platform> before flutter build/test" >&2
else
  if ! command -v cargo >/dev/null 2>&1; then
    echo "error: cargo not found. native/{${native_crates% }} are required native dependencies (Rust crates; fushidicts, when listed, is C++);" >&2
    echo "       install Rust (https://rustup.rs) and re-run, or set FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE=1 to skip explicitly." >&2
    exit 1
  fi
  case "$platform" in
    macos) echo "==> native libraries (macOS arm64 dylib)" ;;
    *) echo "==> native libraries (Linux x64 .so)" ;;
  esac
  for crate in $native_crates; do
    script="$("$py" tool/native_crates.py get "$crate" "build.$platform")"
    env_flags=(--with-id-audit-variant)
    if [ "${FUSHI_RELEASE_NATIVE:-}" = 1 ]; then env_flags+=(--release); fi
    # 每行一个 NAME=VALUE（值不含空白）；没有要设的变量时为空，`env` 原样执行命令。
    build_env="$("$py" tool/native_crates.py build-env "$crate" "${env_flags[@]}")"
    # shellcheck disable=SC2086
    env $build_env bash "native/$crate/$script"
  done
fi

echo ""
echo "Bootstrap complete. Build with, e.g.:"
echo "  cd fushi && flutter build apk --release --split-per-abi"
