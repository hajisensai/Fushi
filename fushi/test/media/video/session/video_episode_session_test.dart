import 'dart:async';

import 'package:test/test.dart';
import 'package:fushi/src/media/video/session/video_episode_session.dart';

/// 架构重构 H2：一程起播是一个对象，换集即换会话。
void main() {
  test('open：旧一程作废，本集状态是全新的', () {
    final VideoEpisodeSlot slot = VideoEpisodeSlot();
    final VideoEpisodeSession a = slot.current;
    a.state
      ..remoteSubtitlePath = '/tmp/a.srt'
      ..remoteSubtitleUserDismissed = true
      ..selectedYoutubeVariantIndex = 3
      ..youtubeVariantsResolved = true;
    a.state.remoteSidecarSubtitlePaths['ja.srt'] = '/tmp/ja.srt';

    final VideoEpisodeSession b = slot.open();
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
    // 作废那一程晚到的写入落在它自己的状态上，碰不到新一集。
    a.state.remoteSubtitlePath = '/tmp/late.srt';
    expect(slot.current.state.remoteSubtitlePath, isNull);
  });

  test('renew：在途任务作废，本集状态留着（光盘换标题）', () {
    final VideoEpisodeSlot slot = VideoEpisodeSlot();
    final VideoEpisodeSession a = slot.open();
    a.state.remoteSubtitlePath = '/tmp/a.srt';
    final VideoEpisodeSession b = slot.renew();
    expect(a.isCurrent, isFalse);
    expect(b.isCurrent, isTrue);
    expect(b.state, same(a.state));
  });

  test('close：没有哪一程还是当前的', () {
    final VideoEpisodeSlot slot = VideoEpisodeSlot();
    final VideoEpisodeSession a = slot.current;
    slot.close();
    expect(a.isCurrent, isFalse);
    expect(slot.current.isCurrent, isFalse);
  });

  test('guard：仍是当前一程原样返回 / 抛出；被取代后结果与晚到的失败都丢弃', () async {
    final VideoEpisodeSlot slot = VideoEpisodeSlot();
    final VideoEpisodeSession a = slot.open();
    expect(await a.guard<int>(Future<int>.value(7)), 7);
    await expectLater(
      a.guard<int>(Future<int>.error(StateError('x'))),
      throwsStateError,
    );

    final Completer<int> late = Completer<int>();
    final Completer<int> lateError = Completer<int>();
    final Future<int?> value = a.guard<int>(late.future);
    final Future<int?> error = a.guard<int>(lateError.future);
    slot.open(); // 换集
    late.complete(1);
    lateError.completeError(StateError('A 集晚到的失败'));
    expect(await value, isNull);
    expect(await error, isNull, reason: 'BUG-4999：作废一程的失败不盖到新一集上');
  });

  test('任务票：同类后开工的一次作废先前的，不同类互不影响', () {
    final VideoEpisodeSlot slot = VideoEpisodeSlot();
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

  test('任务票：currentTask 跟着已开工的那一次；cancelTask 作废它且不开新的', () {
    final VideoEpisodeSlot slot = VideoEpisodeSlot();
    // 还没开过工：发一张，之后的 cancel / begin 同样能作废它。
    final VideoEpisodeTask idle = slot.currentTask(
      VideoEpisodeTaskKind.clipExport,
    );
    expect(idle.isCurrent, isTrue);
    expect(
      identical(slot.currentTask(VideoEpisodeTaskKind.clipExport), idle),
      isTrue,
    );
    slot.cancelTask(VideoEpisodeTaskKind.clipExport);
    expect(idle.isCurrent, isFalse);

    final VideoEpisodeTask begun = slot.beginTask(
      VideoEpisodeTaskKind.clipExport,
    );
    final VideoEpisodeTask follower = slot.currentTask(
      VideoEpisodeTaskKind.clipExport,
    );
    expect(identical(begun, follower), isTrue);
    slot.cancelTask(VideoEpisodeTaskKind.clipExport);
    expect(follower.isCurrent, isFalse);
  });

  test('任务票属于开工时的那一程：换集 / 同集换内容即全部作废（复审 H2）', () {
    final VideoEpisodeSlot slot = VideoEpisodeSlot();
    final VideoEpisodeTask danmaku = slot.beginTask(
      VideoEpisodeTaskKind.danmakuLoad,
    );
    final VideoEpisodeTask export = slot.currentTask(
      VideoEpisodeTaskKind.clipExport,
    );
    slot.open();
    expect(danmaku.isCurrent, isFalse, reason: '上一集晚到的弹幕不落到新一集上');
    expect(export.isCurrent, isFalse);
    expect(
      identical(slot.currentTask(VideoEpisodeTaskKind.clipExport), export),
      isFalse,
      reason: '新一程里 currentTask 不会跟着上一程的票',
    );
    final VideoEpisodeTask disc = slot.beginTask(
      VideoEpisodeTaskKind.discBinding,
    );
    slot.renew();
    expect(disc.isCurrent, isFalse);
    expect(slot.beginTask(VideoEpisodeTaskKind.discBinding).isCurrent, isTrue);
  });

  test('任务票：页面销毁后全部作废，之后发的票也不是当前', () {
    final VideoEpisodeSlot slot = VideoEpisodeSlot();
    final VideoEpisodeTask task = slot.beginTask(
      VideoEpisodeTaskKind.themeSongLoad,
    );
    slot.close();
    expect(task.isCurrent, isFalse);
    expect(
      slot.beginTask(VideoEpisodeTaskKind.themeSongLoad).isCurrent,
      isFalse,
    );
    expect(
      slot.currentTask(VideoEpisodeTaskKind.themeSongLoad).isCurrent,
      isFalse,
    );
  });
}
