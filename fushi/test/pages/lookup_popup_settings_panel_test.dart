import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' hide Column, isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kLongPressTimeout;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/lookup/lookup_popup_panel_spec.dart';
import 'package:fushi/src/lookup/lookup_popup_settings_anchor.dart';
import 'package:fushi/src/lookup/lookup_popup_settings_port.dart';
import 'package:fushi/src/lookup/lookup_popup_settings_service.dart';
import 'package:fushi/src/lookup/popup_nav_options.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/ops/settings_index.dart';
import 'package:fushi/src/pages/implementations/lookup_popup_settings_panel.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi_cli/fushi_cli.dart' show CtlFailure;
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/pump_real_until.dart';
import '../helpers/shortcut_scope.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';

/// 应用内「弹窗设置」面板：四页的行就是设置页的行、写进同一份偏好、弹窗不关；三套外观各出一遍
/// 真实像素（设 FUSHI_PANEL_SHOTS=<目录> 时存图）。
const Key _screen = Key('screen');
final String? _shots = Platform.environment['FUSHI_PANEL_SHOTS'];

enum _Skin {
  m3e('material', false, 'system-theme'),
  apple('glass', false, 'system-theme'),
  eink('material', true, 'system-theme');

  const _Skin(this.design, this.einkMode, this.theme);

  final String design;
  final bool einkMode;
  final String theme;
}

/// 图标字体按 app 的 FontManifest 全装上，正文换成本机的中文字体。
Future<void> _loadFonts() async {
  final List<Object?> manifest =
      json.decode(await rootBundle.loadString('FontManifest.json'))
          as List<Object?>;
  for (final Map<String, Object?> font
      in manifest.cast<Map<String, Object?>>()) {
    final FontLoader loader = FontLoader(font['family']! as String);
    for (final Object? face in font['fonts']! as List<Object?>) {
      loader.addFont(
        rootBundle.load((face! as Map<String, Object?>)['asset']! as String),
      );
    }
    await loader.load();
  }
  for (final String path in <String>[
    r'C:\Windows\Fonts\msyh.ttc',
    '/System/Library/Fonts/Hiragino Sans GB.ttc',
  ]) {
    if (!File(path).existsSync()) continue;
    await (FontLoader('Shot')..addFont(
          Future<ByteData>.value(
            ByteData.sublistView(File(path).readAsBytesSync()),
          ),
        ))
        .load();
  }
}

void _repaint(RenderObject node) {
  node
    ..markNeedsPaint()
    ..visitChildren(_repaint);
}

void main() {
  late FushiDatabase db;
  late PreferencesRepository prefs;
  late AppModel appModel;

  setUpAll(() async {
    if (_shots != null) await _loadFonts();
  });

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    db = FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final Directory dir = Directory.systemTemp.createTempSync('popup_panel_');
    addTearDown(() => dir.deleteSync(recursive: true));
    appModel = AppModel(testPlatformServices())
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: dir)
      ..wireDatabaseForTesting(db);
  });

  tearDown(() => db.close());

  Finder row(String title) => find.byWidgetPredicate(
    (Widget w) => w is AdaptiveSettingsRow && w.title == title,
  );

  Future<void> pumpPanel(
    WidgetTester tester, {
    _Skin skin = _Skin.m3e,
    Size screen = const Size(1000, 700),
    Rect popup = const Rect.fromLTWH(120, 80, 440, 420),
    VoidCallback? onOpenAll,
    bool focusNavigation = true,
  }) async {
    tester.view.physicalSize = screen * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final ThemeNotifier theme =
        ThemeNotifier(
          db,
          () => _shots == null
              ? const TextTheme()
              : Typography.material2021().black.apply(fontFamily: 'Shot'),
        )..loadFromPrefsSnapshot(<String, String>{
          'design_system': PrefCodec.encode(skin.design),
          'app_theme_key': PrefCodec.encode(skin.theme),
          'brightness_mode': PrefCodec.encode('light'),
          'eink_mode': PrefCodec.encode(skin.einkMode),
          'custom_theme_seed': PrefCodec.encode(0xFF3A5F9E),
        });
    appModel.themeNotifier = theme;
    addTearDown(theme.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => appModel)],
        child: TranslationProvider(
          child: RepaintBoundary(
            key: _screen,
            child: MaterialApp(
              navigatorKey: appModel.navigatorKey,
              builder: (_, Widget? child) => withShortcutScope(
                FushiFocusRoot(enabled: focusNavigation, child: child!),
              ),
              debugShowCheckedModeBanner: false,
              theme: theme.theme,
              home: Scaffold(
                body: Stack(
                  children: <Widget>[
                    Positioned.fromRect(
                      rect: popup,
                      child: LookupPopupSettingsAnchor(
                        visible: true,
                        panelBuilder:
                            (
                              BuildContext context,
                              LookupPopupPanelFrame frame,
                              VoidCallback close,
                            ) => LookupPopupSettingsPanel(
                              host: const AppPopupPanelHost(),
                              placement: frame.placement,
                              onClose: close,
                              onOpenAll: onOpenAll ?? () {},
                              onChanged: () {},
                            ),
                        builder: (BuildContext context, VoidCallback? open) =>
                            DecoratedBox(
                              decoration: BoxDecoration(border: Border.all()),
                              child: Align(
                                alignment: Alignment.topRight,
                                child: TextButton(
                                  onPressed: open,
                                  child: const Text('⋯'),
                                ),
                              ),
                            ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('⋯'));
    await tester.pump();
    // 设置行要先按真实异步载入索引才画出来：「放不下时」那一行出来就是好了。
    await pumpRealUntil(
      tester,
      () => row(t.popup_header_overflow).evaluate().isNotEmpty,
      what: '面板的设置行',
    );
    await tester.pumpAndSettle();
  }

  Future<void> page(WidgetTester tester, LookupPopupPanelPage page) async {
    await tester.tap(find.text(page.label).first);
    await tester.pumpAndSettle();
  }

  Future<void> shoot(WidgetTester tester, String name) async {
    final String? dir = _shots;
    if (dir == null) return;
    // 测试默认把阴影画成实心黑边，出图时换回真阴影。
    debugDisableShadows = false;
    tester.renderObject(find.byKey(_screen)).visitChildren(_repaint);
    await tester.pump();
    await tester.runAsync(() async {
      final RenderRepaintBoundary boundary = tester
          .renderObject<RenderRepaintBoundary>(find.byKey(_screen));
      final ui.Image image = await boundary.toImage(pixelRatio: 2);
      final ByteData? png = await image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      File('$dir/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
      image.dispose();
    });
    debugDisableShadows = true;
  }

  for (final _Skin skin in _Skin.values) {
    testWidgets('四页都画得出来（${skin.name}）', (WidgetTester tester) async {
      await pumpPanel(tester, skin: skin);
      for (final LookupPopupPanelPage p in LookupPopupPanelPage.values) {
        await page(tester, p);
        expect(tester.takeException(), isNull, reason: p.name);
        await shoot(tester, 'flutter-panel-${skin.name}-${p.name}');
      }
      expect(
        find.byKey(const ValueKey<String>('lookup_popup_size_preview')),
        findsOneWidget,
        reason: '只有「大小」页有预览',
      );
      await page(tester, LookupPopupPanelPage.jump);
      expect(
        find.byKey(const ValueKey<String>('lookup_popup_size_preview')),
        findsNothing,
      );
    });
  }

  for (final (String name, Size screen, Rect popup) in <(String, Size, Rect)>[
    ('phone', const Size(390, 844), const Rect.fromLTWH(6, 330, 378, 430)),
    ('over', const Size(1000, 700), const Rect.fromLTWH(60, 60, 880, 560)),
    ('window', const Size(380, 480), const Rect.fromLTWH(0, 0, 380, 480)),
  ]) {
    testWidgets('盖住弹窗时也只有「大小」页有预览（$name）', (WidgetTester tester) async {
      await pumpPanel(tester, screen: screen, popup: popup);
      for (final LookupPopupPanelPage p in LookupPopupPanelPage.values) {
        await page(tester, p);
        expect(tester.takeException(), isNull, reason: p.name);
        expect(
          find.byKey(const ValueKey<String>('lookup_popup_size_preview')),
          p == LookupPopupPanelPage.size ? findsOneWidget : findsNothing,
          reason: p.name,
        );
        await shoot(tester, 'flutter-place-$name-${p.name}');
      }
    });
  }

  testWidgets('改跳转按钮写进同一份偏好；选不要时其余几行收走', (WidgetTester tester) async {
    await pumpPanel(tester);
    await page(tester, LookupPopupPanelPage.jump);
    expect(row(t.popup_nav_side), findsOneWidget);
    await tester.tap(find.text(t.popup_nav_side_left));
    await tester.pumpAndSettle();
    expect(prefs.popupNavLeft, isTrue);
    await tester.tap(find.text(t.popup_nav_display_off));
    await tester.pumpAndSettle();
    expect(prefs.popupNavDisplay, PopupNavDisplay.off);
    expect(row(t.popup_nav_side), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('lookup_popup_settings_panel')),
      findsOneWidget,
    );
  });

  testWidgets('按钮三区：拖进别的区、点开换档与前后移', (WidgetTester tester) async {
    await pumpPanel(tester);
    Finder zone(PopupHeaderButtonTier tier) =>
        find.byKey(ValueKey<String>('popup-button-zone-${tier.name}'));
    Finder chip(String label) => find.descendant(
      of: find.byKey(const ValueKey<String>('lookup_popup_settings_panel')),
      matching: find.text(label),
    );
    final String favorite = t.popup_header_button_favorite;
    expect(
      prefs.popupHeaderButtons.tierOf('favorite'),
      isNot(PopupHeaderButtonTier.hidden),
    );
    final TestGesture drag = await tester.startGesture(
      tester.getCenter(chip(favorite)),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(0, 20));
    await tester.pump();
    await drag.moveTo(tester.getCenter(zone(PopupHeaderButtonTier.hidden)));
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    expect(
      prefs.popupHeaderButtons.tierOf('favorite'),
      PopupHeaderButtonTier.hidden,
    );

    await tester.ensureVisible(chip(favorite));
    await tester.tap(chip(favorite));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.popup_header_button_tier_pinned).last);
    await tester.pumpAndSettle();
    expect(
      prefs.popupHeaderButtons.zone(PopupHeaderButtonTier.pinned).last,
      'favorite',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('popup-button-earlier-favorite')),
    );
    await tester.pumpAndSettle();
    final List<String> pinned = prefs.popupHeaderButtons.zone(
      PopupHeaderButtonTier.pinned,
    );
    expect(pinned.indexOf('favorite'), pinned.length - 2);
  });

  // 长按才拖的那条路（触屏恒走它，鼠标按住不动一会儿再拖也走它）：每一步都重建一次分区，拖影仍要
  // 一直跟着指针，松手落在指针所在的区。
  for (final PointerDeviceKind kind in <PointerDeviceKind>[
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
  ]) {
    testWidgets('长按再拖（${kind.name}）：拖影跟着指针，落进指针所在的区', (
      WidgetTester tester,
    ) async {
      await pumpPanel(tester);
      final Finder favorite = find.descendant(
        of: find.byKey(const ValueKey<String>('lookup_popup_settings_panel')),
        matching: find.text(t.popup_header_button_favorite),
      );
      final Offset from = tester.getCenter(favorite);
      final Offset to = tester.getCenter(
        find.byKey(
          ValueKey<String>(
            'popup-button-zone-${PopupHeaderButtonTier.hidden.name}',
          ),
        ),
      );
      final TestGesture drag = await tester.startGesture(from, kind: kind);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
      const int steps = 8;
      for (int i = 1; i <= steps; i++) {
        final Offset at = Offset.lerp(from, to, i / steps)!;
        await drag.moveTo(at);
        await tester.pump();
        expect(favorite, findsNWidgets(2), reason: '第 $i 步：原位一颗、拖影一颗');
        expect(
          (tester.getCenter(favorite.last) - at).distance,
          lessThan(3),
          reason: '第 $i 步拖影离开了指针',
        );
      }
      await drag.up();
      await tester.pumpAndSettle();
      expect(
        prefs.popupHeaderButtons.tierOf('favorite'),
        PopupHeaderButtonTier.hidden,
      );
    });
  }

  testWidgets('最底下一行通往全部查词设置', (WidgetTester tester) async {
    int opened = 0;
    await pumpPanel(tester, onOpenAll: () => opened++);
    await tester.tap(find.text(t.popup_settings_panel_all));
    expect(opened, 1);
  });

  testWidgets('不用鼠标也能改：左右方向键换页、换边、调列数', (WidgetTester tester) async {
    await pumpPanel(tester);
    Future<void> press(Finder target, LogicalKeyboardKey key) async {
      // 焦点停靠点在控件外面一层（里层被排除出遍历）。
      FocusNode? stop;
      tester.element(target).visitAncestorElements((Element e) {
        final Widget w = e.widget;
        if (w is Focus && (w.focusNode?.canRequestFocus ?? false)) {
          stop = w.focusNode;
        }
        return stop == null;
      });
      stop!.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    await press(
      find.text(LookupPopupPanelPage.buttons.label).first,
      LogicalKeyboardKey.arrowRight,
    );
    expect(row(t.popup_nav_side), findsOneWidget);
    await press(
      find.text(t.popup_nav_side_right),
      LogicalKeyboardKey.arrowLeft,
    );
    expect(prefs.popupNavLeft, isTrue);
    await press(
      find.text(LookupPopupPanelPage.jump.label).first,
      LogicalKeyboardKey.arrowRight,
    );
    final int before = appModel.popupDictionary.popupDictionaryColumns;
    final Finder slider = find.descendant(
      of: row(t.popup_dictionary_max_columns),
      matching: find.byType(GestureDetector),
    );
    await press(slider.first, LogicalKeyboardKey.arrowRight);
    expect(appModel.popupDictionary.popupDictionaryColumns, before + 1);
  });

  testWidgets('实验焦点导航没开（出厂默认）：Tab 走到关闭按钮，Enter 关面板', (
    WidgetTester tester,
  ) async {
    await pumpPanel(tester, focusNavigation: false);
    final Finder close = find.byKey(
      const ValueKey<String>('lookup_popup_settings_close'),
    );
    bool onClose() {
      final BuildContext? focused = FocusManager.instance.primaryFocus?.context;
      bool inside = false;
      focused?.visitAncestorElements((Element e) {
        inside = e == tester.element(close);
        return !inside;
      });
      return inside;
    }

    for (int i = 0; i < 40 && !onClose(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(onClose(), isTrue, reason: '关闭按钮要在 Tab 顺序里');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('lookup_popup_settings_panel')),
      findsNothing,
    );
  });

  testWidgets('应用外查词窗与扩展用的同一份面板：值、可选项来自设置行，写入落同一份偏好', (
    WidgetTester tester,
  ) async {
    await pumpPanel(tester);
    LookupPopupSettingsService service([
      LookupPopupSurfaceGeometry geometry = const LookupPopupSurfaceGeometry(),
    ]) => LookupPopupSettingsService(
      context: settingsIndexContext(
        tester
            .state<ConsumerState<ConsumerStatefulWidget>>(
              find.byType(LookupPopupSettingsPanel),
            )
            .ref,
      ),
      host: const OverlayPopupPanelHost(),
      geometry: geometry,
    );
    Future<Map<String, Object?>?> ask(
      Map<String, Object?> request, {
      LookupPopupSurfaceGeometry geometry = const LookupPopupSurfaceGeometry(),
    }) async {
      Map<String, Object?>? reply;
      bool done = false;
      unawaited(
        service(geometry)
            .handle(<String, Object?>{
              'screen': <String, Object?>{'width': 1280, 'height': 800},
              ...request,
            })
            .then((Map<String, Object?>? value) {
              reply = value;
              done = true;
            }),
      );
      await pumpRealUntil(tester, () => done, what: '$request 的回包');
      await tester.pumpAndSettle();
      return reply;
    }

    List<String> ids(Map<String, Object?> panel, int page) => <String>[
      for (final Object? item
          in ((panel['pages']! as List<Object?>)[page]!
                  as Map<String, Object?>)['items']!
              as List<Object?>)
        (item! as Map<String, Object?>)['id']! as String,
    ];

    final Map<String, Object?> panel = (await ask(<String, Object?>{
      'op': 'read',
    }))!;
    expect(ids(panel, 1), contains('lookup.popup_nav_left'));
    expect(ids(panel, 1), contains(kPopupNavSizeSettingId));
    expect(
      ids(panel, 3).where((String id) => id.contains('docked')),
      isEmpty,
      reason: '应用外查词窗没有底部停靠，不显示那一行',
    );

    final Map<String, Object?> off = (await ask(<String, Object?>{
      'op': 'write',
      'id': 'lookup.popup_nav_buttons',
      'value': 'off',
    }))!;
    expect(prefs.popupNavDisplay, PopupNavDisplay.off);
    expect(ids(off, 1), <String>['lookup.popup_nav_buttons']);

    await ask(<String, Object?>{
      'op': 'write',
      'id': kPopupPanelButtonZonesId,
      'value': <String, Object?>{
        'slot': 'favorite',
        'tier': 'pinned',
        'before': 'mine',
      },
    });
    final List<String> pinned = prefs.popupHeaderButtons.zone(
      PopupHeaderButtonTier.pinned,
    );
    expect(pinned.indexOf('favorite'), pinned.indexOf('mine') - 1);

    // 面板写不到它自己没画的设置。
    expect(
      await ask(<String, Object?>{
        'op': 'write',
        'id': 'lookup.scan_non_japanese',
        'value': 'true',
      }),
      isNull,
    );

    final double width = prefs.popupMaxWidth;
    final Map<String, Object?> preview = (await ask(<String, Object?>{
      'op': 'preview',
      'width': 700,
    }))!;
    expect((preview['preview']! as Map<String, Object?>)['maxWidth'], 700);
    expect(
      (preview['preview']! as Map<String, Object?>)['maxHeight'],
      prefs.popupMaxHeight,
      reason: '没拖的那一维不动',
    );
    expect(prefs.popupMaxWidth, width, reason: '拖动途中只算图，不落库');

    // 界面缩放 150%：画出来 600 宽，设置里是 400；超出上下限夹回设置行的范围。
    const LookupPopupSurfaceGeometry zoomed = LookupPopupSurfaceGeometry(
      uiScale: 1.5,
    );
    final Map<String, Object?> scaled =
        (await ask(<String, Object?>{
              'op': 'preview',
              'width': 600,
              'height': 99999,
            }, geometry: zoomed))!['preview']!
            as Map<String, Object?>;
    expect(scaled['maxWidth'], 400);
    expect(scaled['maxHeight'], 1600);
    // 拖过预览左上角时仍然是有输入的轴，不能被当成省略该轴。
    final Map<String, Object?> smallest =
        (await ask(<String, Object?>{
              'op': 'preview',
              'width': -300,
              'height': 0,
            }, geometry: zoomed))!['preview']!
            as Map<String, Object?>;
    expect(smallest['maxWidth'], 250);
    expect(smallest['maxHeight'], 200);
    expect((scaled['popup']! as Map<String, Object?>)['width'], 600);
    final Map<String, Object?> written = (await ask(<String, Object?>{
      'op': 'write',
      'id': 'lookup.popup_max_width',
      'value': scaled['maxWidth'],
    }, geometry: zoomed))!;
    expect(prefs.popupMaxWidth, 400);
    final Map<String, Object?> after =
        written['preview']! as Map<String, Object?>;
    expect((after['popup']! as Map<String, Object?>)['width'], 600);
  });

  testWidgets('跳转按钮那一行原来是开关：按 true / false 写照旧有效', (WidgetTester tester) async {
    await pumpPanel(tester);
    final SettingsContext settings = settingsIndexContext(
      tester
          .state<ConsumerState<ConsumerStatefulWidget>>(
            find.byType(LookupPopupSettingsPanel),
          )
          .ref,
    );
    final SettingsIndexEntry entry = buildSettingsIndex(
      settings,
    )['lookup.popup_nav_buttons']!;
    for (final (String raw, PopupNavDisplay want)
        in <(String, PopupNavDisplay)>[
          ('false', PopupNavDisplay.off),
          ('true', PopupNavDisplay.bar),
          ('tabs', PopupNavDisplay.tabs),
          // 改版前的两个选项名。
          ('open', PopupNavDisplay.bar),
          ('off', PopupNavDisplay.off),
          ('folded', PopupNavDisplay.bar),
          ('off', PopupNavDisplay.off),
          ('on', PopupNavDisplay.bar),
        ]) {
      await applySettingsIndexValue(entry, settings, raw);
      expect(prefs.popupNavDisplay, want, reason: raw);
      await tester.pumpAndSettle();
    }
    await expectLater(
      applySettingsIndexValue(entry, settings, 'sideways'),
      throwsA(isA<CtlFailure>()),
    );
  });

  testWidgets('开关行写的是传进来的值，写两遍同一个值不会翻回去', (WidgetTester tester) async {
    await pumpPanel(tester);
    final SettingsContext settings = settingsIndexContext(
      tester
          .state<ConsumerState<ConsumerStatefulWidget>>(
            find.byType(LookupPopupSettingsPanel),
          )
          .ref,
    );
    final Map<String, SettingsIndexEntry> index = buildSettingsIndex(settings);
    final Set<String> panelIds = <String>{
      for (final LookupPopupPanelPage page in LookupPopupPanelPage.values)
        for (final LookupPopupPanelHost host in <LookupPopupPanelHost>[
          const AppPopupPanelHost(),
          const OverlayPopupPanelHost(),
        ])
          ...lookupPopupPanelItemIds(page, host: host, prefs: prefs),
      'lookup.dictionary_unified_style',
      'lookup.show_expression_tags',
      'lookup.deduplicate_pitch_accents',
      'lookup.compact_glossaries',
      'lookup.auto_search',
    };
    int checked = 0;
    for (final String id in panelIds) {
      final SettingsItem? item = index[id]?.item;
      if (item is! SettingsSwitchItem) continue;
      checked++;
      final bool before = item.value(settings);
      for (final bool value in <bool>[!before, !before, before, before]) {
        await item.onChanged(settings, value);
        await tester.pumpAndSettle();
        expect(item.value(settings), value, reason: id);
      }
    }
    expect(checked, greaterThanOrEqualTo(9));
  });
}
