#!/usr/bin/env bash
# CI 入口：定下基线提交，再跑 fushi_lints 的门。
#
#   bash packages/fushi_lints/tool/ci_gate.sh "<基线 SHA，可为空>" [gate.dart 的其它参数...]
#
# 门的「只减不增」必须有基线可比（gate.dart 不给 --base 就不跑）。基线怎么定、
# 缺的提交怎么取（不改变仓库的浅 / 深状态）都在 resolve_base.sh。
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
base="$(bash "$here/resolve_base.sh" "${1:-}")"
shift || true

echo "fushi_lints gate: base = $base"
dart run packages/fushi_lints/tool/gate.dart --base="$base" "$@"
