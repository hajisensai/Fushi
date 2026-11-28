#!/usr/bin/env bash
# 解析不参加根 pub workspace 统一求解的包（各自的 pubspec.lock 入库）。
#
#   bash tool/pub_get_standalone.sh [dart pub get 的参数，如 --enforce-lockfile]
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

# 仓库相对路径，一行一个。
standalone_packages=(
  packages/fushi_lints
)

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# 与根 workspace 那次 pub get 用同一份 SDK：FLUTTER_ROOT（bootstrap.ps1 / CI 的
# flutter-action 会设）优先，其次 PATH 上 flutter 旁边的 dart。
if [[ -n "${FLUTTER_ROOT:-}" && -x "${FLUTTER_ROOT//\\//}/bin/dart" ]]; then
  dart="${FLUTTER_ROOT//\\//}/bin/dart"
elif command -v flutter >/dev/null 2>&1; then
  dart="$(dirname "$(command -v flutter)")/dart"
else
  dart=dart
fi

for pkg in "${standalone_packages[@]}"; do
  echo "==> dart pub get $* ($pkg)" >&2
  # pub 的进度输出走 stderr：调用方（门的 --list-mounts）要拿干净的 stdout。
  (cd "$root/$pkg" && "$dart" pub get "$@") >&2
done
