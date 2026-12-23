import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_mine_queue_badge.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/source_guard.dart';
import '../../pages/video_fushi_page_source_corpus.dart';

/// 播放器右上角制卡队列角标（拍板台 xkMf63Vd5C 选 b）：「制作 N 张排队卡片」随控制栏一起
/// 隐藏；正在制卡的进度是短暂状态，控制栏收起时照样留着。
void main() {
  const String staged = '制作 3 张排队卡片';
  const String progress = '正在制卡 1';
  int opened = 0;

  setUp(() => opened = 0);

  Widget host({required double presence, int inFlight = 0, int queued = 3}) =>
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: VideoMineQueueBadge(
              chromePresence: presence,
              inFlight: inFlight,
              staged: queued,
              inProgressLabel: progress,
              stagedLabel: staged,
              onOpen: () => opened++,
              surfaceColor: Colors.black,
              textColor: Colors.white,
            ),
          ),
        ),
      );

  testWidgets('控制栏显示：看得见、点得开；收起：整个不在', (WidgetTester tester) async {
    await tester.pumpWidget(host(presence: 1));
    await tester.tap(find.text(staged));
    expect(opened, 1);

    await tester.pumpWidget(host(presence: 0.3));
    expect(find.text(staged), findsOneWidget, reason: '淡出途中还画着');
    await tester.tapAt(tester.getCenter(find.text(staged)));
    expect(opened, 1, reason: '淡出途中不再吃点击');

    await tester.pumpWidget(host(presence: 0));
    expect(find.text(staged), findsNothing);
  });

  testWidgets('控制栏收起时正在制卡：只留进度、不可点', (WidgetTester tester) async {
    await tester.pumpWidget(host(presence: 0, inFlight: 1));
    expect(find.text(progress), findsOneWidget);
    expect(find.text(staged), findsNothing);
    await tester.tapAt(tester.getCenter(find.text(progress)));
    expect(opened, 0);

    await tester.pumpWidget(host(presence: 1, inFlight: 1));
    await tester.tap(find.text(staged));
    expect(opened, 1);
  });

  test('让位：只有画着的角标才占一格', () {
    double at(double presence, int inFlight, int queued) =>
        VideoMineQueueBadge.occupancy(
          chromePresence: presence,
          inFlight: inFlight,
          staged: queued,
        );
    expect(at(1, 0, 3), 1);
    expect(at(0, 0, 3), 0);
    expect(at(0, 1, 3), 1);
    expect(at(1, 0, 0), 0);
  });

  test('播放页把控制栏的显隐进度交给角标', () {
    final String overlay = methodBody(
      readVideoFushiSource(),
      'Widget _buildMineQueueBadgeOverlay(',
    );
    expect(overlay, contains('VideoMineQueueBadge('));
    expect(overlay, contains('chromePresence: presence'));
  });
}
