/// v187 段 5（BUG-5955 同类的存量修复）：删有声书时被漏下的配对 `srt_books` 行。
///
/// 旧版「删除有声书」只删 `audiobooks` 半边（行、cue、持久目录），EPUB 有声书的配对行
/// （`srtbook_epub_*`）留了下来。书架按「有没有这本书的字幕书行」顶替书卡，于是原书卡再也
/// 回不来，只剩一张「音频文件丢失」的有声书卡，卡上的「删除」删的是整本书。现在删除一律
/// 按 I1 身份删全部行（[FushiDatabase.deleteAudiobookIdentityRows]），这里只收存量。
///
/// 一个身份要**同时**满足才收（判据刻意窄，宁可漏收不误删）：
/// 1. 是正文书绑定（`bk:<bookKey>`），身份名下没有 `audiobooks` 行；
/// 2. 名下每一行 `srt_books` 都是配对行（[isPairedSrtBookRow]）——独立字幕书永不命中；
/// 3. 每一行都登记过音频，且每一条登记（`audio_paths_json` 的元素与 `audio_root`）都是有声书
///    受管区域（[kAudiobookPersistArea]）里这个身份的**派生持久目录**
///    （`audiobooks/<audiobookPersistDirName(键)>`，键 = 正文 bookKey 或该行 uid）下的路径；
/// 4. 这些路径在本机都已不存在。
///
/// 「只剩配对行、没有 `audiobooks` 行」本身是合法状态（脏行愈合后会话从配对行起播），它的
/// 音频要么在别处（引用导入的用户文件）、要么就在那个仍在的目录里——3、4 两条把它排除。
/// 引用导入的有声书被旧版删掉后，配对行指着仍在的用户文件，与愈合状态分不开，不收。
///
/// 判不了就不收：宿主没登记有声书区域（备份包内库、没有受管区域表的开库）、路径落在宿主
/// 没有的根上、登记读不出，都按「不是孤儿」跳过。可重跑：收完再跑什么都不删。
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../storage/managed_area.dart';
import '../../../storage/stored_path.dart';
import '../../database.dart';
import '../../database_host_context.dart';
import '../v183/i1_audiobook_identity_sql.dart';
import '../v183/managed_file_triggers.dart';

/// 收掉 [db] 里删有声书漏下的配对行（判据见库文档），返回删掉的身份数。
///
/// 探盘在事务外；每个身份在自己的事务里重读一遍再删：期间若这本书又挂上了有声书（建了
/// `audiobooks` 行 / 改了配对行），就不再是孤儿。
Future<int> removeOrphanedPairedSrtRows(
  FushiDatabase db,
  StorageRootTable roots,
) async {
  final ManagedArea? area = roots.managedAreas.byId[kAudiobookPersistArea];
  if (area == null) return 0;
  final Map<String, List<SrtBookRow>> byIdentity = <String, List<SrtBookRow>>{};
  for (final SrtBookRow row in await db.select(db.srtBooks).get()) {
    if (bookKeyOfAudiobookId(row.audiobookId) == null) continue;
    (byIdentity[row.audiobookId] ??= <SrtBookRow>[]).add(row);
  }
  int removed = 0;
  for (final MapEntry<String, List<SrtBookRow>> e in byIdentity.entries) {
    final String audiobookId = e.key;
    final String bookKey = bookKeyOfAudiobookId(audiobookId)!;
    if (await _hasAudiobookRow(db, audiobookId)) continue;
    if (!await _allOrphaned(e.value, bookKey, roots, area)) continue;
    final bool deleted = await db.transaction(() async {
      if (await _hasAudiobookRow(db, audiobookId)) return false;
      final List<SrtBookRow> current = await (db.select(
        db.srtBooks,
      )..where((t) => t.audiobookId.equals(audiobookId))).get();
      if (!_sameRows(current, e.value)) return false;
      return await db.deleteAudiobookIdentityRows(audiobookId) > 0;
    });
    if (deleted) removed++;
  }
  return removed;
}

Future<bool> _hasAudiobookRow(FushiDatabase db, String audiobookId) async =>
    await (db.select(
      db.audiobooks,
    )..where((t) => t.audiobookId.equals(audiobookId))).getSingleOrNull() !=
    null;

/// 重读的行与探盘时一致（同一组 uid、登记没变）。
bool _sameRows(List<SrtBookRow> now, List<SrtBookRow> probed) {
  if (now.length != probed.length) return false;
  final Map<String, SrtBookRow> byUid = <String, SrtBookRow>{
    for (final SrtBookRow r in probed) r.uid: r,
  };
  for (final SrtBookRow r in now) {
    final SrtBookRow? before = byUid[r.uid];
    if (before == null) return false;
    if (_registered(r).map(_encode).join('\n') !=
        _registered(before).map(_encode).join('\n')) {
      return false;
    }
  }
  return true;
}

String _encode(StoredPathElement? e) => switch (e) {
  final StoredPath path => path.encode(),
  _ => '${e?.jsonValue}',
};

/// 一行登记的全部音频（`audio_root` + `audio_paths_json`）；登记列整列读不出时含一个 null。
List<StoredPathElement?> _registered(SrtBookRow row) => <StoredPathElement?>[
  ?row.audioRoot,
  ...?row.audioPathsJson,
];

Future<bool> _allOrphaned(
  List<SrtBookRow> rows,
  String bookKey,
  StorageRootTable roots,
  ManagedArea area,
) async {
  for (final SrtBookRow row in rows) {
    if (!isPairedSrtBookRow(uid: row.uid, bookKey: row.bookKey)) return false;
    final List<StoredPathElement?> registered = _registered(row);
    if (registered.isEmpty) return false;
    final Set<String> derivedDirs = <String>{
      '${area.relativePath}/${audiobookPersistDirName(bookKey)}',
      '${area.relativePath}/${audiobookPersistDirName(row.uid)}',
    };
    for (final StoredPathElement? element in registered) {
      final String? local = _deadPathInDerivedDir(
        element?.readable,
        derivedDirs,
        roots,
        area,
      );
      if (local == null) return false;
      if (await FileSystemEntity.type(local, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return false;
      }
    }
  }
  return true;
}

/// [path] 是某个 [derivedDirs] 本身（`audio_root` 指的就是目录）或在它之下时，返回它在
/// 本机的绝对路径；不在、不在有声书区域、或根在本宿主上没有时 null。
String? _deadPathInDerivedDir(
  StoredPath? path,
  Set<String> derivedDirs,
  StorageRootTable roots,
  ManagedArea area,
) {
  if (path is! RootedPath) return null;
  if (roots.managedAreas.areaOf(path.root, path.rel)?.id != area.id) {
    return null;
  }
  final bool inside = derivedDirs.any(
    (String dir) => path.rel == dir || path.rel.startsWith('$dir/'),
  );
  if (!inside) return null;
  final String? rootPath = roots.pathOf(path.root);
  if (rootPath == null) return null;
  return p.joinAll(<String>[rootPath, ...path.rel.split('/')]);
}
