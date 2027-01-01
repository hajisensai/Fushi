import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/theme_notifier.dart'
    show buildEinkColorScheme, buildFushiColorScheme;
import 'package:fushi/src/pages/implementations/media_item_dialog_page.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/fushi_icon_fonts.dart';
import '../helpers/shortcut_scope.dart';

/// 卡片菜单三种形态（2027-01-01 设计稿）：右键菜单、宽屏面板、窄屏抽屉。三套外观
/// × 三种形态 × 放大字号都不溢出、同一份动作一项不少，换页时外框高度不变。
///
/// `--dart-define=FUSHI_ITEM_FORMS_SHOTS=<目录>` 时把真实像素写进该目录（不入库）；
/// `FUSHI_ITEM_FORMS_COVER=<图片>` 换掉占位封面。
const String _shotsDir = String.fromEnvironment('FUSHI_ITEM_FORMS_SHOTS');
const String _shotCover = String.fromEnvironment('FUSHI_ITEM_FORMS_COVER');

enum _Skin { fushi, apple, eink }

enum _Form {
  menu(Size(1280, 800)),
  panel(Size(1280, 800)),
  panelSmall(Size(720, 900)),
  sheet(Size(360, 760));

  const _Form(this.screen);

  final Size screen;
}

void main() {
  late List<String> fired;
  late Uint8List coverBytes;
  const Key cardKey = ValueKey<String>('card');

  setUpAll(() async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    if (_shotCover.isNotEmpty) {
      coverBytes = await File(_shotCover).readAsBytes();
      return;
    }
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
      const Rect.fromLTWH(0, 0, 120, 170),
      Paint()..color = const Color(0xFF3366CC),
    );
    final ui.Image image = await recorder.endRecording().toImage(120, 170);
    final ByteData? png = await image.toByteData(
      format: ui.ImageByteFormat.png,
    );
    coverBytes = png!.buffer.asUint8List();
  });

  const List<String> quick = <String>['详情', '作品页'];
  const List<String> rows = <String>['有声漫画工作台', '加入合集', '标签', '隐私', '删除'];
  const List<String> edit = <String>['重命名', '编辑书籍信息', '选择封面图片', '在线刮削封面'];
  const List<String> sort = <String>['按名称排序', '按导入时间排序'];
  const List<String> more = <String>[
    '识别文字',
    '查看插画',
    '打开文件位置',
    '查看统计',
    '标记为读完',
    '重置阅读状态',
    '内容语言',
    '书籍 CSS',
  ];

  MediaItemDialogFrame frame() {
    DialogListAction act(
      String label,
      IconData icon, {
      ItemMenuSlot? slot,
      DialogActionGroup group = DialogActionGroup.organize,
    }) => DialogListAction(
      label: label,
      icon: icon,
      slot: slot,
      group: group,
      onPressed: () => fired.add(label),
    );
    final ImageProvider cover = MemoryImage(coverBytes);
    return MediaItemDialogFrame(
      cover: Image(image: cover, fit: BoxFit.cover),
      coverBackdrop: cover,
      title: '【推しの子】 1',
      author: '赤坂アカ × 横槍メンゴ',
      progressLabel: '读到 9%',
      progress: 0.09,
      progressDetail: '第 17 / 186 页',
      launchInMenu: false,
      launchLabel: '继续阅读',
      onLaunch: () => fired.add('launch'),
      quickActions: <DialogQuickAction>[
        DialogQuickAction(
          label: quick[0],
          icon: FushiIcons.info,
          slot: ItemMenuSlot.primary,
          onPressed: () => fired.add(quick[0]),
        ),
        DialogQuickAction(
          label: quick[1],
          icon: FushiIcons.toc,
          slot: ItemMenuSlot.primary,
          onPressed: () => fired.add(quick[1]),
        ),
      ],
      listActions: <DialogListAction>[
        DialogWorkbenchAction(
          label: rows[0],
          icon: FushiIcons.voice,
          subtitle: '还没开始',
          loadStatus: () async => '已识别 128 句',
          onPressed: () => fired.add(rows[0]),
        ),
        act(edit[0], FushiIcons.edit, slot: ItemMenuSlot.edit),
        act(edit[1], FushiIcons.info, slot: ItemMenuSlot.edit),
        act(edit[2], FushiIcons.image, slot: ItemMenuSlot.edit),
        act(edit[3], FushiIcons.search, slot: ItemMenuSlot.edit),
        act(rows[1], FushiIcons.libraryAdd),
        act(rows[2], FushiIcons.tag),
        act(sort[0], FushiIcons.sortByAlpha, slot: ItemMenuSlot.sort),
        act(sort[1], FushiIcons.history, slot: ItemMenuSlot.sort),
        DialogListAction(
          label: rows[3],
          icon: FushiIcons.shield,
          slot: ItemMenuSlot.toggle,
          subtitle: '分级与上锁',
          onPressed: () => fired.add(rows[3]),
        ),
        act(more[0], FushiIcons.ocr, group: DialogActionGroup.content),
        act(more[1], FushiIcons.image, group: DialogActionGroup.content),
        act(more[2], FushiIcons.folder, slot: ItemMenuSlot.more),
        act(more[3], FushiIcons.statistics, group: DialogActionGroup.progress),
        act(more[4], FushiIcons.check, group: DialogActionGroup.progress),
        act(more[5], FushiIcons.refresh, group: DialogActionGroup.progress),
        act(more[6], FushiIcons.language, group: DialogActionGroup.settings),
        act(more[7], FushiIcons.code, group: DialogActionGroup.settings),
      ],
      dangerActions: <DialogDangerAction>[
        DialogDangerAction(label: rows[4], onPressed: () => fired.add(rows[4])),
      ],
    );
  }

  ThemeData themeOf(_Skin skin, Brightness brightness) {
    final bool dark = brightness == Brightness.dark;
    return buildFushiThemeData(
      scheme: skin == _Skin.eink
          ? buildEinkColorScheme(brightness)
          : buildFushiColorScheme(
              seedColor: const Color(0xFF4A5C92),
              brightness: brightness,
            ),
      textTheme: dark
          ? Typography.material2021().white
          : Typography.material2021().black,
      glass: skin == _Skin.apple
          ? FushiGlassMaterial.premium
          : FushiGlassMaterial.off,
      glassDesign: skin == _Skin.apple,
      eink: skin == _Skin.eink,
    );
  }

  Future<void> open(
    WidgetTester tester,
    _Form form, {
    _Skin skin = _Skin.fushi,
    double textScale = 1,
    Size? screen,
    Brightness brightness = Brightness.dark,
    MediaItemDialogFrame Function()? builder,
  }) async {
    fired = <String>[];
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = screen ?? form.screen;
    addTearDown(tester.view.reset);
    void show(BuildContext context) => showMediaItemActions<void>(
      context: context,
      builder: (_) => (builder ?? frame)(),
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey<String>('shot_root'),
        child: TranslationProvider(
          child: withShortcutScope(
            MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: themeOf(skin, brightness),
              builder: (BuildContext context, Widget? child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(textScale)),
                child: FushiGlassScope(child: child!),
              ),
              home: Scaffold(
                body: Align(
                  alignment: const Alignment(-0.6, 0),
                  child: Builder(
                    builder: (BuildContext context) => ContextMenuTrigger(
                      onInvoke: contextMenuInvoker(() => show(context)),
                      child: GestureDetector(
                        onLongPress: () => show(context),
                        child: SizedBox(
                          key: cardKey,
                          width: 140,
                          height: 199,
                          child: Image.memory(coverBytes, fit: BoxFit.cover),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    // 封面先解码好：菜单第一帧就按真实比例定尺寸。
    await tester.runAsync(() async {
      final BuildContext context = tester.element(find.byKey(cardKey));
      await precacheImage(MemoryImage(coverBytes), context);
      await precacheImage(
        ResizeImage.resizeIfNeeded(64, null, MemoryImage(coverBytes)),
        context,
      );
    });
    await tester.pumpAndSettle();
    if (form == _Form.menu) {
      await tester.tap(find.byKey(cardKey), buttons: kSecondaryMouseButton);
    } else {
      await tester.longPress(find.byKey(cardKey));
    }
    await tester.pumpAndSettle();
  }

  Finder keyed(String key) => find.byKey(ValueKey<String>(key));

  Future<void> shot(WidgetTester tester, String name) async {
    await tester.runAsync(() async {
      final ui.Image image = await tester
          .renderObject<RenderRepaintBoundary>(keyed('shot_root'))
          .toImage(pixelRatio: 2);
      final ByteData? png = await image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      final File out = File('$_shotsDir/$name.png');
      await out.parent.create(recursive: true);
      await out.writeAsBytes(png!.buffer.asUint8List());
    });
  }

  /// 面板与抽屉在原处换页；按 Esc 返回。
  Future<void> expectBehind(
    WidgetTester tester,
    String rowKey,
    List<String> labels,
  ) async {
    await tester.ensureVisible(keyed(rowKey));
    await tester.pumpAndSettle();
    await tester.tap(keyed(rowKey));
    await tester.pumpAndSettle();
    for (final String label in labels) {
      expect(find.text(label), findsOneWidget, reason: '$rowKey 里缺「$label」');
    }
    expect(tester.takeException(), isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  }

  for (final _Skin skin in _Skin.values) {
    for (final _Form form in _Form.values) {
      for (final double scale in <double>[1, 1.6]) {
        testWidgets('${skin.name} ${form.name} ×$scale：不溢出，动作一项不少', (
          WidgetTester tester,
        ) async {
          await open(tester, form, skin: skin, textScale: scale);
          expect(tester.takeException(), isNull);
          expect(find.byType(MediaItemDialogFrame), findsOneWidget);
          for (final String label in <String>[...quick, ...rows]) {
            expect(find.text(label), findsOneWidget, reason: label);
          }
          // 灰色小字一律不画（说明只进提示与读屏）。
          for (final String text in <String>['还没开始', '已识别 128 句', '分级与上锁']) {
            expect(find.text(text), findsNothing, reason: text);
          }
          expect(
            keyed('item_menu_launch'),
            form == _Form.menu ? findsNothing : findsOneWidget,
          );
          final bool panel = form == _Form.panel || form == _Form.panelSmall;
          // 面板放得下更多行：内容类动作与「打开文件位置」直接露出来。
          final List<String> shown = panel
              ? more.sublist(0, 3)
              : const <String>[];
          for (final String label in shown) {
            expect(find.text(label), findsOneWidget, reason: label);
          }
          if (skin == _Skin.apple && form == _Form.menu) return;
          await expectBehind(tester, 'item_menu_edit_group', edit);
          await expectBehind(tester, 'item_menu_sort_group', sort);
          await expectBehind(
            tester,
            'item_menu_more',
            more.where((String l) => !shown.contains(l)).toList(),
          );
          expect(find.byType(MediaItemDialogFrame), findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.byType(MediaItemDialogFrame), findsNothing);
        });
      }
    }
  }

  testWidgets('apple menu：二级菜单里的动作都在', (WidgetTester tester) async {
    await open(tester, _Form.menu, skin: _Skin.apple);
    await tester.tap(keyed('item_menu_more'));
    await tester.pumpAndSettle();
    for (final String label in more) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(tester.takeException(), isNull);
  });

  for (final _Form form in <_Form>[
    _Form.panel,
    _Form.panelSmall,
    _Form.sheet,
  ]) {
    testWidgets('${form.name}：换页时外框大小不变，焦点回到打开它的那一行', (
      WidgetTester tester,
    ) async {
      await open(tester, form);
      final Finder box = find.byType(MediaItemDialogFrame);
      Size size() => tester.getSize(
        form == _Form.sheet
            ? box
            : find.descendant(of: box, matching: find.byType(Stack)).first,
      );
      final Size before = size();
      final FocusNode row = Focus.of(
        tester.element(
          find.descendant(
            of: keyed('item_menu_more'),
            matching: find.text(t.item_menu_more),
          ),
        ),
      );
      row.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(keyed('item_menu_back'), findsOneWidget);
      expect(size(), before, reason: '换页不改变外框大小');
      expect(
        Focus.of(
          tester.element(
            find.descendant(
              of: keyed('item_menu_back'),
              matching: find.text(t.item_menu_more),
            ),
          ),
        ).hasPrimaryFocus,
        isTrue,
        reason: '焦点落到新的一页上',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(keyed('item_menu_back'), findsNothing);
      expect(row.hasPrimaryFocus, isTrue);
      expect(size(), before);
    });
  }

  testWidgets('宽屏面板：左封面与进度，右标题 / 快捷动作 / 分组卡，底部删除与继续阅读', (
    WidgetTester tester,
  ) async {
    await open(tester, _Form.panel);
    final Rect bar = tester.getRect(keyed('item_menu_progress_bar'));
    final Rect title = tester.getRect(keyed('item_menu_title'));
    final Rect quickRow = tester.getRect(find.text(quick[0]));
    final Rect workbench = tester.getRect(keyed('item_menu_workbench'));
    final Rect launch = tester.getRect(keyed('item_menu_launch'));
    final Rect delete = tester.getRect(find.text('删除'));
    expect(bar.right, lessThan(title.left));
    expect(title.bottom, lessThan(quickRow.top));
    expect(quickRow.bottom, lessThan(workbench.top));
    expect(workbench.bottom, lessThan(launch.top));
    expect(delete.center.dy, closeTo(launch.center.dy, 1));
    expect(delete.right, lessThan(launch.left));
    // 分组卡两列。
    expect(
      tester.getRect(keyed('item_menu_edit_group')).left,
      greaterThan(workbench.right),
    );
    // 「加入合集」补成第三个快捷动作。
    expect(
      tester.getRect(find.text('加入合集')).center.dy,
      closeTo(quickRow.center.dy, 1),
    );
    expect(
      tester.getRect(find.text('第 17 / 186 页')).right,
      closeTo(bar.right, 1),
    );
    await tester.tap(keyed('item_menu_launch'));
    expect(fired, <String>['launch']);
  });

  for (final (_Form form, double pad) in <(_Form, double)>[
    (_Form.panel, 28),
    (_Form.panelSmall, 20),
  ]) {
    testWidgets('${form.name}：页数与进度条右端对齐，底部按钮留出内边距', (
      WidgetTester tester,
    ) async {
      await open(tester, form);
      final Rect panel = tester.getRect(
        find
            .descendant(
              of: find.byType(Dialog),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(
        panel.bottom - tester.getRect(keyed('item_menu_launch')).bottom,
        closeTo(pad, 1),
      );
      expect(
        tester.getRect(find.text('第 17 / 186 页')).right,
        closeTo(tester.getRect(keyed('item_menu_progress_bar')).right, 1),
      );
    });
  }

  testWidgets('抽屉：页数与进度条右端对齐', (WidgetTester tester) async {
    await open(tester, _Form.sheet);
    expect(
      tester.getRect(find.text('第 17 / 186 页')).right,
      closeTo(tester.getRect(keyed('item_menu_progress_bar')).right, 1),
    );
  });

  for (final _Skin skin in <_Skin>[_Skin.fushi, _Skin.eink]) {
    testWidgets('${skin.name} 右键菜单：整张显示，不盖住卡片', (WidgetTester tester) async {
      await open(tester, _Form.menu, skin: skin);
      final Rect menu = tester.getRect(find.byType(MediaItemDialogFrame));
      expect(menu.overlaps(tester.getRect(find.byKey(cardKey))), isFalse);
      expect(
        tester.getRect(find.text('删除')).bottom,
        lessThan(menu.bottom),
        reason: '最后一行不被裁掉',
      );
      for (final ScrollableState s in tester.stateList<ScrollableState>(
        find.descendant(
          of: find.byType(MediaItemDialogFrame),
          matching: find.byType(Scrollable),
        ),
      )) {
        expect(s.position.maxScrollExtent, 0);
      }
    });
  }

  testWidgets('主色整块只给继续阅读', (WidgetTester tester) async {
    for (final _Form form in <_Form>[_Form.menu, _Form.panel, _Form.sheet]) {
      await open(tester, form);
      final ColorScheme scheme = Theme.of(
        tester.element(find.byType(MediaItemDialogFrame)),
      ).colorScheme;
      final List<Color?> fills = tester
          .widgetList<Material>(
            find.descendant(
              of: find.byType(MediaItemDialogFrame),
              matching: find.byType(Material),
            ),
          )
          .map((Material m) => m.color)
          .toList();
      expect(fills, isNot(contains(scheme.primaryContainer)));
      expect(
        fills.where((Color? c) => c == scheme.primary).length,
        form == _Form.menu ? 0 : 1,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    }
  });

  testWidgets('抽屉里删除点一下就触发，不用长按', (WidgetTester tester) async {
    await open(tester, _Form.sheet);
    await tester.ensureVisible(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    expect(fired, <String>['删除']);
  });

  for (final _Skin skin in _Skin.values) {
    testWidgets('${skin.name} 抽屉：开着的动作读屏念得出「已选中」', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await open(
        tester,
        _Form.sheet,
        skin: skin,
        builder: () => MediaItemDialogFrame(
          title: '第 3 集',
          showLaunchAction: false,
          listActions: <DialogListAction>[
            for (final (String label, bool on) in <(String, bool)>[
              ('已读完', true),
              ('标签', false),
            ])
              DialogListAction(
                label: label,
                icon: FushiIcons.tag,
                selected: on,
                onPressed: () => fired.add(label),
              ),
          ],
        ),
      );
      expect(
        tester.getSemantics(find.text('已读完')),
        isSemantics(isSelected: true, hasTapAction: true),
      );
      expect(
        tester.getSemantics(find.text('标签')),
        isNot(isSemantics(isSelected: true)),
      );
      handle.dispose();
    });
  }

  testWidgets('没有封面、进度与主动作的条目：面板收窄，不留空位', (WidgetTester tester) async {
    await open(
      tester,
      _Form.panel,
      builder: () => MediaItemDialogFrame(
        title: '第 3 集',
        showLaunchAction: false,
        listActions: <DialogListAction>[
          DialogListAction(
            label: '标签',
            icon: FushiIcons.tag,
            onPressed: () => fired.add('标签'),
          ),
        ],
      ),
    );
    expect(tester.takeException(), isNull);
    expect(keyed('item_menu_progress_bar'), findsNothing);
    expect(keyed('item_menu_launch'), findsNothing);
    await tester.tap(find.text('标签'));
    expect(fired, <String>['标签']);
  });

  if (_shotsDir.isNotEmpty) {
    testWidgets('shots', (WidgetTester tester) async {
      await tester.runAsync(() async {
        await loadFushiIconFonts();
        for (final String family in <String>['Roboto', '.SF UI Text']) {
          final FontLoader loader = FontLoader(family)
            ..addFont(
              File(r'C:\Windows\Fonts\NotoSansSC-VF.ttf').readAsBytes().then(
                (List<int> b) => ByteData.sublistView(Uint8List.fromList(b)),
              ),
            );
          await loader.load();
        }
      });
      // 测试默认把阴影画成硬边色块，出图要真阴影；断言前必须还原。
      debugDisableShadows = false;
      for (final _Skin skin in _Skin.values) {
        for (final Brightness brightness in <Brightness>[
          Brightness.dark,
          if (skin != _Skin.apple) Brightness.light,
        ]) {
          for (final _Form form in _Form.values) {
            await tester.pumpWidget(const SizedBox());
            final String name = '${form.name}_${skin.name}_${brightness.name}';
            await open(
              tester,
              form,
              skin: skin,
              brightness: brightness,
              screen: form == _Form.sheet ? const Size(390, 844) : null,
            );
            await shot(tester, name);
            if (skin == _Skin.fushi && brightness == Brightness.dark) {
              await tester.ensureVisible(keyed('item_menu_more'));
              await tester.pumpAndSettle();
              await tester.tap(keyed('item_menu_more'));
              await tester.pumpAndSettle();
              await shot(tester, '${name}_more');
            }
          }
        }
      }
      debugDisableShadows = true;
    });
  }
}
