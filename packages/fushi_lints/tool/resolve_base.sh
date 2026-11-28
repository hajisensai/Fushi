#!/usr/bin/env bash
# 定下 fushi_lints 门的基线提交，把它的完整 SHA 打到 stdout（说明走 stderr）。
#
#   bash packages/fushi_lints/tool/resolve_base.sh "<基线 SHA，可为空>"
#
# 基线取法：
#   - 给了 SHA（PR 的 base.sha / push 的 before）：就是它；
#   - 没给、或全零（手动触发、新分支首次 push）：origin 上 develop 的尖端。
#
# 硬约束：**本脚本不改变仓库的浅 / 深状态**。它会在开发者本机跑（那里的 .git 是
# 主 checkout 与全部 worktree 共用的完整克隆），而在完整克隆里带 --depth 的 fetch
# 会写 .git/shallow、把历史在那个提交处截断（2026-11-28 真的截断过一次共享仓库）。
# 所以：
#   - 基线提交本地已有：不取；
#   - 完整克隆里缺：不带任何 --depth / --shallow-* 地取；
#   - 只有仓库**本来就是**浅克隆（CI 的 fetch-depth: 1）时才只取那一个提交；
#   - 取不到就报错退出，不换别的取法。
# 守卫：fushi/test/tools/shallow_fetch_guard_test.dart（全仓脚本）与
# packages/fushi_lints/test/resolve_base_test.dart（本脚本的行为）。
set -euo pipefail

requested="${1:-}"

die() {
  echo "fushi_lints gate: $*" >&2
  exit 1
}

has_commit() {
  git cat-file -e "$1^{commit}" 2>/dev/null
}

shallow_before="$(git rev-parse --is-shallow-repository)"

# 把 origin 上的一个提交取到本地，仓库原来是浅是深就还是什么样。
fetch_commit() {
  if [[ "$shallow_before" == "true" ]]; then
    git fetch --quiet --no-tags --depth=1 origin "$1" >&2
  else
    git fetch --quiet --no-tags origin "$1" >&2
  fi
}

if [[ -z "$requested" || "$requested" =~ ^0+$ ]]; then
  tip="$(git ls-remote --exit-code origin refs/heads/develop)" ||
    die "问不到 origin 上 develop 的尖端，定不了基线"
  base="${tip%%[[:space:]]*}"
else
  base="$requested"
fi

if ! has_commit "$base"; then
  [[ "$base" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] ||
    die "基线 '$base' 不是本地已有的提交，也不是完整 SHA，没法向 origin 取"
  fetch_commit "$base" || die "向 origin 取基线提交 $base 失败"
  has_commit "$base" || die "取完仍然没有基线提交 $base"
fi

shallow_after="$(git rev-parse --is-shallow-repository)"
[[ "$shallow_after" == "$shallow_before" ]] ||
  die "仓库的浅克隆状态被改了（$shallow_before -> $shallow_after），这是本脚本的 bug"

git rev-parse "$base^{commit}"
