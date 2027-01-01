import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugins.dart';
import 'package:fushi_music/fushi_music.dart' show MusicPluginQuality;

/// 只记 openPair（当前 / 下一首 / 播放态 / 起点）与 replaceNext 的后端替身。[hold] 非空
/// 时下一次 openPair 记下后停在它上（模拟在线曲目取流中），[failNext] 非空时那次打开
/// 在放行后抛它。[holdSettings] / [holdSeek] 同理挡下一次 applySettings / seek（模拟
/// 发 openPair 之前的准备、打开落定后补跳在途）。
class _Backend implements MusicOutputBackend {
  Completer<void>? hold;
  Completer<void>? holdSettings;
  Completer<void>? holdSeek;
  final List<Duration> seeks = <Duration>[];
  MusicTrackOpenException? failNext;
  int plays = 0;
  int pauses = 0;

  final StreamController<MusicBackendEvent> controller =
      StreamController<MusicBackendEvent>.broadcast(sync: true);
  final List<({String uid, String? next, bool play, Duration startAt})> opens =
      <({String uid, String? next, bool play, Duration startAt})>[];

  @override
  Stream<MusicBackendEvent> get events => controller.stream;

  @override
  Future<void> applySettings(MusicOutputSettings s) async {
    final Completer<void>? h = holdSettings;
    holdSettings = null;
    if (h != null) await h.future;
  }

  @override
  Future<void> openPair(
    MusicPlayItem current,
    MusicPlayItem? next, {
    required bool play,
    MusicTransition transition = MusicTransition.gapless,
    Duration startAt = Duration.zero,
  }) async {
    opens.add((
      uid: current.trackUid,
      next: next?.trackUid,
      play: play,
      startAt: startAt,
    ));
    final Completer<void>? h = hold;
    hold = null;
    if (h != null) await h.future;
    final MusicTrackOpenException? fail = failNext;
    failNext = null;
    if (fail != null) throw fail;
  }

  final List<String?> replacedNext = <String?>[];

  @override
  Future<void> replaceNext(
    MusicPlayItem? next, {
    MusicTransition transition = MusicTransition.gapless,
  }) async => replacedNext.add(next?.trackUid);

  @override
  Future<void> play() async => plays++;

  @override
  Future<void> pause() async => pauses++;

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    final Completer<void>? h = holdSeek;
    holdSeek = null;
    if (h != null) await h.future;
  }

  @override
  Future<void> setAbLoop(Duration? a, Duration? b) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async => controller.close();

  @override
  Future<MusicSignalPathSnapshot?> readSignalPath() async => null;

  @override
  Future<List<MusicAudioDevice>> listAudioDevices() async =>
      const <MusicAudioDevice>[];
}

MusicPlayItem _plugin(String id) => MusicPlayItem(
  trackUid: 'p-$id',
  path: musicPluginTrackPath('demo', id),
  title: id,
  durationMs: 240000,
);

bool _isPlugin(MusicPlayItem item) => isMusicPluginPath(item.path);

MusicPlayItem _local(String id) => MusicPlayItem(
  trackUid: 'l-$id',
  path: '/m/$id.flac',
  title: id,
  durationMs: 240000,
);

void main() {
  late _Backend backend;
  late MusicPlayerEngine engine;
  final List<String> started = <String>[];

  setUp(() {
    backend = _Backend();
    started.clear();
    engine = MusicPlayerEngine(backendFactory: () => backend, random: Random(1))
      ..onTrackStarted = (MusicPlayItem i) => started.add(i.trackUid);
  });

  tearDown(() => engine.dispose());

  test('插件曲目换音质：原位重开当前 + 下一首，保留进度与播放态，不再记一次开始播放', () async {
    await engine.playQueue(<MusicPlayItem>[_plugin('a'), _plugin('b')]);
    backend.controller.add(
      const MusicBackendPosition(Duration(seconds: 83), null),
    );
    await engine.reopenCurrent(where: _isPlugin);

    expect(backend.opens, hasLength(2));
    expect(backend.opens.last.uid, 'p-a');
    expect(backend.opens.last.next, 'p-b');
    expect(backend.opens.last.play, isTrue);
    expect(backend.opens.last.startAt, const Duration(seconds: 83));
    expect(engine.position, const Duration(seconds: 83));
    expect(engine.isPlaying, isTrue);
    expect(started, <String>['p-a']);
  });

  test('暂停中换音质：重开后仍是暂停', () async {
    await engine.playQueue(<MusicPlayItem>[_plugin('a')]);
    backend.controller.add(
      const MusicBackendPosition(Duration(seconds: 12), null),
    );
    await engine.pause();
    await engine.reopenCurrent(where: _isPlugin);

    expect(backend.opens.last.play, isFalse);
    expect(backend.opens.last.startAt, const Duration(seconds: 12));
    expect(engine.isPlaying, isFalse);
  });

  // 「正在取流」不是播放意图：取流中按了暂停、或在途的是不出声的打开（队列播完后
  // 拖动的重开），换音质的原位重开都不能替用户播起来。
  test('取流中按了暂停再换音质：重开不出声', () async {
    final Completer<void> hold = backend.hold = Completer<void>();
    unawaited(engine.playQueue(<MusicPlayItem>[_plugin('a')]));
    await Future<void>.delayed(Duration.zero);
    expect(engine.resolving, isTrue);
    await engine.pause();
    final Future<void> reopened = engine.reopenCurrent(where: _isPlugin);
    hold.complete();
    await reopened;

    expect(backend.opens, hasLength(2));
    expect(backend.opens.last.play, isFalse);
    expect(engine.isPlaying, isFalse);
  });

  test('队列播完后拖动（不出声的重开）取流中换音质：重开不出声', () async {
    await engine.playQueue(<MusicPlayItem>[_plugin('a')]);
    backend.controller.add(const MusicBackendCompleted());
    final Completer<void> hold = backend.hold = Completer<void>();
    unawaited(engine.seek(const Duration(seconds: 5)));
    await Future<void>.delayed(Duration.zero);
    expect(engine.resolving, isTrue);
    expect(backend.opens.last.play, isFalse);
    final Future<void> reopened = engine.reopenCurrent(where: _isPlugin);
    hold.complete();
    await reopened;

    expect(backend.opens, hasLength(3));
    expect(backend.opens.last.play, isFalse);
    expect(engine.isPlaying, isFalse);
    expect(backend.plays, 0);
  });

  test('不出声的重开取流中按播放：落定后出声（不丢掉这次播放）', () async {
    await engine.playQueue(<MusicPlayItem>[_plugin('a')]);
    backend.controller.add(const MusicBackendCompleted());
    final Completer<void> hold = backend.hold = Completer<void>();
    final Future<void> seeked = engine.seek(const Duration(seconds: 5));
    await Future<void>.delayed(Duration.zero);
    expect(engine.resolving, isTrue);
    await engine.play();
    hold.complete();
    await seeked;

    expect(backend.plays, 1);
    expect(engine.isPlaying, isTrue);
  });

  // 打开在途时的出声意图只有一份，最新一次按键说了算：先播放后暂停不能在落定后出声。
  test('不出声的重开取流中先按播放再按暂停：落定后不出声', () async {
    await engine.playQueue(<MusicPlayItem>[_plugin('a')]);
    backend.controller.add(const MusicBackendCompleted());
    final Completer<void> hold = backend.hold = Completer<void>();
    final Future<void> seeked = engine.seek(const Duration(seconds: 5));
    await Future<void>.delayed(Duration.zero);
    expect(engine.resolving, isTrue);
    await engine.play();
    await engine.pause();
    hold.complete();
    await seeked;
    await Future<void>.delayed(Duration.zero);

    expect(backend.plays, 0);
    expect(engine.isPlaying, isFalse);
  });

  test('出声的打开取流中先按暂停再按播放：落定后照常出声、不停回暂停', () async {
    final Completer<void> hold = backend.hold = Completer<void>();
    final Future<void> queued = engine.playQueue(<MusicPlayItem>[_plugin('a')]);
    await Future<void>.delayed(Duration.zero);
    expect(engine.resolving, isTrue);
    await engine.pause();
    await engine.play();
    hold.complete();
    await queued;

    expect(backend.opens.single.play, isTrue);
    expect(backend.pauses, 0);
    expect(engine.isPlaying, isTrue);
  });

  // 发 openPair 之前（读断点 / 应用设置）按的跳转直接当起播点：不先从断点 / 原位出一段声
  // 再跳。
  test('打开准备期间按跳转：直接从跳转目标起播，不落定后再跳', () async {
    final Completer<void> settings = backend.holdSettings = Completer<void>();
    final Future<void> queued = engine.playQueue(<MusicPlayItem>[_plugin('a')]);
    await Future<void>.delayed(Duration.zero);
    expect(engine.resolving, isTrue);
    await engine.seek(const Duration(seconds: 30));
    settings.complete();
    await queued;

    expect(backend.opens.single.startAt, const Duration(seconds: 30));
    expect(backend.seeks, isEmpty);
    expect(engine.position, const Duration(seconds: 30));
    expect(engine.restoringResume, isTrue);
  });

  // openPair 在途时才按的跳转落定后补跳；补跳落地前后端报的是起播点的位置，不能覆盖界面
  // 位置、也不能通知监听方（区间试听会把旧起点当成当前位置判播完）。
  test('openPair 在途按跳转：落定后补跳，补跳落地前不收起播点的位置', () async {
    final Completer<void> hold = backend.hold = Completer<void>();
    final Future<void> queued = engine.playQueue(<MusicPlayItem>[_plugin('a')]);
    await Future<void>.delayed(Duration.zero);
    await engine.seek(const Duration(seconds: 30));
    final Completer<void> seekHold = backend.holdSeek = Completer<void>();
    hold.complete();
    await Future<void>.delayed(Duration.zero);
    expect(backend.seeks, <Duration>[const Duration(seconds: 30)]);

    final List<Duration> heard = <Duration>[];
    void listener() => heard.add(engine.position);
    engine.addListener(listener);
    backend.controller.add(
      const MusicBackendPosition(Duration(seconds: 120), null),
    );
    expect(engine.position, const Duration(seconds: 30));
    expect(heard, isEmpty);

    seekHold.complete();
    await queued;
    engine.removeListener(listener);
    expect(engine.position, const Duration(seconds: 30));
    expect(heard, everyElement(const Duration(seconds: 30)));
    backend.controller.add(
      const MusicBackendPosition(Duration(seconds: 31), null),
    );
    expect(engine.position, const Duration(seconds: 31));
  });

  test('补跳在途时用户再跳：以后一次为准，补跳不回写它的目标', () async {
    final Completer<void> hold = backend.hold = Completer<void>();
    final Future<void> queued = engine.playQueue(<MusicPlayItem>[_plugin('a')]);
    await Future<void>.delayed(Duration.zero);
    await engine.seek(const Duration(seconds: 30));
    final Completer<void> seekHold = backend.holdSeek = Completer<void>();
    hold.complete();
    await Future<void>.delayed(Duration.zero);
    await engine.seek(const Duration(seconds: 50));
    seekHold.complete();
    await queued;

    expect(backend.seeks, <Duration>[
      const Duration(seconds: 30),
      const Duration(seconds: 50),
    ]);
    expect(engine.position, const Duration(seconds: 50));
  });

  // 取流期间旧曲已停：从在播状态切歌，到新曲落定前不是「在出声」。
  test('在播时切歌取流中：isPlaying 为假，按暂停后落定仍为假', () async {
    await engine.playQueue(<MusicPlayItem>[_plugin('a'), _plugin('b')]);
    expect(engine.isPlaying, isTrue);
    final Completer<void> hold = backend.hold = Completer<void>();
    final Future<void> skipped = engine.skipNext();
    await Future<void>.delayed(Duration.zero);
    expect(engine.resolving, isTrue);
    expect(engine.isPlaying, isFalse);
    expect(engine.playIntent, isTrue);
    await engine.pause();
    expect(engine.isPlaying, isFalse);
    hold.complete();
    await skipped;

    expect(engine.isPlaying, isFalse);
    expect(engine.playIntent, isFalse);
  });

  test('出声的打开取流中按了暂停：落定后停回暂停', () async {
    final Completer<void> hold = backend.hold = Completer<void>();
    final Future<void> queued = engine.playQueue(<MusicPlayItem>[_plugin('a')]);
    await Future<void>.delayed(Duration.zero);
    await engine.pause();
    hold.complete();
    await queued;

    expect(backend.pauses, 1);
    expect(engine.isPlaying, isFalse);
  });

  test('取流中按了暂停、随后拿不到流：不替用户跳到下一首播起来', () async {
    final Completer<void> hold = backend.hold = Completer<void>();
    backend.failNext = const MusicTrackOpenException(
      MusicBackendFailed('gone', reason: MusicPlaybackFailure.trackUnavailable),
    );
    final Future<void> queued = engine.playQueue(<MusicPlayItem>[
      _plugin('a'),
      _plugin('b'),
    ]);
    await Future<void>.delayed(Duration.zero);
    await engine.pause();
    hold.complete();
    await queued;
    await Future<void>.delayed(Duration.zero);

    expect(backend.opens, hasLength(1));
    expect(engine.current?.trackUid, 'p-a');
    expect(engine.isPlaying, isFalse);
  });

  test('本地文件不重开（重开拿到的是同一份样本）', () async {
    await engine.playQueue(<MusicPlayItem>[_local('a')]);
    await engine.reopenCurrent(where: _isPlugin);
    expect(backend.opens, hasLength(1));
  });

  test('当前是本地文件、预排的下一首是插件曲目：只重排下一首，当前不中断', () async {
    await engine.playQueue(<MusicPlayItem>[_local('a'), _plugin('b')]);
    await engine.reopenCurrent(where: _isPlugin);
    expect(backend.opens, hasLength(1));
    expect(backend.replacedNext, <String?>['p-b']);
    expect(started, <String>['l-a']);
  });

  test('判定没命中的远程曲目（非插件）不重开、也不重排下一首', () async {
    final MusicPlayItem remote = MusicPlayItem(
      trackUid: 'r-a',
      path: 'webdav://host/a.flac',
      title: 'a',
      durationMs: 240000,
    );
    await engine.playQueue(<MusicPlayItem>[remote, _local('b')]);
    await engine.reopenCurrent(where: _isPlugin);
    expect(backend.opens, hasLength(1));
    expect(backend.replacedNext, isEmpty);
  });

  test('不支持起点的后端（托管播放）不重开', () async {
    final _Backend managed = _Backend();
    final MusicPlayerEngine e = MusicPlayerEngine(
      backendFactory: () => managed,
      random: Random(1),
      capabilitiesOf: (MusicPlayItem _) => const MusicBackendCapabilities(
        signalPath: false,
        abLoop: false,
        startAt: false,
      ),
    );
    addTearDown(e.dispose);
    await e.playQueue(<MusicPlayItem>[_plugin('a')]);
    await e.reopenCurrent(where: _isPlugin);
    expect(managed.opens, hasLength(1));
  });

  test('服务器码率上限 → 插件缺省音质档（独立设置之前的旧行为）', () {
    expect(musicPluginQualityForBitrate(0), MusicPluginQuality.lossless);
    expect(musicPluginQualityForBitrate(320), MusicPluginQuality.high);
    expect(musicPluginQualityForBitrate(128), MusicPluginQuality.standard);
  });
}
