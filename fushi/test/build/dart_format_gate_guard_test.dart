// tests-for-changes: tool/git_hooks/*
// The whole repo is dart-formatted and a CI gate keeps it so (2026-11-01).
// This pins the wiring: history-guard.yml runs tool/dart_format.sh check after
// pub get on every push, and the script keeps its documented
// exclusions (vendored upstream, forks, generator output) and Windows-safe
// batching.
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart' show resolveBash;

void main() {
  final String root = Directory.current.parent.path;
  String read(String rel) => File('$root/$rel').readAsStringSync();

  test('history-guard.yml runs the check after pub get on every change', () {
    final String wf = read('.github/workflows/history-guard.yml');
    final int pubGet = wf.indexOf('run: flutter pub get');
    final int check = wf.indexOf('run: bash tool/dart_format.sh check');
    expect(pubGet, isNonNegative);
    expect(check, greaterThan(pubGet));
    // Packages outside the root workspace need their own package_config.json
    // before the check, or the formatter applies the root package's language
    // version to them (a different style than a bootstrapped checkout gets).
    final int standalone = wf.indexOf('run: bash tool/pub_get_standalone.sh');
    expect(standalone, greaterThan(pubGet));
    expect(check, greaterThan(standalone));
    expect(wf, contains('run: bash tool/rust_format.sh check'));
    // No path filter: shallow_fetch_guard_test.dart holds that.
  });

  test('tool/dart_format.sh keeps its scope and batching', () {
    final String sh = read('tool/dart_format.sh');
    for (final String excluded in <String>[
      "':(exclude)third_party/**'",
      "':(exclude)references/**'",
      "':(exclude)ci/patches/**'",
      "':(exclude)packages/flutter_inappwebview_linux/**'",
      "':(exclude)packages/flutter_inappwebview_windows/**'",
      "':(exclude,glob)**/*.g.dart'",
    ]) {
      expect(sh, contains(excluded), reason: excluded);
    }
    expect(sh, contains('--set-exit-if-changed'));
    // The self-check (every package in scope resolved, else exit 2) comes
    // before any file is handed to the formatter; its behaviour is exercised
    // in standalone_packages_guard_test.dart.
    final int selfCheck = sh.indexOf('dart_format: package not resolved');
    expect(selfCheck, isNonNegative);
    expect(sh.indexOf('xargs -0 -s 7000 dart format'), greaterThan(selfCheck));
    // dart.bat goes through cmd.exe (8191-char command line): bounded batches.
    expect(sh, contains('xargs -0 -s 7000 dart format'));
  });
  test('Windows check uses a native SDK only after package validation', () {
    final sh = read('tool/dart_format.sh');
    final ready = sh.indexOf('dart_format: package not resolved');
    final native = sh.indexOf(
      r'xargs -0 -s 24000 -P 4 "$native_dart" format ${extra[@]+"${extra[@]}"}',
    );
    expect(ready, isNonNegative);
    expect(native, greaterThan(ready));
    expect(
      sh,
      contains(
        r'if [[ "$mode" == check && ( "$OSTYPE" == msys* || "$OSTYPE" == cygwin* ) ]]',
      ),
    );
    expect(sh, contains(r'dart --version >/dev/null'));
  });

  test(
    'check preserves spaced paths and reports invalid input without writing files',
    () {
      final repo = Directory.systemTemp.createTempSync('fushi format ');
      addTearDown(() => repo.deleteSync(recursive: true));
      File write(String path, String content) => File('${repo.path}/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync(content);
      write('tool/dart_format.sh', read('tool/dart_format.sh'));
      write('pubspec.yaml', 'name: example\n');
      write(
        '.dart_tool/package_config.json',
        '{"configVersion":2,"packages":[]}',
      );
      final input = write('lib/有 空格.dart', 'void f() {}\n');
      final excluded = write('lib/skip.g.dart', 'void broken(\n');
      ProcessResult git(List<String> args) =>
          Process.runSync('git', args, workingDirectory: repo.path);
      expect(git(['init', '-q']).exitCode, 0);
      expect(git(['add', '--', 'lib', 'pubspec.yaml']).exitCode, 0);
      ProcessResult check() => Process.runSync(resolveBash(), [
        'tool/dart_format.sh',
        'check',
      ], workingDirectory: repo.path);
      final ok = check();
      expect(ok.exitCode, 0, reason: '${ok.stdout}\n${ok.stderr}');
      const unformatted = 'void f( ){ }\n';
      input.writeAsStringSync(unformatted);
      expect(check().exitCode, isNot(0));
      expect(input.readAsStringSync(), unformatted);
      expect(excluded.readAsStringSync(), 'void broken(\n');

      // `fix` leaves `extra=()` empty; bash 3.2 (macOS /bin/bash) with set -u
      // rejects bare `"${extra[@]}"` as an unbound variable.
      final ProcessResult fixed = Process.runSync(resolveBash(), <String>[
        'tool/dart_format.sh',
        'fix',
      ], workingDirectory: repo.path);
      expect(fixed.exitCode, 0, reason: '${fixed.stdout}\n${fixed.stderr}');
      expect(input.readAsStringSync(), 'void f() {}\n');
      expect(excluded.readAsStringSync(), 'void broken(\n');
    },
  );

  // 2026-12-31 两次有人在没装依赖的新检出里 `dart format`，排成别的语言版本的风格，合进 develop 才红。
  group('提交钩子（临时仓里真跑 secret_guard.sh staged）', () {
    late Directory repo;
    void write(String path, String text) => File('${repo.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    ProcessResult git(List<String> args) {
      final ProcessResult r = Process.runSync('git', <String>[
        '-c',
        'user.name=t',
        '-c',
        'user.email=t@example.invalid',
        ...args,
      ], workingDirectory: repo.path);
      return r;
    }

    void ok(ProcessResult r) =>
        expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    ({int code, String out}) commit() {
      final ProcessResult r = Process.runSync(resolveBash(), <String>[
        'tool/git_hooks/secret_guard.sh',
        'staged',
      ], workingDirectory: repo.path);
      return (code: r.exitCode, out: '${r.stdout}${r.stderr}');
    }

    const String config = '.dart_tool/package_config.json';
    const String good = 'void f() {}\n';
    const String bad = 'void f( ){ }\n';

    setUp(() {
      repo = Directory.systemTemp.createTempSync('fushi_format_hook_');
      write('tool/dart_format.sh', read('tool/dart_format.sh'));
      for (final File f in Directory(
        '$root/tool/git_hooks',
      ).listSync().whereType<File>()) {
        final String path = 'tool/git_hooks/${f.uri.pathSegments.last}';
        write(path, f.readAsStringSync());
      }
      write('.gitignore', '.dart_tool/\n*_secret.dart\n*_secrets.dart\n');
      write('pubspec.yaml', 'name: example\n');
      write(config, '{"configVersion":2,"packages":[]}');
      write('lib/old.dart', bad);
      ok(git(<String>['init', '-q', '-b', 'main']));
      ok(git(<String>['add', '-A']));
      ok(git(<String>['commit', '-q', '-m', 'base']));
    });
    tearDown(() => repo.deleteSync(recursive: true));

    test('没排版的拒绝，排好的放行；只看这次暂存的', () {
      write('lib/有 空格.dart', bad);
      ok(git(<String>['add', 'lib']));
      final ({int code, String out}) refused = commit();
      expect(refused.code, isNot(0), reason: refused.out);
      expect(refused.out, contains('bash tool/dart_format.sh fix'));
      final ProcessResult fixed = Process.runSync(resolveBash(), <String>[
        'tool/dart_format.sh',
        'fix',
        'lib/有 空格.dart',
      ], workingDirectory: repo.path);
      ok(fixed);
      expect(File('${repo.path}/lib/有 空格.dart').readAsStringSync(), good);
      expect(File('${repo.path}/lib/old.dart').readAsStringSync(), bad);
      ok(git(<String>['add', 'lib']));
      final ({int code, String out}) passed = commit();
      expect(passed.code, 0, reason: passed.out);
    });

    test('依赖没装：拒绝并给出命令，不改文件；没有 Dart 改动的提交不受影响', () {
      File('${repo.path}/$config').deleteSync();
      write('README.md', 'x\n');
      ok(git(<String>['add', 'README.md']));
      expect(commit().code, 0);
      write('lib/new.dart', good);
      ok(git(<String>['add', 'lib']));
      final ({int code, String out}) refused = commit();
      expect(refused.code, isNot(0));
      expect(refused.out, contains('package not resolved: .'));
      expect(refused.out, contains('cd fushi && dart pub get --offline'));
      final ProcessResult fix = Process.runSync(resolveBash(), <String>[
        'tool/dart_format.sh',
        'fix',
        'lib/old.dart',
      ], workingDirectory: repo.path);
      expect(fix.exitCode, 2);
      expect(File('${repo.path}/lib/old.dart').readAsStringSync(), bad);
    });

    test('合并：从对面带进来的不看，自己解冲突改的看', () {
      ok(git(<String>['checkout', '-q', '-b', 'side']));
      write('lib/theirs.dart', bad);
      write('lib/both.dart', 'void side() {}\n');
      ok(git(<String>['add', '-A']));
      ok(git(<String>['commit', '-q', '-m', 'side']));
      ok(git(<String>['checkout', '-q', 'main']));
      write('lib/both.dart', 'void main() {}\n');
      ok(git(<String>['add', '-A']));
      ok(git(<String>['commit', '-q', '-m', 'ours']));
      expect(git(<String>['merge', '--no-edit', 'side']).exitCode, isNot(0));
      write('lib/both.dart', good);
      ok(git(<String>['add', '-A']));
      final ({int code, String out}) clean = commit();
      expect(clean.code, 0, reason: clean.out);
      write('lib/both.dart', bad);
      ok(git(<String>['add', '-A']));
      final ({int code, String out}) refused = commit();
      expect(refused.code, isNot(0));
      expect(refused.out, contains('both.dart'));
      expect(refused.out, isNot(contains('theirs.dart')));
    });
  });
}
