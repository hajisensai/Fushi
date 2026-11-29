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

  test('没挂 fushi_lints 的包也不自己写占用遍历（规则作用域外的兜底）', () {
    // app 与挂了插件的包由 analyzer 规则 fushi_tree_bytes_via_storage_walk 按 AST 认
    // （一个声明里既递归列目录、又把文件大小累加成一个数，不论 +=、fold、reduce、
    // map(...).sum）；存量豁免与唯一实现的入口记在它的账本里。插件没挂到的包（Flutter
    // 插件包、纯 FFI 包）只能在这里按源码兜（[looksLikeSizedWalk]）：哪些包没挂由各包的
    // analysis_options.yaml 派生，零容忍。
    bool mounted(String package) {
      final File options = File('../packages/$package/analysis_options.yaml');
      return options.existsSync() &&
          RegExp(
            r'^\s+fushi_lints:',
            multiLine: true,
          ).hasMatch(options.readAsStringSync());
    }

    final Set<String> unmounted = <String>{};
    final Set<String> hits = <String>{};
    for (final MapEntry<String, String> e in code.entries) {
      if (!e.key.startsWith('../packages/')) continue;
      final String package = e.key.split('/')[2];
      if (mounted(package)) continue;
      unmounted.add(package);
      if (looksLikeSizedWalk(e.value)) hits.add(e.key);
    }
    expect(
      hits,
      isEmpty,
      reason:
          '要目录 / 路径的字节数用 measureTreeBytes（后台量）/ treeBytesSync / '
          'pathsBytesSync / listChildrenSync，要分层明细用 measureTreeDetailSync'
          '（fushi_engine storage_tree_walk.dart）。',
    );
    // 防空转：确实有包落在兜底范围里，挂了插件的包不在里面。
    expect(unmounted, contains('fushi_anki'));
    expect(unmounted, isNot(contains('fushi_engine')));
  });

  test('兜底判据认得出各种累加写法，不误报递归拷贝 / 单文件比较', () {
    const String walk = 'for (final e in d.listSync(recursive: true)) {';
    for (final String sum in <String>[
      'if (e is File) total += e.lengthSync();',
      'total += (await e.stat()).size;',
      'total += e.statSync().size;',
      'sum = sum + f.lengthSync();',
      '.fold<int>(0, (int s, File f) => s + f.lengthSync());',
      '.map((File f) => f.lengthSync()).sum;',
      '.reduce((int a, int b) => a + b + f.lengthSync());',
    ]) {
      expect(looksLikeSizedWalk('$walk $sum }'), isTrue, reason: sum);
    }
    for (final String other in <String>[
      'if (e is File && e.lengthSync() > max) continue;',
      'copy(e);',
    ]) {
      expect(looksLikeSizedWalk('$walk $other }'), isFalse, reason: other);
    }
    expect(
      looksLikeSizedWalk(
        'd.listSync(recursive: false); total += e.lengthSync();',
      ),
      isFalse,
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

/// 规则 fushi_tree_bytes_via_storage_walk 的文本近似（只给规则作用域外的包用）：
/// [code]（已去注释）里递归列目录（`list` / `listSync`，`recursive:` 不是 `false`），且
/// 文件大小（`length()` / `lengthSync()` / `stat().size` / `statSync().size` /
/// `(await x.stat()).size`）出现在累加的位置：`+=` 右边、`+` 一侧，或 `map` 闭包的返回值。
bool looksLikeSizedWalk(String code) {
  final RegExp recursiveList = RegExp(
    r'\blist(?:Sync)?\((?:[^()]|\([^()]*\))*recursive:(?!\s*false\b)',
  );
  const String size =
      r'\(?\s*(?:await\s+)?[\w.!?]+\.(?:length(?:Sync)?\(\)|'
      r'stat(?:Sync)?\(\)\s*\)?\s*\.size)';
  final RegExp accumulated = RegExp(
    r'(?:\+=?\s*' + size + r'|\bmap\w*\(\s*\([^)]*\)\s*=>\s*' + size + r')',
  );
  return recursiveList.hasMatch(code) && accumulated.hasMatch(code);
}
