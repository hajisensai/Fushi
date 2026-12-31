#!/usr/bin/env bash
# Builds and runs the whole C++ dictionary suite (native/fushidicts/tests: cmake + ctest) with this system's
# compiler, through this machine's scheduler (tool/heavy_enter.sh), which gives it to a free cloud machine when
# there is one:
#
#   bash tool/cpp_test.sh
#
# One test again and again: `ctest --test-dir <build dir> -R <name>`.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ $# -eq 0 ] || { echo "usage: bash tool/cpp_test.sh" >&2; exit 64; }
. "$root/tool/heavy_enter.sh"
heavy_cwd="$root" heavy_compiles=1 heavy_enter "$root/tool/cpp_test.sh"

case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) exec cmd //d //c "$(cygpath -w "$root/native/fushidicts/tests/run_all.bat")" ;;
  *) exec bash "$root/native/fushidicts/tests/run_all.sh" ;;
esac
