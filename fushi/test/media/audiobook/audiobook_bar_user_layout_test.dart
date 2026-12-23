import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/media/audiobook/audiobook_bar_key.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_play_bar.dart';
import 'package:fushi/src/reader/reader_control_layout.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:material_ui/material_ui.dart';

/// 有声书播放条在场时，用户在布局编辑器里单独摆进底栏的上一句 / 播放 / 下一句（和跟随）
/// 按用户的布局画，播放条不再画自己那颗；没摆的照旧由播放条画（拍板 CfPoi106am-layout）。
/// 以前反过来：播放条恒画固定的一组，用户摆的被滤掉。
const Map<AudiobookBarKey, String> _ids = <AudiobookBarKey, String>{
  AudiobookBarKey.previous: 'audiobook_prev',
  AudiobookBarKey.playPause: 'audiobook_play',
  AudiobookBarKey.next: 'audiobook_next',
  AudiobookBarKey.follow: 'audiobook_follow',
};

ThemeData _theme({required bool apple}) => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
  textTheme: Typography.material2021().black,
  glass: apple ? FushiGlassMaterial.minimal : FushiGlassMaterial.off,
  glassDesign: apple,
);

Finder _own(AudiobookBarKey key) => key == AudiobookBarKey.follow
    ? find.byType(AudiobookFollowAudioButton)
    : find.byWidgetPredicate(
        (Widget w) => w is FushiFocusTarget && w.id.value == _ids[key],
      );

Widget _slot(String name) =>
    SizedBox(key: ValueKey<String>('slot_$name'), width: 48, height: 48);

double _x(WidgetTester tester, String name) =>
    tester.getCenter(find.byKey(ValueKey<String>('slot_$name'))).dx;

void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    required bool apple,
    double width = 360,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 640);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: _theme(apple: apple),
        home: Scaffold(body: Center(child: child)),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  }

  test('布局按钮 ↔ 播放条自带键：±10 秒与非传输键播放条没有', () {
    expect(
      <ReaderControlItem, AudiobookBarKey>{
        for (final ReaderControlItem item in ReaderControlItem.values)
          item: ?item.audiobookBarKey,
      },
      <ReaderControlItem, AudiobookBarKey>{
        ReaderControlItem.audiobookPrev: AudiobookBarKey.previous,
        ReaderControlItem.audiobookPlayPause: AudiobookBarKey.playPause,
        ReaderControlItem.audiobookNext: AudiobookBarKey.next,
        ReaderControlItem.audiobookFollow: AudiobookBarKey.follow,
      },
    );
  });

  for (final bool apple in <bool>[false, true]) {
    final String design = apple ? 'Apple' : 'MD3';
    for (final Set<AudiobookBarKey> omit in <Set<AudiobookBarKey>>[
      <AudiobookBarKey>{},
      <AudiobookBarKey>{AudiobookBarKey.playPause},
      <AudiobookBarKey>{
        AudiobookBarKey.previous,
        AudiobookBarKey.playPause,
        AudiobookBarKey.next,
      },
      AudiobookBarKey.values.toSet(),
    ]) {
      final String named = omit.isEmpty
          ? 'nothing'
          : omit.map((AudiobookBarKey k) => k.name).join('+');
      testWidgets('$design：单独摆了 $named → 两种播放条都只画其余的', (
        WidgetTester tester,
      ) async {
        final AudiobookPlayerController controller =
            AudiobookPlayerController();
        addTearDown(controller.dispose);
        for (final Widget bar in <Widget>[
          AudiobookPlayBar(
            controller: controller,
            onOpenSettings: () {},
            omitKeys: omit,
          ),
          AudiobookMiniPlayer(
            controller: controller,
            showPlayButton: true,
            omitKeys: omit,
          ),
        ]) {
          await pump(tester, bar, apple: apple);
          for (final AudiobookBarKey key in AudiobookBarKey.values) {
            expect(
              _own(key),
              omit.contains(key) ? findsNothing : findsOneWidget,
              reason: '${bar.runtimeType} ${key.name}',
            );
          }
        }
      });
    }

    for (final bool reversed in <bool>[false, true]) {
      testWidgets('$design：左 / 中 / 右槽的键各在各处、次序照用户摆的（reversed=$reversed）', (
        WidgetTester tester,
      ) async {
        final AudiobookPlayerController controller =
            AudiobookPlayerController();
        addTearDown(controller.dispose);
        Widget bar() => AudiobookPlayBar(
          controller: controller,
          onOpenSettings: () {},
          reversed: reversed,
          omitKeys: AudiobookBarKey.values.toSet(),
          leading: <Widget>[_slot('next')],
          center: <Widget>[_slot('play'), _slot('prev')],
          trailing: _slot('right'),
        );
        await pump(tester, bar(), apple: apple, width: 900);
        final List<double> wide = <double>[
          for (final String n in <String>['next', 'play', 'prev', 'right'])
            _x(tester, n),
        ];
        // 组内次序不随镜像翻转；组与组的左右随 reversed 换边。
        expect(wide[1], lessThan(wide[2]));
        final double center = (wide[1] + wide[2]) / 2;
        if (reversed) {
          expect(wide[3], lessThan(center));
          expect(center, lessThan(wide[0]));
        } else {
          expect(wide[0], lessThan(center));
          expect(center, lessThan(wide[3]));
        }
        expect(center, closeTo(450, 120), reason: '宽屏：中槽居中');

        await pump(tester, bar(), apple: apple);
        for (final String n in <String>['next', 'play', 'prev', 'right']) {
          expect(_x(tester, n), inInclusiveRange(0, 360), reason: '窄屏 $n 可见');
        }
      });
    }
  }
}
