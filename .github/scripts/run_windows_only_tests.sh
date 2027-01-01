#!/usr/bin/env bash
# 跑仓库里所有「有用例只在 Windows 上执行、Linux 上不执行」的测试文件。
#
# 为什么要单独一步：PR 快门与 develop 全量都在 Linux 上跑，这些用例在那里跳过；
# Windows job 以前只跑几个点名的原生包，`@TestOn('windows')` 的文件在 CI 上一次都
# 没执行过（BUG-5651 返修）。清单不手抄，每次从源码现推：新加一个 Windows 专属
# 用例，下一次 Windows job 就会跑它。
#
# 清单与判据在 windows_only_tests.sh。
#
# 每个包用哪个 runner 与 fushi/tool/test_flow/test_entry.dart 同一条规则：pubspec
# 依赖 Flutter SDK 的用 `flutter test`，纯 Dart 包用 `dart test`。
#
# 只给 CI 的 windows job 用（build-multiplatform.yml）：同一 job 前面已按本次提交的
# 源码编好全部原生 DLL，所以这里直接起 flutter test，不经 heavy.dart / ensure_native_libs
# （fushi/test/tools/host_native_libs_entry_guard_test.dart 的台账写明了这一条）。本机跑
# 这些测试照常走 `dart fushi/tool/heavy.dart -- flutter test <文件>`。
#
# 在仓库根执行 `bash .github/scripts/run_windows_only_tests.sh`。一个文件都没找到算红
# （多半是匹配写坏了）。
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

list="$(bash .github/scripts/windows_only_tests.sh --list)"
mapfile -t files <<< "$list"

declare -A by_package=()
for f in "${files[@]}"; do
  root="${f%%/test/*}"
  by_package["$root"]+=" ${f#"$root"/}"
done

status=0
for root in $(printf '%s\n' "${!by_package[@]}" | sort); do
  if grep -Eq '^[[:space:]]+sdk:[[:space:]]*flutter' "$root/pubspec.yaml"; then
    runner=(flutter test --no-pub --reporter expanded)
  else
    runner=(dart test --reporter expanded)
  fi
  # shellcheck disable=SC2086 # 文件清单按空格拆开传给 runner
  echo "::group::$root: ${runner[*]}${by_package[$root]}"
  if ! (cd "$root" && "${runner[@]}" ${by_package[$root]}); then
    echo "::error::Windows-only tests failed in $root"
    status=1
  fi
  echo "::endgroup::"
done
exit "$status"
