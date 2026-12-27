import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show Expression;
import 'package:drift/drift.dart' hide Expression, isNotNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/settings/material_settings_renderer.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_schema.dart';
import 'package:fushi/src/shortcuts/global_navigation.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/glass_unwrap.dart';
import '../helpers/shortcut_scope.dart';

/// TODO-776「查词弹窗配置一行显示 N 个词典（实验性）」。一个词条内多词典块原本是
/// 纵向单列；新功能改为同一词条内每行并排 N 个（N=1 退化为现状单列）。列数由
/// PreferencesRepository.popupDictionaryColumns（1..4）经 CSS 变量 --dict-columns
/// 注入 popup 文档，CSS grid `repeat(var(--dict-columns,1), minmax(0,1fr))` 渲染。
///
/// 这里验证三层契约：
///  1. 源码守卫：popup.css 的 grid 规则真实存在、只用 column-gap（不含 row-gap/
///     裸 gap，避免 N=1 时 gap+margin 叠成双倍纵向间距破坏老用户默认观感）。
///  2. 源码守卫：--dict-columns 只由**静态注入段**的 `_themeVariablesJs` 随其余主题
///     变量一起注入，`dictionary_popup_webview.dart` 里**不得**再有第二份
///     `setProperty('--dict-columns')` 拷贝（第二份会漏 eink / 卡底色）。
///     注：这条早年确实由 webview 注入，注释一直没跟上搬家——下面 :250 的断言
///     钉的正是「webview 里不许有」，与旧描述完全相反。
///  3. UI 行为：真实 schema 的 Result Display 组里有这条滑块，min1/max4/divisions3，
///     副标题带「实验性」后缀。
void main() {
  FushiDatabase testDb() {
    return FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
  }

  /// 轻量 AppModel：不跑 initialise()，但用真实 PreferencesRepository 接上
  /// prefsRepo，让 appModel.popupDictionary.popupDictionaryColumns 读到真实偏好。TODO-1357 起未设过
  /// 时按平台三态解析——flutter test 跑在桌面 host（isDesktopPlatform=true），故默认 2。
  Future<AppModel> prefsBackedAppModel(FushiDatabase db) async {
    final PreferencesRepository prefsRepo = PreferencesRepository(db);
    await prefsRepo.loadFromDb();
    final Directory tempDir = Directory.systemTemp.createTempSync(
      'fushi_popup_columns_',
    );
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });
    final AppModel appModel = AppModel(testPlatformServices());
    return appModel
      ..wireLocalAudioForTesting(
        prefsRepo: prefsRepo,
        databaseDirectory: tempDir,
      )
      ..wireDatabaseForTesting(db);
  }

  /// 从真实 schema 里取出 lookup.popup_dictionary_columns 这一条（保证测的是生产
  /// 配置，不是测试自拟副本），包成单 section destination 渲染。
  SettingsSliderItem columnsItem(SettingsContext settingsContext) {
    return buildSettingsSchema(settingsContext)
        .expand((SettingsDestination d) => d.sections)
        .expand((SettingsSection s) => s.items)
        .whereType<SettingsSliderItem>()
        .firstWhere(
          (SettingsSliderItem i) => i.id == 'lookup.popup_dictionary_columns',
        );
  }

  SettingsDestination columnsOnlyDestination(SettingsContext settingsContext) {
    return SettingsDestination(
      id: SettingsDestinationId.lookup,
      title: t.popup_dictionary_max_columns,
      icon: Icons.view_column_outlined,
      sections: <SettingsSection>[
        SettingsSection(items: <SettingsItem>[columnsItem(settingsContext)]),
      ],
    );
  }

  Widget buildHarness(AppModel appModel) {
    final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
    return ProviderScope(
      overrides: <Override>[appProvider.overrideWith((Ref ref) => appModel)],
      child: MaterialApp(
        navigatorKey: navKey,
        theme: ThemeData.light(useMaterial3: true),
        builder: (BuildContext context, Widget? child) =>
            wrapWithGlobalNavigation(
              registry: defaultShortcutRegistry(),
              navigatorKey: navKey,
              child: child!,
            ),
        home: Scaffold(
          body: Consumer(
            builder: (BuildContext context, WidgetRef ref, _) {
              return StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  final SettingsContext live = SettingsContext(
                    context: context,
                    ref: ref,
                    readerSource: ReaderFushiSource.instance,
                    refresh: () => setState(() {}),
                  );
                  return const MaterialSettingsRenderer().buildDetailContent(
                    settingsContext: live,
                    destination: columnsOnlyDestination(live),
                    shrinkWrap: true,
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  late FushiDatabase db;

  setUp(() async {
    db = testDb();
    MediaSource.setDatabase(db);
    final ReaderSettings readerSettings = ReaderSettings(db);
    await readerSettings.refreshFromDb();
    ReaderFushiSource.readerSettings = readerSettings;
  });

  tearDown(() async {
    ReaderFushiSource.readerSettings = null;
    await db.close();
  });

  group('popup dictionary columns slider (Result Display group)', () {
    testWidgets('renders a 1..4 slider with the experimental subtitle suffix', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(buildHarness(await prefsBackedAppModel(db)));
      await tester.pump();

      final Slider slider = tester.widget<Slider>(
        glassUnwrap<Slider>(find.byType(Slider)),
      );
      expect(slider.min, 1, reason: 'N=1 是退化的经典单列下界');
      expect(slider.max, 4);
      expect(slider.divisions, 3, reason: '1..4 共 4 档 = 3 个 division');

      // 标题 + 实时读数（titleReadout）。BUG-806：桌面（测试 host = 桌面）未设「最多列数」
      // 默认放宽到 3（自动填充、由 popup.js 视口收敛兜底）。MD3 重设计后读数不再
      // 拼进标题，而是常驻在滑条右侧的读数槽（AdaptiveSettingsSliderRow._buildMd3）。
      expect(find.text(t.popup_dictionary_max_columns), findsOneWidget);
      expect(
        find.text('3'),
        findsOneWidget,
        reason: 'BUG-806：桌面「最多列数」默认 3，行内带实时读数',
      );

      // 副标题 = hint 本身，渲染成单个 Text。
      // 实验性后缀已按用户要求整体删除（settings_experimental_suffix key 连同它的
      // 四个叠加点一并移除），守卫见 test/i18n/no_experimental_labels_guard_test.dart。
      expect(
        find.text(t.popup_dictionary_max_columns_hint),
        findsOneWidget,
        reason: '副标题展示 hint 文案',
      );
    });

    testWidgets(
      'schema item is the production lookup.popup_dictionary_columns',
      (WidgetTester tester) async {
        final AppModel appModel = await prefsBackedAppModel(db);
        late SettingsContext probe;
        await tester.pumpWidget(
          ProviderScope(
            overrides: <Override>[
              appProvider.overrideWith((Ref ref) => appModel),
            ],
            child: MaterialApp(
              home: Consumer(
                builder: (BuildContext context, WidgetRef ref, _) {
                  probe = SettingsContext(
                    context: context,
                    ref: ref,
                    readerSource: ReaderFushiSource.instance,
                    refresh: () {},
                  );
                  return const SizedBox();
                },
              ),
            ),
          ),
        );
        await tester.pump();

        final SettingsSliderItem item = columnsItem(probe);
        expect(item.min, 1);
        expect(item.max, 4);
        expect(item.divisions, 3);
        expect(item.titleReadout, isTrue);
        expect(item.label?.call(2), '2');
        // value bridges the int preference into the slider's double space.
        expect(
          item.value(probe),
          appModel.popupDictionary.popupDictionaryColumns.toDouble(),
        );
      },
    );
  });

  group('source guard (anti-regression)', () {
    test('popup.css grid uses --dict-columns and column-gap only (no gap)', () {
      final String css = File(
        'assets/popup/popup.css',
      ).readAsStringSync().replaceAll('\r\n', '\n');

      final String rule = methodBody(
        css,
        '.glossary-section > .category-body {',
      );

      expect(rule, contains('display: grid'));
      expect(
        rule,
        contains('repeat(var(--dict-columns'),
        reason: '列数由 --dict-columns 驱动，缺省回退 1',
      );
      expect(rule, contains('minmax(0, 1fr)'));
      expect(
        rule,
        contains('column-gap'),
        reason: '只用 column-gap（列间），纵向 margin 不碰',
      );

      // C 维度必修：该规则块绝对不能出现 row-gap 或裸 gap —— 否则 grid 不塌缩
      // margin，N=1 时纵向间距 = gap + margin(3px) = 双倍，破坏所有用户默认观感。
      expect(
        rule,
        isNot(contains('row-gap')),
        reason: 'row-gap 会和 .glossary-group 的 margin-top:3px 叠成双倍纵向间距',
      );
      expect(
        RegExp(r'(^|[^-])gap\s*:').hasMatch(rule),
        isFalse,
        reason: '裸 gap（行+列）同样会引入双倍纵向间距，只允许 column-gap',
      );
    });

    test('popup.css keeps the inherited row margin + narrow-column guards', () {
      final String css = File(
        'assets/popup/popup.css',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      // 行内纵向间距仍由 .glossary-group margin-top:3px 提供（N=1 与现状一致）。
      expect(
        css,
        contains('.glossary-section > .category-body > .glossary-group {'),
        reason: 'glossary-group 行 margin 规则不得消失',
      );
      expect(css, contains('margin-top: 3px'));
      expect(css, contains('min-width: 0'), reason: '长内容不得撑破 1fr 列');
      expect(
        css,
        contains('.glossary-group img {'),
        reason: '宽图必须 max-width:100% 收进窄列',
      );
    });

    test('in-app popup injects --dict-columns via the shared theme vars', () {
      // BUG-2039 ③：主题变量段只有 popup_settings_injection 一份真相源；
      // dictionary_popup_webview 不再自拼删减版拷贝，主题热切换重注的是同一段。
      final String injection = File(
        'lib/src/pages/implementations/popup_settings_injection.dart',
      ).readAsStringSync();
      expect(injection, contains('popupDictionaryColumns'), reason: '必须读偏好的列数');
      final int themeFnStart = injection.indexOf('String _themeVariablesJs({');
      expect(themeFnStart, isNonNegative);
      final int injectAt = injection.indexOf("setProperty('--dict-columns'");
      expect(
        injectAt,
        greaterThan(themeFnStart),
        reason: '--dict-columns 应在 _themeVariablesJs 内随主题变量一起注入',
      );

      final String dart = File(
        'lib/src/pages/implementations/dictionary_popup_webview.dart',
      ).readAsStringSync();
      expect(
        dart,
        isNot(contains("setProperty('--dict-columns'")),
        reason: '弹窗 WebView 不得再维护第二份主题变量拷贝（会漏 eink / 卡底色）',
      );
      expect(
        dart,
        contains('_buildStaticSettings().themeVarsJs'),
        reason: '主题热切换必须重注静态段产物里的同一段主题变量',
      );
    });

    test('schema slider bridges the int preference (no double in storage)', () {
      final DartSource lookupAst = DartSource.library(
        'lib/src/settings/settings_schema_lookup.dart',
      );
      final List<Expression> matches =
          callsNamed(lookupAst.unit, 'SettingsSliderItem')
              .where(
                (Expression e) => sameCode(
                  namedArgumentsOf(e)['id']?.toSource() ?? '',
                  "'lookup.popup_dictionary_columns'",
                ),
              )
              .toList();
      expect(matches, hasLength(1));
      final String block = lookupAst.code(matches.single);

      expect(block, contains('min: 1'));
      expect(block, contains('max: 4'));
      expect(block, contains('divisions: 3'));
      expect(block, contains('titleReadout: true'));
      // 「副标题必须标注实验性」这条断言已删除：应用户要求，实验性标注整体从界面
      // 移除。反向守卫见 test/i18n/no_experimental_labels_guard_test.dart。
      expect(
        block,
        contains('subtitle: t.popup_dictionary_max_columns_hint'),
        reason: '副标题仍展示 hint 文案（确认上面那条不是因为整块读空而假绿）',
      );
      // int↔double 桥接：value 用 .toDouble()，onChanged 用 .round()。
      expect(
        block,
        contains('.toDouble()'),
        reason: 'value 把 int 偏好桥接成滑条 double',
      );
      expect(
        block,
        contains('.round()'),
        reason: 'onChanged 把滑条 double 收回 int 偏好',
      );
    });
  });
}
