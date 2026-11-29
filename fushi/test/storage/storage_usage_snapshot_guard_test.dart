import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// D4 守卫：存储占用只有一份遍历实现、一份占用快照，所有出口都经快照服务。
///
/// 被守住的那类问题：又一个出口（或又一个所有者、又一个不相干的模块）自己起一轮目录
/// 遍历求占用——同一棵 GB 级的树一次会话里被走好几遍，各自的口径（跟不跟符号链接、读
/// 不了的项怎么算）还不一样；或者某个出口绕过快照服务直接删 / 直接扫，删完别的出口
/// 看到的还是旧数字。
///
/// 判据按**机制**枚举、扫全部产品代码（app 与各个包的 lib），不按文件名单：新文件里
/// 写出来的第二份实现同样红。
void main() {
  String normalized(File f) => f.path.replaceAll(r'\', '/');

  /// 全部产品代码（app 与各个包的 lib；生成文件除外）。
  final List<File> sources = <File>[
    for (final String root in <String>['lib', '../packages'])
      for (final FileSystemEntity e in Directory(
        root,
      ).listSync(recursive: true))
        if (e is File &&
            e.path.endsWith('.dart') &&
            !e.path.endsWith('.g.dart') &&
            (root == 'lib' || normalized(e).contains('/lib/')))
          e,
  ];
  final Map<String, String> code = <String, String>{
    for (final File f in sources)
      normalized(f): maskComments(f.readAsStringSync()),
  };

  const String walkEntry =
      '../packages/fushi_engine/lib/storage/storage_tree_walk.dart';

  test('求占用的递归遍历只有 storage_tree_walk.dart 一份', () {
    // 「递归列目录，把文件长度累加进一个数」是自己写占用遍历的形态：`list(recursive:
    // true)` 之后不远处 `x += …length()`。递归列举本身（拷贝、找文件）、读单个文件的
    // 长度都不算。
    final RegExp walk = RegExp(
      r'\blist(?:Sync)?\((?:[^()]|\([^()]*\))*recursive:\s*true'
      r'[\s\S]{0,700}?\+=\s*(?:await\s+)?[\w.]+\.(?:length(?:Sync)?\(\)|'
      r'statSync\(\)\.size)',
    );
    final Set<String> hits = <String>{
      for (final MapEntry<String, String> e in code.entries)
        if (e.key != walkEntry && walk.hasMatch(e.value)) e.key,
    };
    expect(
      hits,
      _sizedWalksForOtherPurposes.keys.toSet(),
      reason:
          '要目录 / 路径的字节数用 measureTreeBytes（后台量）/ treeBytesSync / '
          'pathsBytesSync / listChildrenSync，要分层明细用 measureTreeDetailSync'
          '（fushi_engine storage_tree_walk.dart）。清单只许减：里面是遍历时顺带数'
          '字节、但目的不是求占用的存量（见各条理由），迁走就删掉。',
    );
  });

  test('扫描与快照只在装配处构造，出口一律经快照服务', () {
    // 谁能构造扫描 / 快照 / 服务：引擎的 storage/ 自己，与两个宿主各一处的装配。
    const Set<String> assembly = <String>{
      '../packages/fushi_engine/lib/storage/storage_usage_scanner.dart',
      '../packages/fushi_engine/lib/storage/storage_usage_snapshot.dart',
      '../packages/fushi_engine/lib/storage/storage_usage_snapshot_service.dart',
      '../packages/fushi_server/lib/src/server_storage_usage.dart',
      'lib/src/storage/storage_usage_service.dart',
    };
    final RegExp construct = RegExp(
      r'\bscanStorageUsage\(|\bStorageUsageSnapshot\(|'
      r'\bStorageUsageSnapshotService\(|\bStorageUsageService\(|'
      r'\bdeleteStorageEntry\(',
    );
    final Map<String, List<String>> hits = <String, List<String>>{
      for (final MapEntry<String, String> e in code.entries)
        if (!assembly.contains(e.key) &&
            // 声明处（`Future<…> deleteStorageEntry(`）在 storage_usage.dart。
            !e.key.endsWith('fushi_engine/lib/storage/storage_usage.dart') &&
            construct.hasMatch(e.value))
          e.key: <String>[
            for (final RegExpMatch m in construct.allMatches(e.value))
              m.group(0)!,
          ],
    };
    expect(
      hits,
      isEmpty,
      reason:
          '取报告用 StorageUsageService.shared.report / watch，删明细用 '
          'StorageUsageService.shared.deleteEntry（删之前只 stat 这一条，删完按区域'
          '失效）；别自己起扫描、别直接调所有者的删除。',
    );
  });

  test('app 的出口拿的是同一个服务实例', () {
    // 生产代码里取服务只有 `StorageUsageService.shared` 一条路（上一条已钉住没人另外
    // 构造）；消费报告的出口至少这三个都在。
    final Set<String> consumers = <String>{
      for (final MapEntry<String, String> e in code.entries)
        if (e.value.contains('StorageUsageService.shared')) e.key,
    };
    expect(
      consumers,
      containsAll(<String>[
        'lib/src/settings/settings_schema_storage.dart',
        'lib/src/ops/ctl_settings_body_storage.dart',
        'lib/src/ops/ctl_data_routes.dart',
      ]),
    );
  });

  test('app 与无头服务端的管理接口出同一个线上形状（同一个 toWire）', () {
    expect(code['lib/src/ops/ctl_data_routes.dart'], contains('.toWire()'));
    final String admin =
        code['../packages/fushi_server/lib/src/admin/admin_api.dart']!;
    expect(admin, contains('.toWire()'));
    expect(admin, contains('storageUsage.report('));
  });
}

/// 遍历时顺带数字节、但目的不是求占用的存量（只许减）。
const Map<String, String> _sizedWalksForOtherPurposes = <String, String>{
  'lib/src/media/manga/audio/manga_audio_package_import.dart':
      '校验有声包的一卷：逐文件算摘要，字节数与清单比对（完整性校验，不是占用）',
  '../packages/fushi_engine/lib/media/manga/manga_archive_importer.dart':
      '解包体积预算：边走边累加、超预算立刻中止（防压缩炸弹），不是事后求占用',
};
