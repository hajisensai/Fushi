#!/usr/bin/env bash
# What a Claude cloud session runs, with the line it was started with
# (docs/agent/cloud-units.md):
#
#   bash tool/cloud_units/run.sh pr=<N> lane=<k>/<m>
#
# Everything but these two fields is refused; the rest is looked up on GitHub.
# The last line is `CLOUD UNITS VERDICT: ...`.
set -euo pipefail
cd "$(dirname "$0")/../../fushi"

args=()
for field in "$@"; do
  if [[ "$field" =~ ^(pr=[0-9]{1,9}|lane=[0-9]{1,2}/[0-9]{1,2})$ ]]; then
    args+=("--$field")
  else
    echo "CLOUD UNITS VERDICT: NOT RUN - unexpected field" >&2
    exit 64
  fi
done
flutter=${FUSHI_CLOUD_FLUTTER:-/opt/fushi-cloud/flutter}
if [ ! -x "$flutter/bin/dart" ]; then
  echo "no Flutter at $flutter: the environment's setup script did not run" >&2
  bash ../tool/cloud_units/setup.sh
fi
# This checkout has had no pub get; the seed's packages are the ones the tool
# itself needs (its own code is found by relative path).
exec "$flutter/bin/dart" \
  --packages=/opt/fushi-cloud/seed/.dart_tool/package_config.json \
  tool/cloud_units.dart "${args[@]}"
