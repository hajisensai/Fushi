/// A shell command that sets the modification time of [path] (shell syntax,
/// quoted by the caller) [seconds] back. GNU `touch -d "@<epoch>"` is not
/// known to a Mac's touch, so the time is written out for `touch -t`: by GNU
/// `date -d`, else by BSD `date -r` (BUG-6872).
String touchAgo(String path, int seconds) =>
    't=\$(( \$(date +%s) - $seconds )); '
    'touch -t "\$(date -d "@\$t" +%Y%m%d%H%M.%S 2>/dev/null || '
    'date -r "\$t" +%Y%m%d%H%M.%S)" $path';
