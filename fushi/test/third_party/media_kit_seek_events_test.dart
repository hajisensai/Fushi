import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit/native_seek.dart';

/// 架构重构 H4：media_kit 补丁 `NativePlayer.seekEvents` 的真 libmpv 行为。
///
/// 「这次 seek 落地了没有」原先只能从 125ms 轮询到的位置去猜（四套拍数守卫）。libmpv
/// 其实在播放器自己的事件队列里按序给了：seek 命令的回执、`MPV_EVENT_SEEK`、
/// `MPV_EVENT_PLAYBACK_RESTART`；media_kit 收到后丢掉了。补丁把它们归到各条绝对 seek
/// 命令上（[NativeSeekPipeline]），这里用真 libmpv 钉住 [SeekTracker] 依赖的几条事实：
///
/// 1. 播放中 seek：落地事件带着这次 seek 的目标，落点就在目标附近；
/// 2. **暂停中** seek 同样有落地事件（BUG-3488：暂停时位置不推进，轮询永远等不到）；
/// 3. 连发多次 seek：最后那次的落地事件一定在它自己的命令被受理之后才来，中途不会
///    拿前一次 seek 的落地冒充（BUG-2731 / BUG-378）；
/// 4. 没有文件时 seek：收到失败事件，而不是永远等不到（BUG-179）；
/// 5. 载入文件本身的那次重启不带目标（恢复进度靠 `start` 选项，不靠 seek）；
/// 6. 每条绝对 seek 恰好收场一次：被合并进后一条（带不带身份都算）的报顶替。
///
/// 需要真实 libmpv：`FUSHI_TEST_LIBMPV` 指向 libmpv-2.dll，或先构建 Windows Debug。
String? _libmpvPath() {
  final String? override = Platform.environment['FUSHI_TEST_LIBMPV'];
  final String path = override ?? 'build/windows/x64/runner/Debug/libmpv-2.dll';
  return File(path).existsSync() ? File(path).absolute.path : null;
}

/// 30 秒、每秒一个关键帧的本地测试片。
Future<File> _makeClip(Directory dir) async {
  final String out = '${dir.path}${Platform.pathSeparator}seek_probe.mp4';
  final FfmpegRunResult r = await resolveFfmpegBackend().run(<String>[
    '-y',
    '-f',
    'lavfi',
    '-i',
    'testsrc=size=320x240:rate=30',
    '-t',
    '30',
    '-g',
    '30',
    '-c:v',
    'mpeg4',
    out,
  ], const Duration(seconds: 60));
  if (!r.isSuccess) throw StateError('ffmpeg failed: ${r.failureSummary}');
  return File(out);
}

Future<bool> _waitFor(bool Function() condition, {int seconds = 40}) async {
  final Stopwatch sw = Stopwatch()..start();
  while (!condition()) {
    if (sw.elapsed > Duration(seconds: seconds)) return false;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  return true;
}

class _Probe {
  _Probe(this.player) : native = player.platform {
    _sub = (native.seekEvents as Stream<NativeSeekEvent>).listen(events.add);
  }

  final Player player;
  final dynamic native;
  final List<NativeSeekEvent> events = <NativeSeekEvent>[];
  late final StreamSubscription<NativeSeekEvent> _sub;

  Iterable<NativeSeekEvent> landedAt(int targetMs) => events.where(
    (NativeSeekEvent e) =>
        e.phase == NativeSeekPhase.landed && e.targetMs == targetMs,
  );

  Future<void> open(File clip, {required bool paused}) async {
    await native.setProperty('vo', 'null');
    await native.setProperty('ao', 'null');
    await native.setProperty('vid', 'auto');
    await native.setProperty('pause', paused ? 'yes' : 'no');
    await native.command(<String>['loadfile', clip.absolute.path]);
    expect(
      await _waitFor(
        () => events.any(
          (NativeSeekEvent e) =>
              e.phase == NativeSeekPhase.landed && e.targetMs == null,
        ),
      ),
      isTrue,
      reason: '载入文件后应有一次不带目标的重启事件: $events',
    );
  }

  Future<void> dispose() async {
    await _sub.cancel();
    await player.dispose();
  }
}

void main() {
  final String? libmpv = _libmpvPath();
  late Directory dir;
  late File clip;

  setUpAll(() async {
    if (libmpv == null) return;
    MediaKit.ensureInitialized(libmpv: libmpv);
    dir = Directory.systemTemp.createTempSync('fushi_seek_events_');
    clip = await _makeClip(dir);
  });

  tearDownAll(() {
    if (libmpv == null) return;
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // libmpv may still hold the clip for a moment after dispose.
    }
  });

  test(
    'playing: a seek lands with its own target, near the target',
    () async {
      final _Probe probe = _Probe(Player());
      try {
        await probe.open(clip, paused: false);
        probe.events.clear();
        await probe.player.seek(const Duration(seconds: 12));
        expect(
          await _waitFor(() => probe.landedAt(12000).isNotEmpty),
          isTrue,
          reason: 'events: ${probe.events}',
        );
        final NativeSeekEvent landed = probe.landedAt(12000).first;
        expect(landed.positionMs, isNotNull);
        expect(landed.positionMs, inInclusiveRange(11000, 13000));
        expect(
          probe.events.where(
            (NativeSeekEvent e) => e.phase == NativeSeekPhase.failed,
          ),
          isEmpty,
        );
      } finally {
        await probe.dispose();
      }
    },
    skip: libmpv == null
        ? 'needs libmpv (FUSHI_TEST_LIBMPV or a Windows Debug build)'
        : false,
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test(
    'identity: events carry the tag claimed by that seek call, not the target',
    () async {
      final _Probe probe = _Probe(Player());
      try {
        await probe.open(clip, paused: true);
        probe.events.clear();
        // 两次请求要同一个位置：靠目标毫秒数分不出谁是谁，身份分得出。
        final Object first = Object();
        probe.native.tagNextSeek(first);
        await probe.player.seek(const Duration(seconds: 12));
        expect(
          await _waitFor(() => probe.landedAt(12000).isNotEmpty),
          isTrue,
          reason: 'events: ${probe.events}',
        );
        final NativeSeekEvent a = probe.landedAt(12000).single;
        expect(a.tag, same(first));
        expect(a.serial, isNotNull);

        probe.events.clear();
        // 没认领的 seek（进度条拖动途中的直发）：不带身份，也不会捡到上一次的。
        await probe.player.seek(const Duration(seconds: 12));
        expect(
          await _waitFor(() => probe.landedAt(12000).isNotEmpty),
          isTrue,
          reason: 'events: ${probe.events}',
        );
        final NativeSeekEvent b = probe.landedAt(12000).single;
        expect(b.tag, isNull);
        expect(b.serial, greaterThan(a.serial!));

        probe.events.clear();
        // 在途时换文件：旧命令报失败，带的是旧命令自己的身份。
        final Object third = Object();
        probe.native.tagNextSeek(third);
        final Future<void> sent = probe.player.seek(
          const Duration(seconds: 20),
        );
        await probe.native.command(<String>['loadfile', clip.absolute.path]);
        await sent;
        expect(
          await _waitFor(
            () => probe.events.any(
              (NativeSeekEvent e) => identical(e.tag, third),
            ),
          ),
          isTrue,
          reason: 'events: ${probe.events}',
        );
        expect(
          probe.events.where(
            (NativeSeekEvent e) => e.tag != null && !identical(e.tag, third),
          ),
          isEmpty,
          reason: '别的请求的身份不该出现: ${probe.events}',
        );
      } finally {
        await probe.dispose();
      }
    },
    skip: libmpv == null
        ? 'needs libmpv (FUSHI_TEST_LIBMPV or a Windows Debug build)'
        : false,
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test(
    'tagged seek followed by an untagged one: each command settles exactly once',
    () async {
      // 复审 must-fix：进度条拖动途中的直发 seek、回前台重建解码链都不带身份。libmpv
      // 把排队的 seek 合并后只为最后一条发 RESTART；更早那条带身份的命令必须照样收场
      // （顶替），否则 SeekTracker 里它的记录永远在途。
      final _Probe probe = _Probe(Player());
      try {
        await probe.open(clip, paused: false);
        for (int round = 0; round < 5; round++) {
          probe.events.clear();
          final Object tagged = Object();
          probe.native.tagNextSeek(tagged);
          final List<Future<void>> sent = <Future<void>>[
            probe.player.seek(const Duration(seconds: 6)),
            probe.player.seek(Duration(seconds: 18 + round)),
          ];
          final int last = (18 + round) * 1000;
          expect(
            await _waitFor(() => probe.landedAt(last).isNotEmpty),
            isTrue,
            reason: 'round $round events: ${probe.events}',
          );
          await Future.wait(sent);
          final List<NativeSeekEvent> ofTagged = probe.events
              .where((NativeSeekEvent e) => identical(e.tag, tagged))
              .toList();
          expect(
            ofTagged,
            hasLength(1),
            reason: 'round $round: 带身份的那条恰好收场一次: ${probe.events}',
          );
          expect(
            ofTagged.single.phase,
            anyOf(NativeSeekPhase.landed, NativeSeekPhase.superseded),
          );
          expect(probe.landedAt(last).single.tag, isNull);
        }
      } finally {
        await probe.dispose();
      }
    },
    skip: libmpv == null
        ? 'needs libmpv (FUSHI_TEST_LIBMPV or a Windows Debug build)'
        : false,
    timeout: const Timeout(Duration(seconds: 120)),
  );

  test(
    'paused: a seek still lands (BUG-3488), position stays at the target',
    () async {
      final _Probe probe = _Probe(Player());
      try {
        await probe.open(clip, paused: true);
        probe.events.clear();
        await probe.player.seek(const Duration(seconds: 20));
        expect(
          await _waitFor(() => probe.landedAt(20000).isNotEmpty),
          isTrue,
          reason: 'events: ${probe.events}',
        );
        expect(
          probe.landedAt(20000).first.positionMs,
          inInclusiveRange(19000, 21000),
        );
        expect(await probe.native.getPropertyAsync('pause'), 'yes');
        // 往回跳也一样（旧判据在往回跳时会把跳转前的旧位置误判成落地，BUG-3313）。
        probe.events.clear();
        await probe.player.seek(const Duration(seconds: 4));
        expect(await _waitFor(() => probe.landedAt(4000).isNotEmpty), isTrue);
        expect(
          probe.landedAt(4000).first.positionMs,
          inInclusiveRange(3000, 5000),
        );
      } finally {
        await probe.dispose();
      }
    },
    skip: libmpv == null
        ? 'needs libmpv (FUSHI_TEST_LIBMPV or a Windows Debug build)'
        : false,
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test(
    'burst: the last seek is settled by its own restart, never an earlier one',
    () async {
      final _Probe probe = _Probe(Player());
      try {
        await probe.open(clip, paused: false);
        for (int round = 0; round < 5; round++) {
          probe.events.clear();
          // 不等前一次返回就连发：真实的「按住快进键 / 连点下一句」。
          final List<Future<void>> sent = <Future<void>>[
            probe.player.seek(const Duration(seconds: 6)),
            probe.player.seek(const Duration(seconds: 18)),
            probe.player.seek(const Duration(seconds: 25)),
            probe.player.seek(Duration(seconds: 9 + round)),
          ];
          final int last = (9 + round) * 1000;
          expect(
            await _waitFor(() => probe.landedAt(last).isNotEmpty),
            isTrue,
            reason: 'round $round events: ${probe.events}',
          );
          await Future.wait(sent);
          final NativeSeekEvent landed = probe.landedAt(last).first;
          expect(
            landed.positionMs,
            inInclusiveRange(last - 1000, last + 1000),
            reason:
                'round $round: 落地事件报的是最后一次 seek 的目标，位置也必须在那儿；'
                '若拿前一次 seek 的重启冒充，位置会在 6 / 18 / 25 秒附近。'
                'events: ${probe.events}',
          );
          expect(
            probe.events.where(
              (NativeSeekEvent e) => e.phase == NativeSeekPhase.failed,
            ),
            isEmpty,
          );
          // 每条绝对 seek 恰好收场一次：被合并掉的报顶替，不会没有下文。
          final List<int> settledSerials = <int>[
            for (final NativeSeekEvent e in probe.events)
              if (e.serial != null) e.serial!,
          ];
          expect(
            settledSerials.toSet().length,
            settledSerials.length,
            reason: 'round $round: 一条命令收场了两次: ${probe.events}',
          );
          expect(
            settledSerials,
            hasLength(4),
            reason: 'round $round: 四条命令各收场一次: ${probe.events}',
          );
        }
      } finally {
        await probe.dispose();
      }
    },
    skip: libmpv == null
        ? 'needs libmpv (FUSHI_TEST_LIBMPV or a Windows Debug build)'
        : false,
    timeout: const Timeout(Duration(seconds: 120)),
  );

  test(
    'no file: the seek is reported as failed instead of never settling',
    () async {
      final _Probe probe = _Probe(Player());
      try {
        await probe.native.setProperty('vo', 'null');
        await probe.native.setProperty('ao', 'null');
        await probe.player.seek(const Duration(seconds: 5));
        expect(
          await _waitFor(
            () => probe.events.any(
              (NativeSeekEvent e) =>
                  e.phase == NativeSeekPhase.failed && e.targetMs == 5000,
            ),
          ),
          isTrue,
          reason: 'events: ${probe.events}',
        );
        expect(probe.landedAt(5000), isEmpty);
      } finally {
        await probe.dispose();
      }
    },
    skip: libmpv == null
        ? 'needs libmpv (FUSHI_TEST_LIBMPV or a Windows Debug build)'
        : false,
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
