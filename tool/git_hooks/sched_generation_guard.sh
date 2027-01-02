#!/usr/bin/env bash
# Refuses a commit that gives the scheduler a number (kSchedGeneration in
# fushi/tool/sched/sched_protocol.dart, "generation" in sched_generation.json).
# develop does that after the merge (fushi/tool/sched_generation.dart); two
# branches that each did it took the same one. A number that comes in with a
# merge of develop is not new and passes. Of the index, not of the working tree:
# that is what will be committed. Called by secret_guard.sh `staged`, which
# every installed pre-commit / pre-merge-commit runs.
set -euo pipefail

code=fushi/tool/sched/sched_protocol.dart
record=fushi/tool/sched/sched_generation.json
if git diff --cached --quiet -- "$code" "$record"; then exit 0; fi

# The number in $1:<file> by the pattern $3, or nothing.
number() {
  git show "$1:$2" 2>/dev/null | sed -n "$3" | sed -n 1p || true
}
in_code='s/^const int kSchedGeneration = \([0-9][0-9]*\);.*/\1/p'
in_record='s/.*"generation": *\([0-9][0-9]*\).*/\1/p'

check() {
  local file="$1" pattern="$2" now head newest=0 ref n
  now="$(number '' "$file" "$pattern")"
  head="$(number HEAD "$file" "$pattern")"
  if [ -z "$now" ] || [ -z "$head" ] || [ "$now" = "$head" ]; then return 0; fi
  for ref in MERGE_HEAD origin/develop; do
    n="$(number "$ref" "$file" "$pattern")"
    if [ -n "$n" ] && [ "$n" -gt "$newest" ]; then newest="$n"; fi
  done
  if [ "$now" -ge "$head" ] && [ "$now" -le "$newest" ]; then return 0; fi
  echo "scheduler generation: $file says $now, and no branch numbers the scheduler (here: $head, newest on develop: $newest)." >&2
  echo "develop gives it the next number after the merge. Take the change back:" >&2
  echo "  git checkout HEAD -- $record    and kSchedGeneration = $head in $code" >&2
  echo "Something only the new scheduler knows says since: kSchedSinceThis (fushi/tool/test_flow/sched_since_this.dart)." >&2
  return 1
}
check "$code" "$in_code"
check "$record" "$in_record"
