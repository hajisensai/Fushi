import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/video_navigation_panel.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:material_ui/material_ui.dart';

/// 视频导航面板：色块报第几集、看到哪、还剩多久；没有总时长时不画进度。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));
  const Key bar = ValueKey<String>('reader_nav_progress_bar');

  Future<void> pump(
    WidgetTester tester,
    VideoPlayerController controller, {
    int? episode,
    double height = 800,
    VoidCallback? onClose,
  }) async {
    await tester.binding.setSurfaceSize(Size(400, height));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: VideoNavigationPanel(
              controller: controller,
              title: 'Ep title',
              episode: episode,
              onClose: onClose ?? () {},
              episodeCount: episode == null ? null : 12,
              chapters: const SizedBox.expand(key: Key('list')),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('第几集、时间、剩余、百分比随播放走', (WidgetTester tester) async {
    final VideoPlayerController controller = VideoPlayerController();
    addTearDown(controller.dispose);
    controller
      ..debugSetDurationForTesting(1430000)
      ..debugSetPositionForTesting(846000);
    await pump(tester, controller, episode: 4);
    expect(find.text('Ep title'), findsOneWidget);
    expect(
      find.text(t.video_nav_episode(current: 4, total: 12)),
      findsOneWidget,
    );
    expect(find.textContaining('59'), findsOneWidget);
    expect(find.textContaining('14:06 / '), findsOneWidget);
    expect(find.textContaining('9:44'), findsOneWidget);
    expect(find.text(t.video_chapters), findsOneWidget);
    expect(find.byKey(const Key('list')), findsOneWidget);

    controller.debugSetPositionForTesting(1430000);
    await tester.pumpAndSettle();
    expect(find.textContaining('100'), findsOneWidget);
  });

  testWidgets('与其他模块的导航同一个页头，× 由页面关面板', (WidgetTester tester) async {
    final VideoPlayerController controller = VideoPlayerController();
    addTearDown(controller.dispose);
    int closed = 0;
    await pump(tester, controller, onClose: () => closed++);
    final ReaderPanelHeader header = tester.widget<ReaderPanelHeader>(
      find.byType(ReaderPanelHeader),
    );
    expect(header.title, t.section_navigation);
    header.onClose!();
    expect(closed, 1);
  });

  testWidgets('没有总时长 / 单个视频：不画进度、不报第几集', (WidgetTester tester) async {
    final VideoPlayerController controller = VideoPlayerController();
    addTearDown(controller.dispose);
    await pump(tester, controller);
    expect(find.text('Ep title'), findsOneWidget);
    expect(find.byKey(bar), findsNothing);
    expect(find.textContaining('/ 12'), findsNothing);
  });

  testWidgets('半屏底部面板收成单行', (WidgetTester tester) async {
    final VideoPlayerController controller = VideoPlayerController();
    addTearDown(controller.dispose);
    controller
      ..debugSetDurationForTesting(1430000)
      ..debugSetPositionForTesting(846000);
    await pump(tester, controller, episode: 4, height: 360);
    expect(find.textContaining('14:06 / '), findsNothing);
    expect(find.byKey(bar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('选中值没变就不重建', (WidgetTester tester) async {
    final VideoPlayerController controller = VideoPlayerController();
    addTearDown(controller.dispose);
    controller.debugSetPositionForTesting(1000);
    int builds = 0;
    await tester.pumpWidget(
      VideoPlaybackSelector<int>(
        controller: controller,
        select: (VideoPlayerController c) => (c.positionMs ?? 0) ~/ 1000,
        builder: (_, __) {
          builds++;
          return const SizedBox();
        },
      ),
    );
    expect(builds, 1);
    controller.debugSetPositionForTesting(1400);
    await tester.pump();
    expect(builds, 1);
    controller.debugSetPositionForTesting(2100);
    await tester.pump();
    expect(builds, 2);
  });
}
