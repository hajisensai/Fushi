#!/usr/bin/env bash
# The C++ toolchain the native test libraries need, on a Claude cloud machine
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
    echo "installing the C++ toolchain ($tool is missing)"
    apt-get update -qq
    apt-get install -y -qq ninja-build cmake gcc-14 g++-14 libstdc++-14-dev > /dev/null
    break
  fi
done
