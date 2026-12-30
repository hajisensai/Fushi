#!/usr/bin/env bash
# One-time setup of a dist_test worker on macOS / Linux, run BY THE MACHINE'S
# OWNER in the dedicated low-privilege account (e.g. `fushitest`), never by
# the requester (docs/specs/2026-10-24-distributed-unit-tests.md §6-§7).
#
#   bash worker_setup.sh "ssh-ed25519 AAAA... fushi-dist" [--no-seed]
#                        [--auto-update | --no-auto-update]
#
# What it does, all inside this account's home:
#   - installs the files worker_files.txt lists: worker_shim.sh as
#     ~/.fushi-worker/shim (read it first: it is the whole interface the key
#     gets), worker_slot.sh as slot.sh, the job scripts (worker_prepare.sh,
#     worker_run.sh, ...: every step runs these, never a snapshot's own),
#     the list itself as files.txt;
#   - writes ~/.fushi-worker/limits and ~/.fushi-worker/path if missing;
#   - --auto-update sets AUTO_UPDATE=1 in limits (--no-auto-update: 0; neither
#     leaves it as it is, off by default): the requester may then ask the
#     shim to replace those installed files with the ones on the official
#     repository's develop branch (github.com/hajisensai/Fushi), and only
#     those, from only there (worker_shim.sh do_update). Turn it off again
#     with --no-auto-update or by setting AUTO_UPDATE=0 in limits;
#   - bare-clones the public repo to ~/.fushi-worker/seed (unless --no-seed);
#   - appends the key to ~/.ssh/authorized_keys pinned to the shim:
#       restrict,command="bash ~/.fushi-worker/shim" <key>
#     `restrict` turns off port / agent / X11 forwarding and the pty;
#     `command=` means this key can run nothing but the shim.
#
# Afterwards: `bash ~/.fushi-worker/shim pause|resume|status|update`.
# Prerequisites it checks but does not install: git, Flutter (the version in
# fushi/.fvmrc), Rust (cargo). Python is needed by worker_prepare.sh;
# `shim status` says `prepare_missing=python` when it is not there, and the
# scheduler gives the machine no work until it is.
set -euo pipefail

usage() {
  echo "usage: bash $0 \"ssh-ed25519 AAAA... comment\" [--no-seed] [--auto-update|--no-auto-update]" >&2
  exit 2
}
key=${1:-}
case "$key" in
  ssh-ed25519\ *|ssh-rsa\ *|ecdsa-sha2-*) ;;
  *) usage ;;
esac
shift
seed=1
auto_update=
for a in "$@"; do
  case "$a" in
    --no-seed) seed= ;;
    --auto-update) auto_update=1 ;;
    --no-auto-update) auto_update=0 ;;
    *) usage ;;
  esac
done
case "$key" in
  *'"'*|*,*command=*) echo "error: pass the bare public key line" >&2; exit 2 ;;
esac

SEED_URL=https://github.com/hajisensai/fushi
here=$(cd "$(dirname "$0")" && pwd)
W="$HOME/.fushi-worker"
mkdir -p "$W" "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
# The installed worker files (worker_files.txt): the shim, its checkout lock
# (slot.sh: take / drop, stale-lock takeover), the list. Each is copied next
# to its place and renamed over it, so a batch running the old one now keeps
# it.
while read -r src dest rest || [ -n "${src:-}" ]; do
  src=${src%$'\r'} dest=${dest%$'\r'}
  case "$src" in ''|'#'*) continue ;; esac
  case "$dest" in
    shim|[a-z]*.sh|[a-z]*.txt) ;;
    *) echo "error: worker_files.txt: bad name '$dest'" >&2; exit 2 ;;
  esac
  install -m 0644 "$here/$src" "$W/.$dest.new"
  mv -f "$W/.$dest.new" "$W/$dest"
  echo "installed $W/$dest"
done < "$here/worker_files.txt"
mkdir -p "$W/update"
from=$(git -C "$here" rev-parse --verify -q HEAD 2>/dev/null || true)
echo "setup ${from:-(not a git checkout)}" > "$W/update/from"
rm -f "$W/update/error"

if [ ! -f "$W/limits" ]; then
  cat > "$W/limits" <<'LIMITS'
# dist_test worker limits (KEY=number). Edit freely; the requester cannot.
MAX_SLOTS=1
# MAX_CONCURRENCY=4
MIN_FREE_MEM_MB=4096
MIN_FREE_DISK_GB=20
# Compile checks (Android / desktop builds whose output never leaves this
# machine); 0 turns them off.
# ALLOW_BUILD=0
# 1: only what no other platform can do (tests and compile checks pinned to
# this one); keeps the disk free on a machine you use yourself.
# OWN_PLATFORM_ONLY=0
# 1 lets the requester ask the shim to update its own scripts from the
# official repository (github.com/hajisensai/Fushi, develop); 0 never.
AUTO_UPDATE=0
LIMITS
  echo "wrote $W/limits"
fi
if [ -n "$auto_update" ]; then
  # The owner's own choice, in the owner's file: replace the AUTO_UPDATE
  # line (or add one), the rest of limits as it is.
  { grep -v '^[[:space:]]*AUTO_UPDATE[[:space:]]*=' "$W/limits" || true
    echo "AUTO_UPDATE=$auto_update"; } > "$W/.limits.new"
  mv -f "$W/.limits.new" "$W/limits"
  echo "AUTO_UPDATE=$auto_update in $W/limits"
fi

if [ ! -f "$W/path" ]; then
  : > "$W/path"
  for tool in flutter cargo; do
    if command -v "$tool" > /dev/null 2>&1; then
      dirname "$(command -v "$tool")" >> "$W/path"
    fi
  done
  for d in "$HOME/flutter/bin" "$HOME/.cargo/bin" /opt/homebrew/bin; do
    [ -d "$d" ] && ! grep -qx "$d" "$W/path" && echo "$d" >> "$W/path"
  done
  echo "wrote $W/path:"
  sed 's/^/  /' "$W/path"
fi

# Seed: a bare clone of the public repo whose objects every checkout borrows,
# so the requester's pushes only carry their new commits (the full history is
# gigabytes). `git -C ~/.fushi-worker/seed fetch` now and then keeps it close.
if [ -n "$seed" ] && [ ! -d "$W/seed" ]; then
  echo "cloning the seed repository (bare, a few GB; --no-seed skips)"
  git clone --bare --quiet "$SEED_URL" "$W/seed"
fi

line="restrict,command=\"bash ~/.fushi-worker/shim\" $key"
touch "$HOME/.ssh/authorized_keys"
chmod 600 "$HOME/.ssh/authorized_keys"
if grep -qF "$key" "$HOME/.ssh/authorized_keys"; then
  echo "key already in authorized_keys (left as it is; check it carries the"
  echo "restrict,command= prefix above)"
else
  echo "$line" >> "$HOME/.ssh/authorized_keys"
  echo "added the key, pinned to the shim"
fi

echo
echo "== self check (what the requester's 'hello' will see)"
SSH_ORIGINAL_COMMAND=hello bash "$W/shim" || true
