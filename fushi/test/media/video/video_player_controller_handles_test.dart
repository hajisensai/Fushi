// 视频控制器的句柄 / 订阅生命周期与 libmpv 读取（路线图 #3722 c32）。
//
// 宿主无 libmpv：用假 [PlatformPlayer] 撑起真 [Player]，钉住控制器侧契约——
//  - 句柄释放（数据根迁移 / 删视频 / 文件名整理）后新 Player 的 `video-params` 仍能收到；
//  - 重新选同一条图形轨不撤销在途的整轨抽取；
//  - 续播恢复音轨等到目标轨出现为止，换片 / 卸载 / 用户自己选轨即放弃；
//  - 章节表一次读完 `chapter-list`，不再逐条往返；
//  - 回前台重建解码链 seek 到现读的 `time-pos`，不用陈旧的事件缓存。
import 'dart:async';
import 'dart:ui' show Rect, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/session/video_episode_session.dart';
import 'package:fushi/src/media/video/subtitle_track_pick.dart';
import 'package:fushi/src/media/video/video_graphic_subtitle_regions.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_engine/media/video/video_subtitle_source.dart';
import 'package:media_kit/media_kit.dart';

import '../../helpers/subtitle_track_picks.dart';

/// 只用 [PlatformPlayer] 自带的 state / 流；libmpv 补丁方法（`setProperty` /
/// `getPropertyAsync`）控制器经 `player.platform` 动态分派，这里按名字提供。
class _FakeMpv extends PlatformPlayer {
  _FakeMpv() : super(configuration: const PlayerConfiguration());

  final Map<String, String> props = <String, String>{};

  /// 每次 `getPropertyAsync` 读的属性名（按先后）。
  final List<String> reads = <String>[];

  Future<void> setProperty(String property, String value) async {
    props[property] = value;
  }

  /// 批量下发（`setMpvPropertiesInOrder`）走的带结果码写法；0 = 接受。
  Future<int> setPropertyWithResult(String property, String value) async {
    props[property] = value;
    return 0;
  }

  Future<String> getPropertyAsync(
    String property, {
    bool waitForInitialization = true,
  }) async {
    reads.add(property);
    return props[property] ?? '';
  }

  /// 每次 `setSubtitleTrack` 选的轨 id（按先后）。
  final List<String> selectedSubtitleIds = <String>[];

  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    selectedSubtitleIds.add(track.id);
    state = state.copyWith(track: state.track.copyWith(subtitle: track));
  }

  /// 每次 `seek` 的目标（按先后）。
  final List<Duration> seeks = <Duration>[];

  @override
  Future<void> seek(Duration duration) async {
    seeks.add(duration);
  }

  void setPosition(Duration position) {
    state = state.copyWith(position: position);
  }

  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    state = state.copyWith(track: state.track.copyWith(audio: track));
  }

  void setTracks(Tracks tracks) {
    state = state.copyWith(tracks: tracks);
    // ignore: invalid_use_of_protected_member
    tracksController.add(tracks);
  }

  void emitVideoParams(VideoParams params) {
    state = state.copyWith(videoParams: params);
    // ignore: invalid_use_of_protected_member
    videoParamsController.add(params);
  }
}

/// 没有远端流要收尾的一程。
class _NoTeardown implements RemotePlaybackTeardown {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 时间表来源替身：每次 load 排队，[complete] 按先后交结果。
class _FakeRegionLoader implements GraphicSubtitleRegionLoader {
  final List<Completer<GraphicSubtitleRegionTrack?>> _pending =
      <Completer<GraphicSubtitleRegionTrack?>>[];

  /// 每次 load 收到的取消信号（按先后）。
  final List<Future<void>?> cancels = <Future<void>?>[];

  @override
  Future<GraphicSubtitleRegionTrack?> load(
    GraphicSubtitleRegionRequest request, {
    required Size fallbackCanvas,
    Future<void>? cancel,
  }) {
    final Completer<GraphicSubtitleRegionTrack?> c =
        Completer<GraphicSubtitleRegionTrack?>();
    _pending.add(c);
    cancels.add(cancel);
    return c.future;
  }

  void complete(List<GraphicSubtitleRegion> regions) {
    _pending
        .removeAt(0)
        .complete(
          GraphicSubtitleRegionTrack(
            canvas: const Size(1920, 1080),
            regions: regions,
          ),
        );
  }
}

const Tracks _pgsTracks = Tracks(
  subtitle: <SubtitleTrack>[
    SubtitleTrack('auto', null, null),
    SubtitleTrack('no', null, null),
    SubtitleTrack('1', 'jpn', 'jpn', codec: 'hdmv_pgs_subtitle'),
    SubtitleTrack('2', 'eng', 'eng', codec: 'hdmv_pgs_subtitle'),
  ],
);

Tracks _audioTracks(List<String> ids) => Tracks(
  audio: <AudioTrack>[
    const AudioTrack('auto', null, null),
    const AudioTrack('no', null, null),
    for (final String id in ids) AudioTrack(id, null, 'jpn'),
  ],
);

const VideoParams _hdrParams = VideoParams(primaries: 'bt.2020', gamma: 'pq');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('句柄释放后换新 Player（video-6）', () {
    test('释放句柄后新 Player 的 video-params 仍驱动 HDR 判据', () async {
      final VideoPlayerController c = VideoPlayerController();
      addTearDown(c.dispose);
      final _FakeMpv first = _FakeMpv();
      c.debugAttachPlaybackStreamsForTesting(Player(platformPlayer: first));
      expect(c.debugHdrSourceIsHdr, isFalse);

      // 数据根迁移 / 删视频前放句柄：旧 Player 被销毁。
      await c.debugReleaseMediaHandlesForTesting();

      // 下一次 load 建了新 Player；开片快照里还没有画面参数（慢源 / 网络流）。
      final _FakeMpv second = _FakeMpv();
      c.debugAttachPlaybackStreamsForTesting(Player(platformPlayer: second));
      expect(c.debugHdrSourceIsHdr, isFalse);

      // 参数随后才到：必须经订阅送达判据，而不是挂在已销毁的旧 Player 上收不到。
      second.emitVideoParams(_hdrParams);
      await pumpEventQueue();
      expect(c.debugHdrSourceIsHdr, isTrue);
    });
  });

  group('重新选同一条图形轨（c19 遗留，BUG-4994）', () {
    late _FakeMpv mpv;
    late _FakeRegionLoader loader;
    late VideoPlayerController c;

    setUp(() {
      mpv = _FakeMpv()..setTracks(_pgsTracks);
      loader = _FakeRegionLoader();
      c = VideoPlayerController()
        ..graphicSubtitleRegionLoader = loader
        ..debugAttachPlayerForTesting(Player(platformPlayer: mpv))
        ..debugSetVideoPathForTesting(r'C:\ep01.mkv');
      addTearDown(c.dispose);
    });

    test('抽取在途时再选同一条：不撤销、不重抽，结果照常落地', () async {
      expect(await c.selectEmbeddedGraphicTrack(0, pick: userPick()), isTrue);
      expect(loader.cancels, hasLength(1));
      bool cancelled = false;
      unawaited(loader.cancels.single!.then((_) => cancelled = true));

      expect(await c.selectEmbeddedGraphicTrack(0, pick: userPick()), isTrue);
      await pumpEventQueue();
      expect(cancelled, isFalse, reason: '同一条轨的在途抽取不能被杀掉重来');
      expect(loader.cancels, hasLength(1), reason: '不再发第二次抽取');
      expect(mpv.selectedSubtitleIds, <String>['1', '1']);

      loader.complete(<GraphicSubtitleRegion>[
        const GraphicSubtitleRegion(
          startMs: 1000,
          endMs: 2000,
          rect: Rect.fromLTRB(0, 0, 1, 1),
        ),
      ]);
      await pumpEventQueue();
      expect(c.graphicSubtitleTimingCues.single.startMs, 1000);
    });

    test('换成另一条图形轨：旧抽取撤销并按新轨重抽', () async {
      expect(await c.selectEmbeddedGraphicTrack(0, pick: userPick()), isTrue);
      bool cancelled = false;
      unawaited(loader.cancels.single!.then((_) => cancelled = true));

      expect(await c.selectEmbeddedGraphicTrack(1, pick: userPick()), isTrue);
      await pumpEventQueue();
      expect(cancelled, isTrue);
      expect(loader.cancels, hasLength(2));
    });

    test('已抽到时间表后再选同一条：表保留，不重抽', () async {
      expect(await c.selectEmbeddedGraphicTrack(0, pick: userPick()), isTrue);
      loader.complete(<GraphicSubtitleRegion>[
        const GraphicSubtitleRegion(
          startMs: 3000,
          endMs: 4000,
          rect: Rect.fromLTRB(0, 0, 1, 1),
        ),
      ]);
      await pumpEventQueue();
      expect(c.graphicSubtitleTimingCues.single.startMs, 3000);

      expect(await c.selectEmbeddedGraphicTrack(0, pick: userPick()), isTrue);
      await pumpEventQueue();
      expect(loader.cancels, hasLength(1));
      expect(c.graphicSubtitleTimingCues.single.startMs, 3000);
    });
  });

  // 选轨要等轨表：新流刚打开时轨表是空的，这段时间里常有两次选轨同时在等。
  group('选字幕轨途中的让位（BUG-6968）', () {
    late _FakeMpv mpv;
    late VideoPlayerController c;
    late FakePickTicket ticket;
    late bool selected;

    setUp(() {
      mpv = _FakeMpv();
      ticket = FakePickTicket();
      selected = true;
      c = VideoPlayerController()
        ..graphicSubtitleRegionLoader = _FakeRegionLoader()
        ..debugAttachPlayerForTesting(Player(platformPlayer: mpv))
        ..debugSetVideoPathForTesting(r'C:\ep01.mkv');
      addTearDown(c.dispose);
    });

    SubtitleTrackPick user() => SubtitleTrackPick.ticketed(ticket);
    SubtitleTrackPick rebind() =>
        SubtitleTrackPick.background(stillSelected: () => selected);

    AudioCue cue(String text) => AudioCue()
      ..bookKey = ''
      ..chapterHref = ''
      ..sentenceIndex = 0
      ..textFragmentId = ''
      ..text = text
      ..startMs = 1000
      ..endMs = 2000
      ..audioFileIndex = 0;

    Future<bool> graphic(int index, SubtitleTrackPick pick) =>
        c.selectEmbeddedGraphicTrack(index, pick: pick);
    Future<bool> text(int index, SubtitleTrackPick pick) =>
        c.selectEmbeddedTextTrackViaPlayer(index, pick: pick);

    for (final (
          String name,
          Future<bool> Function(int index, SubtitleTrackPick pick) select,
          bool isGraphic,
        )
        in <(String, Future<bool> Function(int, SubtitleTrackPick), bool)>[
          ('图形轨', graphic, true),
          ('文本轨', text, false),
        ]) {
      void expectShowing(String trackId) {
        expect(mpv.selectedSubtitleIds.last, trackId);
        expect(mpv.props['sub-visibility'], isGraphic ? 'yes' : 'no');
        expect(c.debugGraphicSubtitleActive, isGraphic);
        expect(c.isPlayerDecodedTextSubtitleActive, !isGraphic);
      }

      for (final bool rebindFirst in <bool>[true, false]) {
        test('$name：重绑与用户改选同时等轨表（${rebindFirst ? '重绑' : '用户'}先等），'
            '以用户选的为准', () async {
          late final Future<bool> rebinding;
          if (rebindFirst) rebinding = select(0, rebind());
          final Future<bool> choosing = select(1, user());
          if (!rebindFirst) rebinding = select(0, rebind());
          await pumpEventQueue();
          // 页面的选择态要等用户那次返回才更新：这时重绑看到的还是旧选择。
          mpv.setTracks(_pgsTracks);
          expect(await choosing, isTrue);
          expect(await rebinding, isFalse);
          await pumpEventQueue();
          expectShowing('2');
        });
      }

      test('$name：用户已选进这条流、还没返回，才开始的重绑让位', () async {
        mpv.setTracks(_pgsTracks);
        final Future<bool> choosing = select(1, user());
        while (mpv.selectedSubtitleIds.isEmpty) {
          await Future<void>.value();
        }
        expect(await select(0, rebind()), isFalse);
        expect(await choosing, isTrue);
        expect(mpv.selectedSubtitleIds, <String>['2']);
        expectShowing('2');
      });

      test('$name：用户的选择还没占这个槽（还在下载），重绑照接旧轨', () async {
        // 票有效、但没来选轨：不因为有在途选择就放弃，那次下载可能失败。
        expect(ticket.isCurrent, isTrue);
        final Future<bool> rebinding = select(0, rebind());
        await pumpEventQueue();
        mpv.setTracks(_pgsTracks);
        expect(await rebinding, isTrue);
        expectShowing('1');
      });

      test('$name：换了一次载入，上一条流上的用户选择不挡重绑', () async {
        mpv.setTracks(_pgsTracks);
        expect(await select(0, user()), isTrue);
        final _FakeMpv next = _FakeMpv()..setTracks(_pgsTracks);
        c.debugAttachPlayerForTesting(Player(platformPlayer: next));
        expect(await select(0, rebind()), isTrue);
        expect(next.selectedSubtitleIds, <String>['1']);
      });

      test('$name：重绑等轨表时换上了别的字幕，不下发、不盖掉它', () async {
        final Future<bool> rebinding = select(0, rebind());
        await pumpEventQueue();
        c.setCues(<AudioCue>[cue('新选的')]);
        mpv.setTracks(_pgsTracks);
        expect(await rebinding, isFalse);
        expect(mpv.selectedSubtitleIds, isEmpty);
        expect(c.cues.single.text, '新选的');
      });

      test('$name：重绑等轨表时选择变了，不下发、不清字幕', () async {
        c.setCues(<AudioCue>[cue('保留')]);
        final Future<bool> rebinding = select(0, rebind());
        await pumpEventQueue();
        selected = false;
        mpv.setTracks(_pgsTracks);
        expect(await rebinding, isFalse);
        expect(mpv.selectedSubtitleIds, isEmpty);
        expect(c.cues.single.text, '保留');
      });

      test('$name：用户选的只看票——票作废就让位，不清字幕', () async {
        c.setCues(<AudioCue>[cue('保留')]);
        final Future<bool> choosing = select(0, user());
        await pumpEventQueue();
        ticket.isCurrent = false;
        mpv.setTracks(_pgsTracks);
        expect(await choosing, isFalse);
        expect(mpv.selectedSubtitleIds, isEmpty);
        expect(c.cues.single.text, '保留');
      });

      test('$name：重绑自己清掉旧字幕不算被取代', () async {
        c.setCues(<AudioCue>[cue('旧的')]);
        final Future<bool> rebinding = select(0, rebind());
        await pumpEventQueue();
        mpv.setTracks(_pgsTracks);
        expect(await rebinding, isTrue);
        expect(mpv.selectedSubtitleIds, <String>['1']);
        expect(c.cues, isEmpty);
      });
    }

    group('起播恢复等轨表时用户改选 / 关掉', () {
      late VideoEpisodeSlot slot;
      late VideoTrackRestore restore;

      setUp(() {
        slot = VideoEpisodeSlot(teardown: _NoTeardown(), onClosing: (_) {});
        restore = slot.current.restoreTracks().primary;
      });

      /// 与页面「关字幕」同一套动作。
      Future<void> turnOff() async {
        final VideoTrackChoice off = slot.chooseTrack(
          VideoTrackLine.primarySubtitle,
        );
        c.setCues(const <AudioCue>[]);
        off.land();
        await c.selectSubtitleTrack(SubtitleTrack.no());
      }

      for (final bool off in <bool>[false, true]) {
        final String act = off ? '关掉' : '改选';

        /// 用户动作，返回它最后该停在哪条轨上。
        Future<String> userActs() async {
          if (off) {
            await turnOff();
            mpv.setTracks(_pgsTracks);
            return 'no';
          }
          final Future<bool> choosing = graphic(
            1,
            SubtitleTrackPick.ticketed(
              slot.chooseTrack(VideoTrackLine.primarySubtitle),
            ),
          );
          await pumpEventQueue();
          mpv.setTracks(_pgsTracks);
          expect(await choosing, isTrue);
          return '2';
        }

        test('本机记住的图形轨：$act，以用户为准', () async {
          await c.debugRestoreSubtitleAfterLoadForTesting(
            restore: restore,
            renderGraphicStreamIndex: 0,
          );
          await pumpEventQueue();
          final String expected = await userActs();
          await pumpEventQueue();
          expect(mpv.selectedSubtitleIds, <String>[expected]);
          expect(c.debugGraphicSubtitleActive, !off);
          expect(restore.holds, isFalse);
        });

        for (final bool bridging in <bool>[true, false]) {
          test('控制器自动挑的内封文本轨（${bridging ? '桥在等轨表' : '还在抽取'}）：'
              '$act，以用户为准', () async {
            final Completer<DefaultEmbeddedSubtitleLoadResult> extracted =
                Completer<DefaultEmbeddedSubtitleLoadResult>();
            c.embeddedSubtitleAutoLoader =
                ({
                  required String videoPath,
                  required String bookUid,
                  required Future<void> Function() waitForReady,
                  required bool Function() isStillCurrent,
                  String langCode = '',
                  List<String> preferredLanguages = const <String>[],
                  String? preferredAudioTrackId,
                  Future<void>? cancel,
                  void Function(SubtitleSource chosen)? onExtractionStarted,
                }) {
                  if (bridging) {
                    onExtractionStarted!(
                      const SubtitleSource.embedded(
                        streamIndex: 0,
                        codec: 'subrip',
                        label: '自动挑的',
                      ),
                    );
                  }
                  return extracted.future;
                };
            final List<SubtitleSource> live = <SubtitleSource>[];
            c.onEmbeddedSubtitleAutoLoadLive = live.add;
            // 读取提示行：出现过就必须撤下，作废也一样。
            int reading = 0;
            c.onEmbeddedSubtitleAutoLoadPending =
                (SubtitleSource _, Future<void> settled) {
                  reading++;
                  unawaited(settled.then((_) => reading--));
                };
            final List<DefaultEmbeddedSubtitleLoadResult> landed =
                <DefaultEmbeddedSubtitleLoadResult>[];
            await c.debugRestoreSubtitleAfterLoadForTesting(
              restore: restore,
              onAutoLoad: landed.add,
            );
            await pumpEventQueue();
            final String expected = await userActs();
            extracted.complete(
              DefaultEmbeddedSubtitleLoadResult(
                status: DefaultEmbeddedSubtitleLoadStatus.loaded,
                cues: <AudioCue>[cue('自动挑的')],
                embeddedProbe: const EmbeddedSubtitleTrackProbeResult(
                  tracks: <EmbeddedSubtitleTrack>[],
                  status: EmbeddedSubtitleTrackProbeStatus.success,
                  timeout: Duration.zero,
                  sizeBytes: 0,
                ),
              ),
            );
            await pumpEventQueue();
            expect(mpv.selectedSubtitleIds, <String>[expected]);
            expect(c.cues, isEmpty);
            expect(landed, isEmpty, reason: '页面不得把选择态改成自动挑的');
            expect(reading, 0);
            expect(live, isEmpty, reason: '没显示过的轨不得标成当前字幕源');
            expect(restore.holds, isFalse);
          });
        }

        test('原盘：先选的一条还在等轨表时$act，以后一次为准', () async {
          final VideoTrackChoice first = slot.chooseTrack(
            VideoTrackLine.primarySubtitle,
          );
          final Future<bool> earlier = graphic(
            0,
            SubtitleTrackPick.ticketed(first),
          );
          await pumpEventQueue();
          final String expected = await userActs();
          expect(await earlier, isFalse);
          expect(mpv.selectedSubtitleIds, <String>[expected]);
          expect(first.holds, isFalse);
        });
      }

      test('自动挑的内封文本轨：轨表到了、桥装上才算在显示', () async {
        final Completer<DefaultEmbeddedSubtitleLoadResult> extracted =
            Completer<DefaultEmbeddedSubtitleLoadResult>();
        c.embeddedSubtitleAutoLoader =
            ({
              required String videoPath,
              required String bookUid,
              required Future<void> Function() waitForReady,
              required bool Function() isStillCurrent,
              String langCode = '',
              List<String> preferredLanguages = const <String>[],
              String? preferredAudioTrackId,
              Future<void>? cancel,
              void Function(SubtitleSource chosen)? onExtractionStarted,
            }) {
              onExtractionStarted!(
                const SubtitleSource.embedded(
                  streamIndex: 0,
                  codec: 'subrip',
                  label: '自动挑的',
                ),
              );
              return extracted.future;
            };
        final List<String> events = <String>[];
        c.onEmbeddedSubtitleAutoLoadPending = (SubtitleSource s, _) =>
            events.add('pending:${s.streamIndex}');
        c.onEmbeddedSubtitleAutoLoadLive = (SubtitleSource s) =>
            events.add('live:${s.streamIndex}');
        await c.debugRestoreSubtitleAfterLoadForTesting(restore: restore);
        await pumpEventQueue();
        expect(events, <String>['pending:0']);
        mpv.setTracks(_pgsTracks);
        await pumpEventQueue();
        expect(events, <String>['pending:0', 'live:0']);
        expect(restore.holds, isTrue);
      });

      test('没人插手：恢复照常选上并占槽', () async {
        await c.debugRestoreSubtitleAfterLoadForTesting(
          restore: restore,
          renderGraphicStreamIndex: 0,
        );
        mpv.setTracks(_pgsTracks);
        await pumpEventQueue();
        expect(mpv.selectedSubtitleIds, <String>['1']);
        expect(restore.holds, isTrue);
      });
    });

    test('外挂轨：选择已变就不加载', () async {
      ticket.isCurrent = false;
      c.setCues(<AudioCue>[cue('保留')]);
      expect(
        await c.selectExternalTextSubtitleViaPlayer(
          'http://127.0.0.1:9/a.ass',
          pick: user(),
        ),
        isFalse,
      );
      expect(mpv.selectedSubtitleIds, isEmpty);
      expect(c.cues.single.text, '保留');
    });

    test('副字幕轨：等轨表时选择变了，不下发、不清副字幕', () async {
      c.setSecondaryCues(<AudioCue>[cue('副')]);
      final Future<bool> choosing = c.selectEmbeddedSecondaryTextTrackViaPlayer(
        0,
        pick: user(),
      );
      await pumpEventQueue();
      ticket.isCurrent = false;
      mpv.setTracks(_pgsTracks);
      expect(await choosing, isFalse);
      expect(mpv.props, isNot(contains('secondary-sid')));
      expect(c.secondaryCues.single.text, '副');
    });

    for (final bool restoreFirst in <bool>[true, false]) {
      test('副字幕轨：恢复与用户改选同时等轨表（${restoreFirst ? '恢复' : '用户'}先等），'
          '以用户选的为准', () async {
        Future<bool> select(int index, SubtitleTrackPick pick) =>
            c.selectEmbeddedSecondaryTextTrackViaPlayer(index, pick: pick);
        late final Future<bool> restoring;
        if (restoreFirst) restoring = select(0, rebind());
        final Future<bool> choosing = select(1, user());
        if (!restoreFirst) restoring = select(0, rebind());
        await pumpEventQueue();
        mpv.setTracks(_pgsTracks);
        expect(await choosing, isTrue);
        expect(await restoring, isFalse);
        await pumpEventQueue();
        expect(mpv.props['secondary-sid'], '2');
        expect(c.isSecondaryPlayerDecodedTextSubtitleActive, isTrue);
      });
    }
  });

  group('续播恢复音轨的等待（video-12）', () {
    late _FakeMpv mpv;
    late Player player;
    late VideoPlayerController c;

    setUp(() {
      mpv = _FakeMpv();
      player = Player(platformPlayer: mpv);
      c = VideoPlayerController()..debugAttachPlayerForTesting(player);
      addTearDown(c.dispose);
    });

    test('目标轨晚到（多次轨列表变化之后才出现）也能等到', () async {
      AudioTrack? got;
      bool done = false;
      unawaited(
        c.waitForAudioTrack('3').then((AudioTrack? t) {
          got = t;
          done = true;
        }),
      );
      for (int i = 0; i < 30; i++) {
        mpv.setTracks(_audioTracks(<String>['1', if (i.isOdd) '2']));
        await pumpEventQueue();
      }
      expect(done, isFalse, reason: '目标轨没出现前一直等，不按次数 / 时长放弃');
      mpv.setTracks(_audioTracks(<String>['1', '2', '3']));
      await pumpEventQueue();
      expect(done, isTrue);
      expect(got?.id, '3');
    });

    test('已在列表里：立即返回', () async {
      mpv.setTracks(_audioTracks(<String>['1']));
      expect((await c.waitForAudioTrack('1'))?.id, '1');
    });

    test('换片（load 令牌变了）：放弃，不把上一集的偏好套到新片上', () async {
      final Future<AudioTrack?> waiting = c.waitForAudioTrack('2');
      c.debugAttachPlayerForTesting(player); // 换集复用同一 Player。
      mpv.setTracks(_audioTracks(<String>['1', '2']));
      expect(await waiting, isNull);
    });

    test('等待期间用户自己选了轨：放弃，不覆盖用户的选择', () async {
      final Future<AudioTrack?> waiting = c.waitForAudioTrack('2');
      await c.selectAudioTrack(const AudioTrack('1', null, 'eng'));
      mpv.setTracks(_audioTracks(<String>['1', '2']));
      expect(await waiting, isNull);
    });

    test('Player 销毁（退出 / 放句柄）：放弃', () async {
      final Future<AudioTrack?> waiting = c.waitForAudioTrack('2');
      await player.dispose();
      expect(await waiting, isNull);
    });
  });

  group('章节一次读（video-36a）', () {
    test('refreshChapters 只读一次 chapter-list，解析出整张章节表', () async {
      final _FakeMpv mpv = _FakeMpv();
      mpv.props['chapter-list'] =
          '[{"title":"OP","time":0.0},{"title":"A","time":90.5},'
          '{"title":"B","time":720.25},{"title":"ED","time":1300.0}]';
      final VideoPlayerController c = VideoPlayerController()
        ..debugAttachPlayerForTesting(Player(platformPlayer: mpv));
      addTearDown(c.dispose);

      await c.refreshChapters();

      expect(mpv.reads, <String>[
        'chapter-list',
      ], reason: '4 章也只往返一次（修前 2N+1 = 9 次）');
      expect(c.chapters.map((VideoChapter ch) => ch.title), <String>[
        'OP',
        'A',
        'B',
        'ED',
      ]);
      expect(c.chapters[2].start, const Duration(milliseconds: 720250));
    });
  });

  group('回前台重建解码链（video-36d）', () {
    test('seek 到现读的 time-pos，而不是停摆前缓存的位置', () async {
      final _FakeMpv mpv = _FakeMpv()
        // Dart 侧最后消费到的位置停在 10 s（后台停摆），mpv 实际已播到 42.5 s。
        ..setPosition(const Duration(seconds: 10));
      mpv.props['time-pos'] = '42.500000';
      final VideoPlayerController c = VideoPlayerController()
        ..debugAttachPlayerForTesting(Player(platformPlayer: mpv));
      addTearDown(c.dispose);

      await c.refreshDecodeAfterResume();

      expect(mpv.seeks, <Duration>[const Duration(milliseconds: 42500)]);
    });

    test('读不到 time-pos 时退回缓存位置', () async {
      final _FakeMpv mpv = _FakeMpv()..setPosition(const Duration(seconds: 7));
      final VideoPlayerController c = VideoPlayerController()
        ..debugAttachPlayerForTesting(Player(platformPlayer: mpv));
      addTearDown(c.dispose);

      await c.refreshDecodeAfterResume();

      expect(mpv.seeks, <Duration>[const Duration(seconds: 7)]);
    });
  });
}
