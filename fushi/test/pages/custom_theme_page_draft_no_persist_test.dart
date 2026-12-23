import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/custom_theme_page.dart';
import 'package:fushi/src/settings/settings_actions.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';

/// BUG-1841：主题 swatch 行的「+新建」圈和「编辑」按钮（当前不在自定义主题上时）
/// 以前先 `upsertCustomTheme` 一条空主题再进编辑页——用户只是点开看看、什么都
/// 没改、直接返回，列表也已经多了一个主题。修后入口只 push 一个
/// `CustomThemePage(themeId: null)` 草稿，只有编辑页里点「应用」才写列表。
/// 这里用记录型 AppModel 直接断言 upsert 的调用次数与时机。
///
/// BUG-1894：其中「编辑按钮在没有活跃自定义主题时也开空草稿」这一支已被移除——
/// 它与「+」卡片行为完全相同，构成同一行里的重复入口。现在该状态下按钮禁用，
/// 空草稿入口唯一保留在「+」上；BUG-1841 的不落库不变式仍由本文件继续守。
class _RecordingAppModel extends AppModel {
  _RecordingAppModel({
    List<CustomThemeEntry> themes = const <CustomThemeEntry>[],
    String themeKey = 'system-theme',
  }) : _themes = List<CustomThemeEntry>.from(themes),
       _themeKey = themeKey,
       super(testPlatformServices()) {
    themeNotifier = _RecordingAppModelTheme(this);
  }

  final List<CustomThemeEntry> _themes;
  String _themeKey;
  final List<CustomThemeEntry> upserts = <CustomThemeEntry>[];
  final List<String> themeKeyWrites = <String>[];

  /// 经用户选主题入口 [pickAppThemeKey] 的写入（色卡点选、编辑页「应用」）。
  final List<String> themePicks = <String>[];

  /// 当前覆盖主题配色的取色来源（测试可改）。
  ThemeAccentOverrideSource? overrideSource;

  /// 主题替身改了生效主题：像生产里主题变更转发那样通知本模型的监听者。
  void themeChanged() => notifyListeners();
}

/// [_RecordingAppModel] 覆写的 [ThemeNotifier] 成员。
class _RecordingAppModelTheme extends Fake implements ThemeNotifier {
  _RecordingAppModelTheme(this._app);

  final _RecordingAppModel _app;

  @override
  List<CustomThemeEntry> get customThemes =>
      List<CustomThemeEntry>.unmodifiable(_app._themes);

  @override
  CustomThemeEntry? customThemeById(String id) {
    for (final CustomThemeEntry e in _app._themes) {
      if (e.id == id) return e;
    }
    return null;
  }

  @override
  CustomThemeEntry? get activeCustomThemeEntry {
    const String prefix = 'custom-theme:';
    if (!_app._themeKey.startsWith(prefix)) return null;
    return customThemeById(_app._themeKey.substring(prefix.length));
  }

  @override
  Future<void> upsertCustomTheme(CustomThemeEntry entry) async {
    _app.upserts.add(entry);
    final int idx = _app._themes.indexWhere(
      (CustomThemeEntry e) => e.id == entry.id,
    );
    if (idx >= 0) {
      _app._themes[idx] = entry;
    } else {
      _app._themes.add(entry);
    }
  }

  @override
  Future<void> selectCustomTheme(String id) async {}

  @override
  Future<void> deleteCustomTheme(String id) async {
    _app._themes.removeWhere((CustomThemeEntry e) => e.id == id);
  }

  @override
  Color get systemThemeSwatchColor => const Color(0xFF3366CC);

  @override
  String get appThemeKey => _app._themeKey;

  @override
  Future<void> setAppThemeKey(String key) async {
    _app.themeKeyWrites.add(key);
    _app._themeKey = key;
  }

  @override
  Future<void> pickAppThemeKey(String key) async {
    _app.themePicks.add(key);
    _app._themeKey = key;
    _app.overrideSource = null;
    _app.themeChanged();
  }

  @override
  ThemeAccentOverrideSource? get activeAccentOverrideSource =>
      _app.overrideSource;

  @override
  Future<void> setAudioHighlightColor(Color? color) async {}

  @override
  Color? get audioHighlightColor => null;

  @override
  String get brightnessMode => 'light';

  @override
  bool get isDarkMode => false;

  // 编辑页预览在墨水屏模式下跟真机一样整套黑白，因此会读 einkMode。
  @override
  bool get einkMode => false;

  // 4c32e76e6e4：编辑页把「纯黑深色背景」开关计入配色缓存键。
  @override
  bool get pureBlackDark => false;

  @override
  Color? get systemPrimaryColor => const Color(0xFF1F4959);
}

const CustomThemeEntry _existing = CustomThemeEntry(
  id: 'ct-existing',
  name: 'Mine',
  seed: 0xFF336699,
  primaryColor: 0xFF112233,
);

Future<Widget> _host(
  WidgetTester tester,
  _RecordingAppModel appModel,
  Widget home,
) async {
  await ensureMemoryPrefs(appModel, tester: tester);
  return ProviderScope(
    overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
    child: TranslationProvider(
      child: MaterialApp(
        // 与生产根同构：取色器（flutter_colorpicker）的 hex 输入框仍是 SDK 旧
        // Material TextField，靠根上的 LegacyDesignCompatibility（446e7b695a2）。
        builder: (BuildContext context, Widget? child) =>
            LegacyDesignCompatibility(child: child!),
        theme: ThemeData.light(useMaterial3: true),
        home: home,
      ),
    ),
  );
}

/// 真实 swatch 行：`buildThemeSelector` 吃的就是生产 `SettingsContext`，
/// 不自拟副本，保证测的是用户点到的那两个入口。
Future<Widget> _swatchRowHost(
  WidgetTester tester,
  _RecordingAppModel appModel,
) async {
  await ensureMemoryPrefs(appModel, tester: tester);
  return _host(
    tester,
    appModel,
    Scaffold(
      body: Consumer(
        builder: (BuildContext context, WidgetRef ref, _) {
          return StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              final SettingsContext settingsContext = SettingsContext(
                context: context,
                ref: ref,
                readerSource: ReaderFushiSource.instance,
                refresh: () => setState(() {}),
              );
              return SingleChildScrollView(
                child: buildThemeSelector(settingsContext),
              );
            },
          );
        },
      ),
    ),
  );
}

/// 页面里第一个 Scrollable 是 AppBar 动作区的横向滚动条（80×40），拖它列表纹丝
/// 不动；必须按轴向挑出竖向那个正文列表。
final Finder _verticalScrollable = find
    .byWidgetPredicate(
      (Widget w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    )
    .first;

/// 编辑页是懒构建的滚动列表，「应用/删除」在首屏之外根本没被 build；先滚到
/// 它出现再点。swatch 行不需要滚（已可见时 scrollUntilVisible 立即返回）。
Future<void> _tapIcon(WidgetTester tester, IconData icon) async {
  final Finder finder = find.byIcon(icon);
  await tester.scrollUntilVisible(finder, 300, scrollable: _verticalScrollable);
  expect(finder, findsOneWidget);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// 滚到「应用主题」并点它。
Future<void> _tapApply(WidgetTester tester) async {
  final Finder apply = find.byKey(const ValueKey<String>('custom-theme-apply'));
  await tester.scrollUntilVisible(apply, 300, scrollable: _verticalScrollable);
  await tester.pumpAndSettle();
  await tester.tap(apply);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  group('BUG-1841 swatch row entry points open a draft without persisting', () {
    testWidgets(
      '+new swatch pushes CustomThemePage(themeId: null), no upsert',
      (WidgetTester tester) async {
        // 2026-12-15 起自定义主题在色卡行里只占一张卡：已有自定义主题时它代表那一份，
        // 「+」新建卡只在还没有自定义主题时出现。
        final _RecordingAppModel appModel = _RecordingAppModel(
          themes: <CustomThemeEntry>[],
        );
        await tester.pumpWidget(await _swatchRowHost(tester, appModel));
        await tester.pumpAndSettle();

        await _tapIcon(tester, Icons.add);

        final CustomThemePage page = tester.widget<CustomThemePage>(
          find.byType(CustomThemePage),
        );
        expect(page.themeId, isNull, reason: '+新建必须打开草稿而不是某个已落库 id');
        expect(appModel.upserts, isEmpty, reason: '打开编辑页不得写主题列表（BUG-1841 原症状）');
        expect(
          appModel.themeNotifier.customThemes,
          isEmpty,
          reason: '列表不能因为点了 + 就多出一条',
        );
      },
    );

    // BUG-1894：这条用例以前断言「预设主题上按编辑 → 打开空草稿」。那个回落让
    // 编辑按钮与左邻「+」卡片逐字节等价——同一行两个按钮做同一件事，挂着「编辑」
    // 图标的那个却在新建，和它的 tooltip 自相矛盾。现在没有可编辑对象时按钮直接
    // 禁用；BUG-1841 真正要守的「不得预先落库」由下面的 upserts 断言继续守着。
    testWidgets(
      'BUG-1894: edit button is disabled on a preset theme (no active custom '
      'entry) — it no longer duplicates the +new draft entry point',
      (WidgetTester tester) async {
        final _RecordingAppModel appModel = _RecordingAppModel(
          themes: <CustomThemeEntry>[_existing],
          themeKey: 'light-theme',
        );
        await tester.pumpWidget(await _swatchRowHost(tester, appModel));
        await tester.pumpAndSettle();

        final Finder editIcon = find.byIcon(Icons.edit_outlined);
        await tester.scrollUntilVisible(
          editIcon,
          300,
          scrollable: _verticalScrollable,
        );
        await tester.ensureVisible(editIcon);
        await tester.pumpAndSettle();

        // 按钮仍然渲染（布局稳定、功能可发现），但 FushiIconButton 在 enabled=false
        // 时把 InkWell.onTap 置空 —— 点不动。
        final InkWell ink = tester.widget<InkWell>(
          find.ancestor(of: editIcon, matching: find.byType(InkWell)).first,
        );
        expect(ink.onTap, isNull, reason: '没有活跃自定义主题时编辑按钮必须禁用，而不是回落去开空草稿');

        await tester.tap(editIcon, warnIfMissed: false);
        await tester.pumpAndSettle();

        expect(
          find.byType(CustomThemePage),
          findsNothing,
          reason: '禁用的编辑按钮不得打开编辑页——那正是与「+」重合的旧行为',
        );
        expect(appModel.upserts, isEmpty, reason: '编辑按钮在预设主题上不得先造一条空主题');
        expect(appModel.themeNotifier.customThemes, hasLength(1));
      },
    );

    testWidgets('edit button on an active custom theme edits that entry', (
      WidgetTester tester,
    ) async {
      final _RecordingAppModel appModel = _RecordingAppModel(
        themes: <CustomThemeEntry>[_existing],
        themeKey: 'custom-theme:${_existing.id}',
      );
      await tester.pumpWidget(await _swatchRowHost(tester, appModel));
      await tester.pumpAndSettle();

      await _tapIcon(tester, Icons.edit_outlined);

      final CustomThemePage page = tester.widget<CustomThemePage>(
        find.byType(CustomThemePage),
      );
      expect(page.themeId, _existing.id);
      expect(appModel.upserts, isEmpty);
    });
  });

  group('BUG-1841 CustomThemePage draft mode', () {
    testWidgets(
      'opening a draft writes nothing; apply upserts exactly once with the '
      'brand default seed and pins the theme key to the new id',
      (WidgetTester tester) async {
        final _RecordingAppModel appModel = _RecordingAppModel(
          themes: <CustomThemeEntry>[_existing],
        );
        await tester.pumpWidget(
          await _host(tester, appModel, const CustomThemePage()),
        );
        await tester.pumpAndSettle();

        expect(appModel.upserts, isEmpty, reason: 'initState 不得落库草稿');
        expect(
          find.text(t.custom_theme_default_name(n: 2)),
          findsOneWidget,
          reason: '草稿默认名 hint 应为「Custom 列表长度+1」',
        );

        // 删除按钮与导入 / 分享同级平铺；草稿没有东西可删，不该出现。
        expect(
          find.byKey(const ValueKey<String>('custom-theme-delete')),
          findsNothing,
          reason: '草稿没有东西可删，删除按钮不该出现',
        );
        expect(find.text(t.delete_custom_theme), findsNothing);

        await _tapApply(tester);

        expect(appModel.upserts, hasLength(1));
        final CustomThemeEntry saved = appModel.upserts.single;
        expect(saved.seed, kCustomThemeDefaultSeed);
        expect(saved.name, '');
        // 2026-09 重设计：新草稿默认所见即所得——主题色钉死为 primary（与 seed 同值），
        // 其余角色全部跟随主题（null）。
        expect(saved.primaryColor, kCustomThemeDefaultSeed);
        expect(saved.fontColor, isNull);
        expect(saved.bgColor, isNull);
        expect(saved.id, isNot(_existing.id));
        expect(appModel.themeNotifier.customThemes, hasLength(2));
        // 「应用」走用户选主题入口（会关掉取色覆盖），不走只换键的 setAppThemeKey。
        expect(appModel.themePicks, <String>['custom-theme:${saved.id}']);
        expect(appModel.themeKeyWrites, isEmpty);
      },
    );

    testWidgets('leaving a draft without applying persists nothing', (
      WidgetTester tester,
    ) async {
      final _RecordingAppModel appModel = _RecordingAppModel();
      await tester.pumpWidget(
        await _host(tester, appModel, const CustomThemePage()),
      );
      await tester.pumpAndSettle();

      // 模拟返回：直接把页面卸掉（等价于 pop），草稿随 State 一起丢弃。
      await tester.pumpWidget(
        await _host(tester, appModel, const SizedBox.shrink()),
      );
      await tester.pumpAndSettle();

      expect(appModel.upserts, isEmpty);
      expect(appModel.themeNotifier.customThemes, isEmpty);
      expect(appModel.themeKeyWrites, isEmpty);
      expect(appModel.themePicks, isEmpty);
    });

    testWidgets(
      'an existing entry is editable: prefilled name + delete button',
      (WidgetTester tester) async {
        final _RecordingAppModel appModel = _RecordingAppModel(
          themes: <CustomThemeEntry>[_existing],
        );
        await tester.pumpWidget(
          await _host(tester, appModel, CustomThemePage(themeId: _existing.id)),
        );
        await tester.pumpAndSettle();

        expect(appModel.upserts, isEmpty);
        expect(find.text('Mine'), findsOneWidget);

        // 反馈 cvT5hHWF95：删除与导入 / 分享同级平铺，不再藏在「更多」菜单里。
        final Finder header = find.byKey(
          const ValueKey<String>('custom-theme-header'),
        );
        final Finder deleteButton = find.descendant(
          of: header,
          matching: find.byKey(const ValueKey<String>('custom-theme-delete')),
        );
        expect(deleteButton, findsOneWidget);
        expect(find.text(t.delete_custom_theme), findsOneWidget);
        final Rect share = tester.getRect(
          find.byKey(const ValueKey<String>('custom-theme-share')),
        );
        final Rect del = tester.getRect(deleteButton);
        expect(
          (del.center.dy - share.center.dy).abs(),
          lessThan(share.height),
          reason: '删除按钮应与分享按钮同一排',
        );

        // 点击先弹确认；取消后不删除。
        await tester.tap(deleteButton);
        await tester.pumpAndSettle();
        expect(find.text(t.delete_custom_theme_confirm), findsOneWidget);
        await tester.tap(find.text(t.dialog_close));
        await tester.pumpAndSettle();
        expect(
          appModel.themeNotifier.customThemes,
          hasLength(1),
          reason: '取消确认不得删除',
        );

        await _tapApply(tester);

        expect(appModel.upserts, hasLength(1));
        expect(appModel.upserts.single.id, _existing.id);
        expect(appModel.upserts.single.primaryColor, _existing.primaryColor);
        expect(appModel.themeNotifier.customThemes, hasLength(1));
      },
    );
  });

  // pr3775（拍板台「做」）：取色覆盖主题时，主题选择行与编辑页都说明配色来源；
  // 色卡点选 / 编辑页「应用」都走用户选主题的唯一入口 pickAppThemeKey。
  group('accent override hint + user pick entry (pr3775)', () {
    testWidgets('swatch row: override subtitle, tap picks through '
        'pickAppThemeKey, subtitle follows the model live', (
      WidgetTester tester,
    ) async {
      final _RecordingAppModel appModel = _RecordingAppModel(
        themes: <CustomThemeEntry>[_existing],
      )..overrideSource = ThemeAccentOverrideSource.pageBackdrop;
      await tester.pumpWidget(await _swatchRowHost(tester, appModel));
      await tester.pumpAndSettle();
      expect(find.text(t.theme_accent_override_page_backdrop), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('theme-preset-m3-blue')),
      );
      await tester.pumpAndSettle();
      expect(appModel.themePicks, <String>['m3-blue']);
      expect(appModel.themeKeyWrites, isEmpty);
      expect(find.text(t.theme_accent_override_page_backdrop), findsNothing);
      expect(find.text(t.custom_theme_long_press_hint), findsOneWidget);

      // 取色是异步生效的：模型一通知，副标题就要跟上，不靠设置页 refresh。
      appModel
        ..overrideSource = ThemeAccentOverrideSource.appIcon
        ..notifyListeners();
      await tester.pump();
      expect(find.text(t.theme_accent_override_app_icon), findsOneWidget);
    });

    testWidgets(
      'editor shows the override note above Apply while an override is '
      'active',
      (WidgetTester tester) async {
        final _RecordingAppModel appModel = _RecordingAppModel()
          ..overrideSource = ThemeAccentOverrideSource.appIcon;
        await tester.pumpWidget(
          await _host(tester, appModel, const CustomThemePage()),
        );
        await tester.pumpAndSettle();
        final Finder note = find.byKey(
          const ValueKey<String>('custom-theme-accent-override-note'),
        );
        await tester.scrollUntilVisible(
          note,
          300,
          scrollable: _verticalScrollable,
        );
        expect(note, findsOneWidget);
        expect(
          find.descendant(
            of: note,
            matching: find.text(t.theme_accent_override_app_icon),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('editor shows no override note without an override', (
      WidgetTester tester,
    ) async {
      final _RecordingAppModel plain = _RecordingAppModel();
      await tester.pumpWidget(
        await _host(tester, plain, const CustomThemePage()),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey<String>('custom-theme-apply')),
        300,
        scrollable: _verticalScrollable,
      );
      expect(
        find.byKey(const ValueKey<String>('custom-theme-accent-override-note')),
        findsNothing,
      );
    });
  });
}
