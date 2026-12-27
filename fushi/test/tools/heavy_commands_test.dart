// tests-for-changes: **/*.bat
// tests-for-changes: **/*.cmd
// tests-for-changes: **/*.mjs
// tests-for-changes: **/*.ps1
// tests-for-changes: **/*.py
// tests-for-changes: **/*.sh
// The one list of heavy commands (tool/test_flow/heavy_commands.dart) and
// everything that derives from it or has to be in it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/gen_heavy_commands.dart';
import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/heavy_commands.dart';

final String _repo = Directory.current.parent.path;

String _read(String path) =>
    File('$_repo/$path').readAsStringSync().replaceAll('\r\n', '\n');

/// Other projects' code, kept as it came.
final RegExp _vendored = RegExp(r'^third_party/|/[a-z0-9]+_external/');

/// The repository's scripts, new ones included.
List<String> _scripts() {
  final ProcessResult r = Process.runSync('git', <String>[
    '-C',
    _repo,
    'ls-files',
    '--cached',
    '--others',
    '--exclude-standard',
    '--',
    ...<String>['sh', 'ps1', 'bat', 'cmd', 'py', 'mjs'].map((e) => '*.$e'),
  ]);
  expect(r.exitCode, 0, reason: '${r.stderr}');
  return <String>[
    for (final String p in (r.stdout as String).split('\n'))
      if (p.isNotEmpty &&
          !_vendored.hasMatch(p) &&
          File('$_repo/$p').existsSync())
        p,
  ];
}

/// [text] without its comment lines and trailing backslash line breaks.
String _code(String path, String text) {
  final RegExp comment = path.endsWith('.mjs')
      ? RegExp(r'^\s*(//|\*|/\*)')
      : path.endsWith('.bat') || path.endsWith('.cmd')
      ? RegExp(r'^\s*(rem\b|::)', caseSensitive: false)
      : RegExp(r'^\s*#');
  return text
      .replaceAll('\r\n', '\n')
      .replaceAll(RegExp(r'<#.*?#>', dotAll: true), '')
      .replaceAll(RegExp(r'[\\`]\n\s*'), ' ')
      .split('\n')
      .where((String l) => !comment.hasMatch(l))
      .join('\n');
}

/// Where [code] starts one of [kHeavyCommands]: `cargo build`,
/// `"$FLUTTER_ROOT/bin/flutter" test`, `& $flutter analyze`,
/// `['cargo', 'test']`, `$FlutterExe ... 'test'`.
String? _heavyIn(String code) {
  for (final HeavyCommand c in kHeavyCommands) {
    if (!c.hook) continue;
    final String exe = c.exe.map(RegExp.escape).join('|');
    final Set<String> next = c.firstArg != null
        ? <String>{c.firstArg!}
        : c.verbs.difference(const <String>{'b', 't'});
    final String tail = next.isEmpty
        ? (c.exe.contains('ctest')
              ? r'''['"]?[ ,]+['"]?-'''
              : r'''['"]? +['"]?[-:$@\w]''')
        : '''['"]?\\)?[ ,]+(?:[@(]*['"]?-[\\w-]+(?:=\\S+)?['"]?[ ,]+)*'''
              '''['"]?(?:${next.map(RegExp.escape).join('|')})(?![\\w-])'''
              // An argument list kept in a variable may be anything.
              '''|['"]? +['"]?(?:\\\$\\{\\w+\\[@\\]|@\\w)''';
    final String? m = RegExp(
      '''(?:^|[\\s;&|(\\['"/\\\\\${])(?:$exe)(?:Exe|Bin)?(?:\\.bat|\\.exe|\\.cmd)?\\}?(?:$tail)''',
      multiLine: true,
      caseSensitive: false,
    ).stringMatch(code);
    if (m != null) return m.trim();
  }
  return null;
}

void main() {
  test('what derives from the list is current', () {
    expect(
      _read(kHeavyCommandsJson),
      heavyCommandsJson(),
      reason: 'dart tool/gen_heavy_commands.dart (from fushi/)',
    );
    final String doc = _read(kHeavyCommandsDoc);
    expect(
      doc,
      heavyCommandsDoc(doc),
      reason: 'dart tool/gen_heavy_commands.dart (from fushi/)',
    );
  });

  test('a script that starts heavy work is in the list', () {
    final Map<String, String> found = <String, String>{
      for (final String path in _scripts())
        if (_heavyIn(_code(path, _read(path))) case final String what)
          path: what,
    };
    // The scan sees what it is for.
    expect(found.keys, contains('native/fushidicts/tests/run_all.sh'));
    expect(found.keys, contains('ci/comprehensive-test.ps1'));
    expect(
      <String>[
        for (final MapEntry<String, String> e in found.entries)
          if (!kHeavyScripts.any((HeavyScript s) => s.matches(e.key)))
            '${e.key}: ${e.value}',
      ],
      isEmpty,
      reason:
          'It must get to the scheduler: source tool/heavy_enter.sh / .ps1 '
          'and add it to kHeavyScripts (tool/test_flow/heavy_commands.dart), '
          'then run dart tool/gen_heavy_commands.dart',
    );
  });

  test('the scan sees the ways a command is spelled', () {
    for (final String line in <String>[
      'cargo build --release',
      'exec cargo ndk -t arm64-v8a build',
      '"\$FLUTTER_ROOT/bin/flutter" test a_test.dart',
      '& \$flutter analyze --no-pub',
      '& \$FlutterExe build windows',
      r'& .\gradlew.bat :app:assembleDebug',
      "subprocess.run(['cargo', 'test'])",
      'cmake --build build',
      'ctest --test-dir build',
      'flutter --no-color test a_test.dart',
      'cargo "\${cargo_args[@]}"',
    ]) {
      expect(_heavyIn(line), isNotNull, reason: line);
    }
    for (final String line in <String>[
      'cargo fetch',
      'flutter pub get',
      'cmake -S . -B build',
      'dart run tool/x.dart',
    ]) {
      expect(_heavyIn(line), isNull, reason: line);
    }
  });

  test('every entry names a script that is there', () {
    final List<String> scripts = _scripts();
    expect(<String>[
      for (final HeavyScript s in kHeavyScripts)
        if (!scripts.any(s.matches)) s.path,
    ], isEmpty);
  });

  test('a script listed as entering by itself does', () {
    for (final String path in _scripts()) {
      final Iterable<HeavyScript> entry = kHeavyScripts
          .where((HeavyScript s) => s.matches(path))
          .take(1);
      if (entry.isEmpty || entry.first.entry != HeavyScriptEntry.self) continue;
      final String code = _code(path, _read(path));
      if (code.contains('heavy.dart')) continue;
      if (code.contains('heavy_run ')) {
        // Command by command: none is left bare.
        expect(code, contains('heavy_enter.sh'), reason: path);
        final String rest = code.replaceAll(RegExp(r'heavy_run [^\n]*'), '');
        expect(_heavyIn(rest), isNull, reason: path);
        continue;
      }
      final (String source, RegExp call) = path.endsWith('.sh')
          ? ('heavy_enter.sh', RegExp(r'(^|\s)heavy_enter "', multiLine: true))
          : ('heavy_enter.ps1', RegExp(r'Invoke-ThroughHeavy -Script'));
      expect(code, contains(source), reason: path);
      expect(call.hasMatch(code), isTrue, reason: '$path never enters');
      // Before the work, not after it. native_libs.* compile in functions
      // and other scripts, called after entering.
      if (path.startsWith('tool/native_libs.')) continue;
      final String before = code
          .split('\n')
          .takeWhile((String line) => !call.hasMatch(line))
          .join('\n');
      expect(
        _heavyIn(before),
        isNull,
        reason: '$path starts heavy work before it enters the scheduler',
      );
    }
  });

  test('heavy.dart books them as the list says', () {
    HeavyKind? kind(List<String> argv) => classifyHeavyCommand(argv).kind;
    expect(kind(<String>['flutter', 'test']), HeavyKind.test);
    expect(
      kind(<String>['dart', r'fushi\tool\analyze.dart', '--', 'flutter']),
      HeavyKind.analyze,
    );
    expect(kind(<String>['cargo', 'test']), HeavyKind.native);
    expect(kind(<String>['cmake', '--build', 'x']), HeavyKind.native);
    expect(kind(<String>['bash', 'tool/rust_test.sh', 'x']), HeavyKind.native);
    expect(
      kind(<String>[
        r'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe',
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        r'D:\x\tool\native_libs.ps1',
        '-Android',
      ]),
      HeavyKind.native,
    );
    expect(
      kind(<String>['powershell', '-File', 'tool/run_windows_itest.ps1']),
      HeavyKind.build,
    );
  });
}
