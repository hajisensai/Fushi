#!/usr/bin/env bash
# 定下 fushi_lints 门的基线提交，把它的完整 SHA 打到 stdout（说明走 stderr）。
#
#   bash packages/fushi_lints/tool/resolve_base.sh "<基线 SHA，可为空>"
#
# 基线取法：
#   - 给了 SHA（PR 的 base.sha / push 的 before）：就是它；
#   - 没给、或全零（手动触发、新分支首次 push）：origin 上 develop 的尖端。
#
# 硬约束：**本脚本不改变仓库的浅 / 深状态**（它也在开发者本机跑，那里的 .git 是
# 主 checkout 与全部 worktree 共用的完整克隆）：
#   - 基线提交本地已有：不取；
#   - 本地缺：交给 tool/git_fetch_commit.sh —— 全仓「在已有仓库里按需补一个提交」
#     的唯一实现，完整克隆里不带浅取参数，本来就是浅克隆（CI）才只取那一个提交；
#   - 取不到就报错退出，不换别的取法。
# 守卫：fushi/test/tools/shallow_fetch_guard_test.dart（全仓不许别处自己浅取）与
# packages/fushi_lints/test/resolve_base_test.dart（本脚本在真 git 仓库上的行为）。
set -euo pipefail

requested="${1:-}"

die() {
  echo "fushi_lints gate: $*" >&2
  exit 1
}

has_commit() {
  git cat-file -e "$1^{commit}" 2>/dev/null
}

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fetch_commit="$here/../../../tool/git_fetch_commit.sh"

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
  bash "$fetch_commit" origin "$base" || die "向 origin 取基线提交 $base 失败"
  has_commit "$base" || die "取完仍然没有基线提交 $base"
fi

git rev-parse "$base^{commit}"
