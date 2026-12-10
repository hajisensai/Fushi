// 设置项「显不显示」与「运行时生效不生效」同源（拍板台 review-setting-visible-vs-effective）。
//
// 1. 对齐：lib 里每个 [SettingApplicability] 都是具名顶层声明，并且同时接到了 schema 的
//    `applicability:`（显隐）与运行时的 `.effective(`（生效值）——只接一边就是两套判据。
// 2. 棘轮（盘点清单）：schema 里直接按设备角色 / 模块可见性写的 `visible:` 闭包，显隐与生效
//    还是两套判据、待逐条核对。按文件的上限只减不增：核过一条（改成 `applicability:` +
//    运行时 `.effective`，或确认运行时同样受这条件约束）就把上限调低；新写的这类显隐一律走
//    `applicability:`。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 读这些名字的 `visible:` 闭包是在按设备事实（互联角色、模块开关）决定显隐。
const List<String> _deviceFactNames = <String>[
  'interconnectActive',
  '_isHostingInterconnect',
  'interconnectEnabled',
  'serverEnabled',
  'isSettingsDestinationVisible',
  'moduleVisibility',
];

/// 待核对的存量（2026-12-10 盘点）：文件 → 直接按设备事实写的 `visible:` 闭包数。只减不增。
const Map<String, int> _deviceFactVisibleCeiling = <String, int>{
  'lib/src/ops/ctl_settings_body_music_effects.dart': 1,
  'lib/src/ops/ctl_settings_body_video_providers.dart': 1,
  'lib/src/settings/settings_schema_ai.dart': 4,
  'lib/src/settings/settings_schema_appearance.dart': 1,
  'lib/src/settings/settings_schema_card_creation.dart': 2,
  'lib/src/settings/settings_schema_downloads.dart': 1,
  'lib/src/settings/settings_schema_game.dart': 1,
  'lib/src/settings/settings_schema_listening.dart': 1,
  'lib/src/settings/settings_schema_local_services.dart': 1,
  'lib/src/settings/settings_schema_lookup.dart': 3,
  'lib/src/settings/settings_schema_manga.dart': 1,
  'lib/src/settings/settings_schema_music.dart': 3,
  'lib/src/settings/settings_schema_page_backdrop.dart': 1,
  'lib/src/settings/settings_schema_services.dart': 3,
  'lib/src/settings/settings_schema_system.dart': 1,
  'lib/src/settings/settings_schema_tracking.dart': 1,
  'lib/src/settings/settings_schema_video.dart': 1,
  'lib/src/sync/sync_settings_schema.dart': 10,
};

/// lib 下全部 Dart 源码（去掉整行注释），键是 `lib/...` 形式的相对路径。
Map<String, String> _libSources() {
  final Map<String, String> out = <String, String>{};
  for (final FileSystemEntity e in Directory('lib').listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    if (e.path.endsWith('.g.dart')) continue;
    final String path = e.path.replaceAll(r'\', '/');
    final String text = e
        .readAsLinesSync()
        .where((String l) => !l.trimLeft().startsWith('//'))
        .join('\n');
    out[path] = text;
  }
  return out;
}

/// 从 [start] 起取一个实参表达式（到同层的 `,` 或闭括号为止）。
String _argumentAt(String src, int start) {
  int depth = 0;
  for (int i = start; i < src.length; i++) {
    final String c = src[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      if (depth == 0) return src.substring(start, i);
      depth--;
    } else if (c == ',' && depth == 0) {
      return src.substring(start, i);
    }
  }
  return src.substring(start);
}

void main() {
  final Map<String, String> sources = _libSources();

  test('扫描面没塌', () {
    expect(sources.length, greaterThan(1000));
    expect(
      sources.keys,
      contains('lib/src/settings/setting_applicability.dart'),
    );
  });

  test('每个 SettingApplicability 都同时接到显隐与运行时生效值', () {
    final RegExp decl = RegExp(
      r'SettingApplicability\s+(\w+)\s*=\s*(?:const\s+)?SettingApplicability\(',
    );
    final RegExp anyCtor = RegExp(r'(?<![\w.])SettingApplicability\(');
    final Map<String, String> declared = <String, String>{};
    int constructed = 0;
    sources.forEach((String path, String src) {
      if (path.endsWith('/setting_applicability.dart')) return;
      for (final RegExpMatch m in decl.allMatches(src)) {
        declared[m.group(1)!] = path;
      }
      constructed += anyCtor.allMatches(src).length;
    });
    expect(declared, isNotEmpty, reason: '扫描不到任何判据，守卫就是假绿');
    expect(
      constructed,
      declared.length,
      reason: '判据一律写成具名顶层声明（`final SettingApplicability kX = ...`），守卫才查得到它',
    );
    final String all = sources.values.join('\n');
    final List<String> problems = <String>[];
    declared.forEach((String name, String path) {
      final bool shown = RegExp(
        'applicability:\\s*${RegExp.escape(name)}\\b',
      ).hasMatch(all);
      final bool effective = RegExp(
        '\\b${RegExp.escape(name)}\\s*\\.\\s*effective\\b',
      ).hasMatch(all);
      if (!shown) problems.add('$name（$path）没有任何设置行 / 分组用 applicability: 声明它');
      if (!effective) {
        problems.add('$name（$path）运行时没有经 .effective 读生效值：显隐和生效又成了两套');
      }
    });
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('按设备事实直接写 visible: 的存量只减不增（新写的走 applicability:）', () {
    final RegExp visibleArg = RegExp(r'\bvisible:\s*');
    final List<RegExp> facts = <RegExp>[
      for (final String n in _deviceFactNames)
        RegExp('(?<![\\w])${RegExp.escape(n)}(?![\\w])'),
    ];
    final Map<String, int> counts = <String, int>{};
    sources.forEach((String path, String src) {
      for (final RegExpMatch m in visibleArg.allMatches(src)) {
        final String arg = _argumentAt(src, m.end);
        if (facts.any((RegExp f) => f.hasMatch(arg))) {
          counts.update(path, (int n) => n + 1, ifAbsent: () => 1);
        }
      }
    });
    expect(counts, isNotEmpty, reason: '一条都扫不到说明扫描器坏了');
    final List<String> over = <String>[];
    final List<String> lower = <String>[];
    counts.forEach((String path, int n) {
      final int ceiling = _deviceFactVisibleCeiling[path] ?? 0;
      if (n > ceiling) over.add('  $path：$n > $ceiling');
      if (n < ceiling) lower.add('  $path：$ceiling → $n');
    });
    _deviceFactVisibleCeiling.forEach((String path, int ceiling) {
      if (!counts.containsKey(path)) lower.add('  $path：$ceiling → 0');
    });
    expect(
      over,
      isEmpty,
      reason:
          '新的设置显隐按设备事实（互联角色 / 模块可见性）直接写在 visible: 里，运行时却读存着的'
          '原值——藏起来还在生效。把条件写成 SettingApplicability，行上 applicability: 声明、'
          '运行时经 .effective 读：\n${over.join('\n')}',
    );
    expect(
      lower,
      isEmpty,
      reason: '核掉了存量，把 _deviceFactVisibleCeiling 同步调低：\n${lower.join('\n')}',
    );
  });
}
