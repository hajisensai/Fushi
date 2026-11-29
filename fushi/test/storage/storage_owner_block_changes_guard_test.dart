import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 守卫：存储条目所有者给出「此刻不能删」的原因（`blockedReasonOf`），就必须在同一个
/// 类里给出这个答案的变化通知（`blockChanges`）。
///
/// 被守住的那类问题：所有者的「能不能删」会随运行状态变（朗读缓存被钉住 / 放开、本地
/// 引擎起停、互联 host 起停），却没有变化通知——存储页那一行的按钮停在打开页面那一刻的
/// 状态，直到重新扫描。原因确实是常量的，显式写 `blockChanges => null` 并注明。
///
/// 判据扫全部产品代码（app 与各个包的 lib），不按文件名单。
void main() {
  String normalized(File f) => f.path.replaceAll(r'\', '/');

  test('覆写 blockedReasonOf 的类同时覆写 blockChanges', () {
    final RegExp classStart = RegExp(
      r'^(?:abstract |final |base )*class \w+',
      multiLine: true,
    );
    final RegExp reason = RegExp(r'@override\s+String\?\s+blockedReasonOf\(');
    final RegExp changes = RegExp(
      r'@override\s+Stream<void>\??\s+get\s+blockChanges\b',
    );
    final List<String> missing = <String>[];
    int owners = 0;
    for (final String root in <String>['lib', '../packages']) {
      for (final FileSystemEntity e in Directory(
        root,
      ).listSync(recursive: true)) {
        if (e is! File ||
            !e.path.endsWith('.dart') ||
            e.path.endsWith('.g.dart')) {
          continue;
        }
        if (root != 'lib' && !normalized(e).contains('/lib/')) continue;
        final String code = maskComments(e.readAsStringSync());
        if (!code.contains('blockedReasonOf')) continue;
        final List<RegExpMatch> starts = classStart.allMatches(code).toList();
        for (int i = 0; i < starts.length; i++) {
          final int end = i + 1 < starts.length
              ? starts[i + 1].start
              : code.length;
          final String body = code.substring(starts[i].start, end);
          if (!reason.hasMatch(body)) continue;
          owners++;
          if (!changes.hasMatch(body)) {
            missing.add('${normalized(e)}: ${starts[i].group(0)}');
          }
        }
      }
    }
    // 判据本身没漂：app 里至少有互联遗留、朗读缓存、本地引擎三个会变的所有者。
    expect(owners, greaterThanOrEqualTo(4));
    expect(
      missing,
      isEmpty,
      reason:
          '这些所有者给了「此刻不能删」的原因却没给变化通知：存储页那一行会停在旧状态。'
          '把原因依赖的状态的变化通知转成 blockChanges（notifierChanges / '
          'listenableChanges / mergedChanges）；原因是常量就显式写 '
          '`blockChanges => null` 并注明。',
    );
  });
}
