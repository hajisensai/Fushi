// tests-for-changes: fushi/android/app/src/main/**
import 'dart:io';

import 'package:test/test.dart';
import 'package:xml/xml.dart';

/// BUG-6299：glance-appwidget 合并进来的 trampoline Activity 只服务列表型小组件；
/// 本 app 没有列表型小组件，它们收到不带 ACTION_INTENT 的 Intent 就抛异常带走进程，
/// 所以 manifest 里移除。两边必须同进退：
/// - 没有列表型小组件 → 两条 `tools:node="remove"` 都在；
/// - 有了列表型小组件 → 条目点击要靠这两个 Activity，声明必须恢复。
void main() {
  // Tests run with CWD = `fushi/`.
  const String androidNs = 'http://schemas.android.com/apk/res/android';
  const String toolsNs = 'http://schemas.android.com/tools';
  const List<String> trampolines = <String>[
    'androidx.glance.appwidget.action.ActionTrampolineActivity',
    'androidx.glance.appwidget.action.InvisibleActionTrampolineActivity',
  ];

  test('Glance trampoline Activity 的移除声明与列表型小组件的有无一致', () {
    final XmlDocument manifest = XmlDocument.parse(
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
    );
    final Set<String> removed = <String>{
      for (final XmlElement activity in manifest.findAllElements('activity'))
        if (activity.getAttribute('node', namespace: toolsNs) == 'remove')
          activity.getAttribute('name', namespace: androidNs) ?? '',
    };

    final List<String> glanceSources = <String>[];
    final List<String> lazyUsers = <String>[];
    for (final FileSystemEntity entity in Directory(
      'android/app/src/main',
    ).listSync(recursive: true)) {
      if (entity is! File ||
          !(entity.path.endsWith('.kt') || entity.path.endsWith('.java'))) {
        continue;
      }
      final String source = entity.readAsStringSync();
      if (!source.contains('androidx.glance.appwidget')) continue;
      glanceSources.add(entity.path);
      if (source.contains('androidx.glance.appwidget.lazy')) {
        lazyUsers.add(entity.path);
      }
    }
    expect(glanceSources, isNotEmpty, reason: '扫描根错了就是空守卫');

    if (lazyUsers.isEmpty) {
      expect(
        removed,
        containsAll(trampolines),
        reason: '没有列表型小组件时这两个 Activity 只是会崩的入口，保持移除',
      );
    } else {
      expect(
        removed.intersection(trampolines.toSet()),
        isEmpty,
        reason:
            '列表型小组件的条目点击要经 trampoline Activity，'
            '请删掉 manifest 里的 remove 声明：$lazyUsers',
      );
    }
  });
}
