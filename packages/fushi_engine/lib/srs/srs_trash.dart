/// 「已删除笔记」：删除了、内容还在的笔记的清单、恢复与彻底清除。
///
/// 删除只写一个寄存器（[SrsFieldKeys.deleted]），正文、修改记录、复习记录都还在操作日志里（srs_purge.dart 库注释），所以
/// 恢复没有时限；只有它们独占的媒体文件在删除满 [kSrsMediaRetention] 后由维护回收。彻底清除是全设备生效的 `Purge`
/// 操作（同步格式里早就有），清掉的笔记不再出现在清单里，也恢复不了。
///
/// 恢复与清除都先按清单认一遍（[SrsCollection.trash] 的 `ids`）：页面打开之后别的设备恢复了、或已经清除了的不动——
/// 前者不能被旧的选择清掉，后者写恢复只会冒出一条空笔记。
library;

import 'dart:io';

import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi_engine/srs/srs_browse_ops.dart' show SrsBatchOutcome;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_sync.dart' show kSrsMediaRetention;
import 'package:fushi_engine/srs/srs_purge.dart';

/// 清单里的一条。
class SrsTrashEntry {
  const SrsTrashEntry({
    required this.noteId,
    required this.noteTypeId,
    required this.deckId,
    required this.deletedAt,
    required this.label,
    required this.hasMedia,
    required this.pendingDecision,
  });

  final String noteId;
  final String noteTypeId;

  /// 恢复后卡片所在的牌组（第一张卡的；没有卡时是笔记自己记的）；都没有 = null。
  final String? deckId;
  final int deletedAt;

  /// 排序字段；为空时是第一个非空字段，全空时为空串。
  final String label;

  /// 引用了图片 / 音频。
  final bool hasMedia;

  /// 删除时别的设备也在改它（冲突中心同样列着）；恢复或清除都算作出了决定。
  final bool pendingDecision;

  /// 它独占的媒体留到这一刻；之后恢复，文字回来、媒体可能已经没有了。
  int get mediaKeptUntil => deletedAt + kSrsMediaRetention.inMilliseconds;
}

/// [SrsCollection.trash] 的一段：[total] 是总数（给了 `ids` 时是其中还能恢复的条数）。
typedef SrsTrashPage = ({List<SrsTrashEntry> entries, int total});

/// 清除的结果：[keptLibraries] = 安全重建之后还留着原文的旧库份数。
typedef SrsTrashPurge = ({int notes, int keptLibraries});

/// 全部可恢复笔记的 ID（「清空」用：确认时看到多少就清多少，之后新删的不算）。
Future<List<String>> srsTrashIds(SrsCollection store) async {
  final List<String> out = <String>[];
  while (true) {
    final SrsTrashPage page = await store.trash(
      limit: kSrsNoteViewsMax,
      offset: out.length,
    );
    out.addAll(page.entries.map((SrsTrashEntry e) => e.noteId));
    if (page.entries.isEmpty || out.length >= page.total) return out;
  }
}

/// 恢复 [noteIds]：清掉删除，卡片与复习记录随笔记回来。返回改了几条与撤销（撤销 = 按原来的删除时刻重新删除）。
Future<SrsBatchOutcome> srsRestoreTrash(
  SrsCollection store,
  Iterable<String> noteIds,
) async =>
    SrsBatchOutcome.ofUndo(await srsRestoreTrashUndoable(store, noteIds));

/// [srsRestoreTrash]，交回撤销凭据（操作目录的撤销用）。
Future<SrsEditUndo> srsRestoreTrashUndoable(
  SrsCollection store,
  Iterable<String> noteIds,
) => store.runExclusive(() async {
  final List<SrsFieldChange> changes = <SrsFieldChange>[
    for (final String id in await _stillInTrash(store, noteIds))
      SrsFieldChange(SrsEntityKind.note, id, SrsFieldKeys.deleted, null),
  ];
  return changes.isEmpty
      ? SrsEditUndo.empty
      : store.editFieldsUndoable(changes);
});

/// 彻底清除 [noteIds]（用户已确认，不能撤销，同步到全部设备），独占的媒体随后回收：给了 [mediaRoot] 就当场收，没给的
/// 记成候选、由这份库下次维护时收（没有媒体目录的宿主）。
///
/// 只收本机的库：清除不能恢复，远程复习的客户端只有经主机主人逐台授权后才能请主机代做（`SrsRemoteStoreService.purge`）。
Future<SrsTrashPurge> srsPurgeTrash(
  SrsDbStore store,
  Iterable<String> noteIds, {
  required SrsPurgeKept kept,
  Directory? mediaRoot,
}) async {
  final SrsPurgeReport r = await srsPurgeNotesNow(
    store,
    noteIds.toSet().toList(),
    mediaRoot: mediaRoot,
    deferMedia: mediaRoot == null,
    only: (List<String> chunk) => _stillInTrash(store, chunk),
    kept: kept,
  );
  return (notes: r.notes, keptLibraries: r.keptLibraries);
}

Future<List<String>> _stillInTrash(
  SrsCollection store,
  Iterable<String> noteIds,
) async {
  final List<String> out = <String>[];
  for (final SrsNoteIdChunk c in SrsNoteIdChunk.split(noteIds)) {
    out.addAll(
      (await store.trash(
        ids: c.ids,
      )).entries.map((SrsTrashEntry e) => e.noteId),
    );
  }
  return out;
}
