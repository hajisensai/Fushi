import 'package:test/test.dart';

import '../../tool/test_flow/suite_git.dart';

/// What a git command tells of the checkout (suite_git.dart). One taken for
/// less than it tells is a green that does not see an edit; one nobody has
/// looked at must come out as not known.
void main() {
  void all(GitTold? told, List<String> commands) {
    for (final String c in commands) {
      expect(gitTold(c), told, reason: 'git $c');
    }
  }

  test('nothing', () {
    all(GitTold.nothing, <String>[
      '--version',
      'version',
      'rev-parse --show-toplevel',
      '-C .. rev-parse --path-format=absolute --git-common-dir',
      '--env=GIT_DIR --env=GIT_CONFIG_KEY_0 rev-parse --is-inside-work-tree',
      'hash-object -t blob --stdin',
      'check-attr -z --stdin text',
    ]);
  });

  test('names', () {
    all(GitTold.names, <String>[
      'ls-files',
      'ls-files -z',
      'ls-files -co --exclude-standard -z',
      'ls-files -z -- *.dart -s',
      '-c core.quotepath=off ls-files --full-name ../docs',
      'grep -nI --untracked -e a -e b -- fushi/test',
      'grep -lE pattern',
      'grep -C3 -5 -m1 pattern -- a b',
      'grep -e --cached -- a',
      'check-ignore -q build',
    ]);
  });

  test('what the index holds', () {
    all(GitTold.content, <String>[
      'ls-files -s',
      'ls-files -sz',
      'ls-files -zs -- a',
      'ls-files --stage',
      'ls-files --format=%(objectname)',
      'ls-files -m',
      'ls-files -dz',
      'grep --cached guard',
      'grep -n --cached -e guard -- a',
      'check-attr --cached text a',
    ]);
  });

  test('history, the repository itself, or not known', () {
    all(null, <String>[
      'log -1',
      'status --porcelain',
      'rev-parse HEAD',
      'rev-parse --short HEAD',
      'rev-parse --git-dir -- x',
      'grep pattern HEAD',
      'grep -e pattern HEAD -- a',
      'grep -n pattern HEAD:fushi',
      'grep --some-new-option pattern',
      'grep -nO pattern',
      'ls-files --with-tree=HEAD',
      'ls-files -o',
      'ls-files -zo',
      'ls-files --others --ignored --exclude-standard',
      'ls-files --recurse-submodules',
      'ls-files -Q',
      'config user.name',
      'init',
      '--exec-path=/x ls-files',
      '--env=GIT_INDEX_FILE ls-files',
      '--env=GIT_OBJECT_DIRECTORY grep a',
      'too-long',
    ]);
  });
}
