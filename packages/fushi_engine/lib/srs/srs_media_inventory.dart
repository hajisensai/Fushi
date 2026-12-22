/// 复习媒体的只读盘点：一个 profile 的媒体目录里哪些文件没人要、哪些卡片引用的文件不见了、各占多少空间。
/// **这里什么都不删**——结论给人看；自动回收仍只由 srs_purge.dart 按「删除已满保留期」的正面证据做。
///
/// 一个文件归到哪一类，按下面的次序第一个成立的算：
/// 1. **在用**：未删除笔记的现值、笔记类型模板 / CSS / 媒体别名引用着它（内核 `media_live_refs`，与回收同一口径）；
/// 2. **缓存**：文件名带调用方声明的前缀（朗读缓存），随时能重做，有自己的清理入口；
/// 3. **保留**：现在没用到，但还有东西可能要它（[SrsMediaKeeper]）：已删笔记、修改历史、同步队列、草稿、还原点；
/// 4. **不确定**（[SrsMediaDoubt]）：认不出是不是本 app 存进来的、刚写下（引用它的笔记可能还没提交）、或者有来源读不了；
/// 5. **未引用**：前面都不成立，而且每个来源都读完整了。只有这一类是候选。
///
/// 3 的判据是「文件名里的内容哈希有没有在来源的原文里出现过」，不解析引用写法（内核 `media_mentions`，
/// cmd/media_mentions.rs 文件头）：漏认一种写法会把有人要的文件说成没人要，多认只是多留一个。因此名字里没有内容哈希的
/// 文件没法查历史，一律算不确定。
///
/// 先列目录、再读引用：盘点途中新写的引用只会让列表里的文件从「没人要」变成「有人要」，不会反过来。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_srs/fushi_srs.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/srs/apkg/srs_zip_file_reader.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi_engine/srs/srs_media_sync.dart' show srsReferencedMedia;
import 'package:fushi_engine/srs/srs_purge.dart' show kSrsMediaGcGrace;
import 'package:fushi_engine/storage/storage_tree_walk.dart'
    show walkStorageTreeSync;

/// 现在没用到、但还不能算没人要的文件是谁留着的。
enum SrsMediaKeeper { deletedNote, history, syncQueue, draft, restorePoint }

/// 一个没有引用的文件为什么不能算候选。
enum SrsMediaDoubt { unrecognizedName, recent, unreadableSource }

/// 媒体目录里的一个文件。[name] 是相对媒体目录的路径（正常文件就是文件名）。
class SrsMediaInventoryFile {
  const SrsMediaInventoryFile({
    required this.name,
    required this.bytes,
    required this.modifiedMs,
  });

  final String name;
  final int bytes;
  final int modifiedMs;
}

/// 一类文件的个数与大小。
class SrsMediaTally {
  int files = 0;
  int bytes = 0;

  void add(SrsMediaInventoryFile f) {
    files++;
    bytes += f.bytes;
  }
}

/// 读不了的来源：有它在，未引用的结论不成立。
class SrsMediaUnreadableSource {
  const SrsMediaUnreadableSource(this.keeper, this.label, this.error);

  final SrsMediaKeeper keeper;
  final String label;
  final Object error;
}

/// 一次盘点的结果。文件列表都按大小从大到小。
class SrsMediaInventory {
  SrsMediaTally total = SrsMediaTally();
  final SrsMediaTally used = SrsMediaTally();
  final SrsMediaTally cache = SrsMediaTally();
  final Map<SrsMediaKeeper, SrsMediaTally> kept =
      <SrsMediaKeeper, SrsMediaTally>{
        for (final SrsMediaKeeper k in SrsMediaKeeper.values)
          k: SrsMediaTally(),
      };
  final List<SrsMediaInventoryFile> unreferenced = <SrsMediaInventoryFile>[];
  final List<(SrsMediaInventoryFile, SrsMediaDoubt)> uncertain =
      <(SrsMediaInventoryFile, SrsMediaDoubt)>[];

  /// 未删除的笔记、笔记类型引用着、媒体目录里却没有的文件名，按名字排。
  final List<String> missing = <String>[];
  final List<SrsMediaUnreadableSource> unreadable =
      <SrsMediaUnreadableSource>[];

  static int bytesOf(Iterable<SrsMediaInventoryFile> files) =>
      files.fold(0, (int sum, SrsMediaInventoryFile f) => sum + f.bytes);
}

/// 本库之外、可能还提到媒体的一个来源。
sealed class SrsMediaSource {
  const SrsMediaSource(this.keeper, this.label);

  final SrsMediaKeeper keeper;

  /// 读不了时告诉用户是哪一个。
  final String label;

  /// [digests] 里被这个来源提到的。读不全就抛。
  Future<Set<String>> mentioned(SrsDbStore store, List<String> digests);
}

/// 一个目录（含子目录）里的 JSON 文件：待发制卡队列、回写草稿。目录不存在 = 没有内容。
class SrsMediaJsonDirectorySource extends SrsMediaSource {
  const SrsMediaJsonDirectorySource(super.keeper, super.label, this.path);

  final String path;

  @override
  Future<Set<String>> mentioned(SrsDbStore store, List<String> digests) {
    final String root = path;
    return runIsolateWithRoots(() {
      final Set<String> want = digests.toSet();
      final Set<String> out = <String>{};
      final Directory dir = Directory(root);
      if (!dir.existsSync()) return out;
      for (final FileSystemEntity e in dir.listSync(
        recursive: true,
        followLinks: false,
      )) {
        if (e is! File || p.extension(e.path).toLowerCase() != '.json') {
          continue;
        }
        final String text = utf8.decode(
          e.readAsBytesSync(),
          allowMalformed: true,
        );
        out.addAll(srsMediaDigestsIn(text).where(want.contains));
      }
      return out;
    });
  }
}

/// 一份复习库快照（还原点里的 `srs4.db`）。
class SrsMediaSnapshotSource extends SrsMediaSource {
  const SrsMediaSnapshotSource(String label, this.path)
    : super(SrsMediaKeeper.restorePoint, label);

  final String path;

  @override
  Future<Set<String>> mentioned(SrsDbStore store, List<String> digests) async =>
      (await _mentions(store, digests, <String, Object?>{
        'database': path,
      })).complete();
}

/// 已知有、却连清单都读不出来的来源（移动硬盘没接上的备份文件夹、元数据坏了的还原点）：不知道它
/// 提到什么，盘点时一定落进 [SrsMediaInventory.unreadable]。
class SrsMediaUnavailableSource extends SrsMediaSource {
  const SrsMediaUnavailableSource(String label, this.path)
    : super(SrsMediaKeeper.restorePoint, label);

  final String path;

  @override
  Future<Set<String>> mentioned(SrsDbStore store, List<String> digests) async =>
      throw FileSystemException('cannot read media source', path);
}

/// 一份整包备份 zip（定时还原点）：复习部分是 `srs/<n>.bin` 操作流，解到 [tempParent] 下逐条看。
class SrsMediaArchiveSource extends SrsMediaSource {
  const SrsMediaArchiveSource(String label, this.path, this.tempParent)
    : super(SrsMediaKeeper.restorePoint, label);

  final String path;
  final Directory tempParent;

  static final RegExp _stream = RegExp(r'^srs/\d+\.bin$');

  @override
  Future<Set<String>> mentioned(SrsDbStore store, List<String> digests) async {
    final Directory tmp = await tempParent.createTemp('srs_media_inventory_');
    try {
      final String zip = path;
      final String out = tmp.path;
      final List<String> streams = await runIsolateWithRoots(() {
        final Map<String, SrsZipEntry> index = srsReadZipIndex(zip);
        if (index.containsKey('srs.db')) {
          // 协议 3 时代的整包备份：不带操作流，这一版不展开它。
          throw const FormatException('legacy review database in the backup');
        }
        final List<String> files = <String>[];
        final RandomAccessFile raf = File(zip).openSync();
        try {
          for (final SrsZipEntry e in index.values) {
            if (!_stream.hasMatch(e.name)) continue;
            final String file = p.join(out, '${files.length}.bin');
            srsExtractZipEntrySync(raf, e, File(file));
            files.add(file);
          }
        } finally {
          raf.closeSync();
        }
        return files;
      });
      final Set<String> found = <String>{};
      for (final String s in streams) {
        found.addAll(
          (await _mentions(store, digests, <String, Object?>{
            'stream': s,
          })).complete(),
        );
      }
      return found;
    } finally {
      try {
        await tmp.delete(recursive: true);
      } on FileSystemException {
        // 句柄滞后（Windows）：会话临时目录启动时统一清。
      }
    }
  }
}

final RegExp _hexRun = RegExp('[0-9a-fA-F]{40,}');

/// [text] 里出现的 40 位十六进制串（小写）。更长的串里每个位置都算，与内核 `media_mentions` 同一规则。
Set<String> srsMediaDigestsIn(String text) {
  final Set<String> out = <String>{};
  for (final RegExpMatch m in _hexRun.allMatches(text)) {
    final String run = m.group(0)!.toLowerCase();
    for (int i = 0; i + 40 <= run.length; i++) {
      out.add(run.substring(i, i + 40));
    }
  }
  return out;
}

/// 本 app 存下的文件名里的内容哈希；不是那种名字返回 null。
String? _digestOf(String name) {
  if (SrsMediaStore.isContentName(name)) return name.substring(0, 40);
  if (srsIsStyleMediaName(name)) {
    return name.substring(name.length - 44, name.length - 4);
  }
  return null;
}

/// 内核 `media_mentions` 的回包。
class _Mentions {
  const _Mentions(this.history, this.queue, this.opaque);

  final Set<String> history;
  final Set<String> queue;
  final int opaque;

  /// 只问「提没提到」；有这一版看不懂的操作时不算读完整。
  Set<String> complete() {
    if (opaque > 0) throw SrsMediaOpaqueOperations(opaque);
    return <String>{...history, ...queue};
  }
}

/// 来源里有 [count] 条更新的版本写下、这一版看不懂的操作。
class SrsMediaOpaqueOperations implements Exception {
  const SrsMediaOpaqueOperations(this.count);

  final int count;

  @override
  String toString() => '$count operations written by a newer version';
}

Future<_Mentions> _mentions(
  SrsDbStore store,
  List<String> digests, [
  Map<String, Object?> source = const <String, Object?>{},
]) async {
  final Map<String, Object?> r = (await store.sync2Command(
    SrsKernelOp.mediaMentions,
    <String, Object?>{...source, 'digests': digests},
  )).map;
  return _Mentions(
    (r['history']! as List<Object?>).cast<String>().toSet(),
    (r['queue']! as List<Object?>).cast<String>().toSet(),
    r['opaque']! as int,
  );
}

/// [root] 下的全部文件（含子目录）。目录不存在 = 空。
Future<List<SrsMediaInventoryFile>> _listFiles(Directory root) {
  final String path = root.path;
  return runIsolateWithRoots(() {
    final Directory dir = Directory(path);
    final List<SrsMediaInventoryFile> out = <SrsMediaInventoryFile>[];
    if (!dir.existsSync()) return out;
    bool listed = false;
    walkStorageTreeSync(
      dir,
      onFile: (File file, FileStat stat) => out.add(
        SrsMediaInventoryFile(
          name: p.relative(file.path, from: path),
          bytes: stat.size,
          modifiedMs: stat.modified.millisecondsSinceEpoch,
        ),
      ),
      onDirectory: (Directory _, int depth, int _) => listed |= depth == 0,
    );
    // 目录在却列不出来：当成空的会把每个被引用的文件都报成缺失。
    if (!listed) throw FileSystemException('cannot list media', path);
    out.sort((SrsMediaInventoryFile a, SrsMediaInventoryFile b) {
      final int bySize = b.bytes.compareTo(a.bytes);
      return bySize != 0 ? bySize : a.name.compareTo(b.name);
    });
    return out;
  });
}

/// 盘点 [store] 的媒体目录 [mediaRoot]。[sources] = 本库之外的来源；[cachePrefixes] = 缓存文件的文件名前缀；
/// [libraryLabel] = 本库自己有看不懂的操作时在 [SrsMediaInventory.unreadable] 里用的名字。
Future<SrsMediaInventory> srsTakeMediaInventory(
  SrsDbStore store,
  Directory mediaRoot, {
  List<SrsMediaSource> sources = const <SrsMediaSource>[],
  List<String> cachePrefixes = const <String>[],
  String libraryLabel = '',
  DateTime? now,
}) async {
  final SrsMediaInventory out = SrsMediaInventory();
  final List<SrsMediaInventoryFile> files = await _listFiles(mediaRoot);

  // 大小写不敏感：Windows / macOS 默认卷上只差大小写的两个名字是同一个文件（同内核回收）。
  Set<String> lower(Iterable<String> names) => <String>{
    for (final String n in names) n.toLowerCase(),
  };
  const int never = 8640000000000000;
  final Set<String> live = lower(
    await store.liveMediaRefs(aliveAfterMs: never),
  );
  final Set<String> deleted = lower(await store.expiredNoteMediaRefs(never));

  final List<SrsMediaInventoryFile> open = <SrsMediaInventoryFile>[];
  for (final SrsMediaInventoryFile f in files) {
    out.total.add(f);
    final String name = f.name.toLowerCase();
    if (live.contains(name)) {
      out.used.add(f);
    } else if (cachePrefixes.any(f.name.startsWith)) {
      out.cache.add(f);
    } else if (deleted.contains(name)) {
      out.kept[SrsMediaKeeper.deletedNote]!.add(f);
    } else {
      open.add(f);
    }
  }

  final Set<String> present = lower(
    files.map((SrsMediaInventoryFile f) => f.name),
  );
  out.missing.addAll(
    <String>[
      for (final String n in await srsReferencedMedia(store))
        if (!present.contains(n.toLowerCase())) n,
    ]..sort(),
  );

  final List<String> digests = <String>{
    for (final SrsMediaInventoryFile f in open) ?_digestOf(f.name),
  }.toList();
  final Map<String, SrsMediaKeeper> keeper = <String, SrsMediaKeeper>{};
  if (digests.isNotEmpty) {
    final _Mentions own = await _mentions(store, digests);
    for (final String d in own.history) {
      keeper[d] = SrsMediaKeeper.history;
    }
    for (final String d in own.queue) {
      keeper.putIfAbsent(d, () => SrsMediaKeeper.syncQueue);
    }
    if (own.opaque > 0) {
      out.unreadable.add(
        SrsMediaUnreadableSource(
          SrsMediaKeeper.history,
          libraryLabel,
          SrsMediaOpaqueOperations(own.opaque),
        ),
      );
    }
    for (final SrsMediaSource s in sources) {
      try {
        for (final String d in await s.mentioned(store, digests)) {
          keeper.putIfAbsent(d, () => s.keeper);
        }
      } on Exception catch (e) {
        // 不吞：来源读不了会让每个本来是候选的文件落进「不确定」，并在结果里点名。
        out.unreadable.add(SrsMediaUnreadableSource(s.keeper, s.label, e));
      }
    }
  }

  final int fresh = (now ?? DateTime.now())
      .subtract(kSrsMediaGcGrace)
      .millisecondsSinceEpoch;
  for (final SrsMediaInventoryFile f in open) {
    final String? digest = _digestOf(f.name);
    if (digest == null) {
      out.uncertain.add((f, SrsMediaDoubt.unrecognizedName));
    } else if (keeper[digest] case final SrsMediaKeeper k) {
      out.kept[k]!.add(f);
    } else if (f.modifiedMs > fresh) {
      out.uncertain.add((f, SrsMediaDoubt.recent));
    } else if (out.unreadable.isNotEmpty) {
      out.uncertain.add((f, SrsMediaDoubt.unreadableSource));
    } else {
      out.unreferenced.add(f);
    }
  }
  return out;
}
