# shellcheck shell=bash
# Bundled server smoke on Linux, shared by PR and release builds (BUG-6398).
# Source it from the step that starts the server, then:
#   server_smoke_watch <pid> <log>        right after starting the server
#   server_smoke_status                   wait for admin, print the status JSON
#   server_smoke_get <path> [curl args]   print an admin API response
# stdout only carries responses (consumed by jq); diagnostics go to stderr.
#
# The server state and log are printed by the EXIT handler and nowhere else:
# under `set -e` a failing `x="$(...)"` ends the step on the spot, so output
# attached to individual checks is skipped by whichever statement lacks it.
server_smoke_admin=http://127.0.0.1:48780

server_smoke_watch() {
  server_smoke_pid=$1
  server_smoke_log=$2
  trap server_smoke_on_exit EXIT
}

server_smoke_on_exit() {
  local code=$? state=exited status=0
  if (( code == 0 )); then
    kill "$server_smoke_pid" 2>/dev/null || true
    exit 0
  fi
  if kill -0 "$server_smoke_pid" 2>/dev/null; then state=running; fi
  # Reap it before reading the log. SIGKILL, because a hung server may ignore
  # SIGTERM. A server that was still going down when a request failed reports
  # its own status here (139 = SIGSEGV); 137 means this kill stopped it.
  kill -KILL "$server_smoke_pid" 2>/dev/null || true
  wait "$server_smoke_pid" 2>/dev/null || status=$?
  echo "fushi_server smoke failed: pid=$server_smoke_pid, $state, exit status $status" >&2
  if [[ -s $server_smoke_log ]]; then
    sed 's/^/serve.log | /' "$server_smoke_log" >&2 || true
  else
    echo 'serve.log is missing or empty' >&2
  fi
  exit "$code"
}

# Every request is bounded: a server can accept a connection but never reply.
server_smoke_get() {
  local path=$1 code=0
  shift
  curl -fsS --max-time 30 -H 'Authorization: Bearer ci-smoke-token' "$@" \
    "$server_smoke_admin$path" || code=$?
  if (( code != 0 )); then
    echo "::error::fushi_server request $path failed (curl exit $code)" >&2
  fi
  return "$code"
}

server_smoke_status() {
  local deadline=$((SECONDS + 30))
  while (( SECONDS < deadline )); do
    if ! kill -0 "$server_smoke_pid" 2>/dev/null; then
      echo '::error::fushi_server exited before admin was ready' >&2
      return 1
    fi
    if curl -fs --max-time 1 -o /dev/null "$server_smoke_admin/"; then
      server_smoke_get /api/admin/status
      return
    fi
    sleep 0.5
  done
  echo '::error::fushi_server admin did not become ready within 30s' >&2
  return 1
}
