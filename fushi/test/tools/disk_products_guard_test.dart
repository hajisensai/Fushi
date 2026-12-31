// tests-for-changes: **/.gitignore
// tests-for-changes: **/Cargo.toml
// tests-for-changes: fushi/tool/**
// tests-for-changes: tool/**
// 守卫：我们的工具新写出一个大目录，就必须在 tool/disk/products.dart 里登记（能删的进
// kDiskProducts，不能删的进 kDiskKept / kDiskKeptNames 并写理由），否则没有任何东西会清它，
// 磁盘迟早被写满（BUG-6948）。
//
// 三个来源：我们自己的 .gitignore 里以 `/` 结尾的目录、每个 Cargo 工作区的 target、
// tool/ 与 fushi/tool/ 建的临时目录前缀。看不到的：没写进 .gitignore 的目录（git status 会
// 露出来）、测试自己建的临时目录（多为几 KB，常见前缀已登记）。
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../../tool/disk/products.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

List<String> _files(List<String> pathspecs) {
  final ProcessResult r = Process.runSync('git', <String>[
    'ls-files',
    '--',
    ...pathspecs,
  ], workingDirectory: '..');
  expect(r.exitCode, 0, reason: '${r.stderr}');
  return const LineSplitter().convert('${r.stdout}');
}

bool _foreign(String path) =>
    path.contains('third_party/') || path.contains('_external/');

/// Whether the directory [path] (below the repository, may have `*`) is
/// registered; [anywhere]: it is the end of a path.
bool _registered(String path, {required bool anywhere}) {
  if (kDiskKeptNames.containsKey(path.split('/').last)) return true;
  final Iterable<String> all = <String>[
    for (final DiskProduct p in kDiskProducts)
      if (p.place == DiskPlace.checkout) ...p.paths,
    ...kDiskKept.keys,
  ];
  if (anywhere) return all.any((String p) => p == path || p.endsWith('/$path'));
  final String one = path.replaceAll('*', 'x');
  return all.any(
    (String p) =>
        diskPattern(p).hasMatch(one) ||
        diskPattern('$p/*').hasMatch(one) ||
        // All that is in it.
        p == '$path/*',
  );
}

/// The prefixes of the temporary directories [source], Dart, makes: the first
/// string each call has, up to what is put into it.
Iterable<String> _dartTemp(String source) sync* {
  if (!source.contains('createTemp')) return;
  for (final MethodInvocation call in nodesOf<MethodInvocation>(
    DartSource(source).unit,
  )) {
    if (!call.methodName.name.startsWith('createTemp')) continue;
    final StringLiteral? s = nodesOf<StringLiteral>(
      call.argumentList,
    ).firstOrNull;
    final String? prefix = switch (s) {
      StringInterpolation(:final NodeList<InterpolationElement> elements) =>
        (elements.first as InterpolationString).value,
      _ => s?.stringValue,
    };
    if (prefix != null && prefix.isNotEmpty) yield prefix;
  }
}

void main() {
  test('every directory our .gitignore files name is registered', () {
    final List<String> missing = <String>[];
    int seen = 0;
    for (final String file in _files(<String>['.gitignore', '**/.gitignore'])) {
      if (_foreign(file)) continue;
      final String dir = file.contains('/')
          ? '${file.substring(0, file.lastIndexOf('/'))}/'
          : '';
      for (final String line in File('../$file').readAsLinesSync()) {
        final String l = line.trim();
        if (l.startsWith('#') || l.startsWith('!') || !l.endsWith('/')) {
          continue;
        }
        seen++;
        final String rule = l.substring(0, l.length - 1);
        final bool anywhere = rule.startsWith('**/');
        final String path = anywhere
            ? rule.substring(3)
            : '$dir${rule.startsWith('/') ? rule.substring(1) : rule}';
        if (!_registered(path, anywhere: anywhere)) missing.add('$file: $l');
      }
    }
    expect(seen, greaterThan(80));
    expect(
      missing,
      isEmpty,
      reason:
          'register each in fushi/tool/disk/products.dart: kDiskProducts when '
          'a cleanup may delete it, else kDiskKept with why',
    );
  });

  test('every Cargo workspace has its target registered', () {
    final List<String> dirs = <String>[
      for (final String f in _files(<String>['**/Cargo.toml']))
        if (!_foreign(f)) f.substring(0, f.lastIndexOf('/')),
    ];
    expect(dirs, isNotEmpty);
    expect(<String>[
      for (final String d in dirs)
        // A member builds in its workspace's.
        if (!dirs.any((String o) => d.startsWith('$o/')) &&
            !_registered('$d/target', anywhere: false))
          d,
    ], isEmpty);
  });

  test('every temporary directory of our tools is registered', () {
    // What makes one in a script, and its prefix.
    final RegExp made = RegExp(
      r'''(?<=(?:mkdtempSync|mkdtemp)\([^;'"]*['"])[^'"$]+|'''
      // Python: without a prefix it is `tmp...`, which says nothing.
      r'''(?<=tempfile\.\w+\([^)'"]*prefix=['"])[^'"{]+|'''
      r'''(?<=mktemp -d "\$\{TMPDIR:-/tmp\}/)[^"]+?(?=X{4,})''',
    );
    final Set<String> seen = <String>{};
    final List<String> missing = <String>[];
    // Its random part has the form of what makes it (tempEntry).
    final List<String> otherwise = <String>[];
    const Map<String, TempMaker> makers = <String, TempMaker>{
      'dart': TempMaker.dart,
      'mjs': TempMaker.node,
      'py': TempMaker.python,
      'sh': TempMaker.mktemp,
    };
    for (final String file in _files(<String>['tool', 'fushi/tool'])) {
      if (!RegExp(r'\.(dart|mjs|py|sh)$').hasMatch(file) ||
          RegExp(
            r'[_.]test\.\w+$|_test_|/test_[^/]*\.py$|/tests/',
          ).hasMatch(file)) {
        continue;
      }
      final String text = File('../$file').readAsStringSync();
      for (final String prefix
          in file.endsWith('.dart')
              ? _dartTemp(text)
              : made.allMatches(text).map((RegExpMatch m) => m[0]!)) {
        seen.add(prefix);
        final TempMaker by = makers[file.split('.').last]!;
        if (_ours.contains(prefix) &&
            !kDiskProducts.any(
              (DiskProduct p) => p.temp[by]?.contains(prefix) ?? false,
            )) {
          otherwise.add('$file: $prefix is made by ${by.name}');
        }
        if (!_ours.contains(prefix) &&
            !keptTemp('${prefix}AB12CD') &&
            !_elsewhere.contains(prefix)) {
          missing.add('$file: $prefix');
        }
      }
    }
    expect(seen.length, greaterThan(15));
    expect(missing, isEmpty);
    expect(otherwise, isEmpty);
    expect(
      _elsewhere.difference(seen),
      isEmpty,
      reason: 'no longer made: remove it from _elsewhere',
    );
    expect(
      _ours.difference(seen).difference(_theirs),
      isEmpty,
      reason: 'nobody makes it: what is called so is somebody else\'s',
    );
  });

  // 只列工具会建的前缀；app 与包的代码在同一个临时目录里建的不归这里删。
  test('nothing the app itself makes is registered', () {
    final Set<String> app = <String>{
      for (final SourceFile f in productDartSources())
        if (!f.path.contains('packages/fushi_lints/')) ..._dartTemp(f.text),
    };
    expect(app.length, greaterThan(10));
    expect(app.where(_ours.contains), isEmpty);
  });

  test('the register is sound', () {
    expect(
      kDiskProducts.map((DiskProduct p) => p.id).toSet(),
      hasLength(kDiskProducts.length),
    );
    for (final DiskProduct p in kDiskProducts) {
      expect(p.idle, greaterThanOrEqualTo(p.shortIdle), reason: p.id);
      expect(p.madeBy, isNotEmpty);
      expect(p.again, isNotEmpty);
      if (p.place == DiskPlace.checkout) {
        for (final String path in p.paths) {
          expect(path, isNot(matches(r'^(/|\*$|\.git)|\.\.')), reason: p.id);
          expect(kDiskKept, isNot(contains(path)), reason: p.id);
        }
      }
    }
    // Literal prefixes that say whose it is: `fushi-` alone is no name.
    for (final String p in _ours) {
      expect(p, matches(r'^[\w.-]{7,}$'));
      expect(p, isNot(anyOf('fushi-', 'fushi_')));
      expect(keptTemp('${p}AB12CD'), isFalse, reason: p);
    }
    final List<RegExp> temp = <RegExp>[
      for (final DiskProduct p in kDiskProducts)
        if (p.place == DiskPlace.temp)
          for (final String os in <String>['linux', 'macos', 'windows'])
            tempEntry(p.temp, os: os),
    ];
    for (final String no in <String>[
      'claude-0',
      'fushi-review',
      'fushi-notes',
      'fushi_scratch',
      'fushi_gal_voice',
      'fushi-local-gate',
      'fushi-wt',
      'fushi-ask-backup',
      'fushi-ask-AB12CD-copy',
      'flutter_tools.',
      'ssh-abc123',
      'hsperfdata_root',
      'node-compile-cache',
    ]) {
      expect(temp.any((RegExp r) => r.hasMatch(no)), isFalse, reason: no);
    }
    for (final String app in <String>['fushi_scratch', 'fushi_gal_voice']) {
      expect(kDiskKeptTemp, contains(app));
    }
  });
}

final Set<String> _ours = <String>{
  for (final DiskProduct p in kDiskProducts)
    for (final List<String> of in p.temp.values) ...of,
};

/// Made by the SDK and package:test, or by a script in a way this does not see.
const Set<String> _theirs = <String>{
  'flutter_tools.',
  'dart_native_assets_',
  'dart_test.',
  'dart_test.exec.',
  'dart_test.kernel.',
  'dart_test.vm.',
  // tool/mihon/*.ps1: Join-Path GetTempPath() ("..." + GUID).
  'fushi-mihon-build-',
  'fushi-mihon-smoke-',
};

/// Temporary directories that are not in the system's one.
const Set<String> _elsewhere = <String>{
  // tool/native_cdylib_eval.py: in the checkout's build/.
  'p4-',
  // sched_session_queue.dart: in its mailbox's scratch directory.
  'job-',
  // fushi/tool/pack/: beside its output.
  'pack-compat-',
  'pack-deflate-',
  // sched_worker_scripts.dart: in the scheduler's state directory.
  'worker-scripts-',
};
