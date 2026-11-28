#!/usr/bin/env bash
# 把远端的一个提交（或 ref）取进**当前仓库**，仓库原来是浅是深就还是什么样。
#
#   bash tool/git_fetch_commit.sh <远端> <完整 SHA 或 ref>
#
# 全仓「在已有仓库里按需补一个提交」只有这一个实现：
#   - 完整克隆（开发者本机，.git 是主 checkout 与全部 worktree 共用的）：
#     不带任何浅取参数地取；
#   - 仓库**本来就是**浅克隆（CI 的 fetch-depth: 1）：只取那一个提交，不把整段
#     历史拖下来；
#   - 取完再量一次，浅 / 深状态变了就报错退出。
#
# 为什么不许各处自己写：在完整克隆里带浅取参数的 fetch 会写 .git 下的浅边界文件、
# 把历史在那个提交处截断（2026-11-28 真的截断过一次共享仓库：发布序号、
# merge-base、rebase --onto、blame 一起坏掉）。
# fushi/test/tools/shallow_fetch_guard_test.dart 只认本文件里下面那一处浅取参数；
# 仓库里别的任何一行出现浅取参数都要在那条守卫里逐行登记。要这个能力就调本脚本。
# 行为守卫：packages/fushi_lints/test/resolve_base_test.dart（真 git 仓库）。
set -euo pipefail

if [[ $# -ne 2 || -z "$1" || -z "$2" ]]; then
  echo "usage: bash tool/git_fetch_commit.sh <remote> <sha-or-ref>" >&2
  exit 64
fi
remote="$1"
want="$2"

shallow_before="$(git rev-parse --is-shallow-repository)"
if [[ "$shallow_before" == "true" ]]; then
  git fetch --quiet --no-tags --depth=1 "$remote" "$want" >&2
else
  git fetch --quiet --no-tags "$remote" "$want" >&2
fi

shallow_after="$(git rev-parse --is-shallow-repository)"
if [[ "$shallow_after" != "$shallow_before" ]]; then
  echo "git_fetch_commit: 仓库的浅克隆状态被改了（$shallow_before -> $shallow_after），这是本脚本的 bug" >&2
  exit 1
fi
