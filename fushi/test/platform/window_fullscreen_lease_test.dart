import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/platform/desktop/window_fullscreen_lease.dart';

import '../helpers/source_guard.dart';

/// BUG-6025：视频类页面退全屏只还原「自己切进去的」窗口全屏。
///
/// 真值表直接驱动 [WindowFullscreenLease]（假后端记录原生写入）；源码守卫保证窗口全屏的
/// 原生写入只有两个所有者——租约，和租约之外的写入方 `setDesktopWindowFullscreen`（它
/// 写之前先让租约放手）——页面不能再绕过租约直调 runner / media_kit 的全屏出口。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WindowFullscreenLease 真值表', () {
    late _FakeBackend backend;

    setUp(() {
      WindowFullscreenLease.debugReset();
      backend = _FakeBackend();
      WindowFullscreenLease.debugBackend = backend;
    });

    tearDown(WindowFullscreenLease.debugReset);

    test('窗口态进入：切进全屏，退出时切回', () async {
      await WindowFullscreenLease.enter();
      expect(backend.fullscreen, isTrue);
      await WindowFullscreenLease.exit();
      expect(backend.fullscreen, isFalse);
      expect(backend.writes, <String>['native:true', 'native:false']);
    });

    test('窗口已是用户自己开的全屏：进入不写，退出不退（BUG-6025）', () async {
      backend.fullscreen = true;
      await WindowFullscreenLease.enter();
      await WindowFullscreenLease.exit();
      expect(backend.fullscreen, isTrue);
      expect(backend.writes, isEmpty);
    });

    test('换集接管：会话进行中再次进入沿用原归属，退出仍还原', () async {
      await WindowFullscreenLease.enter();
      // 新集页认领原生全屏后压自己的全屏路由，再进一次。
      await WindowFullscreenLease.enter();
      await WindowFullscreenLease.exit();
      expect(backend.fullscreen, isFalse);
      expect(backend.writes, <String>['native:true', 'native:false']);
    });

    test('借用会话中再次进入仍是借用', () async {
      backend.fullscreen = true;
      await WindowFullscreenLease.enter();
      await WindowFullscreenLease.enter();
      await WindowFullscreenLease.exit();
      expect(backend.fullscreen, isTrue);
      expect(backend.writes, isEmpty);
    });

    test('退出幂等：路由 pop 与退页各退一次只写一次', () async {
      await WindowFullscreenLease.enter();
      await WindowFullscreenLease.exit();
      await WindowFullscreenLease.exit();
      expect(backend.writes, <String>['native:true', 'native:false']);
    });

    test('租约之外的写入方接手后，退出不再碰窗口', () async {
      await WindowFullscreenLease.enter();
      // 例：视频全屏中按 F11 走 setDesktopWindowFullscreen。
      WindowFullscreenLease.supersede();
      await WindowFullscreenLease.exit();
      expect(backend.writes, <String>['native:true']);
      expect(WindowFullscreenLease.debugActive, isFalse);
    });

    test('残留的借用会话遇到窗口态：按新会话进入并在退出时还原', () async {
      backend.fullscreen = true;
      await WindowFullscreenLease.enter();
      // 别处把窗口切回了窗口态，却没经过租约。
      backend.fullscreen = false;
      await WindowFullscreenLease.enter();
      expect(WindowFullscreenLease.debugRestoreOnExit, isTrue);
      await WindowFullscreenLease.exit();
      expect(backend.writes, <String>['native:true', 'native:false']);
    });

    test('无边框优先：被接受则用无边框进出', () async {
      await WindowFullscreenLease.enter(preferBorderless: true);
      // 无边框不是 AppKit 的 fullScreen 态（读真值 false），会话中再进入不得再切一次。
      await WindowFullscreenLease.enter(preferBorderless: true);
      await WindowFullscreenLease.exit();
      expect(backend.writes, <String>['borderless:true', 'borderless:false']);
    });

    test('无边框被拒：回落原生全屏，退出走原生', () async {
      backend.borderlessSupported = false;
      await WindowFullscreenLease.enter(preferBorderless: true);
      await WindowFullscreenLease.exit();
      expect(backend.writes, <String>[
        'borderless:true(refused)',
        'native:true',
        'native:false',
      ]);
    });

    test('进出按调用顺序串行：不等进入完成就退出也不会记反', () async {
      backend.readDelay = const Duration(milliseconds: 10);
      final Future<void> enter = WindowFullscreenLease.enter();
      final Future<void> exit = WindowFullscreenLease.exit();
      await Future.wait(<Future<void>>[enter, exit]);
      expect(backend.fullscreen, isFalse);
      expect(backend.writes, <String>['native:true', 'native:false']);
    });

    test('一次原生写入失败不卡死后续进出', () async {
      backend.failNextWrite = true;
      await expectLater(WindowFullscreenLease.enter(), throwsStateError);
      await WindowFullscreenLease.exit();
      await WindowFullscreenLease.enter();
      expect(backend.fullscreen, isTrue);
    });
  });

  group('窗口全屏原生写入只有两个所有者（源码守卫）', () {
    const String lease =
        'lib/src/platform/desktop/window_fullscreen_lease.dart';
    const String nav = 'lib/src/shortcuts/global_navigation.dart';
    const List<String> writers = <String>[
      'WindowCaptionChannel.setFullscreen(',
      'WindowCaptionChannel.setBorderlessFullscreen(',
      'defaultEnterNativeFullscreen(',
      'defaultExitNativeFullscreen(',
      'WindowManipulator.enterFullscreen(',
      'WindowManipulator.exitFullscreen(',
      'windowManager.setFullScreen(',
    ];

    test('lib/ 里只有租约与 setDesktopWindowFullscreen 写窗口全屏', () {
      final List<String> offenders = <String>[];
      for (final FileSystemEntity entity in Directory(
        'lib',
      ).listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final String path = entity.path.replaceAll(r'\', '/');
        if (path == lease || path == nav) continue;
        final String source = maskComments(entity.readAsStringSync());
        for (final String writer in writers) {
          if (source.contains(writer)) offenders.add('$path: $writer');
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            '窗口全屏的进出必须经 WindowFullscreenLease（只还原自己切进去的全屏，'
            'BUG-6025）或 setDesktopWindowFullscreen（写之前让租约放手）。',
      );
    });

    test('setDesktopWindowFullscreen 写之前先让租约放手', () {
      final String source = maskComments(File(nav).readAsStringSync());
      final int start = source.indexOf(
        'Future<bool?> setDesktopWindowFullscreen(bool fullscreen) async {',
      );
      expect(start, isNonNegative);
      final int supersede = source.indexOf(
        'WindowFullscreenLease.supersede();',
        start,
      );
      final int firstTry = source.indexOf('try {', start);
      expect(supersede, isNonNegative);
      expect(supersede, lessThan(firstTry));
      // global_navigation 里的原生写入只能在这个函数及它调用的 Windows 解析里。
      final int bodyEnd = source.indexOf('\n}', start);
      final int resolveStart = source.indexOf(
        'Future<bool?> _resolveWindowsFullscreen(bool fullscreen) async {',
      );
      expect(resolveStart, isNonNegative);
      final int resolveEnd = source.indexOf('\n}', resolveStart);
      for (final String writer in writers) {
        int at = source.indexOf(writer);
        while (at >= 0) {
          final bool inSetter = at > start && at < bodyEnd;
          final bool inWindowsResolve = at > resolveStart && at < resolveEnd;
          expect(
            inSetter || inWindowsResolve,
            isTrue,
            reason: '$writer 出现在 setDesktopWindowFullscreen 之外',
          );
          at = source.indexOf(writer, at + 1);
        }
      }
    });

    test('视频页 / 网页视频页的全屏出口经租约', () {
      final String videoFullscreen = maskComments(
        File(
          'lib/src/pages/implementations/video_fushi/fullscreen.part.dart',
        ).readAsStringSync(),
      );
      expect(videoFullscreen, contains('WindowFullscreenLease.enter('));
      expect(videoFullscreen, contains('WindowFullscreenLease.exit()'));
      final String webSource = maskComments(
        File(
          'lib/src/pages/implementations/video_fushi/web_source.part.dart',
        ).readAsStringSync(),
      );
      expect(webSource, contains('WindowFullscreenLease.exit()'));
      final String webVideo = maskComments(
        File(
          'lib/src/pages/implementations/web_video_fushi_page.dart',
        ).readAsStringSync(),
      );
      expect(webVideo, contains('WindowFullscreenLease.enter()'));
      expect(webVideo, contains('WindowFullscreenLease.exit()'));
    });
  });
}

class _FakeBackend implements WindowFullscreenBackend {
  bool fullscreen = false;
  bool borderlessSupported = true;
  bool failNextWrite = false;
  Duration readDelay = Duration.zero;
  final List<String> writes = <String>[];

  @override
  Future<bool?> readFullscreen() async {
    if (readDelay > Duration.zero) await Future<void>.delayed(readDelay);
    return fullscreen;
  }

  @override
  Future<void> setNativeFullscreen(bool value) async {
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('native write failed');
    }
    writes.add('native:$value');
    fullscreen = value;
  }

  @override
  Future<bool> setBorderlessFullscreen(bool value) async {
    if (!borderlessSupported) {
      writes.add('borderless:$value(refused)');
      return false;
    }
    writes.add('borderless:$value');
    return true;
  }
}
