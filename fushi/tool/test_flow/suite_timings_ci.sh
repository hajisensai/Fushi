#!/usr/bin/env bash
# The suite timing table a CI run partitions its unit-test shards by
# (fushi/tool/test_flow/suite_timings.dart has the why). Run from fushi/ with
# GH_TOKEN (actions: read) and GITHUB_REPOSITORY set.
#
#   suite_timings_ci.sh pick
#       Once per run (main.yml plan, release.yml suite-timings-pick): the id of
#       the newest unexpired `suite-timings` artifact a develop run of this
#       repository uploaded (release.yml suite-timings job), written as
#       `artifact=<id>` to $GITHUB_OUTPUT; empty when there is none or the
#       lookup fails, and every shard then uses the checked-in table. Never
#       fails: the checked-in table is a complete fallback.
#   suite_timings_ci.sh fetch <artifact-id or empty> <out.json>
#       In every shard (and the merge job): that one artifact by id (immutable,
#       so every shard reads the same bytes), else the checked-in table. Fails
#       when the chosen artifact cannot be read: a shard silently falling back
#       would partition differently from its siblings and run or skip suites
#       twice.
set -euo pipefail

checked_in=tool/test_flow/suite_timings.json

case "${1:-}" in
  pick)
    # Newest first; only artifacts of this repository's own develop runs (a
    # fork PR can name its branch develop too).
    query='[.artifacts[]
      | select(.expired == false)
      | select(.workflow_run.head_branch == "develop")
      | select(.workflow_run.head_repository_id == .workflow_run.repository_id)]
      | sort_by(.created_at) | reverse | .[0].id // empty'
    if id="$(gh api "repos/$GITHUB_REPOSITORY/actions/artifacts?name=suite-timings&per_page=100" --jq "$query")"; then
      :
    else
      echo "::warning title=Suite timings::artifact lookup failed; the shards use the checked-in $checked_in"
      id=""
    fi
    echo "artifact=$id" >> "$GITHUB_OUTPUT"
    if [ -n "$id" ]; then
      echo "::notice title=Suite timings::shards are balanced by artifact $id (newest suite-timings of develop)"
    else
      echo "::notice title=Suite timings::no suite-timings artifact of develop; the shards use the checked-in $checked_in"
    fi
    ;;
  fetch)
    id="${2:-}"
    out="${3:?usage: suite_timings_ci.sh fetch <artifact-id or empty> <out.json>}"
    mkdir -p "$(dirname "$out")"
    if [ -z "$id" ]; then
      cp "$checked_in" "$out"
      echo "Suite timings: checked-in $checked_in"
    else
      zip="$(mktemp)"
      gh api "repos/$GITHUB_REPOSITORY/actions/artifacts/$id/zip" > "$zip"
      unzip -p "$zip" suite_timings.json > "$out"
      rm -f "$zip"
      echo "Suite timings: artifact $id"
    fi
    python3 -c '
import json, sys
suites = json.load(open(sys.argv[1]))["suites"]
assert isinstance(suites, dict) and suites, "no suites"
print(f"{len(suites)} suites timed")
' "$out"
    sha256sum "$out"
    ;;
  *)
    echo "usage: suite_timings_ci.sh pick | fetch <artifact-id or empty> <out.json>" >&2
    exit 64
    ;;
esac
