// tests-for-changes: fushi/android/app/src/main/java/app/fushi/reader/widgets/**
// tests-for-changes: fushi/apple/HomeWidgets/**
// tests-for-changes: fushi/lib/src/platform/widget_snapshot_labels.dart
// tests-for-changes: fushi/lib/src/platform/widget_links.dart
// tests-for-changes: fushi/i18n_src/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/platform/widget_links.dart';
import 'package:fushi/src/platform/widget_snapshot.dart';
import 'package:fushi/src/platform/widget_snapshot_labels.dart';

/// Native home-screen widget text and links have one source each:
///
/// - **Labels**: the app's `buildWidgetLabels()` ([kWidgetLabelKeys]). Before the
///   app has pushed a snapshot, the native widgets show the app's own English for
///   a key from a generated table (Kotlin `WIDGET_LABEL_FALLBACKS`, Swift
///   `fushiWidgetLabelFallbacks`). Call sites no longer spell out an English
///   fallback of their own, which is how the same key had drifted into two or
///   three different English texts per platform.
/// - **Android links**: the `WidgetLinks` object, every entry of which must
///   land in [WidgetLink.tryParse]. (The Swift links are checked in
///   `apple_widget_contract_test.dart`.)
///
/// Regenerate the tables after changing a widget label or its English text:
/// `FUSHI_WRITE_WIDGET_LABELS=1 flutter test <this file>` (run it locally,
/// it rewrites the two native files).
void main() {
  const String androidDir =
      'android/app/src/main/java/app/fushi/reader/widgets';
  const String kotlinTableFile = '$androidDir/WidgetSnapshot.kt';
  const String swiftTableFile =
      'apple/HomeWidgets/Shared/FushiWidgetSnapshot.swift';
  const String begin = '// BEGIN GENERATED widget label fallbacks';
  const String end = '// END GENERATED widget label fallbacks';
  final bool write = Platform.environment['FUSHI_WRITE_WIDGET_LABELS'] == '1';

  List<File> sources(String dir, String extension) =>
      Directory(dir)
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith(extension))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));

  String name(File f) => f.uri.pathSegments.last;

  /// English text per key, sorted by key so the generated block is stable.
  List<MapEntry<String, String>> englishLabels() {
    final Map<String, String> values = buildWidgetLabels().values;
    return values.entries.toList()..sort(
      (MapEntry<String, String> a, MapEntry<String, String> b) =>
          a.key.compareTo(b.key),
    );
  }

  String escape(String value, {required bool kotlin}) {
    final String text = value
        .replaceAll(r'\', r'\\')
        .replaceAll('"', r'\"')
        .replaceAll('\n', r'\n');
    return kotlin ? text.replaceAll(r'$', r'\$') : text;
  }

  String kotlinTable() {
    final StringBuffer b = StringBuffer()
      ..writeln(begin)
      ..writeln(
        'internal val WIDGET_LABEL_FALLBACKS: Map<String, String> = mapOf(',
      );
    for (final MapEntry<String, String> e in englishLabels()) {
      b.writeln('    "${e.key}" to "${escape(e.value, kotlin: true)}",');
    }
    b
      ..writeln(')')
      ..write(end);
    return b.toString();
  }

  String swiftTable() {
    final StringBuffer b = StringBuffer()
      ..writeln(begin)
      ..writeln('let fushiWidgetLabelFallbacks: [String: String] = [');
    for (final MapEntry<String, String> e in englishLabels()) {
      b.writeln('  "${e.key}": "${escape(e.value, kotlin: false)}",');
    }
    b
      ..writeln(']')
      ..write(end);
    return b.toString();
  }

  void checkGenerated(String path, String expected) {
    final File file = File(path);
    final String source = file.readAsStringSync();
    // 生成区按首尾两个标记整段匹配（不按文本锚切片，literal_slice_ratchet_guard_test）。
    final RegExpMatch? region = RegExp(
      '${RegExp.escape(begin)}[\\s\\S]*?${RegExp.escape(end)}',
    ).firstMatch(source);
    expect(
      region,
      isNotNull,
      reason: '$path lost its "$begin" / "$end" markers',
    );
    final String current = region!.group(0)!;
    if (write) {
      file.writeAsStringSync(
        source.replaceRange(region.start, region.end, expected),
      );
      return;
    }
    expect(
      current,
      expected,
      reason:
          '$path: the English label table is stale. Regenerate it with '
          'FUSHI_WRITE_WIDGET_LABELS=1 flutter test '
          'test/platform/home_widgets/widget_native_text_guard_test.dart',
    );
  }

  test('Kotlin fallback table is the app English (generated)', () {
    checkGenerated(kotlinTableFile, kotlinTable());
  });

  test('Swift fallback table is the app English (generated)', () {
    checkGenerated(swiftTableFile, swiftTable());
  });

  test('every label key the Android widgets read is published by Dart', () {
    final RegExp use = RegExp(r'(?:label|template)\("(\w+)"');
    final Map<String, String> unknown = <String, String>{};
    final Set<String> used = <String>{};
    for (final File f in sources(androidDir, '.kt')) {
      for (final RegExpMatch m in use.allMatches(f.readAsStringSync())) {
        used.add(m.group(1)!);
        if (!kWidgetLabelKeys.contains(m.group(1))) {
          unknown[m.group(1)!] = name(f);
        }
      }
    }
    expect(used, isNotEmpty);
    expect(unknown, isEmpty, reason: 'keys Dart never publishes');
  });

  test('no widget call site spells out its own English fallback', () {
    // `label("key", <anything>)` takes no second argument any more, and a
    // `template("key", "...", ...)` string literal followed by `,` / `)` is a
    // fallback (placeholder values are `"n" to ...` pairs): the text must come
    // from the app (or the generated table).
    final RegExp labelFallback = RegExp(r'\blabel\("[\w\\()]+",');
    final RegExp templateFallback = RegExp(
      r'template\("\w+",\s*"(?:[^"\\]|\\.)*"\s*[,)]',
    );
    final List<String> offenders = <String>[
      for (final File f in <File>[
        ...sources(androidDir, '.kt'),
        ...sources('apple/HomeWidgets', '.swift'),
      ])
        for (final (int, String) line in f.readAsLinesSync().indexed)
          if (labelFallback.hasMatch(line.$2) ||
              templateFallback.hasMatch(line.$2))
            '${name(f)}:${line.$1 + 1}: ${line.$2.trim()}',
    ];
    expect(offenders, isEmpty);
  });

  test('Android widget links live in WidgetLinks and all land in Dart', () {
    final RegExp literal = RegExp(r'"(fushi://[^"]*)"');
    final List<String> stray = <String>[];
    final Set<String> links = <String>{};
    for (final File f in sources(androidDir, '.kt')) {
      for (final (int, String) line in f.readAsLinesSync().indexed) {
        final String code = line.$2.trimLeft();
        if (code.startsWith('*') || code.startsWith('/')) continue; // KDoc
        for (final RegExpMatch m in literal.allMatches(line.$2)) {
          if (name(f) == 'WidgetLinks.kt') {
            links.add(m.group(1)!);
          } else {
            stray.add('${name(f)}:${line.$1 + 1}: ${m.group(1)}');
          }
        }
      }
    }
    expect(stray, isEmpty, reason: 'use a WidgetLinks constant');
    expect(links, isNotEmpty);
    for (final String url in links) {
      expect(
        WidgetLink.tryParse(url),
        isNotNull,
        reason: '$url has no handler',
      );
    }
  });

  test('Android appends profile only to the actions Dart accepts with one', () {
    // 两边各有一份「哪些落点可以带配置」：对不上时固定配置小组件的点击会被 Dart
    // 整条丢弃（Kotlin 多了）或打开到激活配置（Kotlin 少了）。
    final String kotlin = File('$androidDir/WidgetLinks.kt').readAsStringSync();
    final RegExpMatch? decl = RegExp(
      r'PROFILE_SCOPED_ACTIONS[^=]*=\s*setOf\(([^)]*)\)',
    ).firstMatch(kotlin);
    expect(decl, isNotNull, reason: 'WidgetLinks.PROFILE_SCOPED_ACTIONS');
    final Set<String> android = <String>{
      for (final RegExpMatch m in RegExp(
        r'"([^"]+)"',
      ).allMatches(decl!.group(1)!))
        m.group(1)!,
    };
    expect(android, kProfileScopedWidgetActions);
    expect(
      File('$androidDir/WidgetCommon.kt').readAsStringSync(),
      contains('in WidgetLinks.PROFILE_SCOPED_ACTIONS'),
      reason: 'openLink 按登记表决定是否追加 profile',
    );
  });
}
