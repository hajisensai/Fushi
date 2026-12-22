// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/source_corpus.dart';
import '../../helpers/source_guard.dart';

/// BUG-3507 守卫：app 代码不得在 UI 线程上同步碰 mpv 内核锁。
///
/// media_kit 的 `getProperty`（`mpv_get_property_string`）和直接 FFI 的
/// `mpv_command` / `mpv_get_property` / `mpv_set_property*` 都在调用线程上等 mpv
/// 内核锁——在 app 里就是 Flutter UI 线程。内核一忙，事件循环停 0.4–0.6 s，视频
/// 纹理新帧排不上合成，画面冻住而声音照常。实测证据：诊断日志里 `[frame]` 探针的
/// 1 s 定时器被拖到与 `mpv/stats` 那轮同步读**同一毫秒**才触发。
///
/// 读一律走 media_kit 补丁的 `getPropertyAsync`，要结果码的命令走
/// `commandWithResult`；`setProperty` / `command` 由补丁走 `mpv_*_async`。
void main() {
  final RegExp forbidden = RegExp(r'\.getProperty\(|\.mpv\.mpv_[a-z_]+\(');
  // 同名但不是 mpv 的 `getProperty`：正则分不出接收者类型，只能逐个点名。
  // 每条都要写清楚它调的是什么。
  const Map<String, String> notMpv = <String, String>{
    // package:dbus 的 DBusRemoteObject.getProperty（异步 D-Bus 调用），与 libmpv 无关。
    'lib/src/shortcuts/global_shortcuts_portal.dart': 'D-Bus property read',
    // package:dbus 的 DBusRemoteObject.getProperty：读 AT-SPI Text 接口的
    // CharacterCount（Linux 应用外查词取整句），与 libmpv 无关；该文件只 import
    // dart:* 与 package:dbus。
    'lib/src/lookup/linux_atspi_context.dart': 'AT-SPI D-Bus property read',
  };

  test('fushi/lib never calls libmpv synchronously', () {
    final List<String> offenders = <String>[];
    for (final SourceFile entity in dartSourcesUnder('lib')) {
      if (notMpv.containsKey(entity.path)) continue;
      final String source = entity.text;
      // 掩码串与原串逐字节等长、换行同位，可按行对照回原文。
      final List<String> masked = entity.masked.split('\n');
      final List<String> lines = source.split('\n');
      for (int i = 0; i < lines.length; i++) {
        if (forbidden.hasMatch(masked[i])) {
          offenders.add('${entity.path}:${i + 1}: ${lines[i].trim()}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '同步 mpv 调用会在 UI 线程上排内核锁、冻住视频合成（BUG-3507）。'
          '读用 getPropertyAsync，要结果码的命令用 commandWithResult。',
    );
  });

  test('media_kit patch keeps property access off the calling thread', () {
    final File patch = File(
      '../ci/patches/hosted/media_kit-1.2.6/lib/src/player/native/player/real.dart',
    );
    expect(patch.existsSync(), isTrue, reason: 'media_kit 补丁路径变了，同步更新本守卫');
    final String source = patch.readAsStringSync();

    String body(String signature) {
      final int start = source.indexOf(signature);
      expect(start, isNonNegative, reason: '补丁里找不到 $signature');
      final int end = source.indexOf('\n  }\n', start);
      return source.substring(start, end);
    }

    final String getAsync = body('Future<String> getPropertyAsync(');
    expect(getAsync, contains('_queuePropertyRead('));
    expect(getAsync, isNot(contains('mpv_get_property_string(')));
    final String queueRead = body('Future<String?> _queuePropertyRead(');
    expect(queueRead, contains('mpv_get_property_async('));
    expect(queueRead, isNot(contains('mpv_get_property_string(')));

    // 公开 setProperty 委托给带结果码的 setPropertyWithResult（BUG-4911），写本身
    // 必须走异步（同步分支只留给 configuration.async=false）。
    expect(
      body('Future<void> setProperty('),
      contains('await setPropertyWithResult('),
    );
    final String setProperty = body('Future<int> setPropertyWithResult(');
    expect(
      setProperty,
      contains('mpv_set_property_async('),
      reason: '公开 setProperty 必须走异步写（同步分支只留给 configuration.async=false）',
    );

    final String command = body('Future<int> commandWithResult(');
    expect(command, contains('mpv_command_async('));
    expect(command, isNot(contains('mpv.mpv_command(')));

    expect(source, contains('MPV_EVENT_GET_PROPERTY_REPLY'));
    expect(source, contains('_commandResultRequests.remove('));
    expect(
      body('Future<void> dispose('),
      contains('_completePendingAsyncRequests()'),
      reason: 'dispose 必须收掉挂起的异步请求，否则等回包的调用方永远挂着',
    );
  });

  // BUG-3507 收尾：事件循环（Flutter UI 线程）上的同步内核锁调用不只在 app 代码里，
  // 补丁里的事件分发与 on_load / on_unload 钩子体也算。observeProperty 的 FORMAT_NONE
  // 分支与钩子体改走 mpv_*_async；libmpv 没有异步版的 mpv_hook_add /
  // mpv_hook_continue（client.c 里 lock_core）只许出现在辅助 isolate 的顶层函数里。
  test('media_kit patch event loop and hooks take no core lock in-thread', () {
    final String source = maskComments(
      File(
        '../ci/patches/hosted/media_kit-1.2.6/lib/src/player/native/player/real.dart',
      ).readAsStringSync(),
    );
    const List<String> coreLocked = <String>[
      'mpv.mpv_get_property_string(',
      'mpv.mpv_get_property(',
      'mpv.mpv_set_property(',
      'mpv.mpv_set_property_string(',
      'mpv.mpv_command(',
      'mpv.mpv_hook_add(',
      'mpv.mpv_hook_continue(',
    ];

    ({int start, int end}) span(String signature, String closing) {
      final int start = source.indexOf(signature);
      expect(start, isNonNegative, reason: '补丁里找不到 $signature');
      return (start: start, end: source.indexOf(closing, start));
    }

    for (final String method in <String>[
      'Future<void> _handler(',
      'Future<void> _runHook(',
      'Future<void> _runOnLoadHook(',
      'Future<void> _runOnUnloadHook(',
    ]) {
      final ({int start, int end}) s = span(method, '\n  }\n');
      final String body = source.substring(s.start, s.end);
      if (method == 'Future<void> _handler(') {
        // 切片必须盖住整个分发函数（含末尾的钩子分支），否则后面的断言是空壳。
        expect(body, contains('MPV_EVENT_HOOK'));
        expect(body, contains('MPV_FORMAT_NONE'));
      }
      for (final String call in coreLocked) {
        expect(
          body.contains(call),
          isFalse,
          reason: '$method 跑在事件循环所在的 UI 线程上，不能同步调 $call',
        );
      }
    }

    // 钩子注册 / 放行只许在辅助 isolate 的顶层函数里。
    final List<({int start, int end})> offThread = <({int start, int end})>[
      span('void _hookAddLoadUnload(', '\n}\n'),
      span('void _hookContinue(', '\n}\n'),
    ];
    for (final String call in <String>[
      'mpv.mpv_hook_add(',
      'mpv.mpv_hook_continue(',
    ]) {
      int at = source.indexOf(call);
      expect(at, isNonNegative, reason: '补丁里找不到 $call');
      while (at >= 0) {
        expect(
          offThread.any(
            (({int start, int end}) r) => at > r.start && at < r.end,
          ),
          isTrue,
          reason: '$call 会拿 mpv 内核锁，只能经 compute 在辅助 isolate 里调',
        );
        at = source.indexOf(call, at + 1);
      }
    }
    final ({int start, int end}) d = span('Future<void> dispose(', '\n  }\n');
    expect(
      source.substring(d.start, d.end),
      contains('_offThreadNativeCalls'),
      reason: '销毁句柄前必须等辅助 isolate 上的钩子放行跑完',
    );
  });

  // BUG-4941：mpv_terminate_destroy 要等 mpv 内核线程退出（client.c 里
  // mp_dispatch_lock 的 cond_wait + mp_thread_join），内核卡在打不开的流上时会一直
  // 挡住调用线程。Android 上 UI isolate 与平台主线程合并，dispose 5 秒后在 UI
  // isolate 里同步调它，反馈 wcOJwX-sHh 的两次 ANR 主线程栈就停在这里
  // （pthread_join / pthread_cond_wait，同一个 Dart 调用点）。只许在辅助 isolate
  // 的顶层函数里调，且 dispose 要经 compute 把它送过去。
  test('media_kit patch destroys the mpv handle off the UI thread', () {
    final String source = maskComments(
      File(
        '../ci/patches/hosted/media_kit-1.2.6/lib/src/player/native/player/real.dart',
      ).readAsStringSync(),
    );
    final int helper = source.indexOf('void _terminateDestroy(');
    expect(
      helper,
      isNonNegative,
      reason: '补丁里找不到辅助 isolate 的 _terminateDestroy',
    );
    final int helperEnd = source.indexOf('\n}\n', helper);
    const String call = 'mpv.mpv_terminate_destroy(';
    int at = source.indexOf(call);
    expect(at, isNonNegative, reason: '补丁里找不到 $call');
    while (at >= 0) {
      expect(
        at > helper && at < helperEnd,
        isTrue,
        reason: '$call 会阻塞到 mpv 内核线程退出，只能经 compute 在辅助 isolate 里调',
      );
      at = source.indexOf(call, at + 1);
    }

    final int d = source.indexOf('Future<void> dispose(');
    expect(d, isNonNegative);
    final String dispose = source.substring(d, source.indexOf('\n  }\n', d));
    expect(dispose, contains('compute('));
    expect(dispose, contains('_terminateDestroy,'));
    // 销毁仍须排在辅助 isolate 上的钩子放行 / 截帧之后。
    expect(
      dispose.indexOf('_offThreadNativeCalls'),
      lessThan(dispose.indexOf('_terminateDestroy,')),
    );
  });

  // 暂停 OCR 截帧不得占 Player 串行锁：持锁期间 play() / pause() 全排队，开着暂停识别
  // 时按继续播放要等截帧完才响应。截帧也不得编 PNG（#3828 测量：1080p 纯 Dart 编码约
  // 0.9 s，编码 + 解码占整条识别链约 95%）：原始像素直接交 OCR 引擎。不持锁
  // 的截帧必须登记进 `_offThreadNativeCalls`，否则 dispose 可能在它还在用句柄时
  // mpv_terminate_destroy。
  test('pause-OCR frame capture does not hold the player lock', () {
    final String controller = maskComments(
      File(
        'lib/src/media/video/video_player_controller.dart',
      ).readAsStringSync(),
    );
    final int at = controller.indexOf(
      'Future<OcrRgbaImage?> captureFrameWithSubtitles(',
    );
    expect(at, isNonNegative, reason: '找不到 captureFrameWithSubtitles');
    final String capture = controller.substring(
      at,
      controller.indexOf('\n  }\n', at),
    );
    expect(capture, contains('_captureNativeFrame('));
    expect(
      capture,
      contains('synchronized: false'),
      reason: '持锁截帧会把 play()/pause() 卡在截帧 + 编码后面',
    );
    expect(
      capture,
      contains('rawTransform: rawVideoFrameRgbaTransform'),
      reason: 'libmpv 截帧要走原始 BGRA → RGBA 变换，不经 PNG 编码 / 解码',
    );

    final String patch = maskComments(
      File(
        '../ci/patches/hosted/media_kit-1.2.6/lib/src/player/native/player/real.dart',
      ).readAsStringSync(),
    );
    final int s = patch.indexOf(
      'Future<NativeScreenshotResult> screenshotWithResult(',
    );
    expect(s, isNonNegative, reason: '补丁里找不到 screenshotWithResult(');
    final String screenshot = patch.substring(s, patch.indexOf('\n  }\n', s));
    expect(screenshot, contains('compute('));
    expect(
      screenshot,
      contains('_offThreadNativeCalls.add('),
      reason: '不持锁的截帧要让 dispose 等它跑完再销毁句柄',
    );
    expect(screenshot, contains('_offThreadNativeCalls.remove('));
  });

  // BUG-5027：持锁的截帧（制卡）只许锁住取原始帧，JPEG / PNG 编码在锁外跑，否则
  // 「制卡后立刻续播」的 play() 要等几百毫秒的纯 Dart 编码。行为测试在
  // `test/third_party/media_kit_screenshot_lock_test.dart`（要真 libmpv，CI 跳过），
  // 这里钉住结构，CI 上也有人看着。
  test('locked screenshot holds the lock for the raw capture only', () {
    final String patch = maskComments(
      File(
        '../ci/patches/hosted/media_kit-1.2.6/lib/src/player/native/player/real.dart',
      ).readAsStringSync(),
    );
    String slice(String signature, String closing) {
      final int s = patch.indexOf(signature);
      expect(s, isNonNegative, reason: '补丁里找不到 $signature');
      return patch.substring(s, patch.indexOf(closing, s));
    }

    final String screenshot = slice(
      'Future<NativeScreenshotResult> screenshotWithResult(',
      '\n  }\n',
    );
    expect(screenshot, contains('lock.synchronized(capture)'));
    final String capture = slice(
      'Future<_CapturedScreenshot?> capture()',
      '\n    }\n',
    );
    expect(capture, contains('compute(\n        _screenshotRaw,'));
    final String raw = slice('_CapturedScreenshot? _screenshotRaw(', '\n}\n');
    for (final String encode in <String>['encodeJpg(', 'encodePng(']) {
      expect(capture.contains(encode), isFalse, reason: '编码不许在锁内');
      expect(raw.contains(encode), isFalse, reason: '取帧 isolate 不许顺带编码');
    }
    final int locked = screenshot.indexOf('lock.synchronized(capture)');
    final int encode = screenshot.indexOf('compute(_encodeScreenshot');
    expect(encode, greaterThan(locked), reason: '编码排在锁释放之后');

    // `image/x-fushi-bgra`（智能遮布）：变换在取帧 isolate 上对 mpv node 的 BGRA
    // 视图执行，必须在 node 释放前跑；产出直接返回，不走整帧
    // TransferableTypedData、也不进编码 isolate。
    final int transform = raw.indexOf('rawTransform(w, h, stride, bytes)');
    expect(transform, isNonNegative, reason: '变换要在取帧 isolate 里跑');
    expect(
      transform,
      lessThan(raw.indexOf('mpv_free_node_contents(')),
      reason: '视图属于 mpv node，变换必须在 node 释放前跑',
    );
    expect(
      raw.indexOf('_TransformedScreenshot('),
      lessThan(raw.indexOf('TransferableTypedData.fromList(')),
      reason: '变换分支先于整帧拷贝分支，不另拷整帧',
    );
    final int transformed = screenshot.indexOf('_TransformedScreenshot(');
    expect(transformed, isNonNegative, reason: '变换产出要直接返回');
    expect(
      transformed,
      lessThan(encode),
      reason: '变换产出在编码前返回，不进 _encodeScreenshot',
    );
  });

  // BUG-6269：截帧失败的原因不许丢。补丁的 `_screenshotRaw` 要留住
  // `mpv_command_ret` 的结果码（上游丢掉了，失败与「还没有帧」同是 null），参数表
  // 要按指针个数 + 1 分配并以 nullptr 收尾（上游按参数文本长度分配字节，结尾的
  // NULL 有一部分落在分配区外）。app 里 libmpv 截帧只许经
  // `native_frame_capture.dart` 的 `captureNativeVideoFrame`，别处直接调
  // `NativePlayer.screenshot` 会把原因再丢一次。
  test('native frame captures keep libmpv\'s result code', () {
    final String patch = maskComments(
      File(
        '../ci/patches/hosted/media_kit-1.2.6/lib/src/player/native/player/real.dart',
      ).readAsStringSync(),
    );
    final int s = patch.indexOf('_CapturedScreenshot? _screenshotRaw(');
    expect(s, isNonNegative, reason: '补丁里找不到 _screenshotRaw(');
    final String raw = patch.substring(s, patch.indexOf('\n}\n', s));
    expect(raw, contains('calloc<Pointer<Utf8>>(args.length + 1)'));
    expect(raw, contains('arr[args.length] = nullptr'));
    expect(raw, isNot(contains('args.join().length')));
    expect(raw, contains('final error = mpv.mpv_command_ret('));
    expect(raw, contains('_FailedScreenshot(error)'));

    final List<String> offenders = <String>[];
    final RegExp direct = RegExp(
      r'(native|platform|_player|player)\??\.screenshot(WithResult)?\(',
    );
    for (final FileSystemEntity e in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String path = e.path.replaceAll(r'\', '/');
      if (path.endsWith('media/video/native_frame_capture.dart')) continue;
      // 网页播放后端走 HTML video 截图，不经 libmpv。
      if (path.endsWith('media/video/web_video_platform_player.dart')) continue;
      final String text = maskComments(e.readAsStringSync());
      for (final RegExpMatch m in direct.allMatches(text)) {
        final int line = '\n'.allMatches(text.substring(0, m.start)).length + 1;
        offenders.add('$path:$line ${m.group(0)}');
      }
    }
    expect(
      offenders,
      <String>[
        // 非 libmpv 后端（网页播放）的回退分支：Player.screenshot 转给网页后端。
        'lib/src/media/video/video_player_controller.dart',
        'lib/src/media/video/video_player_controller.dart',
        'lib/src/pages/implementations/srs/srs_card_video_clip.dart',
      ].map((String f) => startsWith(f)).toList(),
      reason: 'libmpv 截帧经 captureNativeVideoFrame，结果码不丢',
    );
  });
}
