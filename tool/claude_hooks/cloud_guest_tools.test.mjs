// Linux cloud image preparation. Every executable on the test PATH is
// either a shell utility or a local stand-in. No SDK, API or network access.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const tools = fileURLToPath(new URL('../cloud_units/', import.meta.url));
const bash = process.platform === 'win32'
  ? process.env.PATH.split(';').map((d) => path.resolve(d, '..', 'bin', 'bash.exe'))
    .find(existsSync)
  : 'bash';

function simulate(t, body) {
  const root = mkdtempSync(path.join(os.tmpdir(), 'guest cloud tools '));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const dir = path.join(root, 'scripts');
  mkdirSync(dir);
  for (const file of ['env.sh', 'guest_tools.sh', 'toolchain.sh']) {
    writeFileSync(path.join(dir, file), readFileSync(path.join(tools, file), 'utf8').replaceAll('\r\n', '\n'));
  }
  // Exercise only the optional setup step, never the host/bootstrap steps.
  const setup = readFileSync(path.join(tools, 'setup.sh'), 'utf8').replaceAll('\r\n', '\n');
  const begin = setup.indexOf('if [[ -n ${FUSHI_CLOUD_GUEST_TOOLS:-} ]]');
  assert.ok(begin > 0);
  writeFileSync(path.join(dir, 'optional.sh'), setup.slice(begin));
  const result = spawnSync(bash, ['--noprofile', '--norc', '-eu', '-c', fixture + '\n' + body], {
    cwd: root,
    env: {
      SystemRoot: process.env.SystemRoot, PATH: process.env.PATH,
      HOME: root, TEMP: root, TMP: root, USERPROFILE: root,
    },
    timeout: 30000,
    encoding: 'utf8',
  });
  assert.equal(result.status, 0, [result.error, result.stderr, result.stdout].filter(Boolean).join('\n'));
  return result.stdout;
}

const fixture = String.raw`
export FUSHI_CLOUD_BASE="$PWD/isolated cache"
base=$FUSHI_CLOUD_BASE
guest="$base/tools/guest"
mkdir -p "$base/bin" commands
fake() {
  local path=$1
  shift
  printf '%s\n' '#!/bin/bash' 'set -eu' "$@" > "$path"
  chmod +x "$path"
}
for cmd in bash chmod dirname env ln mkdir mktemp mv rm timeout; do
  fake "commands/$cmd" "exec $(command -v "$cmd") \"\$@\""
done
fake commands/uname 'echo "Linux x86_64"'
# These are runtime-only or absent until a verified package is published.
fake commands/dotnet 'exit 0'
fake commands/curl '
  [[ "$*" == *"--proto =https --proto-redir =https"* ]]
  for arg do url=$arg; done
  case "$url" in
    https://go.dev/dl/*) name=go ;;
    https://builds.dotnet.microsoft.com/*) name=dotnet-sdk ;;
    https://github.com/adoptium/*) name=jdk ;;
    https://services.gradle.org/*) name=gradle ;;
    https://deb.debian.org/*) name=make ;;
    *) exit 72 ;;
  esac
  echo "$name" >> "$FUSHI_CLOUD_BASE/fetched"
  echo "$name" > archive
'
fake commands/sha256sum '
  read -r digest file
  read -r kind < "$file"
  case "$kind" in
    dotnet-sdk) [[ $0 == *sha512sum && $digest =~ ^[0-9a-f]{128}$ ]] ;;
    *) [[ $0 == *sha256sum && $digest =~ ^[0-9a-f]{64}$ ]] ;;
  esac
  [[ "$kind" != "$BAD_DIGEST" ]]
  echo yes > verified
'
ln commands/sha256sum commands/sha512sum
fake commands/tar '
  [[ -f verified ]]
  read -r kind < archive
  stub() {
    printf "%s\n" "#!/bin/bash" "$2" > "$1"
    chmod +x "$1"
  }
  if [[ "$kind" != gradle ]]; then mkdir -p unpacked/bin; fi
  if [[ "$kind" == "$INCOMPLETE" ]]; then exit 0; fi
  case "$kind" in
    go) [[ "$*" == *"--strip-components=1"* ]]; stub unpacked/bin/go "exit 0" ;;
    dotnet-sdk)
      [[ "$*" == *"--strip-components=0"* ]]
      stub unpacked/dotnet "echo \"10.0.405 [/guest/sdk]\"" ;;
    jdk) stub unpacked/bin/java "exit 0"; stub unpacked/bin/javac "exit 0" ;;
    make) mkdir -p unpacked/usr/bin; stub unpacked/usr/bin/make "exit 0" ;;
    gradle)
      mkdir -p gradle-9.2.1/bin gradle-9.2.1/lib
      echo "#!/bin/bash" > gradle-9.2.1/bin/gradle ;;
    *) exit 73 ;;
  esac
'
ln commands/tar commands/dpkg-deb
ln commands/tar commands/python3
export PATH="$PWD/commands"
export BAD_DIGEST=none INCOMPLETE=none
tools="$PWD/scripts"
`;

test('CMake wheel already cached: restore missing CTest and compiler names without installing', (t) => {
  simulate(t, String.raw`
  for tool in gcc-14 g++-14 cmake ninja; do fake "$base/bin/$tool" 'exit 0'; done
  mkdir -p "$base/tools/cmake/cmake/data/bin"
  fake "$base/tools/cmake/cmake/data/bin/ctest" 'exit 0'
  chmod u-x "$base/tools/cmake/cmake/data/bin/ctest"
  . "$tools/env.sh"
  bash "$tools/toolchain.sh"
  bash "$tools/toolchain.sh"
  for name in ctest cc c++; do
    [[ "$(command -v "$name")" == "$base/bin/$name" ]]
    "$name" --version
  done
  [[ ! -e "$base/fetched" ]]
  `);
});

test('Explicit warm-up: one checked package per missing tool, probes and later shells reuse them', (t) => {
  const out = simulate(t, String.raw`
  cmd="$tools/guest_tools.sh"
  if bash "$cmd" check dotnet-sdk; then exit 74; fi
  if bash "$cmd" install go unknown; then exit 75; fi
  [[ ! -e "$base/fetched" ]]
  bash "$cmd" install make go dotnet-sdk gradle
  bash "$cmd" check make go dotnet-sdk jdk gradle
  bash "$cmd" install go dotnet-sdk gradle
  list=
  while read -r name; do list+="$name/"; done < "$base/fetched"
  [[ $list == 'make/go/dotnet-sdk/jdk/gradle/' ]]
  . "$tools/env.sh"
  for name in make go dotnet java javac gradle; do
    [[ "$(command -v "$name")" == "$guest/"* ]]
  done
  `);
  assert.match(out, /guest: dotnet-sdk ready/);
});

test('Checksum failure rejects only the bad package and never publishes its tools', (t) => {
  simulate(t, String.raw`
  export BAD_DIGEST=go
  if bash "$tools/guest_tools.sh" install go dotnet-sdk; then exit 76; fi
  [[ ! -e "$guest/go" && -x "$guest/dotnet-sdk/dotnet" ]]
  # A verified archive without its program cannot be published either,
  # and the optional setup step must still leave the image usable.
  export BAD_DIGEST=none INCOMPLETE=go FUSHI_CLOUD_GUEST_TOOLS="go dotnet-sdk"
  here=$tools
  step() { echo "$*" > "$base/setup.log"; }
  . "$tools/optional.sh"
  [[ -s "$base/setup.log" && ! -e "$guest/go" && -x "$guest/dotnet-sdk/dotnet" ]]
  shopt -s nullglob
  set -- "$guest"/.install-*
  (( $# == 0 ))
  `);
});
