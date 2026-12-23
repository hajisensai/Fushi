import 'dart:io';

import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:flutter/widgets.dart' show debugOnRebuildDirtyWidget;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_jump_panel.dart';
import 'package:fushi/src/utils/components/fushi_row_selector.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/shortcut_scope.dart';

AudioCue _cue(int i, {String prefix = '第'}) => AudioCue()
  ..bookKey = 'video/1'
  ..chapterHref = 'video://default'
  ..sentenceIndex = i
  ..textFragmentId = ''
  ..text = '$prefix$i行　今日はいい天気ですね'
  ..startMs = i * 2000
  ..endMs = i * 2000 + 1500
  ..audioFileIndex = 0;

/// 按收藏集画的面板；[refresh] 等同页面层改完收藏后的 setState。
class _Host extends StatefulWidget {
  const _Host({
    super.key,
    required this.controller,
    required this.layout,
    required this.favorites,
    required this.onPredicate,
    this.onFavoriteCue,
    this.fontFamily,
  });

  final VideoPlayerController controller;
  final VideoSubtitleListLayout layout;
  final Set<int> favorites;
  final VoidCallback onPredicate;
  final Future<void> Function(AudioCue cue)? onFavoriteCue;
  final String? fontFamily;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  void refresh() => setState(() {});

  bool _isFavorited(AudioCue cue) {
    widget.onPredicate();
    return widget.favorites.contains(cue.sentenceIndex);
  }

  @override
  Widget build(BuildContext context) => VideoSubtitleJumpPanel(
    layout: widget.layout,
    controller: widget.controller,
    onTapCue: (_) {},
    onClose: () {},
    onCopyCue: (_) => true,
    onFavoriteCue: widget.onFavoriteCue ?? (_) async {},
    isCueFavorited: _isFavorited,
    colorScheme: const ColorScheme.dark(),
    title: 'Subtitle list',
    emptyHint: 'empty',
    width: 420,
    fontFamily: widget.fontFamily,
  );
}

/// 换句只重建旧行与新行：以前面板整棵 setState，视口里每一行、页头跟着重建，收藏谓词对整表各跑一遍。
void main() {
  for (final VideoSubtitleListLayout layout in <VideoSubtitleListLayout>[
    VideoSubtitleListLayout.m3e,
    VideoSubtitleListLayout.classic,
  ]) {
    group(layout.name, () {
      late VideoPlayerController controller;
      late Set<int> favorites;
      late GlobalKey<_HostState> host;
      int predicateCalls = 0;

      setUp(() {
        videoSubtitleRowExtentCache.reset();
        controller = VideoPlayerController()
          ..setCues(List<AudioCue>.generate(1000, _cue, growable: false))
          ..updateCueForPosition(500 * 2000 + 100);
        favorites = <int>{};
        host = GlobalKey<_HostState>();
        predicateCalls = 0;
      });
      tearDown(() => controller.dispose());

      Future<void> pump(
        WidgetTester tester, {
        Future<void> Function(AudioCue cue)? onFavoriteCue,
        String? fontFamily,
      }) async {
        await tester.pumpWidget(
          withShortcutScope(
            MaterialApp(
              home: Scaffold(
                body: Stack(
                  children: <Widget>[
                    SizedBox(
                      width: 420,
                      height: 800,
                      child: _Host(
                        key: host,
                        controller: controller,
                        layout: layout,
                        favorites: favorites,
                        onPredicate: () => predicateCalls++,
                        onFavoriteCue: onFavoriteCue,
                        fontFamily: fontFamily,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      /// 跑 [body]，数其间行选择器与面板各重建几次。
      Future<({int rows, int panels})> counted(
        Future<void> Function() body,
      ) async {
        int rows = 0;
        int panels = 0;
        debugOnRebuildDirtyWidget = (Element e, bool _) {
          if (e.widget is FushiRowSelector) rows++;
          if (e.widget is VideoSubtitleJumpPanel) panels++;
        };
        try {
          await body();
        } finally {
          debugOnRebuildDirtyWidget = null;
        }
        return (rows: rows, panels: panels);
      }

      testWidgets('换句只重建旧行和新行，不再跑收藏谓词', (WidgetTester tester) async {
        await pump(tester);
        predicateCalls = 0;
        final ({int panels, int rows}) n = await counted(() async {
          controller.updateCueForPosition(501 * 2000 + 100);
          await tester.pump();
        });
        expect(n.rows, 2);
        expect(n.panels, 0);
        expect(predicateCalls, 0);
        await tester.pumpAndSettle();
        // 跟随：当前行停在视口正中。
        final Rect list = tester.getRect(find.byType(ListView));
        final Rect row = tester.getRect(find.byKey(const ValueKey<int>(501)));
        expect(row.center.dy, moreOrLessEquals(list.center.dy, epsilon: 1));
      });

      testWidgets('句内位置更新不重建任何行', (WidgetTester tester) async {
        await pump(tester);
        final ({int panels, int rows}) n = await counted(() async {
          controller.updateCueForPosition(500 * 2000 + 700);
          await tester.pump();
        });
        expect(n, (rows: 0, panels: 0));
      });

      testWidgets('换到视口外的句子：一行都不用重建也会滚过去', (WidgetTester tester) async {
        await pump(tester);
        controller.updateCueForPosition(900 * 2000 + 100);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<int>(900)), findsOne);
      });

      testWidgets('播放中换了字幕列表，当前句下标没变也换成新内容', (WidgetTester tester) async {
        await pump(tester);
        controller.setCues(
          List<AudioCue>.generate(
            1000,
            (int i) => _cue(i, prefix: '新'),
            growable: false,
          ),
        );
        controller.updateCueForPosition(500 * 2000 + 100);
        await tester.pumpAndSettle();
        expect(find.textContaining('新500行', findRichText: true), findsOne);
        expect(find.textContaining('第500行', findRichText: true), findsNothing);
      });

      testWidgets('页面层改收藏后重建：星标与计数都换成新的', (WidgetTester tester) async {
        await pump(tester);
        favorites.add(500);
        host.currentState!.refresh();
        await tester.pumpAndSettle();
        expect(_starredRows(tester), contains(500));
      });

      testWidgets('字体在面板开着时才装好：行高跟着重量，不停在旧字宽的行高', (WidgetTester tester) async {
        controller
          ..setCues(<AudioCue>[
            for (int i = 0; i < 1000; i++)
              _cue(i)..text = '$i the quick brown fox jumps over the lazy dog',
          ])
          ..updateCueForPosition(500 * 2000 + 100);
        // 字体装了就卸不掉，两种排法各用一个家族名。
        final String family = 'LateSubtitleFont-${layout.name}';
        await pump(tester, fontFamily: family);
        double height() =>
            tester.getSize(find.byKey(const ValueKey<int>(500))).height;
        final double before = height();
        await tester.runAsync(
          () =>
              (FontLoader(family)..addFont(
                    File(
                      '../third_party/m_extension_server/upstream_src/'
                      'AndroidCompat/src/main/resources/font/NotoSans/'
                      'NotoSans-VariableFont_wdth,wght.ttf',
                    ).readAsBytes().then(ByteData.sublistView),
                  ))
                  .load(),
        );
        await tester.pumpAndSettle();
        final double after = height();
        expect(after, lessThan(before), reason: '新字体窄，换行变少');
        host.currentState!.refresh();
        await tester.pumpAndSettle();
        expect(height(), after);
      });

      testWidgets('页面层没重建时，列表自己触发的收藏也会刷新', (WidgetTester tester) async {
        late VideoSubtitleJumpPanel panel;
        await pump(
          tester,
          onFavoriteCue: (AudioCue cue) async =>
              favorites.add(cue.sentenceIndex),
        );
        panel = tester.widget(find.byType(VideoSubtitleJumpPanel));
        expect(panel.isCueFavorited(controller.cues[500]), isFalse);
        final Finder action = find.descendant(
          of: find.byKey(const ValueKey<int>(500)),
          matching: find.byType(SubtitleTranscriptAction),
        );
        tester.widget<SubtitleTranscriptAction>(action.last).onPressed!();
        await tester.pumpAndSettle();
        expect(_starredRows(tester), contains(500));
      });
    });
  }
}

/// 收藏动作提示为「已收藏」外观（实心星）的行。
Set<int> _starredRows(WidgetTester tester) => <int>{
  for (final Element e in find.byType(FushiMountedRow<int>).evaluate().toList())
    if (tester
            .widget<SubtitleTranscriptAction>(
              find
                  .descendant(
                    of: find.byWidget(e.widget),
                    matching: find.byType(SubtitleTranscriptAction),
                  )
                  .last,
            )
            .icon !=
        tester
            .widget<SubtitleTranscriptAction>(
              find
                  .descendant(
                    of: find.byKey(const ValueKey<int>(501)),
                    matching: find.byType(SubtitleTranscriptAction),
                  )
                  .last,
            )
            .icon)
      (e.widget as FushiMountedRow<int>).row,
};
