// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: fushi/android/app/src/main/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// AnkiDroid 类应用（官方 / 并行版 / kuma3 Anki）的**目标包名单一来源**守卫。
///
/// 机制：「往哪个 AnkiDroid 发卡」只由 native `AnkiDroidTarget`（候选表 + 用户在
/// 「Anki 应用」里的指定）解析一次；权限名、ContentProvider authority、Intent 的目标包
/// 全从它的 `authorityFor` / `permissionFor` / `packageName` 派生。Dart 侧唯一的包名字面量是
/// `kAnkiDroidMainPackage`（`ankidroid_apps.dart`），其余一律派生或问 native。
///
/// 这条守卫让「再写死一个包名」写不出来：任何别的源文件里出现带引号的
/// `com.ichi2.anki…` / `io.github.pedrubik2000…` 都判红——写死主包的地方，切到 kuma3 /
/// 并行版时就是那个静默用错收藏的点（BUG-2195 / 本守卫的起因，外部 PR #4788）。
///
/// 唯一合法的另一处是 `AndroidManifest.xml` 的 `<queries>` / `<uses-permission>`：清单必须
/// 静态声明，由 `ankidroid_parallel_build_guard_test.dart` 逐条对照候选表。
void main() {
  // 带引号的字面量：开引号（单或双）紧跟包名前缀。
  final RegExp packageLiteral = RegExp(
    r'''["']'''
    r'(com\.ichi2\.anki|io\.github\.pedrubik2000)',
  );

  /// 原生源码（Java / Kotlin）：不是 Dart，不在共享语料里，按扩展名列。
  List<({String path, String text})> nativeSources(
    String root,
    Set<String> extensions,
  ) {
    final Directory dir = Directory(root);
    if (!dir.existsSync()) return const <({String path, String text})>[];
    return <({String path, String text})>[
      for (final File f in dir.listSync(recursive: true).whereType<File>())
        if (extensions.any(f.path.endsWith))
          (path: f.path, text: f.readAsStringSync()),
    ];
  }

  String norm(String path) => path.replaceAll(r'\', '/');

  /// 带 [packageLiteral] 的行，按「文件:行」报告；[allow] 放过的文件 / 行不计。
  List<String> offenders(
    List<({String path, String text})> files, {
    required bool Function(String path, String line) allow,
  }) {
    final List<String> out = <String>[];
    for (final ({String path, String text}) file in files) {
      final String path = norm(file.path);
      final List<String> lines = maskComments(file.text).split('\n');
      for (int i = 0; i < lines.length; i++) {
        if (packageLiteral.hasMatch(lines[i]) && !allow(path, lines[i])) {
          out.add('$path:${i + 1}: ${lines[i].trim()}');
        }
      }
    }
    return out;
  }

  test('Dart：包名字面量只在 ankidroid_apps.dart 出现一次', () {
    final List<({String path, String text})> files =
        <({String path, String text})>[
          for (final SourceFile f in <SourceFile>[
            ...dartSourcesUnder('lib'),
            ...dartSourcesUnder('../packages').where(
              (SourceFile f) =>
                  f.path.contains('/lib/') && !f.path.contains('/test/'),
            ),
          ])
            (path: f.path, text: f.text),
        ];
    expect(files, isNotEmpty);
    final List<String> bad = offenders(
      files,
      allow: (String path, String _) =>
          path.endsWith('fushi_anki/lib/src/ankidroid/ankidroid_apps.dart'),
    );
    expect(
      bad,
      isEmpty,
      reason:
          '包名要从 kAnkiDroidMainPackage 派生，或问 native（activeAnkiDroidPackageOrMain / '
          'listAnkiApps）；不要在别处再写死：\n${bad.join('\n')}',
    );
  });

  test(
    'Java / Kotlin：包名字面量只在 AnkiDroidTarget.java（其余是 SharedPreferences 名）',
    () {
      final List<({String path, String text})> files = nativeSources(
        'android/app/src/main',
        <String>{'.java', '.kt'},
      );
      expect(files, isNotEmpty);
      final List<String> bad = offenders(
        files,
        allow: (String path, String line) =>
            path.endsWith('/reader/AnkiDroidTarget.java') ||
            // AnkiDroidHelper 的 deck / model 引用表是 SharedPreferences 文件名
            // （存量持久化名，冻结），不是对某个应用的寻址。
            RegExp(r'"com\.ichi2\.anki\.api\.(decks|models)"').hasMatch(line),
      );
      expect(
        bad,
        isEmpty,
        reason:
            'authority / 权限 / Intent 目标包都经 AnkiDroidTarget.authorityFor / '
            'permissionFor / packageName 取：\n${bad.join('\n')}',
      );
    },
  );

  test('Dart 的主包常量与 native MAIN_PACKAGE / KUMA3 同值', () {
    final String java = maskComments(
      File(
        'android/app/src/main/java/app/fushi/reader/AnkiDroidTarget.java',
      ).readAsStringSync(),
    );
    final RegExpMatch? javaMain = RegExp(
      r'MAIN_PACKAGE\s*=\s*"([^"]+)"',
    ).firstMatch(java);
    // Dart 侧按语法树取常量初值（regex_declaration_body_guard_test：不拿正则抠 Dart 源码）。
    final String dartMain = stringValue(
      DartSource.file(
        '../packages/fushi_anki/lib/src/ankidroid/ankidroid_apps.dart',
      ).initializer('kAnkiDroidMainPackage'),
    );
    expect(javaMain, isNotNull);
    expect(dartMain, javaMain!.group(1));
  });

  test('widget 快照默认不钉包名（空 = native 按「Anki 应用」当场解析）', () {
    final String src = maskComments(
      File('lib/src/platform/widget_snapshot.dart').readAsStringSync(),
    );
    expect(src, contains("this.ankiPackage = ''"));
  });
}
