import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_hand_fill.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial;
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_unscripted.dart';
import 'package:material_ui/material_ui.dart';

// 有声漫画「有字却没进演出稿的页」：生成前的三选一、演出稿页的整批手工标注与提示。

/// 放一个按钮，点了在页面的 BuildContext 上跑 [action]；toast 挂在这个 app 的 navigator 上。
Future<void> _pump(
  WidgetTester tester, {
  required Future<void> Function(BuildContext context) action,
  bool glass = false,
  Widget? extra,
}) async {
  final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
  FushiToast.navigatorKey = navigator;
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: navigator,
      theme: buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        textTheme: Typography.material2021().black,
        glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
        glassDesign: glass,
      ),
      home: FushiGlassScope(
        child: Scaffold(
          body: Builder(
            builder: (BuildContext context) => ListView(
              children: <Widget>[
                TextButton(
                  key: const ValueKey<String>('go'),
                  onPressed: () => action(context),
                  child: const Text('go'),
                ),
                ?extra,
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _go(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey<String>('go')));
  await tester.pumpAndSettle();
}

/// 让 toast 自己到时收起，不留计时器。
Future<void> _drainToast(WidgetTester tester) async {
  FushiToast.debugReset();
  await tester.pumpAndSettle(const Duration(seconds: 1));
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  group('文案', () {
    test('页码写成 1 起的区间串，太多时截断', () {
      expect(mangaPageRangesLabel(<int>[0, 1, 2, 4, 8, 9]), '1–3, 5, 9–10');
      expect(mangaPageRangesLabel(<int>[3]), '4');
      expect(
        mangaPageRangesLabel(<int>[0, 2, 4, 6, 8], maxRanges: 3),
        '1, 3, 5, …',
      );
    });

    test('补稿提示：单页 / 多页 / 什么都没补', () {
      expect(
        mangaHandFillMessage(MangaHandFill(<int, int>{4: 3})),
        '第 5 页加了 3 句，可在逐句复核里设说话人',
      );
      expect(
        mangaHandFillMessage(MangaHandFill(<int, int>{0: 2, 1: 1, 3: 0, 4: 3})),
        '在 3 页（1–2, 5）加了 6 句，可在逐句复核里设说话人',
      );
      expect(
        mangaHandFillMessage(MangaHandFill(<int, int>{2: 0})),
        t.manga_audio_hand_fill_none,
      );
    });
  });

  for (final bool glass in <bool>[false, true]) {
    final String design = glass ? 'Apple' : 'MD3';

    group('$design 整批手工标注（演出稿页「没标成的部分」）', () {
      testWidgets('那一行写出页数，可点时回调，锁住时不可点', (WidgetTester tester) async {
        int taps = 0;
        await _pump(
          tester,
          glass: glass,
          action: (_) async {},
          extra: Column(
            children: <Widget>[
              MangaHandFillAllRow(
                key: MangaHandFillAllRow.rowKey,
                pages: 121,
                onTap: () => taps++,
              ),
              const MangaHandFillAllRow(
                key: ValueKey<String>('locked'),
                pages: 121,
                onTap: null,
              ),
            ],
          ),
        );
        expect(find.text('用默认声音念没有演出稿的 121 页'), findsNWidgets(2));
        await tester.tap(find.byKey(MangaHandFillAllRow.rowKey));
        await tester.pumpAndSettle();
        expect(taps, 1);
        await tester.tap(find.byKey(const ValueKey<String>('locked')));
        await tester.pumpAndSettle();
        expect(taps, 1);
      });

      testWidgets('确认后补稿并提示补了几句、在哪几页', (WidgetTester tester) async {
        int fills = 0;
        MangaHandFill? result;
        await _pump(
          tester,
          glass: glass,
          action: (BuildContext context) async {
            result = await confirmMangaHandFillAll(
              context,
              pages: 3,
              fillAndSave: () async {
                fills++;
                return MangaHandFill(<int, int>{0: 2, 1: 1, 4: 3});
              },
            );
          },
        );
        await _go(tester);
        expect(find.text(t.manga_audio_hand_fill_confirm), findsOneWidget);
        await tester.tap(find.text(t.manga_audio_hand_fill_confirm_action));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(fills, 1);
        expect(result?.lines, 6);
        expect(find.text('在 3 页（1–2, 5）加了 6 句，可在逐句复核里设说话人'), findsOneWidget);
        await _drainToast(tester);
      });

      testWidgets('取消：不补稿、不提示', (WidgetTester tester) async {
        int fills = 0;
        await _pump(
          tester,
          glass: glass,
          action: (BuildContext context) => confirmMangaHandFillAll(
            context,
            pages: 3,
            fillAndSave: () async {
              fills++;
              return MangaHandFill(<int, int>{0: 1});
            },
          ),
        );
        await _go(tester);
        await tester.tap(find.text(t.dialog_cancel));
        await tester.pumpAndSettle();
        expect(fills, 0);
        expect(find.textContaining('可在逐句复核里设说话人'), findsNothing);
      });
    });

    group('$design 生成前的覆盖检查', () {
      Future<({List<bool?> results, List<int> fills})> run(
        WidgetTester tester, {
        required int unscripted,
        bool fillOk = true,
        String? pick,
      }) async {
        final List<bool?> results = <bool?>[];
        final List<int> fills = <int>[];
        await _pump(
          tester,
          glass: glass,
          action: (BuildContext context) async {
            results.add(
              await confirmMangaGenerateCoverage(
                context,
                unscriptedPages: unscripted,
                fillByHand: () async {
                  fills.add(1);
                  return fillOk;
                },
              ),
            );
          },
        );
        await _go(tester);
        if (pick != null) {
          expect(find.text(t.manga_audio_unscripted_title), findsOneWidget);
          expect(find.text('$unscripted 页有文字但没有演出稿，生成后这些页不会念'), findsOneWidget);
          await tester.tap(find.text(pick));
          await tester.pumpAndSettle();
        }
        return (results: results, fills: fills);
      }

      testWidgets('没有这类页：不弹框，直接生成', (WidgetTester tester) async {
        final ({List<bool?> results, List<int> fills}) r = await run(
          tester,
          unscripted: 0,
        );
        expect(find.text(t.manga_audio_unscripted_title), findsNothing);
        expect(r.results, <bool?>[true]);
        expect(r.fills, isEmpty);
      });

      testWidgets('先用默认声音念再生成：补稿，补好才生成', (WidgetTester tester) async {
        final ({List<bool?> results, List<int> fills}) r = await run(
          tester,
          unscripted: 121,
          pick: t.manga_audio_unscripted_fill,
        );
        expect(r.fills, <int>[1]);
        expect(r.results, <bool?>[true]);
      });

      testWidgets('先念再生成但没补成（忙 / 冲突）：不生成', (WidgetTester tester) async {
        final ({List<bool?> results, List<int> fills}) r = await run(
          tester,
          unscripted: 121,
          fillOk: false,
          pick: t.manga_audio_unscripted_fill,
        );
        expect(r.fills, <int>[1]);
        expect(r.results, <bool?>[false]);
      });

      testWidgets('照样生成：不补稿，生成', (WidgetTester tester) async {
        final ({List<bool?> results, List<int> fills}) r = await run(
          tester,
          unscripted: 121,
          pick: t.manga_audio_unscripted_silent,
        );
        expect(r.fills, isEmpty);
        expect(r.results, <bool?>[true]);
      });

      testWidgets('取消：不补稿、不生成', (WidgetTester tester) async {
        final ({List<bool?> results, List<int> fills}) r = await run(
          tester,
          unscripted: 121,
          pick: t.dialog_cancel,
        );
        expect(r.fills, isEmpty);
        expect(r.results, <bool?>[false]);
      });
    });
  }
}
