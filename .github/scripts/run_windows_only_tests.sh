#!/usr/bin/env bash
# 跑仓库里所有「有用例只在 Windows 上执行、Linux 上不执行」的测试文件。
#
# 为什么要单独一步：PR 快门与 develop 全量都在 Linux 上跑，这些用例在那里跳过；
# Windows job 以前只跑几个点名的原生包，`@TestOn('windows')` 的文件在 CI 上一次都
# 没执行过（BUG-5651 返修）。清单不手抄，每次从源码现推：新加一个 Windows 专属
# 用例，下一次 Windows job 就会跑它。
#
# 判据只有下面 windows_only 这一份，认整条用例被平台门挡掉的全部写法：文件头
# `@TestOn`、用例 / 分组的 `testOn:`、`skip: !Platform.isWindows` 与
# `skip: Platform.isWindows ? false : ...`，以及用例开头的
# `if (!Platform.isWindows) return;` / `markTestSkipped(`（在 Linux 上什么都没验就算过）。以前只认文件头，逐条加门的用例
# （如 ctl_library_routes_test.dart）在 CI 上仍是零执行。同时放行 linux 的不算。
# `--match` 从 stdin 读一份测试源码，是就退出 0：build-multiplatform.yml 用它决定
# 改到的测试要不要开 Windows job。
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

# 用 perl 整份匹配（macOS 的 grep 没有 -P），门可以折行写；行首只许空白与收尾括号（或同一行的
# test( / group( 开头），注释和字符串里的同样文字不算。
gate="^(?:[ \t})\],]*|[ \t]*(?:test|testWidgets|group)\((?:'[^'\n]*'|\"[^\"\n]*\"),[ \t]*)"
selector="\s*['\"](?![^'\"]*linux)(?:[^'\"]*[^!'\"])?windows"
windows_only="(?m)(?:^@TestOn\($selector"
windows_only+="|${gate}testOn:$selector"
windows_only+="|${gate}skip:\s*!\s*Platform\.isWindows\b"
windows_only+="|${gate}skip:\s*!\s*\((?![^)]*isLinux)[^)]*Platform\.isWindows\b"
windows_only+="|${gate}skip:\s*Platform\.isWindows\s*\?\s*(?:false|null)\b"
windows_only+="|^[ \t]+if\s*\(\s*!\s*Platform\.isWindows\s*\)\s*\{?\s*(?:return;|markTestSkipped\())"

case "${1:-}" in
  --match)
    exec perl -e 'my $re = shift; local $/; my $s = <STDIN> // ""; exit($s =~ /$re/ ? 0 : 1)' \
      "$windows_only"
    ;;
  --list | '') ;;
  *)
    echo "usage: $0 [--list | --match < test.dart]" >&2
    exit 2
    ;;
esac

cd "$(git rev-parse --show-toplevel)"

list="$(
  find fushi/test packages/*/test -name '*_test.dart' -print0 |
    WINDOWS_ONLY="$windows_only" xargs -0 perl -0777 -ne \
      'print "$ARGV\n" if /$ENV{WINDOWS_ONLY}/' | LC_ALL=C sort
)"
if [ -z "$list" ]; then
  echo "::error::no Windows-only test files found (pattern broken?)"
  exit 1
fi
if [ "${1:-}" = --list ]; then
  printf '%s\n' "$list"
  exit 0
fi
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
