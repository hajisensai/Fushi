# Sourced (`. "$(dirname "$0")/git_env.sh"`) by every script git itself runs
# for this repository -- the post-checkout / post-merge hook target
# (gen_i18n.sh) and the merge drivers (i18n_merge_driver.sh,
# bugs_index_merge_driver.sh, both through run_repo_dart.sh). Not executable
# on its own. The hook block install.sh writes drops the same variables itself
# before it calls gen_i18n.sh, so a checked-out ref whose script predates this
# file is covered too.
#
# Why: inside a linked worktree git exports the repository-local variables
# (GIT_DIR = <main>/.git/worktrees/<name>, absolute; GIT_INDEX_FILE, ...) to
# hooks, merge drivers, `rebase --exec` and `!` aliases (git 2.55 measured:
# post-checkout of `git checkout` / `git switch`, post-merge, the merge
# driver; not the post-checkout of `git worktree add`, not the main
# checkout). The Flutter SDK launchers (bin/flutter, bin/dart and their .bat
# twins) check their tool snapshot with `git -C "$FLUTTER_ROOT" rev-parse HEAD`
# (bin/internal/shared.sh:124, shared.bat:75); an inherited absolute GIT_DIR
# makes that read *this* repository's HEAD, so the launcher decides the SDK
# changed: it deletes bin/cache/flutter.version.json and rebuilds the tool,
# whose app-jit training run recomputes the version from this repository's
# git -- frameworkVersion "2.9.1" (our old tag), frameworkRevision = our
# commit, repositoryUrl = our remote. Every worktree on the machine then
# refuses that shared SDK (tool/bootstrap.ps1, setup_worktree.ps1). BUG-5537
# (merge driver), BUG-5749 (post-checkout / post-merge hook). The SDK patch
# ci/patches/flutter-sdk/<version>/0004-launcher-drop-caller-git-env.patch
# makes a patched SDK's launchers immune themselves (BUG-5789); this file
# still keeps git's variables away from every Dart these scripts start (an
# unpatched SDK, the Dart tools themselves).
#
# The rule for these scripts, pinned by
# fushi/test/tools/git_entry_env_test.dart: resolve what needs the repository
# first (`git rev-parse --show-toplevel`), then `fushi_drop_git_env`, and only
# then start any Dart / Flutter -- and start the SDK's own Dart binary
# (fushi_sdk_dart), never a launcher that touches the SDK's git state.

# Unsets every repository-local variable git exports to its child processes.
# The list is git's own (`git rev-parse --local-env-vars`, the one git uses
# when it starts a command in another repository), not a copy that drifts.
fushi_drop_git_env() {
  _fushi_vars=$(git rev-parse --local-env-vars) || return 1
  [ -n "$_fushi_vars" ] || return 1
  # shellcheck disable=SC2086 # one variable name per word
  unset $_fushi_vars
  unset _fushi_vars
}

# Prints the flutterRoot that `pub get` recorded in <repo>/.dart_tool/
# package_config.json (a native path; empty when there is none).
fushi_pub_flutter_root() {
  _fushi_cfg="$1/.dart_tool/package_config.json"
  [ -f "$_fushi_cfg" ] || return 0
  sed -n 's|.*"flutterRoot": *"file://\([^"]*\)".*|\1|p' "$_fushi_cfg" | head -n 1 |
    sed -e 's|%20| |g' -e 's|^/\([A-Za-z]:\)|\1|'
}

# Prints the Dart binary bundled in Flutter SDK <root>
# (<root>/bin/cache/dart-sdk/bin/dart[.exe]) when it is there and executable;
# fails when that SDK has none.
fushi_bundled_dart() {
  [ -n "$1" ] || return 1
  for _fushi_c in "$1/bin/cache/dart-sdk/bin/dart.exe" "$1/bin/cache/dart-sdk/bin/dart"; do
    if [ -f "$_fushi_c" ] && [ -x "$_fushi_c" ]; then
      printf '%s\n' "$_fushi_c"
      return 0
    fi
  done
  return 1
}

# Prints the Dart to run repo tools with, from repository <root>: the SDK that
# pub get used (package_config's flutterRoot), else FLUTTER_ROOT's, else the
# SDK of the `flutter` on PATH -- always its bundled binary -- and only when no
# SDK has one (a fresh SDK that never downloaded it) the `dart` command on
# PATH. Call fushi_drop_git_env first: that last resort may be the Flutter
# launcher.
fushi_sdk_dart() {
  fushi_bundled_dart "$(fushi_pub_flutter_root "$1")" && return 0
  fushi_bundled_dart "${FLUTTER_ROOT:-}" && return 0
  if _fushi_f=$(command -v flutter 2>/dev/null); then
    fushi_bundled_dart "$(dirname "$(dirname "$_fushi_f")")" && return 0
  fi
  if command -v dart >/dev/null 2>&1; then
    printf 'dart\n'
    return 0
  fi
  return 1
}
