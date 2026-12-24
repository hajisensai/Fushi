/// 「一个宿主在哪些合集里」的反查：上锁 / 私密 / NSFW 三个「因所在合集而…」的说明共用。
library;

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';

/// [kind] / [entryKey] 宿主所在的、身份键（[collectionTagEntryKey]）在 [among] 里的合集，
/// 按名字排序。合集本身与音乐专辑（不进合集）恒空。EPUB 成员键 v83 起是 uid、旧行仍是
/// bookKey，两种都认。
Future<List<MediaCollectionRow>> collectionsContaining(
  FushiDatabase db,
  TagHostKind kind,
  String entryKey, {
  required Set<String> among,
}) async {
  if (among.isEmpty) return const <MediaCollectionRow>[];
  final String? mediaType = switch (kind) {
    TagHostKind.epub => MediaKind.epub.dbValue,
    TagHostKind.srt => MediaKind.srt.dbValue,
    TagHostKind.video => MediaKind.video.dbValue,
    TagHostKind.game => MediaKind.game.dbValue,
    TagHostKind.collection || TagHostKind.musicAlbum => null,
  };
  if (mediaType == null) return const <MediaCollectionRow>[];
  final String? uid = kind == TagHostKind.epub
      ? await db.resolveEpubBookUid(entryKey)
      : null;
  final Set<String> memberKeys = <String>{entryKey, ?uid};
  final Set<int> collectionIds = <int>{
    for (final MediaCollectionItemRow item
        in await (db.select(db.mediaCollectionItems)..where(
              (t) =>
                  t.mediaType.equals(mediaType) & t.entryKey.isIn(memberKeys),
            ))
            .get())
      if (among.contains(collectionTagEntryKey(item.collectionId)))
        item.collectionId,
  };
  if (collectionIds.isEmpty) return const <MediaCollectionRow>[];
  final List<MediaCollectionRow> rows = await (db.select(
    db.mediaCollections,
  )..where((t) => t.id.isIn(collectionIds))).get();
  return rows..sort(
    (MediaCollectionRow a, MediaCollectionRow b) => a.name.compareTo(b.name),
  );
}
