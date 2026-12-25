#!/usr/bin/env bash
# The C++ toolchain the native test libraries need, on a cloud machine
# (docs/agent/cloud-units.md). The C++ dictionary engine uses std::ranges::to,
# which the image's default compiler (GCC 13) does not have; its build script
# takes gcc-14 / g++-14 by itself once they are there. The packages are those
# of .github/actions/host-test-libs (test/tools/cloud_units_test.dart).
#
# Everything that builds there runs this first, whichever way it was started:
# it does nothing where all of it is installed.
set -euo pipefail

for tool in gcc-14 g++-14 cmake ninja; do
  if ! command -v "$tool" > /dev/null; then
    # Codex's Debian image supplies GCC 14 but cannot install system
    # packages. The CMake and Ninja wheels contain native, relocatable tools.
    if (( EUID != 0 )) && [ -n "${FUSHI_CLOUD_BASE:-}" ]; then
      case "$tool" in
        gcc-14|g++-14)
          compiler=${tool%-14}
          if command -v "$compiler" >/dev/null && [ "$("$compiler" -dumpversion)" = 14 ]; then
            mkdir -p "$FUSHI_CLOUD_BASE/bin"
            ln -sfn "$(command -v "$compiler")" "$FUSHI_CLOUD_BASE/bin/$tool"
          else
            echo "the cloud image needs $tool (not root, cannot install via apt)" >&2
            exit 1
          fi
          ;;
        cmake|ninja)
          mkdir -p "$FUSHI_CLOUD_BASE/bin"
          destination="$FUSHI_CLOUD_BASE/tools/$tool"
          if python3 -m pip --version > /dev/null 2>&1; then
            installer=(python3 -m pip)
          else
            installer=(uv pip)
          fi
          # Ninja's wheel installs a native script into bin/, while CMake's
          # bin/cmake is a Python entry point requiring the target on sys.path.
          if [ "$tool" = ninja ]; then
            requirement=ninja==1.13.2
            binary="$destination/bin/ninja"
          else
            requirement=cmake==4.5.1
            binary="$destination/cmake/data/bin/cmake"
          fi
          "${installer[@]}" install --only-binary=:all: --no-deps \
            --target "$destination" "$requirement"
          ln -sfn "$binary" "$FUSHI_CLOUD_BASE/bin/$tool"
          ;;
      esac
      "$tool" --version > /dev/null
      continue
    fi
    echo "installing the C++ toolchain ($tool is missing)"
    apt-get update -qq
    apt-get install -y -qq ninja-build cmake gcc-14 g++-14 libstdc++-14-dev > /dev/null
    break
  fi
done
