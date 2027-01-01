import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi/src/platform/desktop/desktop_tray.dart';
import 'package:fushi/src/platform/desktop/desktop_tray_panel.dart';
import 'package:fushi/src/second_screen/companion/companion_continue.dart';
import 'package:fushi/src/second_screen/companion/companion_protocol.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

import '../../helpers/dart_decl_ast.dart';
import '../../helpers/source_guard.dart';

/// 托盘菜单拼装、通道去重与原生侧「只拦用户关闭手势」的契约。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String label(DesktopTrayEntry entry) => 'L:${entry.name}';

  List<String> shape(List<DesktopTrayMenuItem> items) => <String>[
    for (final DesktopTrayMenuItem item in items)
      '${item.entry.role.name}:${item.entry.name}',
  ];

  group('buildDesktopTrayMenu', () {
    test('全开时按版块排好', () {
      final List<DesktopTrayMenuItem> items = buildDesktopTrayMenu(
        isModuleEnabled: (_) => true,
        labelOf: label,
        screenOcrAvailable: true,
        clipboardLookupAvailable: true,
      );
      expect(shape(items), <String>[
        'header:show',
        'tool:lookup',
        'tool:clipboardLookup',
        'tool:screenOcr',
        'nav:books',
        'nav:manga',
        'nav:video',
        'nav:music',
        'nav:srs',
        'footer:settings',
        'footer:exit',
      ]);
      expect(items.first.label, 'L:show');
    });

    test('关掉的模块不出现', () {
      const Set<ModuleId> off = <ModuleId>{
        ModuleId.lookup,
        ModuleId.books,
        ModuleId.manga,
        ModuleId.video,
        ModuleId.music,
        ModuleId.srs,
      };
      final List<DesktopTrayMenuItem> items = buildDesktopTrayMenu(
        isModuleEnabled: (ModuleId module) => !off.contains(module),
        labelOf: label,
        screenOcrAvailable: false,
        clipboardLookupAvailable: false,
      );
      expect(shape(items), <String>[
        'header:show',
        'footer:settings',
        'footer:exit',
      ]);
    });

    test('导航项要求原生先露出窗口，带图标码位', () {
      final List<DesktopTrayMenuItem> items = buildDesktopTrayMenu(
        isModuleEnabled: (_) => true,
        labelOf: label,
        screenOcrAvailable: true,
        clipboardLookupAvailable: true,
      );
      final Map<String, Map<String, Object>> wire =
          <String, Map<String, Object>>{
            for (final DesktopTrayMenuItem item in items)
              item.entry.id: item.toWire(),
          };
      for (final MapEntry<String, Map<String, Object>> e in wire.entries) {
        expect(
          e.value['icon'],
          e.key == 'show' ? 0 : greaterThan(0),
          reason: '${e.key}：除了画 app 图标的顶行，每项都要有图标',
        );
      }
      expect(wire['books']!['revealWindow'], isTrue);
      expect(wire['settings']!['revealWindow'], isTrue);
      // 不打扰正在用的别的应用：剪贴板查词 / 截屏识字 / 退出都不把主窗口拽出来。
      expect(wire['clipboardLookup']!['revealWindow'], isFalse);
      expect(wire['screenOcr']!['revealWindow'], isFalse);
      expect(wire['exit']!['revealWindow'], isFalse);
    });
  });

  test('「已收进托盘」提示标记是设备本地键，不随 Profile 切换重弹', () {
    expect(isKnownPreferenceKey('desktop_tray_hint_shown'), isTrue);
    expect(ProfileKeys.isExcludedPref('desktop_tray_hint_shown'), isTrue);
  });

  group('DesktopTray 通道', () {
    const MethodChannel channel = MethodChannel('app.fushi/tray.test');
    late List<MethodCall> calls;

    setUp(() {
      calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            calls.add(call);
            return true;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    List<DesktopTrayMenuItem> menu() => buildDesktopTrayMenu(
      isModuleEnabled: (_) => true,
      labelOf: label,
      screenOcrAvailable: true,
      clipboardLookupAvailable: true,
    );

    test('未选择时先询问，显式选择退出后仍为 false 也要更新原生状态', () async {
      final DesktopTray tray = DesktopTray(
        platformSupported: true,
        channel: channel,
      );
      int prompts = 0;
      tray.attach(
        onEntry: (DesktopTrayEntry _) {},
        onHiddenToTray: () {},
        onCloseRequested: () => prompts++,
      );
      tray.sync(
        items: menu(),
        tooltip: 'Fushi',
        closeToTray: false,
        askBeforeClose: true,
      );
      await pumpEventQueue();
      expect(
        (calls.single.arguments as Map<Object?, Object?>)['askBeforeClose'],
        isTrue,
      );
      await tray.handleNativeCallForTest(const MethodCall('onCloseRequested'));
      expect(prompts, 1);
      tray.setCloseToTray(false);
      await pumpEventQueue();
      expect(calls, hasLength(2));
      expect(
        (calls.last.arguments as Map<Object?, Object?>)['askBeforeClose'],
        isNull,
      );
      expect(await tray.hideToTray(), isTrue);
      expect(calls.last.method, 'hideToTray');
      tray.detach();
    });
    test('同内容只推一次；开关变化立即重推', () async {
      final DesktopTray tray = DesktopTray(
        platformSupported: true,
        channel: channel,
      );
      tray.setCloseToTray(true);
      await pumpEventQueue();
      expect(calls, isEmpty, reason: '菜单还没拼出来时不挂图标');

      tray.sync(items: menu(), tooltip: 'Fushi', closeToTray: false);
      tray.sync(items: menu(), tooltip: 'Fushi', closeToTray: false);
      await pumpEventQueue();
      expect(calls, hasLength(1));
      final Map<Object?, Object?> args =
          calls.single.arguments as Map<Object?, Object?>;
      expect(calls.single.method, 'configure');
      expect(args['visible'], isTrue);
      expect(args['closeToTray'], isFalse);
      expect((args['items']! as List<Object?>).length, menu().length);

      tray.setCloseToTray(true);
      await pumpEventQueue();
      expect(calls, hasLength(2));
      expect(
        (calls.last.arguments as Map<Object?, Object?>)['closeToTray'],
        isTrue,
      );
    });

    DesktopTrayPanelContent content({
      String subtitle = '',
      List<DesktopTrayContinueItem> continues =
          const <DesktopTrayContinueItem>[],
    }) => DesktopTrayPanelContent(
      style: desktopTrayPanelStyle(
        ColorScheme.fromSeed(seedColor: const Color(0xFF6750A4)),
        eink: false,
        reduceMotion: false,
      ),
      subtitle: subtitle,
      continueLabel: '继续',
      continues: continues,
      hints: const <DesktopTrayEntry, String>{
        DesktopTrayEntry.lookup: 'Ctrl+Alt+F',
      },
    );

    test('面板内容：同内容只推一次，变了才重推', () async {
      final DesktopTray tray = DesktopTray(
        platformSupported: true,
        channel: channel,
      );
      await tray.setPanelContent(content());
      await tray.setPanelContent(content());
      expect(calls, hasLength(1));
      expect(calls.single.method, 'setPanelContent');
      final Map<Object?, Object?> args =
          calls.single.arguments as Map<Object?, Object?>;
      expect(args['hints'], <String, String>{'lookup': 'Ctrl+Alt+F'});

      await tray.setPanelContent(
        content(
          continues: const <DesktopTrayContinueItem>[
            DesktopTrayContinueItem(
              link: 'fushi://widget/continue?kind=manga&id=1',
              title: 'T',
              meta: '漫画',
              icon: FushiIcons.manga,
            ),
          ],
        ),
      );
      expect(calls, hasLength(2));
      final Map<Object?, Object?> row =
          ((calls.last.arguments as Map<Object?, Object?>)['continues']!
                      as List<Object?>)
                  .single!
              as Map<Object?, Object?>;
      expect(row.containsKey('progress'), isFalse, reason: '进度未知就不画进度条');
      expect(row.containsKey('cover'), isFalse);
    });

    test('不支持的平台不碰通道', () async {
      final DesktopTray tray = DesktopTray(
        platformSupported: false,
        channel: channel,
      );
      tray.sync(items: menu(), tooltip: 'Fushi', closeToTray: true);
      await tray.showNotification(title: 't', body: 'b');
      await tray.notifyExiting();
      await pumpEventQueue();
      expect(calls, isEmpty);
    });

    test('退出链通知原生侧摘托盘标记', () async {
      final DesktopTray tray = DesktopTray(
        platformSupported: true,
        channel: channel,
      );
      await tray.notifyExiting();
      expect(calls.single.method, 'exiting');
    });

    test('原生回调分发到对应处理器，未知 id 忽略', () async {
      final DesktopTray tray = DesktopTray(
        platformSupported: true,
        channel: channel,
      );
      final List<DesktopTrayEntry> entries = <DesktopTrayEntry>[];
      int hidden = 0;
      int activated = 0;
      final List<String> links = <String>[];
      int refreshed = 0;
      tray.attach(
        onContinue: links.add,
        onPanelRefresh: () => refreshed++,
        onEntry: entries.add,
        onHiddenToTray: () => hidden++,
        onActivate: () => activated++,
      );
      await tray.handleNativeCallForTest(
        const MethodCall('onMenuItem', 'manga'),
      );
      await tray.handleNativeCallForTest(
        const MethodCall('onMenuItem', 'no_such_entry'),
      );
      await tray.handleNativeCallForTest(const MethodCall('onHiddenToTray'));
      await tray.handleNativeCallForTest(const MethodCall('onActivate'));
      expect(entries, <DesktopTrayEntry>[DesktopTrayEntry.manga]);
      await tray.handleNativeCallForTest(
        const MethodCall('onContinue', 'fushi://widget/continue?id=1'),
      );
      await tray.handleNativeCallForTest(const MethodCall('onPanelRefresh'));
      expect(links, <String>['fushi://widget/continue?id=1']);
      expect(refreshed, 1);
      expect(hidden, 1);
      expect(activated, 1);
      expect(tray.takeUserCloseGesture(), isFalse);
      await tray.handleNativeCallForTest(
        const MethodCall('onUserCloseGesture'),
      );
      expect(tray.takeUserCloseGesture(), isTrue);
      expect(tray.takeUserCloseGesture(), isFalse, reason: '标记只管一次 close');
      tray.detach();
    });
  });

  group('面板内容', () {
    CompanionContinueCandidate candidate(String id, int at) =>
        CompanionContinueCandidate(
          id: id,
          recentAt: at,
          item: CompanionContinueItem(
            kind: CompanionContinueKind.book,
            title: id,
            link: 'fushi://widget/continue?id=$id',
          ),
        );

    test('「继续」取最近的两项，最新在前', () {
      final List<CompanionContinueCandidate> picked = pickDesktopTrayContinues(
        <CompanionContinueCandidate>[
          candidate('old', 1),
          candidate('newest', 9),
          candidate('newer', 5),
        ],
      );
      expect(picked.map((CompanionContinueCandidate c) => c.id), <String>[
        'newest',
        'newer',
      ]);
    });

    test('快捷键显示当前绑定，没绑的不显示', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows);
      expect(desktopTrayHints(registry), <DesktopTrayEntry, String>{
        DesktopTrayEntry.lookup: 'Ctrl+Alt+F',
        DesktopTrayEntry.screenOcr: 'Ctrl+Alt+O',
      });
      registry.loadDefaults(TargetPlatform.android);
      expect(desktopTrayHints(registry), isEmpty, reason: '没有绑定就不显示');
    });

    test('墨水屏与减弱动态效果不播动效', () {
      final ColorScheme colors = ColorScheme.fromSeed(
        seedColor: const Color(0xFF6750A4),
      );
      for (final (bool eink, bool reduce) in <(bool, bool)>[
        (true, false),
        (false, true),
      ]) {
        final DesktopTrayPanelStyle style = desktopTrayPanelStyle(
          colors,
          eink: eink,
          reduceMotion: reduce,
        );
        expect(style.open, Duration.zero);
        expect(style.hoverFade, Duration.zero);
      }
      expect(
        desktopTrayPanelStyle(colors, eink: false, reduceMotion: false).open,
        greaterThan(Duration.zero),
      );
    });

    testWidgets('封面缩到盖住封面框，坏图回 null', (WidgetTester tester) async {
      await tester.runAsync(() async {
        final Directory dir = await Directory.systemTemp.createTemp('tray');
        addTearDown(() => dir.delete(recursive: true));
        final ui.PictureRecorder recorder = ui.PictureRecorder();
        Canvas(recorder).drawColor(const Color(0xFF336699), BlendMode.src);
        final ui.Image image = await recorder.endRecording().toImage(900, 600);
        final ByteData? png = await image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        final File file = File('${dir.path}/c.png');
        await file.writeAsBytes(png!.buffer.asUint8List());
        final Uint8List small = (await shrinkDesktopTrayCover(file.path))!;
        final ui.Codec codec = await ui.instantiateImageCodec(small);
        final ui.Image out = (await codec.getNextFrame()).image;
        expect(out.height, 150);
        expect(out.width, 225);

        await file.writeAsString('not an image');
        expect(await shrinkDesktopTrayCover(file.path), isNull);
      });
    });
  });

  group('原生侧关闭契约（源码守卫）', () {
    String read(String rel) =>
        File(rel).readAsStringSync().replaceAll('\r\n', '\n');

    test('只拦 SC_CLOSE，且排在 window_manager 之前；裸 WM_CLOSE 照旧退出', () {
      final String src = read('windows/runner/flutter_window.cpp');
      final String body = maskComments(
        methodBody(src, 'FlutterWindow::MessageHandler('),
      );
      final int intercept = body.indexOf(
        '(wparam & 0xFFF0) == SC_CLOSE &&\n      close_to_tray_ && HideToTray()',
      );
      final int plugins = body.indexOf('HandleTopLevelWindowProc(');
      expect(intercept, greaterThan(0), reason: '关闭到托盘必须只认 SC_CLOSE');
      expect(
        intercept,
        lessThan(plugins),
        reason: 'window_manager 会把 SC_CLOSE 变成 WM_CLOSE 走退出链，拦截必须在它之前',
      );
      // 安装器 / taskkill 用裸 WM_CLOSE 让 app 落盘退出（process_control.iss），
      // 绝不能被收进托盘。
      expect(
        RegExp(r'message == WM_CLOSE[^\n]*HideToTray').hasMatch(body),
        isFalse,
      );
    });

    test('第二实例启动能把收进托盘的主窗口找回来', () {
      final String main = read('windows/runner/main.cpp');
      expect(
        main,
        contains('::GetPropW(existing, ::fushi::kTrayHiddenWindowProp)'),
      );
      final String fw = read('windows/runner/flutter_window.cpp');
      expect(fw, contains('SetPropW(hwnd, ::fushi::kTrayHiddenWindowProp'));
      expect(fw, contains('RemovePropW(hwnd, ::fushi::kTrayHiddenWindowProp)'));
    });

    test('藏在托盘的首实例按「运行中」转交，不当退出中白等互斥量', () {
      final String main = maskComments(read('windows/runner/main.cpp'));
      final RegExpMatch? classifyCall = RegExp(
        r'ClassifyExistingInstance\(([^;]*)\);',
        dotAll: true,
      ).firstMatch(main);
      expect(classifyCall, isNotNull);
      expect(
        classifyCall!.group(1),
        contains('::fushi::kTrayHiddenWindowProp'),
        reason: '收进托盘的主窗显示过又不可见，不带托盘标记就会被判成退出中',
      );
      final String policy = read('windows/runner/startup_reveal_policy.h');
      expect(
        policy,
        contains('if (hidden_to_tray) return ExistingInstanceState::kInTray;'),
      );
    });

    test('退出链先摘托盘标记再隐藏主窗', () {
      final DartSource mainAst = DartSource.library('lib/app_main.dart');
      final String dartMain = mainAst.code(mainAst.unit);
      final int notify = dartMain.indexOf(
        'DesktopTray.instance.notifyExiting()',
      );
      final int hide = dartMain.indexOf("_guardedExitStep('window hide'");
      expect(notify, greaterThan(0));
      expect(notify, lessThan(hide), reason: '隐藏后再摘，二次启动会转交给正在退出的进程');
      final String fw = read('windows/runner/flutter_window.cpp');
      final String exitingBody = maskComments(
        methodBody(fw, 'if (call.method_name() == "exiting")'),
      );
      expect(
        exitingBody,
        contains('RemovePropW(hwnd, ::fushi::kTrayHiddenWindowProp)'),
      );
    });

    test('主窗属性在 WM_DESTROY 时用消息参数 hwnd 摘除', () {
      // Win32Window 处理 WM_DESTROY 时先清 window_handle_ 再调 OnDestroy，
      // OnDestroy 里 GetHandle() 已是 nullptr，在那里摘属性永远走不到。
      final String fw = read('windows/runner/flutter_window.cpp');
      final String handler = maskComments(
        methodBody(fw, 'FlutterWindow::MessageHandler('),
      );
      final String block = methodBody(handler, 'if (message == WM_DESTROY)');
      expect(
        block,
        contains('RemovePropW(hwnd, ::fushi::kMainWindowShownProp);'),
      );
      expect(
        block,
        contains('RemovePropW(hwnd, ::fushi::kTrayHiddenWindowProp);'),
      );
      final String onDestroyBody = maskComments(
        methodBody(fw, 'void FlutterWindow::OnDestroy()'),
      );
      expect(onDestroyBody, isNot(contains('RemovePropW')));
    });
  });
}
