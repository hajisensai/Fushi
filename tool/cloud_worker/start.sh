#!/usr/bin/env bash
# What a Claude cloud session runs to serve the local scheduler as a worker
# (docs/agent/cloud-units.md): from the mailbox repository's checkout,
#
#   bash <this file>
#
# The work goes on by itself; the session only has to stay. One call waits
# about nine minutes (a session's shell command may take ten) and its last
# line says what to do: `AGAIN` = run the same command once more, `DONE` =
# over. Nothing else in the output is meant for the session.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
box=$(git rev-parse --show-toplevel)
log=${FUSHI_CLOUD_LOG:-/tmp/fushi-cloud-worker.log}
wait=${FUSHI_CLOUD_WAIT:-540}
flutter=${FUSHI_CLOUD_FLUTTER:-/opt/fushi-cloud/flutter}
packages=${FUSHI_CLOUD_PACKAGES:-/opt/fushi-cloud/seed/.dart_tool/package_config.json}

if [ "${1:-}" = work ]; then
  if [ ! -x "$flutter/bin/dart" ] || [ ! -f "$packages" ]; then
    bash "$here/../cloud_units/setup.sh"
  fi
  # Also on a disk that an older setup.sh made. Without it every job sent here
  # fails after ten minutes of preparing: better not to serve at all.
  bash "$here/../cloud_units/toolchain.sh"
  export PATH="$flutter/bin:$PATH"
  exec "$flutter/bin/dart" --packages="$packages" \
    "$here/../../fushi/tool/cloud_worker.dart" --box="$box" \
    --idle-minutes="${FUSHI_CLOUD_IDLE_MINUTES:-20}"
fi

running() { [ -f "$log.pid" ] && kill -0 "$(cat "$log.pid")" 2> /dev/null; }
if ! running; then
  if [ -f "$log.pid" ]; then
    # The one started by the call before has ended.
    rm -f "$log.pid"
    tail -n 3 "$log"
    echo DONE
    exit 0
  fi
  setsid nohup bash "${BASH_SOURCE[0]}" work > "$log" 2>&1 < /dev/null &
  echo $! > "$log.pid"
fi
end=$((SECONDS + wait))
while [ "$SECONDS" -lt "$end" ] && running; do sleep 2; done
tail -n 3 "$log"
if running; then
  echo AGAIN
else
  rm -f "$log.pid"
  echo DONE
fi
