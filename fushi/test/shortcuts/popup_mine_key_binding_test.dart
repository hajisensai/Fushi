import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
// services.dart 自己也导出一个同名 ModifierKey（raw_keyboard），与本仓的
// shortcuts/input_binding.dart 那个撞名，故只取需要的符号。
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/popup_settings_injection.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/shortcuts/shortcut_defaults.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';

import '../helpers/source_guard.dart';

/// 制卡快捷键（用户请求：「点那个加号的动作」要能用键盘触发，app 内 / app 外 / 浏览器都要）。
///
/// 各表面复用同一套 popup.js 制卡入口（加号只有那一颗 `.mine-button`），
/// 按**键盘焦点归属**分三条互斥执行路径：
///   · app 内 → Dart 派发（阅读器沿用 readerCreateCardFromPopup；视频页本次补上）
///   · app 外裸 WebView2 → 只有点入后可聚焦的剪贴板面板能收键；瞬态覆盖窗
///     带 WS_EX_NOACTIVATE，保持无快捷键
///   · 浏览器扩展 → 没有注入通道，吃 popup.js 内置默认
///
/// 本文件锁两件事：绑定表序列化的**值**，以及三条路径「各归各」的**接线**。
void main() {
  FushiShortcutRegistry registryFor(TargetPlatform platform) =>
      FushiShortcutRegistry()..loadDefaults(platform);

  Map<String, dynamic> decode(String json) =>
      jsonDecode(json) as Map<String, dynamic>;

  group('popupKeyBindingsJson', () {
    test('默认下发 Ctrl+Enter 制卡；词条导航键盘默认为空（它走 Alt+滚轮）', () {
      final Map<String, dynamic> cfg = decode(
        popupKeyBindingsJson(
          registryFor(TargetPlatform.windows),
          TargetPlatform.windows,
        ),
      );
      expect(cfg['mine'], <Map<String, Object>>[
        <String, Object>{
          'key': 'enter',
          'mods': <String>['ctrl'],
        },
      ]);
      expect(cfg['next'], isEmpty);
      expect(cfg['prev'], isEmpty);
    });

    test('三个动作全在表里——通道是按 scope 开的，漏一个就造出死绑定', () {
      // ShortcutScope.channels 按 scope 开通道：弹窗 scope 开了键盘，设置页就会给它名下
      // **每个**动作渲染「添加键盘快捷键」入口。若注入表只认 mine，词条导航那两个入口就是
      // 「能配、按了没反应」——正是 shortcut_channel_wiring_guard_test 判定为「比压根没有
      // 这个选项更糟」的情形。
      final Map<String, dynamic> cfg = decode(
        popupKeyBindingsJson(
          registryFor(TargetPlatform.windows),
          TargetPlatform.windows,
        ),
      );
      expect(cfg.keys.toSet(), <String>{'mine', 'next', 'prev', 'audio'});
      expect(
        ShortcutAction.actionsForScope(ShortcutScope.dictionaryPopup).length,
        cfg.keys.length,
        reason: '弹窗 scope 新增动作时，注入表必须同步跟上',
      );
    });

    test('macOS 把 Ctrl 换成 Meta（跟随平台默认表）', () {
      final Map<String, dynamic> cfg = decode(
        popupKeyBindingsJson(
          registryFor(TargetPlatform.macOS),
          TargetPlatform.macOS,
        ),
      );
      expect((cfg['mine'] as List<dynamic>).single, <String, Object>{
        'key': 'enter',
        'mods': <String>['meta'],
      });
    });

    test('用户改键后下发的是改后的键', () {
      final FushiShortcutRegistry registry = registryFor(
        TargetPlatform.windows,
      );
      registry.updateBinding(
        ShortcutAction.popupMineEntry,
        const ShortcutBindingSet(
          keyboardBindings: <InputBinding>[
            InputBinding(
              key: LogicalKeyboardKey.keyM,
              modifiers: <ModifierKey>{ModifierKey.ctrl, ModifierKey.shift},
            ),
          ],
        ),
      );
      final Map<String, dynamic> cfg = decode(
        popupKeyBindingsJson(registry, TargetPlatform.windows),
      );
      // mods 排序后下发，JS 侧做集合全等比对。
      expect((cfg['mine'] as List<dynamic>).single, <String, Object>{
        'key': 'm',
        'mods': <String>['ctrl', 'shift'],
      });
    });

    test('用户清空绑定 → 下发空表（而不是回退默认，否则「清空」等于没清）', () {
      final FushiShortcutRegistry registry = registryFor(
        TargetPlatform.windows,
      );
      registry.updateBinding(
        ShortcutAction.popupMineEntry,
        const ShortcutBindingSet(),
      );
      final Map<String, dynamic> cfg = decode(
        popupKeyBindingsJson(registry, TargetPlatform.windows),
      );
      expect(cfg['mine'], isEmpty);
    });

    test('注册表未装载 → 回落平台默认（弹窗进程的精简初始化早于 loadShortcutRegistry）', () {
      // 裸 registry（isLoaded=false）若照读空绑定，Ctrl+Enter 会在弹窗进程里静默失效。
      final Map<String, dynamic> cfg = decode(
        popupKeyBindingsJson(FushiShortcutRegistry(), TargetPlatform.windows),
      );
      expect((cfg['mine'] as List<dynamic>).single, <String, Object>{
        'key': 'enter',
        'mods': <String>['ctrl'],
      });
    });
  });

  group('默认表', () {
    test('桌面默认 Ctrl+Enter，与阅读器既有的「从弹窗制卡」同键', () {
      final Map<ShortcutAction, ShortcutBindingSet> desktop =
          ShortcutDefaults.forPlatform(TargetPlatform.windows);
      const InputBinding ctrlEnter = InputBinding(
        key: LogicalKeyboardKey.enter,
        modifiers: <ModifierKey>{ModifierKey.ctrl},
      );
      expect(
        desktop[ShortcutAction.popupMineEntry]!.keyboardBindings,
        contains(ctrlEnter),
      );
      // 同键但不冲突：两者永不在同一界面上解析。键位一致是有意的——
      // 用户不该为「在阅读器里制卡」和「在 app 外查词窗里制卡」记两个键。
      expect(
        desktop[ShortcutAction.readerCreateCardFromPopup]!.keyboardBindings,
        contains(ctrlEnter),
      );
      expect(
        shortcutBindingsConflict(
          ShortcutAction.popupMineEntry,
          ShortcutAction.readerCreateCardFromPopup,
          ctrlEnter,
        ),
        isFalse,
      );
    });

    test('移动端不给制卡键（两个移动端弹窗宿主都没有 Dart 侧接线，给了也按不动）', () {
      final Map<ShortcutAction, ShortcutBindingSet> mobile =
          ShortcutDefaults.forPlatform(TargetPlatform.android);
      expect(mobile[ShortcutAction.popupMineEntry]!.keyboardBindings, isEmpty);
      // 词条导航的滚轮默认在移动端保留（平板/DeX 接鼠标可用），不受本次改动影响。
      expect(mobile[ShortcutAction.popupNextEntry]!.wheelBindings, isNotEmpty);
    });
  });

  group('接线守卫（源码扫描）', () {
    test('README 区分可聚焦面板与 NOACTIVATE 瞬态窗', () {
      // README 不再镜像进 app assets（sync-mirrors.mjs 排除项：*.test.js、
      // scripts/、README.md——文档不进 bundle），只对 tools 真源做内容断言。
      final String tools = File(
        '../tools/browser-extension/README.md',
      ).readAsStringSync();
      expect(tools, contains('只有在用户点入并获得键盘焦点后'));
      expect(tools, contains('WS_EX_NOACTIVATE'));
      expect(tools, contains('没有制卡快捷键'));
      expect(tools, contains('不注册全局热键'));
      expect(tools, isNot(contains('三端同源')), reason: '共享渲染代码不等于三个表面都能收到键盘事件');
      expect(
        tools,
        isNot(contains('app 内 / app 外全局查词窗共用同一个可改键动作')),
        reason: '瞬态 no-activate 查词窗没有快捷键，不能宣称 app 外全局共用',
      );
    });

    test('popup.js：读注入表、null 关掉自己，且只复用既有的加号点击入口', () {
      final String js = File('assets/popup/popup.js').readAsStringSync();
      expect(js, contains('window.__fushiPopupKeyBindings'));
      expect(js, contains("document.addEventListener('keydown'"));
      // null = 本宿主由 Dart 派发 → JS 必须整个不参与，否则 WebView 键盘桥一旦把同一次
      // 按键既给 JS 又冒泡回 Flutter，就会制出两张卡。
      expect(js, contains('if (raw === null) return null;'));
      // IME 组词期间的 Enter 属于输入法（确认候选词）。在一个日语学习工具里抢掉它是回归。
      expect(js, contains('e.isComposing'));
      // 必须复用 fushiPopupMineFirstEntry 去点那颗按钮：三态/单飞门/查重全在按钮 onclick
      // 里，另起一条 mine 桥既绕过它们，也会撞上「mineEntry 桥有且只有一处」的既有守卫。
      expect(js, contains('fushiPopupMineFirstEntry()'));
      expect(
        "callHandler('mineEntry'".allMatches(js).length,
        1,
        reason: '键盘制卡不得新增第二条 mineEntry 桥调用',
      );
    });

    test('注入端：只有 app 外表面下发真绑定，app 内显式收 null', () {
      // 扫剥注释后的源码：讲「为什么 app 内要收 null」的注释里就写着 globalLookup /
      // __fushiPopupKeyBindings，连注释一起扫等于让文档给自己背书。
      //
      // 剥离交给共享原语（等长空白，不再改变长度/行数）。这里用
      // `maskCommentsAndScriptLines` 而不是 `maskComments`：本文件把大段 JS 放在
      // 三引号串里（`maskComments` 按设计保留串内容，串里的 JS 注释会原样留下），
      // 前者额外把整行 `//` 也掩掉，正好是旧行式剥离与 Dart 词法掩码的并集——
      // 既补上了块注释 / 行尾注释两个洞，又不放松串内 JS 注释。
      final String dart = maskCommentsAndScriptLines(
        File(
          'lib/src/pages/implementations/popup_settings_injection.dart',
        ).readAsStringSync(),
      );
      final String norm = dart.replaceAll(RegExp(r'\s+'), ' ');
      // 判据必须钉住**分流结构本身**，不能只查这几个符号各自出现过：`globalLookup` 在本
      // 文件里到处都是（类字段、主题类名、图标字体），把三元拆掉改成无条件下发照样能让
      // 「符号存在」型断言全绿——而那正是最危险的回归：app 内宿主一旦也拿到真绑定，同一
      // 次按键会被 JS 和 Flutter 各处理一遍，直接制出两张卡。变异实测证实过这条假绿。
      expect(
        norm,
        matches(
          RegExp(
            r"options\.globalLookup \? popupKeyBindingsJson\([^;]*?: 'null';",
          ),
        ),
        reason:
            'app 外才下发真绑定、app 内必须显式收 null——'
            '两边都开就会双触发制出两张卡',
      );
      expect(
        norm,
        contains(r'window.__fushiPopupKeyBindings = $popupKeyBindings;'),
      );
    });

    test('视频页：制卡键的判决必须早于「浮层可见先关浮层」', () {
      // 这是本次接线最容易做错、且做错了完全没功能的一处：视频键盘通道有一条
      // 「浮层可见 → 任一已绑视频键先关浮层并吞掉按键」（BUG-924），其前提是
      // 「视频 scope 没有任何作用于浮层本身的快捷键」。而制卡恰恰只在浮层可见时才有
      // 意义——判决顺序一旦反过来，按下去只会把浮层关掉，永远制不了卡。
      //
      // 方案 D 之后这条顺序住在 press-time 判决函数里（旧实现靠「合并在守卫产物之后」
      // 达到同样效果）。判据必须**剥注释**：上面这段说明里就同时出现了两个 needle，
      // 裸 indexOf 会先命中注释、把顺序断言变成永远自洽的空转。
      final String code = maskComments(
        File(
          'lib/src/media/video/video_player_shortcuts.dart',
        ).readAsStringSync(),
      );
      final int fnAt = code.indexOf(
        'VideoKeyboardResolution resolveVideoKeyboardShortcut(',
      );
      expect(
        fnAt,
        greaterThanOrEqualTo(0),
        reason: 'press-time 判决函数必须存在（视频键盘通道的唯一真相源）',
      );
      // 搜索范围必须**框死在这个函数体内**：同文件后面的 `_resolveVideoKeyboardAction`
      // 也提到 popupMineEntry，不框范围的话「把本函数里的制卡分支整段删掉」仍会命中
      // 那一处、顺序断言靠位置侥幸自洽。变异实测过。
      //
      // 收口判据只能是「整行就是一个 `}`」：`indexOf('\n}')` 会先命中具名参数列表
      // 收尾的 `\n})` （本函数签名恰好是那个形状），切出来的「函数体」只剩签名——
      // 那样变异前后都红，红了什么也证明不了。这条坑同样是变异实测抓出来的。
      final RegExpMatch? closer = RegExp(
        r'^\}$',
        multiLine: true,
      ).firstMatch(code.substring(fnAt));
      expect(closer, isNotNull, reason: '判决函数体应以顶格 } 收口');
      final String body = code.substring(fnAt, fnAt + closer!.start);
      expect(
        body,
        contains('hasEditableFocus'),
        reason: '切出来的必须是真的函数体（含它的具名参数消费），不是只剩签名',
      );
      final int mineAt = body.indexOf('ShortcutAction.popupMineEntry');
      final int dismissAt = body.indexOf(
        'if (hasVisiblePopup) return VideoKeyboardResolution.dismissPopup;',
      );
      expect(mineAt, greaterThanOrEqualTo(0), reason: '判决函数里缺制卡分支');
      expect(dismissAt, greaterThanOrEqualTo(0), reason: '判决函数里缺「浮层可见先关浮层」分支');
      expect(
        mineAt,
        lessThan(dismissAt),
        reason: '制卡分支必须先于「先关浮层」返回，否则按下去只会关掉浮层',
      );

      final String page = File(
        'lib/src/pages/implementations/video_fushi_page.dart',
      ).readAsStringSync();
      expect(
        page,
        contains('_mineFromTopPopup()'),
        reason: '页面必须把制卡判决接到真正的执行体上',
      );
      expect(page, contains('mineFirstVisibleEntry()'));
    });
  });

  // 「＋」按钮的快捷键提示：跟随宿主真正派发的动作与用户当前绑定；没有派发 / 绑定
  // 被清空就不提示（不提示一个按了没反应的键）。
  group('popupMineShortcutHint', () {
    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      LocaleSettings.setLocale(AppLocale.en);
    });

    test('宿主没有键盘制卡派发 → 空串', () {
      expect(
        popupMineShortcutHint(
          registryFor(TargetPlatform.windows),
          TargetPlatform.windows,
          null,
        ),
        isEmpty,
      );
    });

    test('Windows 默认：Create card (Ctrl+Enter)', () {
      for (final ShortcutAction action in const <ShortcutAction>[
        ShortcutAction.popupMineEntry,
        ShortcutAction.readerCreateCardFromPopup,
      ]) {
        expect(
          popupMineShortcutHint(
            registryFor(TargetPlatform.windows),
            TargetPlatform.windows,
            action,
          ),
          'Create card (Ctrl+Enter)',
        );
      }
    });

    test('macOS 用键帽符号直接相连', () {
      expect(
        popupMineShortcutHint(
          registryFor(TargetPlatform.macOS),
          TargetPlatform.macOS,
          ShortcutAction.popupMineEntry,
        ),
        'Create card (⌘Enter)',
      );
    });

    test('提示跟随用户改的键；只改阅读器那条时只影响阅读器', () {
      final FushiShortcutRegistry registry = registryFor(
        TargetPlatform.windows,
      );
      registry.updateBinding(
        ShortcutAction.readerCreateCardFromPopup,
        const ShortcutBindingSet(
          keyboardBindings: <InputBinding>[
            InputBinding(
              key: LogicalKeyboardKey.keyE,
              modifiers: <ModifierKey>{ModifierKey.alt},
            ),
          ],
        ),
      );
      expect(
        popupMineShortcutHint(
          registry,
          TargetPlatform.windows,
          ShortcutAction.readerCreateCardFromPopup,
        ),
        'Create card (Alt+E)',
      );
      expect(
        popupMineShortcutHint(
          registry,
          TargetPlatform.windows,
          ShortcutAction.popupMineEntry,
        ),
        'Create card (Ctrl+Enter)',
      );
    });

    test('键盘绑定被清空 → 空串', () {
      final FushiShortcutRegistry registry = registryFor(
        TargetPlatform.windows,
      );
      registry.updateBinding(
        ShortcutAction.popupMineEntry,
        const ShortcutBindingSet(),
      );
      expect(
        popupMineShortcutHint(
          registry,
          TargetPlatform.windows,
          ShortcutAction.popupMineEntry,
        ),
        isEmpty,
      );
    });
  });
}
