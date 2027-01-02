#!/usr/bin/env bash
# What each test suite of a batch looks at on the file system
# (suite_reads.c), for the per-suite result cache (suite_inputs.dart). Used by
# worker_run.sh on a node and by sched_local_runner.dart here:
#
#   bash suite_reads.sh begin <dir> <checkout> <flutter|dart>
#       makes the recorder in <dir> (empty, the batch's own) and prints the
#       environment the runner has to be started with, one NAME=value a line.
#       Prints nothing where it cannot record (not Linux with glibc, no C
#       compiler): the batch runs as ever and none of its suites is remembered.
#   bash suite_reads.sh collect <dir> <checkout> [<runs>]
#       prints what was recorded as one line of the batch's event stream:
#       {"type":"fushiReads","data":"<base64 of gzip>"}; nothing when nothing
#       was. <runs>: how many times a `dart test` was started; with another
#       number of logs one was lost, which no log can say, and a log that says
#       so is added. (A flutter_tester's log names its suite: one that is not
#       there is missed.) Inside: `P <n> <path>` for every path (relative to the checkout,
#       `.` for itself), then per log `L <name>`, its `T` / `G` / `!` lines, and
#       `<op> <from>[-<to>] ...` with the paths' numbers. The ops are
#       suite_reads.c's, and F: seen there before the suite made something at
#       that path or above it. Only the order of a log tells, and it is lost
#       here.
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
dir=${2:?} repo=$(cd "${3:?}" && pwd -P) || exit 2
case "$1" in
  begin)
    [ "$(uname -s)" = Linux ] || exit 0
    [ -d "$dir" ] || exit 2
    # Beside a library loaded this way already, neither is certain; another
    # recorder steps aside.
    case "${LD_PRELOAD:-}" in '' | */reads.so) ;; *) exit 0 ;; esac
    cc=$(command -v cc || command -v gcc || command -v clang) || exit 0
    "$cc" -shared -fPIC -O2 -fno-delete-null-pointer-checks -o "$dir/reads.so" "$here/suite_reads.c" \
      -ldl -lpthread > "$dir/cc.log" 2>&1 || exit 0
    # It loads, and it writes: a node where it does neither records nothing.
    mkdir "$dir/try" "$dir/logs" || exit 2
    env LD_PRELOAD="$dir/reads.so" FUSHI_READS_DIR="$dir/try" \
      FUSHI_READS_REPO="$repo" FUSHI_READS_KIND=flutter \
      FUSHI_READS_LOG="$dir/try/log" cat "$repo/README.md" > /dev/null 2>&1
    grep -q "^R	$repo/README.md$" "$dir/try/log" 2> /dev/null || exit 0
    printf '%s\n' "LD_PRELOAD=$dir/reads.so" "FUSHI_READS_DIR=$dir/logs" \
      "FUSHI_READS_REPO=$repo" "FUSHI_READS_KIND=${4:?}"
    ;;
  collect)
    runs=${4:-}
    set -- "$dir"/logs/*.reads
    [ -f "$1" ] || exit 0
    : > "$dir/index"
    for f in "$@"; do
      printf 'L\t%s\n' "${f##*/}" >> "$dir/index"
      [ ! -e "$f.lost" ] || printf '!\ta line of this log was lost\n' >> "$dir/index"
      {
        cat "$f"
        LC_ALL=C awk -F '\t' '
          function covered(p) {
            while (p != "") {
              if (p in made) return 1
              if (!sub(/\/[^\/]*$/, "", p)) return 0
            }
            return 0
          }
          seen[$0]++ { next }
          $1 == "W" { made[$2] = 1; next }
          $1 ~ /^[RASDM]$/ && !covered($2) { early[$2] = 1 }
          END { for (p in early) if (covered(p)) print "F\t" p }
        ' "$f"
      } | LC_ALL=C sort -u >> "$dir/index"
    done
    if [ -n "$runs" ] && [ "$#" -ne "$runs" ]; then
      printf 'L\tcount\n!\t%s log(s) of %s run(s)\n' "$#" "$runs" >> "$dir/index"
    fi
    printf '{"type":"fushiReads","data":"'
    {
      LC_ALL=C awk -F '\t' -v repo="$repo" '
        function rel(p) {
          p = substr(p, length(repo) + 2)
          return p == "" ? "." : p
        }
        function flush_op() {
          if (op == "") return
          out = out (from == last ? from : from "-" last)
          print out
          op = ""
        }
        NR == FNR {
          if ($1 ~ /^[RASNDMWF]$/) all[rel($2)] = 1
          next
        }
        FNR == 1 {
          cmd = "LC_ALL=C sort > " sorted
          for (p in all) print p | cmd
          close(cmd)
          while ((getline p < sorted) > 0) { id[p] = ++n; print "P\t" n "\t" p }
        }
        $1 ~ /^[RASNDMWF]$/ {
          i = id[rel($2)]
          if (op == $1 && i == last + 1) { last = i; next }
          if (op == $1) out = out (from == last ? from : from "-" last) " "
          else { flush_op(); op = $1; out = op "\t" }
          from = last = i
          next
        }
        { flush_op(); print }
        END { flush_op() }
      ' sorted="$dir/sorted" "$dir/index" "$dir/index"
      if [ -f "$dir/sorted" ]; then
        LC_ALL=C awk 'match($0, /^(fushi|packages\/[^\/]+)\/build\/unit_test_assets(\/|$)/) {
          pkg = substr($0, 1, RLENGTH)
          sub(/\/build\/unit_test_assets\/?$/, "", pkg)
          if (!seen[pkg]++) print pkg
        }' "$dir/sorted" | while IFS= read -r pkg; do
          [ -n "$pkg" ] || continue
          for name in AssetManifest.bin FontManifest.json; do
            f="$repo/$pkg/build/unit_test_assets/$name"
            if [ -f "$f" ] && [ -r "$f" ]; then
              printf 'B\t%s\t%s\t%s\n' "$pkg" "$name" "$(base64 < "$f" | tr -d '\n')"
            else
              printf 'B\t%s\t%s\t-\n' "$pkg" "$name"
            fi
          done
        done
      fi
    } | gzip -6 | base64 | tr -d '\n'
    printf '"}\n'
    ;;
  *) echo "usage: suite_reads.sh begin|collect ..." >&2; exit 2 ;;
esac
