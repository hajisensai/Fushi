import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:transparent_image/transparent_image.dart';

import 'package:fushi/src/media/video/video_episode_panel.dart';
import 'package:fushi/src/media/video/video_side_panel.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  List<VideoEpisodeEntry> episodes(int n, {ImageProvider? cover}) =>
      <VideoEpisodeEntry>[
        for (int i = 0; i < n; i++)
          VideoEpisodeEntry(title: 'Episode ${i + 1}', cover: cover),
      ];

  testWidgets('lists episodes; tap reports the episode index (TODO-638)', (
    WidgetTester tester,
  ) async {
    final List<int> tapped = <int>[];
    await tester.pumpWidget(
      wrap(
        VideoEpisodePanel(
          episodes: episodes(3),
          currentIndex: 1,
          onTapEpisode: tapped.add,
          onClose: () {},
          colorScheme: const ColorScheme.light(),
          title: 'Episodes',
          emptyHint: 'No episodes',
        ),
      ),
    );

    // 每集只写一次：头部不再重复当前集名。
    expect(find.text('1. Episode 1'), findsOneWidget);
    expect(find.text('2. Episode 2'), findsOneWidget);
    expect(find.text('Episode 2'), findsNothing);
    expect(find.text('3. Episode 3'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('video-episode-card-2')),
    );
    expect(tapped, <int>[2]);
  });

  testWidgets('current card is ringed and says now playing; info line carries '
      'watched state and runtime', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        VideoEpisodePanel(
          episodes: const <VideoEpisodeEntry>[
            VideoEpisodeEntry(title: 'A', completed: true, runtimeMinutes: 47),
            VideoEpisodeEntry(title: 'B', runtimeMinutes: 50),
            VideoEpisodeEntry(title: 'C'),
          ],
          currentIndex: 1,
          onTapEpisode: (_) {},
          onClose: () {},
          colorScheme: const ColorScheme.light(),
          title: 'Episodes',
          emptyHint: 'No episodes',
        ),
      ),
    );
    await tester.pumpAndSettle();

    double ringOf(int index) => tester
        .widget<AnimatedOpacity>(
          find.descendant(
            of: find.byKey(ValueKey<String>('video-episode-card-$index')),
            matching: find.byKey(
              const ValueKey<String>('video-episode-rail-ring'),
            ),
          ),
        )
        .opacity;
    expect(<double>[ringOf(0), ringOf(1), ringOf(2)], <double>[0, 1, 0]);
    expect(
      find.text(
        '${t.reader_audiobook_now_playing} · ${t.video_runtime_minutes(n: 50)}',
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        '✓ ${t.video_filter_watch_status_completed} · '
        '${t.video_runtime_minutes(n: 47)}',
      ),
      findsOneWidget,
    );
  });

  testWidgets('number grid replaces the rail at the same height and reports '
      'the episode index', (WidgetTester tester) async {
    final List<int> tapped = <int>[];
    await tester.pumpWidget(
      wrap(
        VideoEpisodePanel(
          episodes: episodes(60),
          currentIndex: 45,
          onTapEpisode: tapped.add,
          onClose: () {},
          colorScheme: const ColorScheme.light(),
          title: 'Episodes',
          emptyHint: 'No episodes',
        ),
      ),
    );
    await tester.pumpAndSettle();
    final double railHeight = tester
        .getSize(find.byType(VideoFloatingPanelSurface))
        .height;

    await tester.tap(
      find.byKey(const ValueKey<String>('video-episode-view-toggle')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(VideoEpisodeRail), findsNothing);
    expect(
      tester.getSize(find.byType(VideoFloatingPanelSurface)).height,
      railHeight,
      reason: '切换视图面板不跳动',
    );
    // 当前集那一行已滚进视口，直接可点。
    final Finder current = find.byKey(
      const ValueKey<String>('video-episode-number-45'),
    );
    expect(current.hitTestable(), findsOneWidget);
    await tester.tap(current);
    expect(tapped, <int>[45]);

    await tester.tap(
      find.byKey(const ValueKey<String>('video-episode-view-toggle')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(VideoEpisodeRail), findsOneWidget);
  });

  testWidgets('allowNumberGrid false hides the toggle (live channels)', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      wrap(
        VideoEpisodePanel(
          episodes: episodes(3),
          currentIndex: 0,
          onTapEpisode: (_) {},
          onClose: () {},
          colorScheme: const ColorScheme.light(),
          title: 'Channels',
          emptyHint: 'No channels',
          allowNumberGrid: false,
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey<String>('video-episode-view-toggle')),
      findsNothing,
    );
  });

  testWidgets('maxHeight shrinks the stills so a short window still fits', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      wrap(
        VideoEpisodePanel(
          episodes: episodes(3),
          currentIndex: 0,
          onTapEpisode: (_) {},
          onClose: () {},
          colorScheme: const ColorScheme.light(),
          title: 'Episodes',
          emptyHint: 'No episodes',
          maxHeight: 210,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(VideoFloatingPanelSurface)).height,
      lessThanOrEqualTo(210),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('header × button reports onClose (TODO-638)', (
    WidgetTester tester,
  ) async {
    int closed = 0;
    await tester.pumpWidget(
      wrap(
        VideoEpisodePanel(
          episodes: episodes(2),
          currentIndex: 0,
          onTapEpisode: (_) {},
          onClose: () => closed++,
          colorScheme: const ColorScheme.light(),
          title: 'Episodes',
          emptyHint: 'No episodes',
        ),
      ),
    );

    expect(find.text('Episodes'), findsOneWidget);
    await tester.tap(find.byIcon(FushiIcons.close));
    expect(closed, 1);
  });

  testWidgets('empty episode list shows the empty hint (TODO-638)', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      wrap(
        VideoEpisodePanel(
          episodes: const <VideoEpisodeEntry>[],
          currentIndex: -1,
          onTapEpisode: (_) {},
          onClose: () {},
          colorScheme: const ColorScheme.light(),
          title: 'Episodes',
          emptyHint: 'No episodes here',
        ),
      ),
    );

    expect(find.text('No episodes here'), findsOneWidget);
  });

  testWidgets('captions stay single-line at large font', (
    WidgetTester tester,
  ) async {
    const double largeFontSize = 42; // 14 * appUiScale(3.0)
    await tester.pumpWidget(
      wrap(
        VideoEpisodePanel(
          episodes: episodes(12),
          currentIndex: 9,
          onTapEpisode: (_) {},
          onClose: () {},
          colorScheme: const ColorScheme.light(),
          title: 'Episodes',
          emptyHint: 'No episodes',
          fontSize: largeFontSize,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder title = find.text('10. Episode 10');
    expect(title, findsOneWidget, reason: '打开时已滚到当前集');
    expect(tester.getSize(title).height, lessThan(largeFontSize * 1.6));
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders the cover as a 16:9 still above the caption', (
    WidgetTester tester,
  ) async {
    final MemoryImage cover = MemoryImage(kTransparentImage);
    await tester.pumpWidget(
      wrap(
        VideoEpisodePanel(
          episodes: episodes(2, cover: cover),
          currentIndex: 0,
          onTapEpisode: (_) {},
          onClose: () {},
          colorScheme: const ColorScheme.light(),
          title: 'Episodes',
          emptyHint: 'No episodes',
        ),
      ),
    );

    final Finder firstCard = find.byKey(
      const ValueKey<String>('video-episode-card-0'),
    );
    final Finder image = find.descendant(
      of: firstCard,
      matching: find.byType(Image),
    );
    expect(image, findsOneWidget);
    expect(tester.widget<Image>(image).image, same(cover));
    final Rect still = tester.getRect(image);
    expect(still.size.aspectRatio, closeTo(16 / 9, 0.01));
    expect(
      tester.getRect(find.text('1. Episode 1')).top,
      greaterThanOrEqualTo(still.bottom),
      reason: '文字在图下面，不压在图上',
    );
  });

  testWidgets('episode rail scrolls horizontally', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        VideoEpisodePanel(
          episodes: episodes(8),
          currentIndex: 0,
          onTapEpisode: (_) {},
          onClose: () {},
          colorScheme: const ColorScheme.light(),
          title: 'Episodes',
          emptyHint: 'No episodes',
        ),
      ),
    );

    final ListView list = tester.widget<ListView>(find.byType(ListView));
    expect(list.scrollDirection, Axis.horizontal);
  });
}
