// 跨 isolate 请求 / 回信的错误信封只有一份实现：`packages/fushi_isolate_reply`（BUG-5640）。
//
// 不变式：worker 里一条请求的失败，到了宿主那边以**同一个错误对象**结束（原生库加载失败过了
// isolate 边界仍是 `Error`，调用方「只接业务异常」才不会把它当业务失败吞掉）；worker 死亡让在等的
// 请求失败。手写信封（`'$e'` 文本、`['unavailable', text]` 标签再重建、各写一份「发不过去退
// RemoteError」）会把这条不变式拆成 N 份各自漂移，所以：
//
// app 与各包 `lib/` / `bin/` 里每个调 `Isolate.spawn(` 的库（文件连同它的 part）都得用
// `package:fushi_isolate_reply`（回信走 `IsolateReply` / `PendingIsolateReplies` / `runIsolateJob`）。
// 确实不是「请求 / 回信」的 isolate（没有失败要带回宿主）按文件登记在 [_kNotRequestReply]，写明理由；
// 登记项必须对上一个现存的、仍然没用共享包的 spawn 点，只减不增。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/source_guard.dart';

/// 不走共享回信信封的 `Isolate.spawn` 库（相对仓库根）→ 理由。只减不增。
const Map<String, String> _kNotRequestReply = <String, String>{
  'fushi/lib/src/dictionary/dict_resource_materializer.dart':
      '逐目录「触读 1 字节」探测：回给宿主的本来就是每个目录的诊断文本（null = 可读），是结果不是'
      '失败信封；纯 Dart 文件 I/O，不碰原生库',
  'packages/fushi_engine/lib/media/torrent/embedded_torrent_worker.dart':
      'BUG-5643 遗留：命令失败压成文本、宿主重建成 EmbeddedTorrentWorkerError（Error，不会落进 '
      'on Exception）；迁到原对象要同时改两处调用方的分流口径，见 BUG',
  'packages/fushi_engine/lib/media/video/bluray/aacs_stream_relay.dart':
      '有意脱敏：启动失败只回 AacsUnitDecryptException 原对象或「起不来」，路径、bearer URL、密钥'
      '字节都不许跨 error / log 边界（见文件内注释）；它是一个流中继，不是请求 / 回信',
};

final Directory _repo = Directory.current.parent;

void main() {
  test('Isolate.spawn 的回信只走 fushi_isolate_reply（登记项与现状相等）', () {
    final Map<String, String> sources = <String, String>{};
    final List<Directory> roots = <Directory>[
      Directory(p.join(_repo.path, 'fushi', 'lib')),
      for (final Directory pkg in Directory(
        p.join(_repo.path, 'packages'),
      ).listSync().whereType<Directory>())
        for (final String sub in const <String>['lib', 'bin'])
          Directory(p.join(pkg.path, sub)),
    ];
    for (final Directory root in roots) {
      if (!root.existsSync()) continue;
      for (final File f in root.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        sources[p.relative(f.path, from: _repo.path).replaceAll(r'\', '/')] =
            maskComments(f.readAsStringSync());
      }
    }
    // 共享包自己是那份实现。
    sources.removeWhere(
      (String file, String _) =>
          file.startsWith('packages/fushi_isolate_reply/'),
    );

    final RegExp spawn = RegExp(r'\bIsolate\s*\.\s*spawn\s*[<(]');
    final RegExp partOf = RegExp(
      r'''^\s*part\s+of\s+['"]([^'"]+)['"]''',
      multiLine: true,
    );
    final RegExp usesShared = RegExp(
      r'''^\s*import\s+['"]package:fushi_isolate_reply/''',
      multiLine: true,
    );
    final Set<String> spawning = <String>{};
    final List<String> offenders = <String>[];
    for (final MapEntry<String, String> e in sources.entries) {
      if (!spawn.hasMatch(e.value)) continue;
      // part 文件看它所属库的 import。
      final RegExpMatch? owner = partOf.firstMatch(e.value);
      final String library = owner == null
          ? e.key
          : p.posix.normalize(p.posix.join(p.posix.dirname(e.key), owner[1]!));
      final String? librarySource = sources[library];
      expect(
        librarySource,
        isNotNull,
        reason: '${e.key} 的 part of 指向 $library，找不到',
      );
      spawning.add(library);
      if (usesShared.hasMatch(librarySource!)) continue;
      if (_kNotRequestReply.containsKey(library)) continue;
      offenders.add(library);
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '这些库起了 worker isolate 却没用 package:fushi_isolate_reply：回信改用 IsolateReply / '
          'PendingIsolateReplies / runIsolateJob（失败带回原错误对象、worker 死亡让在等的请求失败）。'
          '\n${offenders.join('\n')}',
    );
    // 规模哨兵：确实扫到了已迁过去的 worker（engine_isolate.dart 是 fushidicts.dart 的 part，
    // 按所属库记）。
    expect(
      spawning,
      containsAll(<String>[
        'packages/fushi_dictionary/lib/src/engine/fushidicts.dart',
        'packages/fushi_rwkv/lib/src/rwkv_worker.dart',
        'packages/fushi_engine/lib/ocr/manga_ocr_service_impl.dart',
      ]),
    );
    for (final String file in _kNotRequestReply.keys) {
      expect(
        spawning.contains(file) && !usesShared.hasMatch(sources[file]!),
        isTrue,
        reason: '登记项 $file 已经没有不走共享包的 Isolate.spawn 了：删掉这一行（只减不增）。',
      );
    }
  });
}
