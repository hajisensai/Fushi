import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';

/// 在线源宿主（Mihon / LNReader / 以后的宿主）的扩展管理只有一套：仓库 / 目录 /
/// 安装 / 更新 / 已装源列表的机制在 `lib/src/media/online/host/`，宿主只实现
/// `OnlineSourceHost` 契约并提供自己的卡片。审计 online-host-twin-stacks 记录的
/// 问题是两套各写一份、一边修了另一边漏——这里把「再长出第二份」判红。
void main() {
  final Directory lib = Directory('lib/src');

  List<File> dartFiles(Directory dir) => dir.existsSync()
      ? dir
            .listSync(recursive: true)
            .whereType<File>()
            .where((File f) => f.path.endsWith('.dart'))
            .toList(growable: false)
      : const <File>[];

  String rel(File f) => f.path.replaceAll('\\', '/');

  test('通用宿主 UI 与页面层不直接 import 具体宿主的 manager', () {
    // 宿主专属目录（manga/mihon、novel/online）里的页面本就是那个宿主的；
    // 通用层（online/、pages/）只能经 OnlineSourceHost 契约说话。
    final RegExp concrete = RegExp(
      r'''import\s+'package:fushi/src/media/(manga/mihon/mihon_manager|novel/online/lnreader_manager)\.dart';''',
    );
    final List<String> offenders = <String>[
      for (final Directory dir in <Directory>[
        Directory('lib/src/media/online'),
        Directory('lib/src/pages'),
      ])
        for (final File file in dartFiles(dir))
          if (RegExp(r'_(page|section)\.dart$').hasMatch(file.path) &&
              concrete.hasMatch(file.readAsStringSync()))
            rel(file),
    ];
    expect(
      offenders,
      isEmpty,
      reason: '通用 UI 只认 OnlineSourceHost 契约；要宿主专属能力就把它做成契约层。',
    );
  });

  test('仓库分组表头 / 目录 sliver / 乐观重排代际只在共用宿主 UI 里出现', () {
    // 这三样是两套各写一份时实际分叉过的机制（HBK-AUDIT-016 的重排代际只修了
    // 漫画那边）。定义处与共用层之外再出现，就是又长出了第二份。
    const List<String> mechanisms = <String>[
      'ExtensionStoreGroupHeader(',
      'ExtensionCatalogSliver(',
      '_reorderGeneration',
    ];
    const Set<String> allowed = <String>{
      'lib/src/media/manga/extension_management_tile.dart',
      'lib/src/media/online/host/online_extensions_section.dart',
      'lib/src/media/online/host/online_installed_sources_section.dart',
    };
    final List<String> offenders = <String>[
      for (final File file in dartFiles(lib))
        if (!allowed.contains(rel(file)))
          for (final String token in mechanisms)
            if (file.readAsStringSync().contains(token)) '${rel(file)}: $token',
    ];
    expect(offenders, isEmpty);
  });

  test('每个扩展更新域都登记了宿主（更新提醒 / 自动更新从登记表派生）', () {
    final String appModel = File(
      'lib/src/models/app_model.dart',
    ).readAsStringSync();
    final int start = appModel.indexOf('get _extensionHostsForUpdateCheck');
    expect(start, isNot(-1), reason: '宿主登记表不见了');
    final String registry = appModel.substring(
      start,
      appModel.indexOf('};', start),
    );
    final List<String> missing = <String>[
      for (final UpdateFeedKind kind in UpdateFeedKind.values)
        if (kind.name.endsWith('Extension') &&
            !registry.contains('UpdateFeedKind.${kind.name}:'))
          kind.name,
    ];
    expect(missing, isEmpty, reason: '扩展更新域没接宿主就不会有更新提醒');

    // 反向：实现了宿主契约的类都在登记表里有对应的域（按 updateFeedKind 取）。
    final RegExp feedKind = RegExp(r'UpdateFeedKind\.(\w+Extension)\b');
    for (final File file in dartFiles(lib)) {
      final String text = file.readAsStringSync();
      if (!RegExp(
        r'implements\s+(DirectInstall|VerifiedInstall)SourceHost<',
      ).hasMatch(text)) {
        continue;
      }
      final int getter = text.indexOf('UpdateFeedKind get updateFeedKind');
      expect(getter, isNot(-1), reason: '${rel(file)} 没有 updateFeedKind');
      final String tail = text.substring(getter, getter + 400);
      for (final Match match in feedKind.allMatches(tail)) {
        expect(
          registry.contains('UpdateFeedKind.${match.group(1)}:'),
          isTrue,
          reason: '${rel(file)} 的 ${match.group(1)} 没登记进宿主登记表',
        );
      }
    }
  });
}
