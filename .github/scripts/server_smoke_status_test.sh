#!/usr/bin/env bash
# No network, no actual timeout. Run the same functions, shell options and call
# order as the CI smoke steps, against a real child process standing in for the
# server.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -f "$tmp/serve.log" "$tmp/out" "$tmp/err" "$tmp/pid"; rmdir "$tmp"' EXIT

# Stand in for the runner's curl and clock.
curl() {
  [[ " $* " == *' --max-time '* ]] || return 99
  case " $* " in
    *'/api/admin/status '*)
      [[ $scenario != status ]] || return 22
      echo '{"downloads":{"backend":"embedded"}}' ;;
    *'/api/admin/models '*)
      [[ $scenario != models ]] || return 22
      if [[ $scenario == crash ]]; then
        # The server dies while handling the request: curl sees an empty reply,
        # and only because the process is already gone.
        kill -SEGV "$(cat "$tmp/pid")"
        while kill -0 "$(cat "$tmp/pid")" 2>/dev/null; do command sleep 0.05; done
        return 52
      fi
      echo '{"asr":[]}' ;;
    *) [[ $scenario != timeout ]] ;;
  esac
}
sleep() { SECONDS=$((SECONDS + 31)); }
export -f curl sleep
export tmp

step='
  if [[ $scenario == early ]]; then
    (echo "fixture startup message"; exit 3) > "$tmp/serve.log" 2>&1 &
  elif [[ $scenario == silent ]]; then
    (exec sleep 60) > "$tmp/serve.log" 2>&1 &
  else
    (echo "fixture startup message"; exec sleep 60) > "$tmp/serve.log" 2>&1 &
  fi
  pid=$!
  echo "$pid" > "$tmp/pid"
  source ./server_smoke_status.sh
  server_smoke_watch "$pid" "$tmp/serve.log"
  until [[ -s $tmp/serve.log || $scenario == silent ]]; do command sleep 0.05; done
  if [[ $scenario == early ]]; then while kill -0 "$pid" 2>/dev/null; do command sleep 0.05; done; fi
  status="$(server_smoke_status)"
  echo "$status"
  models="$(server_smoke_get /api/admin/models)"
  echo "$models"
  [[ $scenario != criterion && $scenario != silent ]] || { echo "::error::criterion failed"; exit 1; }
  kill "$pid"; wait "$pid" || true
'

run_step() {
  code=0
  # The step waits for this log to fill: it must not see the previous scenario's.
  : > "$tmp/serve.log"
  scenario=$1 bash -euo pipefail -c "$step" > "$tmp/out" 2> "$tmp/err" || code=$?
  if kill -0 "$(cat "$tmp/pid")" 2>/dev/null; then
    echo "$1: the server outlived the step" >&2
    exit 1
  fi
}

# expect_failure <scenario> <exit code> <text printed at the failing stage> <state>
expect_failure() {
  run_step "$1"
  if (( code != $2 )) \
    || ! grep -Fq -- "$3" "$tmp/out" "$tmp/err" \
    || ! grep -Eq -- "pid=$(cat "$tmp/pid"), $4" "$tmp/err" \
    || [[ $(grep -Fc "${5:-serve.log | fixture startup message}" "$tmp/err") != 1 ]]; then
    echo "$1: unexpected diagnostics (exit $code)" >&2
    cat "$tmp/out" "$tmp/err" >&2
    exit 1
  fi
}

run_step ready
(( code == 0 ))
[[ ! -s $tmp/err ]]
[[ $(cat "$tmp/out") == $'{"downloads":{"backend":"embedded"}}\n{"asr":[]}' ]]
expect_failure timeout 1 'did not become ready' 'running'
expect_failure early 1 'exited before admin was ready' 'exited, exit status 3'
expect_failure status 22 '/api/admin/status failed' 'running'
expect_failure models 22 '/api/admin/models failed' 'running'
# 139 = 128 + SIGSEGV: its own crash, not the stop done by the exit handler.
expect_failure crash 52 '/api/admin/models failed' 'exited, exit status 139'
expect_failure criterion 1 '::error::criterion failed' 'running'
expect_failure silent 1 '::error::criterion failed' 'running' 'serve.log is missing or empty'
echo 'server smoke: every failure keeps its exit code and prints the server log once'
