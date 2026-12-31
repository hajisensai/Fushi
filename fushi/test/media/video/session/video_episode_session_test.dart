import 'dart:async';

import 'package:fushi/src/media/video/session/video_episode_session.dart';
import 'package:fushi/src/media/video/session/video_quality_lock.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart' show HlsVariant;
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show
        RemoteVideoEmbeddedSubtitleTrack,
        RemoteVideoExternalAudioTrack,
        RemoteVideoInfo;
import 'package:test/test.dart';

/// 记录远端流收尾动作的 [RemotePlaybackTeardown]；[stopGate] 非空时停止上报卡在它上面。
class _Teardown implements RemotePlaybackTeardown {
  final List<String> events = <String>[];
  Completer<void>? stopGate;

  @override
  void release(RemotePlaybackInstance playback) =>
      events.add('release:${playback.info.id}');

  @override
  Future<void> reportStopped(
    RemotePlaybackInstance playback,
    int positionMs,
  ) async {
    events.add('stop:${playback.info.id}@$positionMs');
    await stopGate?.future;
  }

  @override
  Future<void> detach(RemotePlaybackInstance playback) async {
    events.add('detach:${playback.info.id}');
    await stopGate?.future;
  }
}

class _Client implements RemoteVideoClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final List<Future<void>> _closings = <Future<void>>[];

VideoEpisodeSlot _slot([_Teardown? teardown]) => VideoEpisodeSlot(
  teardown: teardown ?? _Teardown(),
  onClosing: _closings.add,
);

EpisodeIdentity _ep(int index) => EpisodeIdentity(
  listIndex: index,
  progressKey: EpisodeProgressKey('vid', index),
  hostEpisodeIndex: HostEpisodeIndex(index),
);

RemoteVideoInfo _info(String id) => RemoteVideoInfo(id: id, title: id);

const VideoEpisodeExit _discard = VideoEpisodeExit.discard();

/// 架构重构 H2：一程起播是一个对象，换集即换会话。
void main() {
  test('open：旧一程作废，本集状态是全新的，身份是新一集的', () {
    final VideoEpisodeSlot slot = _slot();
    final VideoEpisodeSession a = slot.current;
    a.state
      ..remoteSubtitlePath = '/tmp/a.srt'
      ..remoteSubtitleUserDismissed = true
      ..selectedYoutubeVariantIndex = 3
      ..youtubeVariantsResolved = true;
    a.state.remoteSidecarSubtitlePaths['ja.srt'] = '/tmp/ja.srt';

    final VideoEpisodeSession b = slot.open(_ep(1), exit: _discard);
    expect(a.isCurrent, isFalse);
    expect(b.isCurrent, isTrue);
    expect(slot.current, same(b));
    expect(b.state, isNot(same(a.state)));
    expect(b.state.remoteSubtitlePath, isNull);
    expect(b.state.remoteSubtitleUserDismissed, isFalse);
    expect(b.state.remoteSidecarSubtitles, isEmpty);
    expect(b.state.remoteSidecarSubtitlePaths, isEmpty);
    expect(b.state.youtubeVariants, isEmpty);
    expect(b.state.selectedYoutubeVariantIndex, -1);
    expect(b.state.youtubeVariantsDefaultIndex, -1);
    expect(b.state.youtubeVariantsAudioUrl, isNull);
    expect(b.state.youtubeVariantsLoading, isFalse);
    expect(b.state.youtubeVariantsResolved, isFalse);
    expect(b.state.importedSubtitleSources, isEmpty);
    expect(b.state.remoteEmbeddedSubtitleTracks, isEmpty);
    expect(b.state.hlsVariants, isEmpty);
    expect(b.state.selectedHlsVariantIndex, -1);
    expect(b.identity.listIndex, 1);
    expect(b.identity.hostEpisodeIndex, HostEpisodeIndex(1));
    // 作废那一程晚到的写入落在它自己的状态上，碰不到新一集。
    a.state.remoteSubtitlePath = '/tmp/late.srt';
    expect(slot.current.state.remoteSubtitlePath, isNull);
  });

  test('renew：在途任务作废，本集状态留着（光盘换标题）', () {
    final VideoEpisodeSlot slot = _slot();
    final VideoEpisodeSession a = slot.open(_ep(1), exit: _discard);
    a.state.remoteSubtitlePath = '/tmp/a.srt';
    final VideoEpisodeSession b = slot.renew();
    expect(a.isCurrent, isFalse);
    expect(b.isCurrent, isTrue);
    expect(b.state, same(a.state));
  });

  test('close：没有哪一程还是当前的', () {
    final VideoEpisodeSlot slot = _slot();
    final VideoEpisodeSession a = slot.current;
    slot.close();
    expect(a.isCurrent, isFalse);
    expect(slot.current.isCurrent, isFalse);
  });

  test('guard：仍是当前一程原样返回 / 抛出；被取代后结果与晚到的失败都丢弃', () async {
    final VideoEpisodeSlot slot = _slot();
    final VideoEpisodeSession a = slot.open(_ep(1), exit: _discard);
    expect(await a.guard<int>(Future<int>.value(7)), 7);
    await expectLater(
      a.guard<int>(Future<int>.error(StateError('x'))),
      throwsStateError,
    );

    final Completer<int> late = Completer<int>();
    final Completer<int> lateError = Completer<int>();
    final Future<int?> value = a.guard<int>(late.future);
    final Future<int?> error = a.guard<int>(lateError.future);
    slot.open(_ep(1), exit: _discard); // 换集
    late.complete(1);
    lateError.completeError(StateError('A 集晚到的失败'));
    expect(await value, isNull);
    expect(await error, isNull, reason: 'BUG-4999：作废一程的失败不盖到新一集上');
  });

  test('任务票：同类后开工的一次作废先前的，不同类互不影响', () {
    final VideoEpisodeSlot slot = _slot();
    final VideoEpisodeTask first = slot.beginTask(
      VideoEpisodeTaskKind.danmakuLoad,
    );
    final VideoEpisodeTask other = slot.beginTask(
      VideoEpisodeTaskKind.hlsDetect,
    );
    expect(first.isCurrent, isTrue);
    final VideoEpisodeTask second = slot.beginTask(
      VideoEpisodeTaskKind.danmakuLoad,
    );
    expect(first.isCurrent, isFalse);
    expect(second.isCurrent, isTrue);
    expect(other.isCurrent, isTrue);
  });

  test('任务票：cancelTask 作废在途的那一次且不开新的', () {
    final VideoEpisodeSlot slot = _slot();
    final VideoEpisodeTask begun = slot.beginTask(
      VideoEpisodeTaskKind.clipExport,
    );
    slot.cancelTask(VideoEpisodeTaskKind.clipExport);
    expect(begun.isCurrent, isFalse);
  });

  test('任务票属于开工时的那一程：换集 / 同集换内容即全部作废（复审 H2）', () {
    final VideoEpisodeSlot slot = _slot();
    final VideoEpisodeTask danmaku = slot.beginTask(
      VideoEpisodeTaskKind.danmakuLoad,
    );
    final VideoEpisodeTask export = slot.beginTask(
      VideoEpisodeTaskKind.clipExport,
    );
    slot.open(_ep(1), exit: _discard);
    expect(danmaku.isCurrent, isFalse, reason: '上一集晚到的弹幕不落到新一集上');
    expect(export.isCurrent, isFalse);
    final VideoEpisodeTask disc = slot.beginTask(
      VideoEpisodeTaskKind.discBinding,
    );
    slot.renew();
    expect(disc.isCurrent, isFalse);
    expect(slot.beginTask(VideoEpisodeTaskKind.discBinding).isCurrent, isTrue);
  });

  group('远端流（RemotePlaybackInstance）', () {
    test('换集：旧一程先同步释放流，再按旧身份落断点，最后上报停止', () async {
      final _Teardown teardown = _Teardown();
      final VideoEpisodeSlot slot = _slot(teardown);
      final VideoEpisodeSession a = slot.open(_ep(3), exit: _discard);
      a.beginRemotePlayback(info: _info('A'), client: _Client());
      final List<String> flushed = <String>[];

      final VideoEpisodeSession b = slot.open(
        _ep(4),
        exit: VideoEpisodeExit.flush(
          positionMs: 61000,
          flush: (EpisodeIdentity identity, int? pos) async {
            teardown.events.add('flush:${identity.progressKey}@$pos');
            flushed.add('${identity.listIndex}');
          },
        ),
      );
      // 释放是同步的：新一集取流之前旧流已放掉（BUG-4461）。落断点同步发起（身份与
      // 位置在这一刻定下），停止上报要等落断点跑完。
      expect(teardown.events, <String>[
        'release:A',
        'flush:EpisodeProgressKey(vid#3)@61000',
      ]);
      expect(b.identity.listIndex, 4);
      await Future.wait(_closings);
      expect(teardown.events, <String>[
        'release:A',
        'flush:EpisodeProgressKey(vid#3)@61000',
        'stop:A@61000',
      ]);
      expect(flushed, <String>['3'], reason: '断点按旧一程的身份落，不落到新一集上');
    });

    test('停止上报 / 释放各认领一次：播完已上报，换集收尾不再上报', () async {
      final _Teardown teardown = _Teardown();
      final VideoEpisodeSlot slot = _slot(teardown);
      final VideoEpisodeSession a = slot.open(_ep(1), exit: _discard);
      final RemotePlaybackInstance stream = a.beginRemotePlayback(
        info: _info('A'),
        client: _Client(),
      );
      await a.reportRemoteStopped(1000); // 自然播完
      await a.close(positionMs: 1000);
      a.releaseRemote();
      expect(teardown.events, <String>['stop:A@1000', 'release:A']);
      expect(stream.claimStopReport(), isFalse);
      expect(stream.claimRelease(), isFalse);
      expect(
        () => a.beginRemotePlayback(info: _info('B'), client: _Client()),
        throwsStateError,
        reason: '一程至多一条流：同一集换档是新的一程',
      );
    });

    test('reload：没有并发换集 → 释放 → 停止上报 → 同身份同状态续一程', () async {
      final _Teardown teardown = _Teardown();
      final VideoEpisodeSlot slot = _slot(teardown);
      final VideoEpisodeSession a = slot.open(_ep(7), exit: _discard);
      a.beginRemotePlayback(info: _info('A'), client: _Client());
      a.state.remoteSubtitlePath = '/tmp/a.srt';

      final VideoEpisodeSession? b = await slot.reload(a, positionMs: 61000);
      expect(b, isNotNull);
      expect(b!.isCurrent, isTrue);
      expect(a.isCurrent, isFalse);
      expect(b.identity, same(a.identity));
      expect(b.state, same(a.state));
      expect(b.remotePlayback, isNull, reason: '续上的一程自己开新流');
      expect(teardown.events, <String>['release:A', 'stop:A@61000']);
    });

    test('reload：停止上报阻塞期间换集 → 放弃，不续旧集（HBK-AUDIT-005）', () async {
      final _Teardown teardown = _Teardown()..stopGate = Completer<void>();
      final VideoEpisodeSlot slot = _slot(teardown);
      final VideoEpisodeSession a = slot.open(_ep(3), exit: _discard);
      a.beginRemotePlayback(info: _info('A'), client: _Client());

      final Future<VideoEpisodeSession?> reload = slot.reload(
        a,
        positionMs: 1234000,
      );
      expect(teardown.events, <String>['release:A', 'stop:A@1234000']);
      final VideoEpisodeSession manual = slot.open(_ep(4), exit: _discard);
      teardown.stopGate!.complete();

      expect(await reload, isNull);
      expect(slot.current, same(manual));
      expect(slot.current.identity.listIndex, 4);
    });

    test('reload：发起前那一程已被取代 → 不释放、不上报、不续', () async {
      final _Teardown teardown = _Teardown();
      final VideoEpisodeSlot slot = _slot(teardown);
      final VideoEpisodeSession a = slot.open(_ep(1), exit: _discard);
      final VideoEpisodeSession b = slot.open(_ep(2), exit: _discard);
      expect(await slot.reload(a, positionMs: 5000), isNull);
      expect(teardown.events, isEmpty);
      expect(slot.current, same(b));
    });

    test('reload：停止上报期间页面销毁 → 放弃', () async {
      final _Teardown teardown = _Teardown()..stopGate = Completer<void>();
      final VideoEpisodeSlot slot = _slot(teardown);
      final VideoEpisodeSession a = slot.open(_ep(1), exit: _discard);
      a.beginRemotePlayback(info: _info('A'), client: _Client());
      final Future<VideoEpisodeSession?> reload = slot.reload(
        a,
        positionMs: 5000,
      );
      slot.close();
      teardown.stopGate!.complete();
      expect(await reload, isNull);
      expect(slot.current.isCurrent, isFalse);
    });

    test('close：没有可信位置时释放流、照样跑 flush、只摘会话停转码不上报停止（BUG-6246）', () async {
      final _Teardown teardown = _Teardown();
      final VideoEpisodeSlot slot = _slot(teardown);
      final VideoEpisodeSession a = slot.open(_ep(1), exit: _discard);
      a.beginRemotePlayback(info: _info('A'), client: _Client());
      int flushes = 0;
      await a.close(
        positionMs: null,
        flush: (EpisodeIdentity _, int? _) async => flushes++,
      );
      expect(flushes, 1);
      expect(teardown.events, <String>['release:A', 'detach:A']);
      // 摘过会话后与停止共享认领闸，后续不会再误发 stop 或二次 detach。
      await a.reportRemoteStopped(0);
      await a.detachRemote();
      expect(teardown.events, <String>['release:A', 'detach:A']);
    });
  });

  test('reload 续用本集状态；bindStream 把属于旧流的画质档 / 外挂音轨换成新流的', () async {
    final VideoEpisodeSlot slot = _slot();
    final VideoEpisodeSession a = slot.open(_ep(1), exit: _discard);
    a.state
      ..bindStream(
        externalAudioTracks: const <RemoteVideoExternalAudioTrack>[
          RemoteVideoExternalAudioTrack(url: 'http://old/a'),
        ],
      )
      ..hlsMasterUri = 'http://old/m.m3u8'
      ..hlsVariants = const <HlsVariant>[HlsVariant(url: 'http://old/1.m3u8')]
      ..selectedHlsVariantIndex = 0
      ..selectedYoutubeVariantIndex = 2
      ..qualityLock = const VideoQualityLock(height: 720)
      ..youtubeVariantsResolved = true
      ..remoteSubtitleUserDismissed = true;
    final VideoEpisodeSession b = (await slot.reload(a, positionMs: 1))!;
    expect(b.state.hlsMasterUri, 'http://old/m.m3u8');
    expect(b.state.awaitingStream, isTrue);

    b.state.bindStream(
      externalAudioTracks: const <RemoteVideoExternalAudioTrack>[
        RemoteVideoExternalAudioTrack(url: 'http://new/a'),
      ],
    );
    expect(b.state.streamExternalAudioTracks.single.url, 'http://new/a');
    expect(b.state.hlsMasterUri, isNull);
    expect(b.state.hlsVariants, isEmpty);
    expect(b.state.selectedHlsVariantIndex, -1);
    expect(b.state.selectedYoutubeVariantIndex, -1);
    // 属于这一集、不属于某条流的状态不动。
    expect(b.state.youtubeVariantsResolved, isTrue);
    expect(b.state.remoteSubtitleUserDismissed, isTrue);
    expect(b.state.qualityLock?.height, 720);
    expect(b.state.awaitingStream, isFalse);

    // 打开前选好的档随新流一起绑上。
    b.state.bindStream(
      externalAudioTracks: const <RemoteVideoExternalAudioTrack>[],
      quality: const StreamQualityBinding(
        hlsMasterUri: 'http://new/m.m3u8',
        hlsVariants: <HlsVariant>[HlsVariant(url: 'http://new/1.m3u8')],
        hlsIndex: 0,
      ),
    );
    expect(b.state.hlsMasterUri, 'http://new/m.m3u8');
    expect(b.state.selectedHlsVariantIndex, 0);
  });

  test('锁定的画质档：同一集重试带过去，换集不带（BUG-6920）', () {
    final VideoEpisodeSlot slot = _slot();
    slot.open(_ep(1), exit: _discard).state.qualityLock =
        const VideoQualityLock(height: 720);
    final VideoEpisodeSession retry = slot.open(
      _ep(1),
      exit: _discard,
      sameEpisode: true,
    );
    expect(retry.state.qualityLock?.height, 720);
    expect(slot.open(_ep(2), exit: _discard).state.qualityLock, isNull);
  });

  test('刚开的一程还没有流：绑定之前选档只记意图；续不上的档同一集带过去、换集不带', () {
    final VideoEpisodeSlot slot = _slot();
    final VideoEpisodeState state = slot.open(_ep(1), exit: _discard).state;
    expect(state.awaitingStream, isTrue);
    state.bindStream(
      externalAudioTracks: const <RemoteVideoExternalAudioTrack>[],
    );
    expect(state.awaitingStream, isFalse);

    const List<VideoQualityLock> table = <VideoQualityLock>[
      VideoQualityLock(height: 720),
      VideoQualityLock(height: 480),
    ];
    state.qualityHealth.load(const VideoQualityRung(table, 0)).noteStuck();
    final VideoEpisodeState retry = slot
        .open(_ep(1), exit: _discard, sameEpisode: true)
        .state;
    expect(retry.awaitingStream, isTrue);
    expect(retry.lockedIndexIn(table.first, table), 1);
    final VideoEpisodeState other = slot.open(_ep(2), exit: _discard).state;
    expect(other.lockedIndexIn(table.first, table), 0);
  });

  test('同一集重载之后，重载前那一程仍算这一集；换集 / 重试后不算', () async {
    final VideoEpisodeSlot slot = _slot();
    final VideoEpisodeSession a = slot.open(_ep(1), exit: _discard);
    final VideoEpisodeSession? b = await slot.reload(a, positionMs: 0);
    expect(a.isCurrent, isFalse);
    expect(a.isEpisodeCurrent, isTrue);
    expect(b!.isEpisodeCurrent, isTrue);
    slot.open(_ep(1), exit: _discard, sameEpisode: true);
    expect(a.isEpisodeCurrent, isFalse);
  });

  test('跨重载的任务（弹幕……）重载后仍算数，流的任务随旧流作废（BUG-6920）', () async {
    final VideoEpisodeSlot slot = _slot();
    final VideoEpisodeSession a = slot.open(_ep(1), exit: _discard);
    final Map<VideoEpisodeTaskKind, VideoEpisodeTask> tasks =
        <VideoEpisodeTaskKind, VideoEpisodeTask>{
          for (final VideoEpisodeTaskKind kind in VideoEpisodeTaskKind.values)
            kind: slot.beginTask(kind),
        };
    Set<VideoEpisodeTaskKind> alive() => <VideoEpisodeTaskKind>{
      for (final MapEntry<VideoEpisodeTaskKind, VideoEpisodeTask> task
          in tasks.entries)
        if (task.value.isCurrent) task.key,
    };
    final VideoEpisodeSession b = (await slot.reload(a, positionMs: 0))!;
    expect(alive(), <VideoEpisodeTaskKind>{
      VideoEpisodeTaskKind.danmakuLoad,
      VideoEpisodeTaskKind.liveChatProbe,
      VideoEpisodeTaskKind.themeSongLoad,
      VideoEpisodeTaskKind.subtitleTextOverride,
    });

    // 重载之后另开 / 取消，作废的是重载前那一次。
    final VideoEpisodeTask reload = b.beginTask(
      VideoEpisodeTaskKind.danmakuLoad,
    );
    expect(tasks[VideoEpisodeTaskKind.danmakuLoad]!.isCurrent, isFalse);
    slot.cancelTask(VideoEpisodeTaskKind.themeSongLoad);
    expect(tasks[VideoEpisodeTaskKind.themeSongLoad]!.isCurrent, isFalse);

    // 换了内容（光盘换标题 / 换集 / 重试 / 页面销毁）全部作废。
    final VideoEpisodeSession renewed = slot.renew();
    expect(reload.isCurrent, isFalse);
    expect(b.isEpisodeCurrent, isFalse);
    expect(alive(), isEmpty);
    final VideoEpisodeTask last = renewed.beginTask(
      VideoEpisodeTaskKind.danmakuLoad,
    );
    slot.close();
    expect(last.isCurrent, isFalse);
    expect(renewed.isEpisodeCurrent, isFalse);
  });

  test('换线路放下锁定之后，旧流迟到的记录写不进新账本（BUG-6920）', () {
    const List<VideoQualityLock> table = <VideoQualityLock>[
      VideoQualityLock(height: 720),
      VideoQualityLock(height: 480),
    ];
    const VideoQualityRung rung = VideoQualityRung(table, 0);
    final VideoEpisodeState state = VideoEpisodeState();
    final LoadedVideoQuality old = state.qualityHealth.load(rung);
    state.loadedQuality = old;

    state.releaseQualityLock();
    // 旧流最后几拍：断了、打不开、还在播。
    old
      ..noteStuck()
      ..noteNeverOpened();
    expect(state.qualityHealth.brokenIn(table), isEmpty);
    state.qualityHealth.load(rung).noteNeverOpened();
    old.notePlaying(60000);
    expect(state.qualityHealth.brokenIn(table), <int>{0});
  });

  test('同一集里后发起的载入作废先前那次；作废的一程开工不影响当前一程', () {
    final VideoEpisodeSlot slot = _slot();
    final VideoEpisodeSession a = slot.open(_ep(1), exit: _discard);
    final VideoEpisodeTask recovery = a.beginTask(
      VideoEpisodeTaskKind.streamLoad,
    );
    final VideoEpisodeTask userSwitch = a.beginTask(
      VideoEpisodeTaskKind.streamLoad,
    );
    expect(recovery.isCurrent, isFalse);
    expect(userSwitch.isCurrent, isTrue);

    final VideoEpisodeSession b = slot.open(_ep(2), exit: _discard);
    final VideoEpisodeTask current = b.beginTask(
      VideoEpisodeTaskKind.streamLoad,
    );
    expect(a.beginTask(VideoEpisodeTaskKind.streamLoad).isCurrent, isFalse);
    expect(current.isCurrent, isTrue);
  });

  test('外挂字幕轨重绑：上次读成的是本机档就仍用它，是服务器地址则用新下发的', () {
    RemoteVideoEmbeddedSubtitleTrack track(
      String url, {
      bool external = true,
    }) => RemoteVideoEmbeddedSubtitleTrack(
      streamIndex: 3,
      codec: 'ass',
      url: url,
      isExternalFile: external,
    );
    final VideoEpisodeState state = VideoEpisodeState();
    final RemoteVideoEmbeddedSubtitleTrack fresh = track('http://new/sub.ass');
    expect(state.playerBoundSubtitleTrack(fresh).url, 'http://new/sub.ass');

    state.notePlayerBoundSubtitle(track('/tmp/subs/ep1.ass'));
    expect(state.playerBoundSubtitleTrack(fresh).url, '/tmp/subs/ep1.ass');
    // 换流不影响：档在本机，与哪条流无关。
    state.bindStream(
      externalAudioTracks: const <RemoteVideoExternalAudioTrack>[],
    );
    expect(state.playerBoundSubtitleTrack(fresh).url, '/tmp/subs/ep1.ass');
    // 容器内的轨不走文件。
    expect(
      state
          .playerBoundSubtitleTrack(track('http://new/x', external: false))
          .url,
      'http://new/x',
    );

    state.notePlayerBoundSubtitle(track('https://old/sub.ass'));
    expect(state.playerBoundSubtitleTrack(fresh).url, 'http://new/sub.ass');
  });

  test('任务票：页面销毁后全部作废，之后发的票也不是当前', () {
    final VideoEpisodeSlot slot = _slot();
    final VideoEpisodeTask task = slot.beginTask(
      VideoEpisodeTaskKind.themeSongLoad,
    );
    slot.close();
    expect(task.isCurrent, isFalse);
    expect(
      slot.beginTask(VideoEpisodeTaskKind.themeSongLoad).isCurrent,
      isFalse,
    );
  });

  group('选轨票（BUG-6920）', () {
    const VideoTrackLine line = VideoTrackLine.primarySubtitle;

    test('用户开工即作废先前的选择与起播恢复；三条线互不相干', () {
      final VideoEpisodeSession s = _slot().open(_ep(1), exit: _discard);
      final VideoTrackRestores restores = s.restoreTracks();
      final VideoTrackChoice first = s.chooseTrack(line);
      expect(restores.primary.isCurrent, isFalse);
      expect(restores.secondary.isCurrent, isTrue);
      expect(restores.audio.isCurrent, isTrue);
      final VideoTrackChoice second = s.chooseTrack(line);
      expect(first.isCurrent, isFalse);
      expect(second.isCurrent, isTrue);
    });

    test('恢复不作废用户在途的选择；那次落定才作废恢复', () {
      final VideoEpisodeSession s = _slot().open(_ep(1), exit: _discard);
      final VideoTrackChoice pending = s.chooseTrack(line);
      final VideoTrackRestore restore = s.restoreTracks().primary;
      expect(pending.isCurrent, isTrue);
      expect(restore.isCurrent, isTrue);
      restore.land();
      expect(restore.yieldsToUser, isFalse);
      pending.land();
      expect(restore.isCurrent, isFalse);
      expect(restore.holds, isFalse);
      expect(restore.yieldsToUser, isTrue);
    });

    test('占槽之后，后来者只是开了工还不让，它占了槽才让', () {
      final VideoEpisodeSession s = _slot().open(_ep(1), exit: _discard);
      final VideoTrackChoice first = s.chooseTrack(line)..land();
      final VideoTrackChoice second = s.chooseTrack(line);
      expect(first.holds, isTrue);
      second.land();
      expect(first.holds, isFalse);
      expect(second.holds, isTrue);
      second.abandon();
      expect(second.holds, isFalse);
    });

    test('用户已作废恢复但没占槽：恢复不生效，也不当成用户占着', () {
      final VideoEpisodeSession s = _slot().open(_ep(1), exit: _discard);
      final VideoTrackRestore restore = s.restoreTracks().primary;
      s.chooseTrack(line);
      expect(restore.isCurrent, isFalse);
      expect(restore.yieldsToUser, isFalse);
      expect(s.trackHeldByUser(line), isFalse);
    });

    test('同一集重载后仍算数；换集 / 换内容 / 销毁全部作废', () async {
      final VideoEpisodeSlot slot = _slot();
      final VideoEpisodeSession a = slot.open(_ep(1), exit: _discard);
      final VideoTrackChoice choice = a.chooseTrack(line)..land();
      final VideoEpisodeSession b = (await slot.reload(a, positionMs: 0))!;
      expect(choice.isCurrent, isTrue);
      expect(choice.holds, isTrue);
      expect(b.trackHeldByUser(line), isTrue);
      final VideoTrackRestore restore = b.restoreTracks().secondary;
      slot.renew();
      expect(choice.isCurrent, isFalse);
      expect(choice.holds, isFalse);
      expect(restore.isCurrent, isFalse);
      final VideoTrackChoice last = slot.chooseTrack(line)..land();
      slot.close();
      expect(last.isCurrent, isFalse);
      expect(last.holds, isFalse);
    });

    for (final (String name, void Function(VideoEpisodeSlot slot) leave)
        in <(String, void Function(VideoEpisodeSlot))>[
          ('换集', (VideoEpisodeSlot s) => s.open(_ep(2), exit: _discard)),
          (
            '重试',
            (VideoEpisodeSlot s) =>
                s.open(_ep(1), exit: _discard, sameEpisode: true),
          ),
          ('光盘换标题', (VideoEpisodeSlot s) => s.renew()),
          ('页面销毁', (VideoEpisodeSlot s) => s.close()),
        ]) {
      test('$name：没结果的换流以「没打开」收尾，等它的人不会一直等', () async {
        final VideoEpisodeSlot slot = _slot();
        final VideoEpisodeState state = slot.open(_ep(1), exit: _discard).state
          ..beginStreamSwap();
        final Future<bool> swapped = state.streamSwapped!;
        leave(slot);
        expect(state.streamSwapping, isFalse);
        expect(await swapped.timeout(const Duration(seconds: 1)), isFalse);
      });
    }
  });
}
