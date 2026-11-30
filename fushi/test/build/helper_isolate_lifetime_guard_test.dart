import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 每个 `Isolate.spawn` 起的辅助 isolate 都要说得清它什么时候退出。
///
/// `Isolate.spawn` 出来的 isolate 不随起它的 isolate 退出。按需常驻、没人显式关闭的池（按 isolate 一份的静态
/// 单例）在所有者寿命短于进程时就漏：`dart test` 每个测试文件一个 isolate、跑完 kill，SRS 内核 worker 每个文件
/// 留下一整个 isolate 组，fushi_engine 全包从约 1 GB 涨到 12 GB 封顶崩溃（2026-11-30，
/// packages/fushi_core/lib/src/utils/owned_isolate.dart）。
///
/// 规则：lib 里调 `Isolate.spawn` 的文件，要么入口调 `exitWhenOwnerExits`（随所有者退出），要么登记在下面
/// [_lifetimes] 里写明退出时机。新起一处常驻 isolate 时先想清楚它归谁关；没人关就绑所有者。
const Map<String, String> _lifetimes = <String, String>{
  // 按任务起：一次任务跑完自己退出，或调用方在 finally 里 kill。
  'packages/fushi_engine/lib/media/audio_cd/audio_cd_ripper.dart': 'job',
  'packages/fushi_engine/lib/media/video/metadata/anidb_ed2k.dart': 'job',
  'packages/fushi_music/lib/src/music_scanner.dart': 'job',
  'fushi/lib/src/dictionary/dict_resource_materializer.dart': 'job',
  'fushi/lib/src/media/manga/audio/manga_audio_package_io.dart': 'job',
  'fushi/lib/src/media/manga/online/mokuro_moe_volume_downloader.dart': 'job',
  'fushi/lib/src/sync/backup_service/restore.part.dart': 'job',
  // 归一个对象所有：对象的 close / dispose / 引用计数归零时 kill 或让它退出。
  'packages/fushi_engine/lib/media/torrent/embedded_torrent_worker.dart':
      'closed',
  'packages/fushi_engine/lib/media/video/bluray/aacs_stream_relay.dart':
      'closed',
  'packages/fushi_engine/lib/ocr/manga_ocr_service_impl.dart': 'closed',
  'packages/fushi_engine/lib/sync/aggregate_sync_owner.dart': 'closed',
  'packages/fushi_music/lib/src/plugin/plugin_ffi.dart': 'closed',
  'packages/fushi_rwkv/lib/src/rwkv_sched.dart': 'closed',
  'packages/fushi_rwkv/lib/src/rwkv_worker.dart': 'closed',
  'fushi/lib/src/diagnostics/thread_cpu_sampler.dart': 'closed',
  'fushi/lib/src/utils/animated_avif_image.dart': 'closed',
};

/// [text] 的代码（注释不算）里是否调了 `Isolate.spawn`（不含 `spawnUri`）。
bool _spawns(String text) =>
    RegExp(r'Isolate\.spawn\b(?!Uri)').hasMatch(maskComments(text));

void main() {
  test('lib 里每处 Isolate.spawn 都绑所有者或登记了退出时机', () {
    final List<Directory> roots = <Directory>[
      Directory('lib'),
      for (final FileSystemEntity e in Directory('../packages').listSync())
        if (e is Directory && Directory('${e.path}/lib').existsSync())
          Directory('${e.path}/lib'),
    ];
    final Set<String> seen = <String>{};
    final List<String> unbound = <String>[];
    for (final Directory root in roots) {
      for (final FileSystemEntity f in root.listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final String text = f.readAsStringSync();
        if (!_spawns(text)) continue;
        String rel = f.path.replaceAll(r'\', '/');
        rel = rel.startsWith('../') ? rel.substring(3) : 'fushi/$rel';
        seen.add(rel);
        if (containsIdentifierCall(text, 'exitWhenOwnerExits')) continue;
        if (_lifetimes.containsKey(rel)) continue;
        unbound.add(rel);
      }
    }
    expect(
      unbound,
      isEmpty,
      reason:
          '这些文件起了辅助 isolate，却没在入口调 exitWhenOwnerExits，也没登记退出时机。'
          '常驻且没人关的（按 isolate 一份的池）要绑所有者；按任务起或归对象关闭的登记进 _lifetimes。',
    );
    expect(
      _lifetimes.keys.where((String k) => !seen.contains(k)).toList(),
      isEmpty,
      reason: '登记的文件已不再调 Isolate.spawn（或改了路径）：删掉或改正登记',
    );
  });
}
