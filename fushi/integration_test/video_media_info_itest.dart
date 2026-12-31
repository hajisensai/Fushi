// 真播放器、合成片源和真实快捷键。仅采集测试窗口的 Flutter 图层。
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart' show Video;

import 'package:fushi/src/media/video/cover_ui/video_specs_panel.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart'
    show VideoFushiPage, VideoFushiTestHooks;
import 'package:fushi_engine/media/video/video_book_repository.dart'
    show VideoBookRepository;

import 'helpers/library_fixture.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Shift+I 读取播放中的媒体信息，Esc 关闭并留在播放页', (WidgetTester tester) async {
    await launchFushiTestApp();
    expect(await waitForHome(tester), isTrue);
    final String uid = await seedVideo(tester);
    final AppModel app = await readyAppModel(tester);
    final NavigatorState nav = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    unawaited(
      nav.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => VideoFushiPage(
            bookUid: uid,
            repo: VideoBookRepository(app.database),
          ),
        ),
      ),
    );
    final Finder page = find.byType(VideoFushiPage);
    VideoFushiTestHooks player() =>
        tester.state<State<VideoFushiPage>>(page) as VideoFushiTestHooks;
    for (int i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      if (page.evaluate().isNotEmpty &&
          player().debugPositionMs != null &&
          player().debugVideoFocusAttached &&
          ModalRoute.of(tester.element(page))?.isCurrent == true) {
        break;
      }
    }
    expect(player().debugPositionMs, isNotNull);
    expect(player().debugVideoFocusAttached, isTrue);
    // 直接压入播放页时，路由切换与控制器就绪并不同步。
    final FocusNode surface = tester
        .widget<Video>(find.byType(Video))
        .focusNode!;
    surface.requestFocus();
    await tester.pump();
    await player().debugPlay();
    for (
      int i = 0;
      i < 60 &&
          (!surface.hasPrimaryFocus || (player().debugPositionMs ?? 0) == 0);
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
      surface.hasPrimaryFocus,
      isTrue,
      reason: FocusManager.instance.primaryFocus?.debugLabel,
    );
    expect(player().debugPositionMs, greaterThan(0));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    expect(await tester.sendKeyEvent(LogicalKeyboardKey.keyI), isTrue);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    final Finder panel = find.byType(VideoPlaybackSpecs);
    final Finder pixels = find.descendant(
      of: panel,
      matching: find.text('320×240', findRichText: true),
    );
    for (int i = 0; i < 40 && pixels.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    if (panel.evaluate().isEmpty || pixels.evaluate().isEmpty) {
      await captureFlutterFrame(tester, 'media-info-failure', settle: false);
    }
    expect(panel, findsOneWidget);
    expect(pixels, findsOneWidget);
    expect(
      find.descendant(
        of: panel,
        matching: find.text('10 fps', findRichText: true),
      ),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 450));
    final ObserveShot shot = await captureFlutterFrame(
      tester,
      'video-media-info',
      settle: false,
    );
    expect(shot.saved, isTrue);
    debugPrint('Media info evidence: ${shot.path}');
    final ModalRoute<Object?>? dialog = ModalRoute.of(tester.element(panel));
    expect(dialog?.isCurrent, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    // 路由先响应返回，再逐帧完成退场。播放画面本身会一直刷新。
    for (int i = 0; i < 40 && panel.evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(dialog?.isActive, isFalse);
    expect(panel, findsNothing);
    expect(page, findsOneWidget);
  });
}
