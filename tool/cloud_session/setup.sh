#!/usr/bin/env bash
# Install once on a disposable writing machine, from its own seed. Existing
# Claude environment setup commands omit the host. No credentials at setup.
set -euo pipefail
host=${1:-claude}
case "$host" in
  claude|codex) ;;
  *) echo 'usage: setup.sh [claude|codex]' >&2; exit 64 ;;
esac
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
bash "$here/../cloud_units/setup.sh"
# shellcheck source=../cloud_units/env.sh
. "$here/../cloud_units/env.sh"
seed=$FUSHI_CLOUD_BASE/seed
# Nobody keeps anything here: a full disk is cleaned up more eagerly than
# somebody's own (fushi/tool/disk/room.dart isSessionMachine).
echo 'written by tool/cloud_session/setup.sh' > "$FUSHI_CLOUD_BASE/disposable-machine"
node "$seed/tool/cloud_session/session.mjs" --install "$host"
# Only a session with a Claude session mailbox can actually use handoff.
{
  echo '#!/usr/bin/env bash'
  printf 'exec %q --packages=%q %q "$@"\n' "$FUSHI_CLOUD_FLUTTER/bin/dart" \
    "$FUSHI_CLOUD_PACKAGES" "$seed/fushi/tool/cloud_handoff.dart"
} > "$FUSHI_CLOUD_BASE/bin/fushi-handoff"
chmod +x "$FUSHI_CLOUD_BASE/bin/fushi-handoff"
