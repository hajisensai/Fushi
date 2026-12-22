// 反馈 L07-XukxxG：iOS 播放单词发音 / 复习卡音频时压低其他 app 的声音，播完或中断后恢复。
// 这里用假播放器 + 假系统会话跑 DesktopAudioPlayback 的真实状态机；真实 AVAudioSession 的
// 压低 / 恢复只能在 iOS 真机上听。
import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/lookup_audio_playback.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';
import 'package:fushi/src/settings/setting_applicability.dart';
import 'package:fushi/src/srs/srs_card_autoplay.dart';
import 'package:fushi/src/utils/misc/desktop_audio_playback.dart';
import 'package:fushi/src/utils/misc/learning_audio_ducking.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/media_playback_activity.dart';
import 'package:just_audio/just_audio.dart';

class _Prefs extends Fake implements PrefStore {}

/// 原生（AVPlayer）语义的假播放器；真播放器的 `play()` 激活会话，这里也记一笔。
class _Player implements AudioPlayer {
  _Player(this.log);

  final List<String> log;
  final StreamController<PlayerState> _states =
      StreamController<PlayerState>.broadcast(sync: true);
  PlayerState _state = PlayerState(false, ProcessingState.idle);
  bool failLoad = false;

  void emit(bool playing, ProcessingState state) {
    _state = PlayerState(playing, state);
    _states.add(_state);
  }

  void finish() => emit(true, ProcessingState.completed);

  /// 系统打断（来电）：just_audio 收到打断事件后暂停。
  void interrupt() => emit(false, ProcessingState.ready);

  @override
  Stream<PlayerState> get playerStateStream => Stream<PlayerState>.multi((
    MultiStreamController<PlayerState> c,
  ) {
    c.add(_state);
    final StreamSubscription<PlayerState> sub = _states.stream.listen(c.add);
    c.onCancel = sub.cancel;
  });

  @override
  Future<void> stop() async {
    if (_state.playing) log.add('player.stop');
    emit(false, ProcessingState.idle);
  }

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Future<Duration?> setFilePath(
    String filePath, {
    Duration? initialPosition,
    bool preload = true,
    dynamic tag,
  }) async {
    if (failLoad) throw StateError('unsupported codec');
    emit(false, ProcessingState.ready);
    return const Duration(seconds: 1);
  }

  @override
  Future<void> play() {
    log.add('play');
    // rxdart 的状态流晚一拍才更新：开播瞬间订阅者先看到旧的「没在播」。
    scheduleMicrotask(() => emit(true, ProcessingState.ready));
    return Completer<void>().future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements DuckingAudioSession {
  _Session(this.log);

  final List<String> log;
  AudioSessionConfiguration? current;
  bool failDeactivate = false;

  @override
  Future<AudioSessionConfiguration?> configuration() async => current;

  @override
  Future<void> configure(AudioSessionConfiguration configuration) async {
    // 真插件把配置经通道广播回来，之后读到的是反序列化出来的另一个实例。
    current = AudioSessionConfiguration.fromJson(configuration.toJson());
    log.add(
      configuration.avAudioSessionCategoryOptions ==
              AVAudioSessionCategoryOptions.duckOthers
          ? 'configure:duck'
          : 'configure:${configuration.avAudioSessionMode?.index}',
    );
  }

  @override
  Future<void> deactivate() async {
    log.add('deactivate');
    if (failDeactivate) throw StateError('busy');
  }
}

const AudioSessionConfiguration _spoken = AudioSessionConfiguration.speech();

void main() {
  late List<String> log;
  late _Player player;
  late _Session session;
  late bool enabled;
  late bool mediaActive;

  void install({bool playerHandlesSession = true}) {
    DesktopAudioPlayback.debugReset(
      player: player,
      playFutureSpansPlayback: true,
      playerHandlesSession: playerHandlesSession,
      ducking: LearningAudioDucking(
        session: session,
        enabled: () => enabled,
        appMediaActive: () => mediaActive,
      ),
    );
  }

  setUp(() {
    log = <String>[];
    player = _Player(log);
    session = _Session(log);
    enabled = true;
    mediaActive = false;
    install();
  });

  String restored(AudioSessionConfiguration c) =>
      'configure:${c.avAudioSessionMode?.index}';

  test('播完：先停播放器，再停用会话让别家恢复，最后还原原配置', () async {
    session.current = _spoken;
    final Future<bool> done = DesktopAudioPlayback.playFileToEnd(
      'a.mp3',
      learning: true,
    );
    await pumpEventQueue();
    expect(log, <String>['configure:duck', 'play'], reason: '还在播，保持压低');
    player.finish();
    expect(await done, isTrue);
    await pumpEventQueue();
    expect(log.sublist(2), <String>[
      'player.stop',
      'deactivate',
      restored(_spoken),
    ]);
  });

  test('从没配置过会话：还原成 audio_session 的缺省配置', () async {
    await DesktopAudioPlayback.playFile('a.mp3', learning: true);
    await pumpEventQueue();
    player.finish();
    await pumpEventQueue();
    expect(log.last, restored(const AudioSessionConfiguration.music()));
  });

  test('系统打断（来电）与主动 stop 都恢复', () async {
    await DesktopAudioPlayback.playFile('a.mp3', learning: true);
    await pumpEventQueue();
    player.interrupt();
    await pumpEventQueue();
    expect(log.where((String e) => e == 'deactivate'), hasLength(1));

    log.clear();
    await DesktopAudioPlayback.playFile('b.mp3', learning: true);
    await pumpEventQueue();
    await DesktopAudioPlayback.stop();
    expect(log, contains('deactivate'));
    await pumpEventQueue();
    expect(log.where((String e) => e == 'deactivate'), hasLength(1));
  });

  test('下一段顶掉上一段：压低不松开，只在最后一段播完恢复一次', () async {
    await DesktopAudioPlayback.playFile('a.mp3', learning: true);
    await pumpEventQueue();
    await DesktopAudioPlayback.playFile('b.mp3', learning: true);
    await pumpEventQueue();
    expect(log, isNot(contains('deactivate')));
    player.finish();
    await pumpEventQueue();
    expect(log.where((String e) => e == 'configure:duck'), hasLength(1));
    expect(log.where((String e) => e == 'deactivate'), hasLength(1));
  });

  test('加载失败不留下压低', () async {
    await DesktopAudioPlayback.playFile('a.mp3', learning: true);
    await pumpEventQueue();
    player.failLoad = true;
    expect(
      await DesktopAudioPlayback.playFile('b.opus', learning: true),
      isFalse,
    );
    expect(log, contains('deactivate'));
  });

  test('停用会话报「正忙」也照样还原配置', () async {
    session
      ..current = _spoken
      ..failDeactivate = true;
    await DesktopAudioPlayback.playFile('a.mp3', learning: true);
    await pumpEventQueue();
    player.finish();
    await pumpEventQueue();
    expect(log.last, restored(_spoken));
  });

  test('关着 / 不是学习语音 / Android / app 内有媒体在播：不碰会话', () async {
    Future<void> playOnce({required bool learning}) async {
      await DesktopAudioPlayback.playFile('a.mp3', learning: learning);
      await pumpEventQueue();
      player.finish();
      await pumpEventQueue();
      expect(log, <String>['play']);
      log.clear();
      player.emit(false, ProcessingState.idle);
    }

    enabled = false;
    await playOnce(learning: true);
    enabled = true;
    await playOnce(learning: false);
    mediaActive = true;
    await playOnce(learning: true);
    mediaActive = false;
    install(playerHandlesSession: false);
    await playOnce(learning: true);
  });

  test('压低期间有声书 / 视频开播：不停用共用会话', () async {
    session.current = _spoken;
    await DesktopAudioPlayback.playFile('a.mp3', learning: true);
    await pumpEventQueue();
    mediaActive = true;
    player.finish();
    await pumpEventQueue();
    expect(log, isNot(contains('deactivate')));
    expect(log.last, restored(_spoken));
  });

  test('压低期间别的媒体重新配置了会话：不停用也不盖回旧配置', () async {
    await DesktopAudioPlayback.playFile('a.mp3', learning: true);
    await pumpEventQueue();
    await session.configure(_spoken);
    log.clear();
    player.finish();
    await pumpEventQueue();
    expect(log, <String>['player.stop']);
  });

  test('缺省的「app 内媒体」判据就是 MediaPlaybackActivity', () {
    MediaPlaybackActivity.instance.debugReset();
    addTearDown(MediaPlaybackActivity.instance.debugReset);
    final LearningAudioDucking ducking = LearningAudioDucking(
      session: session,
      enabled: () => true,
    );
    expect(ducking.wanted, isTrue);
    final void Function() end = MediaPlaybackActivity.instance.begin();
    expect(ducking.wanted, isFalse);
    end();
    expect(ducking.wanted, isTrue);
  });

  test('复习卡一组音频：段与段之间不松开，整组播完恢复一次', () async {
    final SrsCardAudioSequencer sequencer = SrsCardAudioSequencer(
      _PlaybackOutput(),
      onPlayingChanged: (bool playing) =>
          DesktopAudioPlayback.holdLearningSequence(log, active: playing),
    );
    final Future<void> done = sequencer.play(<String>['a', 'b']);
    await pumpEventQueue();
    player.finish();
    await pumpEventQueue();
    expect(log.where((String e) => e == 'play'), hasLength(2));
    expect(log, isNot(contains('deactivate')));
    player.finish();
    await done;
    await pumpEventQueue();
    expect(log.where((String e) => e == 'configure:duck'), hasLength(1));
    expect(log.where((String e) => e == 'deactivate'), hasLength(1));

    // 换卡取消到一半的序列也恢复。
    log.clear();
    unawaited(sequencer.play(<String>['a', 'b']));
    await pumpEventQueue();
    await sequencer.cancel();
    await pumpEventQueue();
    expect(log.where((String e) => e == 'deactivate'), hasLength(1));
    expect(log.where((String e) => e == 'play'), hasLength(1));
  });

  group('开关', () {
    tearDown(() {
      debugHostPlatformOverride = null;
      learningAudioDuckingEnabledReader = () => false;
    });

    test('默认关，只在 iOS 起作用', () {
      expect(kLearningAudioDuckOthersPref.defaultValue, isFalse);
      final SettingApplicabilityInputs inputs = SettingApplicabilityInputs(
        modules: const ModuleVisibility(<ModuleId>{}),
        prefs: _Prefs(),
      );
      for (final HostPlatform platform in HostPlatform.values) {
        debugHostPlatformOverride = platform;
        expect(effectiveLearningAudioDucking(inputs, true), platform.isIOS);
        expect(effectiveLearningAudioDucking(inputs, false), isFalse);
      }
    });

    test('开着时单词音频走宿主播放器；播不了的编码退回弹窗 <audio>', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      await db.prefsCore.load();
      MediaSource.setDatabase(db);

      expect(lookupWordAudioPlaysNatively, isFalse);
      learningAudioDuckingEnabledReader = () => true;
      expect(lookupWordAudioPlaysNatively, isTrue);

      final List<String> web = <String>[];
      Future<bool> playInWebView(String url) async {
        web.add(url);
        return true;
      }

      // setUrl 在假播放器上未实现 = 宿主播放失败。
      expect(
        await playResolvedLookupAudio(
          'https://h/a.opus',
          label: 'x',
          playInWebView: playInWebView,
        ),
        isTrue,
      );
      expect(web, <String>['https://h/a.opus']);

      // 解析 / 加载途中用户关了弹窗（stop）：退路也不许再出声。
      final Future<bool> stopped = playResolvedLookupAudio(
        'https://h/b.opus',
        label: 'x',
        playInWebView: playInWebView,
      );
      await DesktopAudioPlayback.stop();
      expect(await stopped, isFalse);
      expect(web, hasLength(1));
    });
  });
}

class _PlaybackOutput implements SrsCardAudioOutput {
  @override
  Future<String?> resolve(String name) async {
    await Future<void>.delayed(Duration.zero);
    return name;
  }

  @override
  Future<bool> playToEnd(String path) =>
      DesktopAudioPlayback.playFileToEnd(path, learning: true);

  @override
  Future<void> stop() => DesktopAudioPlayback.stop();
}
