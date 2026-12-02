// 源码守卫（batch3 N1，BUG-5160 同类缺口）：内置引擎维护节拍只有一个实现。
//
// 做种时长 / 分享率上限、按「关上传」暂停新完成的种子、反吸血、resume 周期落盘，
// 都只能靠周期扫描兑现。以前 app 侧挂在旧下载服务的 tick 上、无头服务端另写一份
// 内容相同的定时器，两处靠约定保持一致；旧服务一删，app 就成了「有内置引擎、没有
// 节拍」（BUG-5160 在服务端出过同一个洞）。现在节拍收进
// `EmbeddedTorrentMaintenanceTicker`，这里钉两条：
//   1. 持有内置引擎宿主槽位（`EmbeddedTorrentHostSlot()`）的文件必须装配节拍；
//   2. `postMaintenanceSweep(` 只在节拍实现里调，不许宿主再各写一份定时器。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// 扫描的源码根（相对 `fushi/`）。
const List<String> _roots = <String>[
  'lib',
  '../packages/fushi_engine/lib',
  '../packages/fushi_server/lib',
];

const String _ticker =
    '../packages/fushi_engine/lib/media/torrent/embedded_torrent_maintenance.dart';

final RegExp _slotConstruction = RegExp(r'\bEmbeddedTorrentHostSlot\s*\(\s*\)');
final RegExp _tickerConstruction = RegExp(
  r'\bEmbeddedTorrentMaintenanceTicker\s*\(',
);
final RegExp _sweepCall = RegExp(r'\.postMaintenanceSweep\s*\(');

/// 去掉 `//` 注释行后的源码。
String _code(String source) => source
    .split('\n')
    .where((String line) => !line.trimLeft().startsWith('//'))
    .join('\n');

Iterable<(String, String)> _sources() sync* {
  for (final String root in _roots) {
    final Directory dir = Directory(root);
    if (!dir.existsSync()) continue;
    for (final FileSystemEntity entity in dir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.endsWith('.g.dart')) continue;
      yield (
        p.posix.joinAll(p.split(p.normalize(entity.path))),
        _code(entity.readAsStringSync()),
      );
    }
  }
}

void main() {
  test('扫描器自检：注释里的调用不算', () {
    expect(
      _sweepCall.hasMatch(_code('  // host.postMaintenanceSweep();')),
      false,
    );
    expect(_sweepCall.hasMatch(_code('  host.postMaintenanceSweep();')), true);
    expect(
      _slotConstruction.hasMatch('final X _s = EmbeddedTorrentHostSlot();'),
      true,
    );
  });

  test('持有内置引擎宿主槽位的宿主都装配了维护节拍', () {
    final List<String> hosts = <String>[];
    final List<String> missing = <String>[];
    for (final (String path, String code) in _sources()) {
      if (!_slotConstruction.hasMatch(code)) continue;
      hosts.add(path);
      if (!_tickerConstruction.hasMatch(code)) missing.add(path);
    }
    // 自检：app 与服务端两个宿主都要被扫到，否则这条守卫什么都没守。
    expect(
      hosts,
      containsAll(<String>[
        'lib/src/models/app_model.dart',
        '../packages/fushi_server/lib/src/download_host.dart',
      ]),
    );
    expect(
      missing,
      isEmpty,
      reason:
          '这些文件建了内置引擎宿主槽位却没装配 EmbeddedTorrentMaintenanceTicker：'
          '做种策略 / 反吸血 / resume 落盘不会兑现',
    );
  });

  test('postMaintenanceSweep 只在节拍实现里调', () {
    final List<String> offenders = <String>[
      for (final (String path, String code) in _sources())
        if (path != p.posix.normalize(_ticker) && _sweepCall.hasMatch(code))
          path,
    ];
    expect(
      offenders,
      isEmpty,
      reason: '维护扫描只经 EmbeddedTorrentMaintenanceTicker 投递，宿主不要再各写一份定时器',
    );
  });
}
