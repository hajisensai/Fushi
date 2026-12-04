#!/bin/sh
# Installs (or refreshes) the fushi blocks in the repository's git hooks:
#   post-checkout, post-merge     gen-i18n: a branch switch or merge regenerates
#                                 the untracked fushi/lib/i18n/strings.g.dart and
#                                 the baked-in secret files (tool/git_hooks/gen_i18n.sh)
#   pre-commit, pre-merge-commit  secret guard: refuses a commit that stages a
#                                 baked-in secret (tool/git_hooks/secret_guard.sh)
#
#   sh tool/git_hooks/install.sh        (tool/setup_worktree.ps1 / bootstrap.sh run it)
#   sh tool/git_hooks/install.sh --check
#       read-only: prints a STALE line for each hook whose fushi block is
#       missing or older than the one this checkout writes, then exits 3
#       (tool/git_hooks/gen_i18n.sh runs it after every checkout / merge; see
#       block_version below)
#
# The hooks directory is `git rev-parse --git-path hooks`: the common git dir
# shared by the main checkout and every worktree, or core.hooksPath when one is
# set. Existing hooks are kept: the block sits between marker lines right
# after the shebang (so an `exit` further down cannot skip it), is replaced in
# place on a re-run and never touches the lines outside it. A hook that is not
# a sh / bash script is left alone with a warning. The block only calls the
# tracked script when the checked-out tree has it (older refs have none).
set -eu

mode=install
case "${1:-}" in
  '') ;;
  --check) mode=check ;;
  *)
    echo "usage: sh tool/git_hooks/install.sh [--check]" >&2
    exit 64
    ;;
esac

# A source export (tarball, Docker build volume, Flatpak build dir) has no git
# dir and therefore no hooks to install.
if ! git rev-parse --git-dir >/dev/null 2>&1; then
  echo "git hooks: not a git checkout, nothing to install"
  exit 0
fi

# Merge drivers named in .gitattributes (`merge=<name>`). The command itself can
# only live in git config (not tracked); this is repository-level config, shared
# by the main checkout and every worktree, idempotent. The one place that
# registers them (tool/setup_worktree.ps1 and tool/bootstrap.sh both run this
# script); guard: fushi/test/tools/git_merge_driver_registration_guard_test.dart.
# Without a registration git falls back to its built-in line merge for the file.
#   fushi-i18n-json   fushi/lib/i18n/*.i18n.json, merged by key
#   fushi-bugs-index  docs/BUGS.md, merged by index row (count line regenerated)
#
# `git config` rewrites the whole shared config file on every write (through
# config.lock and a rename), so installers running side by side (parallel
# setup_worktree.ps1) make each other's reads fail; a value that is already
# right is therefore not written again (each key and value stays spelled out
# literally: the guards read them from this file).
config_differs() { [ "$(git config --get "$1" || true)" != "$2" ]; }
if [ "$mode" = install ]; then
if config_differs merge.fushi-i18n-json.name "Fushi i18n JSON key-level merge"; then
  git config merge.fushi-i18n-json.name "Fushi i18n JSON key-level merge"
fi
if config_differs merge.fushi-i18n-json.driver "sh tool/git_hooks/i18n_merge_driver.sh %O %A %B"; then
  git config merge.fushi-i18n-json.driver "sh tool/git_hooks/i18n_merge_driver.sh %O %A %B"
fi
if config_differs merge.fushi-bugs-index.name "Fushi BUGS.md index row-level merge"; then
  git config merge.fushi-bugs-index.name "Fushi BUGS.md index row-level merge"
fi
if config_differs merge.fushi-bugs-index.driver "sh tool/git_hooks/bugs_index_merge_driver.sh %O %A %B"; then
  git config merge.fushi-bugs-index.driver "sh tool/git_hooks/bugs_index_merge_driver.sh %O %A %B"
fi
echo "OK merge drivers registered (fushi-i18n-json, fushi-bugs-index)"
fi

hooks=$(git rev-parse --path-format=absolute --git-path hooks)
[ "$mode" = check ] || mkdir -p "$hooks"

# Every fushi block carries this version (the line right after its begin
# marker); bump it whenever the text of a block changes. The hooks directory
# is shared by every worktree on the machine, and a worktree sitting on an
# older ref runs that ref's installer, which used to swap a newer block back
# for its own (BUG-5789: a pre-BUG-5749 block calls gen_i18n.sh with git's
# GIT_DIR still set). So an installer never replaces a block newer than its
# own. Installers from before versions still rewrite whatever sits between the
# same markers; gen_i18n.sh -- taken from the tree just checked out, so the
# newest code that runs after a checkout -- runs `install.sh --check` and says
# how to put the block back. A block without the version line is version 1.
#
# An installer replaces a block of its own version (that is how a damaged one
# is repaired), so one version must only ever name one text: otherwise a block
# edited without a bump is swapped back by an older ref's installer of the
# same version, and `--check` cannot see it. The texts are therefore
# registered below, one line per version and hook: the sha256 of the block as
# written -- begin marker to end marker, LF, the version line left out. The
# guard installs the blocks and fails when the text it gets is not the one
# registered for block_version. Changing a block: bump block_version, ADD
# the new lines (the guard prints them) and save each new block as written to
# tool/git_hooks/block_snapshots/v<version>/<hook>.block. Every registered line
# must have that snapshot and equal its sha256, and every snapshot must be
# registered, so a registered line cannot be edited or removed without the
# guard going red; snapshots are only ever added. Two versions never register
# the same text.
#   fushi-hook-block-sha256 2 post-checkout bcaff1adc85c5aa5b39c0699c833c12ed1d61aaf20a61e71957b2cc7df708a64
#   fushi-hook-block-sha256 2 post-merge 005a1a55b2af614bf963555e2cfd85ddc6bd2a0a401a0f1f88520928d71e6308
#   fushi-hook-block-sha256 2 pre-commit e55523053898fc6ca885064491ad860f82354b448bc0058701ce28949f1f0c7c
#   fushi-hook-block-sha256 2 pre-merge-commit e55523053898fc6ca885064491ad860f82354b448bc0058701ce28949f1f0c7c
# Guard: fushi/test/tools/git_hooks_block_version_test.dart.
block_version=2
version_line="# fushi-hook-block-version: $block_version"
stale=0

# block_version_in <hook file> <begin marker> <end marker>: the version of the
# fushi block between the markers; "none" when the file has no such block.
block_version_in() {
  if [ ! -f "$1" ]; then
    echo none
    return 0
  fi
  awk -v b="$2" -v e="$3" '
    $0 == b { inb = 1; found = 1; v = 1; next }
    inb && $0 == e { inb = 0; next }
    inb && /^# fushi-hook-block-version: [0-9]+$/ { v = $3 + 0 }
    END { if (found) print v; else print "none" }
  ' "$1"
}

# install_block <hook name> <label> <begin marker> <end marker> <block>
#
# The hooks directory is shared by every worktree on the machine, and several
# worktrees may run this installer at the same time (setup_worktree.ps1 in
# parallel agents) while another one's git is running the very hook being
# rewritten. So the hook file is never written in place: the new content is
# composed in a private temporary file next to it (same directory, so the
# rename stays on one file system) and, only when it differs from the current
# hook, made executable and renamed over it -- a rename replaces the directory
# entry in one step, so a concurrent `git checkout` runs either the old or the
# new hook, never half of one. Identical content is left untouched (no rename,
# no mtime change). Two installers racing each rename a complete file; the last
# one wins, and both composed it from the same tracked block.
# Guard: fushi/test/tools/git_hooks_install_atomic_test.dart.
install_block() {
  f="$hooks/$1"
  label=$2
  begin=$3
  end=$4
  block=$5
  tmp="$f.fushi-tmp.$$"
  if [ -f "$f" ]; then
    first=$(head -n 1 "$f")
    case "$first" in
      '#!'*/sh | '#!'*/sh' '* | '#!'*/bash | '#!'*/bash' '* | '#!'*'env sh'* | '#!'*'env bash'*) ;;
      *)
        [ "$mode" = check ] && return 0
        echo "WARN $f is not a sh / bash script ('$first'); not adding the fushi $label block -- call it from the hook yourself (see tool/git_hooks/install.sh)" >&2
        return 0
        ;;
    esac
  fi
  have=$(block_version_in "$f" "$begin" "$end")
  if [ "$mode" = check ]; then
    if [ "$have" = none ]; then
      echo "STALE $f: no fushi $label block, this checkout writes v$block_version"
      stale=1
    elif [ "$have" -lt "$block_version" ]; then
      echo "STALE $f: fushi $label block v$have, this checkout writes v$block_version"
      stale=1
    fi
    return 0
  fi
  if [ "$have" != none ] && [ "$have" -gt "$block_version" ]; then
    echo "OK $f: fushi $label block v$have is newer than this checkout's v$block_version; kept"
    return 0
  fi
  if [ ! -f "$f" ]; then
    printf '#!/bin/sh\n%s\n' "$block" > "$tmp"
    chmod +x "$tmp"
    mv -f "$tmp" "$f"
    echo "OK $f: created with the fushi $label block"
    return 0
  fi
  {
    echo "$first"
    echo "$block"
    tail -n +2 "$f" | awk -v b="$begin" -v e="$end" '
      $0 == b { skip = 1; next }
      skip && $0 == e { skip = 0; next }
      !skip { print }
    '
  } > "$tmp"
  if cmp -s "$tmp" "$f"; then
    rm -f "$tmp"
    echo "OK $f: fushi $label block up to date"
  else
    chmod +x "$tmp"
    mv -f "$tmp" "$f"
    echo "OK $f: fushi $label block written (other lines kept)"
  fi
}

# The gen-i18n block is the one entry every worktree on the machine shares,
# while the script it calls comes from whatever tree was just checked out --
# possibly a ref whose gen_i18n.sh still starts Dart through the Flutter
# launcher with git's GIT_DIR & co. inherited (which rewrites the shared SDK's
# version cache, BUG-5749). So the block itself drops git's repository-local
# variables (`git rev-parse --local-env-vars`, git's own list) before calling
# anything, in a subshell: the hook's own lines after the block still see them.
# A hook runs at the top of the worktree, so the script finds the repository
# from its working directory. Re-running this installer (setup_worktree.ps1 /
# bootstrap.sh) replaces an older block in place.
begin='# >>> fushi gen-i18n (tool/git_hooks/install.sh rewrites this block) >>>'
end='# <<< fushi gen-i18n <<<'
for name in post-checkout post-merge; do
  block=$(cat <<EOF
$begin
$version_line
_fushi_gen_i18n="\$(git rev-parse --show-toplevel 2>/dev/null)/tool/git_hooks/gen_i18n.sh"
if [ -f "\$_fushi_gen_i18n" ]; then
  if _fushi_git_vars=\$(git rev-parse --local-env-vars) && [ -n "\$_fushi_git_vars" ]; then
    (unset \$_fushi_git_vars; sh "\$_fushi_gen_i18n" $name "\$@")
  else
    echo "fushi gen-i18n ($name): git rev-parse --local-env-vars failed; strings.g.dart NOT regenerated -- run: dart fushi/tool/gen_i18n.dart" >&2
  fi
fi
$end
EOF
)
  install_block "$name" gen-i18n "$begin" "$end" "$block"
done

# pre-merge-commit runs for a merge that commits by itself (no conflict); a
# merge concluded with `git commit` runs pre-commit. Both are needed: the
# 2026-12-01 leak (28ddd5347e) was a conflicted merge concluded by
# `git add -u && git commit`.
begin='# >>> fushi secret guard (tool/git_hooks/install.sh rewrites this block) >>>'
end='# <<< fushi secret guard <<<'
for name in pre-commit pre-merge-commit; do
  block=$(cat <<EOF
$begin
$version_line
_fushi_secret_guard="\$(git rev-parse --show-toplevel 2>/dev/null)/tool/git_hooks/secret_guard.sh"
if [ -f "\$_fushi_secret_guard" ]; then
  bash "\$_fushi_secret_guard" staged || exit 1
fi
$end
EOF
)
  install_block "$name" "secret guard" "$begin" "$end" "$block"
done

if [ "$mode" = check ] && [ "$stale" = 1 ]; then
  exit 3
fi
