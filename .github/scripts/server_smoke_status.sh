#!/usr/bin/env bash
# Linux bundled server smoke, shared by PR and release builds (BUG-6398).
# stdout is the status JSON consumed by jq. Keep all diagnostics on stderr.
set -euo pipefail
pid=$1
log=$2
admin=http://127.0.0.1:48780

fail() {
  local state=exited
  if kill -0 "$pid" 2>/dev/null; then state=running; fi
  echo "::error::fushi_server $1 (pid=$pid, $state)" >&2
  if [[ -s $log ]]; then
    sed 's/^/serve.log | /' "$log" >&2
  else
    echo 'serve.log is missing or empty' >&2
  fi
  exit 1
}

# Bound each probe as well as the loop: a server can accept but never reply.
deadline=$((SECONDS + 30))
while (( SECONDS < deadline )); do
  kill -0 "$pid" 2>/dev/null || fail 'exited before admin was ready'
  if curl -fs --max-time 1 -o /dev/null "$admin/"; then
    curl -fsS --max-time 10 -H 'Authorization: Bearer ci-smoke-token' "$admin/api/admin/status" \
      || fail 'admin status request failed'
    exit 0
  fi
  sleep 0.5
done
fail 'admin did not become ready within 30s'
