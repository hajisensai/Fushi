// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/scratch_root_reach.dart';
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

  test('规则作用域外的包也不自己写占用遍历（兜底）', () {
    // app 与碰得到专属临时根的包（scratch_root_reach.dart 的名单，都挂了插件——
    // scratch_root_guard_test 对齐）由 analyzer 规则 fushi_tree_bytes_via_storage_walk
    // 按数据流认（目录枚举 → 枚举出的实体 → 实体的大小 → 数值归约，不论 recursive:、
    // 手写递归、读大小放在 helper 里、大小先流进集合 / 字段 / record / 模式变量 / switch
    // 表达式再 fold / reduce / sum / 循环累加——值怎么传由 fushi_lints 的共用局部值流
    // 认）；存量豁免与唯一实现的入口记在它的账本里。名单外的包（Flutter 插件包、纯 FFI 包）只能在这里按源码兜
    // （[looksLikeSizedWalk]），零容忍。兜底范围按规则的作用域派生，不按「挂没挂插件」：
    // 挂了插件却不在作用域里的包，规则同样不在那里跑。
    final Set<String> inScope = scratchRootReachPackages();
    final Set<String> fallback = <String>{};
    final Set<String> hits = <String>{};
    for (final MapEntry<String, String> e in code.entries) {
      if (!e.key.startsWith('../packages/')) continue;
      final String package = e.key.split('/')[2];
      if (inScope.contains(package)) continue;
      fallback.add(package);
      if (looksLikeSizedWalk(e.value)) hits.add(e.key);
    }
    expect(
      hits,
      isEmpty,
      reason:
          '要目录 / 路径的字节数用 measureTreeBytes（后台量）/ treeBytesSync / '
          'pathsBytesSync / listChildrenSync，要逐个文件的大小与时刻（容量整理）用 '
          'measureTreeFiles / treeFilesSync，要分层明细用 measureTreeDetailSync'
          '（fushi_engine storage_tree_walk.dart）。',
    );
    // 防空转：确实有包落在兜底范围里，规则作用域里的包不在里面。
    expect(fallback, contains('fushi_compute'));
    expect(fallback, isNot(contains('fushi_engine')));
  });

  test('兜底判据认得出各种枚举与累加写法，不误报拷贝 / 单文件比较 / 非枚举求和', () {
    for (final String src in <String>[
      // recursive: true + 各种累加。
      for (final String sum in <String>[
        'if (e is File) total += e.lengthSync();',
        'total += (await e.stat()).size;',
        'total += e.statSync().size;',
        'sum = sum + f.lengthSync();',
        '.fold<int>(0, (int s, File f) => s + f.lengthSync());',
        '.map((File f) => f.lengthSync()).sum;',
        '.reduce((int a, int b) => a + b + f.lengthSync());',
      ])
        'for (final e in d.listSync(recursive: true)) { $sum }',
      // 平铺列举（TtsAudioCache.sizeBytes 原来的写法）。
      'await for (final e in root.list()) { if (e is File) total += '
          'await e.length(); }',
      // 复审变异 M1：手写递归。
      'int walk(Directory d) { int total = 0; for (final e in d.listSync()) { '
          'if (e is Directory) { total += walk(e); } else if (e is File) { '
          'total += e.lengthSync(); } } return total; }',
      // 复审变异 M2：读大小放在另一个声明里。
      'int _sizeOf(FileSystemEntity e) => e is File ? e.lengthSync() : 0;\n'
          'int bytes(Directory d) { int total = 0; for (final e in '
          'd.listSync(recursive: true)) { total += _sizeOf(e); } return total; }',
      // 存进局部变量再累加。
      'for (final e in d.listSync()) { final FileStat stat = e.statSync(); '
          'total += stat.size; }',
      'for (final e in d.listSync()) { final int n = e.lengthSync(); '
          'total += n; }',
      // 复审变异 M3：大小作为 collection-for 的元素流进列表，再 fold。
      '<int>[for (final e in d.listSync(recursive: true)) if (e is File) '
          'e.lengthSync()].fold(0, (int a, int b) => a + b);',
      // 复审变异 M4：大小经 add 写进列表，再 reduce。
      'for (final e in d.listSync(recursive: true)) { if (e is File) '
          'sizes.add(e.lengthSync()); } return sizes.reduce((a, b) => a + b);',
      // 同类：Future.wait 收异步大小再循环累加；map 字面量的值再 reduce；addAll + sum。
      'final List<int> sizes = await Future.wait([for (final e in d.list()) '
          'if (e is File) e.length()]); for (final s in sizes) { total += s; }',
      '{for (final e in d.listSync()) if (e is File) e.path: e.lengthSync()}'
          '.values.reduce((a, b) => a + b);',
      'final sizes = <int>[]..addAll(d.listSync().whereType<File>()'
          '.map((f) => f.statSync().size)); return sizes.sum;',
      // wave1f 复审 (a)(b)(c)：实体 / FileStat 先收进集合再累加。
      'for (final e in d.listSync(recursive: true)) { if (e is File) '
          'files.add(e); } for (final f in files) { total += f.lengthSync(); }',
      '<File>[for (final e in d.listSync(recursive: true)) if (e is File) e]'
          '.fold(0, (s, f) => s + f.lengthSync());',
      'final es = d.listSync(); '
          'final stats = await Future.wait(es.map((e) => e.stat())); '
          'for (final s in stats) { total += s.size; }',
      // wave1g 复审 (a)(b)(c)：模式绑定、switch 表达式、record 明细。
      'for (final e in d.listSync()) { if (e case final File f) '
          'total += f.lengthSync(); }',
      'for (final e in d.listSync()) { total += switch (e) { '
          'File() => e.lengthSync(), _ => 0 }; }',
      'for (final e in d.listSync()) { if (e is File) '
          'rows.add((e.path, e.lengthSync())); } '
          'return rows.fold(0, (s, r) => s + r.\$2);',
      // 大小经构造函数进字段、在别的声明里累加。
      'class Row { Row(this.bytes); final int bytes; } '
          'rows = [for (final f in d.listSync().whereType<File>()) '
          'Row(f.lengthSync())]; for (final r in rows) { total += r.bytes; }',
    ]) {
      expect(looksLikeSizedWalk(src), isTrue, reason: src);
    }
    for (final String src in <String>[
      'for (final e in d.listSync(recursive: true)) { '
          'if (e is File && e.lengthSync() > max) continue; }',
      'for (final e in d.listSync(recursive: true)) { copy(e); }',
      'for (final File f in parts) { total += f.lengthSync(); }',
    ]) {
      expect(looksLikeSizedWalk(src), isFalse, reason: src);
    }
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
        'lib/src/ops/settings_flow_ops_storage.dart',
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

/// 规则 fushi_tree_bytes_via_storage_walk 的文本近似（只给规则作用域外的包用），按
/// 整个文件认：[code]（已去注释）里**同时**有目录枚举（`list(` / `listSync(`，不论参数）、
/// 读文件大小（`length()` / `lengthSync()` / `stat()` / `statSync()`）和数值归约（`+=`、
/// 二元 `+`、`fold` / `reduce` / `sum`）。
///
/// 三样之间怎么连（局部变量、集合、模式绑定、switch 表达式、record、构造函数、helper……）
/// 一概不看：文本认不全数据流，只认共现就不会因为换一种传值写法漏掉。代价是多报，规则
/// 作用域外的包零容忍、且现状没有一个文件三样同时出现，多报就是该迁到
/// storage_tree_walk 或把包挂进规则作用域的信号。
bool looksLikeSizedWalk(String code) =>
    RegExp(r'\.list(?:Sync)?\(').hasMatch(code) &&
    RegExp(r'\.(?:length|stat)(?:Sync)?\(\s*\)').hasMatch(code) &&
    RegExp(r'\.(?:fold|reduce)\s*[<(]|\.sum\b|\+=|[^+]\+[^+=]').hasMatch(code);
