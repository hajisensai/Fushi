/// music 域：给一首歌在线搜歌词、选用其中一份（声明在
/// `packages/fushi_cli/lib/src/ops/specs/music_lyrics_ops.dart`，BUG-5123 第三批）。
///
/// 与歌词页「搜索在线歌词」同一个服务的 [MusicLyricsService.searchOnline] /
/// [MusicLyricsService.choose]。候选不落库、也不记在进程里：选用时按同一组关键词再搜一遍，用
/// [MusicLyricsCandidate.id]（来源 + 原文摘要）认出那一份——认得出就一定是当时列出来的内容，来源
/// 那边已经变了就 404，不会悄悄换成别的。也因此只会拿插件自己这次返回的 `ref` 去取词，调用方给不了
/// 任意 `ref`。
///
/// 选用可撤销：放回原先的手动指定（没有就删掉，回到自动选来源）；之后又换过来源 / 调过偏移就不动。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/fushi_music.dart';

import 'package:fushi/src/media/music/lyrics/lyrics_candidate_scoring.dart'
    show LyricsScript;
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugins.dart'
    show MusicPluginException;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/music_ctl_privacy.dart';
import 'package:fushi/src/ops/op_context.dart';

/// 候选预览带几行正文。
const int _kPreviewLines = 4;

List<FushiOp> buildMusicLyricsOps(OpContext context) => buildMusicLyricsOpsFor(
  database: () => context.appModel.database,
  service: () => context.appModel.musicHost.musicLyrics,
  gates: context.gates,
);

/// 操作本体：依赖按回调注入（测试给真库 + 假来源）。
List<FushiOp> buildMusicLyricsOpsFor({
  required FushiDatabase Function() database,
  required MusicLyricsService Function() service,
  required OpGates gates,
}) {
  final OpGate music = gates.module(ModuleId.music, kMusicModuleOffMessage);

  Future<(MusicLyricsTrackRef, List<MusicLyricsCandidate>)> search(
    OpArgs args,
    OpParam title,
    OpParam artist,
  ) async {
    final FushiDatabase db = database();
    final MusicLyricsTrackRef track = await ctlMusicLyricsTrackRef(
      db,
      await requireCtlMusicTrack(db, args),
    );
    final List<MusicLyricsCandidate> found;
    try {
      found = await service().searchOnline(
        track,
        title: args.text(title),
        artist: args.rawText(artist),
      );
    } on MusicPluginException catch (e) {
      throw _upstream(e);
    } on IOException catch (e) {
      throw _upstream(e);
    } on TimeoutException catch (e) {
      throw _upstream(e);
    } on FormatException catch (e) {
      throw _upstream(e);
    } on LyricsParseException catch (e) {
      throw _upstream(e);
    }
    // 两个来源给出同一份内容时标识不同（带来源）；同一来源里内容一样的只留一条。
    final Set<String> seen = <String>{};
    return (
      track,
      <MusicLyricsCandidate>[
        for (final MusicLyricsCandidate c in found)
          if (seen.add(c.id)) c,
      ],
    );
  }

  return <FushiOp>[
    MusicLyricsOps.search.bind(
      handler: (OpArgs args) async {
        final (MusicLyricsTrackRef track, List<MusicLyricsCandidate> found) =
            await search(args, MusicLyricsOps.title, MusicLyricsOps.artist);
        return <String, Object?>{
          'uid': track.trackUid,
          'title': args.text(MusicLyricsOps.title) ?? track.title,
          'candidates': <Object?>[
            for (final MusicLyricsCandidate c in found) _candidateJson(c),
          ],
        };
      },
      availability: music,
    ),
    MusicLyricsOps.apply.bind(
      handler: (OpArgs args) async {
        final String id = args.requiredText(MusicLyricsOps.candidate);
        final (MusicLyricsTrackRef track, List<MusicLyricsCandidate> found) =
            await search(args, MusicLyricsOps.title, MusicLyricsOps.artist);
        final MusicLyricsCandidate? picked = found
            .where((MusicLyricsCandidate c) => c.id == id)
            .firstOrNull;
        if (picked == null) {
          throw CtlFailure.notFound(
            '这次搜索里没有候选 $id：title / artist 要与 lyrics-search 时一样；来源的内容变了就'
            '重新搜',
          );
        }
        final MusicLyricsService lyrics = service();
        final MusicLyricRow after = await database().transaction(() async {
          final MusicLyricRow? before = await lyrics.userChoice(track.trackUid);
          await lyrics.choose(track.trackUid, picked);
          final MusicLyricRow after = (await lyrics.userChoice(
            track.trackUid,
          ))!;
          args.undoReceipt?.data.addAll(<String, Object?>{
            'uid': track.trackUid,
            'label': picked.label,
            'before': before == null
                ? null
                : <String, Object?>{
                    'format': before.format,
                    'raw': base64Encode(before.raw),
                    'offsetMs': before.offsetMs,
                    'quality': before.timingQuality,
                  },
            'after': _stamp(after),
          });
          return after;
        });
        lyrics.notifyChangedOutsideUi(track.trackUid);
        return <String, Object?>{
          'uid': track.trackUid,
          'applied': _candidateJson(picked),
          'offsetMs': after.offsetMs,
        };
      },
      availability: music,
      availabilityFor: gates.writes,
      undo: opCustomUndo(
        ownedFields: const <String>{'choice'},
        payloadOf: (CtlCall call, Map<String, Object?> _, Object? _) =>
            <String, Object?>{...call.undoReceipt!.data},
        describe: (Map<String, Object?> p) => 'lyrics ${p['label']}',
        restore: ConditionalRestore(
          (Map<String, Object?> payload, Set<String> fields) =>
              _restore(service(), payload, fields),
        ),
      ),
    ),
  ];
}

CtlFailure _upstream(Object e) =>
    CtlFailure(502, 'upstream_failed', '在线歌词来源查询失败：$e');

/// 控制通道的曲目 → 歌词服务要的曲目信息（与界面同一口径：没有曲目艺人时用专辑艺人）。
Future<MusicLyricsTrackRef> ctlMusicLyricsTrackRef(
  FushiDatabase db,
  MusicTrackRow track,
) async {
  final MusicAlbumRow? album = track.albumUid == null
      ? null
      : await db.getMusicAlbum(track.albumUid!);
  return MusicLyricsTrackRef(
    trackUid: track.trackUid,
    path: rootRegistry.localPathOrEmpty(track.path),
    title: track.title,
    artist: track.artistCredit ?? album?.albumArtistCredit,
    album: album?.title,
    durationMs: track.durationMs,
    cueStartMs: track.cueStartMs,
  );
}

Map<String, Object?> _candidateJson(MusicLyricsCandidate c) {
  final LyricsScript? script = c.script;
  return <String, Object?>{
    'id': c.id,
    'source': c.source,
    'label': c.label,
    'format': c.format,
    'timing': c.timeline.timingQuality.dbName,
    if (script != null) 'script': script.name,
    'lines': c.timeline.lines.length,
    'preview': <String>[
      for (final LyricLine l
          in c.timeline.lines
              .where((LyricLine l) => l.text.trim().isNotEmpty)
              .take(_kPreviewLines))
        l.text,
    ],
  };
}

/// 写下的那一行的样子：内容摘要 + 偏移。
Map<String, Object?> _stamp(MusicLyricRow row) => <String, Object?>{
  'digest': musicLyricsDigest(row.format, row.raw),
  'offsetMs': row.offsetMs,
};

Future<OpUndoOutcome> _restore(
  MusicLyricsService service,
  Map<String, Object?> payload,
  Set<String> fields,
) async {
  final Object? uid = payload['uid'];
  final Object? before = payload['before'], after = payload['after'];
  if (uid is! String || after is! Map || !fields.contains('choice')) {
    return const OpUndoOutcome.failed('撤销载荷不完整');
  }
  final ({String format, Uint8List raw, int offsetMs, String quality})? old;
  switch (before) {
    case null:
      old = null;
    case {
      'format': final String format,
      'raw': final String raw,
      'offsetMs': final int offsetMs,
      'quality': final String quality,
    }:
      old = (
        format: format,
        raw: base64Decode(raw),
        offsetMs: offsetMs,
        quality: quality,
      );
    default:
      return const OpUndoOutcome.failed('撤销载荷不完整');
  }
  final bool restored = await service.restoreUserChoice(
    uid,
    before: old,
    unchanged: (MusicLyricRow row) {
      final Map<String, Object?> now = _stamp(row);
      return now['digest'] == after['digest'] &&
          now['offsetMs'] == after['offsetMs'];
    },
  );
  if (!restored) {
    return const OpUndoOutcome.superseded('这首的歌词之后又换过来源或调过偏移，没有放回');
  }
  service.notifyChangedOutsideUi(uid);
  return const OpUndoOutcome.done();
}
