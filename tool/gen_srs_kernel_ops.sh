#!/usr/bin/env bash
# Regenerate packages/fushi_srs/lib/src/store/srs_kernel_ops.g.dart from the
# kernel op catalog (native/fushi_fsrs/src/store/gen4/op_catalog.rs, OP_CATALOG).
#
#   bash tool/gen_srs_kernel_ops.sh
#
# The generator is the catalog's own unit test `dart_enum_is_current`: with
# FUSHI_GEN_SRS_KERNEL_OPS=1 it writes the file, without it (CI, native-fsrs-gate)
# it fails when the checked-in file differs from the catalog.
set -euo pipefail
cd "$(dirname "$0")/../native/fushi_fsrs"
FUSHI_GEN_SRS_KERNEL_OPS=1 cargo test --profile quick --lib op_catalog::tests::dart_enum_is_current
