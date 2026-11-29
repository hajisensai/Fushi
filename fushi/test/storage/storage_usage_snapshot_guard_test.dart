import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// D4 守卫：存储占用只有一份遍历实现、一份占用快照，三个出口都经快照服务。
///
/// 被守住的那类问题：又一个出口（或又一个所有者）自己起一轮目录遍历——同一棵 GB 级的
/// 树一次会话里被走好几遍，各自的口径（跟不跟符号链接、读不了的项怎么算）还不一样；
/// 或者某个出口绕过快照服务直接删 / 直接扫，删完别的出口看到的还是旧数字。
void main() {
  String source(String path) => File(path).readAsStringSync();
  String codeOf(String path) => maskComments(source(path));

  /// 存储占用这条链上的全部产品文件：引擎的 storage/、app 的服务与所有者、三个出口、
  /// 启动诊断日志、无头服务端的装配。
  const List<String> chain = <String>[
    '../packages/fushi_engine/lib/storage/storage_usage.dart',
    '../packages/fushi_engine/lib/storage/storage_usage_scanner.dart',
    '../packages/fushi_engine/lib/storage/storage_usage_snapshot.dart',
    '../packages/fushi_engine/lib/storage/storage_usage_snapshot_service.dart',
    '../packages/fushi_engine/lib/sync/interconnect_file_box_prune.dart',
    '../packages/fushi_server/lib/src/server_storage_usage.dart',
    'lib/src/storage/storage_usage_service.dart',
    'lib/src/settings/storage_owners.dart',
    'lib/src/settings/storage_usage_actions.dart',
    'lib/src/pages/implementations/storage_usage_view.dart',
    'lib/src/ops/ctl_settings_body_storage.dart',
    'lib/src/diagnostics/storage_footprint_log.dart',
  ];

  test('走树只在 storage_tree_walk.dart：这条链上别的文件不递归列目录、不逐文件取长度', () {
    // 递归列举（`list(recursive: true)`）与逐文件 `length` / `lengthSync` 是自己写遍历
    // 的两个必经动作；列一层目录（区域所有者枚举自己的条目）、递归删除不算。
    final RegExp walk = RegExp(
      r'\blist(?:Sync)?\([^()]*recursive:\s*true'
      r'|\.lengthSync\(\)|\.length\(\)|\bstatSync\(\)\.size',
    );
    final Map<String, List<String>> hits = <String, List<String>>{
      for (final String path in chain)
        if (walk.hasMatch(codeOf(path)))
          path: <String>[
            for (final RegExpMatch m in walk.allMatches(codeOf(path)))
              m.group(0)!,
          ],
    };
    expect(
      hits,
      isEmpty,
      reason:
          '要目录 / 路径的字节数用 treeBytesSync / pathsBytesSync / listChildrenSync，'
          '要分层明细用 measureTreeDetailSync（fushi_engine storage_tree_walk.dart）。',
    );
  });

  test('三个出口都经共用的快照服务取报告，不自己构造扫描', () {
    const Map<String, String> exits = <String, String>{
      'lib/src/pages/implementations/storage_usage_view.dart': 'widget.service',
      'lib/src/ops/ctl_settings_body_storage.dart': 'serviceOf()',
      'lib/src/ops/ctl_data_routes.dart': 'StorageUsageService.shared',
    };
    for (final MapEntry<String, String> e in exits.entries) {
      final String code = codeOf(e.key);
      expect(
        RegExp(r'\.report\(').hasMatch(code),
        isTrue,
        reason: '${e.key} 应当经 ${e.value}.report 取占用报告',
      );
      for (final String banned in <String>[
        'scanStorageUsage(',
        'StorageUsageSnapshot(',
        'StorageUsageSnapshotService(',
        'StorageUsageService(',
        'treeBytesSync(',
        'listChildrenSync(',
      ]) {
        expect(
          code.contains(banned),
          isFalse,
          reason: '${e.key} 不许出现 $banned：出口只消费快照服务的报告',
        );
      }
    }
    // 生产接线：页面、控制通道、管理接口拿的是同一个实例。
    expect(
      codeOf('lib/src/settings/settings_schema_storage.dart'),
      contains('StorageUsageService.shared'),
    );
    expect(
      codeOf('lib/src/ops/ctl_settings_body_storage.dart'),
      contains('StorageUsageService.shared'),
    );
  });

  test('出口删明细只经快照服务（删之前只 stat 这一条，删完按区域失效）', () {
    for (final String path in <String>[
      'lib/src/pages/implementations/storage_usage_view.dart',
      'lib/src/ops/ctl_settings_body_storage.dart',
      'lib/src/settings/storage_usage_actions.dart',
    ]) {
      expect(
        codeOf(path).contains('deleteStorageEntry('),
        isFalse,
        reason: '$path：用 StorageUsageService.deleteEntry，别直接调所有者的删除',
      );
    }
  });

  test('app 与无头服务端的管理接口出同一个线上形状（同一个 toWire）', () {
    expect(
      codeOf('lib/src/ops/ctl_data_routes.dart'),
      contains('report.toWire()'),
    );
    expect(
      codeOf('../packages/fushi_server/lib/src/admin/admin_api.dart'),
      contains('.toWire()'),
    );
    expect(
      codeOf('../packages/fushi_server/lib/src/admin/admin_api.dart'),
      contains('storageUsage.report('),
    );
  });
}
