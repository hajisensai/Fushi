/// 来源成员表 `source_entries.rel_path` 的公共口径：v183 `e3/backfill` 回填与运行期扫描
/// （engine `SourceEntryStore`）必须算出同一个 `rel_path`，否则迁移后第一次扫描就把存量
/// 成员当成新文件。两边都只用这里。
library;

import 'package:path/path.dart' as p;

import '../storage/stored_path.dart';
import 'source_library_kind.dart';

/// 来源整根是一卷时的 `rel_path`（沿用 v182 `bookSourceRelPath` 的 `.`）。落库串冻结。
const String kSourceEntryRootRel = '.';

/// `source_entries.entry_role`：用户从库里移除了这个文件的条目，扫描不再自动加回来
/// （反馈 XuYRmdvJOi，见 `database_source_dismissals.part.dart`）。落库串冻结。
const String kSourceEntryDismissedRole = 'dismissed';

/// `source_entries.entry_role`：这个文件就是库里的某个条目（`media_uid`），但来源对那一条没有
/// 认领权——扫描按重名跳过它（手动导入的、同来源的另一份、别的来源的那本），或用户从来源
/// 文件夹里手动导入了它。只是一条事实：不参与对账、重建、计数，用户删掉那一条时据此知道
/// 这个文件也算被移除（`database_source_dismissals.part.dart`）。落库串冻结。
const String kSourceEntryDuplicateRole = 'duplicate';

/// 条目落在 `epub_books` 的来源种类（书、漫画、有声书）的 `media_type`。
final Set<String> kBookRowSourceMediaTypes = Set<String>.unmodifiable(<String>{
  SourceLibraryKind.book.dbValue,
  SourceLibraryKind.manga.dbValue,
  SourceLibraryKind.audiobook.dbValue,
});

/// `fushi-src://<id>/<rel>` 形态的 [stored] 在来源 [sourceId] 下的 `rel_path`（rel 为空即
/// 整根，取 [kSourceEntryRootRel]）；不是这个形态、解不出来或不属于 [sourceId] 时 null。
String? sourceEntryRelOfSourceUri(String stored, int sourceId) {
  if (!stored.startsWith(StoredPath.sourcePrefix)) return null;
  final StoredPath parsed;
  try {
    parsed = StoredPath.parse(stored);
  } on FormatException {
    return null;
  }
  if (parsed is! SourcePath || parsed.sourceId != sourceId) return null;
  return parsed.rel.isEmpty ? kSourceEntryRootRel : parsed.rel;
}

/// [path] 相对来源根 [rootPath] 的 `rel_path`（`/` 分隔；等于根本身时为 `.`）；不在根下
/// 时 null。本地来源按宿主路径语义，远端来源（正斜杠路径 / `https://` href）按 [p.url]。
/// `fushi-src://<sourceId>/<rel>` 形态的值直接取 rel（只认 [sourceId] 本来源）。
String? sourceEntryRelPath({
  required int sourceId,
  required String rootPath,
  required String path,
  required bool isLocal,
}) {
  if (path.startsWith(StoredPath.sourcePrefix)) {
    return sourceEntryRelOfSourceUri(path, sourceId);
  }
  final p.Context context = isLocal ? p.context : p.url;
  final String root = context.normalize(rootPath);
  final String target = context.normalize(path);
  if (context.equals(root, target)) return kSourceEntryRootRel;
  if (!context.isWithin(root, target)) return null;
  return context.relative(target, from: root).replaceAll(r'\', '/');
}
