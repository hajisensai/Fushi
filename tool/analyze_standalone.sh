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

# 用解析这些包的同一个 dart：SDK 选择只在 pub_get_standalone.sh 里写一次，这里经 --print-dart 取。
. "$root/tool/heavy_enter.sh"
heavy_enter "${BASH_SOURCE[0]}" "$@"

dart="$(bash "$root/tool/pub_get_standalone.sh" --print-dart)"

bash "$root/tool/pub_get_standalone.sh" --enforce-lockfile

# 每个包都分析完再判红：set -e 停在第一个红包时，后面的包一条诊断都不出（2026-12：
# fushi_lints 一红，tool/barrel_imports、tool/symindex 就没被分析到），修一个、推一次、
# 才看见下一个。
analyzed=0
failed=()
while IFS= read -r pkg; do
  [[ -n "$pkg" ]] || continue
  echo "==> dart analyze --fatal-infos ($pkg)"
  if ! (cd "$root/$pkg" && "$dart" analyze --fatal-infos); then
    failed+=("$pkg")
  fi
  analyzed=$((analyzed + 1))
done < <(bash "$root/tool/pub_get_standalone.sh" --list)

# 规模哨兵：清单读空与「全部通过」退出码一样。
if (( analyzed == 0 )); then
  echo "analyze_standalone: tool/pub_get_standalone.sh --list 一个包都没列出来，去修清单读取" >&2
  exit 1
fi

if (( ${#failed[@]} > 0 )); then
  echo "analyze_standalone: ${#failed[@]}/$analyzed 个包有诊断：${failed[*]}" >&2
  exit 1
fi
echo "analyze_standalone: $analyzed 个包全部通过"
