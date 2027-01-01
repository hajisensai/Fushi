import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/import/text_chapter_section.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_detector.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/pump_real_until.dart';

ThemeData _appleTheme() => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
  textTheme: Typography.material2021().black,
  glass: FushiGlassMaterial.minimal,
  glassDesign: true,
).copyWith(platform: TargetPlatform.windows);

/// 不起 isolate 的识别；`slow` 当成停不下来的正则。
Future<List<TextHeading>> _preview(
  String content, {
  required TextChapterRule rule,
}) async {
  if (rule.pattern == 'slow') throw TimeoutException('slow');
  if (content == 'broken' && rule.format == TextChapterFormat.automatic) {
    throw StateError('native library missing');
  }
  return detectTextHeadings(textBookLines(content), rule: rule);
}

void main() {
  late Directory tmp;
  late List<TextChapterRule?> rules;

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    tmp = Directory.systemTemp.createTempSync('text_chapter_section_');
    rules = <TextChapterRule?>[];
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  String write(String name, String content) {
    final File file = File('${tmp.path}/$name')..writeAsStringSync(content);
    return file.path;
  }

  Future<void> settle(WidgetTester tester) async {
    // 先出一帧：刚换的写法 / 文件要重建后才显示「正在识别」。
    await tester.pump();
    await pumpRealUntil(
      tester,
      () =>
          find.byType(TextChapterSection).evaluate().isNotEmpty &&
          find.text(t.book_import_chapters_loading).evaluate().isEmpty,
      what: 'the chapter count or an error replaces the loading text',
    );
    await tester.pumpAndSettle();
  }

  Future<void> show(
    WidgetTester tester,
    String path, {
    bool apple = false,
    bool expand = true,
    TextChapterRule initialRule = TextChapterRule.automatic,
  }) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: apple ? _appleTheme() : null,
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) {
                expect(isGlassDesign(context), apple);
                return SingleChildScrollView(
                  child: TextChapterSection(
                    path: path,
                    preview: _preview,
                    onRuleChanged: rules.add,
                    initialRule: initialRule,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    if (expand) {
      await tester.tap(find.text(t.book_import_chapters_title));
      await tester.pumpAndSettle();
    }
  }

  void select(WidgetTester tester, TextChapterFormat format) => tester
      .widget<AdaptiveSettingsPickerRow<TextChapterFormat>>(
        find.byType(AdaptiveSettingsPickerRow<TextChapterFormat>),
      )
      .onChanged(format);

  Future<void> type(WidgetTester tester, String pattern) async {
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey<String>('text-chapter-pattern')),
        matching: find.byType(EditableText),
      ),
      pattern,
    );
    await tester.pump(TextChapterSection.patternDebounce);
    await settle(tester);
  }

  const String novel = '第一卷 风云\n第一章 起\n正文\n第二章 承\n正文\n== 甲 ==\n正文';

  for (final bool apple in <bool>[false, true]) {
    final String design = apple ? 'apple' : 'md3';

    testWidgets('$design: count while collapsed, titles when expanded', (
      WidgetTester tester,
    ) async {
      final String path = write('a.txt', novel);
      await show(tester, path, apple: apple, expand: false);
      expect(find.text(t.book_import_chapters_count(count: 3)), findsOneWidget);
      expect(find.text('第一章 起'), findsNothing);

      await show(tester, path, apple: apple);
      for (final String title in <String>['第一卷 风云', '第一章 起', '第二章 承']) {
        expect(find.text(title), findsOneWidget);
      }
      expect(
        tester.getTopLeft(find.text('第一章 起')).dx,
        greaterThan(tester.getTopLeft(find.text('第一卷 风云')).dx),
        reason: 'chapters are indented under their volume',
      );
      expect(rules, isEmpty, reason: 'automatic is the caller default');
      expect(tester.takeException(), isNull);
    });

    testWidgets('$design: custom pattern', (WidgetTester tester) async {
      await show(tester, write('a.txt', novel), apple: apple);
      select(tester, TextChapterFormat.custom);
      await settle(tester);
      expect(find.text(t.book_import_chapters_pattern_hint), findsOneWidget);
      expect(rules.last, isNull, reason: 'nothing usable to import with yet');

      await type(tester, '(');
      expect(find.text(t.book_import_chapters_pattern_invalid), findsWidgets);
      expect(rules.last, isNull);

      await type(tester, 'slow');
      expect(find.text(t.book_import_chapters_pattern_slow), findsWidgets);
      expect(rules.last, isNull);

      await type(tester, r'^==.+==$');
      expect(find.text('== 甲 =='), findsOneWidget);
      expect(find.text('第一章 起'), findsNothing);
      expect(rules.last, const TextChapterRule.custom(r'^==.+==$'));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('choosing a format previews and reports it', (
    WidgetTester tester,
  ) async {
    await show(tester, write('a.txt', novel));
    select(tester, TextChapterFormat.none);
    await settle(tester);
    expect(find.text(t.book_import_chapters_none), findsOneWidget);
    expect(rules, <TextChapterRule>[
      const TextChapterRule(TextChapterFormat.none),
    ]);
  });

  testWidgets('another file goes back to automatic', (
    WidgetTester tester,
  ) async {
    await show(tester, write('a.txt', novel));
    select(tester, TextChapterFormat.none);
    await settle(tester);
    await show(tester, write('b.txt', '第1章 甲\n正文\n第2章 乙\n正文'), expand: false);
    expect(find.text('第1章 甲'), findsOneWidget);
  });

  testWidgets('starts from the stored rule and previews with it', (
    WidgetTester tester,
  ) async {
    const TextChapterRule stored = TextChapterRule.custom(r'^==.+==$');
    await show(tester, write('a.txt', novel), initialRule: stored);
    expect(
      tester
          .widget<AdaptiveSettingsPickerRow<TextChapterFormat>>(
            find.byType(AdaptiveSettingsPickerRow<TextChapterFormat>),
          )
          .selected,
      TextChapterFormat.custom,
    );
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      stored.pattern,
    );
    expect(find.text('== 甲 =='), findsOneWidget);
    expect(find.text('第一章 起'), findsNothing);
    expect(rules, <TextChapterRule?>[null, stored]);
  });

  testWidgets('follows the default until the user picks a format', (
    WidgetTester tester,
  ) async {
    final String path = write('a.txt', novel);
    const TextChapterRule none = TextChapterRule(TextChapterFormat.none);
    await show(tester, path, expand: false);
    await show(tester, path, initialRule: none);
    expect(find.text(t.book_import_chapters_none), findsOneWidget);
    expect(rules.last, none);

    select(tester, TextChapterFormat.symbol);
    await settle(tester);
    final int reported = rules.length;
    await show(tester, path, expand: false);
    expect(rules, hasLength(reported));
    expect(rules.last, const TextChapterRule(TextChapterFormat.symbol));
  });

  testWidgets('a file that cannot be read says so', (
    WidgetTester tester,
  ) async {
    await show(tester, '${tmp.path}/missing.txt');
    expect(find.text(t.book_import_chapters_unreadable), findsOneWidget);
  });

  testWidgets('a detector that breaks says so instead of loading forever', (
    WidgetTester tester,
  ) async {
    await show(tester, write('a.txt', 'broken'));
    expect(find.text(t.book_import_chapters_failed), findsOneWidget);

    // 换一种写法重来一遍，失败的那次不挡路。
    select(tester, TextChapterFormat.none);
    await settle(tester);
    expect(find.text(t.book_import_chapters_none), findsOneWidget);
  });
}
