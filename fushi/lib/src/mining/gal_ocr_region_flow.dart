/// OCR 游戏模式「框台词区域」的完整流程（截一帧 → 定初值 → 框选对话框 → 记全局上次的框），
/// 台词工作台（起会话 / 调整识别区域）与游戏画面上 OCR 浮条的「调整识别区域」共用这一份，
/// 不各写一套初值规则。与设计系统无关：对话框本身在 [showGalOcrRegionPicker] 里分两套。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/gal_ocr_line_source.dart';
import 'package:fushi/src/mining/gal_ocr_region_picker.dart';
import 'package:fushi/src/mining/window_capture_channel.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 截 [window] 一帧，在上面框台词区域。初始值 = 本局的设置 / 这个游戏上次的设置
/// （按游戏记，BUG-5141 ②）/ 全局上次的框（没开过 OCR 的新游戏多半也是画面下方的
/// 同类台词框）/ 默认的画面下方。确认后把框记进全局「上次的框」；按游戏的记忆由会话
/// 控制器在开始 / 改框时写。截不到窗口时提示并返回 null。
Future<GalOcrRegionChoice?> pickGalOcrRegion(
  BuildContext context, {
  required ExternalWindowInfo window,
  required GalHookSessionController session,
  required PreferencesRepository prefs,
}) async {
  final WindowCaptureResult shot = await WindowCaptureChannel.captureWindow(
    window.hwnd,
  );
  final Uint8List? png = shot.pngBytes;
  if (png == null || png.isEmpty) {
    FushiToast.show(
      msg: t.game_ocr_frame_failed,
      severity: ToastSeverity.error,
    );
    return null;
  }
  if (!context.mounted) return null;
  final GalOcrRememberedSettings remembered = session.rememberedOcrSettingsFor(
    window,
  );
  final GalOcrRegion initial =
      remembered.region ??
      GalOcrRegion.fromJsonString(prefs.galOcrRegionJson) ??
      GalOcrRegion.defaultDialogue;
  final GalOcrRegionChoice? choice = await showGalOcrRegionPicker(
    context,
    framePng: png,
    initial: initial,
    initialBinarize: remembered.binarize,
  );
  if (choice != null) {
    unawaited(prefs.setGalOcrRegionJson(jsonEncode(choice.region.toJson())));
  }
  return choice;
}

/// 会话中「调整识别区域」：对正在跑 OCR 的窗口重新框，确认后换区域与二值化开关。不是
/// OCR 模式（或会话已结束）时无动作。
Future<void> adjustGalOcrRegion(
  BuildContext context, {
  required GalHookSessionController session,
  required PreferencesRepository prefs,
}) async {
  final GalHookSessionState state = session.state;
  final ExternalWindowInfo? window = state.boundWindow;
  if (!state.isActive || !state.isOcrMode || window == null) return;
  final GalOcrRegionChoice? choice = await pickGalOcrRegion(
    context,
    window: window,
    session: session,
    prefs: prefs,
  );
  if (choice == null) return;
  // 框选期间会话可能已停 / 换了窗口：只改仍在对同一窗口跑的 OCR 会话。
  final GalHookSessionState now = session.state;
  if (!now.isActive || !now.isOcrMode || now.boundWindow?.hwnd != window.hwnd) {
    return;
  }
  session.setOcrRegion(choice.region);
  session.setOcrBinarize(choice.binarize);
}
