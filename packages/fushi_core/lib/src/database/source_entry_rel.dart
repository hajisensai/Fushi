/// 来源成员表 `source_entries.rel_path` 的公共口径：v183 `e3/backfill` 回填与运行期扫描
/// （engine `SourceEntryStore`）必须算出同一个 `rel_path`，否则迁移后第一次扫描就把存量
/// 成员当成新文件。两边都只用这里。
library;

import '../storage/stored_path.dart';

/// 来源整根是一卷时的 `rel_path`（沿用 v182 `bookSourceRelPath` 的 `.`）。落库串冻结。
const String kSourceEntryRootRel = '.';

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
