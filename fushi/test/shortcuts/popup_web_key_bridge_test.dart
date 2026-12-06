import 'dart:io';

import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/focus/webview_key_bridge.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input.dart';
import 'package:fushi/src/media/video/web_video_session.dart'
    show webVideoKeyBridgeTokens;
import 'package:fushi/src/pages/implementations/fushi_web_browser_page.dart'
    show webBrowserKeyBridgeTokens;
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show
        lyricsKeyBridgeTokens,
        readerPopupKeyBridgeTokens,
        spreadKeyBridgeTokens;
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart'
    show srsReviewBridgeTokens, srsReviewPopupBridgeTokens;
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';

import '../helpers/source_guard.dart';

/// 一座键桥的两张键表：恒截获的 [keys] 与只在弹窗可见时截获的 [popupKeys]。
typedef _BridgeTokens = ({List<String> keys, List<String> popupKeys});

/// BUG-5872 续：WebView 键桥导出查词弹窗动作的键之后，弹窗**没开**时也截获它们——第三方
/// 网站（网页视频、内置浏览器）在非输入框上收不到 Ctrl+Enter（默认制卡键），漫画 webtoon
/// 绑在弹窗动作上的 ↑ / ↓ 失去原生滚动，复习卡面模板收不到自己的键。根因是键桥只有一张
/// 「恒截获」表；现在弹窗的键单独走 `popupKeys`，由文档级开关
/// `window.__fushiDictionaryPopupVisible` 门控，开关跟随登记处的可见性推送
/// （[DictionaryPopupKeyBridgeSync]）。
void main() {
  tearDown(DictionaryPopupGamepadRegistry.debugClear);

  const InputBinding altN = InputBinding(
    key: LogicalKeyboardKey.keyN,
    modifiers: <ModifierKey>{ModifierKey.alt},
  );
  const InputBinding ctrlEnter = InputBinding(
    key: LogicalKeyboardKey.enter,
    modifiers: <ModifierKey>{ModifierKey.ctrl},
  );

  /// 出厂表 + 「下一个词条」绑 Alt+N（出厂表里没人占）；制卡是出厂的 Ctrl+Enter。
  FushiShortcutRegistry registry() => FushiShortcutRegistry()
    ..loadDefaults(TargetPlatform.windows)
    ..updateBinding(
      ShortcutAction.popupNextEntry,
      const ShortcutBindingSet(keyboardBindings: <InputBinding>[altN]),
    );

  group('webViewKeyBridgeScript 的 popupKeys', () {
    final String script = webViewKeyBridgeScript(
      handlerName: 'h',
      keys: const <String>['KeyS'],
      popupKeys: const <String>['Ctrl+Enter'],
    );

    test('弹窗键存进独立的槽，不进恒截获表', () {
      expect(script, contains("window['__fushiKeyBridgeKeys_h'] = ['KeyS'];"));
      expect(
        script,
        contains("window['__fushiKeyBridgePopupKeys_h'] = ['Ctrl+Enter'];"),
      );
    });

    test('弹窗键只在文档级开关为 true 时参与匹配（未定义即关）', () {
      expect(
        script,
        contains(
          'var _popupKeys = window.$kWebViewDictionaryPopupVisibleFlag === true',
        ),
      );
      expect(script, contains('_popupKeys.indexOf(_cand[i]) !== -1'));
    });

    test('开关脚本', () {
      expect(
        webViewDictionaryPopupVisibleScript(true),
        'window.__fushiDictionaryPopupVisible = true;',
      );
      expect(
        webViewDictionaryPopupVisibleScript(false),
        'window.__fushiDictionaryPopupVisible = false;',
      );
    });
  });

  group('每座导出弹窗键的键桥：弹窗键只在 popupKeys 里', () {
    final FushiShortcutRegistry r = registry();
    final Map<String, _BridgeTokens> bridges = <String, _BridgeTokens>{
      '网页视频': webVideoKeyBridgeTokens(r),
      '内置浏览器': webBrowserKeyBridgeTokens(r),
      '阅读器 spread': (
        keys: spreadKeyBridgeTokens(r),
        popupKeys: readerPopupKeyBridgeTokens(
          r,
          alwaysTokens: spreadKeyBridgeTokens(r),
        ),
      ),
      '歌词文档': (
        keys: lyricsKeyBridgeTokens(r),
        popupKeys: readerPopupKeyBridgeTokens(
          r,
          alwaysTokens: lyricsKeyBridgeTokens(r),
        ),
      ),
      '漫画命令键': (
        keys: mangaCommandKeyBridgeTokens(r),
        popupKeys: mangaPopupKeyBridgeTokens(r),
      ),
      '复习卡面': (
        keys: srsReviewBridgeTokens(r),
        popupKeys: srsReviewPopupBridgeTokens(r),
      ),
    };
    // 两种 token 形态（serialize / bridgeToken）对这两个键相同。
    final List<String> popupTokens = <String>[
      altN.serialize(),
      ctrlEnter.serialize(),
    ];

    for (final MapEntry<String, _BridgeTokens> b in bridges.entries) {
      test(b.key, () {
        expect(b.value.popupKeys, containsAll(popupTokens), reason: b.key);
        expect(
          b.value.keys.toSet().intersection(popupTokens.toSet()),
          isEmpty,
          reason: '${b.key} 恒截获弹窗键：弹窗没开时文档也收不到它们',
        );
        expect(
          b.value.keys.toSet().intersection(b.value.popupKeys.toSet()),
          isEmpty,
          reason: '${b.key} 两张表重复',
        );
      });
    }
  });

  group('DictionaryPopupKeyBridgeSync', () {
    test('可见性翻转时推开关，documentReady 补推当前值，dispose 后不再推', () {
      final List<String> pushed = <String>[];
      final DictionaryPopupKeyBridgeSync sync = DictionaryPopupKeyBridgeSync(
        evaluate: (String source) async {
          pushed.add(source);
          return null;
        },
      );
      final DictionaryPopupGamepadHooks hooks = DictionaryPopupGamepadHooks(
        hasVisiblePopup: () => true,
        entryMove: (bool _) async {},
        mineFirstEntry: () async {},
        playFirstAudio: () async {},
        scrollBy: (double _) async {},
      );
      DictionaryPopupGamepadRegistry.push(hooks);
      sync.documentReady();
      DictionaryPopupGamepadRegistry.pop(hooks);
      expect(pushed, <String>[
        webViewDictionaryPopupVisibleScript(true),
        webViewDictionaryPopupVisibleScript(true),
        webViewDictionaryPopupVisibleScript(false),
      ]);
      sync.dispose();
      DictionaryPopupGamepadRegistry.push(hooks);
      sync.documentReady();
      expect(pushed, hasLength(3));
    });

    test('求值失败（WebView 正在销毁）不外抛', () {
      final DictionaryPopupKeyBridgeSync sync = DictionaryPopupKeyBridgeSync(
        evaluate: (String _) => throw StateError('disposed'),
      );
      addTearDown(sync.dispose);
      expect(sync.documentReady, returnsNormally);
    });
  });

  group('源码守卫', () {
    // 查词弹窗**自己的**回传桥：它装在弹窗 WebView 里，弹窗在屏上它才有文档，弹窗动作
    // 的键恒截获是对的。
    const Set<String> popupOwnBridge = <String>{
      'lib/src/pages/implementations/dictionary_popup_input_bridge.dart',
    };
    const String bridgeLib = 'lib/src/focus/webview_key_bridge.dart';

    /// lib 下每个库（主文件 + part）的合并源码（已掩码注释与字符串）。
    Map<String, String> libraries() {
      final Map<String, String> files = <String, String>{
        for (final FileSystemEntity f in Directory(
          'lib',
        ).listSync(recursive: true))
          if (f is File && f.path.endsWith('.dart'))
            f.path.replaceAll(r'\', '/'): f.readAsStringSync(),
      };
      String libraryOf(String path) {
        final RegExpMatch? partOf = RegExp(
          r"part of '([^']+)';",
        ).firstMatch(files[path]!);
        if (partOf == null) return path;
        return Uri.parse(path).resolve(partOf.group(1)!).path;
      }

      final Map<String, StringBuffer> out = <String, StringBuffer>{};
      for (final MapEntry<String, String> e in files.entries) {
        (out[libraryOf(e.key)] ??= StringBuffer()).write(
          maskCommentsAndStrings(e.value),
        );
      }
      return <String, String>{
        for (final MapEntry<String, StringBuffer> e in out.entries)
          e.key: e.value.toString(),
      };
    }

    final Map<String, String> libs = libraries();
    final RegExp popupActionRef = RegExp(
      r'ShortcutScope\.dictionaryPopup|ShortcutAction\.popup(NextEntry|'
      r'PrevEntry|MineEntry|PlayAudio)|kMangaPopupInputActions',
    );

    test('建键桥又引用弹窗动作的库：弹窗键一律走 popupKeys', () {
      final List<String> offenders = <String>[];
      int checked = 0;
      for (final MapEntry<String, String> e in libs.entries) {
        if (e.key == bridgeLib || popupOwnBridge.contains(e.key)) continue;
        if (!e.value.contains('webViewKeyBridgeScript(')) continue;
        checked++;
        if (popupActionRef.hasMatch(e.value) &&
            !e.value.contains('popupKeys:')) {
          offenders.add(e.key);
        }
      }
      expect(checked, greaterThan(3), reason: '扫描没命中键桥，守卫失效');
      expect(offenders, isEmpty, reason: offenders.join('\n'));
    });

    test('给键桥传 popupKeys 的宿主都推开关（翻转 + 每个新文档）', () {
      // 生成键表的纯函数库只把 popupKeys 原样转给生成器（`popupKeys: popupKeys`），
      // 真正填表的是持有那个 WebView 的宿主库：开关必须由它推。
      final List<String> offenders = <String>[];
      final List<String> hosts = <String>[
        for (final MapEntry<String, String> e in libs.entries)
          if (e.key != bridgeLib &&
              RegExp(r'popupKeys:(?!\s*popupKeys\b)').hasMatch(e.value))
            e.key,
      ];
      // 网页视频、内置浏览器、阅读器（spread + 歌词）、漫画、复习卡面。
      expect(hosts.length, greaterThanOrEqualTo(5), reason: hosts.join('\n'));
      for (final String host in hosts) {
        final String src = libs[host]!;
        if (!src.contains('DictionaryPopupKeyBridgeSync(') ||
            !src.contains('.documentReady()')) {
          offenders.add(host);
        }
      }
      expect(offenders, isEmpty, reason: offenders.join('\n'));
    });
  });
}
