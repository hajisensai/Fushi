#!/usr/bin/env bash
# 哪些测试文件有用例只在 Windows 上执行、Linux 上不执行。只判断，不跑测试，也不解析依赖：
# 稀疏检出、没装 Flutter 的 job（build-multiplatform.yml 的 changes）也调它。跑它们的是
# run_windows_only_tests.sh。清单不手抄，每次从源码现推。
#
# 判据只有下面 windows_only 这一份，认整条用例被平台门挡掉的全部写法：文件头
# `@TestOn`、用例 / 分组的 `testOn:`、`skip: !Platform.isWindows` 与
# `skip: Platform.isWindows ? false : ...`，以及用例开头的
# `if (!Platform.isWindows) return;` / `markTestSkipped(`（在 Linux 上什么都没验就算过）。以前只认文件头，逐条加门的用例
# （如 ctl_library_routes_test.dart）在 CI 上仍是零执行。同时放行 linux 的不算。
# `--match` 从 stdin 读一份测试源码，是就退出 0：build-multiplatform.yml 用它决定
# 改到的测试要不要开 Windows job。
# `--list` 打印整份清单；一个文件都没找到算红（多半是匹配写坏了）。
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
  --list) ;;
  *)
    echo "usage: $0 --list | --match < test.dart" >&2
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
printf '%s\n' "$list"
