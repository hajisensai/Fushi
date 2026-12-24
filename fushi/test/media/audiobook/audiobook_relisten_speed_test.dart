import 'dart:async';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_speed_slider.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import '../../helpers/best_known_position.dart';
import '../../helpers/fake_just_audio.dart';

// 没听清往回跳：先用 1× 重听，听回跳走之前的位置再恢复用户的倍速。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<({AudiobookPlayerController c, List<double> persisted})> open({
    double speed = 1.95,
    bool enabled = true,
  }) async {
    final AudiobookPlayerController c = await loadFakeAudiobookController(
      initialPositionMs: 600000,
      duration: const Duration(minutes: 40),
    );
    addTearDown(c.dispose);
    await c.setSpeed(speed);
    final List<double> persisted = <double>[];
    c.onSpeedPersist = (double v) async => persisted.add(v);
    c.relistenAtNormalSpeed = () => enabled;
    // 真正播起来：位置回报在走，「一降速就被当成已听回来」这类时序错误才测得到。
    unawaited(c.play());
    await Future<void>.delayed(const Duration(milliseconds: 100));
    addTearDown(c.pause);
    return (c: c, persisted: persisted);
  }

  AudioCue cueAt(int startMs) => AudioCue()
    ..bookKey = 'book'
    ..chapterHref = ''
    ..sentenceIndex = 0
    ..textFragmentId = ''
    ..text = 'x'
    ..startMs = startMs
    ..endMs = startMs + 2000
    ..audioFileIndex = 0;

  group('每一种往回跳都用原速', () {
    final Map<String, Future<void> Function(AudiobookPlayerController)> jumps =
        <String, Future<void> Function(AudiobookPlayerController)>{
          '拖全书进度条': (AudiobookPlayerController c) => c.seekGlobalMs(590000),
          '系统媒体控件拖动': (AudiobookPlayerController c) => c.seekMs(590000),
          '点前面的句子 / 上一句': (AudiobookPlayerController c) =>
              c.skipToCue(cueAt(590000)),
        };
    jumps.forEach((
      String name,
      Future<void> Function(AudiobookPlayerController) jump,
    ) {
      test(name, () async {
        final (:AudiobookPlayerController c, :List<double> persisted) =
            await open();
        await jump(c);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(c.actualSpeed, 1.0);
        expect(persisted, isEmpty, reason: '重听的 1× 不能盖掉用户存的倍速');
      });
    });

    test('后退按钮（步进）', () async {
      final (:AudiobookPlayerController c, persisted: _) = await open();
      await c.seekRelative(-10);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(c.actualSpeed, 1.0);
    });
  });

  test('播回跳走之前的位置：自动恢复倍速', () async {
    final (:AudiobookPlayerController c, :List<double> persisted) =
        await open();
    final int from = bestKnownMs(c.globalPosition)!;
    await c.seekGlobalMs(from - 1000);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(c.actualSpeed, 1.0, reason: '还没听回原处');
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(c.actualSpeed, 1.95);
    expect(bestKnownMs(c.globalPosition)!, greaterThanOrEqualTo(from));
    expect(persisted, isEmpty);
  });

  test('连着往回跳：终点仍是第一次跳走的位置；重听中快进不过终点继续重听', () async {
    final (:AudiobookPlayerController c, persisted: _) = await open();
    await c.seekGlobalMs(590000);
    await c.seekGlobalMs(580000);
    await c.seekGlobalMs(595000);
    expect(c.actualSpeed, 1.0);
    await c.seekGlobalMs(601000);
    expect(c.actualSpeed, 1.95, reason: '越过终点，重听结束');
  });

  test('往回跳得远（达到跳转距离）是换地方听，不降速；重听中跳远也恢复', () async {
    final (:AudiobookPlayerController c, persisted: _) = await open();
    await c.seekGlobalMs(590000);
    expect(c.actualSpeed, 1.0);
    await c.seekGlobalMs(100000);
    expect(c.actualSpeed, 1.95);
    await c.seekGlobalMs(0);
    expect(c.actualSpeed, 1.0, reason: '离新出发点只有 100 秒');
  });

  test('往前跳、开关关闭、本来就慢于原速：都不动倍速', () async {
    final (:AudiobookPlayerController c, persisted: _) = await open();
    await c.seekGlobalMs(610000);
    expect(c.actualSpeed, 1.95);

    final off = await open(enabled: false);
    await off.c.seekGlobalMs(590000);
    expect(off.c.actualSpeed, 1.95);

    final slow = await open(speed: 0.75);
    await slow.c.seekGlobalMs(590000);
    expect(slow.c.actualSpeed, 0.75);
  });

  test('重听中自己调倍速：以用户的为准并落库，之后不再改动', () async {
    final (:AudiobookPlayerController c, :List<double> persisted) =
        await open();
    await c.seekGlobalMs(590000);
    // 选的正好是此刻实际的 1×，也是对存着的 1.95× 的改动，必须落库。
    await c.setSpeed(1);
    expect(persisted, <double>[1]);
    await c.seekGlobalMs(601000);
    expect(c.actualSpeed, 1.0);
  });

  test('自动回跳（查词后从句首重播）不降速；正在重听的不受影响', () async {
    final (:AudiobookPlayerController c, persisted: _) = await open();
    await c.skipToCue(cueAt(590000), automatic: true);
    expect(c.actualSpeed, 1.95);
    await c.seekGlobalMs(589000, automatic: true);
    expect(c.actualSpeed, 1.95);

    // 主动往回跳进了重听，这时查词重播：继续按原速，听到原来的终点才恢复。
    await c.seekGlobalMs(585000);
    expect(c.actualSpeed, 1.0);
    await c.skipToCue(cueAt(583000), automatic: true);
    expect(c.actualSpeed, 1.0);
    await c.seekGlobalMs(601000);
    expect(c.actualSpeed, 1.95);
  });

  test('悬浮字幕查词关掉后的从句首重播不降速', () async {
    final (:AudiobookPlayerController c, persisted: _) = await open();
    c.holdForFloatingLyricLookup(pause: true);
    await c.releaseFloatingLyricLookup(restartAt: cueAt(590000));
    expect(bestKnownMs(c.globalPosition)!, lessThan(600000));
    expect(c.actualSpeed, 1.95);
  });

  test('重听期间用户选定的倍速不变：步进从它起算、落库的也是它', () async {
    final (:AudiobookPlayerController c, :List<double> persisted) =
        await open();
    await c.seekGlobalMs(590000);
    expect(c.actualSpeed, 1.0);
    expect(c.selectedSpeed, 1.95);
    // 加速快捷键：在选定倍速上加 0.1，不是在临时的 1× 上。
    await c.setSpeed(AudiobookSpeedSlider.snap(c.selectedSpeed + 0.1));
    expect(persisted, <double>[2.05]);
    expect(c.actualSpeed, 2.05);
    expect(c.selectedSpeed, 2.05);
  });

  test('重听中关掉开关：下一次位置回报就恢复倍速', () async {
    bool enabled = true;
    final (:AudiobookPlayerController c, persisted: _) = await open();
    c.relistenAtNormalSpeed = () => enabled;
    await c.seekGlobalMs(590000);
    expect(c.actualSpeed, 1.0);
    enabled = false;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(c.actualSpeed, 1.95);
  });

  test('快捷键 / 播放键暂停再续播：倍速不变', () async {
    // 开关开着也不该动：暂停不是往回跳。
    final (:AudiobookPlayerController c, :List<double> persisted) =
        await open();
    await c.togglePlayPause();
    expect(c.isPlaying, isFalse);
    expect(c.actualSpeed, 1.95);
    unawaited(c.togglePlayPause());
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(c.isPlaying, isTrue);
    expect(c.actualSpeed, 1.95);
    expect(persisted, isEmpty);
  });

  test('开关关着：往回跳之后暂停再续播，倍速一直不变', () async {
    final (:AudiobookPlayerController c, persisted: _) = await open(
      enabled: false,
    );
    await c.skipToCue(cueAt(590000));
    expect(c.actualSpeed, 1.95);
    await c.togglePlayPause();
    unawaited(c.togglePlayPause());
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(c.isPlaying, isTrue);
    expect(c.actualSpeed, 1.95);
  });

  test('暂停后点当前句续播不算重听；点更早的句子算', () async {
    final (:AudiobookPlayerController c, persisted: _) = await open();
    final AudioCue earlier = cueAt(590000);
    final AudioCue current = cueAt(599000)
      ..sentenceIndex = 1
      ..endMs = 640000;
    c.setChapterCues(<AudioCue>[earlier, current]);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(c.currentCue?.startMs, 599000);
    await c.pause();
    await c.playCueAndContinue(current);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(c.isPlaying, isTrue);
    expect(bestKnownMs(c.globalPosition)!, lessThan(600000));
    expect(c.actualSpeed, 1.95);

    await c.pause();
    await c.playCueAndContinue(earlier);
    expect(c.actualSpeed, 1.0);
  });

  test('偏好默认关，写入跨 reload 持久化', () async {
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    addTearDown(db.close);
    final PreferencesRepository repo = PreferencesRepository(db);
    await repo.loadFromDb();
    expect(repo.audiobookRelistenNormalSpeed, isFalse);
    await repo.setAudiobookRelistenNormalSpeed(value: true);
    final PreferencesRepository reloaded = PreferencesRepository(db);
    await reloaded.loadFromDb();
    expect(reloaded.audiobookRelistenNormalSpeed, isTrue);
  });
}
