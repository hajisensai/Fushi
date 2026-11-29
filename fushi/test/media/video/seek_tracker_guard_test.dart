import 'dart:io';

import 'package:test/test.dart';

/// 架构重构 H4 的守卫：「seek 落地了没有」只有 [SeekTracker] 一处记账，落地与否只听
/// 播放后端的事件，事件按请求身份对账。
///
/// 「再写一套按拍数倒计时 / 位置容差去猜落地」「页面 / 控制器扮演后端造收场事件」「新的
/// 事件源」这几种**机制**由 fushi_lints 规则 `fushi_seek_landing_guess` 按 AST 与解析出的
/// 类型认（`packages/fushi_lints/lib/src/rules/seek_landing_guess.dart`，现存命中登记在
/// 它的账本里），不在这里按名字扫。本文件只剩规则表达不了的跨文件接线：
///
/// 1. 对账按请求身份（`identical`），事件里没有可拿来比较的目标毫秒数；
/// 2. 控制器只在有会回报的后端时登记在途记录，登记口固定；
/// 3. 内置网页播放页 seek 只有一个出口；
/// 4. libmpv 补丁把事件队列里的 seek 生命周期接了出来。
void main() {
  String read(String path) => File(path).readAsStringSync();

  final String controller = read(
    'lib/src/media/video/video_player_controller.dart',
  );
  final String tracker = read('lib/src/media/video/seek_tracker.dart');
  final String webPage = read(
    'lib/src/pages/implementations/web_video_fushi_page.dart',
  );

  test('按请求身份对账：事件不带目标毫秒数，对账用 identical', () {
    final int eventAt = tracker.indexOf('class SeekBackendEvent {');
    final int eventEnd = tracker.indexOf('\n}\n', eventAt);
    final String event = tracker.substring(eventAt, eventEnd);
    expect(event.contains('final Object? tag;'), isTrue);
    expect(
      event.contains('targetMs'),
      isFalse,
      reason: '事件里带目标毫秒数，就会有人拿它去和在途记录比',
    );
    final int at = tracker.indexOf('void onBackendEvent(');
    final String body = tracker.substring(at, tracker.indexOf('\n  }\n', at));
    expect(body.contains('identical(request, event.tag)'), isTrue);
    expect(
      RegExp(r'targetMs\s*[!=]=|[!=]=\s*\w*\.?targetMs').hasMatch(tracker),
      isFalse,
    );

    final String overlayPipeline = read(
      '../ci/patches/hosted/media_kit-1.2.6/lib/native_seek.dart',
    );
    expect(overlayPipeline.contains('final Object? tag;'), isTrue);
    expect(overlayPipeline.contains('final int? serial;'), isTrue);
  });

  test('在途记录只在「有会回报的后端」时登记，且只有固定的登记口', () {
    // _beginTrackedSeek（登记并绑到紧接着的那条命令上）+ load 在 open 之前预登记的起播点。
    expect('_seekTracker.begin('.allMatches(controller).length, 2);
    final int at = controller.indexOf('SeekRequest? _beginTrackedSeek(');
    expect(at, isNonNegative);
    final String body = controller.substring(
      at,
      controller.indexOf('\n  }\n', at),
    );
    expect(
      body.contains('if (backend == null) {'),
      isTrue,
      reason: '没有会回报收场的后端就不登记（内置网页播放页的回归：永久在途）',
    );
    expect(body.contains('backend.tagNextSeek(request)'), isTrue);
    expect(
      body.contains('_player'),
      isFalse,
      reason: '登记与否只看有没有后端，不看有没有 Player',
    );
    for (final String entry in <String>[
      'Future<void> seekMs(',
      'Future<void> _rawSeekMs(',
      'void notifyExternalSeek(',
    ]) {
      final int entryAt = controller.indexOf(entry);
      expect(entryAt, isNonNegative, reason: entry);
      expect(
        controller
            .substring(entryAt, entryAt + 2500)
            .contains('_noteSeekIssued('),
        isTrue,
        reason: '$entry 必须经 _noteSeekIssued 登记在途记录',
      );
    }
  });

  test('内置网页播放页：seek 只有一个出口，先登记再发，收场走 WebVideoSeekLedger', () {
    expect(
      "_js('window.__fushiWebVideo.seek(".allMatches(webPage).length,
      1,
      reason: '所有 seek 都经 _seekMs',
    );
    final int at = webPage.indexOf('Future<void> _seekMs(');
    expect(at, isNonNegative);
    final String body = webPage.substring(at, webPage.indexOf('\n  }\n', at));
    expect(body.contains('_controller.skipToCue(cue)'), isTrue);
    expect(body.contains('_controller.notifyExternalSeek(ms)'), isTrue);
    expect(body.contains('_seekLedger.begin(ms)'), isTrue);
    expect(body.contains('_seekLedger.notSent(id)'), isTrue);
    expect(
      webPage.contains('_controller.bindSeekBackend(_seekLedger)'),
      isTrue,
    );
    // 回执不会再来的三种情况都要收场：换视频、换文档、渲染进程没了。
    expect('_seekLedger.abort()'.allMatches(webPage).length, 3);
  });

  test('libmpv 后端：补丁把事件队列里的 seek 生命周期接了出来', () {
    final String overlay = read(
      '../ci/patches/hosted/media_kit-1.2.6/lib/src/player/native/player/real.dart',
    );
    for (final String needle in <String>[
      'Stream<NativeSeekEvent> get seekEvents',
      'void tagNextSeek(Object tag)',
      'generated.mpv_event_id.MPV_EVENT_SEEK',
      'generated.mpv_event_id.MPV_EVENT_PLAYBACK_RESTART',
      '_seekPipeline.fileChanged()',
      '_seekPipeline.disposed()',
    ]) {
      expect(overlay.contains(needle), isTrue, reason: needle);
    }
    expect(
      controller.contains('NativePlayer() => NativeSeekEventSource(platform)'),
      isTrue,
    );
  });
}
