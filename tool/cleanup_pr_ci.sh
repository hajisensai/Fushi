#!/usr/bin/env bash
# Cancel the still-queued / running CI of closed PRs and superseded develop pushes, then
# delete the Actions caches scoped to closed PRs' merge refs. Two callers:
#   * .github/workflows/cache-cleanup.yml              -- `pull_request: closed`, same-repo PRs
#   * .github/workflows/supersede-develop-releases.yml -- push to develop, `workflow_run` after
#                                                         cache-cleanup completes for a closed fork PR,
#                                                         and schedule (catches conflicted closed PRs):
#                                                         everything whose PR is no longer open (fork
#                                                         PRs included) plus superseded non-release
#                                                         develop push runs
#
# Most runs of a closed PR are gone before this starts: the PR workflows listen to
# `closed` themselves and GitHub cancels by concurrency group, without a runner
# (docs/agent/ci.md). This takes what that cannot: jobs that ignore a plain cancel, PRs
# closed while they conflict with their base (GitHub sends no event), fork PRs closed
# without merging, superseded develop runs, and the caches.
#
# Why not `pull_request_target` for fork PRs (their `pull_request` token is read-only):
# GitHub blocks it for public repositories by default. `push` to develop, `workflow_run`
# and `schedule` all run develop's own workflow file with a writable token without ever
# checking out fork code.
#
# Modes (env):
#   single PR  : REPO, PR_NUMBER, HEAD_REPO, HEAD_BRANCH
#   all closed : REPO, CLEANUP_ALL_CLOSED=1. Judged by the present state, not by what one
#                push merged, so a run replaced by a newer push loses nothing.
# Optional: SKIP_WORKFLOW_PATHS (space-separated workflow paths never cancelled),
#           CLEANUP_FORCE_AFTER_SECONDS (90), CLEANUP_DRY_RUN=1 (print, change nothing).
set -euo pipefail

: "${REPO:?REPO is required}"
force_after="${CLEANUP_FORCE_AFTER_SECONDS:-90}"
dry="${CLEANUP_DRY_RUN:-}"
summary="${GITHUB_STEP_SUMMARY:-/dev/null}"

# Every active pull_request run: id, head repository, head branch, workflow path, name.
#
# Only runs triggered by pull_request / pull_request_target. Query by status only and compare branch / repository in
# bash: the runs API with branch= returned a stale result set (09-07 data on 09-30), and
# the fork-controlled branch name then never enters a URL or jq.
active_pr_runs() {
  local status
  for status in requested pending waiting queued in_progress; do
    gh api -X GET "repos/$REPO/actions/runs" -f status="$status" -f per_page=100 --paginate \
      --jq '.workflow_runs[] | select(.event == "pull_request" or .event == "pull_request_target") | "\(.id)\t\(.head_repository.full_name // "?")\t\(.head_branch)\t\(.path)\t\(.name)"'
  done | sort -u
}

# Cancel the runs listed in $1 (lines of active_pr_runs), force-cancel what ignores it.
cancel_runs() {
  local cancelled=0 requested="" id head_repo head_branch path name
  while IFS=$'\t' read -r id head_repo head_branch path name; do
    [ -n "${id:-}" ] || continue
    case " ${SKIP_WORKFLOW_PATHS:-} " in *" $path "*) continue ;; esac
    if [ -n "$dry" ]; then
      echo "DRY RUN: would cancel run $id ($name)"
      continue
    fi
    if gh api -X POST "repos/$REPO/actions/runs/$id/cancel" >/dev/null 2>&1; then
      echo "Cancelled run $id ($name)"
      cancelled=$((cancelled + 1))
      requested="$requested $id"
    else
      echo "Run $id ($name) could not be cancelled (probably already finished)"
    fi
  done <<< "$1"

  # A plain cancel does not stop `if: always()` jobs / steps (2026-09-30: three runs
  # stayed in_progress after cancel): wait one round, force-cancel what still runs.
  local deadline pending still
  deadline=$(( $(date +%s) + force_after ))
  pending="$requested"
  while [ -n "$pending" ] && [ "$(date +%s)" -lt "$deadline" ]; do
    sleep 10
    still=""
    for id in $pending; do
      [ "$(gh api "repos/$REPO/actions/runs/$id" --jq .status 2>/dev/null || true)" = "completed" ] || still="$still $id"
    done
    pending="$still"
  done
  for id in $pending; do
    [ "$(gh api "repos/$REPO/actions/runs/$id" --jq .status 2>/dev/null || true)" = "completed" ] && continue
    gh api -X POST "repos/$REPO/actions/runs/$id/force-cancel" >/dev/null 2>&1 \
      && echo "Force-cancelled run $id (ignored the plain cancel for ${force_after}s)" \
      || echo "::warning title=Force-cancel failed::run $id"
  done
  echo "Cancelled $cancelled leftover CI run(s)." >> "$summary"
}

# Delete the caches listed in $1 (lines: id, size, key).
#
# Caches are bucketed per ref: what a PR run saved under refs/pull/<N>/merge is never
# read again once the PR is closed, but GitHub only evicts it after 7 days without
# access -- quota (10 GB) the develop caches then lose. Called after the cancels, so no
# still-running job writes a new one afterwards.
delete_caches() {
  local freed=0 count=0 id size key
  while IFS=$'\t' read -r id size key; do
    [ -n "${id:-}" ] || continue
    if [ -n "$dry" ]; then
      echo "DRY RUN: would delete cache $key ($((size / 1024 / 1024)) MB)"
      continue
    fi
    echo "Deleting $key ($((size / 1024 / 1024)) MB, id=$id)"
    # By id is exact; a failure does not fail the run (LRU may have evicted it).
    gh api -X DELETE "repos/$REPO/actions/caches/$id" \
      || echo "::warning title=Cache delete failed::$key"
    freed=$((freed + size))
    count=$((count + 1))
  done <<< "$1"
  echo "Deleted $count cache(s) of closed PRs, freed $((freed / 1024 / 1024)) MB." >> "$summary"
}

if [ -n "${CLEANUP_ALL_CLOSED:-}" ]; then
  # Which ones is decided in tool/ci_queue.mjs, the same for the maintainer's machine: runs of
  # closed PRs, of a PR's old head, and of develop pushes that later ones replaced.
  leftover="$(node "$(dirname "$0")/ci_queue.mjs" stale)"
  cancel_runs "$leftover"

  caches="$(gh api --paginate "repos/$REPO/actions/caches?per_page=100" \
    --jq '.actions_caches[] | select(.ref | test("^refs/pull/[0-9]+/merge$")) | "\(.ref | split("/")[2])\t\(.id)\t\(.size_in_bytes)\t\(.key)"')"
  # Listed after the caches, for the same reason as in ci_queue.mjs; an assignment of its
  # own, so a failed query ends the script instead of looking like "no open PR".
  open_numbers="$(gh api "repos/$REPO/pulls?state=open&per_page=100" --paginate --jq '.[].number')"
  unread=""
  while IFS=$'\t' read -r number rest; do
    [ -n "${number:-}" ] || continue
    grep -qxF -- "$number" <<< "$open_numbers" || unread+="$rest"$'\n'
  done <<< "$caches"
  delete_caches "$unread"
else
  : "${PR_NUMBER:?PR_NUMBER is required}" "${HEAD_REPO:?HEAD_REPO is required}" "${HEAD_BRANCH:?HEAD_BRANCH is required}"
  echo "== PR #$PR_NUMBER ($HEAD_REPO:$HEAD_BRANCH)"
  runs="$(active_pr_runs)"
  leftover=""
  while IFS=$'\t' read -r id head_repo head_branch rest; do
    [ -n "${id:-}" ] || continue
    [ "$head_branch" = "$HEAD_BRANCH" ] || continue
    # Only runs from this PR's own head repository count.
    [ "$head_repo" = "$HEAD_REPO" ] || continue
    leftover+="$id"$'\t'"$head_repo"$'\t'"$head_branch"$'\t'"$rest"$'\n'
  done <<< "$runs"
  cancel_runs "$leftover"
  caches="$(gh api --paginate "repos/$REPO/actions/caches?per_page=100&ref=refs/pull/$PR_NUMBER/merge" \
    --jq '.actions_caches[] | "\(.id)\t\(.size_in_bytes)\t\(.key)"')"
  delete_caches "$caches"
fi

# Quota report: warn, never fail -- this job reclaims, it does not gate.
read -r bytes entries <<< "$(gh api "repos/$REPO/actions/cache/usage" \
  --jq '"\(.active_caches_size_in_bytes) \(.active_caches_count)"')"
mb=$((bytes / 1024 / 1024))
echo "Repository cache usage: ${mb} MB in ${entries} entries (limit 10240 MB)." >> "$summary"
if [ "$mb" -gt 10240 ]; then
  echo "::warning title=Actions cache over quota::${mb} MB > 10240 MB; GitHub is LRU-evicting."
fi
