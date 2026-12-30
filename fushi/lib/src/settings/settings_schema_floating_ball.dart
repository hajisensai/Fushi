/// 「悬浮球」一级分类：悬浮球唯一的设置入口（`docs/specs/2026-09-28-floating-ball.md`）。
///
/// 两个独立开关——应用内（默认开）/ 应用外（Android / Windows / macOS，默认关）——、
/// 关闭后自动恢复的三态（[FloatingBallAutoRestore]），加每个场景一组按钮勾选：阅读器 / 漫画 / 视频按当前页面的语料分，「其它页面」是
/// 没有登记场景的页面，「应用外」是原生系统球。各场景的按钮目录见 [FloatingBallScope]。
library;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/floating_ball/floating_ball_channel.dart';
import 'package:fushi/src/floating_ball/floating_ball_config.dart';
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_capture.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ocr/screen_ocr_engine.dart';
import 'package:fushi/src/reader/reader_control_layout.dart';
import 'package:fushi/src/reader/reader_control_layout_editor.dart';
import 'package:fushi/src/reader/reader_floating_ball.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/platform/host_platform.dart';

SettingsDestination buildFloatingBallDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.floatingBall,
    title: t.settings_destination_floating_ball,
    summary: t.floating_ball_summary,
    icon: FushiIcons.floatingBall,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'floating_ball.section.display',
        title: t.settings_floating_ball_section_display,
        items: <SettingsItem>[
          SettingsSwitchItem(
            id: 'floating_ball.in_app',
            title: t.floating_ball_in_app,
            subtitle: t.floating_ball_in_app_hint,
            icon: FushiIcons.floatingBall,
            value: (SettingsContext c) => _prefs(c).floatingBallInApp,
            onChanged: (SettingsContext c, bool value) async {
              await _prefs(c).setFloatingBallInApp(value);
              c.refresh();
            },
            defaultValue: true,
          ),
          SettingsSwitchItem(
            id: 'floating_ball.system',
            title: t.floating_ball_system,
            // 只有 Android 要「显示在其他应用上层」权限。
            subtitle: hostPlatform.isAndroid
                ? t.floating_ball_system_hint
                : t.floating_ball_system_hint_desktop,
            icon: FushiIcons.openInNew,
            // iOS 不允许应用外悬浮，Linux 没有实现。
            visible: (SettingsContext c) => _systemBallSupported,
            value: (SettingsContext c) => _prefs(c).floatingBallSystem,
            onChanged: (SettingsContext c, bool value) async {
              await _prefs(c).setFloatingBallSystem(value);
              c.refresh();
              // 要「显示在其他应用上层」权限：没有就说明原因并跳授权页，回到前台时
              // 悬浮球宿主会再试一次起服务。
              if (value &&
                  hostPlatform.isAndroid &&
                  !await FloatingBallChannel.canDrawOverlays()) {
                final BuildContext ctx = c.context;
                if (ctx.mounted) {
                  ScaffoldMessenger.of(ctx).showSnackBar(
                    FushiSnackBar(
                      content: Text(t.floating_ball_overlay_permission_needed),
                    ),
                  );
                }
                await FloatingBallChannel.requestOverlayPermission();
              }
            },
            defaultValue: false,
          ),
          SettingsSegmentedItem<FloatingBallTapAction>(
            id: 'floating_ball.tap_action',
            title: t.floating_ball_tap_action,
            subtitle: t.floating_ball_tap_action_hint,
            icon: FushiIcons.touch,
            // 只有 Android 原生系统球实现了「点球直接执行、长按展开」。
            visible: (SettingsContext c) =>
                hostPlatform.isAndroid && _prefs(c).floatingBallSystem,
            options: <SettingsSegmentOption<FloatingBallTapAction>>[
              SettingsSegmentOption<FloatingBallTapAction>(
                value: FloatingBallTapAction.expand,
                label: t.floating_ball_tap_action_expand,
              ),
              SettingsSegmentOption<FloatingBallTapAction>(
                value: FloatingBallTapAction.clipboard,
                label: t.floating_ball_action_clipboard,
              ),
              SettingsSegmentOption<FloatingBallTapAction>(
                value: FloatingBallTapAction.screenOcr,
                label: t.floating_ball_action_screen_ocr,
              ),
              SettingsSegmentOption<FloatingBallTapAction>(
                value: FloatingBallTapAction.ai,
                label: t.floating_ball_action_ai,
              ),
            ],
            selected: (SettingsContext c) => _prefs(c).floatingBallTapAction,
            onChanged: (SettingsContext c, FloatingBallTapAction value) async {
              await _prefs(c).setFloatingBallTapAction(value);
              c.refresh();
            },
            defaultValue: FloatingBallTapAction.fallback,
          ),
          SettingsSwitchItem(
            id: 'floating_ball.show_labels',
            title: t.floating_ball_show_labels,
            subtitle: t.floating_ball_show_labels_hint,
            icon: FushiIcons.textFields,
            value: (SettingsContext c) => _prefs(c).floatingBallShowLabels,
            onChanged: (SettingsContext c, bool value) async {
              await _prefs(c).setFloatingBallShowLabels(value);
              c.refresh();
            },
            defaultValue: true,
          ),
          SettingsSliderItem(
            id: 'floating_ball.size',
            title: t.floating_ball_size,
            subtitle: t.floating_ball_size_hint,
            icon: FushiIcons.fontSize,
            visible: (SettingsContext c) => _prefs(c).floatingBallInApp,
            min: kReaderFloatingBallMinSize,
            max: kReaderFloatingBallMaxSize,
            divisions: 10,
            label: (double v) => '${v.round()} dp',
            titleReadout: true,
            defaultValue: kReaderFloatingBallSize,
            value: (SettingsContext c) => _prefs(c).floatingBallSize,
            onChanged: (SettingsContext c, double value) async {
              await _prefs(c).setFloatingBallSize(value);
            },
          ),
          SettingsSliderItem(
            id: 'floating_ball.idle_opacity',
            title: t.floating_ball_idle_opacity,
            subtitle: t.floating_ball_idle_opacity_hint,
            icon: FushiIcons.opacity,
            visible: (SettingsContext c) => _prefs(c).floatingBallInApp,
            min: kReaderFloatingBallMinIdleOpacity,
            max: kReaderFloatingBallMaxIdleOpacity,
            divisions: 16,
            label: (double v) => '${(v * 100).round()}%',
            titleReadout: true,
            defaultValue: kReaderFloatingBallIdleOpacity,
            value: (SettingsContext c) => _prefs(c).floatingBallIdleOpacity,
            onChanged: (SettingsContext c, double value) async {
              await _prefs(c).setFloatingBallIdleOpacity(value);
            },
          ),
          SettingsSegmentedItem<FloatingBallAutoRestore>(
            id: 'floating_ball.auto_restore',
            title: t.floating_ball_auto_restore,
            subtitle: t.floating_ball_auto_restore_hint,
            icon: Icons.restore,
            visible: (SettingsContext c) =>
                _prefs(c).floatingBallInApp ||
                (_systemBallSupported && _prefs(c).floatingBallSystem),
            options: <SettingsSegmentOption<FloatingBallAutoRestore>>[
              // 没有应用外球的平台（iOS / Linux）只剩「恢复 / 不恢复」两档。
              if (_systemBallSupported)
                SettingsSegmentOption<FloatingBallAutoRestore>(
                  value: FloatingBallAutoRestore.both,
                  label: t.floating_ball_auto_restore_both,
                ),
              SettingsSegmentOption<FloatingBallAutoRestore>(
                value: FloatingBallAutoRestore.inApp,
                label: t.floating_ball_auto_restore_in_app,
              ),
              SettingsSegmentOption<FloatingBallAutoRestore>(
                value: FloatingBallAutoRestore.off,
                label: t.floating_ball_auto_restore_off,
              ),
            ],
            selected: (SettingsContext c) => _autoRestoreShown(c),
            onChanged:
                (SettingsContext c, FloatingBallAutoRestore value) async {
                  await _prefs(c).setFloatingBallAutoRestore(value);
                  c.refresh();
                },
            defaultValue: FloatingBallAutoRestore.fallback,
          ),
        ],
      ),
      // 「截屏识字」：这两项管的是截屏识字制卡的行为，与球显不显示无关；单列一组，
      // 免得夹在显示开关中间。
      SettingsSection(
        id: 'floating_ball.section.screen_ocr',
        title: t.floating_ball_action_screen_ocr,
        items: <SettingsItem>[
          // 反馈 Gz7z6Y6Mbr：截屏识字 / 拍照查词制卡带所点文本块的截图（默认开）。
          SettingsSwitchItem(
            id: 'floating_ball.screen_ocr_card_image',
            title: t.screen_ocr_card_image,
            subtitle: t.screen_ocr_card_image_hint,
            icon: FushiIcons.image,
            value: (SettingsContext c) => _prefs(c).screenOcrCardImage,
            onChanged: (SettingsContext c, bool value) async {
              await _prefs(c).setScreenOcrCardImage(value);
              c.refresh();
            },
            defaultValue: true,
          ),
          // 拍板 EuOLprw_dV（选 b）：制卡时自己框截图范围（带上发帖人、时间等上下文）。
          SettingsSwitchItem(
            id: 'floating_ball.screen_ocr_card_frame_on_mine',
            title: t.screen_ocr_card_frame_on_mine,
            subtitle: t.screen_ocr_card_frame_on_mine_hint,
            icon: FushiIcons.crop,
            visible: (SettingsContext c) => _prefs(c).screenOcrCardImage,
            value: (SettingsContext c) => _prefs(c).screenOcrCardFrameOnMine,
            onChanged: (SettingsContext c, bool value) async {
              await _prefs(c).setScreenOcrCardFrameOnMine(value);
              c.refresh();
            },
            defaultValue: false,
          ),
          // 反馈 Eemf0HOZhj：桌面截屏识字的 OCR 引擎，和 AI 的「功能 → 提供商」一样默认
          // 跟随全局（设置 → 本机模型 → OCR 的引擎偏好），想单独改的在这里选。
          SettingsSegmentedItem<ScreenOcrEngineSetting>(
            id: 'floating_ball.screen_ocr_engine',
            title: t.screen_ocr_engine,
            subtitle: t.screen_ocr_engine_hint,
            icon: FushiIcons.ocr,
            dropdown: true,
            // 决定 4BBSaB12zj：Android 悬浮球截屏识字同样跟随（以前固定 ML Kit）。
            visible: (SettingsContext c) =>
                isDesktopSystemBallPlatform || hostPlatform.isAndroid,
            options: _screenOcrEngineOptions(null),
            optionsBuilder: _screenOcrEngineOptions,
            selected: (SettingsContext c) => _prefs(c).screenOcrEngine,
            onChanged: (SettingsContext c, ScreenOcrEngineSetting value) async {
              await _prefs(c).setScreenOcrEngine(value);
              c.refresh();
            },
            defaultValue: ScreenOcrEngineSetting.followGlobal,
          ),
          // 反馈 9bdhVTgq3A / LHyeNKyYjH：Android 截屏识字只确认一次（默认关）。
          SettingsSwitchItem(
            id: 'floating_ball.screen_ocr_keep_session',
            title: t.screen_ocr_keep_session,
            subtitle: t.screen_ocr_keep_session_hint,
            icon: FushiIcons.cast,
            visible: (SettingsContext c) => hostPlatform.isAndroid,
            value: (SettingsContext c) => _prefs(c).screenOcrKeepCaptureSession,
            onChanged: (SettingsContext c, bool value) async {
              await _prefs(c).setScreenOcrKeepCaptureSession(value);
              c.refresh();
            },
            defaultValue: false,
          ),
        ],
      ),
      _crossAppAudioSection(),
      for (final FloatingBallScope scope in FloatingBallScope.values)
        _buttonsSection(scope),
    ],
  );
}

PreferencesRepository _prefs(SettingsContext c) => c.appModel.prefsRepo;

/// 跨应用语音挖掘（拍板 oqk37s3QFL）：Android 上缓存其他 app 的声音，应用外查词制卡时
/// 带上查词前最后一句语音。开关的值是原生采集服务此刻在不在录（不持久化：每次开都要
/// 用户重新同意屏幕共享，系统不允许复用授权）；服务在别处被停（通知栏「停止」、系统
/// 收回共享）时经 [SettingsSection.liveListenable] 刷新。只能用户自己拨：打开会弹
/// 系统授权框，AI 不该代按。
///
/// 电脑端（Windows，拍板 design-cross-app-audio-desktop）：录的是系统混音（不用授权），
/// 开关持久化（[PreferencesRepository.crossAppAudioCaptureDesktop]），启动时按它恢复常驻
/// 录环（`restoreDesktopCrossAppAudio`）。同样只让用户自己拨：常驻录音是隐私许可。
SettingsSection _crossAppAudioSection() {
  final CrossAppAudioCapture capture = CrossAppAudioCapture.instance;
  return SettingsSection(
    id: 'floating_ball.section.app_audio',
    title: t.mining_app_audio_section,
    visible: (SettingsContext c) => capture.platformAvailable,
    liveListenable: (SettingsContext c) => capture.running,
    items: <SettingsItem>[
      SettingsSwitchItem(
        id: 'floating_ball.app_audio_capture',
        title: t.mining_app_audio_capture,
        subtitle: capture.isDesktop
            ? t.mining_app_audio_capture_hint_desktop
            : t.mining_app_audio_capture_hint,
        icon: FushiIcons.voice,
        userOnly: true,
        value: (SettingsContext c) => capture.running.value,
        onChanged: (SettingsContext c, bool value) async {
          if (capture.isDesktop) {
            await _setDesktopCrossAppAudio(c, value);
            return;
          }
          if (!value) {
            await capture.stop();
            c.refresh();
            return;
          }
          final CrossAppAudioStartResult result = await capture.start(
            labels: <String, String>{
              'notification': t.mining_app_audio_notification,
              'stop': t.mining_app_audio_stop,
            },
          );
          if (!result.running) {
            FushiToast.show(
              msg: crossAppAudioStartErrorText(result.error),
              severity: ToastSeverity.warning,
            );
          }
          c.refresh();
        },
      ),
    ],
  );
}

/// 电脑端开关：起停常驻录环并持久化。起不来时偏好不开（开关如实显示「没在录」）。
Future<void> _setDesktopCrossAppAudio(SettingsContext c, bool value) async {
  final CrossAppAudioCapture capture = CrossAppAudioCapture.instance;
  if (!value) {
    await _prefs(c).setCrossAppAudioCaptureDesktop(false);
    await capture.stop();
    c.refresh();
    return;
  }
  final CrossAppAudioStartResult result = await capture.start();
  if (result.running) {
    await _prefs(c).setCrossAppAudioCaptureDesktop(true);
  } else {
    FushiToast.show(
      msg: crossAppAudioStartErrorText(result.error),
      severity: ToastSeverity.warning,
    );
  }
  c.refresh();
}

/// [CrossAppAudioCapture.start] 失败原因码 → 提示文案。
String crossAppAudioStartErrorText(String? error) => switch (error) {
  'unsupported' => t.mining_app_audio_unsupported,
  'denied' => t.mining_app_audio_denied,
  _ => t.mining_app_audio_failed,
};

/// 截屏识字引擎的选项：「跟随全局（当前全局引擎）」+ 本机模型 / 设备自带（只在有系统
/// OCR 的平台）/ Google Lens。[c] 为 null（静态值域，恢复默认的标签查找用）时跟随项
/// 按出厂全局引擎标注。
List<SettingsSegmentOption<ScreenOcrEngineSetting>> _screenOcrEngineOptions(
  SettingsContext? c,
) {
  final bool systemOcr = screenOcrHasSystemEngine;
  final MangaOcrEnginePreference global = c == null
      ? kDefaultMangaOcrEnginePreference
      : MangaOcrEnginePreferenceKey.fromKey(_prefs(c).mangaOcrEnginePreference);
  return <SettingsSegmentOption<ScreenOcrEngineSetting>>[
    SettingsSegmentOption<ScreenOcrEngineSetting>(
      value: ScreenOcrEngineSetting.followGlobal,
      label: t.screen_ocr_engine_follow_global(
        name: _screenOcrGlobalLabel(global, systemOcrSupported: systemOcr),
      ),
    ),
    SettingsSegmentOption<ScreenOcrEngineSetting>(
      value: ScreenOcrEngineSetting.localModel,
      label: t.manga_ocr_engine_local_onnx,
    ),
    if (systemOcr)
      SettingsSegmentOption<ScreenOcrEngineSetting>(
        value: ScreenOcrEngineSetting.systemOcr,
        label: t.manga_ocr_engine_system,
      ),
    SettingsSegmentOption<ScreenOcrEngineSetting>(
      value: ScreenOcrEngineSetting.googleLens,
      label: t.manga_ocr_engine_google_lens,
    ),
  ];
}

/// 「跟随全局（…）」括号里的名字：全局引擎在截屏识字里落到哪个引擎；外部 mokuro /
/// 互联服务端 / 自动对截屏识字都按「自动」解析（[screenOcrEngineOfGlobal]）。
String _screenOcrGlobalLabel(
  MangaOcrEnginePreference global, {
  required bool systemOcrSupported,
}) => switch (screenOcrEngineOfGlobal(
  global,
  systemOcrSupported: systemOcrSupported,
)) {
  ScreenOcrEngine.localModel => t.manga_ocr_engine_local_onnx,
  ScreenOcrEngine.systemOcr => t.manga_ocr_engine_system,
  ScreenOcrEngine.googleLens => t.manga_ocr_engine_google_lens,
  null => t.manga_ocr_engine_auto,
};

bool get _systemBallSupported => FloatingBallScope.systemBallSupported(
  isAndroid: hostPlatform.isAndroid,
  isDesktop: isDesktopSystemBallPlatform,
);

/// 没有应用外球的平台上，「应用内外」与「仅应用内」行为相同，按后者显示。
FloatingBallAutoRestore _autoRestoreShown(SettingsContext c) {
  final FloatingBallAutoRestore value = _prefs(c).floatingBallAutoRestore;
  return !_systemBallSupported && value == FloatingBallAutoRestore.both
      ? FloatingBallAutoRestore.inApp
      : value;
}

SettingsSection _buttonsSection(FloatingBallScope scope) {
  return SettingsSection(
    id: 'floating_ball.section.${scope.storageValue}',
    title: _scopeTitle(scope),
    footer: t.floating_ball_buttons_hint,
    presentation: scope == FloatingBallScope.system
        ? SettingsSectionPresentation.alwaysExpanded
        : SettingsSectionPresentation.expanded,
    requiresModules: _scopeModules(scope),
    visible: (SettingsContext c) => _scopeBallOn(c, scope),
    items: <SettingsItem>[
      // 应用外球固定的「打开 Fushi」：习惯切屏回来的人可以关掉（反馈 9bdhVTgq3A）。
      // 不进按钮列表的持久化值：它在菜单里的位置固定（关闭之下），原生按开关增删。
      if (scope == FloatingBallScope.system)
        SettingsSwitchItem(
          id: 'floating_ball.system.open_app',
          title: t.floating_ball_action_open_app,
          icon: FushiIcons.openInNew,
          value: (SettingsContext c) => _prefs(c).floatingBallSystemOpenApp,
          onChanged: (SettingsContext c, bool value) async {
            await _prefs(c).setFloatingBallSystemOpenApp(value);
            c.refresh();
          },
          defaultValue: true,
        ),
      for (final String id in scope.catalog)
        SettingsSwitchItem(
          id: 'floating_ball.${scope.storageValue}.$id',
          title: _buttonLabel(scope, id),
          icon: _buttonIcon(scope, id),
          visible: (SettingsContext c) => _buttonAvailable(c, scope, id),
          value: (SettingsContext c) =>
              _prefs(c).floatingBallButtons(scope).contains(id),
          onChanged: (SettingsContext c, bool value) async {
            final Set<String> ids = _prefs(
              c,
            ).floatingBallButtons(scope).toSet();
            if (value) {
              ids.add(id);
            } else {
              ids.remove(id);
            }
            await _prefs(c).setFloatingBallButtons(scope, ids);
            c.refresh();
          },
        ),
    ],
  );
}

/// 场景那组按钮属于哪个模块的页面（模块关掉 = 那些页面打不开，场景球不会出现）。
List<ModuleId> _scopeModules(FloatingBallScope scope) => switch (scope) {
  FloatingBallScope.manga => const <ModuleId>[ModuleId.manga],
  FloatingBallScope.video => const <ModuleId>[ModuleId.video],
  FloatingBallScope.reader => const <ModuleId>[ModuleId.books],
  FloatingBallScope.system || FloatingBallScope.general => const <ModuleId>[],
};

/// 场景那组按钮什么时候值得配：对应的球开着（模块归属见 [_scopeModules]）。
bool _scopeBallOn(SettingsContext c, FloatingBallScope scope) {
  final PreferencesRepository prefs = _prefs(c);
  return switch (scope) {
    FloatingBallScope.system =>
      _systemBallSupported && prefs.floatingBallSystem,
    FloatingBallScope.manga ||
    FloatingBallScope.video ||
    FloatingBallScope.reader ||
    FloatingBallScope.general => prefs.floatingBallInApp,
  };
}

/// 全局按钮按平台与场景能力出现（拍照查词只有 Android / iOS；桌面的截屏识字
/// 要有全局查词卡，应用外球的「打开查词页」受查词模块开关约束，见
/// [FloatingBallGlobalAction.availableIn]）；专属按钮恒可配。
bool _buttonAvailable(SettingsContext c, FloatingBallScope scope, String id) {
  final FloatingBallGlobalAction? global = FloatingBallGlobalAction.fromStorage(
    id,
  );
  return global == null ||
      global.availableIn(
        scope,
        isAndroid: hostPlatform.isAndroid,
        isIOS: hostPlatform.isIOS,
        isDesktop: isDesktopSystemBallPlatform,
        lookupModuleEnabled: c.appModel.moduleVisibility.isEnabled(
          ModuleId.lookup,
        ),
        globalLookupSupported: GlobalLookupController.isSupported,
      );
}

String _scopeTitle(FloatingBallScope scope) => switch (scope) {
  FloatingBallScope.reader => t.floating_ball_scope_reader,
  FloatingBallScope.manga => t.floating_ball_scope_manga,
  FloatingBallScope.video => t.floating_ball_scope_video,
  FloatingBallScope.general => t.floating_ball_scope_general,
  FloatingBallScope.system => t.floating_ball_scope_system,
};

String _buttonLabel(FloatingBallScope scope, String id) {
  final FloatingBallGlobalAction? global = FloatingBallGlobalAction.fromStorage(
    id,
  );
  if (global != null) {
    return switch (global) {
      FloatingBallGlobalAction.lookup => t.floating_ball_action_lookup,
      FloatingBallGlobalAction.popupLookup =>
        t.floating_ball_action_popup_lookup,
      FloatingBallGlobalAction.clipboard => t.floating_ball_action_clipboard,
      FloatingBallGlobalAction.screenOcr => t.floating_ball_action_screen_ocr,
      FloatingBallGlobalAction.cameraOcr => t.floating_ball_action_camera_ocr,
      FloatingBallGlobalAction.sync => t.sync_now,
      FloatingBallGlobalAction.switchProfile =>
        t.floating_ball_action_switch_profile,
      FloatingBallGlobalAction.feedback => t.feedback_title,
      FloatingBallGlobalAction.ai => t.floating_ball_action_ai,
    };
  }
  if (scope == FloatingBallScope.reader) {
    final ReaderControlItem? item = ReaderControlItem.fromStorage(id);
    if (item != null) return readerControlItemLabel(item);
  }
  return switch (id) {
    // 视频（与视频页登记的按钮同一组文案）。
    'play_pause' => t.video_control_play_pause,
    'prev_cue' => t.video_control_previous_cue,
    'next_cue' => t.video_control_next_cue,
    'favorite' => t.shortcut_action_video_toggle_favorite_sentence,
    'screenshot' => t.video_control_screenshot,
    // 漫画（与漫画页登记的按钮同一组文案）。
    'previous' => t.shortcut_action_manga_page_backward,
    'next' => t.shortcut_action_manga_page_forward,
    'ocr_boxes' => t.manga_ocr_boxes_toggle,
    'ocr_volume' => t.manga_reader_ocr_volume,
    'ocr_rerun' => t.manga_reader_ocr_rerun,
    'chapters' => t.manga_series_chapters_action,
    _ => id,
  };
}

IconData _buttonIcon(FloatingBallScope scope, String id) {
  final FloatingBallGlobalAction? global = FloatingBallGlobalAction.fromStorage(
    id,
  );
  if (global != null) {
    return switch (global) {
      FloatingBallGlobalAction.lookup => FushiIcons.search,
      FloatingBallGlobalAction.popupLookup => FushiIcons.pictureInPicture,
      FloatingBallGlobalAction.clipboard => Icons.content_paste_search,
      FloatingBallGlobalAction.screenOcr => FushiIcons.ocr,
      FloatingBallGlobalAction.cameraOcr => Icons.photo_camera_outlined,
      FloatingBallGlobalAction.sync => FushiIcons.sync,
      FloatingBallGlobalAction.switchProfile => FushiIcons.profiles,
      FloatingBallGlobalAction.feedback => FushiIcons.forum,
      FloatingBallGlobalAction.ai => FushiIcons.aiAssistant,
    };
  }
  if (scope == FloatingBallScope.reader) {
    final ReaderControlItem? item = ReaderControlItem.fromStorage(id);
    if (item != null) return readerControlItemIcon(item);
  }
  return switch (id) {
    'play_pause' => Icons.play_arrow,
    'prev_cue' => Icons.skip_previous,
    'next_cue' => Icons.skip_next,
    'favorite' => FushiIcons.star,
    'screenshot' => Icons.photo_camera_outlined,
    'previous' => FushiIcons.chevronLeft,
    'next' => FushiIcons.chevronRight,
    'ocr_boxes' => Icons.highlight_alt_outlined,
    'ocr_volume' || 'ocr_rerun' => FushiIcons.ocr,
    'chapters' => Icons.list_alt_outlined,
    _ => Icons.circle_outlined,
  };
}
