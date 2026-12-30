#!/usr/bin/env bash
# No network, no actual timeout. Exercise the same Bash entry point used by CI.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -f "$tmp/serve.log" "$tmp/out" "$tmp/err"; rmdir "$tmp"' EXIT
echo 'fixture startup message' > "$tmp/serve.log"

# Stand in for the runner's curl and clock, scoped to each invocation.
run_probe() (
  local scenario=$1 pid=$2
  curl() {
    [[ " $* " == *' --max-time '* ]] || exit 99
    if [[ ${!#} == */api/admin/status ]]; then
      [[ $scenario == ready ]] || return 22
      echo '{"downloads":{"backend":"embedded"}}'
    else
      [[ $scenario != timeout ]]
    fi
  }
  sleep() { SECONDS=$((SECONDS + 31)); }
  source ./server_smoke_status.sh "$pid" "$tmp/serve.log"
)

expect_failure() {
  if run_probe "$1" "$2" > "$tmp/out" 2> "$tmp/err"; then
    echo "unexpected success: $1" >&2
    exit 1
  fi
  [[ ! -s $tmp/out ]]
  grep -Fq "$3" "$tmp/err"
  grep -Fq "pid=$2, $4" "$tmp/err"
  grep -Fq 'fixture startup message' "$tmp/err"
}

run_probe ready "$$" > "$tmp/out" 2> "$tmp/err"
[[ ! -s $tmp/err ]]
grep -Fxq '{"downloads":{"backend":"embedded"}}' "$tmp/out"
expect_failure timeout "$$" 'did not become ready' running
expect_failure status "$$" 'status request failed' running
(true) &
child=$!
wait "$child"
expect_failure ready "$child" 'exited before admin was ready' exited
echo 'server smoke: ready, timeout, status failure and early exit passed'
