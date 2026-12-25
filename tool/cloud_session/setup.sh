#!/usr/bin/env bash
# The setup script of a cloud environment that code is written in
# (docs/agent/cloud-units.md): what a worker machine has, and the hooks that
# make its heavy commands go through the scheduler. The environment's own
# setup script is the one line in the docs, which runs this from a checkout.
#
# It sees none of the environment's variables: start.sh does, at the start of
# each session.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
bash "$here/../cloud_units/setup.sh"
node "$here/session.mjs" --install
# shellcheck source=../cloud_units/env.sh
. "$here/../cloud_units/env.sh"
cat > "$FUSHI_CLOUD_BASE/bin/fushi-handoff" << EOF
#!/usr/bin/env bash
exec "$FUSHI_CLOUD_FLUTTER/bin/dart" --packages="$FUSHI_CLOUD_PACKAGES" "$(cd "$here/../.." && pwd)/fushi/tool/cloud_handoff.dart" "\$@"
EOF
chmod +x "$FUSHI_CLOUD_BASE/bin/fushi-handoff"
