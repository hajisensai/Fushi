#!/usr/bin/env bash
# 分析不参加根 pub workspace 的包（清单只在 tool/pub_get_standalone.sh）。
#
#   bash tool/analyze_standalone.sh
#
# 为什么单独一步：这些包不是 workspace 成员，`fushi/` 下的 `flutter analyze` 看不到它们；
# packages/fushi_lints 又不挂自己的插件，不在 main.yml「Analyze packages that mount
# fushi_lints」的挂载点清单里。于是它们的 analyze 红（2026-12：fushi_lints/lib 里一批没用的
# `package:analyzer/dart/ast/visitor.dart` import 与一个没人调用的私有方法）在 PR 上没有任何
# 一步会报，一路带进 develop。本脚本由 main.yml 的快门（每条 PR 都跑，不看改动范围）与
# ci-config-gate.yml（改 tool/** 的 PR）调用，对齐守卫
# fushi/test/build/standalone_packages_guard_test.dart。
#
# --fatal-infos：与 fushi/ 的 `flutter analyze`（info 也判红）同一口径。
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# 与 pub_get_standalone.sh 同一份 SDK 选择。
if [[ -n "${FLUTTER_ROOT:-}" && -x "${FLUTTER_ROOT//\//}/bin/dart" ]]; then
  dart="${FLUTTER_ROOT//\//}/bin/dart"
elif command -v flutter >/dev/null 2>&1; then
  dart="$(dirname "$(command -v flutter)")/dart"
else
  dart=dart
fi

bash "$root/tool/pub_get_standalone.sh" --enforce-lockfile

analyzed=0
while IFS= read -r pkg; do
  [[ -n "$pkg" ]] || continue
  echo "==> dart analyze --fatal-infos ($pkg)"
  (cd "$root/$pkg" && "$dart" analyze --fatal-infos)
  analyzed=$((analyzed + 1))
done < <(bash "$root/tool/pub_get_standalone.sh" --list)

# 规模哨兵：清单读空与「全部通过」退出码一样。
if (( analyzed == 0 )); then
  echo "analyze_standalone: tool/pub_get_standalone.sh --list 一个包都没列出来，去修清单读取" >&2
  exit 1
fi
