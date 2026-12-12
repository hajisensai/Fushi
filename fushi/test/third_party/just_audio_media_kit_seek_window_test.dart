import 'dart:async';

import 'package:test/test.dart';

// 补丁源码本身（纯 dart:async），不经 pub 缓存里打过补丁的副本：测的就是仓库里这一份
// （它不属于任何包的 lib/ 对外 API，相对导入是有意的）。
// ignore: avoid_relative_lib_imports
import '../../../ci/patches/hosted/just_audio_media_kit-2.1.0/lib/src/seek_window.dart';

/// 架构重构 H4：just_audio_media_kit 补丁里 seek 的生命周期（[SeekWindow]）。
///
/// 补丁让 `seek()` / `load(initialPosition:)` 等 libmpv 收场才返回，位置流在 seek
/// 在途期间报目标位置。所以每一条 seek 都必须在**每一条**收场路径上结束——future
/// 完成、位置流放开——否则 `seek()` 永不返回、位置流永久冻结：
///
/// - 媒体能 seek：发出去，libmpv 收场（落地 / 失败）时结束；
/// - 时长不足 1 秒 / 时长未知的流：能不能 seek 问 libmpv（`seekable`），不看时长；
/// - 还不知道能不能 seek：等下一次「媒体可能可以 seek 了」再问；
/// - 媒体不能 seek：失败；
/// - 等待中被新的 seek 顶替、换媒体（`load()` / 跳曲目）、打开失败、播放器释放。
class _Backend {
  bool? seekable;
  final List<Duration> sent = <Duration>[];
  final List<Completer<void>> settles = <Completer<void>>[];

  late final SeekWindow window = SeekWindow(
    send: (Duration position) {
      sent.add(position);
      final Completer<void> c = Completer<void>();
      settles.add(c);
      return c.future;
    },
    probe: () async => seekable,
    failure: (String message) => StateError(message),
  );
}

/// 让排队的微任务（probe 的回答、run 的续体）跑完。
Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  test('能 seek：发出去，libmpv 收场时 future 完成、位置流放开', () async {
    final _Backend b = _Backend()..seekable = true;
    bool done = false;
    unawaited(
      b.window.seek(const Duration(seconds: 5)).then((_) => done = true),
    );
    expect(b.window.holdsPosition, isTrue);
    await _settle();
    expect(b.sent, <Duration>[const Duration(seconds: 5)]);
    expect(done, isFalse);
    expect(b.window.holdsPosition, isTrue);
    b.settles.single.complete();
    await _settle();
    expect(done, isTrue);
    expect(b.window.holdsPosition, isFalse);
  });

  test('时长不足 1 秒的媒体：libmpv 说能 seek 就 seek，不等时长', () async {
    final _Backend b = _Backend()..seekable = true;
    final Future<void> f = b.window.seek(const Duration(milliseconds: 300));
    await _settle();
    expect(b.sent, <Duration>[const Duration(milliseconds: 300)]);
    b.settles.single.complete();
    await f;
    expect(b.window.holdsPosition, isFalse);
  });

  test('还不知道能不能 seek：等下一次 poke；之后能 seek 就发出去', () async {
    final _Backend b = _Backend();
    final Future<void> f = b.window.seek(const Duration(seconds: 2));
    await _settle();
    expect(b.sent, isEmpty);
    expect(b.window.holdsPosition, isTrue);
    b.seekable = true;
    await b.window.poke();
    await _settle();
    expect(b.sent, <Duration>[const Duration(seconds: 2)]);
    b.settles.single.complete();
    await f;
    expect(b.window.holdsPosition, isFalse);
  });

  test('不能 seek 的流（seekable 与 partially-seekable 都是 no）：失败，位置流放开', () async {
    final _Backend b = _Backend()..seekable = false;
    await expectLater(
      b.window.seek(const Duration(seconds: 2)),
      throwsA(isA<StateError>()),
    );
    expect(b.sent, isEmpty);
    expect(b.window.holdsPosition, isFalse);
  });

  test('等待中被新的 seek 顶替：旧的立刻完成，新的落地', () async {
    final _Backend b = _Backend();
    final Future<void> first = b.window.seek(const Duration(seconds: 1));
    final Future<void> second = b.window.seek(const Duration(seconds: 9));
    await first;
    b.seekable = true;
    await b.window.poke();
    await _settle();
    expect(b.sent, <Duration>[const Duration(seconds: 9)]);
    b.settles.single.complete();
    await second;
  });

  test('等待中换媒体（load 不带 initialPosition / 跳曲目）：完成，位置流放开', () async {
    final _Backend b = _Backend();
    final Future<void> f = b.window.seek(const Duration(seconds: 3));
    await _settle();
    b.window.mediaReplaced();
    await f;
    expect(b.window.holdsPosition, isFalse);
    // 新媒体报出能 seek：上一份媒体的 seek 不会被补发、冒充落地。
    b.seekable = true;
    await b.window.poke();
    await _settle();
    expect(b.sent, isEmpty);
  });

  test('libmpv 还在收场时换媒体：完成，位置流放开', () async {
    final _Backend b = _Backend()..seekable = true;
    final Future<void> f = b.window.seek(const Duration(seconds: 3));
    await _settle();
    expect(b.sent, hasLength(1));
    b.window.mediaReplaced();
    await f;
    expect(b.window.holdsPosition, isFalse);
    // 迟到的收场事件不再改变什么。
    b.settles.single.complete();
    await _settle();
    expect(b.window.holdsPosition, isFalse);
  });

  test('换媒体时 probe 还在途：回答作废，不发旧 seek', () async {
    final Completer<bool?> answer = Completer<bool?>();
    final List<Duration> sent = <Duration>[];
    final SeekWindow w = SeekWindow(
      send: (Duration p) async => sent.add(p),
      probe: () => answer.future,
      failure: (String m) => StateError(m),
    );
    final Future<void> f = w.seek(const Duration(seconds: 4));
    w.mediaReplaced();
    await f;
    answer.complete(true);
    await _settle();
    expect(sent, isEmpty);
    expect(w.holdsPosition, isFalse);
  });

  test('打开失败：等待中的与在收场的 seek 都失败，位置流放开', () async {
    final _Backend waiting = _Backend();
    final Future<void> pending = waiting.window.seek(
      const Duration(seconds: 1),
    );
    await _settle();
    waiting.window.mediaFailed('Failed to open x.');
    await expectLater(pending, throwsA(isA<StateError>()));
    expect(waiting.window.holdsPosition, isFalse);

    final _Backend settling = _Backend()..seekable = true;
    final Future<void> inFlight = settling.window.seek(
      const Duration(seconds: 1),
    );
    await _settle();
    settling.window.mediaFailed('Failed to open x.');
    await expectLater(inFlight, throwsA(isA<StateError>()));
    expect(settling.window.holdsPosition, isFalse);
  });

  // 打开失败后的媒体永远问不出能不能 seek：之后的新 seek 当场失败，不等到下一次
  // load 才收场；libmpv 仍答得上来（能 / 不能）就照它；换了媒体后恢复等待。
  test('打开失败之后的新 seek：问不出能不能 seek 就立即失败，换媒体后恢复等待', () async {
    final _Backend b = _Backend();
    b.window.mediaFailed('Failed to open x.');
    await expectLater(
      b.window.seek(const Duration(seconds: 2)),
      throwsA(isA<StateError>()),
    );
    expect(b.window.holdsPosition, isFalse);
    expect(b.sent, isEmpty);

    b.seekable = true;
    final Future<void> answered = b.window.seek(const Duration(seconds: 3));
    await _settle();
    expect(b.sent, <Duration>[const Duration(seconds: 3)]);
    b.settles.single.complete();
    await answered;

    b
      ..seekable = null
      ..window.mediaReplaced();
    bool done = false;
    unawaited(
      b.window.seek(const Duration(seconds: 4)).then((_) => done = true),
    );
    await _settle();
    expect(done, isFalse, reason: '新媒体还在加载：照常等下一次 poke');
    expect(b.window.holdsPosition, isTrue);
    b.window.close();
  });

  test('播放器释放：等待中与在收场的 seek 都完成；之后的 seek 立即返回', () async {
    final _Backend b = _Backend()..seekable = true;
    final Future<void> inFlight = b.window.seek(const Duration(seconds: 1));
    await _settle();
    final _Backend w = _Backend();
    final Future<void> waiting = w.window.seek(const Duration(seconds: 1));
    b.window.close();
    w.window.close();
    await inFlight;
    await waiting;
    expect(b.window.holdsPosition, isFalse);
    expect(w.window.holdsPosition, isFalse);
    await b.window.seek(const Duration(seconds: 2));
    expect(b.sent, hasLength(1));
  });

  test('libmpv 报 seek 失败：future 抛错，位置流放开', () async {
    final _Backend b = _Backend()..seekable = true;
    final Future<void> f = b.window.seek(const Duration(seconds: 1));
    await _settle();
    b.settles.single.completeError(StateError('seek_failed'));
    await expectLater(f, throwsA(isA<StateError>()));
    expect(b.window.holdsPosition, isFalse);
  });

  test('前一条还在收场时又来一条：位置流等最后一条收场才放开', () async {
    final _Backend b = _Backend()..seekable = true;
    final Future<void> first = b.window.seek(const Duration(seconds: 1));
    await _settle();
    final Future<void> second = b.window.seek(const Duration(seconds: 2));
    await _settle();
    expect(b.sent, hasLength(2));
    b.settles.first.complete();
    await first;
    expect(b.window.holdsPosition, isTrue);
    b.settles.last.complete();
    await second;
    expect(b.window.holdsPosition, isFalse);
  });
}
