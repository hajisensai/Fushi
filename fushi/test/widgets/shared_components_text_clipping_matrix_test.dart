import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart' show RenderEditable, RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_theme.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/cover_badge.dart';
import 'package:fushi/src/utils/components/fushi_bottom_action_bar.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_dropdown.dart';
import 'package:fushi/src/utils/components/fushi_floating_page_chrome.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show fushiAppleFloatingExtent;
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_popup_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart'
    show FushiTextFormFieldControl;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:material_ui/material_ui.dart';

// Track A 共享 UI / 自适应组件 / 主题与文字缩放矩阵回归守卫（文字显示不全根因修复）：
// 覆盖 MD3 × Apple（isGlassDesign）、VisualDensity.compact × standard、
// textScaler（1.0 / 1.5 / 2.0）以及 CJK / 泰文 / 越文 / 德文 / 俄文长文案。

const String _kCjkSample = '日本語と中文の表示テスト';
const String _kThaiSample = 'กิ๊งก่องแก้ว ภาษาไทย';
const String _kVietnameseSample = 'Tiếng Việt hiển thị đầy đủ';
const String _kGermanLong = 'Einstellungen unwiderruflich zurücksetzen';
const String _kRussianLong = 'Восстановить настройки по умолчанию';

ThemeData _buildMatrixTheme({
  required bool apple,
  bool eink = false,
  TargetPlatform platform = TargetPlatform.android,
  VisualDensity visualDensity = VisualDensity.standard,
  Locale? locale,
  List<String>? fontFamilyFallback,
}) {
  final TextStyle seed = TextStyle(
    locale: locale,
    fontFamilyFallback: fontFamilyFallback,
    textBaseline:
        locale?.languageCode == 'ja' ||
            locale?.languageCode == 'zh' ||
            locale?.languageCode == 'ko'
        ? TextBaseline.ideographic
        : TextBaseline.alphabetic,
  );
  return buildFushiThemeData(
    scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
    textTheme: FushiTypeScale.buildTextTheme(seed),
    glass: FushiGlassMaterial.off,
    glassDesign: apple,
    eink: eink,
  ).copyWith(platform: platform, visualDensity: visualDensity);
}

Future<void> _pumpMatrix(
  WidgetTester tester, {
  required Widget child,
  required bool apple,
  bool eink = false,
  Size surfaceSize = const Size(900, 700),
  TargetPlatform platform = TargetPlatform.android,
  VisualDensity visualDensity = VisualDensity.standard,
  double textScale = 1.0,
  Locale? locale,
}) async {
  tester.view.physicalSize = surfaceSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      theme: _buildMatrixTheme(
        apple: apple,
        eink: eink,
        platform: platform,
        visualDensity: visualDensity,
        locale: locale,
      ),
      builder: (BuildContext context, Widget? body) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: FushiGlassScope(child: body!),
      ),
      home: Scaffold(body: Center(child: child)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('A1: FushiPageChromeTitle height budget (Apple macOS/iOS & MD3)', () {
    for (final ({String label, bool apple, TargetPlatform platform, Size size})
        env
        in <({String label, bool apple, TargetPlatform platform, Size size})>[
          (
            label: 'Apple macOS 36px',
            apple: true,
            platform: TargetPlatform.macOS,
            size: const Size(1200, 800),
          ),
          (
            label: 'Apple iOS 44px',
            apple: true,
            platform: TargetPlatform.iOS,
            size: const Size(420, 800),
          ),
          (
            label: 'MD3 56px',
            apple: false,
            platform: TargetPlatform.android,
            size: const Size(420, 800),
          ),
        ]) {
      for (final double scale in const <double>[1.0, 1.5, 2.0]) {
        for (final bool withSubtitle in const <bool>[false, true]) {
          testWidgets(
            '${env.label} scale=${scale}x subtitle=$withSubtitle: no overflow',
            (WidgetTester tester) async {
              late double expectedExtent;
              await _pumpMatrix(
                tester,
                apple: env.apple,
                platform: env.platform,
                surfaceSize: env.size,
                textScale: scale,
                child: Builder(
                  builder: (BuildContext context) {
                    expectedExtent = env.apple
                        ? fushiAppleFloatingExtent(context)
                        : kFushiPageChromeExtent;
                    return SizedBox(
                      width: 320,
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: FushiPageChromeTitle(
                          title: const Text(_kThaiSample),
                          subtitle: withSubtitle
                              ? const Text(_kVietnameseSample)
                              : null,
                        ),
                      ),
                    );
                  },
                ),
              );

              expect(tester.takeException(), isNull);
              expect(find.text(_kThaiSample), findsOneWidget);

              if (env.apple) {
                final Rect chrome = tester.getRect(
                  find.byType(FushiPageChromeTitle),
                );
                expect(
                  chrome.height,
                  moreOrLessEquals(expectedExtent, epsilon: 0.5),
                );
                if (withSubtitle && scale >= 1.5) {
                  // Apple 36px / 44px 高度预算在 1.5x+ 下放不下两行，副标题降级到 FushiTooltip。
                  expect(find.text(_kVietnameseSample), findsNothing);
                  final FushiTooltip tooltip = tester.widget<FushiTooltip>(
                    find.descendant(
                      of: find.byType(FushiPageChromeTitle),
                      matching: find.byType(FushiTooltip),
                    ),
                  );
                  expect(tooltip.message, _kVietnameseSample);
                }
              }
            },
          );
        }
      }
    }

    test(
      'subtitleFits & maxTitleScaleFactor respect explicit Apple budget',
      () {
        // macOS 36px -> budget 34px: 15*1.2 + 11*1.25 = 31.75
        expect(
          FushiPageChromeTitle.subtitleFits(
            textScaler: TextScaler.noScaling,
            titleFontSize: 15,
            subtitleFontSize: 11,
            budget: 34,
          ),
          isTrue,
        );
        expect(
          FushiPageChromeTitle.subtitleFits(
            textScaler: const TextScaler.linear(1.5),
            titleFontSize: 15,
            subtitleFontSize: 11,
            budget: 34,
          ),
          isFalse,
        );
        expect(
          FushiPageChromeTitle.maxTitleScaleFactor(15, budget: 34) * 15 * 1.2,
          lessThanOrEqualTo(34.01),
        );
      },
    );
  });

  group('A2: FushiFilledButton grows for 2-line wrap & 2.0x textScaler', () {
    for (final bool apple in const <bool>[false, true]) {
      for (final FushiButtonSize size in const <FushiButtonSize>[
        FushiButtonSize.xs,
        FushiButtonSize.s,
        FushiButtonSize.m,
      ]) {
        testWidgets(
          '${apple ? 'Apple' : 'MD3'} ${size.name}: grows cleanly at 2.0x and '
          '2-line German wrap without clipping',
          (WidgetTester tester) async {
            const Key buttonKey = ValueKey<String>('btn');
            await _pumpMatrix(
              tester,
              apple: apple,
              textScale: 2.0,
              child: SizedBox(
                width: 220,
                child: FushiFilledButton(
                  key: buttonKey,
                  size: size,
                  onPressed: () {},
                  child: const Text(_kGermanLong),
                ),
              ),
            );

            expect(tester.takeException(), isNull);
            final Rect buttonRect = tester.getRect(find.byKey(buttonKey));
            final Rect textRect = tester.getRect(find.text(_kGermanLong));
            expect(
              textRect.top,
              greaterThanOrEqualTo(buttonRect.top - 0.5),
              reason: 'button text top must stay inside button',
            );
            expect(
              textRect.bottom,
              lessThanOrEqualTo(buttonRect.bottom + 0.5),
              reason: 'button text bottom must not clip past button',
            );
            if (!apple && size == FushiButtonSize.xs) {
              expect(
                buttonRect.height,
                greaterThan(FushiButtonMetrics.of(size).height),
                reason: 'XS button must grow past 32px at 2.0x text scale',
              );
            }
          },
        );
      }
    }
  });

  group('A2 + A3: FushiSegmentedButton & AdaptiveSettingsSegmentedRow', () {
    const List<ButtonSegment<String>> segments = <ButtonSegment<String>>[
      ButtonSegment<String>(value: 'a', label: Text('自動判定')),
      ButtonSegment<String>(value: 'b', label: Text(_kGermanLong)),
      ButtonSegment<String>(value: 'c', label: Text(_kThaiSample)),
    ];

    for (final bool apple in const <bool>[false, true]) {
      for (final double scale in const <double>[1.0, 1.5, 2.0]) {
        testWidgets(
          '${apple ? 'Apple' : 'MD3'} AdaptiveSettingsSegmentedRow at '
          '${scale}x: no overflow',
          (WidgetTester tester) async {
            await _pumpMatrix(
              tester,
              apple: apple,
              surfaceSize: const Size(420, 700),
              textScale: scale,
              child: SizedBox(
                width: 380,
                child: AdaptiveSettingsSegmentedRow<String>(
                  title: _kCjkSample,
                  subtitle: _kRussianLong,
                  segments: segments,
                  selected: 'a',
                  onChanged: (String _) {},
                ),
              ),
            );
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    testWidgets(
      'Apple FushiSegmentedButton grows vertically at 2.0x and 2-line wrap',
      (WidgetTester tester) async {
        await _pumpMatrix(
          tester,
          apple: true,
          platform: TargetPlatform.macOS,
          surfaceSize: const Size(1000, 700),
          textScale: 2.0,
          child: SizedBox(
            width: 280,
            child: FushiSegmentedButton<int>(
              expandedInsets: EdgeInsets.zero,
              segments: const <ButtonSegment<int>>[
                ButtonSegment<int>(value: 0, label: Text('Einstellungen')),
                ButtonSegment<int>(value: 1, label: Text('Zurücksetzen')),
              ],
              selected: const <int>{0},
              onSelectionChanged: (Set<int> _) {},
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        final Finder control = find.byType(FushiAppleSegmentedControl);
        expect(control, findsOneWidget);
        final Rect controlRect = tester.getRect(control);
        // macOS 1.0x 基础高为 24，2.0x 下必须长高。
        expect(controlRect.height, greaterThan(30));
        for (final String label in const <String>[
          'Einstellungen',
          'Zurücksetzen',
        ]) {
          final Rect textRect = tester.getRect(find.text(label));
          expect(textRect.top, greaterThanOrEqualTo(controlRect.top - 0.5));
          expect(textRect.bottom, lessThanOrEqualTo(controlRect.bottom + 0.5));
        }
      },
    );

    for (final double scale in const <double>[1.0, 1.5, 2.0]) {
      testWidgets(
        'appleSegmentedControlWidth equals the drawn control at ${scale}x',
        (WidgetTester tester) async {
          const List<String> labels = <String>['自動判定', 'ไทย', 'Custom'];
          late double estimated;
          await _pumpMatrix(
            tester,
            apple: true,
            platform: TargetPlatform.iOS,
            textScale: scale,
            child: Builder(
              builder: (BuildContext context) {
                estimated = appleSegmentedControlWidth(context, labels);
                return AppleSettingsSegmentedControl(
                  labels: labels,
                  selectedIndex: 0,
                  onChanged: (int _) {},
                );
              },
            ),
          );
          expect(tester.takeException(), isNull);
          expect(
            tester.getSize(find.byType(FushiAppleSegmentedControl)).width,
            lessThanOrEqualTo(estimated + 0.5),
          );
          for (final String label in labels) {
            expect(
              tester
                  .renderObject<RenderParagraph>(find.text(label))
                  .didExceedMaxLines,
              isFalse,
            );
          }
        },
      );
    }
  });

  group('A2: FushiApplePopUpButtonFace at 1.5x / 2.0x', () {
    for (final ({String name, TargetPlatform platform, Size size}) tier
        in <({String name, TargetPlatform platform, Size size})>[
          (
            name: 'macOS desktop',
            platform: TargetPlatform.macOS,
            size: const Size(1000, 700),
          ),
          (
            name: 'iOS touch',
            platform: TargetPlatform.iOS,
            size: const Size(420, 700),
          ),
        ]) {
      for (final double scale in const <double>[1.5, 2.0]) {
        testWidgets('${tier.name} at ${scale}x: grows without clipping', (
          WidgetTester tester,
        ) async {
          await _pumpMatrix(
            tester,
            apple: true,
            platform: tier.platform,
            surfaceSize: tier.size,
            textScale: scale,
            locale: const Locale('th'),
            child: const SizedBox(
              width: 260,
              child: FushiApplePopUpButtonFace(
                label: _kThaiSample,
                expand: true,
              ),
            ),
          );
          expect(tester.takeException(), isNull);
          final Rect face = tester.getRect(
            find.byType(FushiApplePopUpButtonFace),
          );
          final Rect label = tester.getRect(find.text(_kThaiSample));
          expect(label.top, greaterThanOrEqualTo(face.top - 0.5));
          expect(label.bottom, lessThanOrEqualTo(face.bottom + 0.5));
        });
      }
    }
  });

  group('A2: FushiSearchField & FushiCompactSearchRow at 1.5x / 2.0x', () {
    for (final bool apple in const <bool>[false, true]) {
      for (final double scale in const <double>[1.5, 2.0]) {
        testWidgets(
          '${apple ? 'Apple' : 'MD3'} FushiSearchField regular & large at '
          '${scale}x: no vertical clipping',
          (WidgetTester tester) async {
            final TextEditingController regularController =
                TextEditingController(text: _kVietnameseSample);
            final FocusNode regularFocus = FocusNode();
            final TextEditingController largeController = TextEditingController(
              text: _kThaiSample,
            );
            final FocusNode largeFocus = FocusNode();
            addTearDown(regularController.dispose);
            addTearDown(regularFocus.dispose);
            addTearDown(largeController.dispose);
            addTearDown(largeFocus.dispose);

            await _pumpMatrix(
              tester,
              apple: apple,
              textScale: scale,
              child: SizedBox(
                width: 360,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    FushiSearchField(
                      fieldKey: const ValueKey<String>('regular-search'),
                      controller: regularController,
                      focusNode: regularFocus,
                      hintText: _kCjkSample,
                      onChanged: (String _) {},
                      onSubmitted: (String _) {},
                    ),
                    const SizedBox(height: 12),
                    FushiSearchField(
                      fieldKey: const ValueKey<String>('large-search'),
                      size: FushiSearchFieldSize.large,
                      controller: largeController,
                      focusNode: largeFocus,
                      hintText: _kCjkSample,
                      onChanged: (String _) {},
                      onSubmitted: (String _) {},
                    ),
                  ],
                ),
              ),
            );

            expect(tester.takeException(), isNull);
            final Rect regularBox = tester.getRect(
              find.byKey(const ValueKey<String>('regular-search')),
            );
            if (!apple && scale >= 2.0) {
              expect(regularBox.height, greaterThan(kFushiSearchFieldHeight));
            }
          },
        );

        // 默认外观与 Apple 共用搜索胶囊，M3E 填充行只剩墨水屏（2026-12-24 拍板）。
        for (final bool eink in <bool>[false, if (!apple) true]) {
          testWidgets('${apple ? 'Apple' : (eink ? 'M3E e-ink' : 'Fushi')} '
              'FushiCompactSearchRow at ${scale}x: grows cleanly', (
            WidgetTester tester,
          ) async {
            final TextEditingController controller = TextEditingController(
              text: _kCjkSample,
            );
            final FocusNode focus = FocusNode();
            addTearDown(controller.dispose);
            addTearDown(focus.dispose);

            await _pumpMatrix(
              tester,
              apple: apple,
              eink: eink,
              textScale: scale,
              child: SizedBox(
                width: 360,
                child: FushiCompactSearchRow(
                  controller: controller,
                  focusNode: focus,
                  hintText: _kThaiSample,
                  onSubmit: (String _) {},
                  onClose: () {},
                ),
              ),
            );

            expect(tester.takeException(), isNull);
            final Rect rowRect = tester.getRect(
              find.byType(FushiCompactSearchRow),
            );
            if (eink && scale >= 2.0) {
              expect(rowRect.height, greaterThan(44));
            }
            // 正文整行都在搜索框里：不靠压行高、不被上下裁掉。
            final RenderEditable editable = tester
                .state<EditableTextState>(find.byType(EditableText))
                .renderEditable;
            final Rect text =
                editable.localToGlobal(Offset.zero) & editable.size;
            expect(
              text.height,
              greaterThanOrEqualTo(editable.preferredLineHeight - 0.5),
            );
            expect(text.top, greaterThanOrEqualTo(rowRect.top));
            expect(text.bottom, lessThanOrEqualTo(rowRect.bottom));
          });
        }
      }
    }
  });

  // M3 填充框已不在产品里出现（2026-12-24 拍板：默认外观用自绘实色件，墨水屏是描边框），
  // 标题与正文的上下留白分别按这两种画法钉。
  for (final bool eink in <bool>[false, true]) {
    testWidgets('A4: dense labelled ${eink ? 'e-ink' : 'Fushi'} field keeps '
        'label and text clear of its edges under compact density', (
      WidgetTester tester,
    ) async {
      final TextEditingController controller = TextEditingController(
        text: 'gypjqy $_kVietnameseSample',
      );
      addTearDown(controller.dispose);
      await _pumpMatrix(
        tester,
        apple: false,
        eink: eink,
        platform: TargetPlatform.windows,
        visualDensity: VisualDensity.compact,
        child: SizedBox(
          width: 340,
          child: FushiTextFormFieldControl(
            controller: controller,
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'Jimaku API 密钥',
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final Rect box = tester.getRect(
        eink
            ? find.byType(InputDecorator).first
            : find.byType(CupertinoTextField),
      );
      final Rect label = tester.getRect(find.text('Jimaku API 密钥').first);
      final Rect text = tester.getRect(find.byType(EditableText));
      // M3 紧凑密度上下各留 4；实色框在桌面是 macOS 字段的 22 高，各留 3 点多。
      final double inset = eink ? 3.95 : 3;
      expect(text.top - box.top, greaterThanOrEqualTo(inset));
      expect(box.bottom - text.bottom, greaterThanOrEqualTo(inset));
      expect(label.bottom, lessThanOrEqualTo(text.top), reason: '标题不压正文');
      if (!eink) {
        final Rect whole = tester.getRect(
          find.byType(FushiTextFormFieldControl),
        );
        expect(label.top, greaterThanOrEqualTo(whole.top));
        expect(label.bottom, lessThanOrEqualTo(box.top), reason: '标题在框外上方');
      }
    });
  }

  group('A2: GamepadMenuDropdown(inline: true) at 1.5x / 2.0x', () {
    for (final ({String name, bool apple, TargetPlatform platform}) mode
        in <({String name, bool apple, TargetPlatform platform})>[
          (
            name: 'MD3 desktop MenuAnchor',
            apple: false,
            platform: TargetPlatform.windows,
          ),
          (
            name: 'MD3 Android DropdownMenu',
            apple: false,
            platform: TargetPlatform.android,
          ),
          (name: 'Apple pop-up', apple: true, platform: TargetPlatform.iOS),
        ]) {
      for (final double scale in const <double>[1.5, 2.0]) {
        testWidgets('${mode.name} at ${scale}x: no vertical clipping', (
          WidgetTester tester,
        ) async {
          await _pumpMatrix(
            tester,
            apple: mode.apple,
            platform: mode.platform,
            textScale: scale,
            child: SizedBox(
              width: 240,
              child: GamepadMenuDropdown<String>(
                inline: true,
                selected: 'a',
                entries: const <GamepadDropdownEntry<String>>[
                  (value: 'a', label: _kThaiSample),
                  (value: 'b', label: _kGermanLong),
                ],
                onChanged: (String _) {},
              ),
            ),
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  group('A6: FushiAlertDialog Apple 2-button auto-stacking', () {
    testWidgets('short labels stay side-by-side in a row', (
      WidgetTester tester,
    ) async {
      await _pumpMatrix(
        tester,
        apple: true,
        platform: TargetPlatform.iOS,
        surfaceSize: const Size(420, 800),
        child: FushiAlertDialog(
          title: const Text('Confirm'),
          content: const Text('Proceed?'),
          actions: <Widget>[
            FushiTextButton(onPressed: () {}, child: const Text('No')),
            FushiFilledButton(onPressed: () {}, child: const Text('OK')),
          ],
        ),
      );

      expect(tester.takeException(), isNull);
      final Rect noRect = tester.getRect(find.text('No'));
      final Rect okRect = tester.getRect(find.text('OK'));
      expect(
        (noRect.center.dy - okRect.center.dy).abs(),
        lessThan(2.0),
        reason: 'short labels should sit side-by-side on one row',
      );
      expect(noRect.right, lessThan(okRect.left));
    });

    testWidgets(
      'long German / Japanese labels auto-stack vertically without truncation',
      (WidgetTester tester) async {
        const String cancelLabel = 'Änderungen verwerfen';
        const String confirmLabel = 'すべて削除して続行する';
        await _pumpMatrix(
          tester,
          apple: true,
          platform: TargetPlatform.iOS,
          surfaceSize: const Size(420, 800),
          child: FushiAlertDialog(
            title: const Text('Warnung'),
            content: const Text(
              'Diese Aktion kann nicht rückgängig gemacht werden.',
            ),
            actions: <Widget>[
              FushiTextButton(onPressed: () {}, child: const Text(cancelLabel)),
              FushiFilledButton(
                onPressed: () {},
                child: const Text(confirmLabel),
              ),
            ],
          ),
        );

        expect(tester.takeException(), isNull);
        final Rect first = tester.getRect(find.text(cancelLabel));
        final Rect second = tester.getRect(find.text(confirmLabel));
        expect(
          second.top,
          greaterThan(first.bottom),
          reason:
              'long 2-button Apple alert labels must stack vertically like '
              'iOS UIAlertController instead of truncating side-by-side',
        );
        final RenderParagraph firstParagraph = tester
            .renderObject<RenderParagraph>(find.text(cancelLabel));
        final RenderParagraph secondParagraph = tester
            .renderObject<RenderParagraph>(find.text(confirmLabel));
        expect(firstParagraph.didExceedMaxLines, isFalse);
        expect(secondParagraph.didExceedMaxLines, isFalse);
      },
    );
  });

  group('A2 + A6: SettingsSectionJumpBar, CoverBadge & FushiBottomActionBar', () {
    for (final bool apple in const <bool>[false, true]) {
      testWidgets(
        '${apple ? 'Apple' : 'MD3'} SettingsSectionJumpBar grows at 2.0x',
        (WidgetTester tester) async {
          await _pumpMatrix(
            tester,
            apple: apple,
            textScale: 2.0,
            child: SizedBox(
              width: 360,
              child: SettingsSectionJumpBar(
                sections: const <(String, String)>[
                  ('a', _kCjkSample),
                  ('b', _kThaiSample),
                  ('c', _kGermanLong),
                ],
                activeId: 'a',
                onSelected: (String _) {},
              ),
            ),
          );
          expect(tester.takeException(), isNull);
          final Rect barRect = tester.getRect(
            find.byType(SettingsSectionJumpBar),
          );
          expect(barRect.height, greaterThan(44));
        },
      );
    }

    testWidgets('CoverBadge constrains long labels in narrow slot without '
        'overflow', (WidgetTester tester) async {
      await _pumpMatrix(
        tester,
        apple: false,
        textScale: 2.0,
        child: const SizedBox(
          width: 96,
          child: CoverBadge(
            icon: Icons.subtitles_outlined,
            label: _kGermanLong,
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final Rect badgeRect = tester.getRect(find.byType(CoverBadge));
      expect(badgeRect.width, lessThanOrEqualTo(96.5));
    });

    for (final bool apple in const <bool>[false, true]) {
      testWidgets(
        '${apple ? 'Apple' : 'MD3'} FushiBottomActionBar stacks on narrow '
        'width at 2.0x without crushing leading to 0px',
        (WidgetTester tester) async {
          const Key leadingKey = ValueKey<String>('bar-leading');
          await _pumpMatrix(
            tester,
            apple: apple,
            surfaceSize: const Size(320, 640),
            textScale: 2.0,
            child: SizedBox(
              width: 280,
              child: FushiBottomActionBar(
                leading: const Text(
                  '3 items selected',
                  key: leadingKey,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                actions: <Widget>[
                  FushiTextButton(
                    onPressed: () {},
                    child: const Text('Abbrechen'),
                  ),
                  FushiFilledButton(
                    onPressed: () {},
                    child: const Text('Übernehmen'),
                  ),
                ],
              ),
            ),
          );

          expect(tester.takeException(), isNull);
          final Rect leadingRect = tester.getRect(find.byKey(leadingKey));
          final Rect actionRect = tester.getRect(find.text('Übernehmen'));
          expect(
            leadingRect.width,
            greaterThan(100),
            reason:
                'leading label must not be squeezed to 0px by trailing actions',
          );
          expect(
            actionRect.top,
            greaterThanOrEqualTo(leadingRect.bottom),
            reason:
                'trailing actions should fall back to a second row when tight',
          );
        },
      );
    }
  });

  group('FushiBottomActionBar as Scaffold.bottomNavigationBar', () {
    for (final bool apple in const <bool>[false, true]) {
      for (final bool withLeading in const <bool>[false, true]) {
        testWidgets(
          '${apple ? 'Apple' : 'MD3'} ${withLeading ? 'leading + ' : ''}'
          'actions bar keeps its content height and leaves the body visible',
          (WidgetTester tester) async {
            const Key bodyKey = ValueKey<String>('page-body');
            await _pumpMatrix(
              tester,
              apple: apple,
              surfaceSize: const Size(800, 600),
              child: Scaffold(
                body: const SizedBox.expand(key: bodyKey),
                bottomNavigationBar: FushiBottomActionBar(
                  leading: withLeading ? const Text('3 selected') : null,
                  actions: <Widget>[
                    FushiTextButton(
                      onPressed: () {},
                      child: const Text('Reset'),
                    ),
                    FushiFilledButton(
                      onPressed: () {},
                      child: const Text('Save'),
                    ),
                  ],
                ),
              ),
            );
            expect(
              tester.getSize(find.byType(FushiBottomActionBar)).height,
              lessThan(120),
            );
            expect(
              tester.getSize(find.byKey(bodyKey)).height,
              greaterThan(480),
            );
          },
        );
      }
    }
  });

  group('A5: Cupertino locale/fallback & tall-script line-height floor', () {
    const List<String> tallLocales = <String>[
      'ja',
      'zh',
      'ko',
      'th',
      'vi',
      'my',
      'lo',
      'km',
      'hi',
      'ar',
      'fa',
      'ur',
      'he',
      'ta',
      'te',
      'bn',
    ];

    test('fushiCupertinoTheme preserves locale, fallback chain & tall-script '
        '1.4 line-height floor', () {
      final ColorScheme scheme = ColorScheme.fromSeed(seedColor: Colors.indigo);
      const List<String> fallback = <String>['Noto Sans Thai', 'Noto Sans CJK'];
      for (final String code in tallLocales) {
        final Locale locale = Locale(code);
        final CupertinoThemeData cupertino = fushiCupertinoTheme(
          scheme,
          fontFamily: 'CustomUI',
          fontFamilyFallback: fallback,
          locale: locale,
        );
        final TextStyle body = cupertino.textTheme.textStyle;
        expect(body.locale, locale, reason: 'locale preserved for $code');
        expect(
          body.fontFamilyFallback,
          fallback,
          reason: 'fallback preserved for $code',
        );
        expect(
          body.height,
          greaterThanOrEqualTo(kFushiCjkMinLineHeight),
          reason: 'tall script $code gets >= 1.4 line-height floor',
        );
        expect(fushiTypeNeedsTallLineHeight(body), isTrue);
      }
    });

    test('badge text line-height leaves room for ascenders/descenders', () {
      final ThemeData theme = _buildMatrixTheme(
        apple: false,
        locale: const Locale('th'),
      );
      expect(theme.badgeTheme.textStyle?.height, greaterThanOrEqualTo(1.2));
    });
  });
}
