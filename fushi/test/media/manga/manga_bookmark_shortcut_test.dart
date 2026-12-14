import 'dart:io';

import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_defaults.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';

import 'package:fushi/src/media/manga/reader/page/manga_reader_input.dart';
import '../../helpers/source_guard.dart';

/// 反馈 FhspOXxPl_：漫画阅读器「添加当前页为书签」快捷键。
///
/// MangaFushiPage 过重，无法在纯 widget test 拉起完整链路（同
/// `manga_study_clock_inputs_test` 纪律）：默认键表 / 注册表解析 / 解析层纯函数 /
/// 命令键桥 token 与生成的 JS 按行为测，页面接线按源码守卫钉。
void main() {
  final String src = maskComments(
    File(
      'lib/src/media/manga/reader/manga_fushi_page.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n'),
  );
  // 输入解析与统一执行体归 MangaReaderInputController（第 5 批拆漫画页 State）。
  final String input = maskComments(
    File(
      'lib/src/media/manga/reader/page/manga_reader_input_controller.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n'),
  );

  // 书签归 MangaBookmarksController，页内 JS 消息归 MangaWebViewBridge（L4 第三轮）。
  final String bookmarks = maskComments(
    File(
      'lib/src/media/manga/reader/page/manga_bookmarks_controller.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n'),
  );
  final String bridge = maskComments(
    File(
      'lib/src/media/manga/reader/page/manga_webview_bridge.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n'),
  );

  group('默认绑定：键盘 B，手柄留空', () {
    test('manga scope，五平台键盘默认 B、无手柄默认', () {
      expect(ShortcutAction.mangaToggleBookmark.scope, ShortcutScope.manga);
      for (final TargetPlatform platform in const <TargetPlatform>[
        TargetPlatform.windows,
        TargetPlatform.linux,
        TargetPlatform.macOS,
        TargetPlatform.android,
        TargetPlatform.iOS,
      ]) {
        final ShortcutBindingSet set = ShortcutDefaults.forPlatform(
          platform,
        )[ShortcutAction.mangaToggleBookmark]!;
        expect(
          set.keyboardBindings,
          contains(const InputBinding(key: LogicalKeyboardKey.keyB)),
          reason: '$platform',
        );
        expect(set.gamepadBindings, isEmpty, reason: '$platform');
      }
    });

    test('manga 界面内没有别的动作默认占 B，注册表解析到本动作', () {
      final Map<ShortcutAction, ShortcutBindingSet> defaults =
          ShortcutDefaults.forPlatform(TargetPlatform.windows);
      final String token = const InputBinding(
        key: LogicalKeyboardKey.keyB,
      ).serialize();
      for (final ShortcutScope scope in ShortcutSurface.manga.resolvedScopes) {
        for (final ShortcutAction action in ShortcutAction.actionsForScope(
          scope,
        )) {
          if (action == ShortcutAction.mangaToggleBookmark) continue;
          expect(
            defaults[action]!.keyboardBindings.map(
              (InputBinding b) => b.serialize(),
            ),
            isNot(contains(token)),
            reason: '${action.key} 也默认绑 B，会遮蔽 manga_toggle_bookmark',
          );
        }
      }
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows);
      expect(
        registry.resolve(
          ShortcutSurface.manga,
          KeyboardShortcutInput(
            LogicalKeyboardKey.keyB,
            modifiers: const <ModifierKey>{},
          ),
        ),
        ShortcutAction.mangaToggleBookmark,
      );
    });
  });

  test('解析层：不吃两道翻页门控（查词弹窗开着 / webtoon 下照样能加书签）', () {
    for (final bool dictionaryShown in <bool>[false, true]) {
      for (final MangaReadingMode mode in MangaReadingMode.values) {
        for (final bool crossPageStep in <bool>[false, true]) {
          expect(
            mangaInputActionForShortcut(
              action: ShortcutAction.mangaToggleBookmark,
              crossPageStep: crossPageStep,
              dictionaryShown: dictionaryShown,
              mode: mode,
            ),
            MangaReaderInputAction.toggleBookmark,
            reason: 'dict=$dictionaryShown mode=$mode cross=$crossPageStep',
          );
        }
      }
    }
  });

  group('命令键桥：WebView 持焦时也收得到，键表按当前绑定生成', () {
    test('默认绑定下含 B / M / I / P 的 bridge token', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows);
      final List<String> tokens = mangaCommandKeyBridgeTokens(registry);
      expect(tokens, containsAll(<String>['KeyB', 'KeyM', 'KeyI', 'KeyP']));
    });

    test('改键后 token 表跟着变（设置里改的键 WebView 持焦时也生效）', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows)
        ..updateBinding(
          ShortcutAction.mangaToggleBookmark,
          const ShortcutBindingSet(
            keyboardBindings: <InputBinding>[
              InputBinding(
                key: LogicalKeyboardKey.keyK,
                modifiers: <ModifierKey>{ModifierKey.ctrl},
              ),
            ],
          ),
        );
      final List<String> tokens = mangaCommandKeyBridgeTokens(registry);
      expect(tokens, contains('Ctrl+KeyK'));
      expect(tokens, isNot(contains('KeyB')));
      // 桥回传的 token 能被同一套反解析吃回去，并解析到本动作。
      final InputBinding? back = InputBinding.fromBridgeToken('Ctrl+KeyK');
      expect(back, isNotNull);
      expect(
        registry.resolve(
          ShortcutSurface.manga,
          KeyboardShortcutInput(back!.key, modifiers: back.modifiers),
        ),
        ShortcutAction.mangaToggleBookmark,
      );
    });

    test('与翻页桥 / 平移桥重叠的 token 剔除（否则一次按键执行两遍）', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows)
        ..updateBinding(
          ShortcutAction.mangaToggleBookmark,
          const ShortcutBindingSet(
            keyboardBindings: <InputBinding>[
              InputBinding(key: LogicalKeyboardKey.arrowLeft),
              InputBinding(
                key: LogicalKeyboardKey.arrowUp,
                modifiers: <ModifierKey>{ModifierKey.ctrl},
              ),
            ],
          ),
        );
      final List<String> tokens = mangaCommandKeyBridgeTokens(registry);
      expect(tokens, isNot(contains('ArrowLeft')));
      expect(tokens, isNot(contains('Ctrl+ArrowUp')));
      expect(mangaNavigationKeyBridgeScript, contains("'ArrowLeft'"));
      expect(mangaPanKeyBridgeScript, contains("'Ctrl+ArrowUp'"));
    });

    test('生成的脚本：独立 handler、带 token、按住不连发、独占', () {
      final String script = mangaCommandKeyBridgeScript(<String>['KeyB']);
      expect(script, contains('__fushiKeyBridgeInstalled_onMangaCommandKey'));
      expect(script, contains("callHandler('onMangaCommandKey'"));
      expect(script, contains("'KeyB'"));
      expect(script, contains('if (e.repeat) return;'));
      expect(script, contains('e.stopImmediatePropagation();'));
    });
  });

  group('页面接线（源码守卫）', () {
    test('执行体与书签面板「当前页」一行同一入口', () {
      final String exec = methodBody(input, '  void execute(');
      final RegExpMatch? block = RegExp(
        r'if \(action == MangaReaderInputAction\.toggleBookmark\) \{[\s\S]*?return;',
      ).firstMatch(exec);
      expect(block, isNotNull);
      expect(block!.group(0), contains('_host.inputHostToggleBookmark();'));
      expect(
        methodBody(src, '  void inputHostToggleBookmark()'),
        contains('_bookmarks.toggleHere()'),
      );
      expect(
        bookmarks,
        contains('Future<void> toggleHere() => toggle(onScreen());'),
      );
      expect(bookmarks, contains('toggleCurrent: toggle,'));
    });

    test('命令键桥注册了 handler、换窗时按注册表注入，回调汇进同一解析入口', () {
      expect(
        RegExp(
          r"handlerName: 'onMangaCommandKey',\s*callback: \(List<dynamic> args\) \{"
          r'[\s\S]*?_input\.handleBridgeToken\(args\[0\] as String\);',
        ).hasMatch(bridge),
        isTrue,
      );
      // 换窗注入归 MangaWindowDocumentLoader（L4 第三轮 2/2），注册表由页面装配时传入。
      final String window = maskComments(
        File(
          'lib/src/media/manga/reader/page/manga_window_document_loader.dart',
        ).readAsStringSync().replaceAll('\r\n', '\n'),
      );
      expect(
        RegExp(
          r'mangaCommandKeyBridgeScript\(\s*'
          r'mangaCommandKeyBridgeTokens\(_registry\),',
        ).hasMatch(window),
        isTrue,
      );
      expect(src, contains('registry: appModelNoUpdate.shortcutRegistry,'));
    });

    test('桥 token 用 fromBridgeToken 反解析（认小键盘 DOM code）', () {
      final String handler = methodBody(input, '  bool handleBridgeToken(');
      expect(handler, contains('InputBinding.fromBridgeToken(key)'));
    });
  });
}
