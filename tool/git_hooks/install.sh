#!/bin/sh
# Installs (or refreshes) the fushi blocks in the repository's git hooks:
#   post-checkout, post-merge     gen-i18n: a branch switch or merge regenerates
#                                 the untracked fushi/lib/i18n/strings.g.dart and
#                                 the baked-in secret files (tool/git_hooks/gen_i18n.sh)
#   pre-commit, pre-merge-commit  secret guard: refuses a commit that stages a
#                                 baked-in secret (tool/git_hooks/secret_guard.sh)
#
#   sh tool/git_hooks/install.sh        (tool/setup_worktree.ps1 / bootstrap.sh run it)
#
# The hooks directory is `git rev-parse --git-path hooks`: the common git dir
# shared by the main checkout and every worktree, or core.hooksPath when one is
# set. Existing hooks are kept: the block sits between marker lines right
# after the shebang (so an `exit` further down cannot skip it), is replaced in
# place on a re-run and never touches the lines outside it. A hook that is not
# a sh / bash script is left alone with a warning. The block only calls the
# tracked script when the checked-out tree has it (older refs have none).
set -eu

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
git config merge.fushi-i18n-json.name "Fushi i18n JSON key-level merge"
git config merge.fushi-i18n-json.driver "sh tool/git_hooks/i18n_merge_driver.sh %O %A %B"
git config merge.fushi-bugs-index.name "Fushi BUGS.md index row-level merge"
git config merge.fushi-bugs-index.driver "sh tool/git_hooks/bugs_index_merge_driver.sh %O %A %B"
echo "OK merge drivers registered (fushi-i18n-json, fushi-bugs-index)"

hooks=$(git rev-parse --path-format=absolute --git-path hooks)
mkdir -p "$hooks"

# install_block <hook name> <label> <begin marker> <end marker> <block>
install_block() {
  f="$hooks/$1"
  label=$2
  begin=$3
  end=$4
  block=$5
  if [ ! -f "$f" ]; then
    printf '#!/bin/sh\n%s\n' "$block" > "$f"
    chmod +x "$f"
    echo "OK $f: created with the fushi $label block"
    return 0
  fi
  first=$(head -n 1 "$f")
  case "$first" in
    '#!'*/sh | '#!'*/sh' '* | '#!'*/bash | '#!'*/bash' '* | '#!'*'env sh'* | '#!'*'env bash'*) ;;
    *)
      echo "WARN $f is not a sh / bash script ('$first'); not adding the fushi $label block -- call it from the hook yourself (see tool/git_hooks/install.sh)" >&2
      return 0
      ;;
  esac
  tmp="$f.fushi-tmp.$$"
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
    cat "$tmp" > "$f"
    rm -f "$tmp"
    chmod +x "$f"
    echo "OK $f: fushi $label block written (other lines kept)"
  fi
}

begin='# >>> fushi gen-i18n (tool/git_hooks/install.sh rewrites this block) >>>'
end='# <<< fushi gen-i18n <<<'
for name in post-checkout post-merge; do
  block=$(cat <<EOF
$begin
_fushi_gen_i18n="\$(git rev-parse --show-toplevel 2>/dev/null)/tool/git_hooks/gen_i18n.sh"
if [ -f "\$_fushi_gen_i18n" ]; then
  sh "\$_fushi_gen_i18n" $name "\$@"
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
_fushi_secret_guard="\$(git rev-parse --show-toplevel 2>/dev/null)/tool/git_hooks/secret_guard.sh"
if [ -f "\$_fushi_secret_guard" ]; then
  bash "\$_fushi_secret_guard" staged || exit 1
fi
$end
EOF
)
  install_block "$name" "secret guard" "$begin" "$end" "$block"
done
