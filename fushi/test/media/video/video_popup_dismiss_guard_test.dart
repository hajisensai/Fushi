import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/media/video/video_player_shortcuts.dart';
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/shortcuts/input_binding.dart'
    show InputBinding, ModifierKey, ShortcutBindingSet;
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';

/// BUG-924 守卫测试：词典浮层可见时，任一视频快捷键先关顶层浮层并**不**跑原动作；浮层
/// 不可见时原动作照跑。这是「视频里关不掉词典 / 浮层开着按 d 竟然快进」的根因守卫
/// （对齐阅读器：浮层可见时导航键先关浮层）。
///
/// 方案 D 之后这条语义住在 press-time 判决 [resolveVideoKeyboardShortcut] 里，不再是
/// 套在 activator 表外面的一层包装，所以本测试直接喂真 [KeyEvent] + 真注册表默认绑定：
/// 判据与页面 / media_kit 解绑，但键位来自真相源，改默认键会被这里发现。
void main() {
  // 查词弹窗覆盖层按弹窗登记处的可见性参与解析（BUG-5968），每条用例结束都清掉。
  tearDown(DictionaryPopupGamepadRegistry.debugClear);

  /// 登记一个可见弹窗（钩子空实现：本文件只测判决）。
  void pushVisiblePopup() => DictionaryPopupGamepadRegistry.push(
    DictionaryPopupGamepadHooks(
      hasVisiblePopup: () => true,
      entryMove: (bool forward) async {},
      mineFirstEntry: () async {},
      playFirstAudio: () async {},
      scrollBy: (double dy) async {},
    ),
  );

  FushiShortcutRegistry defaults() =>
      FushiShortcutRegistry()..loadDefaults(TargetPlatform.windows);

  KeyDownEvent down(LogicalKeyboardKey key, PhysicalKeyboardKey physical) =>
      KeyDownEvent(
        logicalKey: key,
        physicalKey: physical,
        timeStamp: Duration.zero,
      );

  VideoKeyboardResolution resolve(
    FushiShortcutRegistry registry,
    KeyEvent event, {
    required bool hasVisiblePopup,
    Set<ModifierKey> modifiers = const <ModifierKey>{},
  }) {
    return resolveVideoKeyboardShortcut(
      registry,
      event,
      modifiers: modifiers,
      hasEditableFocus: false,
      hasVisiblePopup: hasVisiblePopup,
      // 画面持焦：让 videoEnterCaret 那条 contextual 判据不干扰本组的浮层语义。
      videoSurfaceHoldsFocus: true,
      videoNavigablePanelOpen: false,
    );
  }

  final KeyDownEvent seekForward = down(
    LogicalKeyboardKey.keyD,
    PhysicalKeyboardKey.keyD,
  );
  final KeyDownEvent escape = down(
    LogicalKeyboardKey.escape,
    PhysicalKeyboardKey.escape,
  );
  final KeyDownEvent space = down(
    LogicalKeyboardKey.space,
    PhysicalKeyboardKey.space,
  );
  final KeyDownEvent seekBack = down(
    LogicalKeyboardKey.keyA,
    PhysicalKeyboardKey.keyA,
  );
  final KeyDownEvent arrowLeft = down(
    LogicalKeyboardKey.arrowLeft,
    PhysicalKeyboardKey.arrowLeft,
  );

  test('前置条件：这三个键在默认绑定里确实各自映射到一个视频动作', () {
    final FushiShortcutRegistry registry = defaults();
    expect(
      <VideoKeyboardResolution>[
        resolve(registry, seekForward, hasVisiblePopup: false),
        resolve(registry, escape, hasVisiblePopup: false),
        resolve(registry, space, hasVisiblePopup: false),
      ],
      <VideoKeyboardResolution>[
        const VideoKeyboardResolution(
          VideoKeyboardDispatch.run,
          ShortcutAction.videoSeekForward,
        ),
        // Esc 属 universal scope，主通道靠 video → universal 两段式兜底拿到它，
        // 与手柄通道 resolve 的兜底逐字对应。
        const VideoKeyboardResolution(
          VideoKeyboardDispatch.run,
          ShortcutAction.globalBack,
        ),
        const VideoKeyboardResolution(
          VideoKeyboardDispatch.run,
          ShortcutAction.videoTogglePlayPause,
        ),
      ],
      reason: '默认键位变了本组就测不到东西了，先把前提钉死',
    );
  });

  test('浮层可见：任一键判成关浮层、消费掉、不跑原动作', () {
    final FushiShortcutRegistry registry = defaults();
    for (final KeyDownEvent event in <KeyDownEvent>[
      seekForward,
      escape,
      space,
    ]) {
      expect(
        resolve(registry, event, hasVisiblePopup: true),
        VideoKeyboardResolution.dismissPopup,
        reason:
            '浮层可见时 ${event.logicalKey.keyLabel} 必须先关一层浮层，'
            '不得穿透去控制后面的视频',
      );
    }
  });

  test('未绑定的键即使浮层可见也不消费（不误吞导航）', () {
    final FushiShortcutRegistry registry = defaults();
    // Tab 不是任何视频/universal 动作的绑定键：浮层可见也必须放行给焦点遍历。
    expect(
      resolve(
        registry,
        down(LogicalKeyboardKey.tab, PhysicalKeyboardKey.tab),
        hasVisiblePopup: true,
      ),
      VideoKeyboardResolution.ignored,
      reason: '「先关浮层」只作用于已绑定的视频键，未绑定的键不该被吞',
    );
  });

  test('制卡键必须绕开「先关浮层」——否则按下去只会把浮层关掉，永远制不了卡', () {
    pushVisiblePopup();
    final FushiShortcutRegistry registry = defaults();
    final KeyDownEvent ctrlEnter = down(
      LogicalKeyboardKey.enter,
      PhysicalKeyboardKey.enter,
    );
    expect(
      resolve(
        registry,
        ctrlEnter,
        hasVisiblePopup: true,
        modifiers: const <ModifierKey>{ModifierKey.ctrl},
      ),
      const VideoKeyboardResolution(
        VideoKeyboardDispatch.popup,
        ShortcutAction.popupMineEntry,
      ),
      reason: '制卡恰恰只在浮层可见时才有意义：弹窗动作走 popup 判决，不被「先关浮层」吃掉',
    );
  });

  test('弹窗的动作都绕开「先关浮层」，且与视频键同键时弹窗赢（BUG-5968）', () {
    pushVisiblePopup();
    // 用户把弹窗动作分别绑到视频页已占用的键上（D = 快进、空格 = 播放暂停、
    // Esc = 返回上一级、Ctrl+Enter 出厂制卡）：弹窗可见时视频页覆盖层排在页面层之前，
    // 命中的必须是弹窗动作本身，而不是被 BUG-924 的守卫判成关浮层。
    final Map<ShortcutAction, KeyDownEvent> keyFor =
        <ShortcutAction, KeyDownEvent>{
          ShortcutAction.popupNextEntry: seekForward,
          ShortcutAction.popupPrevEntry: space,
          ShortcutAction.popupPlayAudio: escape,
          // 目录 / 内容内搜索：同样要绕开「先关浮层」，不然 Ctrl+F 之类的键被吃成关浮层。
          ShortcutAction.popupToggleToc: seekBack,
          ShortcutAction.popupOpenFind: arrowLeft,
          ShortcutAction.popupPrevDictionary: down(
            LogicalKeyboardKey.arrowRight,
            PhysicalKeyboardKey.arrowRight,
          ),
          ShortcutAction.popupNextDictionary: down(
            LogicalKeyboardKey.keyS,
            PhysicalKeyboardKey.keyS,
          ),
          ShortcutAction.popupScrollTop: down(
            LogicalKeyboardKey.arrowUp,
            PhysicalKeyboardKey.arrowUp,
          ),
          ShortcutAction.popupScrollBottom: down(
            LogicalKeyboardKey.arrowDown,
            PhysicalKeyboardKey.arrowDown,
          ),
        };
    final FushiShortcutRegistry registry = defaults();
    for (final MapEntry<ShortcutAction, KeyDownEvent> e in keyFor.entries) {
      registry.updateBinding(
        e.key,
        ShortcutBindingSet(
          keyboardBindings: <InputBinding>[
            InputBinding(key: e.value.logicalKey),
          ],
        ),
      );
    }
    for (final MapEntry<ShortcutAction, KeyDownEvent> e in keyFor.entries) {
      expect(
        resolve(registry, e.value, hasVisiblePopup: true),
        VideoKeyboardResolution(VideoKeyboardDispatch.popup, e.key),
        reason: '${e.value.logicalKey.keyLabel} 绑给了 ${e.key}，弹窗可见时必须执行它',
      );
    }
    expect(
      ShortcutAction.actionsForScope(ShortcutScope.dictionaryPopup).toSet(),
      <ShortcutAction>{...keyFor.keys, ShortcutAction.popupMineEntry},
      reason: '弹窗 scope 多了动作时本用例要一起覆盖它',
    );
    // 弹窗关掉后同一个键回到视频动作：覆盖层只在弹窗可见时参与。
    DictionaryPopupGamepadRegistry.debugClear();
    expect(
      resolve(registry, seekForward, hasVisiblePopup: false),
      const VideoKeyboardResolution(
        VideoKeyboardDispatch.run,
        ShortcutAction.videoSeekForward,
      ),
      reason: '弹窗不可见时 D 照旧快进，不能被弹窗绑定永久抢走',
    );
  });

  test('浮层可见性每次按键实时求值：同一事件两种页面态判决不同', () {
    final FushiShortcutRegistry registry = defaults();
    expect(
      resolve(registry, seekForward, hasVisiblePopup: true),
      VideoKeyboardResolution.dismissPopup,
    );
    expect(
      resolve(registry, seekForward, hasVisiblePopup: false),
      const VideoKeyboardResolution(
        VideoKeyboardDispatch.run,
        ShortcutAction.videoSeekForward,
      ),
      reason: '浮层关掉后同一个键恢复原动作（press-time 解析天然不缓存页面态）',
    );
  });
}
