/// music 域：全屏歌词动画的每首主题（声明在
/// `packages/fushi_cli/lib/src/ops/specs/music_lyrics_theme_ops.dart`）。
///
/// 外部 AI 完成「AI 歌词动画主题」用：提交的主题与应用内 AI 的回复同一结构、同一校验
/// （[sanitizeAiMusicVisualizerTheme]：颜色只认 hex、对比度、关键词必须在歌词里、枚举封闭），写进同一份
/// 每首存储（[LyricVisualizerAiThemeStore.change]），正在显示这首的歌词动画立即换上。
library;

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/fushi_music.dart' show LyricTimeline;

import 'package:fushi/src/ai/ai_music_visualizer_theme_assistant.dart';
import 'package:fushi/src/ai/ai_rejected_value.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_store.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_theme.dart';
import 'package:fushi/src/media/music/music_output_backend.dart'
    show MusicPlayItem;
import 'package:fushi/src/media/music/music_remote_tracks.dart'
    show MusicServerBindingLoader;
import 'package:fushi/src/media/privacy/music_track_privacy.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/music_ctl_privacy.dart';
import 'package:fushi/src/ops/op_context.dart';

List<FushiOp> buildMusicLyricsThemeOps(OpContext context) =>
    buildMusicLyricsThemeOpsFor(
      database: () => context.appModel.database,
      lyricsOf: (MusicLyricsTrackRef track) async =>
          (await context.music.musicLyrics.resolve(track))?.timeline,
      store: LyricVisualizerAiThemeStore.instance,
      gates: context.gates,
      playingTracks: () => ctlMusicPlayingTracks(context.music),
    );

/// 操作本体：依赖按参数注入（测试给真库与临时目录，不起 app）。
List<FushiOp> buildMusicLyricsThemeOpsFor({
  required FushiDatabase Function() database,
  required Future<LyricTimeline?> Function(MusicLyricsTrackRef track) lyricsOf,
  required LyricVisualizerAiThemeStore store,
  required OpGates gates,
  Iterable<MusicPlayItem> Function()? playingTracks,
  bool? remoteAvailable,
  MusicServerBindingLoader? servers,
}) {
  final OpGate music = gates.module(ModuleId.music, kMusicModuleOffMessage);
  final OpGate ai = gates.module(ModuleId.ai, 'AI 模块已在设置里关闭，歌词动画不会套用每首主题');

  Future<_ThemeTrack> open(OpArgs args) async {
    final FushiDatabase db = database();
    final CtlMusicPlayableTrack resolved = await requireCtlMusicPlayableTrack(
      db,
      args,
      playingTracks: playingTracks,
      remoteAvailable: remoteAvailable,
      servers: servers,
    );
    final MusicLyricsTrackRef ref = resolved.lyricsRef;
    final LyricTimeline? timeline;
    try {
      timeline = await lyricsOf(ref);
    } on Exception catch (e) {
      // 没查成不等于没有歌词：当成纯音乐会让关键词改按歌名核对。
      throw CtlFailure.rejected('这首的歌词没有查成，稍后再试：$e');
    }
    final String lyrics = aiVisualizerLyricsSnippet(timeline);
    return _ThemeTrack(
      ref: ref,
      lyrics: lyrics,
      mayStore: (await MusicTrackPrivacy.load(
        db,
        trackUid: ref.trackUid,
        path: ref.path,
        albumUid: resolved.albumUid,
      )).mayLeaveTrace,
    );
  }

  return <FushiOp>[
    MusicLyricsThemeOps.read.bind(
      availability: music,
      handler: (OpArgs args) async {
        final _ThemeTrack track = await open(args);
        final LyricVisualizerAiThemeRecord record = await store.load(
          track.ref.trackUid,
        );
        return <String, Object?>{
          'uid': track.ref.trackUid,
          'title': track.ref.title,
          'artist': ?track.ref.artist,
          'instrumental': track.lyrics.isEmpty,
          'lyrics': track.lyrics,
          'theme': record.current?.toJson(),
          'revision': record.revision,
          'options': <String, Object?>{
            'animationIntensity': <String>[
              for (final LyricVisualizerIntensity v
                  in LyricVisualizerIntensity.values)
                v.prefValue,
            ],
            'fontStyle': <String>[
              for (final AiVisualizerFontStyle v
                  in AiVisualizerFontStyle.values)
                v.wire,
            ],
            'lyricsIcons': <String>[
              for (final LyricVisualizerThemeIcon v
                  in LyricVisualizerThemeIcon.values)
                v.wire,
            ],
          },
          'limits': const <String, Object?>{
            'primaryContrast': kAiVisualizerMinTextContrast,
            'secondaryContrast': kAiVisualizerMinSecondaryContrast,
            'accentContrast': kAiVisualizerMinAccentContrast,
            'lightBackgroundMinLuminance':
                kAiVisualizerLightMinBackgroundLuminance,
            'darkBackgroundMaxLuminance':
                kAiVisualizerDarkMaxBackgroundLuminance,
            'maxWordColors': kAiVisualizerMaxWordColors,
            'maxLyricsIcons': LyricVisualizerThemeIcon.maxPerTheme,
          },
        };
      },
    ),
    MusicLyricsThemeOps.write.bind(
      availability: () {
        final OpAvailability first = music();
        return first.isAvailable ? ai() : first;
      },
      availabilityFor: gates.writesUnless(isDryRunCall),
      handler: (OpArgs args) async {
        final Map<String, Object?>? raw = args.object(
          MusicLyricsThemeOps.theme,
        );
        final bool clear = args.boolean(MusicLyricsThemeOps.clear) ?? false;
        if ((raw == null) != clear) {
          throw CtlFailure.badRequest(
            '${MusicLyricsThemeOps.theme.name} 与 '
            '${MusicLyricsThemeOps.clear.name}=true 给一个',
          );
        }
        final _ThemeTrack track = await open(args);
        final String uid = track.ref.trackUid;
        final List<AiRejectedValue> rejected = <AiRejectedValue>[];
        final AiMusicVisualizerTheme? theme = raw == null
            ? null
            : sanitizeAiMusicVisualizerTheme(
                raw,
                source: aiVisualizerWordSource(
                  title: track.ref.title,
                  lyricsSnippet: track.lyrics,
                ),
                rejected: rejected,
              );
        final List<Object?> rejectedJson = <Object?>[
          for (final AiRejectedValue r in rejected) r.toJson(),
        ];
        if (raw != null && theme == null) {
          throw const CtlFailure.badRequest(
            '主题里没有一个能用的颜色：light / dark 的颜色要写成 #rrggbb',
          );
        }
        final String revision = args.requiredText(MusicLyricsThemeOps.revision);
        // 真写入时在存储的读改写队列里跑：对的是要被换掉的那一份。
        LyricVisualizerAiThemeRecord next(LyricVisualizerAiThemeRecord now) {
          if (now.revision != revision) {
            throw CtlFailure.conflict(
              '这首的主题在读取之后又生成 / 改回过，没有写；'
              '重新读取（${MusicLyricsThemeOps.read.id}）再改',
            );
          }
          final LyricVisualizerAiThemeRecord changed = now.replacedWith(
            theme,
            nowMs: DateTime.now().millisecondsSinceEpoch,
          );
          // 与现在的一样就不写：写了会把上一版顶掉，界面里的撤销就没用了。
          return changed.sameCurrent(now) ? now : changed;
        }

        final bool dryRun = args.boolean(MusicLyricsThemeOps.dryRun) ?? false;
        final bool changed;
        String? written;
        if (dryRun) {
          final LyricVisualizerAiThemeRecord now = await store.load(uid);
          changed = !identical(next(now), now);
        } else {
          if (!track.mayStore) {
            throw const CtlFailure.rejected('这首是临时授权播放的曲目，不能在本机留下主题');
          }
          final ({
            LyricVisualizerAiThemeRecord before,
            LyricVisualizerAiThemeRecord after,
          })
          done = await store.change(uid, next);
          changed = !identical(done.before, done.after);
          written = done.after.revision;
          if (changed) {
            args.undoReceipt?.data.addAll(<String, Object?>{
              'before': done.before.toJson(),
              'after': done.after.toJson(),
            });
          }
        }
        return <String, Object?>{
          'uid': uid,
          'theme': theme?.toJson(),
          'changed': changed,
          'rejected': rejectedJson,
          'revision': ?written,
          if (dryRun) 'dryRun': true,
        };
      },
      undo: opCustomUndo(
        payloadOf:
            (CtlCall call, Map<String, Object?> before, Object? result) =>
                <String, Object?>{
                  'uid': call.params[MusicLyricsThemeOps.trackUid.name],
                  ...?call.undoReceipt?.data,
                },
        ownedFields: const <String>{'theme'},
        affectedFields: opUndoFieldsWhen(
          (Map<String, Object?> p) => p['after'] != null,
          const <String>{'theme'},
        ),
        restore: ConditionalRestore(
          (Map<String, Object?> payload, Set<String> fields) =>
              _restore(store, payload, fields),
        ),
        describe: (Map<String, Object?> p) => '改了曲目 ${p['uid']} 的歌词动画主题',
      ),
    ),
  ];
}

class _ThemeTrack {
  const _ThemeTrack({
    required this.ref,
    required this.lyrics,
    required this.mayStore,
  });

  final MusicLyricsTrackRef ref;

  /// 主歌词（截到交给模型的上限）；空 = 纯音乐，关键词按歌名核对。
  final String lyrics;
  final bool mayStore;
}

/// 整条记录（含上一版）仍是这次写下的样子才放回：之后用户又生成 / 改回过，两版里都可能有他要的。
Future<OpUndoOutcome> _restore(
  LyricVisualizerAiThemeStore store,
  Map<String, Object?> payload,
  Set<String> fields,
) async {
  final Object? uid = payload['uid'];
  final Object? before = payload['before'], after = payload['after'];
  if (uid is! String || before is! Map || after is! Map) {
    return const OpUndoOutcome.failed('撤销载荷不完整');
  }
  if (!fields.contains('theme')) return const OpUndoOutcome.superseded();
  final LyricVisualizerAiThemeRecord written =
      LyricVisualizerAiThemeRecord.fromJson(after);
  bool ours = false;
  await store.change(uid, (LyricVisualizerAiThemeRecord now) {
    ours = now.sameThemes(written);
    return ours ? LyricVisualizerAiThemeRecord.fromJson(before) : now;
  });
  return ours
      ? const OpUndoOutcome.done()
      : const OpUndoOutcome.superseded('这首的主题之后又改过，没有放回');
}
