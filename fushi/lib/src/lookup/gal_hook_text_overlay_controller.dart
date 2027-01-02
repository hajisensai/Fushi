import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Rect;

import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart' show rawPrefAccess;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart'
    show ProviderContainer, ProviderScope;
import 'package:material_ui/material_ui.dart'
    show BuildContext, Theme, ThemeData;
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/src/anki/advanced_mining_deck_section.dart';
import 'package:fushi/src/anki/mined_card_undo.dart';
import 'package:fushi/src/anki/mined_state_signal.dart';
import 'package:fushi/src/lookup/advanced_mining_handoff.dart';
import 'package:fushi/src/lookup/pre_mine_sentence_edit.dart';
import 'package:fushi/src/lookup/gal_attached_text_controller.dart';
import 'package:fushi/src/lookup/gal_hook_overlay_palette.dart';
import 'package:fushi/src/lookup/gal_hook_text_style_presets.dart';
import 'package:fushi/src/lookup/gal_ingame_lookup_controller.dart';
import 'package:fushi/src/lookup/gal_ingame_mining_binding.dart';
import 'package:fushi/src/lookup/gal_lookup_calibration_capture.dart';
import 'package:fushi/src/lookup/gal_lookup_surface_profile.dart';
import 'package:fushi/src/lookup/global_lookup_channel.dart';
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/lookup/global_lookup_log.dart';
import 'package:fushi/src/lookup/latin_word_lookup.dart';
import 'package:fushi/src/lookup/gal_line_tts.dart';
import 'package:fushi/src/lookup/gal_line_tts_player.dart';
import 'package:fushi/src/lookup/lookup_audio_playback.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/audiobook/tts/tts_ui_text.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart';
import 'package:fushi/src/lookup/overlay_queued_mines.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_dialog.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_word_audio.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/desktop_audio_playback.dart';
import 'package:fushi/src/mining/gal_hook_mining_coordinator.dart';
import 'package:fushi/src/mining/gal_hook_mining_failure_text.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/gal_mining_settings.dart';
import 'package:fushi/src/mining/galgame_window_gif.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/magpie_upscaling.dart';
import 'package:fushi/src/mining/magpie_upscaling_service.dart';
import 'package:fushi/src/mining/gal_measured_text_feed.dart';
import 'package:fushi/src/mining/gal_ocr_region_flow.dart';
import 'package:fushi/src/mining/window_capture_channel.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/app_font_loader.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show applyConfirmMineChoices;
import 'package:fushi/src/pages/implementations/dictionary_webview_media.dart'
    show writeDictionaryMediaCache;
import 'package:fushi/src/pages/implementations/home_game_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/platform/gal_hook_text_overlay_channel.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi/src/sync/texthooker_service.dart';
import 'package:fushi/src/utils/misc/ruby_markup.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiEinkTheme;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart'
    show FushiMotion, fushiMotionEnabled;
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart';

typedef GalHookPreferenceReader =
    Object? Function(String key, {required Object? defaultValue});
typedef GalHookPreferenceWriter =
    Future<void> Function(String key, Object? value);

/// 「悬停即查词」开关的读取口（设置项 `hover_auto_lookup`）。真值在
/// [ReaderFushiSource]（media source 偏好store，与本控制器用的 prefsRepo 不是同一
/// 个存储），所以单独开一条读取口而不是复用 [GalHookPreferenceReader]。
typedef GalHookHoverAutoLookupReader = bool Function();

/// App 级 Windows Hook 台词浮窗控制器。
/// 台词 TTS 失败的用户提示（浮窗 toast 与设置页试听共用）：按失败类型给原因，
/// 不把「没配声音 / 引擎本平台不可用 / 鉴权失败」都说成「服务返回异常」。
String galLineTtsErrorText(Object error) => switch (error) {
  TtsFailure() => ttsFailureText(error),
  GalLineTtsUnavailable(:final String reason) => switch (reason) {
    'not_configured' => t.audiobook_tts_failure_not_configured,
    'provider_unavailable' => t.audiobook_tts_failure_unsupported,
    _ => t.gal_line_tts_no_voice,
  },
  // 播放器打不开、读写出错这类本机问题，不是服务返回了坏音频。
  _ => t.audiobook_studio_failure_internal,
};

class GalHookTextOverlayController extends ChangeNotifier
    implements GalHookTextStylePresetActions {
  static const Duration _geometryAdmissionTimeout = Duration(seconds: 1);
  static const Duration _attachedSyncTimeout = Duration(seconds: 2);
  static final RegExp _captureReasonPattern = RegExp(r'^[a-z0-9_]{1,64}$');

  GalHookTextOverlayController._({
    GalHookSessionController? session,
    GalHookMiningCoordinator? miningCoordinator,
    GalHookPreferenceReader? preferenceReader,
    GalHookPreferenceWriter? preferenceWriter,
    GalHookHoverAutoLookupReader? hoverAutoLookupReader,
    GalIngameLookupController? ingameLookup,
    GalAttachedTextController? attachedText,
    GalHookTextStyleStore? styleStore,
  }) : _session = session ?? GalHookSessionController.instance,
       _miningCoordinator =
           miningCoordinator ?? GalHookMiningCoordinator.instance,
       _preferenceReader = preferenceReader,
       _preferenceWriter = preferenceWriter,
       _hoverAutoLookupReader = hoverAutoLookupReader,
       _styleStoreOverride = styleStore,
       _ingameLookup = ingameLookup ?? GalIngameLookupController.instance {
    _attachedText =
        attachedText ??
        GalAttachedTextController(
          profileReader: (String exePath) => _readAttachedProfile(
            GalLookupSurfaceProfileV1.storeKeyForExePath(exePath),
          ),
          profileWriter: (String exePath, Object? value) =>
              _writeAttachedProfile(
                GalLookupSurfaceProfileV1.storeKeyForExePath(exePath),
                value,
              ),
          onBeforeAttachedActivation: _beforeAttachedActivation,
          onLookup: _onAttachedLookupText,
        );
  }

  static final GalHookTextOverlayController instance =
      GalHookTextOverlayController._();

  @visibleForTesting
  GalHookTextOverlayController.test({
    required GalHookSessionController session,
    GalHookMiningCoordinator? miningCoordinator,
    GalHookPreferenceReader? preferenceReader,
    GalHookPreferenceWriter? preferenceWriter,
    GalHookHoverAutoLookupReader? hoverAutoLookupReader,
    GalIngameLookupController? ingameLookup,
    GalAttachedTextController? attachedText,
    GalHookTextStyleStore? styleStore,
  }) : this._(
         session: session,
         miningCoordinator: miningCoordinator,
         preferenceReader: preferenceReader,
         preferenceWriter: preferenceWriter,
         hoverAutoLookupReader: hoverAutoLookupReader,
         ingameLookup: ingameLookup,
         attachedText: attachedText,
         styleStore: styleStore,
       );

  static const String _rectPreferenceKey = 'gal_hook_text_window_rect';
  static const String _opacityPreferenceKey = 'gal_hook_text_window_bg_opacity';

  /// 桌面歌词式重写：native 侧 hook 模式文字已自带描边 + 投影，可读性不再依赖
  /// 底板，默认背景与音乐播放器桌面歌词一致——全透明。存过偏好的用户保持原值
  /// （never break userspace）；`◐` 一键切底板时恢复到 [_defaultRestoreOpacity]。
  static const double _defaultOpacity = 0.0;
  static const double _defaultRestoreOpacity = 0.6;

  /// BUG-1095：台词字号的持久化 key。与 [_rectPreferenceKey]（窗口几何）严格分开——
  /// 这两件事以前被 native 的「字号 = 基准 × 窗高比例」耦成一件，正是「放不下拖高
  /// 还是放不下」的根因。范围/默认值的唯一真值在 `PreferencesRepository`。
  static const String _fontSizePreferenceKey = 'gal_hook_text_font_size';
  static const String _letterSpacingPreferenceKey =
      'gal_hook_text_letter_spacing';
  static const String _lineHeightPreferenceKey = 'gal_hook_text_line_height';
  static const String _continuationIndentPreferenceKey =
      'gal_hook_text_continuation_indent';
  static const String _boldPreferenceKey = 'gal_hook_text_bold';
  static const String _alignmentPreferenceKey = 'gal_hook_text_alignment';
  static const String _verticalAlignmentPreferenceKey =
      'gal_hook_text_vertical_alignment';
  static const String _directionPreferenceKey = 'gal_hook_text_direction';
  static const String _textColorPreferenceKey = 'gal_hook_text_color';
  static const String _backgroundColorPreferenceKey =
      'gal_hook_text_background_color';
  static const String _outlineColorPreferenceKey =
      'gal_hook_text_outline_color';
  static const String _outlineWidthPreferenceKey =
      'gal_hook_text_outline_width';
  static const String _paddingPreferenceKey = 'gal_hook_text_padding';
  static const String _cornerRadiusPreferenceKey =
      'gal_hook_text_corner_radius';

  final GalHookSessionController _session;
  final GalHookMiningCoordinator _miningCoordinator;
  final GalHookPreferenceReader? _preferenceReader;
  final GalHookPreferenceWriter? _preferenceWriter;
  final GalHookHoverAutoLookupReader? _hoverAutoLookupReader;

  /// 样式方案的存取口替身（测试注入）；生产走 [AppModel.prefsRepo]。
  final GalHookTextStyleStore? _styleStoreOverride;

  /// 游戏内查词编排器（KiriKiri in-game lookup）。本控制器是 galgame hook 在 Dart
  /// 侧的接线中心（持有 AppModel、会话监听与 gal channel 的 handler 表），所以由它
  /// 启动并喂养它——不另起第二条会话监听、不复制第二份制卡链。
  final GalIngameLookupController _ingameLookup;

  /// Per-game calibrated transparent hit layer. It is a child state machine of
  /// this controller and never subscribes to [GalHookSessionController] itself.
  late final GalAttachedTextController _attachedText;

  AppModel? _appModel;
  bool _started = false;
  bool _visible = false;
  bool _following = true;
  bool _passThrough = false;
  bool _locked = false;
  bool _suppressedForSession = false;
  bool _syncing = false;
  bool _syncAgain = false;
  bool _calibrationCaptureInFlight = false;
  int _nextCalibrationCaptureGeneration = 1 << 52;
  int _syncRevision = 0;
  String _sessionSyncIdentity = '';
  String _attachedRoutingKey = '';
  String? _lastAttachedStateDiagnostic;
  Timer? _syncRetryTimer;
  int _syncRetryAttempt = 0;

  Future<void>? _attachedSyncInFlight;
  ({
    bool active,
    int? sessionEpoch,
    int targetPid,
    int targetHwnd,
    String sourceText,
    String launchExePath,
    bool inspectOnly,
    GalMeasuredTextFeed? measuredFeed,
  })?
  _attachedSyncDesiredRequest;
  bool _attachedSyncNeedsReconcile = false;

  /// 上一局查词 route 尚未退役完成。`_sessionKey` 可以先提交（台词浮窗不该被
  /// 查词侧连坐），退役由后续 sync 按这张单子继续重试；在它清掉之前本轮不许
  /// 武装任何新的查词 route。
  bool _lookupRetirementPending = false;

  Future<GalLookupCallResult>? _geometrySyncInFlight;
  ({GalLookupGeometryAdmissionMode mode, bool attachedReady})?
  _geometrySyncDesiredRequest;
  bool _geometrySyncNeedsReconcile = false;

  /// 当前行语音正在试听（浮窗「重播」按钮高亮）。
  bool _replaying = false;
  Timer? _replayResetTimer;

  /// 已推给 native 的语音控件状态，避免每轮 sync 都发一次 channel 调用。
  bool _pushedReplaying = false;
  bool _pushedRecapturing = false;
  bool _pushedSpeaking = false;
  bool _pushedAutoSpeak = false;

  /// 已推给 native 的工具条槽表（OCR 游戏模式 = kGalOcr 槽表）与 OCR 暂停态。
  bool _pushedOcrToolbar = false;
  bool _pushedOcrPaused = false;

  /// 台词 TTS 设置（偏好 [kGalLineTtsSettingsPrefKey]，整份 JSON）。
  GalLineTtsSettings _ttsSettings = const GalLineTtsSettings();

  /// 设置入口接上的偏好来源（台词 TTS 设置、样式方案共用这一份）。与浮窗启动解耦：
  /// 游戏模块是本次启动之后才打开的（[start] 只在启动时按模块门调一次）、或启动链失败时，
  /// 浮窗没启动，但设置页照样可见、照样要读写这些设置——以前写入走 `_appModel?.prefsRepo`，
  /// 没启动就静默丢掉，界面上改了、重启就回去。
  PreferencesRepository? _attachedSettingsPrefs;

  /// 设置类读写的偏好来源：浮窗启动了用 AppModel 当前一代的仓库，没启动用设置入口接上的
  /// 那份（[attachLineTtsPreferences] / [attachStylePresetPreferences]）；都没有为 null。
  /// 台词 TTS 与样式方案只经这一处取，不各写一遍「启动了没有」的回落。
  PreferencesRepository? get _settingsPrefs =>
      _appModel?.prefsRepo ?? _attachedSettingsPrefs;
  bool _ttsSettingsLoaded = false;

  /// 台词 TTS 播放编排（换句打断 / 等配对证据 / 原声来了就让）。
  late final GalLineTtsPlayer _tts = GalLineTtsPlayer(
    settings: () => _ttsSettings,
    voiceContext: _lineTtsVoiceContext,
    services: () => TtsServices.of(_prefs),
  )..speaking.addListener(_onTtsSpeakingChanged);

  /// 台词 TTS 的声音上下文（按游戏 / 按语言选声音用）。游戏身份取会话的捕获 exe
  /// （launch 的启动路径或 attach 时 PID 反查的路径，与捕获记忆同一个锚点），反查
  /// 库条目拿 `galgames.id` 与它声明的内容语言；没声明 / 不在库里时语言落全局默认
  /// 内容语言，但手选过声音时不猜。
  GalLineTtsVoiceContext _lineTtsVoiceContext() {
    // 台词只在 [start]（初始化完成后）之后的会话里来。
    final AppModel appModel = _appModel!;
    final String exe = _session.currentCaptureExecutable?.trim() ?? '';
    final GalgameEntry? game = exe.isEmpty
        ? null
        : appModel.galgameRepo.byExePath(exe);
    return GalLineTtsVoiceContext(
      gameId: game?.id,
      language: TtsServices.of(_prefs).voiceLanguage(
        declared: game?.language,
        fallback: appModel.defaultContentLanguage,
      ),
    );
  }

  /// 同一个失败原因只提示一次（自动朗读每句都会撞上同一个「没配声音」）。
  String? _lastTtsErrorToast;

  /// 已推给 native 的「悬停即查词」值（show 载荷里带过的也算已推）。
  bool _pushedHoverAutoLookup = false;
  int? _sessionKey;
  String? _displayedLineId;

  /// 与 [_displayedLineId] 配对的文本镜像：折叠后同一句的后续快照不产生新 id，
  /// 只比 id 的话浮窗会永远停在这句的第一段上。
  String? _displayedLineText;

  /// 游戏内查词用的「会话最新行」镜像，与 [_displayedLineId]（浮窗显示的那行）分开：
  /// 浮窗被关掉时仍要能观察新文本事件。ID 只是触发镜像；是否真换句
  /// 由 [GalIngameLookupController.onLineChanged] 用当前 submit 的句子内容裁决。
  String? _ingameLatestLineId;

  /// 与 [_ingameLatestLineId] 配对的文本镜像。同一句被引擎分多次吐出来时会**就地
  /// 扩写**（id 不变、文本变长），只比 id 会让游戏内卡片继续挂在旧排版的字形坐标上。
  String? _ingameLatestLineText;
  double _opacity = _defaultOpacity;
  double _lastNonZeroOpacity = _defaultRestoreOpacity;
  double _fontSize = kGalHookTextFontSize;
  double _letterSpacing = PreferencesRepository.galHookTextLetterSpacingDefault;
  double _lineHeight = PreferencesRepository.galHookTextLineHeightDefault;
  double _continuationIndent =
      PreferencesRepository.galHookTextContinuationIndentDefault;
  bool _bold = true;
  String _textAlignment = 'center';
  String _verticalAlignment = 'center';
  bool _verticalText = false;
  int _textColor = PreferencesRepository.galHookTextColorDefault;
  int _backgroundBaseColor =
      PreferencesRepository.galHookTextBackgroundColorDefault;
  int _outlineColor = PreferencesRepository.galHookTextOutlineColorDefault;
  double _outlineWidth = PreferencesRepository.galHookTextOutlineWidthDefault;
  double _textPadding = PreferencesRepository.galHookTextPaddingDefault;
  double _cornerRadius = PreferencesRepository.galHookTextCornerRadiusDefault;
  ({String family, String? path})? _fontSelection;
  GalHookTextWindowRect? _savedRect;

  static bool get isSupported =>
      GalHookTextOverlayChannel.supportsCurrentPlatform;

  bool get isVisible => _visible;
  bool get isFollowing => _following;
  bool get isPassThrough => _passThrough;
  bool get isLocked => _locked;
  bool get isSuppressedForSession => _suppressedForSession;
  String? get displayedLineId => _displayedLineId;
  bool get isReplaying => _replaying;

  /// 台词 TTS 设置（设置页读写）。
  GalLineTtsSettings get lineTtsSettings => _ttsSettings;

  /// TTS 正在朗读（含合成中）。
  ValueListenable<bool> get lineTtsSpeaking => _tts.speaking;
  bool get isRecapturing => _session.isRecapturing;
  GalAttachedTextController get attachedText => _attachedText;

  /// BUG-1095：当前台词字号（逻辑 px），与窗口高度无关。
  double get fontSize => _fontSize;

  // ── 样式方案（拍板台 OX0GaMWn7M，模型见 gal_hook_text_style_presets.dart）──────

  /// 设置入口（分组行 / 方案页）在读写样式方案前调：浮窗没启动时接上偏好来源
  /// （[_settingsPrefs]）——只认 `_appModel` 的话「样式方案」页一直是空簿、存方案静默
  /// 丢掉；已接过则什么都不做。
  void attachStylePresetPreferences(PreferencesRepository prefs) {
    _attachedSettingsPrefs ??= prefs;
  }

  GalHookTextStylePresetService? get _stylePresets {
    final GalHookTextStyleStore? injected = _styleStoreOverride;
    if (injected != null) return GalHookTextStylePresetService(injected);
    // 偏好读写被替身接管的宿主（测试）没有真实偏好仓库可落方案簿。
    if (_preferenceReader != null) return null;
    final PreferencesRepository? prefs = _settingsPrefs;
    return prefs == null
        ? null
        : GalHookTextStylePresetService(GalHookTextStylePrefsStore(prefs));
  }

  /// 写方案簿的入口：没有任何偏好来源（既没启动、也没
  /// [attachStylePresetPreferences]）是调用方漏接线，抛 [StateError]，不静默丢。
  GalHookTextStylePresetService get _requireStylePresets =>
      _stylePresets ??
      (throw StateError(
        'galgame text style presets written before preferences were attached',
      ));

  /// 方案簿的现值（设置页列方案用）；还没接上偏好来源时是空簿。
  @override
  GalHookTextStylePresetBook get stylePresetBook =>
      _stylePresets?.book ?? GalHookTextStylePresetBook.empty;

  /// 正在跑的这局游戏在方案簿里的键（启动与附着两条路都认：
  /// [GalHookSessionController.currentCaptureExecutable]）；没有会话 / 反查不出 exe 为 null。
  String? get stylePresetGameKey => _sessionKey == null
      ? null
      : galHookStyleGameKey(_session.currentCaptureExecutable);

  /// 正在跑的这局游戏在库里的名字（方案页告诉用户「会记到哪个游戏头上」）；不在库里时
  /// 是 exe 文件名，没有游戏身份为 null。
  @override
  String? get stylePresetGameLabel {
    final String? exe = stylePresetGameKey == null
        ? null
        : _session.currentCaptureExecutable;
    if (exe == null) return null;
    final String? name = _appModel?.galgameRepo.byExePath(exe)?.displayName;
    if (name != null && name.isNotEmpty) return name;
    return exe.split(RegExp(r'[\\/]')).last;
  }

  /// 方案操作的统一收尾：当前样式被换掉了就让台词窗重读并重推，再通知监听者。
  Future<void> _afterStylePresetChange(bool liveChanged) async {
    if (liveChanged) {
      await applyAppearanceFromPreferences();
      if (_started) await _pushCaptionIdle();
    }
    notifyListeners();
  }

  /// 「平时收起台词」也是方案里的一项，但原生侧它不在 updateStyle 里，另有一条命令：
  /// 换方案后要单独推，否则台词窗要到下次 show 才跟上。
  Future<void> _pushCaptionIdle() => GalHookTextOverlayChannel.setCaptionIdle(
    _readTextIdleMode(),
    motion: _motionEnabled(),
  );

  /// 把当前样式存成新方案并改用它；有游戏在跑时这个游戏记住它。
  @override
  Future<void> saveStylePreset(String name) async {
    final GalHookTextStylePresetService presets = _requireStylePresets;
    await _afterStylePresetChange(
      await presets.saveAsNew(name, gameKey: stylePresetGameKey),
    );
  }

  /// 改用方案 [id]；有游戏在跑时这个游戏记住它。
  @override
  Future<void> activateStylePreset(String id) async {
    final GalHookTextStylePresetService presets = _requireStylePresets;
    await _afterStylePresetChange(
      await presets.activate(id, gameKey: stylePresetGameKey),
    );
  }

  /// 不再使用方案（样式原样留着）；有游戏在跑时同时解除这个游戏的绑定。
  @override
  Future<void> releaseStylePreset() async {
    final GalHookTextStylePresetService presets = _requireStylePresets;
    await _afterStylePresetChange(
      await presets.release(gameKey: stylePresetGameKey),
    );
  }

  @override
  Future<void> renameStylePreset(String id, String name) async {
    await _requireStylePresets.rename(id, name);
    notifyListeners();
  }

  @override
  Future<void> deleteStylePreset(String id) async {
    await _requireStylePresets.delete(id);
    notifyListeners();
  }

  /// 已经按哪一局会话的哪个游戏换过方案（[_syncFromSession] 的记账，每局每个游戏一次）。
  int? _stylePresetSessionKey;
  String? _stylePresetSessionGameKey;

  /// 游戏 [gameKey] 开始：绑过方案就换成它的方案（没绑过的放下使用中的方案），当前
  /// 样式被换掉时重读进内存——本轮同步稍后的 show / 已可见窗口的重推都用新值。
  Future<void> _applyStylePresetForGame(String gameKey) async {
    final GalHookTextStylePresetService? presets = _stylePresets;
    if (presets == null) return;
    if (!await presets.onGameStarted(gameKey)) return;
    _reloadAppearance();
    notifyListeners();
    if (_visible) {
      await _pushStyle();
      await _pushCaptionIdle();
    }
  }

  /// First usable font selected for the managed `gameLookup` target. Imported
  /// files keep their path because the native DirectWrite renderer cannot see
  /// Flutter's process-private font registrations.
  ({String family, String? path})? get fontSelection => _fontSelection;

  /// 试听兜底复位上限：资源原件（OGG/WAV）时长未知时按它把按钮高亮收回，
  /// 与实时台词列表的行内试听同一上限。
  static const int _replayMaxMs = 15000;

  /// 本控制器 [start] 之后读的偏好（AppModel 当前一代已装载的仓库；换代后现取新的）。
  /// 台词 TTS 与游玩时钟的统计历法都经它，不在各处各写一遍 `_appModel!.prefsRepo`。
  PreferencesRepository get _prefs => _appModel!.prefsRepo;

  Future<void> start({required AppModel appModel}) async {
    if (_started || !isSupported) return;
    _started = true;
    _appModel = appModel;
    // 给会话控制器接上 DB：galgame hook 会话据此把游戏时长/字数落 activity_events
    // （首页「游戏」活动的唯一写入方）。惰性解析——flush 时 App 尚未初始化完
    // （或测试替身无 DB）则返回 null 跳过本次落库，不在 start 急切解引用 late 字段。
    _session.attachActivityDatabase(
      () => appModel.isInitialised ? appModel.database : null,
      calendar: () => _prefs.statCalendar,
    );
    // 窗口超分编排器：唯一的注入点。档位**每局重新读**（每游戏各自一档，见下）。
    // Magpie 只从 Fushi 随包归档安装，不持有下载确认 UI。未注入时会话侧全是
    // `?.` 空操作，故这里失败也不致命。
    final MagpieUpscalingService magpie = MagpieUpscalingService(
      modeReader: () => _upscalingModeForCurrentSession(appModel),
    );
    _session.attachMagpieUpscaling(magpie);
    // 每游戏捕获选择记忆（文本线程 / 语音轨 / BGM 排除集）：真值落
    // `galgame_capture_memories` 表，每游戏一行，值是 [GalCaptureMemory] 的 JSON。会话
    // 读记忆是同步热路径，所以启动时整表读进内存（一款游戏一行，量很小），写入同时
    // 落表。会话内 id（source_ptr、native thread_id）跨启动全都会变，能持久化的只有
    // 弱指纹——错恢复可在工作台一键改，且用户一改就同步覆盖记忆，见 session 侧注释。
    final Map<String, String> captureMemories = await appModel.database
        .getAllGalgameCaptureMemories();
    _lookupSurfaces
      ..clear()
      ..addAll(await appModel.database.getAllGalgameLookupSurfaces());
    _session.attachCaptureMemory(
      load: (String gameKey) {
        final String? stored = captureMemories[gameKey];
        if (stored == null || stored.isEmpty) {
          return const GalCaptureMemory();
        }
        try {
          final Object? decoded = jsonDecode(stored);
          if (decoded is Map) {
            return GalCaptureMemory.fromJson(decoded.cast<Object?, Object?>());
          }
        } catch (_) {}
        return const GalCaptureMemory();
      },
      save: (String gameKey, GalCaptureMemory memory) {
        final String json = jsonEncode(memory.toJson());
        captureMemories[gameKey] = json;
        unawaited(appModel.database.setGalgameCaptureMemory(gameKey, json));
      },
    );
    // 启动期对账：上次崩溃 / 被任务管理器结束时，退出清理根本没跑过，配置里会留着
    // `autoScale=Fullscreen` 的 `Fushi: ` profile（外加可能还活着的 Magpie 进程）。
    // 不对账 = 用户下次不经 Fushi 双击游戏也被自动全屏超分。fire-and-forget：它自身
    // 不抛，且没孤儿时是一次读文件的零成本早退。
    unawaited(magpie.reconcileOrphansOnStartup());
    _loadPreferences(appModel);
    _ttsSettings = GalLineTtsSettings.decode(
      _readPreference(kGalLineTtsSettingsPrefKey, ''),
    );
    _ttsSettingsLoaded = true;
    _tts.lastError.addListener(_onTtsError);
    await _ingameLookup.start(
      appModel: appModel,
      miningResolver: _ingameMiningHandlerFor,
      advancedMiningResolver: _ingameAdvancedMiningHandlerFor,
      preferenceReader: _preferenceReader,
    );
    GalHookTextOverlayChannel.setEventHandlers(
      onLookupText: _onLookupText,
      onToggleFollow: toggleFollowing,
      onTogglePassThrough: togglePassThrough,
      onToggleTransparency: toggleTransparency,
      onOpenWorkbench: openWorkbench,
      onToggleOcrPause: toggleOcrPaused,
      onAdjustOcrRegion: adjustOcrRegion,
      onCopyLine: copyCurrentLine,
      onClose: closeForCurrentSession,
      onOverlayDestroyed: _onOverlayDestroyed,
      onReplayVoice: replayCurrentLine,
      onRecaptureVoice: recaptureCurrentLine,
      onSpeakLine: speakCurrentLine,
      onToggleAutoSpeak: toggleAutoSpeak,
      onLockChanged: _onLockChanged,
      onPassThroughChanged: _onPassThroughChanged,
      onBoundsChanged: _onBoundsChanged,
      // 游戏内查词：hook 报命中 / 转发卡片内输入，两条都直通编排器，本控制器不解释。
      onGalLookupHit: _ingameLookup.handleHit,
      onGalLookupInput: _ingameLookup.handleInput,
      // attached surface 复用同一个 MethodChannel listener；子控制器只收类型化事件，
      // 不自行 setMethodCallHandler，也不订阅第二条 session listener。
      onAttachedLookupText: _attachedText.handleLookupText,
      onAttachedSurfaceStateChanged: _attachedText.handleSurfaceStateChanged,
      onAttachedCalibrationCommitted: _attachedText.handleCalibrationCommitted,
      onAttachedCalibrationCancelled: _attachedText.handleCalibrationCancelled,
      // 查词准入（v19）：与开关正交，runner 在会话在的时候一直报。设置页据此决定
      // 「游戏内查词」那一行灰不灰、说什么。
      onGalLookupAdmission: _ingameLookup.handleAdmission,
    );
    _attachedRoutingKey = _currentAttachedRoutingKey;
    _lastAttachedStateDiagnostic = null;
    _sessionSyncIdentity = _currentSessionSyncIdentity;
    _attachedText.addListener(_onAttachedRoutingChanged);
    _session.addListener(_scheduleSessionSync);
    // 上一轮 stop 若在拆解中途异常退出，这张单子可能还挂着；新一轮不继承旧债。
    _lookupRetirementPending = false;
    _scheduleSync();
  }

  @visibleForTesting
  Future<void> stopForTesting() async {
    if (!_started) return;
    _started = false;
    _syncRevision++;
    _syncRetryTimer?.cancel();
    _syncRetryTimer = null;
    _syncRetryAttempt = 0;
    _session.removeListener(_scheduleSessionSync);
    _attachedText.removeListener(_onAttachedRoutingChanged);
    _tts.lastError.removeListener(_onTtsError);
    _tts.stop();
    GalHookTextOverlayChannel.clearEventHandlers();
    await _attachedText.detach();
    // 停机拆解是一串**互不依赖**的边，必须每条都走到：原来是裸串联，
    // setProviderAdmission 的严格退役一抛（截图静默窗内 requireNativeAck 没有
    // 成功路径），后面的 geometry disable / setSessionActive / hide / 状态复位
    // 就整段被跳过，浮窗留在屏上、镜像停在 true。逐条吞异常——这里已经在停机
    // 路径上，原始异常没有任何人能处置。
    await _setProviderAdmissionIsolated(false);
    for (final Future<void> Function() edge in <Future<void> Function()>[
      () => _ingameLookup.setGeometryAdmission(
        GalLookupGeometryAdmissionMode.disabled,
        attachedReady: false,
      ),
      () => _ingameLookup.setSessionActive(false),
      GalHookTextOverlayChannel.hide,
    ]) {
      try {
        await edge();
      } catch (error, stackTrace) {
        glog('gal-overlay: stop teardown edge EXCEPTION $error\n$stackTrace');
      }
    }
    _visible = false;
  }

  /// 本局游戏的窗口超分档位（BUG-1191）。
  ///
  /// 身份取的是**本次会话的启动 exe 全路径**——这正是 galgame 库那一行的 `exePath`，
  /// 也是用户在库里右键改档时改的那一行，两边同一个真值、不会漂。
  ///
  /// 三条边界都落到「关闭」（裁决本身是纯函数 [resolveSessionUpscalingMode]）：
  /// ① 窗口附着捕获（没走启动路径）→ `launchExe` 为空 → 没有稳定游戏身份，不猜；
  /// ② 游戏不在库里（用户从别处拉起的）→ 没有那一行可读。
  /// 任何一条都不该替用户默默打开一个吃 GPU 的东西。会话只在 [start]（初始化完成后）
  /// 之后起。
  MagpieUpscalingMode _upscalingModeForCurrentSession(AppModel appModel) {
    final String? exe = _session.state.launchExe;
    final GalgameEntry? game = (exe == null || exe.isEmpty)
        ? null
        : appModel.galgameRepo.byExePath(exe);
    return resolveSessionUpscalingMode(
      launchExe: exe,
      storedModeKey: game?.upscalingMode,
    );
  }

  void _loadPreferences(AppModel appModel) {
    final Object? storedOpacity = _readPreference(
      _opacityPreferenceKey,
      _defaultOpacity,
    );
    final double stored = storedOpacity is num
        ? storedOpacity.toDouble()
        : _defaultOpacity;
    _opacity = stored.clamp(0.0, 1.0);
    if (_opacity > 0) _lastNonZeroOpacity = _opacity;
    _readAppearancePreferences();
    _fontSelection = _readFontSelection();
    final Object? storedRect = _readPreference(_rectPreferenceKey, '');
    final String encoded = storedRect is String ? storedRect : '';
    if (encoded.isEmpty) return;
    try {
      final Object? decoded = jsonDecode(encoded);
      if (decoded is Map) {
        _savedRect = GalHookTextWindowRect.fromMap(
          decoded.cast<Object?, Object?>(),
        );
      }
    } catch (_) {
      _savedRect = null;
    }
  }

  @rawPrefAccess
  Object? _readPreference(String key, Object? fallback) {
    final GalHookPreferenceReader? reader = _preferenceReader;
    if (reader != null) return reader(key, defaultValue: fallback);
    return _appModel?.prefsRepo.getPref(key, defaultValue: fallback) ??
        fallback;
  }

  /// 每个游戏的查词浮层方案（`galgame_lookup_surfaces`，键 = 规范化 exe 路径）：附着
  /// 控制器同步读，所以启动时整表读进内存（一款游戏一行），写入同时落表。
  final Map<String, String> _lookupSurfaces = <String, String>{};

  Object? _readAttachedProfile(String exeKey) {
    final GalHookPreferenceReader? reader = _preferenceReader;
    if (reader != null) return reader(exeKey, defaultValue: '');
    return _lookupSurfaces[exeKey] ?? '';
  }

  /// 写一个游戏的方案；空串 / null = 删掉。
  Future<void> _writeAttachedProfile(String exeKey, Object? value) async {
    final GalHookPreferenceWriter? writer = _preferenceWriter;
    if (writer != null) {
      await writer(exeKey, value);
      return;
    }
    final String? json = value is String && value.isNotEmpty ? value : null;
    if (json == null) {
      _lookupSurfaces.remove(exeKey);
    } else {
      _lookupSurfaces[exeKey] = json;
    }
    await _appModel?.database.setGalgameLookupSurface(exeKey, json);
  }

  GalLookupTextLayoutV1 _attachedLayoutFor(
    GalLookupReferenceClientV1 referenceClient,
  ) {
    final double height = referenceClient.heightPx.toDouble();
    return GalLookupTextLayoutV1(
      fontFamily: _fontSelection?.family ?? '',
      fontSizePerClientHeight: _fontSize / height,
      letterSpacingPerClientHeight: _letterSpacing / height,
      lineHeight: _lineHeight,
      textAlign: _textAlignment,
      verticalAlign: _verticalAlignment,
      paddingPerClientHeight: _textPadding / height,
    );
  }

  @rawPrefAccess
  double _readDouble(
    String key, {
    required double fallback,
    required double min,
    required double max,
  }) {
    final Object? stored = _readPreference(key, fallback);
    final double value = stored is num ? stored.toDouble() : fallback;
    return value.clamp(min, max);
  }

  @rawPrefAccess
  int _readColor(String key, int fallback) {
    final Object? stored = _readPreference(key, fallback);
    return ((stored is num ? stored.toInt() : fallback) & 0xFFFFFFFF).toInt();
  }

  void _readAppearancePreferences() {
    _fontSize = _readFontSizePreference();
    _letterSpacing = _readDouble(
      _letterSpacingPreferenceKey,
      fallback: PreferencesRepository.galHookTextLetterSpacingDefault,
      min: PreferencesRepository.galHookTextLetterSpacingMin,
      max: PreferencesRepository.galHookTextLetterSpacingMax,
    );
    _lineHeight = _readDouble(
      _lineHeightPreferenceKey,
      fallback: PreferencesRepository.galHookTextLineHeightDefault,
      min: PreferencesRepository.galHookTextLineHeightMin,
      max: PreferencesRepository.galHookTextLineHeightMax,
    );
    _continuationIndent = _readDouble(
      _continuationIndentPreferenceKey,
      fallback: PreferencesRepository.galHookTextContinuationIndentDefault,
      min: PreferencesRepository.galHookTextContinuationIndentMin,
      max: PreferencesRepository.galHookTextContinuationIndentMax,
    );
    _bold = _readPreference(_boldPreferenceKey, true) == true;
    _textAlignment =
        _readPreference(_alignmentPreferenceKey, 'center') == 'left'
        ? 'left'
        : 'center';
    _verticalAlignment =
        _readPreference(_verticalAlignmentPreferenceKey, 'center') == 'top'
        ? 'top'
        : 'center';
    _verticalText =
        _readPreference(
          _directionPreferenceKey,
          PreferencesRepository.galHookTextDirectionHorizontal,
        ) ==
        PreferencesRepository.galHookTextDirectionVerticalRl;
    _textColor = _readColor(
      _textColorPreferenceKey,
      PreferencesRepository.galHookTextColorDefault,
    );
    _backgroundBaseColor = _readColor(
      _backgroundColorPreferenceKey,
      PreferencesRepository.galHookTextBackgroundColorDefault,
    );
    _outlineColor = _readColor(
      _outlineColorPreferenceKey,
      PreferencesRepository.galHookTextOutlineColorDefault,
    );
    _outlineWidth = _readDouble(
      _outlineWidthPreferenceKey,
      fallback: PreferencesRepository.galHookTextOutlineWidthDefault,
      min: PreferencesRepository.galHookTextOutlineWidthMin,
      max: PreferencesRepository.galHookTextOutlineWidthMax,
    );
    _textPadding = _readDouble(
      _paddingPreferenceKey,
      fallback: PreferencesRepository.galHookTextPaddingDefault,
      min: PreferencesRepository.galHookTextPaddingMin,
      max: PreferencesRepository.galHookTextPaddingMax,
    );
    _cornerRadius = _readDouble(
      _cornerRadiusPreferenceKey,
      fallback: PreferencesRepository.galHookTextCornerRadiusDefault,
      min: PreferencesRepository.galHookTextCornerRadiusMin,
      max: PreferencesRepository.galHookTextCornerRadiusMax,
    );
  }

  /// BUG-1095：读台词字号偏好（逻辑 px）。范围钳位与默认值的唯一真值在
  /// [PreferencesRepository]；这里只负责取值并按同一区间收敛脏数据。
  double _readFontSizePreference() {
    const double fallback = PreferencesRepository.galHookTextFontSizeDefault;
    final AppModel? model = _appModel;
    final Object? stored = _preferenceReader != null
        ? _preferenceReader(_fontSizePreferenceKey, defaultValue: fallback)
        : model?.prefsRepo.getPref(
            _fontSizePreferenceKey,
            defaultValue: fallback,
          );
    final double value = stored is num ? stored.toDouble() : fallback;
    return value.clamp(
      PreferencesRepository.galHookTextFontSizeMin,
      PreferencesRepository.galHookTextFontSizeMax,
    );
  }

  ({String family, String? path})? _readFontSelection() {
    final AppModel? model = _appModel;
    final ReaderSettings? settings = ReaderFushiSource.readerSettings;
    if (model == null || settings == null) return null;
    return AppFontLoader.resolveForNativeOverlay(
      settings.gameLookupFonts,
      allowedDirectories: <String>[
        AppStorageArea.customFonts.pathUnder(model.appDirectory.path),
      ],
    );
  }

  void _scheduleSync({bool resetRetryBackoff = true}) {
    if (!_started) return;
    if (resetRetryBackoff) {
      _syncRetryTimer?.cancel();
      _syncRetryTimer = null;
      _syncRetryAttempt = 0;
    }
    _syncRevision++;
    _queueSync();
  }

  void _scheduleSessionSync() {
    if (!_started) return;
    final String nextIdentity = _currentSessionSyncIdentity;
    if (nextIdentity != _sessionSyncIdentity) {
      _sessionSyncIdentity = nextIdentity;
      _syncRetryTimer?.cancel();
      _syncRetryTimer = null;
      _syncRetryAttempt = 0;
      _syncRevision++;
    }
    // Line/audio snapshots are intentionally coalesced without invalidating
    // the lifecycle round. Otherwise a chatty text hook can keep cancelling a
    // slower attached inspection before lookup_enabled is ever reconciled.
    _queueSync();
  }

  void _queueSync() {
    _syncAgain = true;
    if (_syncing) return;
    _syncing = true;
    unawaited(_drainSync());
  }

  void _scheduleSyncRetry() {
    if (!_started || _syncRetryTimer?.isActive == true) return;
    final int shift = _syncRetryAttempt > 4 ? 4 : _syncRetryAttempt;
    final Duration delay = Duration(milliseconds: 500 * (1 << shift));
    _syncRetryAttempt++;
    _syncRetryTimer = Timer(delay, () {
      _syncRetryTimer = null;
      _scheduleSync(resetRetryBackoff: false);
    });
  }

  void _clearSyncRetry() {
    _syncRetryTimer?.cancel();
    _syncRetryTimer = null;
    _syncRetryAttempt = 0;
  }

  String get _currentSessionSyncIdentity {
    final GalHookSessionState state = _session.state;
    return '${state.sessionStartedAt?.microsecondsSinceEpoch}:'
        '${state.phase.index}:${state.externalWindowMode}:'
        '${state.gamePid}:${state.boundWindow?.pid}:'
        '${state.boundWindow?.hwnd}:${state.launchExe}:'
        // DOM 源换代（连上 / 断开 / 重连）是查词几何的生命周期边。
        '${identityHashCode(_session.measuredTextFeed)}';
  }

  String get _currentAttachedRoutingKey =>
      '${(_attachedText.profile?.mode ?? GalLookupSurfaceMode.auto).wireName}:'
      '${_attachedText.status.name}:'
      '${_attachedText.attachedProviderClaimed}:'
      '${_attachedText.forceAttachedProvider}';

  void _onAttachedRoutingChanged() {
    final String next = _currentAttachedRoutingKey;
    if (next == _attachedRoutingKey) return;
    _attachedRoutingKey = next;
    // Child status/claim notifications are outputs of the current lifecycle
    // round, not a new session identity. Invalidating [_syncRevision] here
    // makes the in-flight inspect call fail its own `stillCurrent` guard as
    // soon as it publishes `resolvingTarget`. Coalesce one follow-up pass in
    // the same revision; real preference/session edges still use
    // [_scheduleSync] and invalidate stale work explicitly.
    _queueSync();
  }

  bool _nativeProviderAdmitted(
    GalLookupSurfaceMode mode,
    GalAttachedTextStatus status,
  ) {
    switch (mode) {
      case GalLookupSurfaceMode.off:
      case GalLookupSurfaceMode.attachedOnly:
        return false;
      case GalLookupSurfaceMode.nativeOnly:
      case GalLookupSurfaceMode.auto:
        // activeNative is assigned only after kind/id/status coherence and the
        // verified-or-per-exe-risk shield gate both pass. Pending, calibration,
        // risk and fault states therefore fail closed instead of accepting a
        // native hit merely because no attached box is currently visible.
        return status == GalAttachedTextStatus.activeNative;
    }
  }

  static GalLookupGeometryAdmissionMode _geometryAdmissionMode(
    GalLookupSurfaceMode mode, {
    required bool forceAttached,
  }) {
    if (forceAttached) return GalLookupGeometryAdmissionMode.attachedOnly;
    return switch (mode) {
      GalLookupSurfaceMode.off => GalLookupGeometryAdmissionMode.disabled,
      GalLookupSurfaceMode.auto => GalLookupGeometryAdmissionMode.auto,
      GalLookupSurfaceMode.nativeOnly =>
        GalLookupGeometryAdmissionMode.nativeOnly,
      GalLookupSurfaceMode.attachedOnly =>
        GalLookupGeometryAdmissionMode.attachedOnly,
    };
  }

  Future<void> _beforeAttachedActivation(
    GalLookupSurfaceMode profileMode, {
    required bool forceAttached,
  }) async {
    // setProviderAdmission(false) first publishes the native deny generation,
    // then retires the Dart route. The registry itself waits for down/up/tail;
    // the runner will not publish attached boxes until kind=4/id=11 is active.
    await _ingameLookup.setProviderAdmission(false);
    final GalLookupCallResult? result = await _setGeometryAdmissionBounded(
      _geometryAdmissionMode(profileMode, forceAttached: forceAttached),
      attachedReady: true,
      stage: 'attached-handoff',
    );
    if (result == null) {
      throw StateError('geometry_admission_unavailable');
    }
    // not_open still persists the desired control in VoiceHookReader and is
    // replayed when the mapping arrives. Other failures are permanent for the
    // current surface attempt and must fail closed.
    if (result.error == 'not_open') return;
    if (!_hasExplicitGeometryAck(result)) {
      throw StateError(result.error ?? 'geometry_admission_rejected');
    }
  }

  Future<GalLookupCallResult?> _setGeometryAdmissionBounded(
    GalLookupGeometryAdmissionMode mode, {
    required bool attachedReady,
    required String stage,
    bool Function()? stillCurrent,
  }) async {
    final request = (mode: mode, attachedReady: attachedReady);
    _geometrySyncDesiredRequest = request;
    final Future<GalLookupCallResult>? active = _geometrySyncInFlight;
    if (active != null) {
      _geometrySyncNeedsReconcile = true;
      _scheduleSyncRetry();
      return null;
    }

    final Future<GalLookupCallResult> operation = _ingameLookup
        .setGeometryAdmission(
          mode,
          attachedReady: attachedReady,
          stillCurrent: () =>
              _started &&
              _geometrySyncDesiredRequest == request &&
              (stillCurrent == null || stillCurrent()),
        );
    _geometrySyncInFlight = operation;
    _geometrySyncNeedsReconcile = false;
    unawaited(
      operation.then<void>(
        (_) => _completeGeometrySync(operation, request),
        onError: (Object error, StackTrace stackTrace) {
          _completeGeometrySync(operation, request);
        },
      ),
    );
    try {
      final GalLookupCallResult result = await operation.timeout(
        _geometryAdmissionTimeout,
      );
      if (_geometrySyncDesiredRequest != request ||
          (stillCurrent != null && !stillCurrent())) {
        return null;
      }
      return result;
    } on TimeoutException {
      if (identical(_geometrySyncInFlight, operation)) {
        _geometrySyncNeedsReconcile = true;
      }
      glog(
        'gal-ingame: geometryAdmission stage=$stage mode=${mode.name} '
        'geometryAdmission stage=$stage timed out; provider remains closed',
      );
    } catch (error, stackTrace) {
      glog(
        'gal-ingame: geometryAdmission stage=$stage mode=${mode.name} '
        'geometryAdmission stage=$stage EXCEPTION $error\n$stackTrace',
      );
    }
    return null;
  }

  void _completeGeometrySync(
    Future<GalLookupCallResult> operation,
    ({GalLookupGeometryAdmissionMode mode, bool attachedReady}) request,
  ) {
    if (!identical(_geometrySyncInFlight, operation)) return;
    final bool reconcile =
        _geometrySyncNeedsReconcile || _geometrySyncDesiredRequest != request;
    _geometrySyncInFlight = null;
    _geometrySyncNeedsReconcile = false;
    if (reconcile && _started) _scheduleSync();
  }

  Future<bool> _syncAttachedBounded({
    required bool active,
    required int? sessionEpoch,
    required int targetPid,
    required int targetHwnd,
    required String? sourceText,
    required String? launchExePath,
    required bool inspectOnly,
    required int syncRevision,
    required GalMeasuredTextFeed? measuredFeed,
  }) async {
    final request = (
      active: active,
      sessionEpoch: sessionEpoch,
      targetPid: targetPid,
      targetHwnd: targetHwnd,
      sourceText: sourceText ?? '',
      launchExePath: launchExePath ?? '',
      inspectOnly: inspectOnly,
      measuredFeed: measuredFeed,
    );
    _attachedSyncDesiredRequest = request;
    final Future<void>? activeOperation = _attachedSyncInFlight;
    if (activeOperation != null) {
      _attachedSyncNeedsReconcile = true;
      _scheduleSyncRetry();
      return false;
    }

    final Future<void> operation = _attachedText.syncSession(
      active: active,
      sessionEpoch: sessionEpoch,
      targetPid: targetPid,
      targetHwnd: targetHwnd,
      sourceText: sourceText,
      launchExePath: launchExePath,
      inspectOnly: inspectOnly,
      measuredFeed: measuredFeed,
      stillCurrent: () =>
          _started &&
          _attachedSyncDesiredRequest == request &&
          _isSyncSnapshotCurrent(syncRevision, sessionEpoch),
    );
    _attachedSyncInFlight = operation;
    _attachedSyncNeedsReconcile = false;
    unawaited(
      operation.then<void>(
        (_) => _completeAttachedSync(operation, request),
        onError: (Object error, StackTrace stackTrace) {
          _completeAttachedSync(operation, request);
        },
      ),
    );
    try {
      await operation.timeout(_attachedSyncTimeout);
      return _attachedSyncDesiredRequest == request &&
          _isSyncSnapshotCurrent(syncRevision, sessionEpoch);
    } on TimeoutException {
      if (identical(_attachedSyncInFlight, operation)) {
        _attachedSyncNeedsReconcile = true;
      }
      glog(
        'gal-attached: syncSession timed out; the single in-flight operation '
        'will trigger current-state reconciliation when it completes',
      );
    } catch (error, stackTrace) {
      glog('gal-attached: syncSession EXCEPTION $error\n$stackTrace');
    }
    _scheduleSyncRetry();
    return false;
  }

  void _completeAttachedSync(
    Future<void> operation,
    ({
      bool active,
      int? sessionEpoch,
      int targetPid,
      int targetHwnd,
      String sourceText,
      String launchExePath,
      bool inspectOnly,
      GalMeasuredTextFeed? measuredFeed,
    })
    request,
  ) {
    if (!identical(_attachedSyncInFlight, operation)) return;
    final bool reconcile =
        _attachedSyncNeedsReconcile || _attachedSyncDesiredRequest != request;
    _attachedSyncInFlight = null;
    _attachedSyncNeedsReconcile = false;
    if (reconcile && _started) _scheduleSync();
  }

  Future<bool> _setLookupSessionActiveIsolated(
    bool active, {
    bool Function()? stillCurrent,
  }) async {
    try {
      final bool applied = await _ingameLookup.setSessionActive(
        active,
        stillCurrent: stillCurrent,
      );
      if (!applied) return false;
      final bool acknowledged = _ingameLookup.runtimeEnabledAcknowledged;
      if (!acknowledged) {
        glog(
          'gal-ingame: sessionActive=$active completed without matching '
          'native acknowledgement',
        );
        _scheduleSyncRetry();
      }
      return acknowledged;
    } on Exception catch (error, stackTrace) {
      // The controller records the desired lifecycle edge before awaiting the
      // platform reply, so a later central sync can retry it. A transient
      // channel failure must not also suppress the independent text overlay.
      glog('gal-ingame: sessionActive=$active EXCEPTION $error\n$stackTrace');
      _scheduleSyncRetry();
      return false;
    }
  }

  Future<bool> _setProviderAdmissionIsolated(
    bool admitted, {
    bool Function()? stillCurrent,
  }) async {
    try {
      return await _ingameLookup.setProviderAdmission(
        admitted,
        stillCurrent: stillCurrent,
      );
    } on Exception catch (error, stackTrace) {
      // setProviderAdmission closes its local gate before retiring an existing
      // route. The caller must not cross a provider/session handoff after a
      // failed retirement; a later sync can retry the same false edge.
      glog(
        'gal-ingame: providerAdmission=$admitted EXCEPTION '
        '$error\n$stackTrace',
      );
      _scheduleSyncRetry();
      return false;
    }
  }

  bool _isSyncSnapshotCurrent(int revision, int? sessionKey) {
    if (!_started || revision != _syncRevision) return false;
    return _session.state.sessionStartedAt?.microsecondsSinceEpoch ==
        sessionKey;
  }

  static bool _hasExplicitGeometryAck(GalLookupCallResult? result) {
    return result != null && result.ok && result.requestSeq > 0;
  }

  Future<void> _drainSync() async {
    try {
      while (_syncAgain) {
        _syncAgain = false;
        await _syncFromSession();
      }
    } finally {
      _syncing = false;
    }
  }

  Future<void> _syncFromSession() async {
    // stopForTesting 之后已经排队的那一轮不该再跑：它会重新置位
    // `_lookupRetirementPending`、再往 native 打一次退役，最后才在快照检查处退出。
    if (!_started) return;
    final int syncRevision = _syncRevision;
    final GalHookSessionState state = _session.state;
    final int? nextSessionKey = state.sessionStartedAt?.microsecondsSinceEpoch;
    final bool sessionIdentityChanged = nextSessionKey != _sessionKey;
    final bool newSession = nextSessionKey != null && sessionIdentityChanged;

    if (sessionIdentityChanged) {
      // Advance the route namespace before touching the old card. The Reader
      // may already expose the replacement mapping for an active -> active
      // edge, so an old hit sequence is no longer safe to send.
      _ingameLookup.setSessionEpoch(nextSessionKey);
      _lookupRetirementPending = true;
    }
    if (_lookupRetirementPending) {
      // A provider route belongs to exactly one launch epoch, so the old route
      // must be retired before a new one may be armed. But retirement is a
      // *lookup* obligation: it must not also suppress the independent text
      // overlay — the exact rule this file already states on
      // [_setLookupSessionActiveIsolated]. 这三步以前是 `return`，而它们全部位于
      // 本函数末尾台词浮窗 updateText/show 之前：换局时 runner 只要没给明确 ack
      // （空回执、control_rejected 等），`_sessionKey` 就永不提交，整局游戏一个字
      // 都不显示，只有 0.5→8s 指数退避在空转。
      //
      // 改成记账：失败保留 [_lookupRetirementPending] 并排一次重试，后续 sync 按
      // 这张单子继续退役（不能再依赖 `sessionIdentityChanged`——`_sessionKey` 已经
      // 提交，那条边被消费掉了），本轮只把查词侧整体按下，浮窗照常跑。
      final bool providerClosed = await _setProviderAdmissionIsolated(false);
      if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
      final bool runtimeClosed =
          providerClosed && await _setLookupSessionActiveIsolated(false);
      if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
      GalLookupCallResult? disabledGeometry;
      if (runtimeClosed) {
        disabledGeometry = await _setGeometryAdmissionBounded(
          GalLookupGeometryAdmissionMode.disabled,
          attachedReady: false,
          stage: 'session-rollover',
          stillCurrent: () =>
              _isSyncSnapshotCurrent(syncRevision, nextSessionKey),
        );
        if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
      }
      // not_open 仍会把期望值存进 VoiceHookReader 并replay 进替换 mapping，算退役成功。
      _lookupRetirementPending =
          !runtimeClosed ||
          (disabledGeometry?.error != 'not_open' &&
              !_hasExplicitGeometryAck(disabledGeometry));
      if (_lookupRetirementPending) _scheduleSyncRetry();
    }

    if (newSession) {
      _suppressedForSession = false;
      _following = true;
      _passThrough = false;
      _locked = false;
      _displayedLineId = null;
      _displayedLineText = null;
      _ingameLatestLineId = null;
      _ingameLatestLineText = null;
      // 新会话：上一局的 TTS 与试听计时不能留到新浮窗上。
      _tts.stop();
      _replayResetTimer?.cancel();
      _replayResetTimer = null;
      _replaying = false;
      try {
        await GalHookTextOverlayChannel.setFollowing(true);
        if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
        await GalHookTextOverlayChannel.setPassThrough(false);
        if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
        await GalHookTextOverlayChannel.setLocked(false);
        if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
        // BUG-1981 家族（develop）：每局会话开始对账一次 `_visible` 与 native 的真实窗口
        // 状态。正常路径是 native 推 `overlayDestroyed`（见 [_onOverlayDestroyed]），这条
        // 兜底只覆盖「Dart 侧还没挂上 handler」的时间窗（热重启 / stopForTesting 后
        // 重新 start / App 启动时会话已在跑）。它也是一条会话重置边，失败同样得让
        // 本轮可重试，所以收在 try 内、在 `_sessionKey` 提交之前。
        await _reconcileVisibilityWithNative();
      } catch (error, stackTrace) {
        glog('gal-overlay: session reset EXCEPTION $error\n$stackTrace');
        _scheduleSyncRetry();
        return;
      }
      if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
      // Commit only after old-provider retirement and all overlay reset edges
      // succeeded. Otherwise a transient platform failure remains retryable.
      _sessionKey = nextSessionKey;
      notifyListeners();
    } else if (sessionIdentityChanged) {
      _sessionKey = nextSessionKey;
    }

    // 样式方案：这局游戏的身份一确定就换成它的方案，排在下面的 show / 重推之前。
    // 不挂在「新会话」那条边上——附着路径先置 sessionStartedAt、再异步反查 exe，
    // 新会话那一轮同步里游戏身份可能还没出来；所以按（会话, 游戏）记账，每轮对一次。
    if (nextSessionKey != null) {
      final String? gameKey = galHookStyleGameKey(
        _session.currentCaptureExecutable,
      );
      if (gameKey != null &&
          (_stylePresetSessionKey != nextSessionKey ||
              _stylePresetSessionGameKey != gameKey)) {
        await _applyStylePresetForGame(gameKey);
        if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
        _stylePresetSessionKey = nextSessionKey;
        _stylePresetSessionGameKey = gameKey;
      }
    }

    final bool active =
        state.externalWindowMode &&
        nextSessionKey != null &&
        state.phase != GalHookSessionPhase.idle &&
        state.phase != GalHookSessionPhase.stopping &&
        state.phase != GalHookSessionPhase.error;
    final List<TexthookerLineEntry> lines = active
        ? _session.selectedSessionLines
        : const <TexthookerLineEntry>[];
    // v1 attached geometry deliberately excludes ruby. The selected line's
    // plain text has already had ruby markup removed, but its baseline no
    // longer proves the same glyph boxes as the game's two-level rendering.
    // Feed no source at all so the child withdraws every old hit box instead
    // of guessing a clickable layout.
    final TexthookerLineEntry? latestAttachedLine = lines.isEmpty
        ? null
        : lines.last;
    final String? attachedSourceText =
        latestAttachedLine == null || latestAttachedLine.rubySpans.isNotEmpty
        ? null
        : latestAttachedLine.text;
    final int targetPid = state.gamePid ?? state.boundWindow?.pid ?? 0;
    final int targetHwnd = state.boundWindow?.hwnd ?? 0;
    // 与 KiriKiri surface 一样，attached surface 跟会话而不是浮窗可见性走；但它不
    // 新增 listener，只消费这次 central sync 的不可变快照。
    final bool lookupPreferenceEnabled =
        _readPreference(
          GalIngameLookupController.enabledPreferenceKey,
          PreferencesRepository.galIngameLookupEnabledDefault,
        ) ==
        true;
    // 退役未完成时本轮一律不武装新 route：旧 route 还活着，新的绝不能叠上去。
    final bool lookupActive =
        active && lookupPreferenceEnabled && !_lookupRetirementPending;

    // Phase 1 only resolves the executable/profile. lookup_enabled and geometry
    // are still false here, so a persisted off profile can never pulse the
    // native input shield while inspection is in flight.
    final bool profileSynchronized = await _syncAttachedBounded(
      active: lookupActive,
      sessionEpoch: nextSessionKey,
      targetPid: targetPid,
      targetHwnd: targetHwnd,
      sourceText: attachedSourceText,
      // Launch sessions are keyed by the executable the user selected even
      // when an engine replaces itself with a child process. Attach sessions
      // leave this null so the runner resolves the PID's absolute image path.
      launchExePath: state.launchExe,
      inspectOnly: true,
      syncRevision: syncRevision,
      // 有实测数据源（TyranoScript DOM / OCR 游戏模式）时 attached surface 走实测排版路线
      // （不要校准 profile）。
      measuredFeed: _session.measuredTextFeed,
    );
    if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;

    final GalLookupSurfaceMode lookupMode =
        _attachedText.profile?.mode ?? GalLookupSurfaceMode.auto;
    final bool preActivationForceAttached =
        profileSynchronized && _attachedText.forceAttachedProvider;
    final bool lookupSurfaceActive =
        lookupActive &&
        profileSynchronized &&
        (lookupMode != GalLookupSurfaceMode.off || preActivationForceAttached);

    bool stillCurrent() => _isSyncSnapshotCurrent(syncRevision, nextSessionKey);
    final bool sessionPushSucceeded = await _setLookupSessionActiveIsolated(
      lookupSurfaceActive,
      stillCurrent: lookupSurfaceActive ? stillCurrent : null,
    );
    if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;

    // Phase 2 may claim/configure a provider only after the resolved mode has
    // made the runtime decision above. In off mode it merely finalizes the
    // child's disabled status without ever opening lookup_enabled.
    final bool attachedSynchronized =
        profileSynchronized &&
        await _syncAttachedBounded(
          active: lookupActive,
          sessionEpoch: nextSessionKey,
          targetPid: targetPid,
          targetHwnd: targetHwnd,
          sourceText: attachedSourceText,
          launchExePath: state.launchExe,
          inspectOnly: false,
          syncRevision: syncRevision,
          measuredFeed: _session.measuredTextFeed,
        );
    if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
    final bool forceAttached =
        attachedSynchronized && _attachedText.forceAttachedProvider;

    final bool attachedReady =
        lookupSurfaceActive && _attachedText.attachedProviderClaimed;
    // BUG-2142 复验用：`attachedReady` 是两个输入的合取，只记结论就分不清是「宿主没
    // 认领」还是「查词面整体没武装」——真机上这两种情况的排障方向完全相反。
    final String diagnostic =
        'gal-overlay: attachedReady=$attachedReady '
        'lookupSurfaceActive=$lookupSurfaceActive '
        'claimed=${_attachedText.attachedProviderClaimed} '
        'lookupActive=$lookupActive profileSynchronized=$profileSynchronized '
        'attachedSynchronized=$attachedSynchronized '
        'mode=${lookupMode.wireName} status=${_attachedText.status.name}/'
        '${_attachedText.statusReason}';
    if (_lastAttachedStateDiagnostic != diagnostic) {
      _lastAttachedStateDiagnostic = diagnostic;
      glog(diagnostic);
    }
    final bool nativeProviderDesired =
        sessionPushSucceeded &&
        lookupSurfaceActive &&
        !forceAttached &&
        _nativeProviderAdmitted(lookupMode, _attachedText.status);
    // The Dart route must be ready before native input is armed. Opening this
    // local gate has no platform await; the v21 flag below is the final edge
    // that can actually consume a game click. On exclusion the order is the
    // reverse: close/retire the route first, then clear the native input flag.
    final bool providerUpdated = await _setProviderAdmissionIsolated(
      nativeProviderDesired,
      stillCurrent: nativeProviderDesired ? stillCurrent : null,
    );
    if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
    // 与换局退役同一条纪律：查词这一侧的任何一步失败只记账 + 重试，绝不 return
    // 把下面的台词浮窗一起带走。`providerUpdated` 为假时本地 route 门本来就没被
    // 打开（[GalIngameLookupController.setProviderAdmission] 只在成功路径上置位），
    // 所以跳过下面这段几何武装不会留下半开状态。
    bool geometryAcknowledged = false;
    bool providerRetireFailed = false;
    if (providerUpdated) {
      // Keep native geometry discovery alive while risk acceptance is pending:
      // the injected provider must be able to reach Ready before Dart can
      // report that the current executable supports native lookup. Click
      // consumption is a distinct v21 flag and stays false until
      // [_nativeProviderAdmitted] has passed the profile/risk gate. Attached
      // ownership remains independent.
      final GalLookupGeometryAdmissionMode geometryMode = lookupSurfaceActive
          ? _geometryAdmissionMode(lookupMode, forceAttached: forceAttached)
          : GalLookupGeometryAdmissionMode.disabled;
      final GalLookupCallResult? geometryResult =
          await _setGeometryAdmissionBounded(
            geometryMode,
            attachedReady: attachedReady,
            stage: 'central-sync',
            stillCurrent: stillCurrent,
          );
      if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) {
        // The native call may have crossed the revision edge after publishing
        // its payload. Close the local route immediately; the queued central
        // sync will clear nativeInputAllowed for the new snapshot.
        if (nativeProviderDesired) {
          await _setProviderAdmissionIsolated(false);
        }
        return;
      }
      // Missing/malformed replies used to parse as an empty "ok" result.
      // Require the runner's positive request sequence; if the final
      // native-input edge was not acknowledged, retire the already-open local
      // route again.
      geometryAcknowledged = _hasExplicitGeometryAck(geometryResult);
      if (nativeProviderDesired && !geometryAcknowledged) {
        final bool providerClosed = await _setProviderAdmissionIsolated(false);
        if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
        providerRetireFailed = !providerClosed;
      }
    }
    if (_lookupRetirementPending ||
        !providerUpdated ||
        providerRetireFailed ||
        !sessionPushSucceeded ||
        (lookupActive && !attachedSynchronized) ||
        (lookupSurfaceActive && !geometryAcknowledged)) {
      // `_lookupRetirementPending` 必须参与这个判据：退役块已经排过一次重试，
      // 这里再无条件 _clearSyncRetry() 就把它取消了，退役永远不会被重试。
      _scheduleSyncRetry();
    } else {
      _clearSyncRetry();
    }
    if (!active) {
      if (_visible) {
        await GalHookTextOverlayChannel.hide();
        _visible = false;
        // 会话结束 / 浮窗收起：TTS 跟着停，不在没有台词的地方继续念。
        _tts.stop();
        // 浮窗收起后试听高亮无处可显示，本地状态跟着收——否则下次 show 会把一个
        // 早已播完的试听态推给新窗口。
        _replayResetTimer?.cancel();
        _replayResetTimer = null;
        _replaying = false;
        notifyListeners();
      }
      if (nextSessionKey == null) _sessionKey = null;
      return;
    }
    // 会话最新行 ID 变化时让游戏内控制器复核句子内容。不能直接把 ID
    // 当句界：KiriKiriZ 的人物动画/renderer 重绑会让 Luna 重发同句并分配新 ID。
    // 文本服务仍保留这些 occurrence（配音/制卡身份需要），只有查词 surface
    // 会把同句重发折叠为同一生命周期。
    final String? latestLineId = lines.isEmpty ? null : lines.last.id;
    final String? latestLineText = lines.isEmpty ? null : lines.last.text;
    // 文本也要比：就地扩写时 id 不变但屏上排版已经变了，卡片锚定的字形位置不再
    // 作数，必须一并消场。
    if (latestLineId != _ingameLatestLineId ||
        latestLineText != _ingameLatestLineText) {
      _ingameLatestLineId = latestLineId;
      _ingameLatestLineText = latestLineText;
      await _ingameLookup.onLineChanged(latestLineText);
      if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
    }

    if (_suppressedForSession || _calibrationCaptureInFlight) return;
    if (lines.isEmpty) return;
    final TexthookerLineEntry latest = lines.last;
    // BUG-1981：`_visible` 是**派生镜像**，不是 HWND 真值。窗口被系统 / 外部
    // WM_CLOSE 销毁后 session 仍会继续送文本；镜像不复位的话后续永远只发
    // updateText，工具栏的「显示 Hook 浮窗」也没有可见窗口可抬起。
    // 复位由 native 的 `overlayDestroyed` 事件推过来（见 [_onOverlayDestroyed]），
    // 这里不再每行打一次 isShowing() 往返 —— 那是拿 O(台词数) 次 MethodChannel
    // 轮询去问一个 native 本来就会主动告诉我们的事实，Zato 那种逐字重绘一句话
    // 就是十几次。兜底对账收在每局会话开始处（见 [_reconcileVisibilityWithNative]）。
    if (!_visible) {
      await GalHookTextOverlayChannel.updateText(
        lineId: latest.id,
        text: latest.text,
        rubySpans: rubySpansToChannel(latest.rubySpans),
      );
      if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
      final bool hoverAutoLookup = _readHoverAutoLookup();
      final GalHookToolbarPalette palette = _toolbarPalette();
      final GalHookCaptionColors captionColors = _captionColors;
      final bool ocrToolbar = state.isOcrMode;
      final bool ocrPaused = ocrToolbar && state.ocrPaused;
      _visible = await GalHookTextOverlayChannel.show(
        rect: _savedRect,
        fontSize: _fontSize,
        fontFamily: _fontSelection?.family ?? '',
        fontPath: _fontSelection?.path,
        letterSpacing: _letterSpacing,
        lineHeight: _lineHeight,
        continuationIndent: _continuationIndent,
        bold: _bold,
        textAlignment: _textAlignment,
        verticalAlignment: _verticalAlignment,
        verticalText: _verticalText,
        textColor: _captionColors.text,
        bgColor: _backgroundColor,
        outlineColor: _captionColors.outline,
        outlineWidth: _outlineWidth,
        textPadding: _textPadding,
        cornerRadius: _cornerRadius,
        buttonTextColor: palette.buttonTextColor,
        buttonBgColor: palette.buttonBgColor,
        activeColor: palette.activeColor,
        themeArgs: galHookToolbarThemeArgs(palette),
        following: _following,
        passThrough: _passThrough,
        locked: _locked,
        hoverAutoLookup: hoverAutoLookup,
        clickLookupEnabled: _readClickLookupEnabled(),
        lookupTrigger: _readLookupTrigger(),
        toolbarAutoHide: _readToolbarAutoHide(),
        passThroughBlocksMouse: _readPassThroughBlocksMouse(),
        slotTooltips: ocrToolbar ? _ocrSlotTooltips : _slotTooltips,
        slotLabels: ocrToolbar ? _ocrSlotLabels : _slotLabels,
        toolbarLabels: _readToolbarLabels(),
        captionIdleMode: _readTextIdleMode(),
        captionIdleMotion: _motionEnabled(),
        ocrToolbar: ocrToolbar,
        ocrPaused: ocrPaused,
      );
      _pushedOcrToolbar = ocrToolbar;
      _pushedOcrPaused = ocrPaused;
      _pushedHoverAutoLookup = hoverAutoLookup;
      // 浮窗一出来就把桌面查词窗的静态段预热好：浮窗里第一次点词不再现场灌几十 MB。
      if (_visible) {
        unawaited(GlobalLookupController.instance.prewarmDesktopStatic());
      }
      // HBK-AUDIT-047：show 往返期间 applyTheme 因 _visible=false 只记下了主题。
      // 记账「真正下发成功的配色」，与此刻的期望配色不同就补发一次。
      if (_visible) {
        _sentToolbarPalette = palette;
        _sentCaptionColors = captionColors;
        if (_toolbarPalette() != palette || _captionColors != captionColors) {
          await _pushStyle();
        }
      }
      // native 在 show 里把语音控件复位（见 flutter_window.cpp），本地镜像跟着复位，
      // 否则下一次 _syncVoiceState 会认为「已经推过了」而不再推。
      _pushedReplaying = false;
      _pushedRecapturing = false;
      _pushedSpeaking = false;
      _pushedAutoSpeak = false;
      if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
      if (_visible) {
        _displayedLineId = latest.id;
        _displayedLineText = latest.text;
        if (_following) _tts.onLatestLine(latest);
      }
      notifyListeners();
      await _syncVoiceState();
      await _syncToolbarMode();
      return;
    }
    // 换句（id 变）或就地扩写（id 不变、文本变长）都要重推。
    if (_following &&
        (latest.id != _displayedLineId || latest.text != _displayedLineText)) {
      await GalHookTextOverlayChannel.updateText(
        lineId: latest.id,
        text: latest.text,
        rubySpans: rubySpansToChannel(latest.rubySpans),
      );
      if (!_isSyncSnapshotCurrent(syncRevision, nextSessionKey)) return;
      _displayedLineId = latest.id;
      _displayedLineText = latest.text;
      notifyListeners();
    }
    // 自动朗读：每轮都把最新行（含它的配对状态变化）交给编排器——「等原声配对」
    // 的那一句要靠后续的状态更新再裁决一次。暂停跟随时不读（屏上不是这一句）。
    if (_following) _tts.onLatestLine(latest);
    // 补录窗口可能由 session 侧超时自行收束：每轮都比对一次，浮窗上的「录音中」
    // 高亮才不会停在已结束的状态上。
    await _syncVoiceState();
    // 浮窗开着时会话换成 / 换出 OCR 游戏模式，或识别被暂停 / 恢复（工作台、AI 操作、
    // 浮窗自己的键都改的是会话状态）：工具条槽表与暂停键跟着会话走。
    await _syncToolbarMode();
  }

  /// 工具条槽表（hook / OCR 游戏模式）与 OCR 暂停态，只在变化时推。
  Future<void> _syncToolbarMode() async {
    final GalHookSessionState state = _session.state;
    final bool ocr = state.isOcrMode;
    final bool paused = ocr && state.ocrPaused;
    if (ocr == _pushedOcrToolbar && paused == _pushedOcrPaused) return;
    _pushedOcrToolbar = ocr;
    _pushedOcrPaused = paused;
    await GalHookTextOverlayChannel.setToolbarMode(
      ocrToolbar: ocr,
      ocrPaused: paused,
      slotTooltips: ocr ? _ocrSlotTooltips : _slotTooltips,
      slotLabels: ocr ? _ocrSlotLabels : _slotLabels,
    );
  }

  /// 浮窗 OCR 键「暂停 / 恢复识别」：与工作台、`game.ocr.pause` 同一个会话入口。
  Future<void> toggleOcrPaused() async {
    final GalHookSessionState state = _session.state;
    if (!state.isActive || !state.isOcrMode) return;
    _session.setOcrPaused(!state.ocrPaused);
  }

  /// 浮窗 OCR 键「调整识别区域」：框选对话框在主窗口里，先把主窗口（捕获工作台）抬到
  /// 前台，再走工作台同一个 [adjustGalOcrRegion] 流程。
  Future<void> adjustOcrRegion() async {
    if (!_session.state.isOcrMode) return;
    await openWorkbench();
    final AppModel? app = _appModel;
    final BuildContext? context = app?.navigatorKey.currentContext;
    if (app == null || context == null || !context.mounted) return;
    await adjustGalOcrRegion(context, session: _session, prefs: app.prefsRepo);
  }

  /// 工具条槽位悬停提示文案，**下标与 native `hook_toolbar::kSlotActions`
  /// 严格同序**（重播 / 重录 / 跟随 / 穿透 / 底板 / 锁定 / 工作台 / 复制 /
  /// 置顶 / 关闭）。native 不持有 i18n，文案只能由这里按当前 locale 下发。
  List<String> get _slotTooltips => <String>[
    t.game_hook_btn_replay,
    t.game_hook_btn_recapture,
    t.game_hook_btn_speak,
    t.game_hook_btn_auto_speak,
    t.game_hook_btn_follow,
    t.game_hook_btn_passthrough,
    t.game_hook_btn_transparency,
    t.game_hook_btn_lock,
    t.game_hook_btn_workbench,
    t.game_hook_btn_copy,
    t.game_hook_btn_topmost,
    t.game_hook_btn_close,
  ];

  /// OCR 游戏模式槽表的悬停提示，**下标与 native `hook_toolbar::kGalOcrSlotActions`
  /// 严格同序**（hook 表在「跟随」后插「暂停识别 / 调整识别区域」两颗）。
  List<String> get _ocrSlotTooltips => <String>[
    t.game_hook_btn_replay,
    t.game_hook_btn_recapture,
    t.game_hook_btn_speak,
    t.game_hook_btn_auto_speak,
    t.game_hook_btn_follow,
    t.game_ocr_pause,
    t.game_ocr_region_adjust,
    t.game_hook_btn_passthrough,
    t.game_hook_btn_transparency,
    t.game_hook_btn_lock,
    t.game_hook_btn_workbench,
    t.game_hook_btn_copy,
    t.game_hook_btn_topmost,
    t.game_hook_btn_close,
  ];

  /// OCR 游戏模式槽表的短标签，下标同 [_ocrSlotTooltips]。
  List<String> get _ocrSlotLabels => <String>[
    t.gal_hook_toolbar_label_replay,
    t.gal_hook_toolbar_label_recapture,
    t.gal_hook_toolbar_label_speak,
    t.gal_hook_toolbar_label_auto_speak,
    t.gal_hook_toolbar_label_follow,
    t.gal_hook_toolbar_label_ocr_pause,
    t.gal_hook_toolbar_label_ocr_region,
    t.gal_hook_toolbar_label_passthrough,
    t.gal_hook_toolbar_label_transparency,
    t.gal_hook_toolbar_label_lock,
    t.gal_hook_toolbar_label_workbench,
    t.gal_hook_toolbar_label_copy,
    t.gal_hook_toolbar_label_topmost,
    t.gal_hook_toolbar_label_close,
  ];

  /// 工具条槽位图标下的短标签，下标同 [_slotTooltips]（与 native
  /// `hook_toolbar::kSlotActions` 严格同序）。
  List<String> get _slotLabels => <String>[
    t.gal_hook_toolbar_label_replay,
    t.gal_hook_toolbar_label_recapture,
    t.gal_hook_toolbar_label_speak,
    t.gal_hook_toolbar_label_auto_speak,
    t.gal_hook_toolbar_label_follow,
    t.gal_hook_toolbar_label_passthrough,
    t.gal_hook_toolbar_label_transparency,
    t.gal_hook_toolbar_label_lock,
    t.gal_hook_toolbar_label_workbench,
    t.gal_hook_toolbar_label_copy,
    t.gal_hook_toolbar_label_topmost,
    t.gal_hook_toolbar_label_close,
  ];

  int get _backgroundColor {
    final int alpha = (_opacity.clamp(0.0, 1.0) * 255).round();
    return (alpha << 24) | (_captionColors.background & 0x00FFFFFF);
  }

  /// 主窗口树里 [GalHookOverlayThemeSync] 最近一次报上来的主题（随预设 / 明暗 /
  /// 纯黑 / 自定义主题实时变化）。没报过时退回导航树的 context 现取。
  ThemeData? _theme;

  ThemeData? _currentTheme() {
    final ThemeData? theme = _theme;
    if (theme != null) return theme;
    final BuildContext? context = _appModel?.navigatorKey.currentContext;
    return context != null && context.mounted ? Theme.of(context) : null;
  }

  /// 台词窗实际下发的字 / 底 / 描边色：没自定义过的跟随主题。
  GalHookCaptionColors get _captionColors => galHookResolveCaptionColors(
    _currentTheme(),
    text: _textColor,
    background: _backgroundBaseColor,
    outline: _outlineColor,
  );

  /// 当前主题下的工具条配色；主窗口导航树没建好时回落历史配色。
  GalHookToolbarPalette _toolbarPalette() =>
      galHookToolbarPalette(_currentTheme(), textColor: _captionColors.text);

  /// 主题变化入口（主窗口 [GalHookOverlayThemeSync] 在 build 里调用）：算出的
  /// 配色变了且浮窗在屏上就整份重推样式，工具条与查词高亮当场换色。
  ///
  /// 去重比对的是**最近一次成功下发给 native 的配色**（[_sentToolbarPalette] /
  /// [_sentCaptionColors]），不是上一次请求的主题：浮窗不可见时（含 show 往返
  /// 中）只记主题，等 show 成功后由 show 路径补发（HBK-AUDIT-047）。
  void applyTheme(ThemeData theme) {
    _theme = theme;
    if (!_started || !_visible) return;
    if (_toolbarPalette() == _sentToolbarPalette &&
        _captionColors == _sentCaptionColors) {
      return;
    }
    unawaited(_pushStyle());
  }

  /// 最近一次成功下发给 native（show / updateStyle）的工具条配色与台词三色。
  GalHookToolbarPalette? _sentToolbarPalette;
  GalHookCaptionColors? _sentCaptionColors;

  Future<void> _pushStyle() async {
    final GalHookToolbarPalette palette = _toolbarPalette();
    final GalHookCaptionColors captionColors = _captionColors;
    await GalHookTextOverlayChannel.updateStyle(
      bgColor: _backgroundColor,
      fontSize: _fontSize,
      fontFamily: _fontSelection?.family ?? '',
      fontPath: _fontSelection?.path,
      letterSpacing: _letterSpacing,
      lineHeight: _lineHeight,
      continuationIndent: _continuationIndent,
      bold: _bold,
      textAlignment: _textAlignment,
      verticalAlignment: _verticalAlignment,
      verticalText: _verticalText,
      textColor: _captionColors.text,
      outlineColor: _captionColors.outline,
      outlineWidth: _outlineWidth,
      textPadding: _textPadding,
      cornerRadius: _cornerRadius,
      buttonTextColor: palette.buttonTextColor,
      buttonBgColor: palette.buttonBgColor,
      activeColor: palette.activeColor,
      themeArgs: galHookToolbarThemeArgs(palette),
    );
    _sentToolbarPalette = palette;
    _sentCaptionColors = captionColors;
    final GalLookupReferenceClientV1? client = _attachedText.currentClient;
    if (client != null) {
      await _attachedText.updateActiveStyle(_attachedLayoutFor(client));
    }
  }

  Future<void> showManually() async {
    if (!_started) return;
    _suppressedForSession = false;
    _visible = false;
    notifyListeners();
    _scheduleSync();
  }

  /// 全局快捷键「显示 / 隐藏台词浮窗」（反馈 fMicnouU6V）：可见就按浮窗「关闭」
  /// 收起（[closeForCurrentSession]，本局不再自动弹），否则按「显示 Hook 浮窗」
  /// 重新放出（[showManually]）。`_visible` 是 native 窗口的派生镜像（BUG-1981，
  /// 窗口被外部销毁时由 `overlayDestroyed` 复位），据它判断当前是否可见。
  Future<void> toggleVisibility() async {
    if (!_started) return;
    if (_visible) {
      await closeForCurrentSession();
    } else {
      await showManually();
    }
  }

  Future<void> closeForCurrentSession() async {
    if (!_started) return;
    _suppressedForSession = true;
    await GalHookTextOverlayChannel.hide();
    _visible = false;
    notifyListeners();
  }

  Future<void> toggleFollowing() async {
    _following = !_following;
    await GalHookTextOverlayChannel.setFollowing(_following);
    notifyListeners();
    if (_following) _scheduleSync();
  }

  Future<void> togglePassThrough() async {
    _passThrough = !_passThrough;
    await GalHookTextOverlayChannel.setPassThrough(_passThrough);
    notifyListeners();
  }

  Future<void> toggleTransparency() async {
    if (_opacity > 0) {
      _lastNonZeroOpacity = _opacity;
      _opacity = 0;
    } else {
      _opacity = _lastNonZeroOpacity > 0
          ? _lastNonZeroOpacity
          : _defaultRestoreOpacity;
    }
    final AppModel? model = _appModel;
    if (model != null) {
      if (_preferenceWriter != null) {
        await _preferenceWriter(_opacityPreferenceKey, _opacity);
      } else {
        await model.prefsRepo.setPref(_opacityPreferenceKey, _opacity);
      }
    }
    await _pushStyle();
    notifyListeners();
  }

  /// BUG-1095：把字号偏好重新读进来并立刻推给 native 浮窗。
  ///
  /// 设置页写偏好（`AppModel.setGalHookTextFontSize`）后调用本方法，与悬浮字幕的
  /// 「setFloatingLyricFontSize + applyFloatingLyricStyle」同款纪律：漏掉这一步字号
  /// 只落了盘，浮窗要等下一次改透明度才顺带刷新。窗口几何完全不动——这正是修复的
  /// 要点：拖窗只改窗口大小（换来更多可见行），字号只由这条偏好决定。
  Future<void> applyFontSizeFromPreferences() async {
    // 未 start（非 Windows / 测试替身 / 初始化尚未走到）时没有偏好源也没有 native
    // 窗口可推；start() 自己会读一次最新值，这里静默返回即可。
    if (!_started) return;
    final double next = _readFontSizePreference();
    if (next == _fontSize) return;
    _fontSize = next;
    await _pushStyle();
    notifyListeners();
  }

  /// Re-resolves the managed game-lookup font and repaints an already-open
  /// native overlay immediately. [CustomFontsPage] calls this after persisting
  /// the shared catalog; a controller that has not started yet simply picks up
  /// the latest target from [_loadPreferences] on startup.
  Future<void> applyFontFromSettings() async {
    if (!_started) return;
    final ({String family, String? path})? next = _readFontSelection();
    if (next == _fontSelection) return;
    _fontSelection = next;
    await _pushStyle();
    notifyListeners();
  }

  /// Reloads every visual preference and repaints an already-open overlay.
  /// The settings page uses this single entry point so related controls cannot
  /// accidentally update only part of the native style payload.
  Future<void> applyAppearanceFromPreferences() async {
    if (!_started) return;
    _reloadAppearance();
    await _pushStyle();
    notifyListeners();
  }

  /// 把底板不透明度与全部外观偏好重读进内存（不推给原生窗）。
  void _reloadAppearance() {
    _opacity = _readDouble(
      _opacityPreferenceKey,
      fallback: _defaultOpacity,
      min: 0.0,
      max: 1.0,
    );
    if (_opacity > 0) _lastNonZeroOpacity = _opacity;
    _readAppearancePreferences();
  }

  /// Reconciles the global in-game lookup switch across both native and
  /// attached providers. Keeping this at the central session owner prevents a
  /// disabled transparent surface from continuing to intercept bare clicks.
  Future<void> applyIngameLookupEnabledFromPreferences() async {
    await _ingameLookup.applyEnabledFromPreferences();
    _scheduleSync();
  }

  /// 「悬停即查词」当前值。默认真值在 [ReaderFushiSource]（与阅读器 / 视频字幕
  /// 同一个开关），测试可注入替身。
  /// hook 浮窗交互偏好四件套。走同一个 [_readPreference]（测试可注入），坏值一律
  /// 退回默认——一个越界的触发方式会让 native 的分派变成「哪个键都不触发」。
  bool _readClickLookupEnabled() {
    final Object? stored = _readPreference(
      'gal_hook_click_lookup',
      PreferencesRepository.galHookClickLookupDefault,
    );
    return stored is bool
        ? stored
        : PreferencesRepository.galHookClickLookupDefault;
  }

  int _readLookupTrigger() {
    final Object? stored = _readPreference(
      'gal_hook_lookup_trigger',
      PreferencesRepository.galHookLookupTriggerDefault,
    );
    final int value = stored is num
        ? stored.toInt()
        : PreferencesRepository.galHookLookupTriggerDefault;
    return value >= 0 && value <= 2
        ? value
        : PreferencesRepository.galHookLookupTriggerDefault;
  }

  bool _readToolbarAutoHide() {
    final Object? stored = _readPreference(
      'gal_hook_toolbar_auto_hide',
      PreferencesRepository.galHookToolbarAutoHideDefault,
    );
    return stored is bool
        ? stored
        : PreferencesRepository.galHookToolbarAutoHideDefault;
  }

  int _readTextIdleMode() {
    final Object? stored = _readPreference(
      'gal_hook_text_idle_mode',
      PreferencesRepository.galHookTextIdleModeDefault,
    );
    return PreferencesRepository.galHookTextIdleModeOf(stored);
  }

  bool _readToolbarLabels() {
    final Object? stored = _readPreference(
      'gal_hook_toolbar_labels',
      PreferencesRepository.galHookToolbarLabelsDefault,
    );
    return stored is bool
        ? stored
        : PreferencesRepository.galHookToolbarLabelsDefault;
  }

  bool _readPassThroughBlocksMouse() {
    final Object? stored = _readPreference(
      'gal_hook_passthrough_blocks_mouse',
      PreferencesRepository.galHookPassThroughBlocksMouseDefault,
    );
    return stored is bool
        ? stored
        : PreferencesRepository.galHookPassThroughBlocksMouseDefault;
  }

  bool _readHoverAutoLookup() {
    final GalHookHoverAutoLookupReader? reader = _hoverAutoLookupReader;
    if (reader != null) return reader();
    return ReaderFushiSource.instance.hoverAutoLookup;
  }

  /// BUG-756b 同款纪律：设置页改完「悬停即查词」后调用，把最新值推给已经开着的
  /// native 浮窗。漏掉这一步，用户得关掉浮窗重开才生效。
  ///
  /// Shift-悬停查词不受这个开关控制（它是查词的通用手势，始终可用）；本开关只决定
  /// 「不按 Shift 也查」。
  Future<void> applyHoverAutoLookupFromPreferences() async {
    if (!_started) return;
    final bool next = _readHoverAutoLookup();
    if (next == _pushedHoverAutoLookup) return;
    _pushedHoverAutoLookup = next;
    await GalHookTextOverlayChannel.setHoverAutoLookup(next);
  }

  /// native 报告浮窗 HWND 的生命周期结束（WM_NCDESTROY）。
  ///
  /// `_visible` 由此**被动**复位：窗口是 native 的事实，Dart 只持有它的镜像，
  /// 事实变了就该由持有事实的一侧推过来，而不是消费端定期回头问。复位后下一条
  /// 台词会走 [_syncFromSession] 的 `!_visible` 分支重新 show，工具栏的
  /// 「显示 Hook 浮窗」也重新有窗口可抬。
  ///
  /// 与用户主动关闭（`onClose` → [closeForCurrentSession]）严格分开：那条要置
  /// `_suppressedForSession`（本会话别再自动弹），这条**不能**——窗口被外部销毁
  /// 不代表用户不想要它。
  Future<void> _onOverlayDestroyed() async {
    if (!_visible) return;
    _visible = false;
    // 没有窗口就没有「正在显示的那一行」；不清的话重建后 `latest.id ==
    // _displayedLineId` 会让重推被跳过，新窗口停在空文本上。
    _displayedLineId = null;
    _displayedLineText = null;
    notifyListeners();
  }

  /// 兜底对账：把 `_visible` 与 native 的真实窗口状态校准一次。
  ///
  /// 正常路径是 [_onOverlayDestroyed] 的被动复位，本进程内不会丢。保留这条
  /// 兜底是因为事件依赖「Dart 侧已挂上 handler」：热重启、`stopForTesting()`
  /// 之后重新 `start()`、或 App 启动时游戏会话已经在跑，都会留下一段没有订阅者
  /// 的时间窗，那段时间里发生的销毁没人报。
  ///
  /// 只在**每局会话开始**打一次（不是每行）：staleness 因此被一局游戏封顶，而
  /// 代价从 O(台词数) 次 MethodChannel 往返降到 O(会话数) 次；且 `_visible`
  /// 为 false 时直接早退，实际开销通常是零。
  Future<void> _reconcileVisibilityWithNative() async {
    if (!_visible) return;
    if (await GalHookTextOverlayChannel.isShowing()) return;
    _visible = false;
    _displayedLineId = null;
    _displayedLineText = null;
    notifyListeners();
  }

  Future<void> _onLockChanged(bool locked) async {
    _locked = locked;
    notifyListeners();
  }

  /// native 拒绝进入穿透（逃生工具条窗建不出来）时的对账（BUG-951）。不跟着退回，
  /// Dart 的标志会卡在 true，用户下一次按 `↗` 只会发一条 setPassThrough(false)
  /// 到已经是 false 的 native —— 表现成「点了没反应」。
  Future<void> _onPassThroughChanged(bool passThrough) async {
    if (_passThrough == passThrough) return;
    _passThrough = passThrough;
    notifyListeners();
  }

  Future<void> _onBoundsChanged(GalHookTextWindowRect rect) async {
    _savedRect = rect;
    final AppModel? model = _appModel;
    if (model != null) {
      final String value = jsonEncode(rect.toMap());
      if (_preferenceWriter != null) {
        await _preferenceWriter(_rectPreferenceKey, value);
      } else {
        await model.prefsRepo.setPref(_rectPreferenceKey, value);
      }
    }
  }

  /// 浮窗「重播」：试听当前显示行已配的语音；正在试听时再点即停止。
  /// 只读既有配对结果（资源原件直接播，PCM/loopback 冻结切片拼 WAV），不改行状态。
  Future<void> replayCurrentLine() async {
    if (!_started) return;
    // 听原声时不和 TTS 叠在一起。
    _tts.stop();
    if (_replaying) {
      await _stopReplay();
      return;
    }
    final String? lineId = _displayedLineId;
    if (lineId == null) {
      FushiToast.show(
        msg: t.game_hook_line_unavailable,
        severity: ToastSeverity.error,
      );
      return;
    }
    final GalTrackPreview? preview = await _session.exportLineAudioPreview(
      lineId,
    );
    if (preview == null) {
      FushiToast.show(
        msg: t.game_line_preview_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!await DesktopAudioPlayback.playFile(preview.filePath)) {
      FushiToast.show(
        msg: t.game_line_preview_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    _replaying = true;
    _replayResetTimer?.cancel();
    _replayResetTimer = Timer(
      Duration(
        milliseconds: preview.durationMs > 0
            ? preview.durationMs + 300
            : _replayMaxMs,
      ),
      () {
        _replaying = false;
        unawaited(_syncVoiceState());
        notifyListeners();
      },
    );
    await _syncVoiceState();
    notifyListeners();
  }

  Future<void> _stopReplay() async {
    _replayResetTimer?.cancel();
    _replayResetTimer = null;
    _replaying = false;
    await DesktopAudioPlayback.stop();
    await _syncVoiceState();
    notifyListeners();
  }

  /// 浮窗「重播并录音」：为当前显示行开一段补录窗口——用户随后在游戏里重播这句
  /// 语音（回退/重听），窗口内录到的系统声音就绑定到这一行，覆盖此前配错或缺失的
  /// 语音。正在补录时再点即立刻收束。
  Future<void> recaptureCurrentLine() async {
    if (!_started) return;
    if (_session.isRecapturing) {
      final bool saved = await _session.finishLineRecapture();
      FushiToast.show(
        msg: saved ? t.game_hook_recapture_saved : t.game_hook_recapture_empty,
        // 补录窗口空手而归不是崩溃，是「这次没录到」——warning 而非 error。
        severity: saved ? ToastSeverity.success : ToastSeverity.warning,
      );
      await _syncVoiceState();
      notifyListeners();
      return;
    }
    final String? lineId = _displayedLineId;
    if (lineId == null) {
      FushiToast.show(
        msg: t.game_hook_line_unavailable,
        severity: ToastSeverity.error,
      );
      return;
    }
    final bool started = await _session.startLineRecapture(lineId);
    FushiToast.show(
      msg: started
          ? t.game_hook_recapture_started
          : t.game_hook_recapture_unavailable,
      // 开录是「去游戏里重播这句」的操作指示（info）；开不起来是能力缺失（error）。
      severity: started ? ToastSeverity.info : ToastSeverity.error,
    );
    await _syncVoiceState();
    notifyListeners();
  }

  /// 把语音控件状态推给浮窗（只在变化时发 channel 调用）。补录窗口也可能由 session
  /// 侧超时自行收束，所以每轮 sync 都比对一次。
  Future<void> _syncVoiceState() async {
    final bool replaying = _replaying;
    final bool recapturing = _session.isRecapturing;
    final bool speaking = _tts.speaking.value;
    final bool autoSpeak = _ttsSettings.autoPlayEnabled;
    if (replaying == _pushedReplaying &&
        recapturing == _pushedRecapturing &&
        speaking == _pushedSpeaking &&
        autoSpeak == _pushedAutoSpeak) {
      return;
    }
    _pushedReplaying = replaying;
    _pushedRecapturing = recapturing;
    _pushedSpeaking = speaking;
    _pushedAutoSpeak = autoSpeak;
    await GalHookTextOverlayChannel.setVoiceState(
      replaying: replaying,
      recapturing: recapturing,
      speaking: speaking,
      autoSpeak: autoSpeak,
    );
  }

  // ── 台词 TTS ─────────────────────────────────────────────────────────────

  /// 浮窗「朗读」：用 TTS 读当前显示的这句（正在读再点即停）。不受自动朗读档位与
  /// 「跳过」规则限制——用户点了就是想听。
  Future<void> speakCurrentLine() async {
    if (!_started) return;
    final String? lineId = _displayedLineId;
    TexthookerLineEntry? line;
    if (lineId != null) {
      for (final TexthookerLineEntry entry in _session.lines.reversed) {
        if (entry.id == lineId) {
          line = entry;
          break;
        }
      }
    }
    if (line == null && !_tts.speaking.value) {
      FushiToast.show(
        msg: t.game_hook_line_unavailable,
        severity: ToastSeverity.error,
      );
      return;
    }
    // 手动朗读前先停原声试听，两个声音不叠。
    if (_replaying) await _stopReplay();
    _lastTtsErrorToast = null;
    _tts.toggleManual(line);
  }

  /// 浮窗「自动朗读」开关。
  Future<void> toggleAutoSpeak() async {
    if (!_started) return;
    final bool enabled = !_ttsSettings.autoPlayEnabled;
    await setLineTtsSettings(_ttsSettings.copyWith(autoPlayEnabled: enabled));
    if (!enabled) _tts.stop();
    FushiToast.show(
      msg: enabled ? t.gal_line_tts_auto_on : t.gal_line_tts_auto_off,
      severity: ToastSeverity.info,
    );
  }

  /// 设置入口（设置分组 / 规则页）在读写台词 TTS 设置前调：浮窗没启动时接上偏好
  /// 来源并读一次已存设置；已启动或已接过则什么都不做。
  void attachLineTtsPreferences(PreferencesRepository prefs) {
    _attachedSettingsPrefs ??= prefs;
    if (_ttsSettingsLoaded) return;
    _ttsSettings = GalLineTtsSettings.decode(
      prefs.getPref(kGalLineTtsSettingsPrefKey, defaultValue: ''),
    );
    _ttsSettingsLoaded = true;
  }

  /// 写台词 TTS 设置（设置页 / 浮窗开关共用）：落偏好 + 刷新浮窗按钮高亮。
  /// 没有任何偏好来源（既没启动、也没 [attachLineTtsPreferences]）是调用方漏接线，
  /// 抛 [StateError]，不静默丢。
  Future<void> setLineTtsSettings(GalLineTtsSettings settings) async {
    final GalHookPreferenceWriter? writer = _preferenceWriter;
    final PreferencesRepository? prefs = _settingsPrefs;
    if (writer != null) {
      await writer(kGalLineTtsSettingsPrefKey, settings.encode());
    } else if (prefs != null) {
      await prefs.setPref(kGalLineTtsSettingsPrefKey, settings.encode());
    } else {
      throw StateError(
        'galgame line TTS settings written before preferences were attached',
      );
    }
    _ttsSettings = settings;
    _ttsSettingsLoaded = true;
    _lastTtsErrorToast = null;
    notifyListeners();
    if (_visible) await _syncVoiceState();
  }

  void _onTtsSpeakingChanged() {
    if (_visible) unawaited(_syncVoiceState());
    notifyListeners();
  }

  void _onTtsError() {
    final Object? error = _tts.lastError.value;
    if (error == null) return;
    final String message = galLineTtsErrorText(error);
    if (message == _lastTtsErrorToast) return;
    _lastTtsErrorToast = message;
    FushiToast.show(msg: message, severity: ToastSeverity.error);
  }

  /// 浮窗「复制」（反馈 qM4n-Tu0pc）：把浮窗上正显示的这句台词放进剪贴板，
  /// 不必切回工作台。复制的是显示文本（与浮窗所见一致），没有台词时提示。
  Future<void> copyCurrentLine() async {
    final String? text = _displayedLineText;
    if (!_started || text == null || text.trim().isEmpty) {
      FushiToast.show(
        msg: t.game_hook_line_unavailable,
        severity: ToastSeverity.error,
      );
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    FushiToast.show(msg: t.copied_to_clipboard);
  }

  Future<void> openWorkbench() async {
    homeShellTabNotifier.value = HomeTab.games;
    gameSectionNotifier.value = GameSection.monitor;
    await DesktopLookupService.instance.bringMainWindowToFront();
  }

  /// Takes a bounded private calibration sample before live probe calibration.
  /// The current selected occurrence must survive every asynchronous boundary;
  /// a historical row or same-text replacement cannot become this screenshot.
  Future<GalLookupCalibrationCapture> captureCalibrationSample() async {
    if (_calibrationCaptureInFlight) {
      throw const GalLookupCalibrationCaptureException(
        GalLookupCalibrationCaptureFailure.busy,
      );
    }
    final int? sessionEpoch = _sessionKey;
    final GalAttachedSurfaceTarget? requestedTarget = _attachedText.target;
    if (!_started || !_attachedText.canCaptureCalibrationSample) {
      final GalLookupCalibrationCaptureException? mappingFailure =
          _calibrationSurfaceMappingFailure();
      if (mappingFailure != null) {
        _logCalibrationCaptureFailure(
          mappingFailure,
          requestedTarget: requestedTarget,
          sessionEpoch: sessionEpoch,
        );
        throw mappingFailure;
      }
      final GalLookupCalibrationCaptureException notReady =
          _calibrationNotReadyFailure();
      _logCalibrationCaptureFailure(
        notReady,
        requestedTarget: requestedTarget,
        sessionEpoch: sessionEpoch,
      );
      throw notReady;
    }
    _calibrationCaptureInFlight = true;
    ++_syncRevision;
    final bool overlayWasVisible = _visible;
    try {
      return await captureGalLookupCalibrationSample(
        readSnapshot: _calibrationCaptureSnapshot,
        captureWindow: WindowCaptureChannel.captureWindow,
        acquireLease: () async {
          // Freeze the occurrence before the first visibility await. WGC
          // normally excludes separate HWNDs; explicitly hide the Hook text
          // overlay too and prevent central sync from reopening it mid-frame.
          if (overlayWasVisible) {
            await GalHookTextOverlayChannel.hide();
            if (await GalHookTextOverlayChannel.isShowing()) {
              throw const GalLookupCalibrationCaptureException(
                GalLookupCalibrationCaptureFailure.overlayHideFailed,
              );
            }
            _visible = false;
          }
          return _acquireCalibrationCaptureLease();
        },
      );
    } catch (error) {
      final GalLookupCalibrationCaptureException failure =
          _calibrationCaptureExceptionFor(error);
      _logCalibrationCaptureFailure(
        failure,
        requestedTarget: requestedTarget,
        sessionEpoch: sessionEpoch,
      );
      throw failure;
    } finally {
      _calibrationCaptureInFlight = false;
      if (_started && sessionEpoch == _sessionKey && overlayWasVisible) {
        _visible = false;
      }
      if (_started) _scheduleSync();
      notifyListeners();
    }
  }

  static GalLookupCalibrationCaptureException _calibrationCaptureExceptionFor(
    Object error,
  ) {
    if (error is GalLookupCalibrationCaptureException) {
      return error;
    }
    if (error is GalHookCaptureSuppressionException) {
      return const GalLookupCalibrationCaptureException(
        GalLookupCalibrationCaptureFailure.suppressionUnavailable,
      );
    }
    return const GalLookupCalibrationCaptureException(
      GalLookupCalibrationCaptureFailure.unknown,
    );
  }

  static String _boundedCaptureReason(String? value) {
    final String? normalized = normalizeGalLookupCalibrationCaptureReason(
      value,
    );
    if (normalized == null || !_captureReasonPattern.hasMatch(normalized)) {
      return 'none';
    }
    return normalized;
  }

  static int _boundedCaptureDimension(int? value) {
    if (value == null || value < 0 || value > 100000) {
      return 0;
    }
    return value;
  }

  static int _boundedCaptureIdentity(int? value) {
    if (value == null || value < 0 || value.bitLength > 63) {
      return 0;
    }
    return value;
  }

  /// "No line" only when there really is no selected body line; otherwise the
  /// attached surface is between states, which the user fixes differently.
  GalLookupCalibrationCaptureException _calibrationNotReadyFailure() =>
      GalLookupCalibrationCaptureException(
        _session.selectedTextThreadKey == null ||
                _session.selectedSessionLines.isEmpty
            ? GalLookupCalibrationCaptureFailure.sourceNotReady
            : GalLookupCalibrationCaptureFailure.surfaceNotReady,
      );

  void _logCalibrationCaptureFailure(
    GalLookupCalibrationCaptureException failure, {
    required GalAttachedSurfaceTarget? requestedTarget,
    required int? sessionEpoch,
  }) {
    final WindowCaptureMetadata? metadata = failure.captureMetadata;
    glog(
      'gal-overlay: calibration_sample failed '
      'category=${failure.failure.name} '
      'captureReason=${_boundedCaptureReason(failure.captureReason)} '
      'captureHresults=${failure.captureErrorCodes.join(',')} '
      'requestedHwnd=${_boundedCaptureIdentity(requestedTarget?.targetHwnd)} '
      'requestedPid=${_boundedCaptureIdentity(requestedTarget?.targetPid)} '
      'capturedHwnd=${_boundedCaptureIdentity(metadata?.capturedHwnd)} '
      'capturedPid=${_boundedCaptureIdentity(metadata?.capturedPid)} '
      'clientWidth=${_boundedCaptureDimension(metadata?.clientWidthPx)} '
      'clientHeight=${_boundedCaptureDimension(metadata?.clientHeightPx)} '
      'imageWidth=${_boundedCaptureDimension(metadata?.imageWidthPx)} '
      'imageHeight=${_boundedCaptureDimension(metadata?.imageHeightPx)} '
      'contentWidth=${_boundedCaptureDimension(metadata?.contentWidthPx)} '
      'contentHeight=${_boundedCaptureDimension(metadata?.contentHeightPx)} '
      'textureWidth=${_boundedCaptureDimension(metadata?.textureWidthPx)} '
      'textureHeight=${_boundedCaptureDimension(metadata?.textureHeightPx)} '
      'surfaceStatus=${_attachedText.status.name} '
      'surfaceVisible=${_attachedText.surfaceVisible} '
      'shieldConclusion=${_attachedText.shieldStatus.conclusion.name} '
      'sessionEpoch=${sessionEpoch ?? 0}',
    );
  }

  GalLookupCalibrationCaptureException? _calibrationSurfaceMappingFailure() {
    final String? captureReason =
        normalizeGalLookupCalibrationSurfaceMappingReason(
          _attachedText.statusReason,
        ) ??
        normalizeGalLookupCalibrationSurfaceMappingReason(
          _attachedText.nativeStatus,
        );
    if (captureReason == null ||
        _attachedText.status != GalAttachedTextStatus.suspended) {
      return null;
    }
    final GalHookSessionState state = _session.state;
    final GalAttachedSurfaceTarget? target = _attachedText.target;
    final GalLookupReferenceClientV1? client = _attachedText.currentClient;
    final String? exePath = _attachedText.executablePath;
    final String? exeSha256 = _attachedText.executableSha256;
    final String? thread = _session.selectedTextThreadKey;
    final int? epoch = state.sessionStartedAt?.microsecondsSinceEpoch;
    final List<TexthookerLineEntry> lines = _session.selectedSessionLines;
    if (target == null ||
        client == null ||
        !client.isValid ||
        exePath == null ||
        exePath.isEmpty ||
        exeSha256 == null ||
        !GalLookupSurfaceProfileV1.isValidSha256(exeSha256) ||
        thread == null ||
        thread.isEmpty ||
        lines.isEmpty ||
        lines.last.text.trim().isEmpty ||
        epoch == null ||
        epoch != target.sessionEpoch ||
        state.boundWindow?.hwnd != target.targetHwnd ||
        state.boundWindow?.pid != target.targetPid ||
        target.targetHwnd == 0 ||
        target.targetPid <= 0) {
      return null;
    }
    return GalLookupCalibrationCaptureException(
      GalLookupCalibrationCaptureFailure.surfaceMappingUnavailable,
      captureReason: captureReason,
    );
  }

  GalLookupCalibrationCaptureSnapshot _calibrationCaptureSnapshot() {
    final GalHookSessionState state = _session.state;
    final GalAttachedSurfaceTarget? target = _attachedText.target;
    final GalLookupReferenceClientV1? client = _attachedText.currentClient;
    final String? exePath = _attachedText.executablePath;
    final String? exeSha256 = _attachedText.executableSha256;
    final String? thread = _session.selectedTextThreadKey;
    final List<TexthookerLineEntry> lines = _session.selectedSessionLines;
    final int? epoch = state.sessionStartedAt?.microsecondsSinceEpoch;
    final bool ownCaptureSuppression =
        _calibrationCaptureInFlight &&
        _attachedText.status == GalAttachedTextStatus.suspended &&
        _attachedText.statusReason == 'captureSuppressed';
    final GalLookupCalibrationCaptureException? mappingFailure =
        _calibrationSurfaceMappingFailure();
    if (mappingFailure != null) throw mappingFailure;
    if (target == null ||
        client == null ||
        exePath == null ||
        exeSha256 == null ||
        thread == null ||
        lines.isEmpty ||
        epoch == null ||
        epoch != target.sessionEpoch ||
        state.boundWindow?.hwnd != target.targetHwnd ||
        state.boundWindow?.pid != target.targetPid ||
        !(_attachedText.canCaptureCalibrationSample || ownCaptureSuppression) ||
        !_attachedText.sampleCalibrationEnabled) {
      throw _calibrationNotReadyFailure();
    }
    final TexthookerLineEntry entry = lines.last;
    if (entry.rubySpans.isNotEmpty) {
      throw const GalLookupCalibrationCaptureException(
        GalLookupCalibrationCaptureFailure.rubyUnsupported,
      );
    }
    return GalLookupCalibrationCaptureSnapshot(
      sourceText: entry.text,
      referenceClient: client,
      exePath: exePath,
      exeSha256: exeSha256,
      sessionEpoch: epoch,
      occurrenceId: entry.id,
      sourceSequence: entry.sourceSequence,
      targetHwnd: target.targetHwnd,
      targetPid: target.targetPid,
      selectedThreadKey: thread,
      sourceIdentity: jsonEncode(<Object?>[
        entry.source.name,
        entry.sourceLabel,
        entry.textThreadKey,
        entry.nativeTextThreadId,
        target.surfaceEpoch,
      ]),
    );
  }

  Future<GalHookCaptureLease?> _acquireCalibrationCaptureLease() async {
    final GalLookupCalibrationCaptureException? mappingFailure =
        _calibrationSurfaceMappingFailure();
    if (mappingFailure != null) throw mappingFailure;
    if (_attachedText.canCaptureCalibrationSample &&
        _attachedText.calibrationCaptureNeedsAttachedLease) {
      return _acquireAttachedMiningCaptureLease(
        requireCard: false,
        allowBackgroundCalibrationCapture: true,
      );
    }
    if (!_attachedText.canCaptureCalibrationSample ||
        _attachedText.surfaceVisible) {
      throw const GalLookupCalibrationCaptureException(
        GalLookupCalibrationCaptureFailure.surfaceNotReady,
      );
    }
    // A new profile has no attached surface. Only fence an existing dictionary
    // card; inventing a glyph lease here would require a calibrated layout.
    final GlobalLookupRoute route = GlobalLookupChannel.currentRoute;
    if (!await GlobalLookupChannel.isShowing()) {
      final GalLookupCalibrationCaptureException? mappingAfterCheck =
          _calibrationSurfaceMappingFailure();
      if (mappingAfterCheck != null) throw mappingAfterCheck;
      return null;
    }
    final int token = ++_nextCalibrationCaptureGeneration;
    try {
      final GalLookupCalibrationCaptureException? mappingBeforeSuspend =
          _calibrationSurfaceMappingFailure();
      if (mappingBeforeSuspend != null) throw mappingBeforeSuspend;
      if (!await GlobalLookupChannel.suspendForCapture(token)) {
        final GalLookupCalibrationCaptureException? mappingAfterSuspend =
            _calibrationSurfaceMappingFailure();
        if (mappingAfterSuspend != null) throw mappingAfterSuspend;
        throw const GalLookupCalibrationCaptureException(
          GalLookupCalibrationCaptureFailure.suppressionUnavailable,
        );
      }
      final GalLookupCalibrationCaptureException? mappingAfterSuspend =
          _calibrationSurfaceMappingFailure();
      if (mappingAfterSuspend != null) throw mappingAfterSuspend;
    } catch (_) {
      await GlobalLookupChannel.runWithRoute(
        route,
        () => GlobalLookupChannel.restoreAfterCapture(token),
      );
      rethrow;
    }
    return _AttachedCompositeCaptureLease(
      releaseCallback: () async {
        final bool restored = await GlobalLookupChannel.runWithRoute(
          route,
          () => GlobalLookupChannel.restoreAfterCapture(token),
        );
        if (!restored) {
          throw const GalLookupCalibrationCaptureException(
            GalLookupCalibrationCaptureFailure.restoreFailed,
          );
        }
      },
    );
  }

  /// Filter only the card sentence; never change the line used to bind audio.
  String _cardSentenceForGame(TexthookerLineEntry entry, String source) =>
      galLookupVisibleHookLineText(
        source: source,
        currentSession:
            _session.state.isActive && _session.isLineInCurrentSession(entry),
        sessionExecutable: _session.currentCaptureExecutable,
        attachedExecutable: _attachedText.executablePath,
        attachedSha256: _attachedText.executableSha256,
        profile: _attachedText.profile,
        client: _attachedText.currentClient,
      ).text;

  /// [consumeOutsideClicksOwnerHwnd]：attached 校准字形表面命中时传游戏
  /// HWND，桌面弹窗「点卡外关闭」的点击成对吞掉、不推进游戏；台词浮窗（C 表面）
  /// 不传，行为不变。
  /// [term]（分词器按 [index] 切出的词）在 [entry] 正文里的起点不由分词器回报：
  /// 只在「覆盖 [index] 的出现位置唯一」时才取，歧义就不带 ruby（宁缺毋滥）。
  List<FushiRubySpan> _rubySpansForWord(
    TexthookerLineEntry entry,
    String term,
    int index,
  ) {
    if (entry.rubySpans.isEmpty) return const <FushiRubySpan>[];
    int? found;
    for (int s = index - term.length + 1; s <= index; s++) {
      if (s < 0 || !entry.text.startsWith(term, s)) continue;
      if (found != null) return const <FushiRubySpan>[];
      found = s;
    }
    if (found == null) return const <FushiRubySpan>[];
    return rubySpansForQuery(entry.rubySpans, found, term.length);
  }

  Future<void> _onLookupText(
    String lineId,
    String text,
    int index,
    Rect? wordRect, {
    // 被点的字是不是竖排文字里的（是就把查词卡放在那一列的左 / 右侧）。null = 台词
    // 浮窗上点的，按浮窗此刻的方向；attached 表面盖的是游戏自己的横排字幕，传 false。
    bool? verticalAnchor,
    GlobalLookupPhysicalPlacement? physicalPlacement,
    GalHookCaptureLeaseFactory? captureLeaseFactory,
    int? consumeOutsideClicksOwnerHwnd,
  }) async {
    final AppModel? model = _appModel;
    final TexthookerLineEntry? entry = _session.entryById(lineId);
    if (model == null ||
        entry == null ||
        entry.text != text ||
        !_session.isLineInCurrentSession(entry)) {
      FushiToast.show(
        msg: t.game_hook_line_unavailable,
        severity: ToastSeverity.error,
      );
      return;
    }
    // 与其它点字查词入口同一把取词（拉丁词从词首起查、缩合形后半截退到整词，
    // BUG-6170 / BUG-6169）；日文仍原样交给日语分词器。
    final String term = (await lookupWordAtIndex(entry.text, index)).trim();
    if (term.isEmpty) return;
    await GlobalLookupController.instance.lookupText(
      term,
      // 「制卡后行为」归游戏那一行（反馈 9Jp-BAvUxp）。
      hostModule: ModuleId.games,
      rubySpans: _rubySpansForWord(entry, term, index),
      // 台词浮窗本身已经显示完整句子；查词卡只保留词典正文。完整 sentence 仍会
      // 进入 mining 上下文（{sentence} 回落）。
      sentence: _cardSentenceForGame(entry, entry.text),
      // 卡片锚在被点中的那个词上（native 给的屏幕逻辑 px 矩形），而不是鼠标位置：
      // 浮窗里点词跟阅读器/剪贴板面板一样是「点哪个词看哪个词」。老 native 不带
      // 矩形时为 null，自动回落到光标定位。
      anchorScreenRect: wordRect,
      verticalAnchor: verticalAnchor ?? _verticalText,
      physicalPlacement: physicalPlacement,
      miningHandler:
          ({required Map<String, String> fields, AnkiNoteHandle? updateNote}) =>
              _mineFromLookup(
                lineId: entry.id,
                fields: fields,
                updateNote: updateNote,
                captureLeaseFactory: captureLeaseFactory,
              ),
      advancedMiningHandler: _overlayAdvancedMiningHandlerFor(entry),
      consumeOutsideClicksOwnerHwnd: consumeOutsideClicksOwnerHwnd,
    );
  }

  Future<void> _onAttachedLookupText(GalAttachedLookupHitV19 hit) async {
    if (_readPreference(
          GalIngameLookupController.enabledPreferenceKey,
          PreferencesRepository.galIngameLookupEnabledDefault,
        ) !=
        true) {
      glog('gal-click: dropped reason=ingame_lookup_disabled (host)');
      return;
    }
    final List<TexthookerLineEntry> lines = _session.selectedSessionLines;
    if (lines.isEmpty) {
      glog('gal-click: dropped reason=no_session_line (host)');
      return;
    }
    final TexthookerLineEntry latest = lines.last;
    // attached hit 必须逐字对应 central sync 刚送出的当前正文。任何旧 epoch、旧
    // generation 或长度漂移已在子控制器丢弃；这里再以 session line identity 收口，
    // 从而完整复用既有查词/制卡链而不发明第二份上下文模型。
    if (latest.rubySpans.isNotEmpty || latest.text != hit.sourceText) {
      glog(
        'gal-click: dropped reason='
        '${latest.rubySpans.isNotEmpty ? 'ruby_line' : 'line_changed'} (host)',
      );
      return;
    }
    // 点击与 Shift+悬浮（hit.hover）走同一条查词链：同一字簇的重复悬浮已在
    // runner 去重。attached 表面打开的桌面弹窗必须带游戏 HWND——点卡外关闭
    // 的 down/up 成对吞掉，不得穿透推进台词。
    //
    // 制卡**不带** capture lease（反馈 U9k4hlYaNZ）：attached 的两个表面——1/255
    // alpha 字形捕获窗与桌面查词卡——都是独立的顶层 HWND，不在游戏渲染树里；游戏
    // 截图只走按窗口的捕获（`window_capture.cpp`：WGC `CreateForWindow` / PrintWindow /
    // Magpie 呈现窗），拍不到别的顶层窗（BUG-2922 探针实测）。以前这里把两者在整个
    // 采样窗口（动图最坏 8 s）里藏起来：查词卡消失、字形表面挂起不接点击、新台词
    // 延到 release 才同步——用户看到的就是「制卡没完不能点别的词、hook 文本卡住」。
    // 与台词浮窗点词那条路径（同一张桌面查词卡，从不藏）同一判据。
    await _onLookupText(
      latest.id,
      hit.sourceText,
      hit.charIndex,
      hit.wordRect,
      verticalAnchor: false,
      physicalPlacement: hit.physicalWordRect == null
          ? null
          : GlobalLookupPhysicalPlacement(
              anchorScreenRect: hit.physicalWordRect!,
              destinationViewportScreenRect: hit.destinationViewportScreen,
            ),
      consumeOutsideClicksOwnerHwnd: hit.target.targetHwnd,
    );
  }

  /// Acquires one screenshot fence spanning both independently composited
  /// surfaces used by attached lookup: the 1/255-alpha glyph catch window and
  /// the visible global dictionary card. The two exact generation tokens are
  /// kept together so a late release cannot revive either an old sentence or
  /// an old card route.
  ///
  /// Only the calibration sample capture uses this fence; attached mining no
  /// longer does (see [_onAttachedLookupText]).
  Future<GalHookCaptureLease> _acquireAttachedMiningCaptureLease({
    bool requireCard = true,
    bool allowBackgroundCalibrationCapture = false,
  }) async {
    final GlobalLookupRoute route = GlobalLookupChannel.currentRoute;
    final GalAttachedMiningCaptureLease? attachedLease = await _attachedText
        .acquireMiningCaptureLease(
          allowBackgroundCalibrationCapture: allowBackgroundCalibrationCapture,
        );
    if (attachedLease == null) {
      throw const GalHookCaptureSuppressionException(
        'the attached glyph surface is no longer current',
      );
    }

    try {
      if (!requireCard && !await GlobalLookupChannel.isShowing()) {
        return _AttachedCompositeCaptureLease(
          releaseCallback: () =>
              _attachedText.releaseMiningCaptureLease(attachedLease),
        );
      }
      final bool cardHidden = await GlobalLookupChannel.runWithRoute(
        route,
        () => GlobalLookupChannel.suspendForCapture(
          attachedLease.captureGeneration,
        ),
      );
      if (!cardHidden) {
        throw const GalHookCaptureSuppressionException(
          'the lookup card did not acknowledge capture suppression',
        );
      }
      return _AttachedCompositeCaptureLease(
        releaseCallback: () async {
          final Object? restoreError = await _restoreAttachedCaptureSurfaces(
            route,
            attachedLease,
          );
          if (restoreError != null) {
            throw GalHookCaptureSuppressionException(
              'attached capture restoration threw: $restoreError',
            );
          }
        },
      );
    } catch (error) {
      // The card call may have reached native even when the reply was lost.
      // Attempt the exact-token restore before releasing the attached surface,
      // then fail closed so no screenshot starts with ambiguous visibility.
      await _restoreAttachedCaptureSurfaces(route, attachedLease);
      if (error is GalHookCaptureSuppressionException) rethrow;
      throw GalHookCaptureSuppressionException(
        'attached capture suppression threw: $error',
      );
    }
  }

  Future<Object?> _restoreAttachedCaptureSurfaces(
    GlobalLookupRoute route,
    GalAttachedMiningCaptureLease attachedLease,
  ) async {
    Object? firstError;
    try {
      final bool restored = await GlobalLookupChannel.runWithRoute(
        route,
        () => GlobalLookupChannel.restoreAfterCapture(
          attachedLease.captureGeneration,
        ),
      );
      if (!restored) {
        firstError = StateError('lookup_card_capture_restore_rejected');
      }
    } catch (error) {
      firstError = error;
    }
    try {
      await _attachedText.releaseMiningCaptureLease(attachedLease);
    } catch (error) {
      firstError ??= error;
    }
    return firstError;
  }

  /// 游戏内查词的制卡 handler：按 native 文本代数回溯本局会话里的那一行，复用浮窗点词
  /// 完全相同的 [_mineFromLookup]（截图 / 语音 / 标签 / 压缩档全部同源）。
  ///
  /// [textGeneration] 与文本 IPC `TextSlot.seq` 同源；session controller 已把它保存到
  /// [TexthookerLineEntry.sourceSequence]。只在命中时的同一 session/HWND 内按这个身份
  /// 精确匹配，不能让重复台词或 containment 把当前截图/音频绑到另一 occurrence。
  /// 旧载荷没有 generation 时才保留原有的“当前最新行 exact → 受限 containment”回退。
  /// generation 未知时按原文回查的最近行数上界。多语言引擎一句最多吐 3~4 个变体
  /// （日文 / 译文 / ruby 读音替换），8 已盖住并留有余量，又不会扫到上一场景的同句。
  static const int _ingameMiningRecentLineWindow = 8;

  String? _resolveIngameMiningLineId(
    String line, {
    required int? textGeneration,
    required DateTime? sessionStartedAt,
    required int? targetHwnd,
  }) {
    final GalHookSessionState state = _session.state;
    if (sessionStartedAt == null ||
        targetHwnd == null ||
        state.sessionStartedAt != sessionStartedAt ||
        state.boundWindow?.hwnd != targetHwnd) {
      return null;
    }
    final List<TexthookerLineEntry> lines = _session.selectedSessionLines;
    if (lines.isEmpty) return null;
    if (textGeneration != null) {
      for (final TexthookerLineEntry entry in lines.reversed) {
        if (entry.sourceSequence == textGeneration) return entry.id;
      }
      // generation 是 occurrence 身份：有值但未命中时必须 fail closed，不能再拿相同或
      // 包含关系的文本冒充当前行。
      return null;
    }
    final TexthookerLineEntry latest = lines.last;
    if (latest.text == line) return latest.id;
    final String normalizedLine = line.replaceAll(RegExp(r'\s+'), '');
    // generation 未知（引擎 hook 在文本道里反查不到这句，发 0）时，先在最近几行里按原文
    // 精确匹配再落到 containment。只看 latest 在多语言 KiriKiri Z 上必败：引擎把译文行
    // 紧跟日文行发出，latest 恒是译文，而用户点的是日文那一行（tenshi_sz 真机，2026-09-04）。
    // 窗口有界（[_ingameMiningRecentLineWindow]）且只认逐字/去空白相等，不做包含。
    int scanned = 0;
    for (final TexthookerLineEntry entry in lines.reversed) {
      if (scanned++ >= _ingameMiningRecentLineWindow) break;
      if (entry.text == line ||
          entry.text.replaceAll(RegExp(r'\s+'), '') == normalizedLine) {
        return entry.id;
      }
    }
    final String normalizedLatest = latest.text.replaceAll(RegExp(r'\s+'), '');
    // 短串 containment 太容易误绑助词/人名；8 个 UTF-16 code unit 是保守门槛，
    // 当前真机的净句远高于此值。只有“当前最新行包含完整净句”才复用其 lineId。
    if (normalizedLine.length >= 8 &&
        normalizedLatest.contains(normalizedLine)) {
      return latest.id;
    }
    return null;
  }

  OverlayMiningHandler _ingameMiningHandlerFor(
    String line, {
    required int? textGeneration,
  }) {
    final DateTime? sessionStartedAt = _session.state.sessionStartedAt;
    final int? targetHwnd = _session.state.boundWindow?.hwnd;
    final GalIngameMiningBinding? occurrence = textGeneration == null
        ? null
        : GalIngameMiningBinding(
            textEventId: textGeneration,
            sessionStartedAt: sessionStartedAt,
            targetHwnd: targetHwnd,
            selectedLines: _session.selectedSessionLines,
          );
    return ({
      required Map<String, String> fields,
      AnkiNoteHandle? updateNote,
    }) async {
      // Windows native hits bind once at popup construction. A whitespace-only
      // redraw may fold a new seq into that same row while the popup survives;
      // preserve its occurrence, then recheck current session/HWND/selection.
      final String? resolved = occurrence != null
          ? occurrence.resolve(
              currentSessionStartedAt: _session.state.sessionStartedAt,
              currentTargetHwnd: _session.state.boundWindow?.hwnd,
              selectedLines: _session.selectedSessionLines,
            )
          : _resolveIngameMiningLineId(
              line,
              textGeneration: textGeneration,
              sessionStartedAt: sessionStartedAt,
              targetHwnd: targetHwnd,
            );
      if (resolved == null) {
        // BUG-1734：这里过去是**纯静默返回**——不 toast、不记录、不打日志。popup 侧收到
        // ankiConnect:false 同样什么都不做（assets/popup/popup.js 的 mine 分支只在
        // ankiConnect 为真时才有动作），于是用户点「制卡」后屏幕上零反馈，无法区分
        // 「制卡失败了」和「我没点到按钮」。真机上这一条把整轮 E2E 卡了很久。
        //
        // 两种失败原因必须分开报，因为用户要做的动作完全不同：
        //   本局一条台词都没有 → 多半选了一条只产出伪影的文本线程（见 BUG-1733），
        //                        要去工作台换线程；
        //   有台词但对不上当前这句 → 与浮窗点词路径同一种失败，沿用同一条文案。
        FushiToast.show(
          msg: _session.selectedSessionLines.isEmpty
              ? t.game_hook_mining_no_session_lines
              : t.game_hook_line_unavailable,
          severity: ToastSeverity.error,
        );
        return const <String, Object?>{'ankiConnect': false, 'noteId': null};
      }
      return _mineFromLookup(
        lineId: resolved,
        occurrence: occurrence,
        fields: fields,
        updateNote: updateNote,
        sentenceOverride: line,
        captureLeaseFactory: _ingameLookup.acquireMiningCaptureLease,
      );
    };
  }

  bool _advancedMiningDialogOpen = false;

  OverlayAdvancedMiningHandler _overlayAdvancedMiningHandlerFor(
    TexthookerLineEntry entry,
  ) {
    final String lineId = entry.id;
    return ({
      required AdvancedMiningHandoff handoff,
      required Map<String, String>? fields,
    }) => _openGalAdvancedMiningDialog(
      handoff: handoff,
      baseFields: fields,
      resolveLineId: () {
        final TexthookerLineEntry? live = _session.entryById(lineId);
        return live != null && _session.isLineInCurrentSession(live)
            ? live.id
            : null;
      },
      dismissLookup: () => GlobalLookupChannel.hide(),
    );
  }

  OverlayAdvancedMiningHandler _ingameAdvancedMiningHandlerFor(
    String line, {
    required int? textGeneration,
  }) {
    final DateTime? sessionStartedAt = _session.state.sessionStartedAt;
    final int? targetHwnd = _session.state.boundWindow?.hwnd;
    final GalIngameMiningBinding? occurrence = textGeneration == null
        ? null
        : GalIngameMiningBinding(
            textEventId: textGeneration,
            sessionStartedAt: sessionStartedAt,
            targetHwnd: targetHwnd,
            selectedLines: _session.selectedSessionLines,
          );
    return ({
      required AdvancedMiningHandoff handoff,
      required Map<String, String>? fields,
    }) => _openGalAdvancedMiningDialog(
      handoff: handoff,
      baseFields: fields,
      resolveLineId: () => occurrence != null
          ? occurrence.resolve(
              currentSessionStartedAt: _session.state.sessionStartedAt,
              currentTargetHwnd: _session.state.boundWindow?.hwnd,
              selectedLines: _session.selectedSessionLines,
            )
          : _resolveIngameMiningLineId(
              line,
              textGeneration: textGeneration,
              sessionStartedAt: sessionStartedAt,
              targetHwnd: targetHwnd,
            ),
      occurrence: occurrence,
      sentenceOverride: line,
      dismissLookup: _ingameLookup.dismissActiveLookup,
    );
  }

  /// Galgame 查词框（台词浮窗 / 附着表面 / 游戏内嵌查词卡）点击「高级制卡」：
  /// 1. 收起当前查词框并立刻冻结一帧干净的游戏画面（赶在唤起主窗盖住游戏前）；
  /// 2. 把 Fushi 主窗唤到前台，直接在当前页面上弹 [showAdvancedMiningDialog]
  ///    （不跳去查词页、不重查词典，预填字段直接取自查词框传来的 payload）；
  /// 3. 确认后走 [_mineFromLookup] 完整保留游戏语音、截图 / 全图打码与游戏统计；
  /// 4. 无论确认还是取消，关窗后自动最小化主窗把前台焦点交还给游戏。
  Future<void> _openGalAdvancedMiningDialog({
    required AdvancedMiningHandoff handoff,
    required Map<String, String>? baseFields,
    required String? Function() resolveLineId,
    required Future<void> Function() dismissLookup,
    GalIngameMiningBinding? occurrence,
    String? sentenceOverride,
  }) async {
    if (_advancedMiningDialogOpen) return;
    final AppModel? model = _appModel;
    if (model == null) return;
    final String? lineId = resolveLineId();
    if (lineId == null) {
      FushiToast.show(
        msg: _session.selectedSessionLines.isEmpty
            ? t.game_hook_mining_no_session_lines
            : t.game_hook_line_unavailable,
        severity: ToastSeverity.error,
      );
      return;
    }
    _advancedMiningDialogOpen = true;
    bool raisedMainWindow = false;
    try {
      await dismissLookup();
      GalHookLineScreenshot? frozenStill;
      final Future<Uint8List?> stillFuture = _miningCoordinator
          .captureBoundWindowStill()
          .then((Uint8List? png) {
            if (png != null && png.isNotEmpty) {
              frozenStill = GalHookLineScreenshot(
                lineId: lineId,
                pngBytes: png,
              );
            }
            return png;
          });
      // 在把主窗唤到前台之前先拿到当前游戏的干净静帧，避免遮挡或独占全屏最小化后截不到。
      await stillFuture;

      await DesktopLookupService.instance.bringMainWindowToFront();
      raisedMainWindow = true;
      final BuildContext? dialogContext = model.navigatorKey.currentContext;
      if (dialogContext == null || !dialogContext.mounted) return;
      final ProviderContainer container = ProviderScope.containerOf(
        dialogContext,
        listen: false,
      );

      final TexthookerLineEntry? entry = _session.entryById(lineId);
      final String cardSentence = entry == null
          ? (sentenceOverride ?? '')
          : _cardSentenceForGame(entry, sentenceOverride ?? entry.text);
      final Map<String, String> effectiveBaseFields = <String, String>{
        if (baseFields != null) ...baseFields,
        if (baseFields == null || (baseFields['expression'] ?? '').isEmpty)
          'expression': handoff.expression,
        if (baseFields == null || (baseFields['reading'] ?? '').isEmpty)
          'reading': handoff.reading,
        if (baseFields == null || (baseFields['matched'] ?? '').isEmpty)
          'matched': handoff.matched,
        if (cardSentence.isNotEmpty) 'sentence': cardSentence,
      };

      final AdvancedMiningDeckSection deck =
          await loadAdvancedMiningDeckSectionFromContainer(container);
      final AdvancedMiningFieldsSection? fieldsSection =
          await loadAdvancedMiningFieldsSectionFromContainer(
            container,
            fetchPayload: () async => effectiveBaseFields,
            fallbackSentence: () => cardSentence,
          );
      if (!dialogContext.mounted) return;

      final List<TexthookerLineEntry> live = TexthookerService.instance.entries;
      final bool historical = live.isEmpty || live.last.id != lineId;
      final GalMiningSettings mining = model.galMiningSettingsForGame(
        _session.activityGameKey,
      );
      final String audioReading = handoff.reading.isEmpty
          ? handoff.expression
          : handoff.reading;
      final WordAudioRequest wordAudio = handoff.wordAudio.expression.isEmpty
          ? WordAudioRequest(
              expression: handoff.expression,
              reading: audioReading,
              matched: handoff.matched,
            )
          : handoff.wordAudio;

      await showAdvancedMiningDialog(
        context: dialogContext,
        capabilities: AdvancedMiningCapabilities(
          matched: handoff.matched,
          expression: handoff.expression.isEmpty ? null : handoff.expression,
          deck: deck,
          fields: fieldsSection,
          layout: model.prefsRepo.advancedMiningLayout,
          setLayout: model.prefsRepo.setAdvancedMiningLayout,
          wordAudio: handoff.expression.isEmpty
              ? null
              : buildAdvancedMiningWordAudioSection(
                  initialChoice: wordAudio.choice,
                  listChoices: () =>
                      listWordAudioWebViewChoices(model, wordAudio),
                  refreshSource: (int sourceIndex) =>
                      listWordAudioWebViewChoicesForSource(
                        model,
                        wordAudio,
                        sourceIndex,
                      ),
                ),
          sections: AdvancedMiningSections(
            stillImage: AdvancedMiningStillImageSection(
              loadImage: () => stillFuture,
              historicalLine: historical,
            ),
          ),
          onConfirm:
              (MiningRequestOverrides overrides, {String? wordAudioUrl}) async {
                final Map<String, String> finalFields = applyConfirmMineChoices(
                  effectiveBaseFields,
                  overrides: overrides,
                  wordAudioUrl: wordAudioUrl,
                );
                await writeDictionaryMediaCache(
                  finalFields['dictionaryMedia'] ?? '',
                );
                final Map<String, Object?> reply = await _mineFromLookup(
                  lineId: lineId,
                  occurrence: occurrence,
                  fields: finalFields,
                  updateNote: null,
                  sentenceOverride: sentenceOverride,
                  providedLineScreenshot: mining.imageMode.isStill
                      ? frozenStill
                      : null,
                );
                if (reply['ankiConnect'] == true && reply['queued'] != true) {
                  unawaited(
                    recordOverlayMinedStats(
                      model,
                      finalFields,
                      AnkiNoteHandle.fromMap(reply),
                      resolveMineSentence(finalFields, cardSentence),
                    ),
                  );
                }
                // _mineFromLookup 已通过 toast 汇报过具体成败原因，这里恒返回 true 避免
                // 对话框再补弹一条「找不到制卡按钮」的误报提示。
                return true;
              },
        ),
      );
    } finally {
      _advancedMiningDialogOpen = false;
      if (raisedMainWindow) {
        await DesktopLookupService.instance.minimizeMainWindow();
      }
    }
  }

  Future<Map<String, Object?>> _mineFromLookup({
    required String lineId,
    required Map<String, String> fields,
    required AnkiNoteHandle? updateNote,
    String? sentenceOverride,
    GalIngameMiningBinding? occurrence,
    GalHookCaptureLeaseFactory? captureLeaseFactory,
    GalHookLineScreenshot? providedLineScreenshot,
  }) async {
    final AppModel? model = _appModel;
    if (model == null) {
      return const <String, Object?>{'ankiConnect': false, 'noteId': null};
    }
    FushiToast.showMine(
      msg: t.card_mining_pending,
      status: MineToastStatus.pending,
      term: fields['expression'],
      reading: fields['reading'],
    );
    final BaseAnkiRepository repo = model.miningAnkiRepository;
    final TexthookerLineEntry? entry = _session.entryById(lineId);
    // 反馈 uEnwXmBIR0：用户在查词卡「编辑例句后制卡」里改过的例句原样上卡，不再按台词行
    // 重新取句 / 过滤；台词行仍用来对齐游戏画面与语音。
    final String? editedSentence = editedMineSentenceOf(fields);
    final String? cardSentence =
        editedSentence ??
        (entry == null
            ? sentenceOverride
            : _cardSentenceForGame(entry, sentenceOverride ?? entry.text));
    // 全局 gal 制卡设置 + 当前游戏的覆盖层（反馈 3dRZdakRdJ）。
    final GalMiningSettings mining = model.galMiningSettingsForGame(
      _session.activityGameKey,
    );
    final PreferencesRepository prefs = model.prefsRepo;
    final GalHookMiningTicket ticket = await _miningCoordinator.startMineLine(
      lineId: lineId,
      fields: fields,
      sentenceOverride:
          editedSentence != null ||
              sentenceOverride != null ||
              (entry != null && cardSentence != entry.text)
          ? cardSentence
          : null,
      occurrence: occurrence,
      compression: MiningMediaCompression.resolve(
        imageTier: prefs.miningImageQuality,
        audioTier: prefs.miningAudioQuality,
        audioFormat: prefs.miningAudioFormat,
        format: mining.animatedFormat,
      ),
      repo: repo,
      updateNote: updateNote,
      addTitleTag: prefs.autoAddBookNameToTags,
      // gal 制卡有两个入口：本浮窗与 texthooker 页。两处必须逐字同形地透传同一组
      // 偏好，否则同一个设置在一个入口生效、另一个入口静默用默认值（协调器的
      // `imageMode`/`animatedFormat` 默认 gif 会把漏传吞成「看着正常的旧行为」）。
      imageMode: mining.imageMode,
      animatedFormat: mining.animatedFormat,
      originalResolution: prefs.galMiningAnimatedOriginal,
      stillFormat: mining.stillFormat,
      clipFormat: mining.clipFormat,
      audioLimit: mining.audioLimit,
      captureLeaseFactory: captureLeaseFactory,
      providedLineScreenshot: providedLineScreenshot,
    );
    final String mineSentence = resolveMineSentence(fields, cardSentence ?? '');
    // 反馈 y90oiVojic：弹窗只陪到**采样**结束（画面与句音必须趁台词还在屏上拿）。编码
    // （默认 avif 动图的 ffmpeg）+ 写卡要好几秒，以前弹窗一直等它，按钮锁着、提示成功
    // 前挖不了下一句。新卡现在回 `queued`（按钮立刻变「已加入制卡队列」的 ✓ 并解锁），
    // 结局在落地时报，失败结果卡带「重试」——与在线视频后台制卡同一模式。
    //
    // 仍然陪等的两种：采样就已失败（结论现成，原因要就地回给弹窗）；覆写既有卡
    // （popup.js 的 updateEntry 路径不认 queued，且卡本来就在，与视频覆写同口径）。
    if (ticket.captured && updateNote == null) {
      // review-gal-overlay-mine-fail：记下这张卡由哪条查词路由（哪个覆盖窗）发起，结局
      // 落地时推回那里——弹窗撤掉「已加入」、就地说原因（全屏游戏里看不到主窗 toast，
      // BUG-1908）；同一弹窗再点 ✓ 的 queueOverwrite 也照这本台账如实回答。
      final GlobalLookupRoute origin = GlobalLookupChannel.currentRoute;
      final QueuedMineTicket queued = OverlayQueuedMines.begin(
        expression: fields['expression'] ?? '',
        reading: fields['reading'] ?? '',
        route: origin,
        // 落地那一刻这张卡还在不在（关卡 / 换词都会作废这条 route）：不在就改在台词
        // 浮窗上报失败（拍板台 pr4413-mine-fail-closed-card）。
        originOnScreen: () =>
            GlobalLookupController.instance.mineOriginOnScreen(origin),
      );
      unawaited(
        _landLookupMineInBackground(
          ticket.result,
          queued: queued,
          model: model,
          fields: fields,
          sentence: mineSentence,
        ),
      );
      // 回包带上本次凭据：落地推来的结局凭它认领发起的那颗按钮（结局先到也不丢）。
      return queued.queuedPopupReply(GalHookMiningResult.queuedPopupReply);
    }
    return _reportLookupMine(
      await ticket.result,
      repo: repo,
      fields: fields,
      updateNote: updateNote,
    );
  }

  /// 后台写卡落地：报结果（主窗 toast：成功 / 失败 + 重试；同时把结局推回发起它的
  /// 覆盖窗 [queued]，弹窗就地翻面 / 说原因），成功时补记统计并让正在显示这个词的
  /// 应用内弹窗重问制卡态。弹窗拿到的是 `queued`，bridge 不会替它记统计（只认
  /// `ankiConnect: true`），所以统计在这里、落地时记，恰好一次。
  Future<void> _landLookupMineInBackground(
    Future<GalHookMiningResult> pending, {
    required QueuedMineTicket queued,
    required AppModel model,
    required Map<String, String> fields,
    required String sentence,
  }) async {
    GalHookMiningResult result;
    try {
      result = await pending;
    } catch (error, stack) {
      // 收尾队列本身永不抛（SerialJobQueue 兜底）；这里防的是将来换实现。
      ErrorLogService.instance.log(
        'GalHookTextOverlayController.landLookupMine',
        error,
        stack,
      );
      result = GalHookMiningResult(
        failureStage: GalHookMiningFailureStage.internal,
        failureReason: '$error',
      );
    }
    final GalHookRetryWrite? retryWrite = result.retryWrite;
    // 用同一份画面与句音重写（游戏画面早已换了，不能重新采样）。沿用同一张 [queued]：
    // 查词卡上那颗按钮凭同一个 token 认领重写的结局。
    final VoidCallback? rewrite = retryWrite == null
        ? null
        : () {
            FushiToast.showMine(
              msg: t.card_mining_pending,
              status: MineToastStatus.pending,
              term: fields['expression'],
              reading: fields['reading'],
            );
            unawaited(
              _landLookupMineInBackground(
                retryWrite(repo: model.miningAnkiRepository),
                queued: queued,
                model: model,
                fields: fields,
                sentence: sentence,
              ),
            );
          };
    final Map<String, Object?> reply = _reportLookupMine(
      result,
      repo: model.miningAnkiRepository,
      fields: fields,
      updateNote: null,
      // toast 的「重试」与查词卡上的 + 共用台账里同一个一次性入口：谁先点谁生效，
      // 另一处再点不会写出第二张。
      retry: rewrite == null
          ? null
          : () => OverlayQueuedMines.retry(queued.token),
    );
    // 主窗 toast 在游戏全屏时看不见：同一个结局（含失败原因）推回发起它的查词卡；
    // 失败且还能重写时，卡上的 + 就是「重试」（全屏游戏里唯一看得见的重试入口）。
    unawaited(OverlayQueuedMines.settle(queued, reply, rewrite: rewrite));
    // 拍板台 pr4413-mine-fail-closed-card（选 b）：用户挖完就关卡、继续推剧情时上面
    // 那一推落空，失败改在台词浮窗上闪一条（游戏里唯一还在屏上的 Fushi 表面）。
    // 失败还能重写时胶囊就是「重试」——与卡上的 + / toast 的「重试」共用同一个一次性
    // 入口（[OverlayQueuedMines.retry]），谁先点谁生效。
    final QueuedMineSettlement? unseen = OverlayQueuedMines.unseenFailure(
      queued,
      reply,
      retryable: rewrite != null,
    );
    // 这次落地是不是用户在胶囊上点的重试：是就把结局（成功也算）报回胶囊，用户在
    // 游戏里点了重试，就得在游戏里看到它成没成。
    final bool retriedFromCaption = _captionRetryTokens.remove(queued.token);
    if (unseen != null) {
      unawaited(_flashMineFailureOnCaption(unseen));
    } else if (retriedFromCaption &&
        result.success &&
        MineNotices.shown(MineToastStatus.added)) {
      unawaited(
        _flashCaptionNotice(
          text: t.game_hook_overlay_mine_retry_added(
            term: (fields['expression'] ?? '').trim(),
          ),
          tone: GalHookNoticeTone.confirm,
          hold: FushiNoticeDwell.mineResult,
        ),
      );
    }
    if (!result.success) return;
    unawaited(
      recordOverlayMinedStats(model, fields, result.outcome?.note, sentence),
    );
    // 弹窗手里是「已加入」：卡真正进 Anki 是现在，让还开着的应用内弹窗重问一次。
    MinedStateSignal.instance.notifyWord(fields['expression'] ?? '');
  }

  /// 用户在台词浮窗胶囊上点过「重试」、结局还没落地的后台写卡（[QueuedMineTicket.token]）。
  /// 落地时取走：成功也回报到胶囊上（见 [_landLookupMineInBackground]）。
  final Set<int> _captionRetryTokens = <int>{};

  /// 在台词浮窗上闪一条后台写卡失败（[failure] 来自 [OverlayQueuedMines.unseenFailure]：
  /// 发起它的查词卡已不在屏上）。还能重写时胶囊带「点按重试」，点它走
  /// [OverlayQueuedMines.retry] 的一次性入口；否则点它只收起。
  Future<void> _flashMineFailureOnCaption(QueuedMineSettlement failure) {
    final String term = failure.expression.trim();
    final String reason = failure.message ?? t.card_export_failed;
    // 只有还能重写的失败才给重试入口（token 是那张一次性入口的凭据）。
    final int? token = failure.retryable ? failure.token : null;
    return _flashCaptionNotice(
      text: token != null
          ? t.game_hook_overlay_mine_failed_retry(term: term, reason: reason)
          : t.game_hook_overlay_mine_failed(term: term, reason: reason),
      tone: GalHookNoticeTone.error,
      hold: FushiNoticeDwell.mineFailed,
      onTap: token != null
          ? () {
              _captionRetryTokens.add(token);
              // 入口已被卡上的 + / toast 的「重试」取走：那边的结局自会回报。
              if (!OverlayQueuedMines.retry(token)) {
                _captionRetryTokens.remove(token);
              }
            }
          : null,
    );
  }

  /// 原生浮窗此刻该不该做淡变：与主窗同一判据（墨水屏 / 系统减弱动态 → 不做）。
  bool _motionEnabled() {
    final BuildContext? context = _appModel?.navigatorKey.currentContext;
    return context != null && context.mounted
        ? fushiMotionEnabled(context)
        : !(_currentTheme()?.extension<FushiEinkTheme>()?.einkMode ?? false);
  }

  /// 在台词浮窗底部闪一枚提示胶囊。浮窗没开着就不闪——主窗 toast 照旧说过了。
  Future<void> _flashCaptionNotice({
    required String text,
    required GalHookNoticeTone tone,
    required Duration hold,
    VoidCallback? onTap,
  }) async {
    if (!_started || !_visible) return;
    final ThemeData? theme = _currentTheme();
    final GalHookNoticeColors colors = galHookNoticeColors(theme, tone: tone);
    final bool motion = _motionEnabled();
    try {
      await GalHookTextOverlayChannel.flashNotice(
        text: text,
        backgroundColor: colors.background,
        textColor: colors.text,
        enterMs: motion ? FushiMotion.medium.inMilliseconds : 0,
        holdMs: hold.inMilliseconds,
        exitMs: motion ? FushiMotion.short.inMilliseconds : 0,
        onTap: onTap,
      );
    } catch (error, stack) {
      ErrorLogService.instance.log(
        'GalHookTextOverlayController.flashCaptionNotice',
        error,
        stack,
      );
    }
  }

  /// 把一次 gal 查词制卡的结局告诉用户（toast），并返回给弹窗的回包。陪等与后台两条
  /// 路共用；[retry] 只在后台路径上给（弹窗早已放手，结果卡是唯一的重来入口）。
  Map<String, Object?> _reportLookupMine(
    GalHookMiningResult result, {
    required BaseAnkiRepository repo,
    required Map<String, String> fields,
    required AnkiNoteHandle? updateNote,
    VoidCallback? retry,
  }) {
    final MineNoticeAction? retryAction = retry == null
        ? null
        : MineNoticeAction(label: t.card_notice_retry, onPressed: retry);
    if (result.aborted) {
      // 按停在哪一步分流（行失效 / 没绑窗口 / 截图 / 音频门禁 / 写卡被引擎中止），
      // 不把所有 abort 都报成「窗口截图失败」；与 texthooker 页入口共用同一函数。
      final String abortMessage = galHookMiningAbortMessage(result);
      FushiToast.showMine(
        msg: abortMessage,
        status: MineToastStatus.failed,
        term: fields['expression'],
        reading: fields['reading'],
        action: retryAction,
      );
      // BUG-1908：同一句话也回给浮窗——游戏全屏时主 app 窗在后台，上面那个 toast
      // 用户看不见。
      return result.toPopupReply(message: abortMessage);
    }
    final MineOutcome outcome = result.outcome!;
    final described = describeMineOutcome(
      outcome,
      overwrite: updateNote != null,
    );
    FushiToast.showMine(
      msg: described.message,
      status: described.status,
      detail: described.detail,
      term: fields['expression'],
      reading: fields['reading'],
      // 反馈 JNyykxvuY9：成功带「撤销」；进待发队列带「查看队列」；复习库要升级带「打开复习」。
      // 后台写卡失败带「重试」（反馈 y90oiVojic）。
      action: retryAction != null && described.status == MineToastStatus.failed
          ? retryAction
          : mineResultToastAction(
              repo,
              outcome,
              expression: fields['expression'],
              overwrite: updateNote != null,
            ),
    );
    // BUG-1908：失败时把 describeMineOutcome 算出的**同一句**本地化文案回给浮窗。
    // 成功不带（浮窗靠 ➕→✓ 翻转表达成功，不需要多一条提示）。
    final String? failureMessage = described.success ? null : described.message;
    if (result.sentenceAudioMissing) {
      // 卡片建成了、只是缺句子音频 = 部分成功。
      FushiToast.show(
        msg: t.game_card_sentence_audio_missing,
        severity: ToastSeverity.warning,
      );
    }
    if (result.unmappedTokens.isNotEmpty) {
      FushiToast.show(
        msg:
            '${t.game_card_mapping_missing}: '
            '${result.unmappedTokens.join(', ')}',
        severity: ToastSeverity.warning,
      );
    }
    return result.toPopupReply(message: failureMessage);
  }
}

class _AttachedCompositeCaptureLease implements GalHookCaptureLease {
  _AttachedCompositeCaptureLease({required this.releaseCallback});

  final Future<void> Function() releaseCallback;
  bool _released = false;
  Future<void>? _releaseFuture;

  @override
  Future<void> release() {
    if (_released) return Future<void>.value();
    final Future<void>? pending = _releaseFuture;
    if (pending != null) return pending;
    final Future<void> operation = _releaseOnce();
    _releaseFuture = operation;
    return operation;
  }

  Future<void> _releaseOnce() async {
    try {
      await releaseCallback();
      _released = true;
    } finally {
      _releaseFuture = null;
    }
  }
}
