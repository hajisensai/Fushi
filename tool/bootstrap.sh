#!/usr/bin/env bash
set -euo pipefail

# One-command setup for a fresh checkout. Collapses the manual pre-build steps
# (patched pub packages -> flutter pub get) into a single entry point so
# "git clone + tool/bootstrap.sh + flutter build" works.
#
# Use this when you are NOT going through `melos bootstrap` (which runs the same
# steps via its pre / post hooks). CI invokes `ci/apply-patches.sh` +
# `flutter pub get` + the .github/actions/gen-i18n action directly and does not
# need this wrapper.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

# Each step, when it began and what it waits for, on record (tool/setup_steps.sh).
# shellcheck source=setup_steps.sh
. tool/setup_steps.sh
setup_begin "$ROOT_DIR" tool/bootstrap.sh

# Prebuilt third-party binaries (libmpv / ANGLE / libplacebo / FFmpegKit / LunaHook / jogamp ...)
# are not in git: tool/vendored_binaries.json pins them, this restores + verifies them
# (cached under ~/.cache/fushi/vendored-binaries; honours HTTPS_PROXY).
setup_step "vendored binaries" "network; the lock of a download another checkout is at"
echo "==> vendored binaries"
if command -v python3 >/dev/null 2>&1 && python3 -c '' >/dev/null 2>&1; then
  python3 tool/vendored_binaries.py fetch
else
  python tool/vendored_binaries.py fetch
fi

# Before pub get: the root pubspec overrides the patched packages with paths
# under .dart_tool/fushi_patched/ that this links (fushi/tool/patched_pub.dart);
# it also builds this checkout's Flutter SDK entry (fushi/tool/flutter_sdk_store.dart:
# the installed SDK + ci/patches/flutter-sdk, content-addressed in a machine-wide
# store). Neither the pub cache nor the installed SDK is written.
setup_step "patched packages and Flutter SDK entry" "the SDK store lock (another checkout builds the same entry); network the first time"
echo "==> Patched packages + Flutter SDK entry"
bash ci/apply-patches.sh

# Everything below builds with that entry, not the flutter on PATH.
# shellcheck source=flutter_sdk_env.sh
. tool/flutter_sdk_env.sh
fushi_use_sdk_entry "$ROOT_DIR"
echo "Flutter SDK entry: $FLUTTER_ROOT"

setup_step "pub get (root workspace)" "pub.dev"
echo "==> flutter pub get (fushi/)"
(cd fushi && fushi_flutter_tool pub get)

# Packages outside the workspace resolution (the analyzer plugin): list and
# reasons in the script.
setup_step "pub get (packages of their own)" "pub.dev"
bash tool/pub_get_standalone.sh

# fushi/lib/i18n/strings.g.dart is not tracked: generate it from the i18n json
# (stamped, a no-op when nothing changed).
setup_step "generate i18n" "the lock of this checkout; this machine's CPU when the content store has none"
echo "==> Generating i18n (fushi/tool/gen_i18n.dart)"
# The SDK pub get just used (the entry), not some other dart.
"$(bash tool/pub_get_standalone.sh --print-dart)" fushi/tool/gen_i18n.dart
# A later branch switch / merge deletes or outdates it again: post-checkout /
# post-merge hooks regenerate it (marked block, existing hook lines kept).
setup_step "git hooks"
echo "==> git hooks (tool/git_hooks/install.sh)"
sh tool/git_hooks/install.sh

# Red CI finds its way back to the Claude Code conversation that caused it: a user-level hook, installed only for
# who may push to the repository and only once per version (docs/agent/rules-detail.md).
if command -v node >/dev/null 2>&1; then
  node tool/claude_hooks/ci_red_watch.mjs --install --if-maintainer || echo "WARN could not install tool/claude_hooks/ci_red_watch.mjs" >&2
fi

# 原生库是 app 与 flutter test 的硬依赖：CMake / Xcode / Gradle 缺库直接构建失败（Debug 也一样），测试成片报库不可用。
# 备库由 tool/native_libs.sh 做（与 Windows 的 tool/native_libs.ps1 同一套：清单取登记表 native/crates.json，戳记一致跳过 /
# 兄弟 worktree 拷贝 / 否则用登记表 build.<平台> 的脚本编，编完写戳记；戳记判定只在 tool/native_crates.py 实现一份）。
# 出发布包（FUSHI_RELEASE_NATIVE=1，调用方是 tool/linux/build_bundle.sh）走 --release：只编 `list --host-build <平台>`，
# build-env --release 把测试 feature 显式置空，并删掉这些库的测试戳记。
# 显式跳过：FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE=1（之后跑 bash tool/native_libs.sh；跑测试的入口也会先核对、按需自动备库）。
if [ -n "${FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE:-}" ]; then
  echo "WARNING: skipped the native libraries (required); run bash tool/native_libs.sh before flutter build/test" >&2
elif [ "${FUSHI_RELEASE_NATIVE:-}" = 1 ]; then
  setup_step "native libraries" "another checkout building the same sources; else this machine's CPU (cargo)"
  echo "==> native libraries (release)"
  bash tool/native_libs.sh --release
else
  setup_step "native libraries" "another checkout building the same sources; else this machine's CPU (cargo)"
  echo "==> native libraries (tool/native_libs.sh)"
  bash tool/native_libs.sh
fi

echo ""
echo "Bootstrap complete. Build with, e.g.:"
echo "  cd fushi && flutter build apk --release --split-per-abi"
