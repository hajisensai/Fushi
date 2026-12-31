import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/stats/stat_facts.dart' show StatFactsService;

import 'package:fushi/src/media/video/video_playback_remote.dart'
    show videoPlaybackRemotes;

/// [uids] 里用户已经用过 / 补过内容的视频：标签、手动季集或分栏、关联、逐条播放设置、
/// 播放进度或观看记录，或者此刻正在播。
///
/// 撤销「新建条目」的唯一判据（单条 URL 导入、本机导入与 IPTV 列表导入共用）：在这里面的
/// 条目撤销时一律保留。合集成员关系不在内——各导入自己知道哪些成员行是它加的。
Future<Set<String>> videoBookUidsWithUserTraces(
  FushiDatabase db,
  Iterable<String> uids,
) async {
  final List<String> all = uids.toSet().toList(growable: false);
  final Set<String> used = <String>{
    ...(await db.getVideoCollectionSectionOverrides(all)).keys,
  };
  // 新建视频的触发器会补一行全零进度；只有实际进度或写入戳才算发生过播放 / 用户操作，
  // 同 uid 遗留的远端进度也要保留。
  for (final VideoProgress p in (await VideoProgressStore.of(
    db,
  ).readMany(all)).values) {
    if (p.positionMs != 0 ||
        p.positionAt != 0 ||
        p.playedAt != null ||
        p.durationMs != null ||
        p.completedAt != null ||
        p.completedStampAt != 0) {
      used.add(p.key.videoUid);
    }
  }
  for (int i = 0; i < all.length; i += 500) {
    final List<String> chunk = all.sublist(
      i,
      i + 500 > all.length ? all.length : i + 500,
    );
    used
      ..addAll(<String>[
        for (final TagAssignmentRow r
            in await (db.select(db.tagAssignments)..where(
                  (t) =>
                      t.mediaKind.equals(TagHostKind.video.dbValue) &
                      t.entryKey.isIn(chunk),
                ))
                .get())
          r.entryKey,
      ])
      ..addAll(<String>[
        for (final VideoEpisodeBindingOverrideRow r in await (db.select(
          db.videoEpisodeBindingOverrides,
        )..where((t) => t.bookUid.isIn(chunk))).get())
          r.bookUid,
      ])
      ..addAll(<String>[
        for (final VideoPlaybackSettingsRow r in await (db.select(
          db.videoPlaybackSettings,
        )..where((t) => t.videoUid.isIn(chunk))).get())
          r.videoUid,
      ]);
    for (final CollectionRelationRow r
        in await (db.select(db.collectionRelations)..where(
              (t) => t.bookUid.isIn(chunk) | t.targetBookUid.isIn(chunk),
            ))
            .get()) {
      used.addAll(<String>[?r.bookUid, ?r.targetBookUid]);
    }
  }
  if (videoPlaybackRemotes.current.value?.snapshot()?.bookUid
      case final String playing) {
    used.add(playing);
  }
  for (final String uid in all) {
    if (used.contains(uid)) continue;
    if (await StatFactsService.of(db).hasRecordedVideoWatch(uid)) used.add(uid);
  }
  return used.intersection(all.toSet());
}
