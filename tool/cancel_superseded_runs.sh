#!/usr/bin/env bash
# Cancel an older develop/main release run once a newer push has queued its own
# run behind it -- but only while the old run is still young.
#
# Called by .github/workflows/supersede-develop-releases.yml on every push to
# develop/main. It is deliberately NOT a job inside the release workflows: since
# #1798 those group their push runs per branch (cancel-in-progress: false), so a
# new run -- and any job in it -- stays pending until the running one finishes,
# by which time there is nothing left to cancel. A separate workflow is outside
# that group and starts right away.
#
# Rule (optimum of a simulation over the 542 release-triggering develop pushes of
# 2026-09, with the measured sharded run durations; see the PR/commit message):
#   cancel the running push run of the same workflow + branch when its first real
#   job started less than SUPERSEDE_WINDOW_MINUTES (8) before the NEW run was
#   created, and less than SUPERSEDE_MAX_ELAPSED_MINUTES (10) before now.
#   * T = 8 minimises push -> published latency (Android mean 36.6 -> 32.2 min,
#     p90 51.8 -> 42.7; desktop 42.6 -> 37.6 / 59.6 -> 50.0) while still saving
#     ~7% runner (macOS 32.6 -> 30.3 min/h). "Always cancel" starves publishing
#     during push bursts (p90 90-100 min); 5-11 is a flat optimum.
#   * The 10 min cap keeps us away from uploads: the earliest publish step seen is
#     at ~10.7 min into the Android build job; desktop publish waits for all legs.
#   Runs are judged by their JOBS' start (run_started_at is only the creation time
#   and keeps ticking while jobs wait for runners).
# If the push did not trigger a release run (path filters), the newest active push run
# is the one to judge by: a run of an earlier push may still wait behind the running
# one. When there is no such run, the running one is the newest release-relevant commit
# and is kept.
#
# No starvation. A release run takes longer than the time between two merges, so
# "young runs are cancelled" alone could cancel every one of them for as long as the
# merges keep coming. Hence: nothing is cancelled once the last push run that finished
# (success or failure) is more than SUPERSEDE_MAX_GAP_MINUTES (30) old. From then on the
# run that holds the group keeps it to the end, whatever is pushed, and the one waiting
# behind it is always the newest push. An unknown last finish counts as too long ago.
#
# Queries filter only by status and compare branch / event / sha in bash: with
# `branch=` the runs API has served stale result sets (09-07 data on 09-30).
# A plain cancel does not stop `if: always()` jobs / steps (desktop publish, macOS
# signing), so runs still going after SUPERSEDE_FORCE_AFTER_SECONDS are
# force-cancelled.
#
# Env: GH_TOKEN (actions: write), REPO (owner/name), HEAD_SHA (this push),
#      BRANCH (develop/main), WORKFLOWS (space-separated workflow file names),
#      SUPERSEDE_WINDOW_MINUTES (8), SUPERSEDE_MAX_ELAPSED_MINUTES (10),
#      SUPERSEDE_MAX_GAP_MINUTES (30),
#      SUPERSEDE_FORCE_AFTER_SECONDS (90), SUPERSEDE_WAIT_FOR_RUN_SECONDS (90).
#      Testing: SUPERSEDE_DRY_RUN=1, SUPERSEDE_NOW=<iso time>.
set -euo pipefail

: "${REPO:?REPO is required}"
: "${HEAD_SHA:?HEAD_SHA is required}"
: "${BRANCH:?BRANCH is required}"
: "${WORKFLOWS:?WORKFLOWS is required}"
window="${SUPERSEDE_WINDOW_MINUTES:-8}"
max_elapsed="${SUPERSEDE_MAX_ELAPSED_MINUTES:-10}"
max_gap="${SUPERSEDE_MAX_GAP_MINUTES:-30}"
force_after="${SUPERSEDE_FORCE_AFTER_SECONDS:-90}"
wait_for_run="${SUPERSEDE_WAIT_FOR_RUN_SECONDS:-90}"
statuses="requested pending waiting queued in_progress"

# Portable UTC timestamp subtraction (GNU date on Linux/Git Bash; BSD date on macOS).
gnu_date=0
if date --version >/dev/null 2>&1; then
  gnu_date=1
fi
utc_minutes_ago() {
  local base="$1" mins="$2"
  if [ "$gnu_date" -eq 1 ]; then
    date -u -d "$base - ${mins} minutes" +%Y-%m-%dT%H:%M:%SZ
  elif [ "$base" = now ]; then
    date -u -v"-${mins}M" +%Y-%m-%dT%H:%M:%SZ
  else
    date -u -j -v"-${mins}M" -f '%Y-%m-%dT%H:%M:%SZ' "$base" +%Y-%m-%dT%H:%M:%SZ
  fi
}

# All active runs of one workflow as TSV: id, sha, branch, event, status, created_at.
active_runs() {
  local wf="$1" st
  for st in $statuses; do
    gh api -X GET "repos/$REPO/actions/workflows/$wf/runs" -f status="$st" -f per_page=100 --paginate \
      --jq '.workflow_runs[] | [.id, .head_sha, .head_branch, .event, .status, .created_at] | @tsv'
  done | sort -u
}

requested=""
for wf in $WORKFLOWS; do
  # 1. The run this push created (it may appear a few seconds after the push).
  new_id=""; new_created=""
  deadline=$(( $(date +%s) + wait_for_run ))
  while :; do
    while IFS=$'\t' read -r id sha br ev st created; do
      if [ "$sha" = "$HEAD_SHA" ] && [ "$br" = "$BRANCH" ] && [ "$ev" = "push" ]; then
        new_id="$id"; new_created="$created"
      fi
    done < <(active_runs "$wf")
    [ -n "$new_id" ] && break
    [ "$(date +%s)" -ge "$deadline" ] && break
    sleep 10
  done
  if [ -z "$new_id" ]; then
    echo "$wf: this push ($HEAD_SHA) created no active run; judging by the newest active push run."
    while IFS=$'\t' read -r id sha br ev st created; do
      if [ "$br" = "$BRANCH" ] && [ "$ev" = "push" ] && [ "$id" -gt "${new_id:-0}" ]; then
        new_id="$id"; new_created="$created"
      fi
    done < <(active_runs "$wf")
    [ -n "$new_id" ] || continue
  fi

  # The last push run on this branch that ran to its end.
  finished="$(gh api -X GET "repos/$REPO/actions/workflows/$wf/runs" -f status=completed -f per_page=100 \
    --jq '.workflow_runs[] | select(.conclusion == "success" or .conclusion == "failure") | [.head_branch, .event, .updated_at] | @tsv' \
    | awk -F'\t' -v b="$BRANCH" '$1 == b && $2 == "push" && $3 > last { last = $3 } END { print last }')"
  gap_cutoff="$(utc_minutes_ago "${SUPERSEDE_NOW:-now}" "$max_gap")"
  if [[ ! "$finished" > "$gap_cutoff" ]]; then
    echo "$wf: the last push run finished ${finished:-(unknown)}, more than ${max_gap} min ago -> the running one runs to its end."
    continue
  fi

  push_cutoff="$(utc_minutes_ago "$new_created" "$window")"
  safety_cutoff="$(utc_minutes_ago "${SUPERSEDE_NOW:-now}" "$max_elapsed")"
  echo "$wf: new run $new_id (created $new_created). Cancel older $BRANCH push runs whose first job started after $push_cutoff and after $safety_cutoff, or not started."

  # 2. Older active push runs on the same branch.
  while IFS=$'\t' read -r id sha br ev st created; do
    [ "$br" = "$BRANCH" ] && [ "$ev" = "push" ] && [ "$id" -lt "$new_id" ] || continue
    first="$(gh api "repos/$REPO/actions/runs/$id/jobs?per_page=100" \
      --jq '[.jobs[] | select(.started_at != null) | .started_at] | min // ""')"
    if [ -z "$first" ]; then
      verdict="superseded (no job started yet)"
    elif [[ "$first" > "$push_cutoff" && "$first" > "$safety_cutoff" ]]; then
      verdict="superseded (first job started $first)"
    else
      echo "  run $id: first job started $first -> keep (ran >= ${window} min before the push, or may be publishing)"
      continue
    fi
    if [ "${SUPERSEDE_DRY_RUN:-}" = "1" ]; then
      echo "  run $id: $verdict -> [dry run] would cancel"
      continue
    fi
    # A run can finish between the listing and the cancel (409); that is fine.
    if gh api -X POST "repos/$REPO/actions/runs/$id/cancel" >/dev/null; then
      echo "::notice title=Superseded run cancelled::$wf run $id: $verdict; newer push run $new_id"
      requested="$requested $id"
    else
      echo "::warning title=Cancel skipped::run $id could not be cancelled (probably already finished)"
    fi
  done < <(active_runs "$wf")
done
[ -n "$requested" ] || exit 0

# 3. Force-cancel whatever ignored the plain cancel (always() jobs / steps).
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
  if gh api -X POST "repos/$REPO/actions/runs/$id/force-cancel" >/dev/null; then
    echo "::notice title=Superseded run force-cancelled::run $id ignored the plain cancel for ${force_after}s (always() jobs)"
  else
    echo "::warning title=Force-cancel failed::run $id"
  fi
done
