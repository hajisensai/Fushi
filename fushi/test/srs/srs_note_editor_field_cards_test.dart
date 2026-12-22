// 编辑复习笔记页的字段分区（拍板 Z58zEM6kX_ 设计图）：每组字段各成一张卡、各类内容同一种底框、
// 编辑态底框与字段名换强调色、键盘弹出后正在编辑的字段仍可见。M3E / Apple × 浅 / 深，外加墨水屏。
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_well.dart';
import 'package:fushi/src/pages/implementations/srs/srs_note_editor_page.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';
import 'srs_test_support.dart';

const Map<String, String> _fields = <String, String>{
  'Term': '春雨',
  'TermFurigana': '春雨[はるさめ]',
  'TermReading': 'はるさめ',
  'TermAudio': '[sound:harusame.mp3]',
  'Media': '<img src="rain.png">',
  'Sentence': '昨日の夜から<b>春雨</b>が降っている。',
  'MainDefinition':
      '<div class="yomitan-glossary"><ol><li>春に静かに降る雨。</li></ol></div>',
};

/// 每一类内容各取一个字段：底框的 key。
const Map<String, String> _wells = <String, String>{
  '文字': 'srs-field-well-Term',
  '注音': 'srs-field-well-TermFurigana',
  '音频': 'srs-sound-TermAudio-0',
  '图片': 'srs-field-well-Media',
  '释义': 'srs-field-preview-MainDefinition',
};

Finder _key(String k) => find.byKey(ValueKey<String>(k));

Future<void> _pump(
  WidgetTester tester, {
  bool apple = false,
  bool dark = false,
  bool eink = false,
  Size size = const Size(412, 3200),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final (FushiDatabase db, SrsDbStore store) = (await tester.runAsync(
    () => openSrsTestStore(),
  ))!;
  addTearDown(() => tester.runAsync(db.close));
  final String note = (await tester.runAsync(
    () => store.createNote(
      noteTypeId: store.fushiCardNoteTypeId,
      fieldsById: <String, String>{
        for (final MapEntry<String, String> e in _fields.entries)
          srsFushiCardFieldId(kSrsTestProfile, e.key): e.value,
      },
    ),
  ))!;
  final AppModel app = AppModel(testPlatformServices());
  await ensureMemoryDictionaries(app, tester: tester);
  final ColorScheme scheme = ColorScheme.fromSeed(
    seedColor: Colors.teal,
    brightness: dark ? Brightness.dark : Brightness.light,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        appProvider.overrideWith((Ref ref) => app),
        srsStoreProvider.overrideWith((Ref ref) async => store),
        srsMediaStoreProvider.overrideWith(
          (Ref ref) async => null as SrsMediaStore?,
        ),
        srsCardFaceBuilderProvider.overrideWithValue(
          (BuildContext context, SrsCardFace face) =>
              SrsPlainCardFace(face: face),
        ),
      ],
      child: TranslationProvider(
        child: MaterialApp(
          theme: buildFushiThemeData(
            scheme: scheme,
            textTheme: dark
                ? Typography.material2021().white
                : Typography.material2021().black,
            glass: FushiGlassMaterial.off,
            glassDesign: apple,
            eink: eink,
          ),
          builder: (BuildContext context, Widget? child) =>
              FushiGlassScope(child: child!),
          home: SrsNoteEditorPage(noteId: note),
        ),
      ),
    ),
  );
  await srsSettle(tester, minRounds: 12);
  await tester.pump(const Duration(seconds: 1));
}

/// 状态变化 → 重建 → 补间起步 → 落定（第一帧只启动 ticker，不推进）。
Future<void> _animate(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.pump();
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

/// 底框画出来的样子（目标值，不是补间中途）。
({Color? fill, BorderRadiusGeometry? radius, BorderSide side}) _look(
  WidgetTester tester,
  Finder well,
) {
  final AnimatedContainer box = tester.widget<AnimatedContainer>(
    find.descendant(of: well, matching: find.byType(AnimatedContainer)).first,
  );
  final BoxDecoration base = box.decoration! as BoxDecoration;
  final BoxDecoration front = box.foregroundDecoration! as BoxDecoration;
  return (
    fill: base.color,
    radius: base.borderRadius,
    side: (front.border! as Border).top,
  );
}

/// 字段名此刻的有效样式（DefaultTextStyle 补间落定后）。
TextStyle _labelStyle(WidgetTester tester, String field) =>
    DefaultTextStyle.of(tester.element(_key('srs-field-label-$field'))).style;

Element _cardOf(WidgetTester tester, String key) => tester.element(
  find.ancestor(of: _key(key), matching: find.byType(FushiCard)).first,
);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  for (final (bool apple, bool dark) in <(bool, bool)>[
    (false, false),
    (false, true),
    (true, false),
    (true, true),
  ]) {
    final String name = '${apple ? 'Apple' : 'M3E'} ${dark ? 'dark' : 'light'}';

    testWidgets('[$name] 每组一张卡；各类内容同一种底框，且与卡底分得开', (WidgetTester tester) async {
      await _pump(tester, apple: apple, dark: dark);
      final List<String> keys = _wells.values.toList();

      // 分组：词条、读音、多媒体、释义各在自己的卡里；同组的两个字段共一张卡。
      final Set<Element> cards = <Element>{
        for (final String field in <String>[
          'Term',
          'TermReading',
          'Media',
          'Sentence',
          'MainDefinition',
        ])
          _cardOf(tester, 'srs-field-$field'),
      };
      expect(cards, hasLength(5));
      expect(
        _cardOf(tester, 'srs-field-Term'),
        _cardOf(tester, 'srs-field-TermFurigana'),
      );
      // 组名在卡外。
      expect(
        find.ancestor(
          of: find.byWidgetPredicate(
            (Widget w) =>
                w is Text &&
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith(
                  'srs-note-group-',
                ),
          ),
          matching: find.byType(FushiCard),
        ),
        findsNothing,
      );

      final look = _look(tester, _key(keys.first));
      for (final MapEntry<String, String> e in _wells.entries) {
        expect(_key(e.value), findsOneWidget, reason: e.key);
        expect(_look(tester, _key(e.value)), look, reason: '${e.key}底框不一致');
      }
      final BuildContext context = tester.element(_key(keys.first));
      final ColorScheme scheme = Theme.of(context).colorScheme;
      if (apple) {
        expect(look.fill, dark ? const Color(0xFF2C2C2E) : Colors.white);
        expect(look.radius, BorderRadius.circular(10));
        expect(look.side.width, 0.5);
      } else {
        expect(look.fill, scheme.surfaceContainerLowest);
        expect(look.radius, BorderRadius.circular(12));
        expect(look.side, BorderSide(color: scheme.outlineVariant));
      }
      expect(srsFieldGroupCardColor(context), isNot(look.fill));

      final TextStyle label = _labelStyle(tester, 'Term');
      expect(label.color, scheme.onSurface);
      expect(label.fontWeight, FontWeight.w600);
      await _unmount(tester);
    });

    testWidgets('[$name] 正在编辑：底框与字段名换强调色，尺寸不变；失焦复原', (
      WidgetTester tester,
    ) async {
      await _pump(tester, apple: apple, dark: dark);
      final Finder well = _key('srs-field-well-Term');
      final Size before = tester.getSize(well);
      final Color accent = srsFieldAccentOf(tester.element(well));

      final EditableText input = tester.widget<EditableText>(
        find.descendant(of: well, matching: find.byType(EditableText)),
      );
      await tester.tap(
        find.descendant(of: well, matching: find.byType(EditableText)),
      );
      await _animate(tester);
      expect(_look(tester, well).side.color, accent);
      expect(_look(tester, well).side.width, apple ? 1 : 2);
      expect(_labelStyle(tester, 'Term').color, accent);
      expect(_key('srs-format-bold-Term'), findsOneWidget);
      // 尾部辅助钮在 Apple 下只在聚焦时出现，不改底框宽度；高度也不跳。
      expect(tester.getSize(well), before);
      // 只有这一个字段进编辑态。
      expect(
        _look(tester, _key('srs-field-well-Sentence')).side.color,
        isNot(accent),
      );

      input.focusNode.unfocus();
      await _animate(tester);
      expect(_look(tester, well).side.color, isNot(accent));
      expect(_labelStyle(tester, 'Term').color, isNot(accent));
      await _unmount(tester);
    });

    testWidgets('[$name] 手机弹出键盘：正在编辑的字段、字段名与格式工具条都在键盘上方', (
      WidgetTester tester,
    ) async {
      const Size phone = Size(390, 844);
      const double keyboard = 320;
      await _pump(tester, apple: apple, dark: dark, size: phone);
      final Finder well = _key('srs-field-well-Sentence');
      // 滚到字段贴着屏幕底（键盘一弹就会被盖住的位置）。
      final ScrollPosition position = Scrollable.of(
        tester.element(well),
      ).position;
      position.jumpTo(
        position.pixels + tester.getRect(well).bottom - (phone.height - 24),
      );
      await tester.pump();
      expect(
        tester.getRect(well).bottom,
        moreOrLessEquals(phone.height - 24, epsilon: 1),
      );

      await tester.showKeyboard(
        find.descendant(of: well, matching: find.byType(EditableText)),
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
      await tester.pump();
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      const double visibleBottom = 844 - keyboard;
      expect(tester.getRect(well).bottom, lessThanOrEqualTo(visibleBottom));
      expect(
        tester.getRect(_key('srs-format-bold-Sentence')).bottom,
        lessThanOrEqualTo(visibleBottom),
      );
      expect(
        // 顶栏浮在内容上：字段名也不能钻到它下面。
        tester.getRect(_key('srs-field-label-Sentence')).top,
        greaterThanOrEqualTo(
          tester.getRect(_key('srs_note_save').first).bottom,
        ),
      );
      await _unmount(tester);
    });
  }

  testWidgets('在排版里改字：带着焦点直接收起，再打开时字段名不是编辑态', (WidgetTester tester) async {
    await _pump(tester);
    final Finder toggle = _key('srs-field-parts-MainDefinition');
    final Color accent = srsFieldAccentOf(tester.element(toggle));
    Color? label() => _labelStyle(tester, 'MainDefinition').color;

    await tester.tap(toggle);
    await _animate(tester);
    expect(label(), isNot(accent));
    await tester.tap(
      find.descendant(
        of: _key('srs-field-layout-MainDefinition-0'),
        matching: find.byType(EditableText),
      ),
    );
    await _animate(tester);
    expect(label(), accent);

    await tester.tap(toggle);
    await _animate(tester);
    expect(_key('srs-field-layout-MainDefinition'), findsNothing);
    expect(label(), isNot(accent));
    await tester.tap(toggle);
    await _animate(tester);
    expect(_key('srs-field-layout-MainDefinition'), findsOneWidget);
    expect(label(), isNot(accent));
    await _unmount(tester);
  });

  testWidgets('更多字段：展开后各组同样各成一张卡，收起不丢输入框', (WidgetTester tester) async {
    await _pump(tester);
    final Finder groupCards = find.byWidgetPredicate(
      (Widget w) =>
          w is FushiCard &&
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('srs-note-group-card-'),
    );
    final int before = groupCards.evaluate().length;
    await tester.tap(_key('srs-note-more-fields'));
    await _animate(tester);
    expect(groupCards.evaluate().length, greaterThan(before + 1));
    await tester.tap(_key('srs-note-more-fields'));
    await _animate(tester);
    expect(groupCards.evaluate().length, before);
    await _unmount(tester);
  });

  testWidgets('墨水屏：底框是描边方框，不靠灰阶', (WidgetTester tester) async {
    await _pump(tester, eink: true);
    final Finder well = _key('srs-field-well-Term');
    final ColorScheme scheme = Theme.of(tester.element(well)).colorScheme;
    final look = _look(tester, well);
    expect(look.fill, scheme.surface);
    expect(look.side, BorderSide(color: scheme.outline));
    await _unmount(tester);
  });
}
