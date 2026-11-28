#!/usr/bin/env bash
# CI 入口：定下基线提交，再跑 fushi_lints 的门。
#
#   bash packages/fushi_lints/tool/ci_gate.sh "<基线 SHA，可为空>" [gate.dart 的其它参数...]
#
# 门的「只减不增」必须有基线可比（gate.dart 不给 --base 就不跑）。基线取法：
#   - PR：事件里的 base.sha；
#   - push：事件里的 before；
#   - 手动触发、或新分支首次 push（before 全零）：origin/develop 的尖端。
# 浅克隆里没有基线提交时只取它那一个提交（门只读它的树）。
set -euo pipefail

base="${1:-}"
shift || true

if [[ -z "$base" || "$base" =~ ^0+$ ]]; then
  git fetch --no-tags --depth=1 origin develop
  base="$(git rev-parse FETCH_HEAD)"
elif ! git cat-file -e "${base}^{commit}" 2>/dev/null; then
  git fetch --no-tags --depth=1 origin "$base"
fi

echo "fushi_lints gate: base = $base"
dart run packages/fushi_lints/tool/gate.dart --base="$base" "$@"
