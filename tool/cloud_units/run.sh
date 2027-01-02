#!/usr/bin/env bash
# What a Claude cloud session runs, with the line it was started with
# (docs/agent/cloud-units.md):
#
#   bash tool/cloud_units/run.sh pr=<N>|ref=<branch> lane=<k>/<m>|units=<i,j>
#
# Everything but these fields is refused.
# The last line is `CLOUD UNITS VERDICT: ...`.
set -euo pipefail
cd "$(dirname "$0")/../../fushi"

args=()
for field in "$@"; do
  if [[ "$field" =~ ^(pr=[0-9]{1,9}|ref=[A-Za-z0-9][A-Za-z0-9._/-]*|lane=[0-9]{1,3}/[0-9]{1,3}|units=[0-9]{1,3}(,[0-9]{1,3})*)$ ]]; then
    args+=("--$field")
  else
    echo "CLOUD UNITS VERDICT: NOT RUN - unexpected field" >&2
    exit 64
  fi
done
# shellcheck source=env.sh
. ../tool/cloud_units/env.sh
flutter=$FUSHI_CLOUD_FLUTTER
if [ ! -x "$flutter/bin/dart" ] || [ ! -f "$FUSHI_CLOUD_PACKAGES" ]; then
  echo "no Flutter at $flutter: the environment's setup script did not run" >&2
  bash ../tool/cloud_units/setup.sh
fi
# This checkout has had no pub get; the seed's packages are the ones the tool
# itself needs (its own code is found by relative path).
exec "$flutter/bin/dart" \
  --packages="$FUSHI_CLOUD_PACKAGES" \
  tool/cloud_units.dart ${args[@]+"${args[@]}"}
