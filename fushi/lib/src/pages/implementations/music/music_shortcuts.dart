/// 音乐模块的键盘 / 鼠标派发（[ShortcutScope.music] / [ShortcutScope.musicPlayer]）：曲库页
/// 与歌词页共用一份执行体，两处按键行为一致（用户 2026-11-02「不要做成不同模块交互方式都
/// 不一样」）。唯一的页面差异是播放页多解析一组 [ShortcutScope.musicPlayer]（默认裸 ←/→
/// ±5 秒，拍板台 vo1KPp0_Rh）：曲库页的裸方向键要留给网格焦点移动。
library;

import 'dart:async';

import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter/widgets.dart' show KeyEventResult;

import 'package:fushi/src/media/audiobook/pointer_seek.dart'
    show isSeekToClickedSentenceButton;
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show focusedEditableText;
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/shortcuts/surface_shortcut_dispatch.dart'
    show resolveSurfaceShortcutAction, runDictionaryPopupShortcut;

/// 把按键按 [ShortcutScope.music] 解析成的动作交给引擎。返回是否消费。纯逻辑（不依赖
/// 页面状态），单测直接喂动作。
bool dispatchMusicShortcut(ShortcutAction? action, MusicPlayerEngine engine) {
  switch (action) {
    case ShortcutAction.musicTogglePlayPause:
      if (!engine.isActive) return false;
      unawaited(engine.togglePlayPause());
      return true;
    case ShortcutAction.musicNextTrack:
      if (!engine.isActive) return false;
      unawaited(engine.skipNext());
      return true;
    case ShortcutAction.musicPreviousTrack:
      if (!engine.isActive) return false;
      unawaited(engine.skipPrevious());
      return true;
    case ShortcutAction.musicSeekForward:
    case ShortcutAction.musicPlayerSeekForward:
      if (!engine.isActive) return false;
      unawaited(engine.seekRelative(const Duration(seconds: 5)));
      return true;
    case ShortcutAction.musicSeekBackward:
    case ShortcutAction.musicPlayerSeekBackward:
      if (!engine.isActive) return false;
      unawaited(engine.seekRelative(const Duration(seconds: -5)));
      return true;
    default:
      return false;
  }
}

/// 在音乐界面 [surface]（[ShortcutSurface.musicLibrary] 曲库页：裸方向键是网格焦点
/// 移动，只解析 music；[ShortcutSurface.musicPlayer] 全屏播放页 / 歌词页：先解析播放页
/// 独有的 musicPlayer（裸 ←/→ ±5 秒），未命中再解析 music）上解析一个按键。
ShortcutAction? resolveMusicShortcut(
  FushiShortcutRegistry registry,
  ShortcutSurface surface,
  LogicalKeyboardKey key, {
  required Set<ModifierKey> modifiers,
}) => resolveSurfaceShortcutAction(
  registry,
  surface,
  KeyboardShortcutInput(key, modifiers: modifiers),
);

/// 把一个键事件按音乐界面 [surface] 的分派计划解析成动作。
///
/// 音乐两组 scope 只开键盘通道（[ShortcutScope.channels]）：控制器来的键（Android
/// 手柄 / 遥控器的方向键以 arrow 键事件到达，[GamepadButton.fromKeyEvent] 认得出来）
/// 不是键盘输入，一律不解析，交回焦点导航 / 全局手柄派发。否则播放页的裸 ←/→ 绑定会
/// 把手柄十字键的左右移焦夺成 ±5 秒。
ShortcutAction? resolveMusicKeyEvent(
  KeyEvent event, {
  required FushiShortcutRegistry registry,
  required ShortcutSurface surface,
  required Set<ModifierKey> modifiers,
}) {
  if (GamepadButton.fromKeyEvent(event) != null) return null;
  return resolveMusicShortcut(
    registry,
    surface,
    event.logicalKey,
    modifiers: modifiers,
  );
}

/// 音乐页键事件节点的 `onKeyEvent` 本体：按 [surface] 的 scope 组解析后派发。
///
/// 文本框持焦时一律让路：空格 / 字母键是在打字，不是播放控制（[editableFocused] 缺省
/// 读当前主焦点，测试可注入）。
KeyEventResult handleMusicShortcutKey(
  KeyEvent event, {
  required FushiShortcutRegistry registry,
  required MusicPlayerEngine engine,
  required ShortcutSurface surface,
  bool Function()? editableFocused,
}) {
  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
    return KeyEventResult.ignored;
  }
  if ((editableFocused ?? () => focusedEditableText() != null)()) {
    return KeyEventResult.ignored;
  }
  final Set<ModifierKey> modifiers = <ModifierKey>{
    if (HardwareKeyboard.instance.isControlPressed) ModifierKey.ctrl,
    if (HardwareKeyboard.instance.isShiftPressed) ModifierKey.shift,
    if (HardwareKeyboard.instance.isAltPressed) ModifierKey.alt,
    if (HardwareKeyboard.instance.isMetaPressed) ModifierKey.meta,
  };
  final ShortcutAction? action = resolveMusicKeyEvent(
    event,
    registry: registry,
    surface: surface,
    modifiers: modifiers,
  );
  // 查词弹窗（歌词页查词）可见时覆盖层排在音乐层之后参与解析：命中的弹窗动作在弹窗
  // 上执行，长按的重复沿吃掉不连发（BUG-5872）。
  if (action != null && action.scope == ShortcutScope.dictionaryPopup) {
    return event is KeyRepeatEvent || runDictionaryPopupShortcut(action)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }
  return dispatchMusicShortcut(action, engine)
      ? KeyEventResult.handled
      : KeyEventResult.ignored;
}

/// 歌词行上的鼠标键是不是「跳到点中的这一句」：与有声书歌词模式 / 阅读器**同一个**
/// 绑定项（设置里只有一处可改，默认中键）。[buttons] 是 Flutter 指针的按钮位掩码。
bool isMusicLyricsSeekPointer(FushiShortcutRegistry registry, int buttons) {
  final int? button = domMouseButtonFromPointerButtons(buttons);
  return button != null && isSeekToClickedSentenceButton(registry, button);
}
