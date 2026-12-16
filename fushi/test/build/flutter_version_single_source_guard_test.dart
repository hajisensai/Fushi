// tests-for-changes: .github/workflows/**
// tests-for-changes: fushi/.fvmrc

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// 守卫：本地钉的 Flutter（`fushi/.fvmrc`）与 CI 各 workflow 的 `flutter-version`
/// 必须是**同一个版本**。
///
/// 起因（2026-09-30）：CLAUDE.md 长期写着「本地 `.fvmrc` 3.41.6，CI 3.44.0」。
/// 两个版本的 analyzer / lint 结论不同，于是「本地 analyze 过了、CI 还红」
/// 成了照章办事就会发生的事；3.41.6 跑 `pub get` 还会把 lockfile 切走（本机实测）。
/// `tool/pre_push_check.dart` 第 0 步拿本地 SDK 比 CI 的钉版，这条守卫保证钉版
/// 本身只有一个：只改一边，本地与 CI 同时红。
void main() {
  test('fushi/.fvmrc 不低于 3.50.2（BUG-5625：Linux Wayland 子表面死锁）', () {
    final String pinned = _pinnedFlutter();
    final List<int>? have = _parseVersion(pinned);
    expect(have, isNotNull, reason: 'fushi/.fvmrc 的 "$pinned" 不是 x.y.z 版本号');
    const List<int> floor = <int>[3, 50, 2];
    expect(
      _compareVersions(have!, floor) >= 0,
      isTrue,
      reason:
          'fushi/.fvmrc 钉 $pinned，低于 3.50.2。3.50.0 / 3.50.1 的 Linux 嵌入层在 Wayland 上'
          '用 FlViewRendererSubsurface，raster 线程拿着 frame_mutex 做 eglSwapBuffers，'
          'Niri / labwc + 硬件 Mesa 下与 GTK 主线程互等，启动即卡死（BUG-5625，'
          'docs/bugs/BUG-5625-linux-home-screen-freeze.md）。上游修复 flutter/flutter#196945'
          '（present 前先放锁）经 #197353 进了 3.50.2 / 3.50.3，不要降回去。',
    );
  });

  test('fushi/.fvmrc 与全部 workflow 的 flutter-version 一致', () {
    final String pinned = _pinnedFlutter();

    final RegExp versionLine = RegExp(
      r'''flutter-version:\s*['"]?([0-9][0-9A-Za-z.+-]*)['"]?''',
    );
    final Map<String, Set<String>> byWorkflow = <String, Set<String>>{};
    for (final File f in Directory(
      '../.github/workflows',
    ).listSync().whereType<File>()) {
      if (!f.path.endsWith('.yml') && !f.path.endsWith('.yaml')) continue;
      for (final RegExpMatch m in versionLine.allMatches(
        f.readAsStringSync(),
      )) {
        byWorkflow
            .putIfAbsent(f.uri.pathSegments.last, () => <String>{})
            .add(m.group(1)!);
      }
    }
    // 规模哨兵：正则或目录塌了时「零处引用」与「全部一致」退出码一样。
    expect(byWorkflow.length, greaterThanOrEqualTo(3));

    final List<String> drift = <String>[
      for (final MapEntry<String, Set<String>> e in byWorkflow.entries)
        for (final String v in e.value)
          if (v != pinned) '${e.key}: $v',
    ];
    expect(
      drift,
      isEmpty,
      reason:
          'fushi/.fvmrc 钉 $pinned，这些 workflow 用的不是它（本地与 CI 必须同版本，'
          '升级时两边一起改）：\n${drift.join('\n')}',
    );
  });
}

/// `fushi/.fvmrc` 钉的 Flutter 版本（测试从 `fushi/` 跑）。
String _pinnedFlutter() {
  final Object? fvmrc = jsonDecode(File('.fvmrc').readAsStringSync());
  expect(fvmrc, isA<Map<String, Object?>>());
  return (fvmrc! as Map<String, Object?>)['flutter']! as String;
}

/// `x.y.z`（可带 `-pre` / `+build` 后缀，比较时忽略）解析成三段整数；不是就返回 null。
List<int>? _parseVersion(String version) {
  final String core = version.trim().split('-').first.split('+').first;
  final List<String> parts = core.split('.');
  if (parts.length != 3 ||
      parts.any((String v) => !RegExp(r'^[0-9]+$').hasMatch(v))) {
    return null;
  }
  return parts.map(int.parse).toList();
}

/// 逐段比较两个三段版本号：a < b 为负，相等为 0，a > b 为正。
int _compareVersions(List<int> a, List<int> b) {
  for (int i = 0; i < 3; i++) {
    final int c = a[i].compareTo(b[i]);
    if (c != 0) return c;
  }
  return 0;
}
