/// What a git command on the checkout tells of it, for the per-suite result
/// cache (suite_inputs.dart). Only commands and options known to tell no more
/// than the tree holds are let through: git reads commits, refs and its index
/// from .git, which no record of file reads shows, so an option nobody has
/// looked at makes the suite unrememberable.
library;

/// How much of the checkout git was asked for.
enum GitTold {
  /// Nothing but where it is, or files it is recorded to have read itself.
  nothing,

  /// The names in the index.
  names,

  /// What the index holds.
  content,
}

/// Options of git itself, before its command: true for one with a value of its
/// own.
const Map<String, bool> _global = <String, bool>{
  '-C': true,
  '-c': true,
  '--git-dir': true,
  '--work-tree': true,
  '--no-pager': false,
  '-P': false,
  '--no-optional-locks': false,
  '--literal-pathspecs': false,
  '--glob-pathspecs': false,
  '--icase-pathspecs': false,
  '--version': false,
};

/// Variables of git that do not change what it tells of the checkout. (What
/// they name outside it is the machine's, as its git configuration is.)
const Set<String> _environment = <String>{
  'GIT_DIR',
  'GIT_WORK_TREE',
  'GIT_PREFIX',
  'GIT_CEILING_DIRECTORIES',
  'GIT_DISCOVERY_ACROSS_FILESYSTEM',
  'GIT_EXEC_PATH',
  'GIT_PAGER',
  'GIT_PAGER_IN_USE',
  'GIT_EDITOR',
  'GIT_SEQUENCE_EDITOR',
  'GIT_ASKPASS',
  'GIT_TERMINAL_PROMPT',
  'GIT_OPTIONAL_LOCKS',
  'GIT_LITERAL_PATHSPECS',
  'GIT_CONFIG_NOSYSTEM',
  'GIT_CONFIG_GLOBAL',
  'GIT_CONFIG_SYSTEM',
  'GIT_CONFIG_COUNT',
  'GIT_CONFIG_PARAMETERS',
  'GIT_AUTHOR_NAME',
  'GIT_AUTHOR_EMAIL',
  'GIT_AUTHOR_DATE',
  'GIT_COMMITTER_NAME',
  'GIT_COMMITTER_EMAIL',
  'GIT_COMMITTER_DATE',
  'GIT_SSH',
  'GIT_SSH_COMMAND',
  'GIT_SSL_CAINFO',
  'GIT_LFS_SKIP_SMUDGE',
  'GIT_HTTP_LOW_SPEED_LIMIT',
  'GIT_HTTP_LOW_SPEED_TIME',
};

/// What of a command's options is known. An option in none of these is not.
class _Known {
  const _Known({
    this.flags = '',
    this.letters = '',
    this.plain = const <String>{},
    this.valued = const <String>{},
    this.content = const <String>{},
    this.contentFlags = '',
  });

  /// Single-letter options without a value, which may stand together (`-sz`).
  final String flags;

  /// Single-letter options whose value is the rest of the word or the next one.
  final String letters;

  /// Long options without a value, or with one of no matter after `=`.
  final Set<String> plain;

  /// Long options with a value: after `=`, or the next word.
  final Set<String> valued;

  /// Those that tell what the index holds.
  final Set<String> content;
  final String contentFlags;
}

const _Known _lsFiles = _Known(
  flags: 'czo',
  letters: 'x',
  plain: <String>{
    '--cached',
    '--others',
    '--exclude-standard',
    '--full-name',
    '--error-unmatch',
    '--deduplicate',
    '--directory',
    '--no-empty-directory',
  },
  valued: <String>{'--exclude'},
  contentFlags: 'smdtvfu',
  content: <String>{
    '--stage',
    '--modified',
    '--deleted',
    '--unmerged',
    '--format',
    '--eol',
    '--abbrev',
  },
);

const _Known _grep = _Known(
  flags: 'aIivwhHEGPFnlLzcoqpWr',
  letters: 'emABC',
  plain: <String>{
    '--text',
    '--textconv',
    '--no-textconv',
    '--ignore-case',
    '--invert-match',
    '--word-regexp',
    '--full-name',
    '--extended-regexp',
    '--basic-regexp',
    '--perl-regexp',
    '--fixed-strings',
    '--line-number',
    '--column',
    '--files-with-matches',
    '--name-only',
    '--files-without-match',
    '--null',
    '--only-matching',
    '--count',
    '--color',
    '--no-color',
    '--break',
    '--heading',
    '--show-function',
    '--function-context',
    '--quiet',
    '--recursive',
    '--no-recursive',
    '--all-match',
    '--and',
    '--or',
    '--not',
    '--untracked',
    '--no-index',
    '--exclude-standard',
    '--threads',
  },
  valued: <String>{
    '--max-depth',
    '--max-count',
    '--context',
    '--after-context',
    '--before-context',
  },
  content: <String>{'--cached'},
);

const _Known _checkAttr = _Known(
  flags: 'az',
  plain: <String>{'--all', '--stdin'},
  content: <String>{'--cached'},
);

const _Known _checkIgnore = _Known(
  flags: 'qvzn',
  plain: <String>{
    '--quiet',
    '--verbose',
    '--stdin',
    '--non-matching',
    '--no-index',
  },
);

const _Known _hashObject = _Known(
  flags: 'w',
  letters: 't',
  plain: <String>{'--stdin', '--stdin-paths', '--no-filters', '--literally'},
  valued: <String>{'--path'},
);

const _Known _revParse = _Known(
  plain: <String>{
    '--show-toplevel',
    '--show-cdup',
    '--show-prefix',
    '--git-dir',
    '--git-common-dir',
    '--absolute-git-dir',
    '--is-inside-work-tree',
    '--is-inside-git-dir',
    '--is-bare-repository',
    '--path-format',
  },
);

/// The words of [args] before `--` that are no options, whether an option tells
/// what the index holds, and whether one is a pattern (`-e`). Null when an
/// option is not known.
({List<String> before, bool content, bool pattern})? _read(
  List<String> args,
  _Known k,
) {
  final List<String> before = <String>[];
  bool content = false;
  bool pattern = false;
  for (int i = 0; i < args.length; i++) {
    final String a = args[i];
    if (a == '--') break;
    if (a.length < 2 || !a.startsWith('-')) {
      before.add(a);
      continue;
    }
    if (a.startsWith('--')) {
      final int eq = a.indexOf('=');
      final String name = eq < 0 ? a : a.substring(0, eq);
      if (k.content.contains(name)) {
        content = true;
      } else if (k.valued.contains(name)) {
        if (eq < 0) i++;
      } else if (!k.plain.contains(name)) {
        return null;
      }
      continue;
    }
    // `-5`: lines of context.
    if (k.letters.contains('C') && RegExp(r'^-\d+$').hasMatch(a)) continue;
    for (int c = 1; c < a.length; c++) {
      if (k.flags.contains(a[c])) continue;
      if (k.contentFlags.contains(a[c])) {
        content = true;
        continue;
      }
      if (!k.letters.contains(a[c])) return null;
      if (a[c] == 'e') pattern = true;
      if (c == a.length - 1) i++;
      break;
    }
  }
  return (before: before, content: content, pattern: pattern);
}

/// What `git [arguments]` tells of the checkout beyond the files it is
/// recorded to have read itself: words with a space between them (one in a word
/// is a `?`), before them an `--env=<name>` for each GIT_ variable it was
/// started with (suite_reads.c). Null for one that may tell of commits, refs or
/// the repository's own state, or that is not known.
GitTold? gitTold(String arguments) {
  final List<String> a = arguments.split(' ');
  int i = 0;
  while (i < a.length && a[i].startsWith('-')) {
    final String o = a[i];
    if (o.startsWith('--env=')) {
      final String name = o.substring('--env='.length);
      if (!_environment.contains(name) &&
          !RegExp(r'^GIT_(CONFIG_(KEY|VALUE)_\d+|TRACE\w*)$').hasMatch(name)) {
        return null;
      }
      i++;
      continue;
    }
    final int eq = o.startsWith('--') ? o.indexOf('=') : -1;
    final bool? valued = _global[eq < 0 ? o : o.substring(0, eq)];
    if (valued == null) return null;
    i += valued && eq < 0 ? 2 : 1;
  }
  if (i >= a.length) return GitTold.nothing;
  final List<String> rest = a.sublist(i + 1);
  switch (a[i]) {
    case '' || 'version':
      return GitTold.nothing;
    case 'rev-parse':
      final ({List<String> before, bool content, bool pattern})? r = _read(
        rest,
        _revParse,
      );
      // A word of its own is a revision.
      return r == null || r.before.isNotEmpty || rest.contains('--')
          ? null
          : GitTold.nothing;
    case 'hash-object':
      return _read(rest, _hashObject) == null ? null : GitTold.nothing;
    case 'check-ignore':
      // A tracked file is not ignored.
      return _read(rest, _checkIgnore) == null ? null : GitTold.names;
    case 'check-attr':
      final ({List<String> before, bool content, bool pattern})? r = _read(
        rest,
        _checkAttr,
      );
      return r == null
          ? null
          : r.content
          ? GitTold.content
          : GitTold.nothing;
    case 'ls-files':
      final ({List<String> before, bool content, bool pattern})? r = _read(
        rest,
        _lsFiles,
      );
      if (r == null) return null;
      // Ignored files are of no tree.
      final bool others = rest
          .takeWhile((String s) => s != '--')
          .any(
            (String s) =>
                s == '--others' || RegExp(r'^-[a-z]*o[a-z]*$').hasMatch(s),
          );
      if (others && !rest.contains('--exclude-standard')) return null;
      return r.content ? GitTold.content : GitTold.names;
    case 'grep':
      final ({List<String> before, bool content, bool pattern})? r = _read(
        rest,
        _grep,
      );
      // The first word is the pattern; another before `--` may be a revision.
      if (r == null || r.before.length > (r.pattern ? 0 : 1)) return null;
      return r.content ? GitTold.content : GitTold.names;
  }
  return null;
}
