#!/usr/bin/env bash
# Optional guest toolchains for a disposable cloud image. See
# docs/agent/cloud-units.md for official release/checksum sources.
# 'check' is offline. Only 'install <names...>' can download an archive.
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 1
# shellcheck source=env.sh
. "$here/env.sh" || exit 1
cache="$FUSHI_CLOUD_BASE/tools/guest"

usage() {
  echo 'usage: guest_tools.sh check [names...] | install make|go|dotnet-sdk|jdk|gradle ...' >&2
  exit 64
}
mode=${1:-check}
if (( $# )); then shift; fi
case "$mode" in
  install) (( $# )) || usage ;;
  check) if (( ! $# )); then set -- python3 cmake ctest c-cpp go dotnet-sdk jdk gradle; fi ;;
  *) usage ;;
esac

# Validate the entire request before downloading anything. A project using
# its own Gradle wrapper needs only a JDK.
chosen=()
for tool in "$@"; do
  case "$tool" in
    make|go|dotnet-sdk|jdk) ;;
    gradle) chosen+=(jdk) ;;
    python3|cmake|ctest|c-cpp) [[ $mode == check ]] || usage ;;
    *) usage ;;
  esac
  chosen+=("$tool")
done

# Check the installed program, not a filename. As in worker_guest.sh,
# avoid an inherited JAVA_HOME, DOTNET_ROOT or toolchain manager selection.
probe() {
  (cd / && timeout 15 env -i "PATH=$PATH" "HOME=$HOME" GOTOOLCHAIN=local \
    DOTNET_NOLOGO=1 DOTNET_CLI_TELEMETRY_OPTOUT=1 "$@" </dev/null 2>/dev/null)
}
ready() {
  local name=$1 sdks
  case "$name" in
    c-cpp) probe cc --version && probe c++ --version && probe make --version ;;
    jdk) probe java -version && probe javac -version ;;
    go) probe "$name" version ;;
    dotnet-sdk)
      sdks=$(probe dotnet --list-sdks) && [[ $sdks =~ [0-9]+\.[0-9]+\.[0-9]+[^[:space:]]*\ \[.+\] ]]
      ;;
    gradle) ready jdk && probe "$name" --offline --no-daemon --version ;;
    *) probe "$name" --version ;;
  esac >/dev/null
}

# All inputs are pinned here, including the archive digest. Neither archives
# nor checksums are read from the guest project. No downloaded installer runs.
package() {
  bin=bin
  format=tgz
  strip=1
  sum=sha256sum
  case "$1" in
    make)
      url=https://deb.debian.org/debian/pool/main/m/make-dfsg/make_4.4.1-2_amd64.deb
      digest=70a9709e665383b06068ccd423d62ea191b65355f318a25565dbf324b254cec6
      format=deb
      bin=usr/bin
      ;;
    go)
      url=https://go.dev/dl/go1.27.5.linux-amd64.tar.gz
      digest=174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91
      ;;
    dotnet-sdk)
      url=https://builds.dotnet.microsoft.com/dotnet/Sdk/10.0.405/dotnet-sdk-10.0.405-linux-x64.tar.gz
      sum=sha512sum
      digest=04194d97c08e371b9a91fa0617ad23dc6b228d3f7c776201c01af1433d569f95f3f30c88c6617c3bbc70f54eb8b4c4333a8b02bdb3ec80fb684dce54e2a37da5
      strip=0
      bin=.
      ;;
    jdk)
      url=https://github.com/adoptium/temurin21-binaries/releases/download/jdk-21.0.13.1%2B2/OpenJDK21U-jdk_x64_linux_hotspot_21.0.13.1_2.tar.gz
      digest=bb8a93f9ae6e7a693b2b721e85dbeff26ae1a77447985a8d7afcdd9c7cf6222e
      ;;
    gradle)
      url=https://services.gradle.org/distributions/gradle-9.2.1-bin.zip
      digest=72f44c9f8ebcb1af43838f45ee5c4aa9c5444898b3468ab3f4af7b6076c5bc3f
      format=zip
      ;;
    *) usage ;;
  esac
}

# A failed transfer, invalid checksum, missing shared library or runtime-only
# .NET host must not activate a partial toolchain. Publish one whole directory.
install_one() (
  local name=$1 destination="$cache/$1" stage bin url sum digest format strip archive exe
  if [[ $(uname -sm) != 'Linux x86_64' || $cache != /* ]]; then
    echo 'prebuilt downloads need Linux x86_64 and an absolute cloud cache' >&2
    return 1
  fi
  if [[ -e $destination || -L $destination ]]; then
    echo "unusable cache $destination; check image dependencies or use a fresh cache" >&2
    return 1
  fi
  package "$name"
  mkdir -p "$cache" || return 1
  stage=$(mktemp -d "$cache/.install-$name.XXXXXXXX") || return 1
  trap 'cd "$cache" && rm -rf -- "$stage"' EXIT
  cd "$stage" || return 1
  curl --disable --proto '=https' --proto-redir '=https' --fail --silent --show-error \
    --location --connect-timeout 15 --max-time 180 --output archive "$url" || return 1
  printf '%s  archive\n' "$digest" | "$sum" --check --status - || {
    echo "$name: archive checksum failed" >&2
    return 1
  }
  case "$format" in
    tgz)
      mkdir unpacked || return 1
      tar -xzf archive --strip-components="$strip" --no-same-owner -C unpacked || return 1
      ;;
    deb) dpkg-deb --extract archive unpacked || return 1 ;;
    zip)
      python3 -m zipfile -e archive . || return 1
      archive=${url##*/}
      mv -T "${archive%-bin.zip}" unpacked || return 1
      chmod +x unpacked/bin/gradle || return 1
      ;;
  esac
  # Probes must exercise the newly unpacked program, not fall back to
  # another copy further down PATH.
  case "$name" in
    jdk) exe=java; [[ -x unpacked/bin/javac ]] || return 1 ;;
    dotnet-sdk) exe=dotnet ;;
    *) exe=$name ;;
  esac
  [[ -x "unpacked/$bin/$exe" ]] || return 1
  PATH="$stage/unpacked/$bin:$PATH" ready "$name" || return 1
  mv -T unpacked "$destination" || return 1
)

failed=0
seen=" "
for tool in ${chosen[@]+"${chosen[@]}"}; do
  case "$seen" in *" $tool "*) continue ;; esac
  seen+="$tool "
  if ready "$tool"; then
    echo "guest: $tool ready"
    continue
  fi
  if [[ $mode == install ]] && { [[ $tool != gradle ]] || ready jdk; } && install_one "$tool"; then
    # The cached bin/ exists now. Follow the same PATH as the next wake.
    # shellcheck source=env.sh
    . "$here/env.sh" || exit 1
    if ready "$tool"; then
      echo "guest: $tool ready"
      continue
    fi
  fi
  echo "guest: $tool unavailable" >&2
  failed=1
done
exit "$failed"
