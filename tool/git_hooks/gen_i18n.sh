#!/bin/sh
# Regenerates the untracked fushi/lib/i18n/strings.g.dart in the current
# worktree with fushi/tool/gen_i18n.dart (stamped: a hash and exit when
# nothing changed).
#
#   sh tool/git_hooks/gen_i18n.sh post-checkout <prev> <new> <branch-flag>
#   sh tool/git_hooks/gen_i18n.sh post-merge <squash-flag>
#   sh tool/git_hooks/gen_i18n.sh setup
#
# post-checkout / post-merge: called by the hook block tool/git_hooks/install.sh
# writes. A branch switch or merge deletes or outdates the generated file;
# this puts it back. git cannot undo a checkout or merge because of a hook,
# and a non-zero post-checkout only turns `git checkout` / `git worktree add`
# red after the fact, so here a failure is reported loudly and the hook exits
# 0 -- the hard gate is tool/heavy.dart, which regenerates (and fails on a
# failed generation) before every local analyze / test / build in fushi/.
#
# setup: tool/setup_worktree.ps1 -SkipBootstrap; a failed generation fails.
#
# Skipped, with a line saying why, when the workspace is not resolved yet (a
# fresh `git worktree add`: tool/setup_worktree.ps1 / bootstrap generates it
# after pub get; the patched-package links are created right away, so the first
# resolution finds them) or the dependencies changed since the last pub get (`dart run
# slang` would resolve them itself, from the network, without the pub-cache
# patches -- run the bootstrap instead). Nothing to do on a ref that still
# tracks strings.g.dart (no fushi/tool/gen_i18n.dart).
kind=${1:-setup}
[ $# -gt 0 ] && shift
case "$kind" in
  post-checkout)
    # 3rd argument 0 = a file checkout (`git checkout -- <path>`): same branch.
    [ "${3:-1}" = 1 ] || exit 0
    ;;
  post-merge | setup) ;;
  *)
    echo "usage: sh tool/git_hooks/gen_i18n.sh post-checkout|post-merge|setup [hook args]" >&2
    exit 64
    ;;
esac

say() { echo "fushi gen-i18n ($kind): $*" >&2; }
hook_exit() { if [ "$kind" = setup ]; then exit "$1"; else exit 0; fi; }

# git runs this from a hook: in a linked worktree it exports GIT_DIR & co.,
# which the Flutter SDK launchers misread as the SDK's own repository
# (tool/git_hooks/git_env.sh, BUG-5749). Ask git about this checkout first,
# then drop those variables before anything Dart starts.
. "$(dirname "$0")/git_env.sh"
root=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
if ! fushi_drop_git_env; then
  say "git rev-parse --local-env-vars failed; not starting any Dart with git's repository variables set"
  hook_exit 1
fi
# The hook block that called this script lives in the hooks directory every
# worktree shares; an installer from before block versions (any worktree on an
# older ref running its setup) rewrites it with its own older block (BUG-5789).
# This script comes from the tree just checked out, so it is the newest code
# that runs here: say how to put the block back. Read-only (install.sh --check).
if [ "$kind" != setup ] && [ -f "$root/tool/git_hooks/install.sh" ]; then
  if ! stale=$(sh "$root/tool/git_hooks/install.sh" --check 2>&1); then
    say "the shared git hook blocks are older than this checkout's -- an older ref's setup rewrote them (BUG-5789). Restore them: sh tool/git_hooks/install.sh"
    printf '%s\n' "$stale" | sed 's/^/  /' >&2
  fi
fi
gen="$root/fushi/tool/gen_i18n.dart"
[ -f "$gen" ] || exit 0
cfg="$root/.dart_tool/package_config.json"
patched="$root/fushi/tool/patched_pub.dart"
if [ ! -f "$cfg" ]; then
  # A fresh checkout: the root pubspec's path overrides point at links under
  # .dart_tool/fushi_patched/ that nothing created yet, so the FIRST resolution
  # (`dart run melos bootstrap` resolves the workspace before its pre hook runs)
  # would fail. Create them now; patched_pub.dart needs only dart:*, so any
  # SDK's Dart works (FLUTTER_ROOT's / the flutter on PATH's: fushi_sdk_dart).
  if [ -f "$patched" ]; then
    if d=$(fushi_sdk_dart "$root") && "$d" "$patched" link "--repo=$root" >/dev/null; then
      say "patched packages linked (.dart_tool/fushi_patched/)"
    else
      say "could not link the patched packages; run bash ci/apply-patches.sh before the first pub get / melos bootstrap"
    fi
  fi
  say "workspace not resolved yet (no .dart_tool/package_config.json); tool/setup_worktree.ps1 or tool/bootstrap.sh generates strings.g.dart after pub get"
  exit 0
fi
# A changed lockfile = new / different packages: `dart run slang` would fetch
# them itself (network, no pub-cache patches). A pubspec.yaml that only moved
# the +build number re-resolves offline from the lockfile, so it is not a stop.
if [ "$root/pubspec.lock" -nt "$cfg" ]; then
  say "pubspec.lock changed since the last pub get; run tool/setup_worktree.ps1 (or tool/bootstrap.sh) -- it resolves, patches and regenerates strings.g.dart"
  hook_exit 0
fi

# The SDK pub get used (flutterRoot), so the stamp's Dart version and the
# formatter match what analyze / test / build of this checkout run with.
sdk=$(fushi_pub_flutter_root "$root")
if ! dart=$(fushi_bundled_dart "$sdk"); then
  say "no Dart SDK under flutterRoot '$sdk' of .dart_tool/package_config.json; strings.g.dart NOT regenerated -- run: dart fushi/tool/gen_i18n.dart"
  hook_exit 1
fi

# The patched third-party packages are path overrides on links under
# .dart_tool/fushi_patched/ (fushi/tool/patched_pub.dart): a ref with another
# patch set needs them pointed at its copies before anything compiles (and
# before `dart run slang` checks the resolution). A no-op when they match.
if [ -f "$patched" ] && ! "$dart" "$patched" link "--repo=$root" >/dev/null; then
  say "fushi/tool/patched_pub.dart link failed; patched packages are stale -- run: bash ci/apply-patches.sh"
  hook_exit 1
fi

"$dart" "$gen"
rc=$?
if [ "$rc" -ne 0 ]; then
  say "fushi/tool/gen_i18n.dart failed (exit $rc); strings.g.dart is missing or stale -- rerun: dart fushi/tool/gen_i18n.dart"
  hook_exit "$rc"
fi
exit 0
