/// PR #5467 / BUG-6303：macOS 共享输出 `coreaudio` 打不开时退到 `avfoundation`，由恢复状态机显式
/// 走一级：保住用户选的设备、不静默改到系统默认设备，切独占也不经过「coreaudio 共享」的中间态。
///
/// 用替身 [NativePlayer] 驱动（Windows / Linux 上没有这两个 AO）；真 mpv 的 macOS 行为要在 Mac 上验。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/mpv_music_output_backend.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:media_kit/media_kit.dart';

const String _kFailure = 'Could not open/initialize audio device -> no sound.';

/// 只借状态与各条流；播放器方法都在 [_FakeNative]。
class _Streams extends PlatformPlayer {
  _Streams() : super(configuration: const PlayerConfiguration());
}

/// 记录每一条属性写入与打开；属性读回最后写入的值。
class _FakeNative implements NativePlayer {
  final _Streams _streams = _Streams();

  @override
  PlayerState get state => _streams.state;
  @override
  PlayerStream get stream => _streams.stream;

  final Map<String, String> props = <String, String>{};
  final List<(String, String)> writes = <(String, String)>[];
  final List<bool> opens = <bool>[];

  @override
  final List<Future<void> Function()> onLoadHooks = <Future<void> Function()>[];
  @override
  final List<Future<void> Function()> onUnloadHooks =
      <Future<void> Function()>[];

  @override
  Future<void> setProperty(
    String property,
    String value, {
    bool waitForInitialization = true,
  }) async {
    writes.add((property, value));
    props[property] = value;
  }

  @override
  Future<String> getPropertyAsync(
    String property, {
    bool waitForInitialization = true,
  }) async => props[property] ?? '';

  @override
  Future<void> open(
    Playable playable, {
    bool play = true,
    bool synchronized = true,
  }) async {
    opens.add(play);
    props['playlist-pos'] = '0';
    // 音轨选中后 mpv 的 `aid` 读出编号。
    props['aid'] = '1';
    for (final Future<void> Function() hook in onLoadHooks) {
      await hook();
    }
  }

  /// mpv 报输出打不开（同时取消选中音轨）。
  void failOutput() {
    props['aid'] = 'no';
    // ignore: invalid_use_of_protected_member
    _streams.errorController.add(_kFailure);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

const MusicPlayItem _item = MusicPlayItem(
  trackUid: 'a',
  path: '/m/a.flac',
  title: 'a',
);

MusicOutputSettings _settings({
  String device = 'auto',
  bool exclusive = false,
}) => MusicOutputSettings(
  gapless: true,
  replayGain: MusicReplayGainMode.off,
  audioDevice: device,
  exclusive: exclusive,
);

String _devices(List<String> names) => jsonEncode(<Map<String, String>>[
  for (final String n in names) <String, String>{'name': n, 'description': n},
]);

void main() {
  late _FakeNative native;
  late MpvMusicOutputBackend backend;
  late List<MusicBackendEvent> events;

  setUp(() {
    native = _FakeNative();
    native.props['audio-device-list'] = _devices(<String>[
      'auto',
      'coreaudio/USB-DAC',
      'avfoundation/USB-DAC',
    ]);
    backend = MpvMusicOutputBackend(
      platform: MusicOutputPlatform.macos,
      player: Player(platformPlayer: native),
    );
    events = <MusicBackendEvent>[];
    backend.events.listen(events.add);
  });

  Future<void> fail() async {
    native.failOutput();
    await pumpEventQueue();
  }

  Iterable<MusicOutputFallbackReason> notices() => events
      .whereType<MusicBackendOutputFallback>()
      .map((MusicBackendOutputFallback e) => e.reason);

  test('默认设备：coreaudio 打不开换 avfoundation 重开，不提示', () async {
    await backend.applySettings(_settings());
    await backend.openPair(_item, null, play: true);
    expect(native.props['ao'], 'coreaudio');
    await fail();
    expect(native.props['ao'], 'avfoundation');
    expect(native.props['audio-device'], 'auto');
    expect(native.opens, <bool>[true, true]);
    expect(notices(), isEmpty);
    expect(events.whereType<MusicBackendFailed>(), isEmpty);
    // 两个都打不开才算播放失败，不再循环。
    await fail();
    expect(native.opens, hasLength(2));
    expect(events.whereType<MusicBackendFailed>(), hasLength(1));
  });

  test('选了设备且设备还在：换 AO 不换设备，不提示', () async {
    await backend.applySettings(_settings(device: 'coreaudio/USB-DAC'));
    await backend.openPair(_item, null, play: true);
    await fail();
    expect(native.props['ao'], 'avfoundation');
    expect(native.props['audio-device'], 'avfoundation/USB-DAC');
    expect(notices(), isEmpty);
  });

  test('选的设备已拔掉：提示设备不可用，再从 coreaudio 试默认设备', () async {
    native.props['audio-device-list'] = _devices(<String>['auto']);
    await backend.applySettings(_settings(device: 'coreaudio/USB-DAC'));
    await backend.openPair(_item, null, play: true);
    await fail();
    expect(notices(), <MusicOutputFallbackReason>[
      MusicOutputFallbackReason.deviceUnavailable,
    ]);
    expect(native.props['ao'], 'coreaudio');
    expect(native.props['audio-device'], 'auto');
    await fail();
    expect(native.props['ao'], 'avfoundation');
    expect(notices(), hasLength(1));
  });

  test('avfoundation 播放中开独占：三项写完之前不开设备', () async {
    await backend.applySettings(_settings(device: 'coreaudio/USB-DAC'));
    await backend.openPair(_item, null, play: true);
    await fail();
    native.writes.clear();
    await backend.applySettings(
      _settings(device: 'coreaudio/USB-DAC', exclusive: true),
    );
    final List<(String, String)> route = <(String, String)>[
      for (final (String, String) w in native.writes)
        if (w.$1 == 'ao' ||
            w.$1.startsWith('audio-') ||
            w.$1 == 'file-local-options/aid')
          w,
    ];
    expect(route.first, ('file-local-options/aid', 'no'));
    expect(route.last, ('file-local-options/aid', 'auto'));
    expect(route.sublist(1, route.length - 1).toSet(), <(String, String)>{
      ('ao', 'coreaudio'),
      ('audio-exclusive', 'yes'),
      ('audio-device', 'coreaudio/USB-DAC'),
    });
    expect(notices(), isEmpty);
    // 独占真的打不开：提示并回到共享，仍用 avfoundation 与原设备。
    await fail();
    expect(notices(), <MusicOutputFallbackReason>[
      MusicOutputFallbackReason.exclusiveUnavailable,
    ]);
    expect(native.props['ao'], 'avfoundation');
    expect(native.props['audio-exclusive'], 'no');
    expect(native.props['audio-device'], 'avfoundation/USB-DAC');
  });

  test('换设备：重新从 coreaudio 试起', () async {
    await backend.applySettings(_settings());
    await backend.openPair(_item, null, play: true);
    await fail();
    await backend.applySettings(_settings(device: 'coreaudio/USB-DAC'));
    expect(native.props['ao'], 'coreaudio');
    expect(native.props['audio-device'], 'coreaudio/USB-DAC');
  });

  test('预载 / 断点续播：重开后仍不出声、从断点开始', () async {
    await backend.applySettings(_settings());
    await backend.openPair(
      _item,
      null,
      play: false,
      startAt: const Duration(seconds: 90),
    );
    native.writes.clear();
    await fail();
    expect(native.opens, <bool>[false, false]);
    expect(
      native.writes,
      contains(('file-local-options/start', '90.000000000')),
    );
  });

  test('用户选的就是 avfoundation 设备：AO 跟着设备走，独占仍回 coreaudio', () {
    Map<String, String> of({required bool exclusive}) => musicMpvProperties(
      _settings(device: 'avfoundation/USB-DAC', exclusive: exclusive),
      platform: MusicOutputPlatform.macos,
    );
    expect(of(exclusive: false)['ao'], 'avfoundation');
    expect(of(exclusive: false)['audio-device'], 'avfoundation/USB-DAC');
    expect(of(exclusive: true)['ao'], 'coreaudio');
    expect(of(exclusive: true)['audio-device'], 'coreaudio/USB-DAC');
  });

  test('其他平台不受影响：指定设备失败直接退默认设备', () {
    expect(
      musicOutputRecoveryOf(
        platform: MusicOutputPlatform.windows,
        exclusive: false,
        device: 'wasapi/{1}',
        avfoundation: false,
        devices: const <MusicAudioDevice>[],
      ),
      MusicOutputRecovery.defaultDevice,
    );
    expect(
      musicOutputRecoveryOf(
        platform: MusicOutputPlatform.windows,
        exclusive: false,
        device: 'auto',
        avfoundation: false,
        devices: const <MusicAudioDevice>[],
      ),
      MusicOutputRecovery.fail,
    );
  });
}
