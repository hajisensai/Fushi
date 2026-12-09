// tests-for-changes: fushi/tool/**
// Which paths a change touched (tool/test_flow/git_changed_paths.dart): a
// rename lists both paths, and no tool under fushi/tool asks git for changed
// paths any other way.
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/git_changed_paths.dart';

String _git(String dir, List<String> args) {
  final ProcessResult r = Process.runSync('git', args, workingDirectory: dir);
  if (r.exitCode != 0) {
    throw StateError('git ${args.join(' ')}: ${r.stderr}');
  }
  return '${r.stdout}'.trim();
}

void main() {
  group('changedPathsBetween', () {
    late Directory repo;
    setUp(() {
      repo = Directory.systemTemp.createTempSync('changed_paths_');
      for (final List<String> a in <List<String>>[
        <String>['init', '-q'],
        <String>['config', 'user.email', 't@example.invalid'],
        <String>['config', 'user.name', 't'],
        <String>['config', 'core.autocrlf', 'false'],
        // The defaults a user may have turned on: renames found anyway.
        <String>['config', 'diff.renames', 'copies'],
      ]) {
        _git(repo.path, a);
      }
    });
    tearDown(() => repo.deleteSync(recursive: true));

    String commit(String message) {
      _git(repo.path, <String>['add', '-A']);
      _git(repo.path, <String>['commit', '-q', '-m', message]);
      return _git(repo.path, <String>['rev-parse', 'HEAD']);
    }

    test('a moved file is listed at its old path too', () {
      Directory('${repo.path}/fushi').createSync();
      Directory('${repo.path}/docs').createSync();
      File('${repo.path}/fushi/x.dart').writeAsStringSync('a\n' * 20);
      final String a = commit('a');
      _git(repo.path, <String>['mv', 'fushi/x.dart', 'docs/x.dart']);
      final String b = commit('b');
      // What the rename-detecting form says (the bug: only docs/x.dart).
      expect(
        _git(repo.path, <String>['diff', '--name-only', a, b]),
        'docs/x.dart',
      );
      expect(
        changedPathsBetween(repo.path, a, b),
        unorderedEquals(<String>['docs/x.dart', 'fushi/x.dart']),
      );
      // Against the working tree as well.
      _git(repo.path, <String>['mv', 'docs/x.dart', 'fushi/y.dart']);
      expect(
        changedPathsBetween(repo.path, b),
        unorderedEquals(<String>['docs/x.dart', 'fushi/y.dart']),
      );
    });

    test('a non-ASCII path is listed as itself', () {
      File('${repo.path}/a.txt').writeAsStringSync('a');
      final String a = commit('a');
      File('${repo.path}/日本語.md').writeAsStringSync('b');
      final String b = commit('b');
      expect(changedPathsBetween(repo.path, a, b), <String>['日本語.md']);
    });

    test('an unknown revision throws', () {
      File('${repo.path}/a.txt').writeAsStringSync('a');
      final String a = commit('a');
      expect(
        () => changedPathsBetween(repo.path, 'f' * 40, a),
        throwsA(isA<ProcessException>()),
      );
    });
  });

  test('no tool under fushi/tool lists changed paths around the helper', () {
    // A `diff` (or diff-tree / log / show ...) git call with --name-only /
    // --name-status in one argument list or one command string.
    final RegExp listCall = RegExp(
      r'''['"](?:diff|diff-tree|diff-index|diff-files|log|show|whatchanged)['"][^\]\)]*?['"]--name-(?:only|status)['"]''',
      dotAll: true,
    );
    final RegExp stringCall = RegExp(
      r'''['"][^'"\n]*\b(?:diff|diff-tree|log|show)\b[^'"\n]*--name-(?:only|status)[^'"\n]*['"]''',
    );
    final List<String> offenders = <String>[];
    int scanned = 0;
    for (final FileSystemEntity e in Directory(
      'tool',
    ).listSync(recursive: true, followLinks: false)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String p = e.path.replaceAll(r'\', '/');
      if (p.endsWith('/test_flow/git_changed_paths.dart')) continue;
      scanned++;
      final String text = e.readAsStringSync();
      for (final RegExpMatch m in <RegExpMatch>[
        ...listCall.allMatches(text),
        ...stringCall.allMatches(text),
      ]) {
        final int line = '\n'.allMatches(text.substring(0, m.start)).length + 1;
        offenders.add('$p:$line');
      }
    }
    expect(scanned, greaterThan(100));
    expect(
      offenders,
      isEmpty,
      reason:
          'list changed paths with changedPathsBetween '
          '(tool/test_flow/git_changed_paths.dart): a bare git diff '
          '--name-only lists a rename by its new path only',
    );
  });
}
