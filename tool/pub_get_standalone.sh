#!/usr/bin/env bash
# 解析不参加根 pub workspace 统一求解的包（各自的 pubspec.lock 入库）。
#
#   bash tool/pub_get_standalone.sh [dart pub get 的参数，如 --enforce-lockfile]
#   bash tool/pub_get_standalone.sh --list         # 只把清单打到 stdout（一行一个），不解析
#   bash tool/pub_get_standalone.sh --print-dart   # 只把选中的 dart 路径打到 stdout，不解析
#
# 为什么有包不进 workspace：workspace 全体成员共用一份版本求解。analyzer 插件
# （packages/fushi_lints）要的 analyzer 大版本由分析服务器定，应用侧代码生成器
# （drift_dev / build_runner 一族）要的 analyzer 大版本由它们各自的发布节奏定，两边
# 放进同一次求解就互相卡死。插件本来也不走 workspace 的解析结果：分析服务器把它
# 当路径依赖装进自己的目录、单独求解（见 packages/fushi_lints/CLAUDE.md）。这里的
# 解析只给「直接跑这个包自己的代码」用——它的门（tool/gate.dart）与包测试。
#
# 本机 bootstrap（tool/bootstrap.ps1 / tool/bootstrap.sh / melos bootstrap 的 post
# 钩子）、dist worker 的 prepare、CI 的门入口都调本脚本，清单只在这里写一次。
# 对齐守卫：fushi/test/build/standalone_packages_guard_test.dart。
set -euo pipefail

# 根 tool/ 下自带 pubspec 的小工具（barrel_imports、symindex）同理：它们直接用
# analyzer 14 的 API，进不了 workspace。它们也登记在这里，因为格式化器按「文件属于
# 哪个包」取语言版本——没解析的包会被算给根包 fushi_workspace、按另一个语言版本
# 排版，于是「本机跑过这个工具（解析过）」与「CI（没解析）」排出两种风格。
# tool/dart_format.sh 开跑前自检每个包都已解析，没解析就拒绝。
#
# 仓库相对路径，一行一个。
standalone_packages=(
  packages/fushi_lints
  tool/barrel_imports
  tool/symindex
)

# 与根 workspace 那次 pub get 用同一份 SDK 自带的 dart：本 checkout 的 Flutter SDK 条目
# （.dart_tool/fushi_flutter_root，ci/apply-patches.sh 建）优先，其次 FLUTTER_ROOT（bootstrap.ps1 /
# CI 会设成条目），再其次 PATH 上 flutter 旁边的 dart，最后才是 PATH 上的 dart。
# 这是唯一一份选择逻辑：别的脚本（tool/analyze_standalone.sh）经 --print-dart 取同一个结果，
# 不另抄一份。
#
# FLUTTER_ROOT 在 Windows 上是 `C:\x\flutter` 这种反斜杠路径，先换成 Git Bash 认的正斜杠；
# 模式与替换各自加单引号（'\' 换成 '/'），不靠数反斜杠的转义层数。POSIX 路径里没有反斜杠，
# 原样不变。
#
# 取的是 SDK 自带的可执行文件（bin/cache/dart-sdk/bin/dart），不是 bin/dart 启动器：启动器每次先抢
# 整份 SDK 的启动锁，Windows 上（shared.bat :acquire_lock）抢不到就一声不吭地空转、不设上限，macOS 上
# （shared.sh，没有 flock 时用 mkdir 当锁）被强杀过一次就再也抢不到；SDK 条目全机共用，别的 worktree
# 占着锁这里就卡住（BUG-7125）。条目是建好才登记的，不需要启动器替它更新。SDK 还没有自带 dart 时才
# 用启动器（它会去下载）。
# shellcheck source=git_hooks/git_env.sh
if [[ -f "$(dirname "${BASH_SOURCE[0]}")/git_hooks/git_env.sh" ]]; then
  . "$(dirname "${BASH_SOURCE[0]}")/git_hooks/git_env.sh"
fi
dart_of_sdk() {
  if declare -F fushi_bundled_dart >/dev/null && fushi_bundled_dart "$1"; then return; fi
  printf '%s\n' "$1/bin/dart"
}
select_dart() {
  # The checkout's Flutter SDK entry (fushi/tool/flutter_sdk_store.dart) first:
  # the SDK the root pub get resolved with.
  local record entry
  record="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/.dart_tool/fushi_flutter_root"
  if [[ -f "$record" ]]; then
    entry="$(sed -n 1p "$record" | tr -d '\r')"
    # Only a complete entry (its manifest is written last), as
    # tool/flutter_sdk_env.sh judges it; anything else falls through.
    if [[ -n "$entry" && -f "$entry/bin/cache/fushi-sdk-entry.json" &&
          -x "$entry/bin/dart" ]]; then
      dart_of_sdk "$entry"
      return
    fi
  fi
  if [[ -n "${FLUTTER_ROOT:-}" ]]; then
    local flutter_root="${FLUTTER_ROOT//'\'/'/'}"
    if [[ -x "$flutter_root/bin/dart" ]]; then
      dart_of_sdk "$flutter_root"
      return
    fi
  fi
  if command -v flutter >/dev/null 2>&1; then
    dart_of_sdk "$(dirname "$(dirname "$(command -v flutter)")")"
    return
  fi
  printf '%s\n' dart
}

# 别的脚本要逐包做事 / 要用同一个 dart 时从这里取，不另抄一份。
case "${1:-}" in
  --list)
    printf '%s\n' "${standalone_packages[@]}"
    exit 0
    ;;
  --print-dart)
    select_dart
    exit 0
    ;;
esac

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dart="$(select_dart)"
# 启动器会给 pub 设 FLUTTER_ROOT；直接起自带的 dart 就由这里设，认的还是同一份 SDK。
case "$dart" in
  */bin/cache/dart-sdk/bin/dart | */bin/cache/dart-sdk/bin/dart.exe)
    export FLUTTER_ROOT="${dart%/bin/cache/dart-sdk/bin/dart*}"
    ;;
esac

for pkg in "${standalone_packages[@]}"; do
  echo "==> dart pub get $* ($pkg)" >&2
  # pub 的进度输出走 stderr：调用方（门的 --list-mounts）要拿干净的 stdout。
  (cd "$root/$pkg" && "$dart" pub get "$@") >&2
done
