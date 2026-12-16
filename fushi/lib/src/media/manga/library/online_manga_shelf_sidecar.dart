import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/utils/misc/atomic_text_file.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';

/// 在线漫画书目录里的书架侧车文件名。
///
/// 书目录（`<下载根>/manga/<bookKey>`）里本来只有页图、章节 `manga.json` 与封面，
/// 而重建书架行需要的源身份（运行时 / 扩展包 / 源 ID / 作品 key）、标题、章节列表
/// 只活在 `epub_books.source_metadata` 里——行一删，`bookKey`（单向摘要）就再也
/// 还原不出它们。侧车就是这些字段的磁盘副本，「重新入库」只认它。**文件名冻结。**
const String kOnlineMangaShelfSidecarFileName = 'fushi_shelf.json';

/// 侧车格式版本（向后兼容：只增字段）。
const int kOnlineMangaShelfSidecarVersion = 1;

/// [bookDir] 下的侧车文件。
File onlineMangaShelfSidecarFile(String bookDir) =>
    File(p.join(bookDir, kOnlineMangaShelfSidecarFileName));

/// 侧车内容：重建一条在线漫画书架行所需的全部字段。
class OnlineMangaShelfSidecar {
  const OnlineMangaShelfSidecar({
    required this.bookKey,
    required this.uid,
    required this.title,
    required this.author,
    required this.coverPath,
    required this.sourceMetadata,
    required this.importedAt,
  });

  /// 从书架行取（非在线漫画行返回 null）。
  static OnlineMangaShelfSidecar? fromRow(EpubBookRow row) {
    final String? metadata = row.sourceMetadata;
    if (OnlineMangaLibraryEntry.tryParse(metadata) == null) return null;
    return OnlineMangaShelfSidecar(
      bookKey: row.bookKey,
      uid: row.uid,
      title: row.title,
      author: row.author,
      coverPath: row.coverPath,
      sourceMetadata: metadata!,
      importedAt: row.importedAt,
    );
  }

  /// 读侧车；文件缺失 / 畸形 / 描述符解析不出 → null（调用方当「无法重建」）。
  static Future<OnlineMangaShelfSidecar?> read(String bookDir) async {
    final File file = onlineMangaShelfSidecarFile(bookDir);
    try {
      final String? content = await readAtomicallyWrittenTextFileIfExists(file);
      if (content == null) return null;
      final Object? decoded = jsonDecode(content);
      if (decoded is! Map<String, Object?>) return null;
      final Object? bookKey = decoded['bookKey'];
      final Object? title = decoded['title'];
      final Object? metadata = decoded['sourceMetadata'];
      if (bookKey is! String || bookKey.isEmpty) return null;
      if (title is! String || metadata is! String) return null;
      if (OnlineMangaLibraryEntry.tryParse(metadata) == null) return null;
      final Object? uid = decoded['uid'];
      final Object? author = decoded['author'];
      final Object? cover = decoded['coverPath'];
      final Object? importedAt = decoded['importedAt'];
      return OnlineMangaShelfSidecar(
        bookKey: bookKey,
        uid: uid is String ? uid : '',
        title: title,
        author: author is String ? author : null,
        coverPath: cover is String ? cover : null,
        sourceMetadata: metadata,
        importedAt: importedAt is int
            ? importedAt
            : DateTime.now().millisecondsSinceEpoch,
      );
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  final String bookKey;

  /// 本机稳定 uid（卡片来源链接先按它找书）；空串 = 未知，重建时新生成。
  final String uid;
  final String title;
  final String? author;

  /// 书目录内的封面文件名（与 `epub_books.cover_path` 同形：相对名）。
  final String? coverPath;

  /// `OnlineMangaLibraryEntry.encode()` 原文。
  final String sourceMetadata;
  final int importedAt;

  /// 描述符（[read] 已校验过可解析）。
  OnlineMangaLibraryEntry get entry =>
      OnlineMangaLibraryEntry.tryParse(sourceMetadata)!;

  Map<String, Object?> toJson() => <String, Object?>{
    'version': kOnlineMangaShelfSidecarVersion,
    'bookKey': bookKey,
    'uid': uid,
    'title': title,
    'author': author,
    'coverPath': coverPath,
    'sourceMetadata': sourceMetadata,
    'importedAt': importedAt,
  };
}

/// 先拿写锁再读取当前行，连只写磁盘的刷新也要与其他数据库连接上的移出互斥。
/// WAL 的普通读事务允许另一连接删行，不能保护随后写出的侧车。
/// 后到的刷新若碰上已经移出的书，直接退出；移出时由外层事务覆盖到删行。
Future<void> writeOnlineMangaShelfSidecar(
  FushiDatabase database,
  String bookKey, {
  bool onlyIfMissing = false,
}) => database.writeLockedTransaction(
  () => _writeLatest(database, bookKey, onlyIfMissing: onlyIfMissing),
);

/// 写最终侧车与移出书架串行化。落盘失败时不删统计、书架行或已下载章节。
Future<int> removeOnlineMangaKeepingDownloads(
  FushiDatabase database,
  String bookKey,
  Future<int> Function() removeRow,
) => database.writeLockedTransaction(() async {
  await _writeLatest(database, bookKey, requireRecoverable: true);
  return removeRow();
});

Future<void> _writeLatest(
  FushiDatabase database,
  String bookKey, {
  bool onlyIfMissing = false,
  bool requireRecoverable = false,
}) async {
  final EpubBookRow? row = await database.getEpubBook(bookKey);
  if (row == null) {
    if (requireRecoverable) throw StateError('Manga already removed: $bookKey');
    return;
  }
  final OnlineMangaShelfSidecar? sidecar = OnlineMangaShelfSidecar.fromRow(row);
  final String directory = rootRegistry.localPathOrEmpty(row.extractDir);
  if (sidecar == null ||
      directory.isEmpty ||
      !await Directory(directory).exists()) {
    if (requireRecoverable) {
      throw FileSystemException(
        'Cannot preserve online manga before removal',
        directory,
      );
    }
    return;
  }
  final File target = onlineMangaShelfSidecarFile(directory);
  if (onlyIfMissing && await target.exists()) return;
  await writeTextFileAtomically(target, jsonEncode(sidecar.toJson()));
}
