import 'dart:io';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/video/video_asbplayer_config.dart';
import 'package:fushi/src/media/video/video_control_customization.dart';
import 'package:fushi/src/media/video/video_danmaku_model.dart';
import 'package:fushi/src/media/video/video_immersive_mode.dart';
import 'package:fushi/src/media/video/video_mpv_config.dart';
import 'package:fushi/src/media/video/video_quality_menu.dart';
import 'package:fushi/src/media/video/video_quick_settings_host.dart';
import 'package:fushi/src/media/video/video_web_playback_mode_panel.dart'
    show VideoWebPlaybackModeHost;
import 'package:fushi/src/media/video/video_quick_settings_sheet.dart';
import 'package:fushi/src/media/video/video_shader_tier.dart';
import 'package:fushi/src/media/video/video_subtitle_obscure_mode.dart';
import 'package:fushi/src/media/video/video_subtitle_style.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/settings/settings_destination.dart' show VideoGroup;

import 'test_platform_services.dart';

/// 视频快捷设置面板（schema 投影版）widget 测试 harness：内存 DB + 最小 AppModel
/// （prefsRepo 已 wire，schema 项的 pref 读写真实写穿），再配一个可变状态的
/// [VideoQuickSettingsHost]（页面权威值的测试替身：preview/commit 回调会更新本地
/// getter，复刻真实视频页「回调里 setState → 面板重读」的数据流）。
class VideoSheetHarness {
  VideoSheetHarness._(this.db, this.appModel, this._tmpDir);

  final FushiDatabase db;
  final AppModel appModel;
  final Directory _tmpDir;

  static Future<VideoSheetHarness> create() async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefsRepo = PreferencesRepository(db);
    await prefsRepo.loadFromDb();
    final Directory tmpDir = Directory.systemTemp.createTempSync(
      'fushi_video_sheet_',
    );
    final AppModel appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(
        prefsRepo: prefsRepo,
        databaseDirectory: tmpDir,
      );
    return VideoSheetHarness._(db, appModel, tmpDir);
  }

  /// 面板所在的 ProviderScope：与 `main.dart` 根作用域同形——平台服务换成测试桩，
  /// [appProvider] 换成本 harness 的 [appModel]。面板的 [AppModel] 只从这里经
  /// `SettingsContext` 派生，不另传。
  Widget scope({required Widget child}) => ProviderScope(
    overrides: <Override>[
      platformServicesProvider.overrideWithValue(testPlatformServices()),
      appProvider.overrideWith((Ref ref) => appModel),
    ],
    child: child,
  );

  Future<void> dispose() async {
    await db.close();
    try {
      _tmpDir.deleteSync(recursive: true);
    } catch (_) {}
  }
}

/// 编辑器测试的固定布局夹具：2026-10-05 M3E 重排之前的出厂布局（设置在右侧栏、
/// 播放键在底栏正中、字幕轨在右上……）。这些测试钉的是**编辑器行为**（拖动 / 移除 /
/// 溢出 / 触屏门控），不是出厂默认；用固定夹具，出厂默认再怎么调都不会让它们串位。
/// 出厂默认本身由 video_control_layout_test / video_m3e_chrome_test 钉。
final VideoControlLayout
videoLegacyChromeLayoutFixture = VideoControlLayout.decode(
  '{"version":3,"slots":{'
  '"topLeft":["back"],"topCenter":["title"],'
  '"topRight":["episodeList","screenshot","clipExport","subtitleTrack",'
  '"audioTrack","chapterList"],'
  '"screenLeft":["immersiveLock"],'
  '"bottomCenter":["seekBackward","frameBackward","previousCue","playPause",'
  '"nextCue","frameForward","seekForward"],'
  '"bottomLeft":["positionIndicator"],'
  '"bottomRight":["volume","fullscreen","speed","customAction1",'
  '"customAction2","customAction3","customAction4"],'
  '"screenRight":["subtitleList","favoriteSentence","settings"]},'
  '"removed":["previousEpisode","nextEpisode","previousChapter",'
  '"nextChapter","replayCue"]}',
);

/// 测试版能力槽：页面权威值（倍速/延迟/字幕样式/弹幕样式/控件布局）以可变字段模拟，
/// preview/commit 回调先更新本地值再转发测试传入的探针回调——与真实视频页
/// `_setSpeed` / `onSubtitleStylePreview` 等「更新 State → 面板 getter 重读」同构。
class TestVideoHostState {
  TestVideoHostState({
    this.delayMs = 0,
    this.speed = 1.0,
    VideoSubtitleStyle? subtitleStyle,
    VideoDanmakuStyle? danmakuStyle,
    VideoControlLayout? controlLayout,
  }) : subtitleStyle = subtitleStyle ?? VideoSubtitleStyle.defaults,
       danmakuStyle = danmakuStyle ?? VideoDanmakuStyle.defaults,
       controlLayout = controlLayout ?? videoLegacyChromeLayoutFixture;

  int delayMs;
  double speed;
  VideoSubtitleStyle subtitleStyle;
  VideoDanmakuStyle danmakuStyle;
  VideoControlLayout controlLayout;
}

VideoQuickSettingsHost buildTestVideoHost({
  TestVideoHostState? state,
  double uiScale = 1.0,
  bool isTouchControls = false,
  void Function(int delayMs)? onSetDelay,
  Future<int?> Function()? onAutoAlign,
  int? Function({required bool next})? onSnapDelayToCue,
  VoidCallback? onEnterSubtitleDelayBar,
  Listenable? subtitlePositionListenable,
  List<AudioCue> subtitleWaveformCues = const <AudioCue>[],
  int videoDurationMs = 60000,
  Future<List<double>> Function()? loadSubtitleWaveform,
  void Function(double speed)? onPreviewSpeed,
  void Function(double speed)? onSetSpeed,
  void Function(VideoSubtitleObscureMode mode)? onSetSubtitleObscureMode,
  void Function(VideoSubtitleObscureMode mode)?
  onSetSecondarySubtitleObscureMode,
  void Function(VideoSubtitleStyle style)? onSubtitleStylePreview,
  void Function(VideoSubtitleStyle style)? onSubtitleStyleCommit,
  void Function(bool value)? onRespectAssStyleChanged,
  void Function(VideoAsbplayerConfig config)? onAsbConfigChanged,
  void Function(VideoMpvConfig config)? onMpvConfigChanged,
  Future<void> Function(List<String> enabledNames)? onApplyShaders,
  void Function(VideoShaderTier tier, bool highQuality)? onSelectShaderTier,
  void Function(String dir)? onMpvShaderDirChanged,
  void Function(bool value)? onLockWindowAspectRatioChanged,
  void Function(VideoFitMode mode)? onVideoFitModeChanged,
  void Function(VideoImmersiveMode mode)? onImmersiveModeChanged,
  void Function(VideoControlLayout layout)? onControlLayoutChanged,
  int qualityOptionCount = 0,
  String? qualityCurrentLabel,
  VoidCallback? onOpenQuality,
  Future<VideoQualityMenu> Function()? qualityMenu,
  Future<void> Function(String id)? onSelectQuality,
  int? Function()? secondaryDelayMs,
  Future<void> Function(int? delayMs)? onSetSecondaryDelay,
  bool Function()? hasSecondarySubtitle,
  void Function(bool value)? onDanmakuEnabledChanged,
  void Function(bool value)? onDanmakuOnlineEnabledChanged,
  void Function(int value)? onDanmakuMaxActiveChanged,
  void Function(VideoDanmakuStyle style)? onDanmakuStylePreview,
  void Function(VideoDanmakuStyle style)? onDanmakuStyleCommit,
  void Function(String rulesText)? onDanmakuBlockRulesChanged,
  VoidCallback? onManualDanmakuMatch,
  Widget? audioTrackSection,
  Widget? subtitleTrackSection,
  VoidCallback? onSubtitleCategoryShown,
}) {
  final TestVideoHostState s = state ?? TestVideoHostState();
  return VideoQuickSettingsHost(
    uiScale: uiScale,
    isTouchControls: isTouchControls,
    delayMs: () => s.delayMs,
    onSetDelay: (int v) async {
      s.delayMs = v;
      onSetDelay?.call(v);
    },
    onAutoAlign: onAutoAlign,
    onSnapDelayToCue: onSnapDelayToCue,
    onEnterSubtitleDelayBar: onEnterSubtitleDelayBar,
    subtitlePositionListenable: subtitlePositionListenable,
    subtitleWaveformCues: subtitleWaveformCues,
    videoDurationMs: videoDurationMs,
    // 测试只关心「有 / 无波形、抽没抽」：每段都回同一条包络（host 侧按段请求）。
    loadSubtitleWaveform: loadSubtitleWaveform == null
        ? null
        : (int start, int end) => loadSubtitleWaveform(),
    speed: () => s.speed,
    onPreviewSpeed: (double v) async {
      s.speed = v;
      onPreviewSpeed?.call(v);
    },
    onSetSpeed: (double v) async {
      s.speed = v;
      onSetSpeed?.call(v);
    },
    onSetSubtitleObscureMode: (VideoSubtitleObscureMode mode) async {
      onSetSubtitleObscureMode?.call(mode);
    },
    onSetSecondarySubtitleObscureMode: (VideoSubtitleObscureMode mode) async {
      onSetSecondarySubtitleObscureMode?.call(mode);
    },
    subtitleStyle: () => s.subtitleStyle,
    onSubtitleStylePreview: (VideoSubtitleStyle style) {
      s.subtitleStyle = style;
      onSubtitleStylePreview?.call(style);
    },
    onSubtitleStyleCommit: (VideoSubtitleStyle style) async {
      s.subtitleStyle = style;
      onSubtitleStyleCommit?.call(style);
    },
    onRespectAssStyleChanged: (bool value) async {
      onRespectAssStyleChanged?.call(value);
    },
    onAsbConfigChanged: (VideoAsbplayerConfig config) async {
      onAsbConfigChanged?.call(config);
    },
    onMpvConfigChanged: (VideoMpvConfig config) async {
      onMpvConfigChanged?.call(config);
    },
    onApplyShaders: (List<String> enabledNames) async {
      await onApplyShaders?.call(enabledNames);
    },
    onSelectShaderTier:
        (
          VideoShaderTier tier,
          bool highQuality,
          List<String> enabledNames,
        ) async {
          onSelectShaderTier?.call(tier, highQuality);
        },
    onMpvShaderDirChanged: (String dir) async {
      onMpvShaderDirChanged?.call(dir);
    },
    onLockWindowAspectRatioChanged: (bool value) async {
      onLockWindowAspectRatioChanged?.call(value);
    },
    onVideoFitModeChanged: (VideoFitMode mode) async {
      onVideoFitModeChanged?.call(mode);
    },
    onImmersiveModeChanged: (VideoImmersiveMode mode) async {
      onImmersiveModeChanged?.call(mode);
    },
    controlLayout: () => s.controlLayout,
    onControlLayoutChanged: (VideoControlLayout layout) async {
      s.controlLayout = layout;
      onControlLayoutChanged?.call(layout);
    },
    qualityOptionCount: qualityOptionCount,
    qualityCurrentLabel: qualityCurrentLabel,
    onOpenQuality: onOpenQuality,
    qualityMenu: qualityMenu,
    onSelectQuality: onSelectQuality,
    secondaryDelayMs: secondaryDelayMs,
    onSetSecondaryDelay: onSetSecondaryDelay,
    hasSecondarySubtitle: hasSecondarySubtitle,
    onDanmakuEnabledChanged: onDanmakuEnabledChanged == null
        ? null
        : (bool value) async => onDanmakuEnabledChanged(value),
    onDanmakuOnlineEnabledChanged: onDanmakuOnlineEnabledChanged == null
        ? null
        : (bool value) async => onDanmakuOnlineEnabledChanged(value),
    onDanmakuMaxActiveChanged: onDanmakuMaxActiveChanged == null
        ? null
        : (int value) async => onDanmakuMaxActiveChanged(value),
    danmakuStyle: () => s.danmakuStyle,
    onDanmakuStylePreview: (VideoDanmakuStyle style) {
      s.danmakuStyle = style;
      onDanmakuStylePreview?.call(style);
    },
    onDanmakuStyleCommit: (VideoDanmakuStyle style) async {
      s.danmakuStyle = style;
      onDanmakuStyleCommit?.call(style);
    },
    onDanmakuBlockRulesChanged: onDanmakuBlockRulesChanged == null
        ? null
        : (String rulesText) async => onDanmakuBlockRulesChanged(rulesText),
    onManualDanmakuMatch: onManualDanmakuMatch,
    audioTrackSection: audioTrackSection,
    subtitleTrackSection: subtitleTrackSection,
    onSubtitleCategoryShown: onSubtitleCategoryShown,
  );
}

/// 把面板包进 ProviderScope + Consumer（拿真实 [WidgetRef]），供 pumpWidget。
///
/// [groups] 默认是全部分组：面板本身是通用组件（传几个分组就几个页签），内容类
/// 测试借它在一个面板里走遍所有分组。生产上的分组配置（设置面板不含字幕 / 音频，
/// 字幕 / 音频是单分组面板）由 [VideoQuickSettingsSheet.settingsGroups] 与专门的
/// 用例钉住。
Widget buildVideoSheetUnderTest({
  required VideoSheetHarness harness,
  required VideoQuickSettingsHost host,
  String? initialCategory,
  List<VideoGroup> groups = VideoGroup.values,
  VideoWebPlaybackModeHost? webPlaybackMode,
}) {
  return harness.scope(
    child: Consumer(
      builder: (BuildContext context, WidgetRef ref, Widget? _) {
        return VideoQuickSettingsSheet(
          ref: ref,
          host: host,
          initialCategory: initialCategory,
          groups: groups,
          webPlaybackMode: webPlaybackMode,
        );
      },
    ),
  );
}
