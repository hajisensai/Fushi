import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassSwipeAction, GlassSwipeActions;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart'
    show
        HardwareKeyboard,
        KeyDownEvent,
        KeyEvent,
        KeyRepeatEvent,
        PointerHoverEvent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/lookup/lookup_popup_pop_scope.dart';
import 'package:fushi/src/anki/mined_card_undo.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/prefs_core_access.dart';
import 'package:fushi/src/utils/misc/ruby_markup.dart' show rubySpansForQuery;
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show VideoMiningImageMode;
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/lookup/gal_hook_text_overlay_controller.dart';
import 'package:fushi/src/lookup/gal_lookup_surface_profile.dart';
import 'package:fushi/src/lookup/overlay_stat_source.dart'
    show overlayMinedSentenceGameOrigin;
import 'package:fushi/src/lookup/captured_context_sentences.dart';
import 'package:fushi/src/lookup/sentence_extraction.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/mining/gal_hook_mining_failure_text.dart';
import 'package:fushi/src/mining/gal_hook_failure_text.dart';
import 'package:fushi/src/mining/magpie_upscaling_service.dart';
import 'package:fushi/src/mining/magpie_upscaling_text.dart';
import 'package:fushi/src/mining/gal_audio_tracks_panel.dart';
import 'package:fushi/src/mining/gal_hook_mining_coordinator.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/gal_mining_settings.dart';
import 'package:fushi/src/mining/gal_ocr_line_source.dart';
import 'package:fushi/src/mining/gal_ocr_recognizer.dart';
import 'package:fushi/src/mining/gal_ocr_region_flow.dart';
import 'package:fushi/src/mining/gal_ocr_region_picker.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/mining/galgame_audio_source.dart';
import 'package:fushi/src/mining/galgame_helper_installer.dart';
import 'package:fushi/src/mining/galgame_hook_code_profile.dart';
import 'package:fushi/src/mining/galgame_japanese_locale.dart';
import 'package:fushi/src/mining/galgame_japanese_locale_text.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/pages/implementations/games/galgame_home_blocks.dart';
import 'package:fushi/src/mining/galgame_text_process.dart';
import 'package:fushi/src/mining/window_capture_channel.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/models/module_registry.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/gal_text_process_editor_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/lookup/gal_attached_text_controller.dart';
import 'package:fushi/src/pages/implementations/gal_capture_setup_dialog.dart';
import 'package:fushi/src/pages/implementations/gal_attached_lookup_workbench.dart';
import 'package:fushi/src/pages/implementations/gal_workbench_chrome.dart';
import 'package:fushi/src/pages/implementations/game_shared.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show AdvancedMineFields, MinePopupResult;
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show focusedEditableText;
import 'package:fushi/src/shortcuts/input_binding.dart' show activeModifierKeys;
import 'package:fushi/src/shortcuts/shortcut_surface.dart'
    show KeyboardShortcutInput;
import 'package:fushi/src/shortcuts/surface_shortcut_dispatch.dart'
    show tryDictionaryPopupShortcut;
import 'package:fushi/src/shortcuts/text_field_key_ownership.dart'
    show keyTypesIntoFocusedTextField;
import 'package:fushi/src/shortcuts/shortcut_action.dart' show ShortcutAction;
import 'package:fushi/src/sync/texthooker_service.dart';
import 'package:fushi/src/sync/texthooker_word_cache.dart';
import 'package:fushi/src/sync/texthooker_ws_client.dart';
import 'package:fushi/src/utils/misc/desktop_audio_playback.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/utils/misc/lookup_dismiss_barrier.dart';
import 'package:fushi/src/utils/misc/smooth_wheel_scroll.dart'
    show WheelScrollForwarder;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/fushi_apple_surface.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_dropdown.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_masthead_scaffold.dart'
    show FushiMastheadScaffold;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_tag.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/pages/implementations/shared_lookup_popup_host.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi_core/fushi_core.dart'
    show ProfileMediaKind, kStatSourceGame;
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:fushi/src/utils/components/fushi_glass_surface.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:flutter/rendering.dart' show RenderParagraph, RenderProxyBox;
import 'package:fushi/src/utils/content_text_direction.dart';
import 'package:fushi/src/utils/shaped_lookup_text.dart';
import 'package:fushi/src/media/video/subtitle_touch_lookup.dart'
    show SubtitleGlyphHitArea;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:fushi_engine/srs/srs_lookup_events.dart';
import 'package:fushi/src/utils/components/settings_shared.dart'
    show SettingsFieldGroup;
import 'package:fushi/src/utils/components/fushi_latest_list.dart';

// Cupertino（iOS 27 / macOS 27）捕获工作台：外观独立成 part，业务状态与动作
// 仍只在 [_TexthookerPageState] 一处（两套外观摆放同一份数据与回调）。
part 'games/apple/apple_workbench_layout.part.dart';
part 'games/apple/apple_workbench_sidebar.part.dart';
part 'games/apple/apple_workbench_lines.part.dart';
part 'games/apple/apple_workbench_inspector.part.dart';
part 'games/apple/apple_workbench_pages.part.dart';

/// fallback 制卡（非外部窗口/非 Windows，走普通 in-app popup 制卡）也要带上当前活跃
/// hook 台词作 sentence，否则挖出的卡 `{sentence}` 恒空（BUG-954）。仅在 [fields] 未自带
/// 非空 sentence 且存在 [activeSentence] 时注入，不覆盖调用方已提供的句子。
@visibleForTesting
Map<String, String> injectActiveSentence(
  Map<String, String> fields,
  String? activeSentence,
) {
  if (activeSentence == null || activeSentence.isEmpty) {
    return fields;
  }
  if ((fields['sentence'] ?? '').isNotEmpty) {
    return fields;
  }
  return Map<String, String>.from(fields)..['sentence'] = activeSentence;
}

String _selectedThreadPreview(
  List<TexthookerTextThread> threads,
  String? selectedKey,
) {
  if (selectedKey == null) return '';
  for (final TexthookerTextThread thread in threads) {
    if (thread.key == selectedKey) return thread.displayPreviewText ?? '';
  }
  return '';
}

/// 文本处理编辑器的样例行。
///
/// 首选 [processInput]：产出**当前字幕**那一行的管线输入原文
/// （`GalHookSessionController.selectedLineProcessInput`）。选定线程的 native 预览槽只是
/// 该线程自己最近一次 Output，而字幕吃的还可能是同 hook 面兄弟线程的行、或渐进折叠后
/// 留下的更长旧快照——拿预览槽当样例，预览「正常」而字幕是另一份输入的结果（BUG-4029）。
///
/// 还没有经管线入库的字幕行时才回落 native 预览行，再回落已发布台词。刻意**不以已发布
/// 台词（`latestText`）为首选**——那已经是管线处理**之后**的结果，拿它当样例等于把管线
/// 套两遍。
String _selectedThreadSample(
  List<TexthookerTextThread> threads,
  String? selectedKey, {
  String? processInput,
}) {
  if (processInput != null && processInput.isNotEmpty) return processInput;
  if (selectedKey == null) return '';
  for (final TexthookerTextThread thread in threads) {
    if (thread.key == selectedKey) {
      return thread.previewText ?? thread.latestText ?? '';
    }
  }
  return '';
}

/// texthooker 捕获工作台：实时展示 WebSocket 收到的文本行，逐词查词 + 挖词。
///
/// 订阅单例 [TexthookerService]（ChangeNotifier）实时刷新文本行；每行经日语分词
/// 成可点 span，点击后经 [DictionaryPageMixin.pushNestedPopup] 弹查词浮层，挖词
/// 复用 mixin 的 Anki 逻辑。
class TexthookerPage extends ConsumerStatefulWidget {
  const TexthookerPage({
    super.key,
    this.embedded = false,
    this.captureSetupEnabled = true,
    this.onShowLibrary,
    this.onShowDiagnostics,
    this.navigation,
  });

  /// 嵌入 [HomeGamePage] 时不再创建第二层 Scaffold/AppBar。
  final bool embedded;
  final bool captureSetupEnabled;
  final VoidCallback? onShowLibrary;
  final VoidCallback? onShowDiagnostics;

  /// 嵌入页头主位的分区页签（非 Windows 桌面的 games 模块用它在「串流库 / 台词」
  /// 间切换）。非空时取代默认标题与 [onShowLibrary] 返回键。
  final Widget? navigation;

  @override
  ConsumerState<TexthookerPage> createState() => _TexthookerPageState();
}

/// 一次制卡从页面读走的东西：当前台词、它的可见文字、走不走外部窗口取图取音，以及高级制卡
/// 对话框里打码的那一帧。
typedef _GameMiningInputs = ({
  TexthookerLineEntry? line,
  String? lineText,
  String? activeSentence,
  bool externalWindow,
  GalHookLineScreenshot? previewStill,
  String? gameKey,
});

class _TexthookerPageState extends ConsumerState<TexthookerPage>
    with
        StateResourceScope<TexthookerPage>,
        DictionaryPageMixin,
        WidgetsBindingObserver,
        SharedLookupPopupOwnerState<TexthookerPage> {
  /// 查词弹窗栈与根 Overlay 浮层宿主。首页外壳里与查词 tab 共用同一个（只有一个常驻
  /// 热槽 WebView，拍板台 design-shared-lookup-webview）；外壳外（串流副屏等）私有一个。
  late final SharedLookupPopupHost _popupHost;

  /// 外壳外私有的宿主（本页负责销毁）；共用时为 null。
  SharedLookupPopupHost? _ownedPopupHost;

  DictionaryPopupController get _popup => _popupHost.controller;
  final FushiLatestListController _scroll = FushiLatestListController();

  /// 本平台能不能跑 hook 注入 / 捕获 / 窗口绑定（只有 Windows）。非 Windows 桌面
  /// 只用本页看外部 WebSocket texthooker 推来的台词，所有 hook 控件隐藏。判据只在
  /// [GamesModuleForm]，经 [platformServicesProvider] 取平台元组（测试可注入）。
  bool get _hookCapture => GamesModuleForm.on(
    isWindows: ref.read(platformServicesProvider).isWindows,
  ).supportsHookCapture;

  final GalHookSessionController _session = GalHookSessionController.instance;

  /// BUG-1799：「已制卡」徽章向 Anki 复核的单次在途守卫。切回前台可能连发多次
  /// （resumed 事件 + 首帧），复核本身是一次网络往返，重入只会白打。
  bool _revalidatingMined = false;
  String? _activeLineId;
  String? _activeSentence;
  final MiningSentenceDraft _miningDraft = MiningSentenceDraft();
  bool _followLive = true;
  int _unreadLines = 0;
  String? _lastObservedLineId;

  /// 「新句自动查词」开关（反馈 q9Jcu_Zr2_，偏好 `texthooker_auto_lookup_new_lines`，
  /// 默认关）。现读偏好，chip 切换与切配置都当场生效。
  bool get _autoLookupNewLines =>
      ref.read(preferencesRepositoryProvider).texthookerAutoLookupNewLines;

  /// 待自动查词的那句与起查字（整行 UTF-16 下标）。build 时据此把
  /// [_autoLookupAnchorKey] 挂到该字的命中区上，帧后按它的真实矩形弹卡。
  ({String lineId, int charIndex})? _autoLookupTarget;
  final GlobalKey _autoLookupAnchorKey = GlobalKey(
    debugLabel: 'texthooker-auto-lookup-anchor',
  );

  /// galgame 引擎-hook 启动的**再入守卫**：一次启动含选文件、位数探测、helper 确认/下载对话框、
  /// 注入会话等多个 await，可持续数秒。没有守卫时重复点击会叠出多个下载确认对话框。
  bool _launchingGalHook = false;

  /// 每个捕获会话只自动弹一次首次设置；手动关闭后不反复打扰。新会话由
  /// sessionStartedAt 区分，候选线程出现且仍未选中时才弹，避免空白弹窗。
  DateTime? _captureSetupShownForSession;
  bool _captureSetupDialogOpen = false;
  bool _captureSetupDialogScheduled = false;

  /// 实时台词列表的筛选维度（全部 / 有音频 / 已制卡 / 已收藏）。与线程下拉正交叠加。
  TexthookerLineFilter _lineFilter = TexthookerLineFilter.all;

  /// Cupertino macOS 档：用户用工具栏按钮手动打开的 Inspector（无选中行时也展开，
  /// 显示「未选择台词」占位）。选中一句时 Inspector 无论如何都展开。
  bool _appleInspectorPinned = false;

  /// 正在行内试听的行 id；null = 未在试听（样式对齐诊断页逐轨试听）。
  String? _previewingLineId;

  /// 试听播完把按钮从「停止」复位回「播放」的定时器。资源原件时长未知（durationMs
  /// 0）时按 [_kLinePreviewMaxMs] 上限兜底复位。
  Timer? _linePreviewResetTimer;

  /// 资源原件（OGG/WAV）时长未知时的复位上限：galgame 单句语音极少超过它。
  static const int _kLinePreviewMaxMs = 15000;

  /// 行内试听 / 停止：经 controller 取该行已配音频（game_resource 原件直接播，
  /// PCM/loopback 冻结切片拼 WAV），只读不改行状态、不碰制卡链路。
  Future<void> _toggleLinePreview(TexthookerLineEntry line) async {
    if (_previewingLineId == line.id) {
      _linePreviewResetTimer?.cancel();
      setState(() => _previewingLineId = null);
      await DesktopAudioPlayback.stop();
      return;
    }
    final GalTrackPreview? preview = await _session.exportLineAudioPreview(
      line.id,
    );
    if (!mounted) return;
    if (preview == null) {
      FushiToast.show(
        msg: t.game_line_preview_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    final bool started = await DesktopAudioPlayback.playFile(preview.filePath);
    if (!mounted) return;
    if (!started) {
      FushiToast.show(
        msg: t.game_line_preview_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    _linePreviewResetTimer?.cancel();
    setState(() => _previewingLineId = line.id);
    final int resetMs = preview.durationMs > 0
        ? preview.durationMs + 300
        : _kLinePreviewMaxMs;
    _linePreviewResetTimer = Timer(Duration(milliseconds: resetMs), () {
      if (mounted) setState(() => _previewingLineId = null);
    });
  }

  /// 为单条台词改选语音轨（BUG-1102 的用户裁决出口）。
  ///
  /// 会话级「活跃音轨」选择只改自动选源的默认值，且只在引擎 PCM 是当前音源时生效；
  /// 用户对**某一句**说「这句应该用这条轨」是与手动补录同级的裁决，走
  /// [GalHookSessionController.setLineVoiceTrack] 独立取音。列表复用会话已有的音轨
  /// 快照，并保留逐轨试听，让用户先听再定。
  Future<void> _pickLineTrack(TexthookerLineEntry line) async {
    final GalLineTrackView view = galLineTrackViewFor(
      line,
      _session.state.audioBackend,
    );
    if (view == GalLineTrackView.resourceUnpaired) {
      // BUG-4206 审查：资源模式下还没有原件的行（匹配中 / 无原件）。PCM 轨与它无关，
      // 也没有可试听的字节：只说明资源模式与这句当前状态，不给播放键、不列轨。
      await showAppDialog<void>(
        context: context,
        builder: (BuildContext dialogContext) =>
            GalResourceUnpairedLineTrackDialog(line: line),
      );
      return;
    }
    if (view == GalLineTrackView.resourceAudio) {
      // BUG-4206：只有真配上了原件（matched / encoded）才走这里；还在「匹配中」的
      // 行没有任何资源字节，弹这个带播放键的窗口只会让用户点了没声音。
      // 资源模式的行：这句语音是按句从游戏资源直提的，PCM 轨与它无关（能量恒
      // -1.0、"这句时刻没有声音"）。列 PCM 轨只会被读成「音频没抓到」，所以这里
      // 只展示本句真正的资源音频并给试听；文案与右侧面板
      // GalTrackEmptyHint.resourceMode 同一句。
      final int durationMs = line.audioDurationMs ?? 0;
      await showAppDialog<void>(
        context: context,
        builder: (BuildContext dialogContext) => StatefulBuilder(
          builder: (BuildContext context, StateSetter setDialogState) =>
              FushiSimpleDialog(
                title: Text(t.game_line_track_dialog_title),
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                    child: Text(
                      t.game_tracks_resource_mode_hint,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  FushiListItem(
                    leading: const FushiIcon(Icons.audiotrack_outlined),
                    title: Text(line.audioBackend ?? t.game_track_voice),
                    subtitle: Text(
                      <String>[
                        if (line.audioResourceId != null) line.audioResourceId!,
                        if (durationMs > 0)
                          '${(durationMs / 1000).toStringAsFixed(2)}s',
                      ].join(' · '),
                    ),
                    trailing: FushiIconButton(
                      icon: _previewingLineId == line.id
                          ? Icons.stop_circle_outlined
                          : Icons.play_circle_outline,
                      tooltip: _previewingLineId == line.id
                          ? t.game_track_preview_stop
                          : t.game_line_preview_tooltip,
                      onTap: () async {
                        await _toggleLinePreview(line);
                        if (context.mounted) setDialogState(() {});
                      },
                    ),
                  ),
                ],
              ),
        ),
      );
      return;
    }
    final List<GalAudioTrack> tracks = _session.state.audioTracks;
    if (tracks.isEmpty) {
      FushiToast.show(msg: t.game_no_tracks, severity: ToastSeverity.error);
      return;
    }
    final int? picked = await showAppDialog<int>(
      context: context,
      builder: (BuildContext dialogContext) => StatefulBuilder(
        builder: (BuildContext context, StateSetter setDialogState) =>
            FushiSimpleDialog(
              title: Text(t.game_line_track_dialog_title),
              children: <Widget>[
                for (final GalAudioTrack track in tracks)
                  Builder(
                    builder: (BuildContext context) {
                      final bool excluded = _session
                          .state
                          .excludedAudioSourcePtrs
                          .contains(track.sourcePtr);
                      // BUG-1425：行骨架走共享 MD3 组件，不再裸 ListTile。本文件的
                      // reviewed 豁免只覆盖「hook 状态胶囊是实时内容指示器」，从不覆盖
                      // 对话框行骨架。`ListTile.enabled` 的两个作用分开落地：不可选走
                      // onTap: null（本来就有），置灰走显式 disabled 前景色。
                      final Color disabledColor = FushiDesignTokens.of(
                        context,
                      ).surfaces.onSurface.withValues(alpha: 0.38);
                      return FushiListItem(
                        leading: FushiIcon(
                          excluded
                              ? Icons.music_off_outlined
                              : Icons.graphic_eq,
                          color: excluded ? disabledColor : null,
                        ),
                        title: Text(
                          '${t.game_track_voice} ${track.orderIndex + 1} · '
                          '${track.format.sampleRate} Hz · '
                          '${track.format.channels} ch',
                          style: excluded
                              ? TextStyle(color: disabledColor)
                              : null,
                        ),
                        subtitle: Text(
                          <String>[
                            '${t.game_track_clips} ${track.clipCount}',
                            '${t.game_track_energy} '
                                '${track.avgEnergy.toStringAsFixed(1)}',
                            if (excluded) t.game_track_bgm,
                          ].join(' · '),
                          style: excluded
                              ? TextStyle(color: disabledColor)
                              : null,
                        ),
                        trailing: Wrap(
                          spacing: 4,
                          children: <Widget>[
                            FushiIconButton(
                              icon: Icons.play_circle_outline,
                              tooltip: t.game_track_preview,
                              onTap: () => unawaited(
                                _previewLineTrackInDialog(
                                  line.id,
                                  track.sourcePtr,
                                ),
                              ),
                            ),
                            FushiIconButton(
                              icon: excluded
                                  ? Icons.undo
                                  : Icons.music_off_outlined,
                              tooltip: excluded
                                  ? t.game_track_restore
                                  : t.game_track_exclude_bgm,
                              onTap: () {
                                _session.setTrackExcluded(
                                  track.sourcePtr,
                                  !excluded,
                                );
                                setDialogState(() {});
                              },
                            ),
                          ],
                        ),
                        // 已明确标为 BGM 的轨不能再被误点成这句语音；仍可试听与恢复。
                        onTap: excluded
                            ? null
                            : () => Navigator.of(
                                dialogContext,
                              ).pop(track.sourcePtr),
                      );
                    },
                  ),
              ],
            ),
      ),
    );
    if (picked == null || !mounted) return;
    final bool applied = await _session.setLineVoiceTrack(line.id, picked);
    if (!mounted) return;
    FushiToast.show(
      msg: applied ? t.game_line_track_applied : t.game_line_track_failed,
      severity: applied ? ToastSeverity.success : ToastSeverity.error,
    );
  }

  /// 选轨对话框里的逐轨试听：与确认选择共用当前行时间戳，避免试听偷播最新一句。
  Future<void> _previewLineTrackInDialog(String lineId, int sourcePtr) async {
    final GalTrackPreview? preview = await _session.exportLineTrackPreview(
      lineId,
      sourcePtr,
    );
    if (preview == null) {
      FushiToast.show(
        msg: t.game_track_preview_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!await DesktopAudioPlayback.playFile(preview.filePath)) {
      FushiToast.show(
        msg: t.game_track_preview_failed,
        severity: ToastSeverity.error,
      );
    }
  }

  /// 会话音轨对话框：内容复用 [GalAudioTracksPanel]（与诊断页同一份），随会话
  /// 状态实时刷新。逐轨试听按最近一条台词时间戳整句抓取（与诊断页同语义——这里
  /// 是会话级判断「哪条轨是语音/BGM」，不针对具体某句；针对某句改轨走行内改轨）。
  Future<void> _showSessionTrackPanel() async {
    unawaited(_session.refreshAudioTracks());
    int? previewingPtr;
    Timer? previewReset;
    await showAppDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setDialogState) {
            Future<void> handlePreview(GalAudioTrack track) async {
              if (previewingPtr == track.sourcePtr) {
                previewReset?.cancel();
                setDialogState(() => previewingPtr = null);
                await DesktopAudioPlayback.stop();
                return;
              }
              final GalTrackPreview? preview = await _session
                  .exportTrackPreview(track.sourcePtr);
              if (!dialogContext.mounted) return;
              if (preview == null) {
                FushiToast.show(
                  msg: t.game_track_preview_failed,
                  severity: ToastSeverity.error,
                );
                return;
              }
              final bool started = await DesktopAudioPlayback.playFile(
                preview.filePath,
              );
              if (!dialogContext.mounted) return;
              if (!started) {
                FushiToast.show(
                  msg: t.game_track_preview_failed,
                  severity: ToastSeverity.error,
                );
                return;
              }
              previewReset?.cancel();
              setDialogState(() => previewingPtr = track.sourcePtr);
              previewReset = Timer(
                Duration(milliseconds: preview.durationMs + 300),
                () {
                  if (dialogContext.mounted) {
                    setDialogState(() => previewingPtr = null);
                  }
                },
              );
            }

            return FushiAlertDialog(
              title: Text(t.game_audio_tracks),
              content: SizedBox(
                width: 520,
                child: ListenableBuilder(
                  listenable: _session,
                  builder: (BuildContext context, Widget? child) {
                    return GalAudioTracksPanel(
                      state: _session.state,
                      onSelectVoice: _session.selectVoiceTrack,
                      onToggleExcluded: _session.setTrackExcluded,
                      onPreviewTrack: (GalAudioTrack track) =>
                          unawaited(handlePreview(track)),
                      previewingSourcePtr: previewingPtr,
                    );
                  },
                ),
              ),
              actions: <Widget>[
                FushiTextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: Text(t.dialog_close),
                ),
              ],
            );
          },
        );
      },
    );
    previewReset?.cancel();
    unawaited(DesktopAudioPlayback.stop());
  }

  /// 行内补录开/收：missing/兜底行的一键补救。开窗后回游戏里点一次语音重播，
  /// 再点停止（或等窗口到点自动收束）。与浮窗「重播并录音」同一条控制器出口，
  /// 结果标注 manual_recapture，自动配对不得再覆盖（用户裁决优先）。
  Future<void> _toggleLineRecapture(TexthookerLineEntry line) async {
    if (_session.recapturingLineId == line.id) {
      final bool ok = await _session.finishLineRecapture();
      FushiToast.show(
        msg: ok ? t.game_hook_recapture_saved : t.game_hook_recapture_empty,
        // 补录窗口空手而归不是崩溃，是「这次没录到」——warning 而非 error。
        severity: ok ? ToastSeverity.success : ToastSeverity.warning,
      );
      return;
    }
    final bool started = await _session.startLineRecapture(line.id);
    FushiToast.show(
      msg: started
          ? t.game_hook_recapture_started
          : t.game_hook_recapture_unavailable,
      // 开录是「去游戏里重播这句」的操作指示（info）；开不起来是能力缺失（error）。
      severity: started ? ToastSeverity.info : ToastSeverity.error,
    );
  }

  /// 分词结果缓存（按行 id + 文本）：分词在词典引擎 isolate 里，新来的一行先显示
  /// 未分词文本，分词到了重建一次补上；之后每次 rebuild 都是同一份（每来一行整页
  /// setState，不重复分词、不再闪）。上限略高于行 buffer 上限，越界淘汰最旧插入项。
  /// 分词失败时缓存记下错误（[TexthookerWordCache.failure]），列表上方显示错误条与
  /// 「重试」。
  late final TexthookerWordCache _wordCache = TexthookerWordCache(
    onChanged: () {
      if (mounted) setState(() {});
    },
  );

  /// 缓存的 [AppModel] 引用（`appProvider` 为单例，实例不变）。在 [initState] 一次性
  /// 读取：浮层层在 `LayoutBuilder` 回调里访问 `mixinAppModel`，widget 失活后再
  /// `ref.read` 会抛「deactivated widget's ancestor」（与视频页同源），缓存实例规避。
  late final AppModel _appModel = ref.read(appProvider);

  @override
  AppModel get mixinAppModel => _appModel;

  @override
  ThemeData get mixinTheme => Theme.of(context);

  @override
  void initState() {
    super.initState();
    _popupHost =
        SharedLookupPopupScope.maybeOf(context) ??
        (_ownedPopupHost = SharedLookupPopupHost());
    // 私有宿主随本页销毁：先于 detach 登记 = 逆序撤销时先 detach、后释放（摘根
    // Overlay 浮层 entry 再释放 controller，见 dispose）。initState 半途抛错时同样
    // 按这个顺序撤（BUG-5604）。
    final SharedLookupPopupHost? ownedPopupHost = _ownedPopupHost;
    if (ownedPopupHost != null) onTeardown(ownedPopupHost.dispose);
    // 登记为宿主页；成为渲染方时经 [onSharedLookupPopupClaimed] 接线查词计数。
    _popupHost.attach(this);
    onTeardown(() => _popupHost.detach(this));
    final List<TexthookerLineEntry> initialLines =
        TexthookerService.instance.entries;
    _lastObservedLineId = initialLines.isEmpty ? null : initialLines.last.id;
    listenTo(
      PrefKeysListenable(
        ref.read(preferencesRepositoryProvider).core,
        const <String>{'texthooker_auto_lookup_new_lines'},
      ),
      _onAutoLookupPrefChanged,
    );
    listenTo(TexthookerService.instance, _onLines);
    listenTo(_session, _onSessionChanged);
    listenTo(
      GalHookTextOverlayController.instance.attachedText,
      _onAttachedTextChanged,
    );
    // BUG-1799：监听前台/后台切换，用户去 Anki 删卡再切回来时复核「已制卡」徽章。
    WidgetsBinding.instance.addObserver(this);
    onTeardown(() => WidgetsBinding.instance.removeObserver(this));
    HardwareKeyboard.instance.addHandler(_handlePopupHardwareKey);
    onTeardown(
      () => HardwareKeyboard.instance.removeHandler(_handlePopupHardwareKey),
    );
    // BUG-1028：开页 seed 常驻隐藏热槽，使查词弹窗 WebView 冷加载一次后全程复用，
    // 消除本页此前「每次点词 replaceStack 冷建 WebView」的高延迟（对齐 home_dictionary_page）。
    schedulePostFrame((_) {
      if (mounted) _seedWarmPopup();
      _maybeScheduleCaptureSetupDialog();
      // BUG-1799：进页也复核一次——卡可能是在别的页面制的、随后在 Anki 里被删掉，
      // 那种路径不经过本页的前台切换事件。
      unawaited(_revalidateMinedLines());
    });
  }

  /// BUG-1799：切回前台就复核「已制卡」徽章。用户的原始路径正是「在本页制卡 →
  /// 切到 Anki 删掉那张卡 → 切回 Fushi」，`resumed` 就是这条路径回到 app 的那一刻。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      unawaited(_revalidateMinedLines());
    }
  }

  /// BUG-1799：把本会话所有「已制卡且带 note id」的行拿去问 Anki，凡是 Anki 明确
  /// 应答「这张 note 不存在」的，把对应行的徽章清掉。
  ///
  /// 复核的真相源是 Anki 本身，与 [BUG-186] 给查词弹窗 ✓ 定下的口径一致：徽章不是
  /// 装饰，它表示「Anki 里现在有这张卡」。
  ///
  /// **不可达绝不清**：`findDeletedNotes` 在查询失败 / AnkiConnect 不可达时返回空集
  /// （见其文档），因此 Anki 没开着的时候本方法什么都不做，而不是把满屏徽章清空。
  Future<void> _revalidateMinedLines() async {
    if (_revalidatingMined) return;
    final Set<AnkiNoteHandle> notes = TexthookerService.instance.minedNotes;
    if (notes.isEmpty || !mounted) return;
    _revalidatingMined = true;
    try {
      final BaseAnkiRepository repo = _appModel.platformServices
          .createAnkiRepository();
      final Set<AnkiNoteHandle> deleted = await repo.findDeletedNotes(notes);
      if (deleted.isEmpty) return;
      TexthookerService.instance.clearMinedForNotes(deleted);
    } catch (e, stack) {
      // 复核是纯装饰性刷新，任何失败都不得冒泡打断捕获工作台。
      debugPrint('TexthookerPage._revalidateMinedLines: $e');
      debugPrint('$stack');
    } finally {
      _revalidatingMined = false;
    }
  }

  @override
  void didUpdateWidget(TexthookerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.captureSetupEnabled && widget.captureSetupEnabled) {
      schedulePostFrame((_) {
        _maybeScheduleCaptureSetupDialog();
      });
    }
  }

  /// BUG-1028：开页 seed 常驻隐藏热槽（低内存模式 [DictionaryPopupController.seedWarmSlot]
  /// 据 lowMemory 早退不保留）。与 home_dictionary_page 的 `_seedWarmPopup` 同范式。
  void _seedWarmPopup() {
    if (!mounted) return;
    _popup.lowMemory = _appModel.prefsRepo.lowMemoryMode;
    setState(() => _popup.seedWarmSlot());
  }

  @override
  void dispose() {
    _linePreviewResetTimer?.cancel();
    // 共用宿主：注销即可（渲染方是本页时宿主把栈交给查词 tab 并收回热槽）；私有
    // 宿主随本页销毁（摘浮层、释放 controller）。两步都登记在 initState（detach 先撤、
    // 私有宿主后释放），在这里跑完整份撤销清单。
    releaseResources();
    _scroll.dispose();
    super.dispose();
  }

  @override
  SharedLookupPopupHost get sharedLookupPopupHost => _popupHost;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ownerRoute = ModalRoute.of(context);
    // BUG-953：games 是保活 tab，切走时用 Offstage 隐藏（**不触发 deactivate**），但 home_page
    // 同步把 TickerMode 关掉。用 TickerMode 作可见性信号上报宿主：本页是渲染方而不可见时，
    // 插在 root Overlay 的查词浮层置 inert（整棵 Offstage，见 [SharedLookupPopupHost]），防止
    // 弹窗/barrier 跨 tab 残留遮挡新 tab；重新可见时恢复，保留用户查词浮层状态。仅 Offstage
    // 隐藏这一路 deactivate 覆盖不到。宿主在帧后刷新浮层（根 Overlay 是祖先，build 期间
    // 不能反向标脏）。
    _popupHost.setOwnerVisible(
      this,
      TickerMode.of(context) && sharedLookupPopupOwnerActive,
    );
  }

  /// 测试可见：查词浮层当前是否被置为 inert（隐藏 tab / 失活时收起）。BUG-953 守卫用。
  @visibleForTesting
  bool get debugOverlayInert => _popupHost.overlayInert;

  /// 测试可见：本页用的查词浮层宿主（共用 / 私有）。
  @visibleForTesting
  SharedLookupPopupHost get debugPopupHost => _popupHost;

  /// Installs the root-overlay host without starting a dictionary lookup.
  ///
  /// This is intentionally limited to tests: a real lookup also creates a
  /// platform WebView, while the overlay lifecycle regression can be exercised
  /// with an empty host.
  ///
  /// 真实运行时常驻热槽让 `entries` 永不空，宿主一挂就不再摘；测试里没有热槽，
  /// 这里把宿主钉住，免得 [_syncPopupOverlay] 在下一帧按「栈空」把它摘掉。
  @visibleForTesting
  void debugMountPopupOverlayForTesting() {
    _popupHost.debugPinForTesting(context);
  }

  // ── SharedLookupPopupOwner ─────────────────────────────────────────

  @override
  List<Widget> buildSharedLookupPopupLayers(
    BuildContext context,
    Size screen,
  ) => _buildPopups(context, screen);

  @override
  ThemeData? get sharedLookupPopupTheme => _appModel.overrideDictionaryTheme;

  /// TODO-1204：成为弹窗栈渲染方时接线查词计数（每次查词 +1 → lookup_mining_counters，
  /// 归游戏域）。
  @override
  void onSharedLookupPopupClaimed(DictionaryPopupController controller) =>
      attachLookupCounter(controller);

  /// 本页的查词会话此刻在屏上有可见弹窗：栈归本页、本页可见、且有可见层。共用宿主
  /// 时栈可能是查词 tab 的会话——那时本页的快捷键不能去碰别人的弹窗。
  bool get _ownsVisiblePopup => _ownsPopupOnScreen && _popup.hasVisiblePopup;

  /// 同上，连搜索期占位也算（返回键先撤它，[LookupPopupPopScope]）。
  bool get _ownsPopupOnScreen =>
      _popupHost.isRenderOwner(this) &&
      !_popupHost.overlayInert &&
      (_popup.hasVisiblePopup || _popup.isSearchingUi);

  /// 测试可见：弹窗热键（[_handlePopupHardwareKey]）此刻是否会作用到弹窗。
  @visibleForTesting
  bool get debugPopupMineHotkeyArmed => _ownsVisiblePopup;

  /// BUG-1137：texthooker 页制出的卡归「游戏」分类标签——外部窗口模式走
  /// [GalHookMiningCoordinator]（自带 game 来源），fallback 纯文本卡走 mixin 的
  /// super.onMineEntry / onUpdateEntry，也必须同标 game，不能吃默认 book。
  @override
  AnkiMiningSource get miningSource => AnkiMiningSource.game;

  /// 统计口径与分类标签现在对齐（用户 2026-09-10「游戏查词制卡收藏收藏句子都要
  /// 补上」）：本页此前吃 mixin 默认的 [kStatSourceBook]，于是 texthooker 里查的词、
  /// 制的卡、收藏的词句**全进阅读域**，统计中心的游戏 tab 一个都看不到。app 外的
  /// 浮窗表面按会话活跃与否分流（`lookup/overlay_stat_source.dart`），本页是 app 内
  /// 的 galgame 表面，来源恒定是游戏域，不需要判据。
  @override
  String get dictionarySourceType => kStatSourceGame;

  /// 制卡历史记下「哪个游戏」：与 app 外浮窗同一判据（有归属的 galgame 会话）。
  @override
  ({String key, String? title})? get minedSentenceOrigin {
    final ({String gameId, String? title})? game =
        overlayMinedSentenceGameOrigin();
    return game == null ? null : (key: game.gameId, title: game.title);
  }

  @override
  CardSourceLink? get miningCardSourceLink {
    final ({String gameId, String? title})? game =
        overlayMinedSentenceGameOrigin();
    return game == null ? null : CardSourceLink.tryGame(gameId: game.gameId);
  }

  @override
  ModuleId? get lookupHostModule => ModuleId.games;

  @override
  SrsLookupSource get lookupEventSource => SrsLookupSource.galgame;

  /// 台词页查词不按住任何播放（游戏语音由游戏自己出声），没有暂停标记可撤。
  @override
  void dropLookupPauseMark() {}

  /// 「高级制卡」对话框打开时为当前台词冻结的那一帧（对话框里预览 / 打码的就是它）。
  /// 确认制卡且打了码时作为出卡源图交给协调器——预览与出卡同源。下一次开对话框时
  /// 重置；没打码的制卡不读它（照旧现抓 / 录动图）。
  GalHookLineScreenshot? _advancedMiningStill;

  CapturedSentenceContext? _texthookerSentenceContext(
    List<TexthookerLineEntry> live,
    String? lineId,
  ) {
    if (lineId == null || live.isEmpty) return null;
    final int idx = live.indexWhere((TexthookerLineEntry e) => e.id == lineId);
    if (idx < 0) return null;
    return contextFromOrderedLines(
      lines: <String>[
        for (final TexthookerLineEntry e in live) _visibleHookLineText(e).text,
      ],
      currentIndex: idx,
    );
  }

  /// 外部窗口模式（Windows、已绑定游戏窗口）下给高级制卡静态截图分区；同时凡有相邻历史
  /// 台词（或上下文已锁定）时提供前后句选取分区（#6353）。纯单行且未绑定窗口时不给分区。
  @override
  Future<AdvancedMiningSections> buildAdvancedMiningSections({
    required String matched,
  }) async {
    _advancedMiningStill = null;
    final GalHookSessionState sessionState = _session.state;
    final String? lineId = _activeLineId;
    final List<TexthookerLineEntry> live = TexthookerService.instance.entries;
    final CapturedSentenceContext? context = _texthookerSentenceContext(
      live,
      lineId,
    );
    final AdvancedMiningSentenceSection? sentence =
        _miningDraft.isLocked || (context != null && context.hasNeighbours)
        ? capturedContextSentenceSection(
            draft: _miningDraft,
            context: context ?? CapturedSentenceContext.empty,
          )
        : null;
    if (_hookCapture &&
        sessionState.externalWindowMode &&
        sessionState.boundWindow != null &&
        lineId != null) {
      // 开窗当下就抓：对话框里看到的、打码的、最终进卡的是同一张图。
      final Future<Uint8List?> capture = GalHookMiningCoordinator.instance
          .captureBoundWindowStill()
          .then((Uint8List? png) {
            if (png != null && png.isNotEmpty && mounted) {
              _advancedMiningStill = GalHookLineScreenshot(
                lineId: lineId,
                pngBytes: png,
              );
            }
            return png;
          });
      // 与制卡同一个解析入口（全局 + 本游戏覆盖，反馈 3dRZdakRdJ）：本游戏覆盖成静态截图
      // 时，这里若读全局值会误报「打码会强制改成静态图」。
      final VideoMiningImageMode mode = mixinAppModel
          .galMiningSettingsForGame(_session.activityGameKey)
          .imageMode;
      // 与协调器 staleScene 同一判据：不是最新一行，截到的就不是那句台词当时的画面。
      final bool historical = live.isEmpty || live.last.id != lineId;
      return AdvancedMiningSections(
        sentence: sentence,
        stillImage: AdvancedMiningStillImageSection(
          loadImage: () => capture,
          mosaicForcesStill: !mode.isStill,
          historicalLine: historical,
        ),
      );
    }
    if (sentence == null) {
      return AdvancedMiningSections.none;
    }
    return AdvancedMiningSections(sentence: sentence);
  }

  @override
  Future<MinePopupResult> onMineEntry(Map<String, String> fields) async {
    final _GameMiningInputs inputs = _miningInputsOf(fields);
    if (!inputs.externalWindow) {
      // fallback 制卡不走 [GalHookMiningCoordinator]（那条路径由协调器回写 mined）——
      // 这里在 super 成功（ankiConnect）后自己把当前活跃行标记为已制卡。
      final MinePopupResult result = await super.onMineEntry(
        _fieldsForMine(fields, inputs),
      );
      if (result.ankiConnect) {
        _miningDraft.clear();
        final String? lineId = inputs.line?.id;
        if (lineId != null) {
          // BUG-1799：带上笔记句柄，供日后向 Anki 复核这张卡是否还在。
          TexthookerService.instance.markLineMined(lineId, note: result.note);
        }
      }
      return result;
    }
    return _mineActiveLine(
      fields: fields,
      inputs: inputs,
      overrides: MiningRequestOverrides.readFrom(fields),
    );
  }

  @override
  Future<MinePopupResult> onUpdateEntry(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) async {
    final _GameMiningInputs inputs = _miningInputsOf(fields);
    if (!inputs.externalWindow) {
      final MinePopupResult result = await super.onUpdateEntry(
        note,
        _fieldsForMine(fields, inputs),
      );
      if (result.ankiConnect) _miningDraft.clear();
      return result;
    }
    return _mineActiveLine(
      fields: fields,
      inputs: inputs,
      updateNote: note,
      overrides: MiningRequestOverrides.readFrom(fields),
    );
  }

  /// 高级制卡用提交那一刻冻结的；一键「+」当场取（都在第一个 await 之前）。
  _GameMiningInputs _miningInputsOf(Map<String, String> fields) =>
      AdvancedMineFields.inputsOf<_GameMiningInputs>(fields) ??
      _captureMiningInputs();

  _GameMiningInputs _captureMiningInputs() {
    final GalHookSessionState sessionState = _session.state;
    final String? lineId = _activeLineId;
    final TexthookerLineEntry? line = lineId == null
        ? null
        : _session.entryById(lineId);
    final String? rawLineText = line == null
        ? null
        : _visibleHookLineText(line).text;
    final String? composedLineText = _miningDraft.isLocked
        ? _miningDraft.composeText('')
        : (rawLineText == null ? null : _miningDraft.composeText(rawLineText));
    final String? baseActive = _activeSentence;
    final String? composedActive = _miningDraft.isLocked
        ? _miningDraft.composeText('')
        : (baseActive == null ? null : _miningDraft.composeText(baseActive));
    return (
      line: line,
      lineText: composedLineText,
      activeSentence: composedActive,
      externalWindow:
          sessionState.externalWindowMode &&
          sessionState.boundWindow != null &&
          _hookCapture,
      previewStill: _advancedMiningStill,
      gameKey: _session.activityGameKey,
    );
  }

  @override
  AdvancedMiningSubmission createMiningHandoff(bool Function() isCurrent) =>
      AdvancedMiningSubmission(
        isCurrent,
        capture: (_) => _captureMiningInputs(),
      );

  Future<MinePopupResult> _mineActiveLine({
    required Map<String, String> fields,
    required _GameMiningInputs inputs,
    AnkiNoteHandle? updateNote,
    MiningRequestOverrides? overrides,
  }) async {
    // 打码只对高级制卡对话框冻结的那一帧做（同步读走，对话框关后不再依赖页面状态）。
    final List<MiningMosaicRegion> mosaic =
        overrides?.mosaic ?? const <MiningMosaicRegion>[];
    final GalHookLineScreenshot? previewStill = mosaic.isEmpty
        ? null
        : inputs.previewStill;
    final TexthookerLineEntry? entry = inputs.line;
    final String? sentence = inputs.lineText;
    if (entry == null || sentence == null) {
      FushiToast.showMine(
        msg: t.game_hook_line_unavailable,
        status: MineToastStatus.failed,
        term: fields['expression'],
        reading: fields['reading'],
      );
      return const MinePopupResult.told();
    }
    final Map<String, String> effectiveFields = Map<String, String>.from(fields)
      ..['sentence'] = sentence;
    FushiToast.showMine(
      msg: t.card_mining_pending,
      status: MineToastStatus.pending,
      term: fields['expression'],
      reading: fields['reading'],
    );
    final BaseAnkiRepository repo = ref.read(ankiRepositoryProvider);
    // 全局 gal 制卡设置 + 当前游戏的覆盖层（反馈 3dRZdakRdJ），与浮窗同一个解析入口。
    final GalMiningSettings mining = mixinAppModel.galMiningSettingsForGame(
      inputs.gameKey,
    );
    final PreferencesRepository prefs = mixinAppModel.prefsRepo;
    final GalHookMiningResult result = await GalHookMiningCoordinator.instance
        .mineLine(
          lineId: entry.id,
          fields: effectiveFields,
          sentenceOverride: sentence,
          compression: MiningMediaCompression.resolve(
            imageTier: prefs.miningImageQuality,
            audioTier: prefs.miningAudioQuality,
            audioFormat: prefs.miningAudioFormat,
            // 顶格档的动图参数随格式变，必须一并传入解析（见 MiningAnimatedFormat）。
            format: mining.animatedFormat,
          ),
          repo: repo,
          updateNote: updateNote,
          addTitleTag: prefs.autoAddBookNameToTags,
          imageMode: mining.imageMode,
          animatedFormat: mining.animatedFormat,
          originalResolution: prefs.galMiningAnimatedOriginal,
          stillFormat: mining.stillFormat,
          clipFormat: mining.clipFormat,
          audioLimit: mining.audioLimit,
          mosaic: mosaic,
          previewStill: previewStill,
        );
    if (result.aborted) {
      FushiToast.showMine(
        msg: galHookMiningAbortMessage(result),
        status: MineToastStatus.failed,
        term: fields['expression'],
        reading: fields['reading'],
      );
      return const MinePopupResult.told();
    }
    final MineOutcome outcome = result.outcome!;
    final described = describeMineOutcome(
      outcome,
      overwrite: updateNote != null,
    );
    if (updateNote == null && described.record) {
      unawaited(recordMined());
      unawaited(recordMinedSentence(effectiveFields, outcome.note));
    }
    // 失败原因交给弹窗就地说，不另弹 toast（见 MinePopupResult.message）。
    if (described.success) {
      _miningDraft.clear();
      FushiToast.showMine(
        msg: described.message,
        status: described.status,
        detail: described.detail,
        term: fields['expression'],
        reading: fields['reading'],
        // 反馈 JNyykxvuY9：成功带「撤销」；进待发队列带「查看队列」；复习库要升级带「打开复习」。
        action: mineResultToastAction(
          repo,
          outcome,
          expression: fields['expression'],
          overwrite: updateNote != null,
        ),
      );
    }
    if (result.sentenceAudioMissing) {
      // 卡片建成了、只是缺句子音频 = 部分成功。
      FushiToast.show(
        msg: t.game_card_sentence_audio_missing,
        severity: ToastSeverity.warning,
      );
    }
    if (result.unmappedTokens.isNotEmpty) {
      // 冒号统一全角（与上方 external_window_capture_failed toast 一致）。
      FushiToast.show(
        msg:
            '${t.game_card_mapping_missing}：'
            '${result.unmappedTokens.join(', ')}',
        severity: ToastSeverity.warning,
      );
    }
    if (described.success) {
      return MinePopupResult.mined(outcome);
    }
    return MinePopupResult.failed(outcome, message: described.message);
  }

  Future<void> _toggleExternalWindowMode() async {
    final bool next = !_session.state.externalWindowMode;
    if (next && _session.state.boundWindow == null) {
      await _session.setExternalWindowMode(true);
      await _pickExternalWindow();
      return;
    }
    await _session.setExternalWindowMode(next);
  }

  /// 拉起窗口选择器：选择结果只作为 intent 交给 app 级会话控制器。
  Future<void> _pickExternalWindow() async {
    final ExternalWindowInfo? picked = await _showExternalWindowPicker();
    // 选回当前已绑定的那个窗口是 no-op，不是「重新绑定」：bindWindow 在捕获模式下会
    // startAttachedCapture 重启整条会话（launch 会话会因此退化成 attach，正在跑的
    // engine hook 与已收台词一起丢）。预选中当前游戏后回车确认是最自然的操作，绝不能
    // 因此把会话打断。
    if (picked == null || picked.hwnd == _session.state.boundWindow?.hwnd) {
      return;
    }
    await _session.bindWindow(picked);
  }

  /// 只负责「选」：列出可捕获窗口交给用户挑一个，绑定还是直接起捕获由调用方决定。
  /// 拆出来是因为「附着并捕获」与「绑定窗口」对同一份列表有两种不同的后续处置，
  /// 把处置塞进选择器会逼出模式参数。
  Future<ExternalWindowInfo?> _showExternalWindowPicker() async {
    if (!_hookCapture) {
      FushiToast.show(
        msg: t.external_window_unsupported,
        severity: ToastSeverity.error,
      );
      return null;
    }
    final List<ExternalWindowInfo> windows =
        await WindowCaptureChannel.listWindows();
    if (windows.isEmpty) {
      FushiToast.show(
        msg: t.external_window_no_windows,
        severity: ToastSeverity.error,
      );
      return null;
    }
    if (!context.mounted) return null;
    // BUG-1049：Fushi 自己启动的游戏必须在这份列表里「已经选好」。会话知道游戏 pid，
    // 却把它和一屏无关窗口平铺在一起，等于让用户替 app 认自己刚拉起的进程。按 pid
    // 把它排到第一条、标注出来并预置焦点：打开即落在正确的窗口上，回车就绑。
    final int? gamePid = _session.state.gamePid;
    final int? boundHwnd = _session.state.boundWindow?.hwnd;
    final List<ExternalWindowInfo> ordered = <ExternalWindowInfo>[
      ...windows.where(
        (ExternalWindowInfo w) => gamePid != null && w.pid == gamePid,
      ),
      ...windows.where(
        (ExternalWindowInfo w) => gamePid == null || w.pid != gamePid,
      ),
    ];
    final ExternalWindowInfo? picked = await showAppDialog<ExternalWindowInfo>(
      context: context,
      // BUG-1474：这个 SimpleDialog 原先一条尺寸约束都没有，走 Flutter 默认的
      // minWidth 280 + intrinsic 宽度——窗口标题（往往是「游戏名 - 章节 - 存档」这类
      // 长串）一律被挤成一行省略号。同文件的音轨弹窗早就用 SizedBox(width: 520)，
      // 这里照同一规格给出可用宽度。
      builder: (BuildContext ctx) => FushiSimpleDialog(
        title: Text(t.external_window_select),
        children: <Widget>[
          for (final ExternalWindowInfo window in ordered)
            // BUG-1425：行骨架走共享 MD3 组件，不再裸 ListTile（豁免理由只覆盖
            // hook 状态胶囊）。autofocus 是 BUG-1049 的焦点驱动行为，随之收进
            // [FushiListItem]，不能在收口时悄悄丢掉。
            SizedBox(
              width: 560,
              child: FushiListItem(
                // 焦点驱动纪律：这一项拿到初始焦点，Tab/方向键从它开始，Enter 直接确认。
                autofocus: gamePid != null
                    ? window.pid == gamePid
                    : window.hwnd == boundHwnd,
                // BUG-1184 定的规矩：放宽标题行数必须逐调用点显式做，不改默认值。
                // 这里父容器高度自由（SimpleDialog 的 children 列），放宽安全。
                titleMaxLines: 2,
                title: Text(
                  window.title.isEmpty ? '#${window.hwnd}' : window.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: gamePid != null && window.pid == gamePid
                    ? Text(
                        t.external_window_current_game,
                        style: Theme.of(ctx).textTheme.labelSmall?.copyWith(
                          color: Theme.of(ctx).colorScheme.primary,
                        ),
                      )
                    : null,
                onTap: () => Navigator.of(ctx).pop(window),
              ),
            ),
        ],
      ),
    );
    return picked;
  }

  /// 附着到**已在运行**的游戏：与「启动并捕获」并列的一级入口。
  ///
  /// 底层能力一直都在（injector `--pid` attach + [GalHookSessionController.
  /// startAttachedCapture] 的完整注入编排），但此前唯一入口是「更多」溢出菜单里
  /// 那个叫「外部窗口挖矿」的模式开关——名字看不出是「附着到已经在跑的游戏」，
  /// 等于把一条主路径藏进溢出菜单，用户只能每次都让 Fushi 把游戏拉起来。
  ///
  /// 直接调 [GalHookSessionController.startAttachedCapture]，不拼
  /// 「[GalHookSessionController.bindWindow] + [GalHookSessionController
  /// .setExternalWindowMode]」两步：那两个方法各自都会在另一半就位时触发
  /// startAttachedCapture，连着调会起两次会话，第二次把第一次刚装好的 engine hook
  /// 和已收台词一起丢掉。startAttachedCapture 自己就把 externalWindowMode /
  /// boundWindow / gamePid 一次设对。
  Future<void> _attachToRunningGame() async {
    final ExternalWindowInfo? picked = await _showExternalWindowPicker();
    if (picked == null) return;
    final GalHookSessionState state = _session.state;
    // 已经在捕获这个窗口：重来一遍只会丢掉正在跑的 hook 与已收台词，什么都不做。
    if (state.isActive &&
        state.externalWindowMode &&
        state.boundWindow?.hwnd == picked.hwnd) {
      return;
    }
    // 反馈 kEFPY4cuKZ：先取好配置视图模型——会话在启动 / 附着之后才进入，那时页面可能已卸载。
    final ProfileViewModel profileVm = ref.read(
      profileViewModelProvider.notifier,
    );
    await _session.startAttachedCapture(picked);
    // 反馈 kEFPY4cuKZ：游戏会话期间作品级配置（查词词典）按绑定生效（语言级 / 「游戏」
    // 媒体类型），不切 App 的激活配置；会话结束（游戏退出 / 停止捕获）即撤层。
    unawaited(
      profileVm.enterWorkSession(
        owner: _session,
        mediaType: ProfileMediaKind.game,
        endWhen: (listenable: _session, ended: () => !_session.state.isActive),
      ),
    );
  }

  /// OCR 游戏模式（拍板台 v5GSgDau9u / BUG-5083）：Hook 进不去的游戏（联网游戏、模拟器、
  /// 未适配引擎）改为定时截窗 + OCR 识别固定的台词区域。顺序：选窗口 → 解析识别器（不可用
  /// 就在起会话前说清）→ 在一帧截图上框台词区域 → 起会话。会话、台词流、制卡都在
  /// [GalHookSessionController.startOcrCapture]，页面只发起。
  Future<void> _startOcrCapture() async {
    final ExternalWindowInfo? picked = await _showExternalWindowPicker();
    if (picked == null || !mounted) return;
    final PreferencesRepository prefs = _appModel.prefsRepo;
    final GalOcrRecognizerResolution resolution =
        await resolveGalOcrRecognizerFromPrefs(
          prefs,
          localService: ref.read(mangaOcrServiceProvider),
        );
    final GalOcrRecognize? recognize = resolution.recognize;
    if (recognize == null) {
      FushiToast.show(
        msg: galOcrModelMissing(resolution)
            ? t.floating_ball_ocr_model_missing
            : t.floating_ball_ocr_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    final GalOcrRegionChoice? choice = await _pickOcrRegion(picked);
    if (choice == null || !mounted) return;
    // 反馈 kEFPY4cuKZ：与「附着」同理，先取好配置视图模型——会话起来后页面可能已卸载。
    final ProfileViewModel profileVm = ref.read(
      profileViewModelProvider.notifier,
    );
    await _session.startOcrCapture(
      picked,
      region: choice.region,
      binarize: choice.binarize,
      recognize: recognize,
    );
    unawaited(
      profileVm.enterWorkSession(
        owner: _session,
        mediaType: ProfileMediaKind.game,
        endWhen: (listenable: _session, ended: () => !_session.state.isActive),
      ),
    );
  }

  /// 会话中「调整识别区域」：与游戏画面上 OCR 浮条同一个流程（[adjustGalOcrRegion]）。
  Future<void> _adjustOcrRegion() => adjustGalOcrRegion(
    context,
    session: _session,
    prefs: _appModel.prefsRepo,
  );

  /// 截 [window] 一帧，在上面框台词区域（[pickGalOcrRegion]）。
  Future<GalOcrRegionChoice?> _pickOcrRegion(ExternalWindowInfo window) =>
      pickGalOcrRegion(
        context,
        window: window,
        session: _session,
        prefs: _appModel.prefsRepo,
      );

  /// galgame 引擎-hook（launch 模式）：页面只发起会话；位数解析、注入器选择、窗口绑定、
  /// 音频源回退都在 [GalHookSessionController]。KiriKiriZ 仍走早注入；SiglusEngine 由
  /// injector 自动改为 Enigma-safe 延迟附着，并通过 raw-only Ogg 路径提供制卡音频。
  Future<void> _launchGalgameEngineHook() async {
    if (_launchingGalHook) return; // 再入守卫：启动进行中，忽略重复点击（避免多开确认对话框）。
    _launchingGalHook = true;
    try {
      if (!_hookCapture) {
        FushiToast.show(
          msg: t.external_window_unsupported,
          severity: ToastSeverity.error,
        );
        return;
      }
      final FilePickerResult? picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: <String>['exe'],
      );
      final String? executable = picked == null || picked.files.isEmpty
          ? null
          : picked.files.first.path;
      if (executable == null) return;
      final bool is32Bit =
          await EngineHookGalAudioSource.exeIs32Bit(executable) ?? false;
      // BUG-1448：见 games_library_page 同处注释——「injector 在不在」不是判据，
      // 「版本对不对」才是。这道前置门会让随包新组件永远换不进去。
      if (!context.mounted) return;
      final bool installed = await GalgameHelperInstaller().ensureInjector(
        is32Bit: is32Bit,
        context: context,
      );
      if (!installed || !mounted) return;
      FushiToast.show(
        msg: t.game_capture_launching,
        severity: ToastSeverity.info,
      );
      // 这条入口只拿到一个裸 exe 路径、不经过游戏库条目，但同一个 exe 就是同一个游戏：
      // 按路径回查库里已配置的启动参数与工作目录，让「从库里启动」和「从工作台启动并
      // 捕获」用同一份配置。库里没有这个 exe（临时选的文件）→ 空配置 = 旧行为。
      final GalgameEntry? known = findGalgameByExePath(
        _appModel.galgameRepo.games,
        executable,
      );
      // 反馈 kEFPY4cuKZ：先取好配置视图模型——会话在启动 / 附着之后才进入，那时页面可能已卸载。
      final ProfileViewModel profileVm = ref.read(
        profileViewModelProvider.notifier,
      );
      final GalHookLaunchResult result = await _session.launchGame(
        executable,
        launchArguments: known?.launchArgumentTokens ?? const <String>[],
        workdir: known?.workdir ?? '',
        gameId: known?.id,
        gameTitle: known?.displayName,
        // 库里没有这个 exe（临时选的文件）→ auto，与旧行为等价。
        japaneseLocaleMode: galJapaneseLocaleModeFromKey(
          known?.japaneseLocaleMode,
        ),
        // BUG-2047：内容语言是转区 auto 判定的人工真值；库里没有 → null = 只靠自动证据。
        contentLanguage: known?.language,
      );
      // 反馈 kEFPY4cuKZ：游戏会话期间作品级配置（查词词典）按绑定生效（语言级 / 「游戏」
      // 媒体类型），不切 App 的激活配置；会话结束（游戏退出 / 停止捕获）即撤层。
      unawaited(
        profileVm.enterWorkSession(
          owner: _session,
          languageTag: known?.language,
          mediaType: ProfileMediaKind.game,
          endWhen: (
            listenable: _session,
            ended: () => !_session.state.isActive,
          ),
        ),
      );
      if (!mounted) return;
      // 与游戏库页共用同一条结果播报（BUG-1089）。旧实现在这里自己判 `boundWindow`
      // 并说「捕获已运行；尚未找到游戏窗口」——避重就轻：窗口没出现往往意味着游戏
      // 主线程还挂着、根本没跑起来，说成「已运行」会让用户以为没事。
      final GalHookSessionState state = _session.state;
      final GalHookLaunchOutcome outcome = classifyGalHookLaunchOutcome(
        result: result,
        hasBoundWindow: state.boundWindow != null,
        injectorFailure: state.injectorFailure,
      );
      // message 为 null = 本次启动已被更新的操作取代，不该播报（BUG-1142）。
      final String? message = galHookLaunchOutcomeMessage(
        outcome: outcome,
        result: result,
        failure: state.injectorFailure,
        lastError: state.lastError,
        injectorDetail: state.injectorDetail,
      );
      // BUG-1089 的着色面：outcome 已经把「跑起来了 / 只剩整机混音兜底 / 根本没起来」
      // 分好了，toast 的颜色跟着同一份判定走，别再让三种结局长成同一条无色提示。
      if (message != null) {
        FushiToast.show(
          msg: message,
          severity: switch (outcome) {
            GalHookLaunchOutcome.running => ToastSeverity.success,
            GalHookLaunchOutcome.degradedLoopback => ToastSeverity.warning,
            GalHookLaunchOutcome.failed ||
            GalHookLaunchOutcome.windowMissing => ToastSeverity.error,
            // message 为 null 时根本不播报，这里走不到。
            GalHookLaunchOutcome.superseded => ToastSeverity.neutral,
          },
        );
      }
    } finally {
      _launchingGalHook = false;
    }
  }

  Future<void> _importLunaHookProfiles() async {
    try {
      final FilePickerResult? picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: <String>['tsv'],
      );
      final String? path = picked == null || picked.files.isEmpty
          ? null
          : picked.files.first.path;
      if (path == null) return;
      final LunaHookCodeProfileStore store =
          await LunaHookCodeProfileStore.openDefault();
      await store.replaceFrom(File(path));
      FushiToast.show(
        msg: '${t.game_workbench_hook_code} · ${t.dialog_import}',
        severity: ToastSeverity.success,
      );
    } on FormatException {
      FushiToast.show(
        msg: t.audiobook_import_error,
        severity: ToastSeverity.error,
      );
    } catch (_) {
      FushiToast.show(
        msg: t.audiobook_import_error,
        severity: ToastSeverity.error,
      );
    }
  }

  Future<void> _exportLunaHookProfiles() async {
    try {
      final String? path = await FilePicker.platform.saveFile(
        fileName: 'fushi_luna_hook_profiles.tsv',
        type: FileType.custom,
        allowedExtensions: <String>['tsv'],
      );
      if (path == null) return;
      final LunaHookCodeProfileStore store =
          await LunaHookCodeProfileStore.openDefault();
      await store.exportTo(File(path));
      FushiToast.show(
        msg: '${t.game_workbench_hook_code} · ${t.dialog_export}',
        severity: ToastSeverity.success,
      );
    } catch (_) {
      FushiToast.show(
        msg: t.audiobook_import_error,
        severity: ToastSeverity.error,
      );
    }
  }

  /// BUG-1909：把用户粘来的一串特殊码转成可入库的 profile 行。
  ///
  /// 用户原话：「特殊码确实是可以用在 fushi 上的，不过要稍微转换一下，因为 fushi 只接受
  /// tsv 合适的，一般特殊码只是一串字符」。缺的正是这段转换：
  /// * 洗掉复制带来的引号/换行/全角噪声（[normalizeGalHookCode]）；
  /// * 补上 profile 的身份列——**当前运行游戏 exe 的 SHA-256**。这是 profile 能被
  ///   下次自动复用的唯一依据（native 按 exe 哈希匹配），也是用户手工拼 TSV 时最过不去
  ///   的一关；
  /// * 补 codepage 932 与 label，拼成七列行。
  ///
  /// 用 `upsert` 而不是导入用的 `replaceFrom`：粘一条码不该把用户既有的其它 profile
  /// 全部清掉。
  Future<void> _pasteLunaHookCode() async {
    final String? executable = _session.currentLaunchExecutable;
    if (executable == null) {
      // 没有正在运行的游戏 = 算不出身份哈希，这条码存下来也永远匹配不上。
      FushiToast.show(
        msg: t.game_text_thread_hint,
        severity: ToastSeverity.error,
      );
      return;
    }
    final ({String code, String label})? pasted =
        await showAppDialog<({String code, String label})>(
          context: context,
          builder: (BuildContext _) => _HookCodePasteDialog(
            initialLabel: executable.split(RegExp(r'[/\\]')).last,
          ),
        );
    if (pasted == null || !mounted) return;
    final String code = normalizeGalHookCode(pasted.code);
    final String label = pasted.label.trim();
    if (code.isEmpty) {
      FushiToast.show(
        msg: t.game_hook_code_paste_invalid,
        severity: ToastSeverity.error,
      );
      return;
    }
    try {
      final String hash = await sha256File(File(executable));
      final LunaHookCodeProfileStore store =
          await LunaHookCodeProfileStore.openDefault();
      await store.upsert(
        LunaHookCodeProfile(
          executableSha256: hash,
          moduleName: '',
          moduleSha256: '',
          codepage: 932,
          hookCode: code,
          label: label.isEmpty
              ? executable.split(RegExp(r'[/\\]')).last
              : label,
        ),
      );
      if (!mounted) return;
      FushiToast.show(
        msg: t.game_hook_code_paste_saved,
        severity: ToastSeverity.success,
      );
    } catch (_) {
      if (!mounted) return;
      FushiToast.show(
        msg: t.audiobook_import_error,
        severity: ToastSeverity.error,
      );
    }
  }

  Future<void> _saveSelectedLunaHookCode() async {
    final String? executable = _session.currentLaunchExecutable;
    final TexthookerTextThread? thread = _session.selectedTextThread;
    final String? hookCode = thread?.hookCode;
    if (executable == null || hookCode == null || hookCode.trim().isEmpty) {
      // 没选文本线程就点保存＝前置条件不满足、什么都没存下，必须让用户看出这次没成。
      FushiToast.show(
        msg: t.game_text_thread_hint,
        severity: ToastSeverity.error,
      );
      return;
    }
    try {
      final File executableFile = File(executable);
      final String hash = await sha256File(executableFile);
      final String label = executable.split(RegExp(r'[/\\]')).last;
      final LunaHookCodeProfileStore store =
          await LunaHookCodeProfileStore.openDefault();
      await store.upsert(
        LunaHookCodeProfile(
          executableSha256: hash,
          moduleName: '',
          moduleSha256: '',
          codepage: 932,
          hookCode: hookCode,
          label: label,
        ),
      );
      FushiToast.show(
        msg: '${t.game_workbench_hook_code} · ${t.dialog_save}',
        severity: ToastSeverity.success,
      );
    } catch (_) {
      FushiToast.show(
        msg: t.audiobook_import_error,
        severity: ToastSeverity.error,
      );
    }
  }

  void _onAttachedTextChanged() {
    if (!mounted) return;
    final String? lineId = _activeLineId;
    final TexthookerLineEntry? line = lineId == null
        ? null
        : _session.entryById(lineId);
    setState(() {
      if (line != null) _activeSentence = _visibleHookLineText(line).text;
    });
  }

  @override
  String? get popupBaseSentence => _activeSentence;

  @override
  int? get lookupTextShownMs {
    final String? lineId = _activeLineId;
    final TexthookerLineEntry? line = lineId == null
        ? null
        : _session.entryById(lineId);
    return line == null
        ? null
        : DateTime.now().difference(line.receivedAt).inMilliseconds;
  }

  Map<String, String> _fieldsForMine(
    Map<String, String> fields,
    _GameMiningInputs inputs,
  ) {
    final String? visible = inputs.lineText;
    if (visible != null && visible != inputs.line?.text) {
      return Map<String, String>.from(fields)..['sentence'] = visible;
    }
    return injectActiveSentence(fields, inputs.activeSentence);
  }

  ({String text, int sourceOffset}) _visibleHookLineText(
    TexthookerLineEntry line,
  ) {
    final GalAttachedTextController attached =
        GalHookTextOverlayController.instance.attachedText;
    return galLookupVisibleHookLineText(
      source: line.text,
      currentSession:
          _session.state.isActive && _session.isLineInCurrentSession(line),
      sessionExecutable: _session.currentCaptureExecutable,
      attachedExecutable: attached.executablePath,
      attachedSha256: attached.executableSha256,
      profile: attached.profile,
      client: attached.currentClient,
    );
  }

  void _onSessionChanged() {
    if (!mounted) return;
    setState(() {});
    _maybeScheduleCaptureSetupDialog();
  }

  /// 外部窗口挖矿模式条：展示已绑定窗口标题 + 重选/解绑；未绑定时点击选窗口。
  Widget _buildExternalWindowBar(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final ExternalWindowInfo? bound = _session.state.boundWindow;
    return FushiSkinSwitch(
      apple: (BuildContext context) =>
          _buildAppleExternalWindowBar(context, bound),
      material: (BuildContext context) {
        return Material(
          // 走共享设计 token 的语义 overlay 面（顶层容器面调性），不在页面里直接引原始
          // ColorScheme 面 token（MD3 守卫要求 ordinary chrome 走共享组件）。
          // Apple：surfaces.overlay 是 systemGray4 档（深 #48484A）的占位色，整条
          // 铺开就是一块重灰；改成内容层分组底（secondarySystemGroupedBackground）。
          color: FushiDesignTokens.of(context).surfaces.overlay,
          child: InkWell(
            onTap: _pickExternalWindow,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: <Widget>[
                  FushiIcon(FushiIcons.crop, size: 18, color: colors.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      bound == null
                          ? t.external_window_none
                          : (bound.title.isEmpty
                                ? '#${bound.hwnd}'
                                : bound.title),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                  if (bound != null)
                    FushiIconButton(
                      icon: FushiIcons.linkOff,
                      size: 18,
                      tooltip: t.external_window_unbind,
                      onTap: () => unawaited(_session.bindWindow(null)),
                    ),
                  FushiIconButton(
                    icon: FushiIcons.refresh,
                    size: 18,
                    tooltip: t.external_window_refresh,
                    onTap: _pickExternalWindow,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Cupertino 外部窗口条：玻璃材质浮条（不铺整条灰底），点条重新选窗。
  Widget _buildAppleExternalWindowBar(
    BuildContext context,
    ExternalWindowInfo? bound,
  ) {
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    return Padding(
      key: const ValueKey<String>('game-external-window-bar'),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: FushiGlassSurface(
        borderRadius: metrics.groupBorderRadius,
        child: FushiAppleRow(
          onTap: _pickExternalWindow,
          stateBackground: false,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: metrics.rowHorizontal,
              vertical: 4,
            ),
            child: Row(
              children: <Widget>[
                FushiIcon(
                  FushiIcons.crop,
                  size: metrics.leadingIconSize,
                  color: apple.accent,
                ),
                SizedBox(width: metrics.leadingGap),
                Expanded(
                  child: Text(
                    bound == null
                        ? t.external_window_none
                        : (bound.title.isEmpty
                              ? '#${bound.hwnd}'
                              : bound.title),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: metrics.titleStyle(context),
                  ),
                ),
                if (bound != null)
                  FushiIconButton(
                    icon: FushiIcons.linkOff,
                    tooltip: t.external_window_unbind,
                    onTap: () => unawaited(_session.bindWindow(null)),
                  ),
                FushiIconButton(
                  icon: FushiIcons.refresh,
                  tooltip: t.external_window_refresh,
                  onTap: _pickExternalWindow,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _onLines() {
    if (!mounted) return;
    final List<TexthookerLineEntry> lines = TexthookerService.instance.entries;
    final String? latestId = lines.isEmpty ? null : lines.last.id;
    final bool receivedNewLine =
        latestId != null && latestId != _lastObservedLineId;
    _lastObservedLineId = latestId;
    // 跟随开着但用户手动滚离底部时不硬拽回底部（否则打断上翻回看）；此时累积未读，
    // 露出「未读 N」胶囊供一键回到最新。
    final bool follow = _followLive && _scroll.atLatest;
    final ({String lineId, int charIndex})? autoLookup =
        receivedNewLine && follow ? _autoLookupTargetFor(lines.last) : null;
    setState(() {
      if (!follow && receivedNewLine) _unreadLines++;
      // 新句一到，上一句还没弹出的自动查词就作废（只查最新那句）：新句不符合条件
      // （没有可查字 / 回看历史中）时也不能让旧目标在帧后弹出来。
      if (receivedNewLine) _autoLookupTarget = autoLookup;
    });
    _maybeScheduleCaptureSetupDialog();
    if (autoLookup == null) return;
    // 列表停在最新时新句当帧就排在底部（[FushiLatestList]）：布局之后取它的矩形。
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _runAutoLookup(autoLookup),
    );
  }

  /// 新句到达时是否自动查词、从哪个字起查（反馈 q9Jcu_Zr2_）。
  ///
  /// 只在开关开着、本页在屏上（[TickerMode]）、没有对话框压着查词层、用户没在
  /// 嵌套弹窗里往下钻（可见层数 ≤ 1）时触发；超长 / 批量文本不逐字渲染
  /// （BUG-1597），没有可点的字，不查。起查字取可见文本里第一个可查字
  /// （[firstLookupCharIndex]），换算回整行下标——与手点那个字同一坐标。
  ({String lineId, int charIndex})? _autoLookupTargetFor(
    TexthookerLineEntry line,
  ) {
    if (!_autoLookupNewLines ||
        !TickerMode.of(context) ||
        lookupPopupHiddenByDialog ||
        _popup.entries.where((DictionaryPopupEntry e) => e.visible).length >
            1) {
      return null;
    }
    final ({String text, int sourceOffset}) visible = _visibleHookLineText(
      line,
    );
    if (texthookerLinePresentation(visible.text) !=
        TexthookerLinePresentation.interactive) {
      return null;
    }
    final int? first = firstLookupCharIndex(visible.text);
    if (first == null) return null;
    return (lineId: line.id, charIndex: visible.sourceOffset + first);
  }

  /// 帧后按锚点字的真实矩形弹卡。锚点没建出来（被筛选隐藏、列表没跟到底）就放弃；
  /// 期间又来了更新的句子则让给它（只查最新那句）。
  void _runAutoLookup(({String lineId, int charIndex}) target) {
    if (!mounted || _autoLookupTarget != target) return;
    _autoLookupTarget = null;
    if (!_autoLookupNewLines || lookupPopupHiddenByDialog) return;
    final RenderObject? anchor = _autoLookupAnchorKey.currentContext
        ?.findRenderObject();
    if (anchor is! RenderBox || !anchor.attached || !anchor.hasSize) return;
    final TexthookerLineEntry? line = _session.entryById(target.lineId);
    if (line == null) return;
    final Rect rect = anchor is _RenderTexthookerAutoLookupAnchor
        ? anchor.resolveGlobalRect()
        : (anchor.localToGlobal(Offset.zero) & anchor.size);
    if (rect.isEmpty) return;
    // 不自动发音：新句到达时游戏自己正在放这句的语音，再念一遍首词只会盖住它。
    _lookupFromChar(line, target.charIndex, rect, autoRead: false);
  }

  void _setAutoLookupNewLines(bool value) => unawaited(
    ref
        .read(preferencesRepositoryProvider)
        .setTexthookerAutoLookupNewLines(value),
  );

  /// 本页开关与切配置都走这里。
  void _onAutoLookupPrefChanged() {
    if (!mounted) return;
    setState(() {
      if (!_autoLookupNewLines) _autoLookupTarget = null;
    });
  }

  void _maybeScheduleCaptureSetupDialog() {
    if (!mounted ||
        !widget.captureSetupEnabled ||
        !TickerMode.of(context) ||
        _captureSetupDialogOpen ||
        _captureSetupDialogScheduled) {
      return;
    }
    final GalAttachedTextController attachedText =
        GalHookTextOverlayController.instance.attachedText;
    final GalHookSessionState state = _session.state;
    final DateTime? sessionStartedAt = state.sessionStartedAt;
    if (!shouldPromptGalCaptureSetup(
      state: state,
      requiresTextThread: _session.requiresTextThreadSelection,
      selectedTextThreadKey: _session.selectedTextThreadKey,
      textThreadCount: _session.textThreads.length,
      sessionAlreadyPrompted: _captureSetupShownForSession == sessionStartedAt,
      lookupRiskAcceptancePending: attachedText.needsUnsafeRiskAcceptance,
    )) {
      return;
    }
    _captureSetupDialogScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _captureSetupDialogScheduled = false;
      if (!mounted || !widget.captureSetupEnabled || !TickerMode.of(context)) {
        return;
      }
      final GalHookSessionState latest = _session.state;
      if (latest.sessionStartedAt != sessionStartedAt ||
          !shouldPromptGalCaptureSetup(
            state: latest,
            requiresTextThread: _session.requiresTextThreadSelection,
            selectedTextThreadKey: _session.selectedTextThreadKey,
            textThreadCount: _session.textThreads.length,
            sessionAlreadyPrompted: false,
            lookupRiskAcceptancePending: attachedText.needsUnsafeRiskAcceptance,
          )) {
        return;
      }
      _captureSetupShownForSession = sessionStartedAt;
      _captureSetupDialogOpen = true;
      final GalCaptureSetupOutcome? outcome = await _presentCaptureSetupDialog(
        attachedText,
      );
      _captureSetupDialogOpen = false;
      // 「本会话已提示过」这个标记的唯一用途，是让**用户主动关掉**弹窗后不再被每来
      // 一行台词就弹一次（选中线程有自己的判据 selectedTextThreadKey == null，不靠
      // 它）。给点击风险确认让位不是用户的意思：标记落在 showAppDialog 之前，让位
      // 又把弹窗关掉，于是确认完风险之后本会话再也拿不到捕获设置——右栏独有的采集源
      // 判读 / 语音轨试听 / BGM 排除全都没了，而且全仓只有这一个构造点，没有手动重开
      // 入口。所以只回滚这一条出口，用户自己关掉的照旧不再提示。
      if (outcome == GalCaptureSetupOutcome.yieldedToRiskConsent) {
        _captureSetupShownForSession = null;
      }
    });
  }

  /// texthooker 每次点词复用热槽（`reuseWarmSlot: true`），可见栈至多一层（+ 隐藏热槽）；
  /// 关一层即收起当前查词。逐层关索引取最后可见层（无可见层回退 0，与 barrier 只在有可见层
  /// 时才渲染一致）。
  int get _topVisiblePopupIndex {
    final int i = _popup.lastVisibleIndex;
    return i < 0 ? 0 : i;
  }

  /// TODO-1052：barrier 水平拖过阈关一层（判轴/累积/阈值收在
  /// [LookupDismissBarrier] 内，BUG-1757：横拖不进手势竞技场）。
  void _dismissTopNestedPopup() {
    popNestedPopupAt(_topVisiblePopupIndex, _popup);
  }

  /// 从命中的那个字起做查词（BUG-1478）。
  ///
  /// 查询串是「该字到行尾」截断到 [kLookupQueryMaxChars] 的一段（共享
  /// [lookupQueryFromIndex]，游戏内查词走同一份），**不是**分词器
  /// 切出来的那个词：引擎本来就按查询串做最长匹配并回报 `bestLength`（弹窗据此高亮
  /// 整词跨度），所以点「永」照样命中「永遠」，而点「遠」能单独查到「遠」——
  /// 老实现把整词当查询串，后者根本无从下手。
  void _onCharTap(TexthookerLineEntry line, int charIndex, Rect rect) =>
      _lookupFromChar(line, charIndex, rect, autoRead: true);

  /// 手点（[_onCharTap]）与新句自动查词（[_runAutoLookup]）共用的查词入口：
  /// 查询串从命中字起算，顶层复用热槽。
  void _lookupFromChar(
    TexthookerLineEntry line,
    int charIndex,
    Rect rect, {
    required bool autoRead,
  }) {
    final String word = lookupQueryFromIndex(line.text, charIndex);
    if (word.isEmpty) return;
    _selectLine(line);
    // 共用宿主：栈里若是查词 tab 的会话，先收回热槽、渲染方换成本页。
    _popupHost.claimForLookup(this);
    // BUG-1028：顶层查词复用常驻热槽（reuseWarmSlot:true）而非 replaceStack 冷建，
    // 复用已预热的弹窗 WebView，消除冷启动延迟（对齐 home_dictionary_page.dart:752）。
    // 无热槽（低内存 / seed 未就绪）时 beginTop 自动退回压新层，行为不变。
    pushNestedPopup(
      query: word,
      rubySpans: rubySpansForQuery(line.rubySpans, charIndex, word.length),
      selectionRect: rect,
      controller: _popup,
      reuseWarmSlot: true,
      autoRead: autoRead,
    );
  }

  void _selectLine(TexthookerLineEntry line) {
    final String sentence = _visibleHookLineText(line).text;
    if (_activeLineId == line.id && _activeSentence == sentence) return;
    _miningDraft.clear();
    setState(() {
      _activeLineId = line.id;
      _activeSentence = sentence;
    });
  }

  // 「＋」按钮的快捷键提示跟随下面 [_handlePopupHardwareKey] 实际派发的动作。
  @override
  ShortcutAction? get dictionaryPopupMineShortcutAction =>
      ShortcutAction.popupMineEntry;

  /// Root Overlay 与原生 WebView 都不保证存在可用的 Flutter Focus 后代。
  ///
  /// 因此仅在 texthooker 查词弹窗可见时，从 [HardwareKeyboard] 的页面生命周期
  /// handler 接收查词弹窗自己的四个动作（词条导航 / 制卡 / 发音）的键盘绑定。它先于
  /// Focus/Shortcuts 路由处理命中的事件，不依赖浮层焦点；app 内弹窗的 JS 键盘判定是
  /// 关的，同一次按键不会再在 WebView 里制出第二张卡。执行体与键盘 / 手柄在别的宿主上
  /// 同一个（[tryDictionaryPopupShortcut]）；BUG-5968 之前这里只认制卡一个键。要打进
  /// 文本框的字符键不问。
  bool _handlePopupHardwareKey(KeyEvent event) {
    if (!mounted || !_ownsVisiblePopup) return false;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    if (keyTypesIntoFocusedTextField(event)) return false;
    return tryDictionaryPopupShortcut(
      mixinAppModel.shortcutRegistry,
      KeyboardShortcutInput(
        event.logicalKey,
        modifiers: activeModifierKeys(),
        physicalKey: focusedEditableText() == null ? event.physicalKey : null,
      ),
      isRepeat: event is KeyRepeatEvent,
    );
  }

  /// 翻转某行收藏态（仅会话内存态，不落 DB）。service 通知 → [_onLines] setState 刷新徽章。
  void _toggleLineFavorite(TexthookerLineEntry line) {
    TexthookerService.instance.toggleLineFavorite(line.id);
  }

  /// 未读胶囊点击：滚到最新一行并清零未读计数。
  void _jumpToLatestAndClearUnread() {
    setState(() => _unreadLines = 0);
    _scroll.showLatest(context);
  }

  @override
  Widget build(BuildContext context) {
    // BUG-3685：探针挂在本页路由里，路由被压住 / 回到栈顶时刷新根 Overlay 浮层。
    return LookupOwnerRouteProbe(
      onChanged: _onLookupOwnerRouteChanged,
      child: LookupPopupPopScope(
        popup: _popup,
        isOpen: () => _ownsPopupOnScreen,
        closeTop: _dismissTopNestedPopup,
        child: _buildPage(context),
      ),
    );
  }

  /// BUG-3685（反馈 5yWS2o6U6q）：查词浮层挂在根 Overlay、跟随本页路由。别的整页
  /// 推上来（设置 / 反馈……）时本页不再是栈顶，[DictionaryPageMixin] 把浮层停靠屏外、
  /// 撤掉整屏 barrier——否则 `Overlay.rearrange` 把浮层排回最顶，压住新页面、吃掉点击。
  /// 本页所在路由，在 [didChangeDependencies]（element 仍 active）里取：[lookupOwnerRoute]
  /// 由根 Overlay 浮层在它自己的 build 里读，那时本页可能已 deactivate（换宿主 / 卸载
  /// 的同一帧），不能再从本页 context 往上找。
  ModalRoute<Object?>? _ownerRoute;

  @override
  ModalRoute<Object?>? get lookupOwnerRoute => mounted ? _ownerRoute : null;

  /// [LookupOwnerRouteProbe] 回报本页路由栈顶状态变了：帧后刷新根 Overlay 浮层 entry
  /// （它只在自己 build 时读 [lookupOwnerRoute]；探针回调在 build 阶段，不能同步刷新）。
  void _onLookupOwnerRouteChanged() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncPopupOverlay();
    });
  }

  Widget _buildPage(BuildContext context) {
    final bool captureSetupVisible = TickerMode.of(context);
    final List<TexthookerTextThread> textThreads = _session.textThreads;
    final String? selectedTextThreadKey = _session.selectedTextThreadKey;
    final List<TexthookerLineEntry> lines = _session.workbenchLines;
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncPopupOverlay());
    if (captureSetupVisible && widget.captureSetupEnabled) {
      _maybeScheduleCaptureSetupDialog();
    }
    if (widget.embedded) {
      // 动作不再挤在页头右上角：起点 / 停止进会话状态块，工具组进状态块下方
      // （宽屏侧栏是带名称的分段列表，窄屏是带字 chip 条），页头只留分段页签 / 返回。
      final Widget? sectionTabs = widget.navigation ?? _buildSectionTabs();
      return Column(
        children: <Widget>[
          if (sectionTabs != null)
            FushiPageHeader.customTitle(title: sectionTabs)
          else
            FushiPageHeader(
              title: t.game_capture_workbench,
              leading: widget.onShowLibrary == null
                  ? null
                  : FushiIconButton(
                      icon: FushiIcons.back,
                      tooltip: t.game_back_to_library,
                      onTap: widget.onShowLibrary,
                    ),
            ),
          Expanded(
            child: _buildMonitorBody(
              context,
              lines,
              textThreads,
              selectedTextThreadKey,
              embeddedSession: true,
            ),
          ),
        ],
      );
    }
    // 重设计外壳（墨水屏除外）：独立页换成页头大字。工作台是定高版面（会话卡 +
    // 自带滚动的台词面板），正文排在页头下沿以下、不铺到页头底下。
    if (shellRedesignActive(context)) {
      return FushiMastheadScaffold(
        title: t.texthooker,
        actions: _buildAppBarActions(),
        extendBodyBehindHeader: false,
        body: _buildMonitorBody(
          context,
          lines,
          textThreads,
          selectedTextThreadKey,
        ),
      );
    }
    return Scaffold(
      appBar: FushiAppBar(
        title: Text(t.texthooker),
        actions: _buildAppBarActions(),
      ),
      body: _buildMonitorBody(
        context,
        lines,
        textThreads,
        selectedTextThreadKey,
      ),
    );
  }

  /// 嵌入模式（[HomeGamePage]）与独立模式（[Scaffold]+[AppBar]）共用的会话工具。
  /// 两模式工具集合与行为调用完全一致，只是摆法不同：
  ///
  /// - 嵌入模式（2026-11 拼贴改版）：「启动并捕获 / 附着并捕获」是会话状态块里的
  ///   两张大动作卡，会话进行中换成「停止监听」（见 [_SessionOverviewCard]）；其余
  ///   工具**带名称与当前值**摆在状态块下方——宽屏侧栏是分段列表，窄屏是带字 chip
  ///   条——不再是一排无字图标，也不收进「更多」菜单（其中两项本身带状态：音频降级
  ///   档位、外部窗口挖矿开关态，藏起来就看不见在哪一档）。清空台词是破坏性操作，
  ///   单独成组、红字，与常用工具隔开。
  /// - 独立模式：AppBar 动作区，纯图标 + tooltip（[_buildAppBarActions]）。
  ///
  /// 返回按语义分好的三组（捕获 / 会话工具 / 清空）。「兼容性诊断」入口已删——它
  /// 收进游戏「设置」，工具栏再放一份纯冗余。
  List<List<_SessionTool>> _buildToolbarActions({required bool embedded}) {
    final GalHookSessionState state = _session.state;
    // 启动 / 附着是会话未开始时的主操作；会话进行中它们退居工具组（仍可用：换一个
    // 游戏重新捕获），主位让给「停止监听」。
    final bool primaryStart = embedded && !state.isActive;
    final List<_SessionTool> captureTools = <_SessionTool>[
      if (_hookCapture && !primaryStart)
        _SessionTool(
          icon: Icons.rocket_launch_outlined,
          label: t.game_launch_and_capture,
          start: true,
          onTap: _launchGalgameEngineHook,
        ),
      // 「游戏已经自己在跑」是和「让 Fushi 拉起游戏」同等常见的起点（Steam / 启动器 /
      // 转区工具拉起的进程都属此列），两条起点并列摆出来，用户不必为了捕获而重启游戏。
      if (_hookCapture && !primaryStart)
        _SessionTool(
          icon: Icons.cable_outlined,
          label: t.game_attach_and_capture,
          focusId: const FushiFocusId('game-toolbar-attach'),
          start: true,
          onTap: _attachToRunningGame,
        ),
      // 第三个起点：Hook 进不去的游戏走 OCR（不注入）。
      if (_hookCapture && !primaryStart)
        _SessionTool(
          icon: FushiIcons.ocr,
          label: t.game_ocr_capture,
          focusId: const FushiFocusId('game-toolbar-ocr'),
          start: true,
          onTap: _startOcrCapture,
        ),
      if (state.isActive && state.isOcrMode)
        _SessionTool(
          icon: FushiIcons.crop,
          label: t.game_ocr_region_adjust,
          focusId: const FushiFocusId('game-toolbar-ocr-region'),
          onTap: _adjustOcrRegion,
        ),
      // 暂停识别（菜单 / 战斗等不是台词的画面）：真开关，开关态走图标形态 + 选中态底双通道。
      // 与游戏画面上 OCR 浮条的暂停键是同一个 [GalHookSessionController.setOcrPaused]。
      if (state.isActive && state.isOcrMode)
        _SessionTool(
          id: 'game-toolbar-ocr-pause',
          icon: state.ocrPaused
              ? Icons.play_circle_outline
              : Icons.pause_circle_outline,
          label: t.game_ocr_pause,
          selected: state.ocrPaused,
          onTap: () => _session.setOcrPaused(!state.ocrPaused),
        ),
      // 嵌入模式的「停止监听」是状态块里的带字主操作，不在工具组里重复。
      if (state.isActive && !embedded)
        _SessionTool(
          icon: Icons.stop_circle_outlined,
          label: t.game_stop_listening,
          onTap: () => unawaited(_session.stopCapture()),
        ),
      // 会话音轨面板直达入口：排除 BGM 是会话级操作，此前只能从「某一句的
      // 选轨对话框」绕进去（先随便找一句才能排除，入口藏反了）。
      if (_hookCapture &&
          state.isActive &&
          _session.selectedTextThreadKey != null)
        _SessionTool(
          focusId: const FushiFocusId('game-toolbar-tracks'),
          icon: Icons.multitrack_audio_outlined,
          label: t.game_audio_tracks,
          onTap: () => unawaited(_showSessionTrackPanel()),
        ),
    ];
    final List<_SessionTool> sessionTools = <_SessionTool>[
      // 音频降级档位与捕获健康都属于 hook 会话；外部 texthooker 没有会话，不摆。
      if (_hookCapture)
        _SessionTool(
          id: 'game-toolbar-audio-fallback',
          icon: Icons.graphic_eq,
          label: t.game_audio_fallback_policy,
          value: _audioFallbackPolicyLabel(state.audioFallbackPolicy),
          onTap: () => unawaited(_showAudioFallbackPolicyDialog()),
        ),
      // 唯一的真开关。开关态走「图标形态 + 开关 / 选中态底」双通道（不靠颜色单
      // 通道，色觉障碍用户也分得清）。
      if (_hookCapture)
        _SessionTool(
          id: 'game-toolbar-external-window',
          icon: state.externalWindowMode
              ? Icons.open_in_new
              : Icons.open_in_new_off,
          label: t.external_window_mining,
          selected: state.externalWindowMode,
          onTap: () => unawaited(_toggleExternalWindowMode()),
        ),
      if (_hookCapture)
        _SessionTool(
          id: 'game-toolbar-hook-overlay',
          icon: Icons.picture_in_picture_alt_outlined,
          label: t.game_show_hook_text_window,
          onTap: () =>
              unawaited(GalHookTextOverlayController.instance.showManually()),
        ),
      if (_hookCapture)
        _SessionTool(
          id: 'game-toolbar-health',
          icon: Icons.monitor_heart_outlined,
          label: t.game_health,
          onTap: () => unawaited(_showHealthDialog()),
        ),
    ];
    final List<_SessionTool> clearTools = <_SessionTool>[
      _SessionTool(
        icon: Icons.delete_outline,
        label: t.game_workbench_clear_lines,
        danger: true,
        onTap: TexthookerService.instance.clear,
      ),
    ];
    return <List<_SessionTool>>[
      captureTools,
      sessionTools,
      clearTools,
    ].where((List<_SessionTool> g) => g.isNotEmpty).toList(growable: false);
  }

  /// 独立模式（AppBar）的动作：三组按序铺平成图标钮。
  List<Widget> _buildAppBarActions() => <Widget>[
    for (final List<_SessionTool> group in _buildToolbarActions(
      embedded: false,
    ))
      for (final _SessionTool tool in group) tool.button(),
  ];

  /// 三档选择对话框。每档都写清代价——这不是「高级选项」，是用户每局都要按游戏
  /// 有没有逐句语音来定的判断。
  Future<void> _showAudioFallbackPolicyDialog() async {
    return fushiPresentBySkin<void>(
      context,
      apple: () async => _showAppleAudioFallbackPolicy(),
      material: () async {
        await showAppDialog<void>(
          context: context,
          builder: (BuildContext dialogContext) => FushiAlertDialog(
            title: Text(t.game_audio_fallback_policy),
            content: SizedBox(
              width: 460,
              child: ListenableBuilder(
                listenable: _session,
                builder: (BuildContext context, Widget? child) {
                  final GalAudioFallbackPolicy current =
                      _session.state.audioFallbackPolicy;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      for (final GalAudioFallbackPolicy policy
                          in GalAudioFallbackPolicy.values)
                        FushiRadioListTile<GalAudioFallbackPolicy>(
                          value: policy,
                          groupValue: current,
                          title: Text(_audioFallbackPolicyLabel(policy)),
                          subtitle: Text(
                            _audioFallbackPolicyDescription(policy),
                          ),
                          onChanged: (GalAudioFallbackPolicy? picked) {
                            if (picked != null) {
                              _session.setAudioFallbackPolicy(picked);
                            }
                          },
                        ),
                    ],
                  );
                },
              ),
            ),
            actions: <Widget>[
              FushiTextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text(t.dialog_close),
              ),
            ],
          ),
        );
      },
    );
  }

  String _audioFallbackPolicyLabel(GalAudioFallbackPolicy policy) =>
      switch (policy) {
        GalAudioFallbackPolicy.full => t.game_audio_fallback_full,
        GalAudioFallbackPolicy.cleanOnly => t.game_audio_fallback_clean,
        GalAudioFallbackPolicy.resourceOnly => t.game_audio_fallback_resource,
      };

  String _audioFallbackPolicyDescription(GalAudioFallbackPolicy policy) =>
      switch (policy) {
        GalAudioFallbackPolicy.full => t.game_audio_fallback_full_hint,
        GalAudioFallbackPolicy.cleanOnly => t.game_audio_fallback_clean_hint,
        GalAudioFallbackPolicy.resourceOnly =>
          t.game_audio_fallback_resource_hint,
      };

  /// 会话健康状态对话框（原右栏常驻卡的新家）。内容仍是 [_CaptureHealthCard]，
  /// 随会话状态实时刷新；Anki 配置态来自 app 级 AnkiViewModel（BUG-1007 的接线）。
  Future<void> _showHealthDialog() async {
    return fushiPresentBySkin<void>(
      context,
      apple: () async => _showAppleHealth(),
      material: () async {
        await showAppDialog<void>(
          context: context,
          builder: (BuildContext dialogContext) => FushiAlertDialog(
            title: Text(t.game_health),
            content: SizedBox(
              width: 460,
              child: ListenableBuilder(
                listenable: _session,
                builder: (BuildContext context, Widget? child) =>
                    _CaptureHealthCard(
                      state: _session.state,
                      endpoints: _session.endpointStatuses,
                      // BUG-1007 根因修复：健康卡 Anki 行此前写死「未配置」，不反映真实
                      // 配置。接 app 级 AnkiViewModel 的已配置判定（牌组 + 笔记类型均已选）。
                      ankiConfigured: ref.watch(
                        ankiViewModelProvider.select(
                          (AnkiUiState uiState) => uiState.isConfigured,
                        ),
                      ),
                    ),
              ),
            ),
            actions: <Widget>[
              FushiTextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text(t.dialog_close),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget? _buildSectionTabs() {
    if (widget.onShowLibrary == null || widget.onShowDiagnostics == null) {
      return null;
    }
    return GameSectionTabs(
      selected: GameSection.monitor,
      focusIdPrefix: 'game-capture-tab',
      onSelectLibrary: widget.onShowLibrary!,
      onSelectMonitor: () {},
    );
  }

  Widget _buildMonitorBody(
    BuildContext context,
    List<TexthookerLineEntry> lines,
    List<TexthookerTextThread> textThreads,
    String? selectedTextThreadKey, {
    bool embeddedSession = false,
  }) {
    final GalHookSessionState state = _session.state;
    final GalWorkbenchReadiness readiness = galWorkbenchReadiness(
      state: state,
      requiresTextThread: _session.requiresTextThreadSelection,
      selectedTextThreadKey: selectedTextThreadKey,
    );
    final TexthookerLineEntry? selectedLine = _selectedLine(lines);
    // 嵌入模式（游戏 › 工作台）：起点 / 停止与带名称的会话工具都进会话状态区；
    // 独立模式这些动作在 AppBar（[_buildAppBarActions]），状态区只展示状态。
    final List<List<_SessionTool>> sessionTools = embeddedSession
        ? _buildToolbarActions(embedded: true)
        : const <List<_SessionTool>>[];
    final bool canStart = embeddedSession && _hookCapture && !state.isActive;
    final String? launchExe = state.launchExe;
    final GalgameEntry? sessionGame =
        launchExe == null || launchExe.trim().isEmpty
        ? null
        : findGalgameByExePath(_appModel.galgameRepo.games, launchExe);
    // BUG-1007：Anki 是否已配置（牌组 + 笔记类型均已选），实时信号「Anki」格用。
    final bool ankiConfigured = ref.watch(
      ankiViewModelProvider.select(
        (AnkiUiState uiState) => uiState.isConfigured,
      ),
    );
    // Cupertino（iOS 27 / macOS 27）：三栏 / 根列表版面（games/apple/），数据与
    // 动作与下面的 M3E 版面同一份。
    return FushiSkinSwitch(
      apple: (BuildContext context) => _buildAppleMonitorBody(
        context,
        lines,
        textThreads,
        selectedTextThreadKey,
        readiness: readiness,
        selectedLine: selectedLine,
        sessionTools: sessionTools,
        canStart: canStart,
        embeddedSession: embeddedSession,
        sessionGame: sessionGame,
        ankiConfigured: ankiConfigured,
      ),
      material: (BuildContext context) {
        // 工作台是固定版面（会话区 + 自带滚动的台词面板）：滚轮停在状态区、线程 /
        // 筛选行、卡片头、空白处时转给台词列表，任意位置都滚得动；指针下还能滚的
        // 嵌套滚动区（列表本身、侧栏、侧板内容）仍由它自己接。不改成整页滚动：「跟随
        // 实时」每来一句就把列表推到底，整页滚动会让状态区（停止监听 / 游戏内
        // 查词）在捕获期间常驻滚出视口，宽屏的本句详情侧板也没法再贴着列表。
        return WheelScrollForwarder(
          controller: _scroll,
          child: Column(
            children: <Widget>[
              if (state.externalWindowMode) _buildExternalWindowBar(context),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                  child: LayoutBuilder(
                    builder: (BuildContext context, BoxConstraints box) {
                      final bool compact = box.maxWidth < 840;
                      final bool sideColumn =
                          box.maxWidth >= kGalWorkbenchSideColumnBreakpoint;
                      // 会话状态区：拼贴色块（开始块 / 当前游戏 + 实时信号）+ 游戏内
                      // 查词能力小卡 + 带名称的会话工具（危险操作单独隔开）。
                      final Widget overview = _SessionOverviewCard(
                        state: state,
                        readiness: readiness,
                        compact: compact,
                        layout: sideColumn
                            ? _SessionCardLayout.side
                            : _SessionCardLayout.banner,
                        game: sessionGame,
                        ankiConfigured: ankiConfigured,
                        onLaunch: canStart ? _launchGalgameEngineHook : null,
                        onAttach: canStart ? _attachToRunningGame : null,
                        onOcr: canStart ? _startOcrCapture : null,
                        onStop: embeddedSession && state.isActive
                            ? () => unawaited(_session.stopCapture())
                            : null,
                        tools: sessionTools,
                        notices: <Widget>[
                          if (state.knifeTextServiceIniPath != null)
                            _buildKnifeTextServiceNotice(state),
                        ],
                        footer: <Widget>[
                          if (_hookCapture)
                            GalAttachedLookupWorkbench(
                              controller: GalHookTextOverlayController
                                  .instance
                                  .attachedText,
                              hasSelectedBodyThread:
                                  selectedTextThreadKey != null &&
                                  textThreads.any(
                                    (TexthookerTextThread thread) =>
                                        thread.key == selectedTextThreadKey,
                                  ),
                              bodyPreview: _selectedThreadPreview(
                                textThreads,
                                selectedTextThreadKey,
                              ),
                            ),
                        ],
                      );
                      final Widget live = _buildLiveLinesPanel(
                        context,
                        lines,
                        textThreads,
                        selectedTextThreadKey,
                        readiness: readiness,
                      );
                      // 「本句音轨」不再常驻占 1/3 宽度：只有选中一句台词才出现——宽屏
                      // 是右侧详情侧板，窄屏是底部本句条 + 底部 sheet。健康状态在工具组
                      // 「健康状态」对话框（同页签栏的「兼容性诊断」也有完整版）。
                      final Widget lineTracks =
                          readiness == GalWorkbenchReadiness.waitingForThread
                          ? const _ThreadSelectionRequiredCard()
                          : _LineTracksCard(
                              session: _session,
                              line: selectedLine,
                              onClose: _clearSelectedLine,
                            );
                      // 横排（台词列表上方）时会话区与台词面板分同一列固定高度。2026-11
                      // 拼贴改版后会话区（开始块两张大动作卡 + 带字工具条 + 游戏内查词）
                      // 比旧状态条高得多，原样塞进 Column 会在矮窗（776×484 等）把台词
                      // 面板挤成 0 高并 RenderFlex 溢出。会话区因此封顶、超出部分在自己
                      // 的次级滚动区里滚，台词面板（主内容）始终保有
                      // [_kLiveLinesMinHeight]（矮窗时至少六成高度）。
                      final double overviewMaxHeight =
                          box.maxHeight - 12 - _kLiveLinesMinHeight >
                              box.maxHeight * 0.4
                          ? box.maxHeight - 12 - _kLiveLinesMinHeight
                          : box.maxHeight * 0.4;
                      final Widget bannerOverview = ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: overviewMaxHeight,
                        ),
                        // 与侧栏同理：次级滚动区的滚动通知不冒泡到页头，也不认领
                        // 页面的 PrimaryScrollController（台词列表才是主滚动）。
                        child: NotificationListener<Notification>(
                          onNotification: (Notification n) =>
                              n is ScrollNotification ||
                              n is ScrollMetricsNotification,
                          child: SingleChildScrollView(
                            key: const ValueKey<String>('game-session-banner'),
                            primary: false,
                            child: overview,
                          ),
                        ),
                      );
                      if (sideColumn) {
                        // 宽屏两栏：左侧栏（状态 / 能力 / 工具，自带滚动）+ 主区台词，
                        // 选中一句时右侧再展开详情侧板。
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            SizedBox(
                              width: kGalWorkbenchSideColumnWidth,
                              // 侧栏是视口内的次级滚动区，不是页面主滚动：它的滚动
                              // 通知若冒泡到页头，会让大标题收起 → 侧栏变高、内容
                              // 放得下被夹回顶部 → 标题又展开，来回跳（用户录屏
                              // 2026-11-16「往下拉有问题」）。页头只跟主内容走。
                              child: NotificationListener<Notification>(
                                onNotification: (Notification n) =>
                                    n is ScrollNotification ||
                                    n is ScrollMetricsNotification,
                                child: SingleChildScrollView(
                                  key: const ValueKey<String>(
                                    'game-session-side',
                                  ),
                                  // 次级滚动区不认领页面的 PrimaryScrollController：
                                  // 右栏台词列表才是主滚动，两边共用一个控制器会让
                                  // Scrollbar 报「attached to more than one
                                  // ScrollPosition」。
                                  primary: false,
                                  padding: const EdgeInsetsDirectional.only(
                                    end: 4,
                                  ),
                                  child: overview,
                                ),
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(child: live),
                            GalWorkbenchDetailPane(
                              open: selectedLine != null,
                              child: lineTracks,
                            ),
                          ],
                        );
                      }
                      if (box.maxWidth >= kGalWorkbenchWideBreakpoint) {
                        return Column(
                          children: <Widget>[
                            bannerOverview,
                            const SizedBox(height: 12),
                            Expanded(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  Expanded(child: live),
                                  GalWorkbenchDetailPane(
                                    open: selectedLine != null,
                                    child: lineTracks,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          bannerOverview,
                          const SizedBox(height: 12),
                          Expanded(child: live),
                          GalWorkbenchBottomReveal(
                            child: selectedLine == null
                                ? null
                                : _SelectedLineBar(
                                    key: const ValueKey<String>(
                                      'game-selected-line-bar',
                                    ),
                                    line: selectedLine,
                                    onOpenTracks: () =>
                                        unawaited(_showLineTracksSheet()),
                                    onClose: _clearSelectedLine,
                                  ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 当前选中的台词（只认用户选的，不再回落「最新一行」：详情侧板只在用户选了
  /// 一句时才出现）。选中行被清空 / 淘汰后返回 null，侧板随之收起。
  TexthookerLineEntry? _selectedLine(List<TexthookerLineEntry> lines) {
    final String? activeId = _activeLineId;
    if (activeId == null) return null;
    for (final TexthookerLineEntry line in lines) {
      if (line.id == activeId) return line;
    }
    return null;
  }

  /// Cupertino macOS 档工具栏的 Inspector 开关：展开着就收起（同时清掉选中行），
  /// 收着就钉开（无选中行时显示「未选择台词」占位）。
  void _toggleAppleInspector({required bool open}) {
    if (open) {
      setState(() {
        _appleInspectorPinned = false;
        _activeLineId = null;
        _activeSentence = null;
      });
      return;
    }
    setState(() => _appleInspectorPinned = true);
  }

  void _clearSelectedLine() {
    if (_activeLineId == null && _activeSentence == null) return;
    setState(() {
      _activeLineId = null;
      _activeSentence = null;
    });
  }

  /// 窄屏「本句音轨」：底部 sheet 承载与宽屏侧板同一张 [_LineTracksCard]，随会话
  /// 与台词实时刷新；选中行消失（清空 / 换线程）时显示「未选中」提示而不是旧数据。
  Future<void> _showLineTracksSheet() async {
    await adaptiveModalSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) {
        final double height = MediaQuery.sizeOf(sheetContext).height * 0.72;
        return SafeArea(
          top: false,
          child: SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: ListenableBuilder(
                listenable: Listenable.merge(<Listenable>[
                  _session,
                  TexthookerService.instance,
                ]),
                builder: (BuildContext context, Widget? child) =>
                    _LineTracksCard(
                      session: _session,
                      line: _selectedLine(_session.workbenchLines),
                      onClose: () => Navigator.of(sheetContext).maybePop(),
                    ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 手动重开「完成捕获设置」：等待选线程时空状态的「选择台词线程」按钮。
  ///
  /// 与自动弹出（[_maybeScheduleCaptureSetupDialog]）是同一个对话框，但**不**动
  /// 「本会话已提示过」标记——那个标记只管自动弹出要不要再打扰，用户主动点开不算。
  Future<void> _openCaptureSetupManually() async {
    if (_captureSetupDialogOpen) return;
    _captureSetupDialogOpen = true;
    try {
      await _presentCaptureSetupDialog(
        GalHookTextOverlayController.instance.attachedText,
      );
    } finally {
      _captureSetupDialogOpen = false;
    }
  }

  Future<GalCaptureSetupOutcome?> _presentCaptureSetupDialog(
    GalAttachedTextController attachedText,
  ) {
    // M3E 对话框；Apple 下 macOS 档窗口 sheet、iOS 档整页（用户 2026-11-24）。
    return showAdaptiveDialogSurface<GalCaptureSetupOutcome>(
      context: context,
      builder: (BuildContext dialogContext) => GalCaptureSetupDialog(
        session: _session,
        attachedText: attachedText,
        onSelectThread: (TexthookerTextThread thread) =>
            _session.selectTextThread(
              thread.nativeThreadId,
              threadKey: thread.key,
              remember: true,
            ),
      ),
    );
  }

  /// knife 的台词服务没开（附着到已在运行的游戏）：说明原因，并经用户点击把开关写进
  /// knife.ini。写入后要重启游戏才生效——服务只在游戏启动时读开关。
  Widget _buildKnifeTextServiceNotice(GalHookSessionState state) {
    if (state.knifeTextServiceIniWritten) {
      return FushiInlineNotice(
        severity: FushiNoticeSeverity.success,
        message: t.game_knife_text_service_written,
      );
    }
    return FushiInlineNotice(
      severity: FushiNoticeSeverity.warning,
      title: t.game_knife_text_service_off_title,
      message: state.knifeTextServiceIniWriteFailed
          ? t.game_knife_text_service_write_failed
          : t.game_knife_text_service_off_body,
      actions: <Widget>[
        FushiFilledButton.tonal(
          onPressed: _session.enableKnifeTextServiceInIni,
          child: Text(t.game_knife_text_service_enable_action),
        ),
      ],
    );
  }

  Widget _buildLiveLinesPanel(
    BuildContext context,
    List<TexthookerLineEntry> lines,
    List<TexthookerTextThread> textThreads,
    String? selectedTextThreadKey, {
    required GalWorkbenchReadiness readiness,
  }) {
    // 与线程下拉正交：[lines] 已按线程过滤，这里再按 [_lineFilter] 过滤成可见列表。
    final List<TexthookerLineEntry> visibleLines = lines
        .where((TexthookerLineEntry e) => lineMatchesFilter(e, _lineFilter))
        .toList(growable: false);
    final FushiTypography type = context.fushiType;
    final Widget threadSelector = _buildThreadSelector(
      textThreads,
      selectedTextThreadKey,
    );
    // 「文本处理」入口挂在选择器右侧：管线是按**所选线程**编排的，没选线程时必须
    // 禁用——否则等于对着一条空样例调规则，存下来也不知道存给了谁。
    final Widget threadRow = Row(
      children: <Widget>[
        Expanded(child: threadSelector),
        const SizedBox(width: 4),
        _buildTextProcessEntry(context, textThreads, selectedTextThreadKey),
      ],
    );
    // 桌面端鼠标必须能拖动这个横滚区（默认 dragDevices 不含 mouse）——全仓横向
    // 滚动区的统一包裹件，由 horizontal_drag_scroll_guard 钉死。
    final Widget filterChips = HorizontalDragScrollable(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: _buildFilterChips(context, lines),
      ),
    );
    // M3E 分段列表：外框是 surface 底的描边卡，每句台词是一格分层填充色
    // 分段（组首尾大圆角、内侧小圆角、悬停 / 选中形变，选中 secondaryContainer）。
    // 外框若仍是填充卡，分段与外框同色，段与段之间的缝就看不见了。Apple 维持
    // 原来的分组卡（inset grouped 由各行自己的卡片承担）。
    return FushiCard(
      padding: EdgeInsets.zero,
      // M3E 描边卡：分段在框内各自成卡，填充外框会吃掉段间缝。Apple 的 FushiCard
      // 是玻璃分组卡，不看 variant。
      variant: FushiCardVariant.outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // 列表头（2026-11 改版）：一条工具条——左侧标题 + 计数签 + 未读，右侧
          // 「跟随实时」「自动查词」开关 chip 与「特殊码」菜单 chip（宽时都带字；
          // 窄时两个开关收成纯图标，见下方 compact）。
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 4),
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints box) {
                final Widget title = Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        t.game_live_lines,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.titleLargeEmphasized,
                      ),
                    ),
                    const SizedBox(width: 8),
                    _LineCountBadge(count: lines.length),
                    const SizedBox(width: 8),
                    // 未读计数：M3E 超小号 tonal 按钮（secondaryContainer 全胶囊、
                    // 按压形变；Apple = 玻璃胶囊）。点击 = 跳到最新一行并清零未读。
                    // 出现 / 消失走 effects 弹簧的缩放淡入，不再瞬间闪现。
                    AnimatedSwitcher(
                      duration: context.fushiMotion.effectsDefault.duration,
                      switchInCurve: context.fushiMotion.effectsDefault.curve,
                      switchOutCurve: context.fushiMotion.effectsFast.curve,
                      transitionBuilder:
                          (Widget child, Animation<double> animation) =>
                              ScaleTransition(
                                scale: animation,
                                child: FadeTransition(
                                  opacity: animation,
                                  child: child,
                                ),
                              ),
                      child: _unreadLines > 0
                          ? FushiFilledButton.tonal(
                              key: const ValueKey<String>('game-unread-lines'),
                              size: FushiButtonSize.xs,
                              onPressed: _jumpToLatestAndClearUnread,
                              // 不另给字阶：主题字阶自带 onSurface 色，会盖掉
                              // 按钮的 onSecondaryContainer 前景。
                              child: Text(
                                '${t.game_unread_lines} $_unreadLines',
                              ),
                            )
                          : const SizedBox.shrink(
                              key: ValueKey<String>('game-unread-none'),
                            ),
                    ),
                  ],
                );
                // 宽时三个 chip 都带字（约 420），标题 + 计数签 + 未读胶囊还要约 250；
                // 窄于此两个开关 chip 收成纯图标（字进 tooltip，TODO-640 同款），
                // 列表头仍是一行、高度不变，不把标题一侧挤溢出。阈值与第二行同为 760。
                final bool compact = box.maxWidth < 760;
                final List<Widget> actions = <Widget>[
                  FushiSelectableChip(
                    key: const ValueKey<String>('game-follow-live'),
                    label: t.game_follow_live,
                    iconOnly: compact,
                    leadingIcon: Icons.vertical_align_bottom_rounded,
                    selected: _followLive,
                    focusId: const FushiFocusId('game-follow-live'),
                    onSelected: _setFollowLive,
                  ),
                  FushiSelectableChip(
                    key: const ValueKey<String>('game-auto-lookup'),
                    label: t.game_auto_lookup_new_lines,
                    tooltip: t.game_auto_lookup_new_lines_tooltip,
                    iconOnly: compact,
                    leadingIcon: FushiIcons.manageSearch,
                    selected: _autoLookupNewLines,
                    focusId: const FushiFocusId('game-auto-lookup'),
                    onSelected: _setAutoLookupNewLines,
                  ),
                  _buildHookCodeMenuButton(),
                ];
                // 标题占满剩余宽度：Flexible 与 Spacer 并列会平分空余，把右侧开关
                // 推到列表头中间。
                return Row(
                  children: <Widget>[
                    Expanded(child: title),
                    const SizedBox(width: 8),
                    for (int i = 0; i < actions.length; i++) ...<Widget>[
                      if (i > 0) const SizedBox(width: 6),
                      actions[i],
                    ],
                  ],
                );
              },
            ),
          ),
          // 第二行：线程选择 + 文本处理 + 筛选分段（单选，设计系统分段组件）。
          // 宽时一行，窄时两行。
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 12, 12),
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints box) {
                if (box.maxWidth >= 760) {
                  return Row(
                    children: <Widget>[
                      SizedBox(width: 360, child: threadRow),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: filterChips,
                        ),
                      ),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    threadRow,
                    const SizedBox(height: 8),
                    filterChips,
                  ],
                );
              },
            ),
          ),
          const FushiDividerControl(height: 1),
          if (_wordCache.failure case final Object failure)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
              child: FushiInlineNotice(
                key: const ValueKey<String>('texthooker-tokenize-failed'),
                severity: FushiNoticeSeverity.error,
                message: t.texthooker_tokenize_failed(error: '$failure'),
                actions: <Widget>[
                  FushiTextButton(
                    key: const ValueKey<String>('texthooker-tokenize-retry'),
                    onPressed: _wordCache.retry,
                    child: Text(t.retry),
                  ),
                ],
              ),
            ),
          Expanded(
            child: lines.isEmpty
                ? _buildLinesEmptyState(context, readiness, textThreads)
                : FushiEntranceScope(
                    // 换线程 / 换筛选时重开进场窗口；实时追加的新行在窗口外，
                    // 瞬间出现（不拖影）。
                    replayKey: (selectedTextThreadKey, _lineFilter),
                    child: FushiLatestList(
                      controller: _scroll,
                      follow: _followLive,
                      staggered: true,
                      padding: const EdgeInsets.all(8),
                      itemCount: visibleLines.length,
                      idAt: (int i) => visibleLines[i].id,
                      itemBuilder: (BuildContext context, int i) {
                        final _LineRowModel row = _lineRowModel(
                          visibleLines[i],
                        );
                        final TexthookerLineEntry line = row.line;
                        return _TexthookerLine(
                          line: line,
                          index: i,
                          count: visibleLines.length,
                          displayText: row.displayText,
                          sourceOffset: row.sourceOffset,
                          presentation: row.presentation,
                          words: row.words,
                          selected: row.selected,
                          previewingAudio: row.previewingAudio,
                          canPickTrack: row.canPickTrack,
                          canRecapture: row.canRecapture,
                          recapturing: row.recapturing,
                          onSelectLine: _selectLine,
                          onCharTap: _onCharTap,
                          autoLookupCharIndex: row.autoLookupCharIndex,
                          autoLookupAnchorKey: _autoLookupAnchorKey,
                          onToggleFavorite: _toggleLineFavorite,
                          onPreviewAudio: (TexthookerLineEntry l) =>
                              unawaited(_toggleLinePreview(l)),
                          onPickTrack: (TexthookerLineEntry l) =>
                              unawaited(_pickLineTrack(l)),
                          onRecapture: (TexthookerLineEntry l) =>
                              unawaited(_toggleLineRecapture(l)),
                          onCopy: (TexthookerLineEntry _) =>
                              _appModel.copyToClipboard(row.displayText),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// 台词线程选择器（M3E 列表头与 Cupertino 列表头共用；下拉本身已按设计系统分派，
  /// Apple 下是 pop-up 按钮）。
  Widget _buildThreadSelector(
    List<TexthookerTextThread> textThreads,
    String? selectedTextThreadKey,
  ) {
    // 重名线程（同 hookName + 地址、不同调用上下文）补 `#N` 序号，供下拉区分。
    final Map<String, String> threadDisplayLabels = assignThreadDisplayLabels(
      textThreads,
    );
    // 共享手柄可进下拉（巡检 G3：全仓唯一裸 DropdownButton）。受控组件：
    // selected 每帧由真实会话状态推导——选中线程可能被行 buffer 上限
    // 淘汰/清空后不再在 items 里，不在则回退「全部」空串哨兵（BUG-952
    // 语义保持）。
    return GamepadMenuDropdown<String>(
      key: const ValueKey<String>('game-text-thread-selector'),
      focusId: const FushiFocusId('game-text-thread-selector'),
      label: t.game_text_thread,
      hintText: t.game_text_thread_hint,
      enabled: textThreads.isNotEmpty,
      selected:
          textThreads.any(
            (TexthookerTextThread thread) =>
                thread.key == selectedTextThreadKey,
          )
          ? selectedTextThreadKey
          : '',
      entries: <GamepadDropdownEntry<String>>[
        // v12：空值不再是「全部线程」——不选就一行都不发布。标签必须如实
        // 说明，否则用户会以为不选也在抓，然后奇怪为什么没有台词。
        (value: '', label: t.game_text_thread_unset),
        for (final TexthookerTextThread thread in textThreads)
          (
            value: thread.key,
            // 同一 hook 面在不同调用上下文会报成多条同 label 线程；
            // assignThreadDisplayLabels 给重名线程补 `#N` 序号，避免下拉
            // 里出现一整列一模一样的 `TextRender · 0x… · 0`。
            // 行数用 observedLineCount（native 观测总行数）而不是已发布
            // 行数：v12 起未被选中的线程一行都不发布，用已发布行数会让
            // 每条候选都显示 `· 0`，用户还是没法判断该选哪条。
            label:
                '${threadDisplayLabels[thread.key] ?? thread.label}'
                ' · ${thread.observedLineCount}',
          ),
      ],
      // 每条线程第二行：有音频行数 + 最近台词预览——没有预览用户
      // 只能对着「引擎 · 地址 · 行数」盲选（用户实拍反馈）。
      entrySubtitle: (String key) {
        if (key.isEmpty) return null; // 「全部」行不带预览
        for (final TexthookerTextThread thread in textThreads) {
          if (thread.key == key) {
            return texthookerThreadSubtitle(
              audioLineCount: thread.audioLineCount,
              // 预览优先取已发布台词，回落 native 预览行——未被选中的
              // 线程只有后者，而那正是用户挑线程时唯一能看的东西。
              latestText: thread.displayPreviewText,
              audioLabel: t.game_text_thread_audio_count(
                count: thread.audioLineCount,
              ),
              // BUG-2112：预览折叠后伪影线程看着像干净整句，必须明示。
              artifactLabel: thread.isArtifactDominated
                  ? t.game_text_thread_artifact_hint
                  : null,
            );
          }
        }
        return null;
      },
      onChanged: (String value) => _pickTextThread(value, textThreads),
    );
  }

  /// 台词列表为空时的下一步：未开始捕获 → 启动 / 附着游戏；已在捕获但没选线程 →
  /// 打开捕获设置选线程；已就绪只是还没来台词 → 只给说明。
  Widget _buildLinesEmptyState(
    BuildContext context,
    GalWorkbenchReadiness readiness,
    List<TexthookerTextThread> textThreads,
  ) {
    if (readiness == GalWorkbenchReadiness.waitingForThread) {
      return GalWorkbenchEmptyState(
        key: const ValueKey<String>('game-lines-empty-waiting-thread'),
        icon: Icons.forum_outlined,
        tone: FushiCardTone.tertiary,
        title: t.game_session_waiting_thread,
        body: t.game_capture_setup_hint,
        actions: <Widget>[
          FushiPressScale(
            child: FushiFilledButton.icon(
              key: const ValueKey<String>('game-empty-choose-thread'),
              onPressed: textThreads.isEmpty
                  ? null
                  : () => unawaited(_openCaptureSetupManually()),
              icon: const FushiIcon(Icons.checklist_rtl_outlined, size: 18),
              label: Text(t.game_workbench_thread_choose),
            ),
          ),
        ],
      );
    }
    // 2026-11 改版：空态只给一句指引，不再重复「启动并捕获 / 附着并捕获」——
    // 两个起点已经是会话状态块里的大动作卡，同屏出现两套同样的按钮只会让人困惑。
    return GalWorkbenchEmptyState(
      key: const ValueKey<String>('game-lines-empty'),
      icon: Icons.subtitles_outlined,
      title: t.game_capture_empty_title,
      body: _hookCapture
          ? t.game_capture_empty_body
          : t.texthooker_empty_external_body,
    );
  }

  /// 特殊码（Hook Code）四个低频动作收成一个带文字菜单项的入口：粘贴 / 保存当前
  /// 线程 / 导入 / 导出。入口本身是带字动作 chip（2026-11 改版前只有 `{}` 图标）。
  Widget _buildHookCodeMenuButton() {
    return Builder(
      builder: (BuildContext buttonContext) => FushiTooltip(
        message: t.game_workbench_hook_code,
        child: FushiMenuPressHold(
          onOpen: () => unawaited(_showHookCodeMenu(buttonContext)),
          child: FushiActionChip(
            key: const ValueKey<String>('game-hook-code-menu'),
            label: t.game_workbench_hook_code,
            icon: Icons.data_object,
            focusId: const FushiFocusId('game-hook-code-menu'),
            onPressed: () => unawaited(_showHookCodeMenu(buttonContext)),
          ),
        ),
      ),
    );
  }

  Future<void> _showHookCodeMenu(BuildContext buttonContext) async {
    PopupMenuItem<_HookCodeAction> item(
      _HookCodeAction action,
      IconData icon,
      String label,
    ) => PopupMenuItem<_HookCodeAction>(
      key: ValueKey<String>('game-hook-code-${action.name}'),
      value: action,
      child: Row(
        children: <Widget>[
          FushiIcon(icon, size: 20),
          const SizedBox(width: 12),
          Flexible(child: Text(label)),
        ],
      ),
    );
    final _HookCodeAction? action = await showFushiMenu<_HookCodeAction>(
      context: buttonContext,
      positionBuilder: fushiMenuAnchorPosition(buttonContext),
      items: <PopupMenuEntry<_HookCodeAction>>[
        // 粘贴一串现成的特殊码（BUG-1909）。此前唯一能把自定义 H-code 送进
        // native 的用户路径是「导入一个七列 TSV 文件」，而首列还必须是游戏 exe
        // 的 SHA-256——用户拿到的只是一串字符。
        item(
          _HookCodeAction.paste,
          Icons.content_paste_go_outlined,
          t.game_hook_code_paste_title,
        ),
        item(_HookCodeAction.save, Icons.bookmark_add_outlined, t.dialog_save),
        item(
          _HookCodeAction.import,
          Icons.file_download_outlined,
          t.dialog_import,
        ),
        item(
          _HookCodeAction.export,
          Icons.file_upload_outlined,
          t.dialog_export,
        ),
      ],
    );
    if (!mounted || action == null) return;
    await _runHookCodeAction(action);
  }

  /// 特殊码四个动作的唯一出口（M3E 弹出菜单与 Apple 下拉菜单共用）。
  Future<void> _runHookCodeAction(_HookCodeAction action) async {
    switch (action) {
      case _HookCodeAction.paste:
        await _pasteLunaHookCode();
      case _HookCodeAction.save:
        await _saveSelectedLunaHookCode();
      case _HookCodeAction.import:
        await _importLunaHookProfiles();
      case _HookCodeAction.export:
        await _exportLunaHookProfiles();
    }
  }

  /// 线程选择器右侧的「文本处理」入口。
  ///
  /// 禁用条件与语义绑死：管线作用的是**所选线程**发布出来的文本，没选线程时既没有样例
  /// 可预览、存下来也不知道存给谁，所以按钮置灰而不是打开一个空编辑器。
  /// 管线非空时套一层角标显示生效步数——用户得能在不打开页面的情况下知道「这条线程
  /// 的文本正在被改写」。
  Widget _buildTextProcessEntry(
    BuildContext context,
    List<TexthookerTextThread> textThreads,
    String? selectedTextThreadKey,
  ) {
    final bool hasThread =
        selectedTextThreadKey != null &&
        textThreads.any(
          (TexthookerTextThread thread) => thread.key == selectedTextThreadKey,
        );
    final int activeSteps = _session.textProcessPipeline.steps
        .where((GalTextProcessStep step) => step.enabled)
        .length;
    final String stepCountLabel = t.game_text_process_step_count(
      count: activeSteps,
    );
    final Widget button = FushiIconButtonControl(
      key: const ValueKey<String>('game-text-process-entry'),
      tooltip: activeSteps > 0
          ? '${t.game_text_process_title} · $stepCountLabel'
          : t.game_text_process_title,
      icon: const FushiIcon(Icons.filter_alt_outlined, size: 20),
      onPressed: hasThread
          ? () => unawaited(_openTextProcessEditor(selectedTextThreadKey))
          : null,
    );
    if (activeSteps == 0) return button;
    return FushiBadgeControl(label: Text('$activeSteps'), child: button);
  }

  Future<void> _openTextProcessEditor(String selectedTextThreadKey) async {
    await Navigator.of(context).push<void>(
      adaptivePageRoute<void>(
        context: context,
        builder: (BuildContext context) => GalTextProcessEditorPage(
          initialPipeline: _session.textProcessPipeline,
          // 每次点「使用最近抓到的一行」都现取，而不是开页时快照一次：编辑期间游戏还在跑。
          latestSample: () => _selectedThreadSample(
            _session.textThreads,
            selectedTextThreadKey,
            processInput: _session.selectedLineProcessInput,
          ),
          resolveAiProvider: _resolveTextProcessAiProvider,
          aiEnabled: isAiModuleEnabled(_appModel.moduleVisibility),
          savedPromptStoreOf: () => _appModel.prefsRepo,
          onSave: (GalTextProcessPipeline pipeline) =>
              unawaited(_session.setTextProcessPipeline(pipeline)),
        ),
      ),
    );
    // 回来刷一次：入口角标读的是会话里的新管线。
    if (mounted) setState(() {});
  }

  /// 解析「galgame 文本处理」当前可用的 AI 提供商。
  ///
  AiProviderConfig? _resolveTextProcessAiProvider() {
    final PreferencesRepository prefs = _appModel.prefsRepo;
    return prefs.resolveAiFeatureProvider(AiFeature.galgameTextProcess);
  }

  /// 线程选择（下拉 / Apple pop-up 共用）：空串 = 不选；换线程清掉选中行与未读。
  void _pickTextThread(String value, List<TexthookerTextThread> textThreads) {
    TexthookerTextThread? selectedThread;
    if (value.isNotEmpty) {
      for (final TexthookerTextThread thread in textThreads) {
        if (thread.key == value) {
          selectedThread = thread;
          break;
        }
      }
    }
    setState(() {
      _activeLineId = null;
      _activeSentence = null;
      _unreadLines = 0;
    });
    unawaited(
      _session.selectTextThread(
        selectedThread?.nativeThreadId,
        threadKey: selectedThread?.key,
        // 用户亲自选的线程记进本游戏记忆，下次开同一个游戏自动选回。
        remember: true,
      ),
    );
  }

  /// 「跟随实时」开关（M3E chip / Apple 工具栏 toggle 共用）：打开即清零未读并跳到最新。
  void _setFollowLive(bool value) {
    setState(() {
      _followLive = value;
      if (value) _unreadLines = 0;
    });
    if (value) _scroll.showLatest(context);
  }

  void _setLineFilter(TexthookerLineFilter filter) {
    if (_lineFilter == filter) return;
    setState(() => _lineFilter = filter);
  }

  /// 四个筛选维度（值 / 名称 / 计数 / M3E 图标）。[lines] 是线程过滤后的完整集合。
  List<(TexthookerLineFilter, String, int, IconData)> _lineFilterSpecs(
    List<TexthookerLineEntry> lines,
  ) {
    int count(bool Function(TexthookerLineEntry) test) =>
        lines.where(test).length;
    return <(TexthookerLineFilter, String, int, IconData)>[
      (
        TexthookerLineFilter.all,
        t.game_filter_all,
        lines.length,
        Icons.list_alt_outlined,
      ),
      (
        TexthookerLineFilter.withAudio,
        t.game_filter_with_audio,
        count((TexthookerLineEntry e) => e.hasAudio),
        Icons.graphic_eq_outlined,
      ),
      (
        TexthookerLineFilter.mined,
        t.game_filter_mined,
        count((TexthookerLineEntry e) => e.mined),
        FushiIcons.ankiCard,
      ),
      (
        TexthookerLineFilter.favorited,
        t.game_filter_favorited,
        count((TexthookerLineEntry e) => e.favorited),
        Icons.star_outline,
      ),
    ];
  }

  /// 一行台词的展示数据（M3E 分段卡与 Apple 列表行共用同一份判据）。
  _LineRowModel _lineRowModel(TexthookerLineEntry line) {
    final ({String text, int sourceOffset}) visible = _visibleHookLineText(
      line,
    );
    final TexthookerLinePresentation presentation = texthookerLinePresentation(
      visible.text,
    );
    return _LineRowModel(
      line: line,
      displayText: visible.text,
      sourceOffset: visible.sourceOffset,
      presentation: presentation,
      // 分词结果按行 id + 文本缓存（没分好时是未分词的一整段）。异常长/批量文本
      // 不进入分词与逐字 widget 路径（BUG-1597）。
      words: presentation == TexthookerLinePresentation.interactive
          ? _wordCache.wordsFor(line.id, visible.text)
          : const <String>[],
      selected: line.id == _activeLineId,
      previewingAudio: line.id == _previewingLineId,
      // 逐行改音轨要求：会话内有 engine helper、有可选音轨快照，且这行属于当前
      // 会话（历史会话的时间戳早已失效）。
      canPickTrack:
          _session.hasEngineSource &&
          _session.state.audioTracks.isNotEmpty &&
          _session.isLineInCurrentSession(line),
      canRecapture:
          _hookCapture &&
          _session.state.isActive &&
          _session.isLineInCurrentSession(line),
      recapturing: _session.recapturingLineId == line.id,
      autoLookupCharIndex: _autoLookupTarget?.lineId == line.id
          ? _autoLookupTarget!.charIndex
          : null,
    );
  }

  /// 实时台词筛选 chips（全部 / 有音频 / 已制卡 / 已收藏），各带对应计数（如「已制卡 3」）。
  /// [lines] 是线程过滤后的完整集合——计数从它算，与线程下拉正交叠加；一个枚举 predicate
  /// 驱动，无「有音频/已制卡/已收藏」各写一条 if 的特殊情况。
  Widget _buildFilterChips(
    BuildContext context,
    List<TexthookerLineEntry> lines,
  ) {
    final List<(TexthookerLineFilter, String, int, IconData)> specs =
        _lineFilterSpecs(lines);
    // 单选筛选：设计系统分段（MD3 胶囊分段 / Apple 分段控件），与工作台其它
    // 工具条同一语言；计数跟在名称后面。
    return adaptiveSegmentedButton<TexthookerLineFilter>(
      context: context,
      segments: <ButtonSegment<TexthookerLineFilter>>[
        for (final (
              TexthookerLineFilter filter,
              String label,
              int count,
              IconData icon,
            )
            in specs)
          ButtonSegment<TexthookerLineFilter>(
            value: filter,
            icon: FushiIcon(icon, size: 16),
            label: Text('$label $count'),
          ),
      ],
      selected: <TexthookerLineFilter>{_lineFilter},
      onSelectionChanged: (Set<TexthookerLineFilter> picked) {
        if (picked.isEmpty) return;
        _setLineFilter(picked.first);
      },
    );
  }

  List<Widget> _buildPopups(BuildContext context, Size screen) {
    return <Widget>[
      // TODO-1052：查词浮层显示（或搜索中）时叠一层全屏 dismiss barrier——点真空白关一层
      // （逐层关，与其它表面同语义），桌面开滑动关闭时水平拖过阈亦关一层。texthooker 原
      // 先无 barrier（点外面关不掉浮层）；本层是附加的关闭手势，不改逐词查词点击本身。
      // BUG-1327：对话框期间连 barrier 一起撤——浮层子树挂在根 Overlay，排在
      // showAppDialog 推的路由之上，全屏 barrier 会把落在对话框上的点击吃掉并判成
      // 「点弹窗外面」关栈。判据收口在 [shouldShowLookupDismissBarrier]。
      if (shouldShowLookupDismissBarrier(
        hasVisiblePopup: _popup.hasVisiblePopup,
        isSearching: _popup.isSearchingUi,
        hiddenByDialog: lookupPopupHiddenByDialog,
      ))
        Positioned.fill(
          // BUG-1757：barrier 收口成唯一原语 [LookupDismissBarrier]，横拖走它
          // 内部不入竞技场的 Listener 旁路 + 可单测的判轴。
          child: LookupDismissBarrier(
            onTapDismiss: (_) =>
                popNestedPopupAt(_topVisiblePopupIndex, _popup),
            onSwipeDismiss: _dismissTopNestedPopup,
            swipeEnabled: ReaderFushiSource.instance.enableSwipeToClose,
            // BUG-2770：触摸半边未设置时所有平台默认开。
            touchSwipeEnabled:
                ReaderFushiSource.instance.enableTouchSwipeToClose,
            sensitivity: ReaderFushiSource.instance.dismissSwipeSensitivity,
            shortcutSurface: dictionaryPopupInputSurface,
            // 弹窗可见时 barrier 吃掉全部指针，页面根收不到——「浮窗矩形之外」
            // 按鼠标非主键这半边只能在这里接（见钩子文档）。
            onNonPrimaryButtonDown: onDismissBarrierNonPrimaryButton,
          ),
        ),
      // 搜索期加载占位卡（搜索→就绪才显示，与首页查词同观感）。
      if (_popup.isSearchingUi && _popup.pendingRect != null)
        buildPopupLoadingPlaceholder(
          rect: _popup.pendingRect!,
          screen: screen,
          controller: _popup,
        ),
      for (int i = 0; i < _popup.entries.length; i++)
        buildNestedPopupLayer(
          index: i,
          screen: screen,
          controller: _popup,
          onPush:
              (
                String text,
                Rect rect,
                List<FushiRubySpan> rubySpans,
                String contextSentence,
              ) => pushNestedPopup(
                query: text,
                selectionRect: rect,
                controller: _popup,
                rubySpans: rubySpans,
                contextSentence: contextSentence,
              ),
          onPop: (int index) => popNestedPopupAt(index, _popup),
        ),
      ...buildParkedRealmLayers(screen: screen, controller: _popup),
    ];
  }

  /// 查词浮层放到根 Overlay（[SharedLookupPopupHost] 持有 entry，并把整棵浮层子树
  /// 中和到净缩放 1）。
  ///
  /// 这样平台 WebView 不会在缩放画布内低分辨率栅格化，且点词得到的
  /// `localToGlobal` 屏幕矩形与浮层处在同一坐标系。
  void _syncPopupOverlay() {
    if (!mounted) return;
    _popupHost.sync(context);
  }
}

/// 会话工具的一项（图标 + tooltip + 回调）。同一份描述既能画成独立模式 AppBar
/// 里的图标钮（[button]），也能交给嵌入模式会话卡的自适应动作条（[action]），
/// 两处的 key / 焦点 id / 选中态不会各写一份走样。
@immutable
class _SessionTool {
  const _SessionTool({
    required this.icon,
    required this.label,
    required this.onTap,
    this.value,
    this.id,
    FushiFocusId? focusId,
    this.selected,
    this.danger = false,
    this.start = false,
  }) : _focusId = focusId;

  /// 起点动作（启动 / 附着 / OCR）：Cupertino 捕获中收进「＋」下拉，不进工具列表。
  final bool start;

  final IconData icon;

  /// 工具名：侧栏行 / 窄屏 chip 上直接写出来（2026-11 改版前五个工具只有图标，
  /// 用户看不懂各是什么）。
  final String label;

  /// 当前值（音频降级档位等）；null = 纯动作。
  final String? value;
  final VoidCallback onTap;

  /// 稳定 id：同时作 key 与焦点 id（键盘 / 手柄 / 测试按它定位）。
  final String? id;
  final FushiFocusId? _focusId;

  /// null = 不是开关；true / false = 开关的当前态。
  final bool? selected;

  /// 破坏性操作（清空台词）：单独一组、红字，不与常用工具混排。
  final bool danger;

  /// 完整说明：名称 + 当前值（悬停 / 长按 / 读屏都拿这一句）。
  String get tooltip => value == null ? label : '$label · $value';

  FushiFocusId? get focusId =>
      _focusId ?? (id == null ? null : FushiFocusId(id!));

  Key? get _key => id == null ? null : ValueKey<String>(id!);

  /// 换一个点击出口的同一个工具（Cupertino 健康状态改为就地弹 popover 时用）。
  _SessionTool copyWith({required VoidCallback onTap}) => _SessionTool(
    icon: icon,
    label: label,
    onTap: onTap,
    value: value,
    id: id,
    focusId: _focusId,
    selected: selected,
    danger: danger,
    start: start,
  );

  /// 独立模式 AppBar：纯图标 + tooltip。
  Widget button() => FushiIconButton(
    key: _key,
    icon: icon,
    tooltip: tooltip,
    selected: selected,
    focusId: focusId,
    onTap: onTap,
  );

  /// 宽屏侧栏「会话工具」分段列表里的一行：图标 + 名称 + 当前值；开关行尾是
  /// 开关，其余是去往箭头。整行可点、带焦点目标。
  Widget tile({required int index, required int count}) => Builder(
    builder: (BuildContext context) {
      final Color? dangerColor = !danger
          ? null
          : FushiRoleColors.of(context).destructive;
      return FushiTooltip(
        key: _key,
        message: tooltip,
        child: FushiGroupedListItem(
          index: index,
          count: count,
          onTap: onTap,
          focusId: focusId ?? FushiFocusId('game-toolbar-${icon.codePoint}'),
          child: FushiListItem(
            density: FushiListDensity.compact,
            leading: FushiIcon(icon, size: 20, color: dangerColor),
            title: Text(
              label,
              style: dangerColor == null ? null : TextStyle(color: dangerColor),
            ),
            subtitle: value == null
                ? null
                : Text(value!, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: selected == null
                ? FushiIcon(
                    Icons.chevron_right,
                    size: 18,
                    color: Theme.of(context).colorScheme.outline,
                  )
                : FushiSwitch(value: selected!, onChanged: (_) => onTap()),
          ),
        ),
      );
    },
  );

  /// 窄屏工具条里的带字 chip：开关是可选中 chip，破坏性操作是红字文字按钮，
  /// 其余是动作 chip（文字带上当前值）。
  Widget chip() {
    if (danger) {
      return FushiTooltip(
        key: _key,
        message: tooltip,
        child: FushiTextButton.icon(
          onPressed: onTap,
          destructive: true,
          icon: FushiIcon(icon, size: 18),
          label: Text(label),
        ),
      );
    }
    if (selected != null) {
      return KeyedSubtree(
        key: _key,
        child: FushiSelectableChip(
          label: label,
          leadingIcon: icon,
          selected: selected!,
          tooltip: tooltip,
          focusId: focusId,
          onSelected: (_) => onTap(),
        ),
      );
    }
    return FushiTooltip(
      key: _key,
      message: tooltip,
      child: FushiActionChip(
        label: tooltip,
        icon: icon,
        focusId: focusId,
        onPressed: onTap,
      ),
    );
  }
}

/// 会话状态块的两种摆法：宽屏侧栏里竖排（[side]），窄屏 / 中宽在台词列表上方
/// 横排（[banner]）。
/// 横排工作台里台词面板的保底高度：列表头两行 + 至少两三句台词。会话区超出时在
/// 自己的滚动区里滚，不挤占它。
const double _kLiveLinesMinHeight = 360;

enum _SessionCardLayout { side, banner }

/// 捕获工作台的会话状态区（2026-11 拼贴改版，取代 2026-10 的「会话状态条」）。
///
/// 一块按会话阶段换色的 tonal 色块（M3E 形状图标 / 当前游戏封面 + 阶段眉标 + 大
/// 标题）：
/// - 未开始：醒目的「开始」块——两张大动作卡（启动并捕获 = 主、附着并捕获 = 次），
///   各带一句说明；
/// - 捕获中：当前游戏（封面 / 名称 / 进程）+ 四格实时信号（文本 / 语音 / 画面 /
///   Anki），右上「停止监听」；
/// - 等待选线程 / 降级 tertiary 色、出错 error 色，处置说明与 native 证据在块内。
///
/// 色块之下是游戏内查词能力小卡与会话工具：[_SessionCardLayout.side] 时是侧栏里
/// 的两个分区（工具是分段列表，带名称与当前值），[_SessionCardLayout.banner] 时
/// 工具收成一条带字 chip 工具条。危险操作（清空台词）单独放在最后，与常用工具隔开。
class _SessionOverviewCard extends StatelessWidget {
  const _SessionOverviewCard({
    required this.state,
    required this.readiness,
    required this.layout,
    this.game,
    this.ankiConfigured = false,
    this.onLaunch,
    this.onAttach,
    this.onOcr,
    this.onStop,
    this.tools = const <List<_SessionTool>>[],
    this.notices = const <Widget>[],
    this.footer = const <Widget>[],
    this.compact = false,
  });

  final GalHookSessionState state;
  final GalWorkbenchReadiness readiness;
  final _SessionCardLayout layout;

  /// 会话 exe 在游戏库里对应的条目（封面 / 名称）；库里没有时 null。
  final GalgameEntry? game;

  /// Anki 输出是否已配置（牌组 + 笔记类型均已选，BUG-1007），实时信号用。
  final bool ankiConfigured;

  /// 未开始时的两个起点；null = 不显示（会话进行中 / 非 Hook 平台）。
  final VoidCallback? onLaunch;
  final VoidCallback? onAttach;

  /// 「OCR 识别台词」起点（Hook 进不去的游戏）。
  final VoidCallback? onOcr;

  /// 会话进行中的「停止监听」；null = 不显示。
  final VoidCallback? onStop;

  /// 会话工具，按语义分组（捕获 / 会话设置 / 清空），见
  /// [_TexthookerPageState._buildToolbarActions]。
  final List<List<_SessionTool>> tools;

  /// 色块下方的提示（knife 台词服务没开等）。
  final List<Widget> notices;

  /// 游戏内查词能力小卡。
  final List<Widget> footer;
  final bool compact;

  bool get _side => layout == _SessionCardLayout.side;

  /// 会话对应的游戏：可执行文件名 + PID（都没有时 null）。
  static String? _gameIdentity(GalHookSessionState state) {
    final String? exe = state.launchExe;
    final String? name = exe == null || exe.trim().isEmpty
        ? null
        : exe.split(RegExp(r'[\\/]')).last;
    final int? pid = state.gamePid;
    if (name == null && pid == null) return null;
    return <String>[
      if (name != null) name,
      if (pid != null) 'PID $pid',
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final bool hasStart = onLaunch != null || onAttach != null;
    final _SessionSummary summary = _SessionSummary.of(
      state: state,
      readiness: readiness,
      game: game,
      compact: compact,
      hasStart: hasStart,
      ankiConfigured: ankiConfigured,
    );
    final bool waitingForThread = summary.waitingForThread;
    final bool error = summary.error;
    final bool started = summary.started;
    // M3E 状态色块：按会话阶段换 tonal 底——出错 error、降级 / 等待选线程
    // tertiary、监听中 secondary、未开始 primary（醒目的「开始」块）。块内文字统一
    // 取该色块的 on 色（主题字阶自带 onSurface，必须显式覆盖）。
    final FushiCardTone heroTone = error
        ? FushiCardTone.error
        : state.isDegraded || waitingForThread
        ? FushiCardTone.tertiary
        : state.isActive
        ? FushiCardTone.secondary
        : FushiCardTone.primary;
    final Color? heroForeground = fushiCardToneColors(
      context,
      heroTone,
    )?.onContainer;
    final Color foreground =
        heroForeground ?? (FushiRoleColors.of(context).label);
    final FushiTypography type = context.fushiType;
    final TextStyle hintStyle = type.bodySmall.copyWith(
      color: foreground.withValues(alpha: 0.8),
    );
    // 补充说明行（可执行处置 / 一手证据），按严重度从上往下排；文案与取舍在
    // [_SessionSummary.hints]（两套设计系统同一份）。
    final List<Widget> hints = <Widget>[
      for (final _SessionHint hint in summary.hints)
        Text(
          hint.text,
          maxLines: hint.maxLines,
          overflow: TextOverflow.ellipsis,
          style: hint.emphasized
              ? type.bodySmallEmphasized.copyWith(color: foreground)
              : hintStyle,
        ),
    ];
    // 会话阶段签：语义色调（成功 / 警告 / 错误 / 中性）。空闲时不出——眉标
    // 「尚未开始捕获」已经说了同一件事。
    final Widget statusPill = _StatusPill(
      label: summary.statusLabel,
      tone: summary.statusTone,
    );
    final List<Widget> chips = <Widget>[
      if (state.phase != GalHookSessionPhase.idle) statusPill,
      if (state.japaneseLocaleApplied)
        GalWorkbenchStatusChip(
          icon: Icons.translate,
          label: t.game_session_japanese_locale,
          tone: FushiTagTone.accent,
          tooltip: t.game_session_japanese_locale_hint,
        )
      else if (summary.localeSkippedHint != null)
        GalWorkbenchStatusChip(
          icon: Icons.translate,
          label: t.game_session_japanese_locale_skipped,
          tone: FushiTagTone.neutral,
          tooltip: summary.localeSkippedHint,
        ),
      if (state.isOcrMode)
        GalWorkbenchStatusChip(
          icon: FushiIcons.ocr,
          label: t.game_ocr_mode_chip,
          tone: FushiTagTone.accent,
          tooltip: t.game_workbench_ocr_hint,
        ),
    ];
    final double leadingSize = _side ? 56 : (compact ? 48 : 56);
    final GalgameEntry? coverGame = started ? game : null;
    final Widget leading = coverGame != null
        ? _SessionCoverThumb(game: coverGame, height: leadingSize + 12)
        : _SessionHeroBadge(
            icon: summary.icon,
            tone: heroTone,
            active: state.isActive && !waitingForThread,
            size: leadingSize,
          );
    final Widget? stop = onStop == null
        ? null
        : FushiPressScale(
            child: FushiFilledButton.tonalIcon(
              key: const ValueKey<String>('game-action-stop'),
              onPressed: onStop,
              icon: const FushiIcon(Icons.stop_circle_outlined, size: 18),
              label: Text(t.game_stop_listening),
            ),
          );
    final Widget info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            if (state.isActive && !waitingForThread) ...<Widget>[
              FushiIcon(Icons.circle, size: 8, color: foreground),
              const SizedBox(width: 6),
            ],
            Flexible(
              child: Text(
                summary.eyebrow,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.labelLargeEmphasized.copyWith(
                  color: foreground.withValues(alpha: 0.8),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        // 标题换场：阶段变化时旧标题淡出、新标题淡入（effects 弹簧）。
        AnimatedSwitcher(
          duration: context.fushiMotion.effectsDefault.duration,
          switchInCurve: context.fushiMotion.effectsDefault.curve,
          switchOutCurve: context.fushiMotion.effectsFast.curve,
          layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
            alignment: AlignmentDirectional.centerStart,
            children: <Widget>[...previous, if (current != null) current],
          ),
          child: Text(
            summary.title,
            key: ValueKey<String>(summary.title),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: (compact ? type.titleLargeEmphasized : type.headlineSmall)
                .copyWith(color: foreground, fontWeight: FontWeight.w700),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          summary.subtitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: type.bodyMedium.copyWith(
            color: foreground.withValues(alpha: 0.85),
          ),
        ),
      ],
    );
    // 实时信号：会话开始后才有意义（未开始时四格全灰只是噪音）。
    final List<Widget> signals = <Widget>[
      for (final _SessionSignal signal in summary.signals)
        GalWorkbenchSignal(
          key: signal.key,
          label: signal.label,
          value: signal.value,
          ready: signal.ready,
          foreground: foreground,
          tooltip: signal.tooltip,
        ),
    ];
    final List<Widget> startTiles = <Widget>[
      if (onLaunch != null)
        GalWorkbenchStartTile(
          key: const ValueKey<String>('game-action-launch'),
          focusId: const FushiFocusId('game-action-launch'),
          icon: Icons.rocket_launch_outlined,
          title: t.game_launch_and_capture,
          hint: t.game_workbench_launch_hint,
          emphasized: true,
          onTap: onLaunch!,
        ),
      if (onAttach != null)
        GalWorkbenchStartTile(
          key: const ValueKey<String>('game-action-attach'),
          focusId: const FushiFocusId('game-action-attach'),
          icon: Icons.cable_outlined,
          title: t.game_attach_and_capture,
          hint: t.game_workbench_attach_hint,
          onTap: onAttach!,
        ),
      if (onOcr != null)
        GalWorkbenchStartTile(
          key: const ValueKey<String>('game-action-ocr'),
          focusId: const FushiFocusId('game-action-ocr'),
          icon: FushiIcons.ocr,
          title: t.game_ocr_capture,
          hint: t.game_workbench_ocr_hint,
          onTap: onOcr!,
        ),
    ];
    final Widget heroBody = FushiAnimatedSize(
      duration: context.fushiMotion.effectsDefault.duration,
      curve: context.fushiMotion.effectsDefault.curve,
      alignment: AlignmentDirectional.topStart,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              leading,
              const SizedBox(width: 16),
              Expanded(child: info),
              if (stop != null && !_side) ...<Widget>[
                const SizedBox(width: 12),
                stop,
              ],
            ],
          ),
          if (chips.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Wrap(spacing: 6, runSpacing: 6, children: chips),
          ],
          if (hints.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            for (final Widget hint in hints)
              Padding(padding: const EdgeInsets.only(top: 2), child: hint),
          ],
          if (signals.isNotEmpty) ...<Widget>[
            const SizedBox(height: 14),
            GalWorkbenchTileGrid(
              minTileWidth: _side ? 130 : 150,
              maxColumns: 4,
              children: signals,
            ),
          ],
          if (stop != null && _side) ...<Widget>[
            const SizedBox(height: 14),
            Align(alignment: AlignmentDirectional.centerStart, child: stop),
          ],
          if (startTiles.isNotEmpty) ...<Widget>[
            const SizedBox(height: 16),
            LayoutBuilder(
              builder: (BuildContext context, BoxConstraints box) {
                // 两张动作卡：放得下就并排（主动作在前），侧栏 / 窄屏竖排。
                if (!_side && box.maxWidth >= 520 && startTiles.length > 1) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      for (int i = 0; i < startTiles.length; i++) ...<Widget>[
                        if (i > 0) const SizedBox(width: 10),
                        Expanded(child: startTiles[i]),
                      ],
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    for (int i = 0; i < startTiles.length; i++) ...<Widget>[
                      if (i > 0) const SizedBox(height: 10),
                      startTiles[i],
                    ],
                  ],
                );
              },
            ),
          ],
        ],
      ),
    );
    final Widget hero = FushiCard(
      key: const ValueKey<String>('game-session-overview'),
      tone: heroTone,
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
      borderRadius: fushiHeroCardBorderRadius(context),
      child: heroBody,
    );
    final List<_SessionTool> regular = <_SessionTool>[
      for (final List<_SessionTool> group in tools)
        for (final _SessionTool tool in group)
          if (!tool.danger) tool,
    ];
    final List<_SessionTool> dangerous = <_SessionTool>[
      for (final List<_SessionTool> group in tools)
        for (final _SessionTool tool in group)
          if (tool.danger) tool,
    ];
    final List<Widget> sections = <Widget>[
      hero,
      for (final Widget notice in notices)
        Padding(padding: const EdgeInsets.only(top: 10), child: notice),
    ];
    if (_side) {
      // 侧栏：色块 → 游戏内查词 → 会话工具（分段列表）→ 危险操作。错峰进场。
      if (footer.isNotEmpty) {
        sections.add(
          Padding(
            padding: const EdgeInsets.only(top: 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: footer,
            ),
          ),
        );
      }
      if (regular.isNotEmpty || dangerous.isNotEmpty) {
        sections.add(
          Padding(
            key: const ValueKey<String>('game-session-tools'),
            padding: const EdgeInsets.only(top: 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                GalWorkbenchSectionHeader(
                  icon: Icons.handyman_outlined,
                  title: t.game_workbench_tools_title,
                ),
                const SizedBox(height: 4),
                for (int i = 0; i < regular.length; i++)
                  regular[i].tile(index: i, count: regular.length),
                if (dangerous.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 12),
                  for (int i = 0; i < dangerous.length; i++)
                    dangerous[i].tile(index: i, count: dangerous.length),
                ],
              ],
            ),
          ),
        );
      }
      return FushiEntranceScope(
        child: Column(
          key: const ValueKey<String>('game-session-actions'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (int i = 0; i < sections.length; i++)
              FushiStaggeredEntrance(index: i, child: sections[i]),
          ],
        ),
      );
    }
    // 横排（台词列表上方）：色块下面一条带字工具条（常用在前、危险操作隔开排最后），
    // 再下面是游戏内查词能力小卡。
    if (regular.isNotEmpty || dangerous.isNotEmpty) {
      sections.add(
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Wrap(
            key: const ValueKey<String>('game-session-tools'),
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              for (final _SessionTool tool in regular) tool.chip(),
              if (dangerous.isNotEmpty && regular.isNotEmpty)
                const SizedBox(
                  height: 24,
                  child: FushiVerticalDivider(width: 9, thickness: 1),
                ),
              for (final _SessionTool tool in dangerous) tool.chip(),
            ],
          ),
        ),
      );
    }
    if (footer.isNotEmpty) {
      sections.add(
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: footer,
          ),
        ),
      );
    }
    return FushiEntranceScope(
      child: Column(
        key: const ValueKey<String>('game-session-actions'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (int i = 0; i < sections.length; i++)
            FushiStaggeredEntrance(index: i, child: sections[i]),
        ],
      ),
    );
  }
}

/// 会话状态区的一条补充说明（可执行处置 / 一手证据）。
typedef _SessionHint = ({String text, int maxLines, bool emphasized});

/// 一格实时信号（文本 / 语音 / 画面 / Anki）。
typedef _SessionSignal = ({
  Key? key,
  String label,
  String value,
  bool ready,
  String? tooltip,
});

/// 会话状态区的展示数据：M3E 拼贴色块（[_SessionOverviewCard]）与 Cupertino 侧栏
/// （`apple_workbench_sidebar.part.dart`）摆同一份文案与取舍，不各写一套判据。
class _SessionSummary {
  const _SessionSummary._({
    required this.waitingForThread,
    required this.error,
    required this.started,
    required this.phaseLabel,
    required this.eyebrow,
    required this.title,
    required this.subtitle,
    required this.localeSkippedHint,
    required this.hints,
    required this.statusLabel,
    required this.statusTone,
    required this.signals,
    required this.icon,
    required this.audioFormat,
  });

  factory _SessionSummary.of({
    required GalHookSessionState state,
    required GalWorkbenchReadiness readiness,
    required GalgameEntry? game,
    required bool compact,
    required bool hasStart,
    required bool ankiConfigured,
  }) {
    final bool waitingForThread =
        readiness == GalWorkbenchReadiness.waitingForThread;
    final bool error = state.phase == GalHookSessionPhase.error;
    final String audio = galHookAudioBackendLabel(state.audioBackend);
    final String phase = galHookSessionPhaseLabel(state.phase);
    // 转区标记**窄屏也留着**：它和降级原因同属「不显示就没有第二处能看到」的事实。
    // `auto` 档在设置页只显示「自动」，真正转没转是启动时按证据判定 + 系统 ACP + 目标
    // 位数现算的，判错时用户看到的只有游戏文字乱码，没有任何线索指向 Fushi 改了区域。
    // BUG-2047：`auto` 判为「不需要 / 证据不足」而未转区时同样要亮短标记——证据空白的
    // 日文原版会先乱码，用户得知道是「没转」而不是「转坏了」，才会去改「始终开启」。
    final GalJapaneseLocaleVerdict? verdict = state.japaneseLocaleVerdict;
    final GalJapaneseLocaleSkipReason? skipReason =
        state.japaneseLocaleSkipReason;
    // 原因分两类说话：语义门（证据不足 / 判为不需要）提示改「始终开启」；工程门
    // （64 位 / 系统本就日文区）改档位也没用，得直说，否则用户会白改一轮。
    // 「请求了却落空」（BUG-2891）在 `on` 档也会发生，那里没有 verdict，所以不能再拿
    // verdict 当前置门；只有语义门那一支要用 verdict 的证据。
    final String? localeSkippedHint =
        state.japaneseLocaleApplied || skipReason == null
        ? null
        : switch (skipReason) {
            GalJapaneseLocaleSkipReason.notNeeded ||
            GalJapaneseLocaleSkipReason.unknown =>
              verdict == null
                  ? null
                  : t.game_session_japanese_locale_skipped_hint(
                      evidence: galJapaneseLocaleEvidenceListLabel(
                        verdict.evidence,
                      ),
                    ),
            GalJapaneseLocaleSkipReason.systemAlreadyJapanese =>
              t.game_session_japanese_locale_skipped_hint_system_japanese,
            GalJapaneseLocaleSkipReason.targetNot32Bit =>
              t.game_session_japanese_locale_skipped_hint_not_32bit,
            GalJapaneseLocaleSkipReason.runtimeUnavailable =>
              t.game_session_japanese_locale_skipped_hint_runtime_unavailable,
          };
    final String? format = state.audioFormat == null
        ? null
        : '${state.audioFormat!.sampleRate} Hz · '
              '${state.audioFormat!.channels} ch · '
              '${state.audioFormat!.bitsPerSample} bit';
    final String? identity = _SessionOverviewCard._gameIdentity(state);
    final String? exeStem = state.launchExe == null
        ? null
        : galgameNameFromExe(state.launchExe!);
    final String? gameName = game?.displayName ?? exeStem;
    final bool started = state.isActive || waitingForThread || error;
    // 眉标说「现在处在哪一步」，大标题说「对着哪个游戏 / 下一步做什么」。
    final String eyebrow = waitingForThread
        ? t.game_session_waiting_thread
        : error
        ? phase
        : state.isActive
        ? t.game_session_listening
        : hasStart
        ? t.game_session_idle
        : t.game_capture_workbench;
    // 没有起点动作（独立页的起点在 AppBar、外部 texthooker 没有会话）时不喊
    // 「开始捕获」，只陈述现状。
    final String title = !started
        ? (hasStart ? t.game_workbench_start_title : t.game_session_idle)
        : gameName ??
              (error ? t.game_capture_launch_failed : t.game_session_listening);
    final String subtitle = waitingForThread
        ? (identity == null
              ? t.game_text_thread_unset
              : '$identity · ${t.game_text_thread_unset}')
        : state.isActive || error
        ? (identity ?? phase)
        : t.game_capture_description;
    final String? ocrIssue = state.isOcrMode
        ? _ocrIssueText(state.ocrIssue)
        : null;
    final List<_SessionHint> hints = <_SessionHint>[
      // 转区的**可执行处置**：误转区（多语言版 / 汉化版落进 `auto` 的「32 位 ⇒ 日文
      // 原版」判据）会把游戏自己的 GBK/UTF-8 字符串按 CP932 解坏。真正兜底的是用户
      // 手动选「永不转区」——够得着那个档位的前提就是这一行。compact 下省掉：窄屏留
      // 短 chip 即可，长句会把整张卡挤爆。`auto` 判定转区时把判据列在处置后面：用户
      // 看到「版本资源为日语」才知道 Fushi 凭什么转、判错了该怀疑哪条。
      if (state.japaneseLocaleApplied && !compact)
        (
          text: verdict == null || verdict.evidence.isEmpty
              ? t.game_session_japanese_locale_hint
              : '${t.game_session_japanese_locale_hint}\n'
                    '${t.game_session_japanese_locale_evidence(evidence: galJapaneseLocaleEvidenceListLabel(verdict.evidence))}',
          maxLines: 4,
          emphasized: false,
        ),
      // BUG-2047：`auto` 未转区的处置——说清是「判为不需要（列判据）」还是
      // 「证据不足」，并指向另一头的兜底档「始终开启」。
      if (localeSkippedHint != null && !compact)
        (text: localeSkippedHint, maxLines: 3, emphasized: false),
      // 降级原因：优先显示结构化失败的可执行处置。**窄屏也必须显示**：状态签在
      // compact 下照常亮「已降级」，若同时把原因藏掉，用户看到的就是「出事了 + 不
      // 告诉你出了什么事」。只收窄行数，不整行丢弃。BUG-1100：先看注入失败的可执行
      // 处置，再看降级原因自己的人话文案；两张表都没有才回退内部代码。
      if (state.fallbackReason != null)
        (
          text: galHookFallbackHeadline(
            failure: state.injectorFailure,
            fallbackReason: state.fallbackReason!,
          ),
          maxLines: compact ? 2 : 3,
          emphasized: true,
        ),
      // native 一手证据**独立一行**（BUG-1446）：`protocol_mismatch` 时 native 侧
      // 生成的双方版本对照是这条失败唯一能一次确诊的事实，缀在处置尾部会被
      // ellipsis 整段吃掉。
      if (state.injectorDetail.trim().isNotEmpty)
        (text: state.injectorDetail.trim(), maxLines: 1, emphasized: false),
      // OCR 泵的健康状况（截不到窗口 / 识别器不可用）：窄屏也显示，这是 OCR 模式下
      // 「为什么没有台词」唯一的线索。
      if (ocrIssue != null)
        (text: ocrIssue, maxLines: compact ? 2 : 3, emphasized: true),
      // 用户自己暂停了识别：同样是「为什么没有新台词」的答案，窄屏也显示。
      if (state.isOcrMode && state.ocrPaused)
        (
          text: t.game_ocr_paused_hint,
          maxLines: compact ? 2 : 3,
          emphasized: false,
        ),
    ];
    // 语音信号的值：采样率 / 声道 / 位深只在宽屏出现，窄屏收进 tooltip。
    final String audioChipLabel = compact || format == null
        ? audio
        : '$audio · $format';
    final List<_SessionSignal> signals = !started
        ? const <_SessionSignal>[]
        : <_SessionSignal>[
            (
              key: null,
              label: t.game_health_text,
              value: state.hasText
                  ? t.game_status_ready
                  : t.game_status_waiting,
              ready: state.hasText,
              tooltip: null,
            ),
            (
              key: const ValueKey<String>('game-session-audio-chip'),
              label: t.game_health_audio,
              value: audioChipLabel,
              ready: state.hasAudio,
              tooltip: format == null
                  ? t.game_health_audio
                  : '${t.game_health_audio} · $format',
            ),
            (
              key: null,
              label: t.game_health_window,
              value: state.hasWindow
                  ? t.game_window_bound
                  : t.game_window_missing,
              ready: state.hasWindow,
              tooltip: null,
            ),
            (
              key: null,
              label: t.game_health_anki,
              value: ankiConfigured
                  ? t.game_status_ready
                  : t.game_status_not_configured,
              ready: ankiConfigured,
              tooltip: null,
            ),
          ];
    return _SessionSummary._(
      waitingForThread: waitingForThread,
      error: error,
      started: started,
      phaseLabel: phase,
      eyebrow: eyebrow,
      title: title,
      subtitle: subtitle,
      localeSkippedHint: localeSkippedHint,
      hints: hints,
      statusLabel: state.isDegraded ? t.game_line_audio_fallback : phase,
      statusTone: error
          ? FushiTagTone.error
          : state.isDegraded
          ? FushiTagTone.warning
          : !waitingForThread && state.isActive
          ? FushiTagTone.success
          : FushiTagTone.neutral,
      signals: signals,
      icon: waitingForThread
          ? Icons.forum_outlined
          : error
          ? Icons.error_outline
          : state.isActive
          ? Icons.sensors
          : Icons.play_arrow_rounded,
      audioFormat: format,
    );
  }

  final bool waitingForThread;
  final bool error;
  final bool started;
  final String phaseLabel;
  final String eyebrow;
  final String title;
  final String subtitle;
  final String? localeSkippedHint;
  final List<_SessionHint> hints;
  final String statusLabel;
  final FushiTagTone statusTone;
  final List<_SessionSignal> signals;
  final IconData icon;
  final String? audioFormat;
}

/// 捕获中的当前游戏封面：拼贴语言的斜放小盒封（库里有封面画封面，没有按标题
/// 生成），圆角 + 投影。
class _SessionCoverThumb extends StatelessWidget {
  const _SessionCoverThumb({required this.game, required this.height});

  final GalgameEntry game;
  final double height;

  @override
  Widget build(BuildContext context) {
    final double width = height * 0.75;
    return Transform.rotate(
      angle: -0.06,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          borderRadius: BorderRadius.all(Radius.circular(10)),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Color(0x33000000),
              offset: Offset(0, 4),
              blurRadius: 10,
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: const BorderRadius.all(Radius.circular(10)),
          child: SizedBox(
            width: width,
            height: height,
            child: GalgameHomeCover(game: game, decodeWidth: 160),
          ),
        ),
      ),
    );
  }
}

/// 会话状态块的行首色块：M3E 下是实色强调块 + on 色图标，形状随阶段换（未开始
/// sunny、监听中九瓣 cookie、等待 / 降级四叶草、出错 soft burst）；换图标时
/// spatial 弹簧弹入（缩放可过冲，透明度走 effects 不过冲）。Apple 下是强调色淡染
/// 圆底（iOS 不铺大面积实色）。
class _SessionHeroBadge extends StatelessWidget {
  const _SessionHeroBadge({
    required this.icon,
    required this.tone,
    required this.active,
    required this.size,
  });

  final IconData icon;
  final FushiCardTone tone;
  final bool active;
  final double size;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiMotionScheme motion = context.fushiMotion;
    final bool eink = isEinkTheme(context);
    // Apple：强调色 14% 淡染圆底 + 同色字形；M3E：按色调取实色 Material 形状块
    // （墨水屏透明底 + outline 描边）。
    final Widget badge = KeyedSubtree(
      key: ValueKey<IconData>(icon),
      child: FushiSkinSwitch(
        apple: (_) {
          final Color accent = switch (tone) {
            FushiCardTone.error => cs.error,
            FushiCardTone.tertiary => cs.tertiary,
            FushiCardTone.neutral => cs.outline,
            FushiCardTone.primary || FushiCardTone.secondary => cs.primary,
          };
          return DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: accent.withValues(alpha: 0.14),
            ),
            child: SizedBox.square(
              dimension: size,
              child: Center(
                child: FushiIcon(icon, size: size * 0.5, color: accent),
              ),
            ),
          );
        },
        material: (_) {
          final Color fill = switch (tone) {
            FushiCardTone.error => cs.error,
            FushiCardTone.tertiary => cs.tertiary,
            FushiCardTone.primary => cs.primary,
            FushiCardTone.secondary => cs.secondary,
            FushiCardTone.neutral => cs.secondaryContainer,
          };
          final Color onFill = switch (tone) {
            FushiCardTone.error => cs.onError,
            FushiCardTone.tertiary => cs.onTertiary,
            FushiCardTone.primary => cs.onPrimary,
            FushiCardTone.secondary => cs.onSecondary,
            FushiCardTone.neutral => cs.onSecondaryContainer,
          };
          final BorderSide side = eink
              ? BorderSide(color: cs.outline)
              : BorderSide.none;
          return DecoratedBox(
            decoration: ShapeDecoration(
              color: eink ? Colors.transparent : fill,
              shape: MaterialShapeBorder(
                shape: switch (tone) {
                  FushiCardTone.error => MaterialShapes.softBurst,
                  FushiCardTone.tertiary => MaterialShapes.clover4Leaf,
                  _ =>
                    active ? MaterialShapes.cookie9Sided : MaterialShapes.sunny,
                },
                side: side,
              ),
            ),
            child: SizedBox.square(
              dimension: size,
              child: Center(
                child: FushiIcon(
                  icon,
                  size: size * 0.5,
                  color: eink ? cs.onSurface : onFill,
                ),
              ),
            ),
          );
        },
      ),
    );
    return AnimatedSwitcher(
      duration: motion.spatialDefault.duration,
      transitionBuilder: (Widget child, Animation<double> animation) =>
          ScaleTransition(
            scale: Tween<double>(begin: 0.6, end: 1).animate(
              CurvedAnimation(
                parent: animation,
                curve: motion.spatialDefault.curve,
              ),
            ),
            child: FadeTransition(
              opacity: CurvedAnimation(
                parent: animation,
                curve: motion.effectsDefault.curve,
              ),
              child: child,
            ),
          ),
      child: badge,
    );
  }
}

/// 未选台词线程时替代「本句音轨」面板：没有句子身份就不存在可归属的句级音频，
/// 不能继续展示一个看似已就绪的音轨工作区。
class _ThreadSelectionRequiredCard extends StatelessWidget {
  const _ThreadSelectionRequiredCard();

  @override
  Widget build(BuildContext context) {
    // 与台词列表空状态同一套 M3E 空态（色块图标弹入 + 错峰进场 + 可滚动）；
    // 「需要用户处理」用 tertiary 色块。
    return FushiCard(
      padding: EdgeInsets.zero,
      child: GalWorkbenchEmptyState(
        icon: Icons.multitrack_audio_outlined,
        title: t.game_session_waiting_thread,
        body: t.game_audio_requires_thread,
        tone: FushiCardTone.tertiary,
      ),
    );
  }
}

/// 逐句音轨面板：右栏的常驻主面板（取代原「最新台词」只读卡）。
///
/// 「哪条轨是 BGM」是**逐句**才能判断的事——会话级音轨快照用最近一条台词的时间戳，
/// 用户看着它排除 BGM 等于盲操作。本面板按**当前选中行自己的时间戳**取快照
/// （[GalHookSessionController.tracksForLine]），于是每条轨的片段数/能量都是这一句
/// 说话瞬间的真实情况：试听→确认是 BGM→当场排除，排除立刻对后续所有句生效并
/// 记进本游戏记忆。同时保留原「最新台词」的核心信息（正文 + 音频来源/时长），
/// 不丢可读性。
class _LineTracksCard extends StatefulWidget {
  const _LineTracksCard({
    required this.session,
    required this.line,
    this.onClose,
    this.actions,
  });

  final GalHookSessionController session;
  final TexthookerLineEntry? line;

  /// Cupertino「本句」的动作条（试听 / 改轨 / 补录 / 复制 / 收藏），只在 Apple 外观
  /// 摆出；M3E 侧板不用（行内已有）。
  final Widget? actions;

  /// 收起详情（宽屏侧板 / 窄屏 sheet）；null 时不显示关闭钮。
  final VoidCallback? onClose;

  @override
  State<_LineTracksCard> createState() => _LineTracksCardState();
}

class _LineTracksCardState extends State<_LineTracksCard> {
  List<GalAudioTrack> _tracks = const <GalAudioTrack>[];

  /// 已取过快照的行 id：同一行不重复拉，换行才重取。
  String? _tracksLineId;
  bool _loading = false;
  int? _previewingSourcePtr;
  Timer? _previewResetTimer;

  @override
  void initState() {
    super.initState();
    _syncTracks();
  }

  @override
  void didUpdateWidget(_LineTracksCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTracks();
  }

  @override
  void dispose() {
    _previewResetTimer?.cancel();
    super.dispose();
  }

  Future<void> _syncTracks({bool force = false}) async {
    final TexthookerLineEntry? line = widget.line;
    if (line == null) {
      if (_tracks.isNotEmpty || _tracksLineId != null) {
        setState(() {
          _tracks = const <GalAudioTrack>[];
          _tracksLineId = null;
        });
      }
      return;
    }
    if (!force && _tracksLineId == line.id) return;
    if (_loading) return;
    _loading = true;
    final List<GalAudioTrack> tracks = await widget.session.tracksForLine(
      line.id,
    );
    _loading = false;
    if (!mounted) return;
    setState(() {
      _tracks = tracks;
      _tracksLineId = line.id;
    });
    // 取快照期间用户换了一句：上面那次换句的同步被 `_loading` 挡掉了，这里补取，
    // 否则侧板会停在骨架（或上一句的音轨）上直到下一次外部重建。
    final TexthookerLineEntry? current = widget.line;
    if (current != null && current.id != line.id) unawaited(_syncTracks());
  }

  Future<void> _preview(String lineId, GalAudioTrack track) async {
    if (_previewingSourcePtr == track.sourcePtr) {
      _previewResetTimer?.cancel();
      setState(() => _previewingSourcePtr = null);
      await DesktopAudioPlayback.stop();
      return;
    }
    final GalTrackPreview? preview = await widget.session
        .exportLineTrackPreview(lineId, track.sourcePtr);
    if (!mounted) return;
    if (preview == null) {
      FushiToast.show(
        msg: t.game_track_preview_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    final bool started = await DesktopAudioPlayback.playFile(preview.filePath);
    if (!mounted) return;
    if (!started) {
      FushiToast.show(
        msg: t.game_track_preview_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    _previewResetTimer?.cancel();
    setState(() => _previewingSourcePtr = track.sourcePtr);
    _previewResetTimer = Timer(
      Duration(milliseconds: preview.durationMs + 300),
      () {
        if (mounted) setState(() => _previewingSourcePtr = null);
      },
    );
  }

  Future<void> _useForLine(String lineId, int sourcePtr) async {
    final bool applied = await widget.session.setLineVoiceTrack(
      lineId,
      sourcePtr,
    );
    if (!mounted) return;
    FushiToast.show(
      msg: applied ? t.game_line_track_applied : t.game_line_track_failed,
      severity: applied ? ToastSeverity.success : ToastSeverity.error,
    );
  }

  @override
  Widget build(BuildContext context) {
    final TexthookerLineEntry? line = widget.line;
    final GalHookSessionState state = widget.session.state;
    final int? lineVoicePtr = line == null
        ? null
        : widget.session.lineVoiceSourcePtr(line.id);
    final FushiTypography type = context.fushiType;
    // 本句正文落在 secondaryContainer 色块里（与列表里选中的那一格同色，读得出
    // 「侧板说的就是这一句」）；正文字体仍跟游戏查词字体。
    final Color? quoteForeground = fushiCardToneColors(
      context,
      FushiCardTone.secondary,
    )?.onContainer;
    // 换句后音轨快照还没取回来：显示骨架而不是「无音轨」，免得一闪而过的
    // 假空态让用户以为这句没抓到声音。
    final bool tracksLoading = line != null && _tracksLineId != line.id;
    return FushiSkinSwitch(
      apple: (BuildContext context) =>
          _buildApple(context, line, state, lineVoicePtr, tracksLoading),
      material: (BuildContext context) {
        return FushiCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const FushiListLeadingIcon(
                    Icons.graphic_eq,
                    shape: FushiLeadingShape.square,
                    tone: FushiCardTone.primary,
                    size: 36,
                    iconSize: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      t.game_line_tracks,
                      style: type.titleMediumEmphasized,
                    ),
                  ),
                  FushiIconButton(
                    icon: FushiIcons.refresh,
                    tooltip: t.game_refresh_tracks,
                    size: 18,
                    focusId: const FushiFocusId('game-line-tracks-refresh'),
                    onTap: () => unawaited(_syncTracks(force: true)),
                  ),
                  if (widget.onClose != null)
                    FushiIconButton(
                      key: const ValueKey<String>('game-line-tracks-close'),
                      icon: FushiIcons.close,
                      tooltip: t.game_workbench_detail_close,
                      size: 18,
                      focusId: const FushiFocusId('game-line-tracks-close'),
                      onTap: widget.onClose,
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (line == null)
                        Text(t.game_no_active_line)
                      else ...<Widget>[
                        // 正文 + 音频元信息：原「最新台词」卡的核心内容，不因换面板丢失。
                        // 台词跟 FontTarget.gameLookup（与 native hook 浮窗同一设置），
                        // 不跟界面字体——否则同一句话在浮窗和这里是两种字体。
                        FushiCard(
                          tone: FushiCardTone.secondary,
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                          child: Consumer(
                            builder: (_, WidgetRef ref, __) => Text(
                              line.text,
                              style: ref.watch(gameTextFontProvider)(
                                Theme.of(context).textTheme.bodyLarge?.copyWith(
                                  height: 1.5,
                                  color: quoteForeground,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        _MetadataRow(
                          label: t.game_health_audio,
                          // BUG-4206：匹配中 / 未匹配的行报状态，不报 backend。
                          value: texthookerLineAudioSummary(line),
                        ),
                        if (line.audioDurationMs != null)
                          _MetadataRow(
                            label: t.game_audio_duration,
                            value:
                                '${(line.audioDurationMs! / 1000).toStringAsFixed(2)}s',
                          ),
                        if (line.fallbackReason != null)
                          _MetadataRow(
                            label: t.game_line_audio_fallback,
                            value: line.fallbackReason!,
                          ),
                        const FushiDividerControl(height: 24),
                        Text(
                          t.game_line_tracks_hint,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                        ),
                        const SizedBox(height: 4),
                        if (tracksLoading)
                          const _TrackSkeleton()
                        else if (_tracks.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Text(t.game_no_tracks),
                          )
                        else
                          for (final GalAudioTrack track in _tracks)
                            GalTrackTile(
                              track: track,
                              // 这里的「选中」是**本句**用哪条轨，不是会话级默认选源。
                              selected: lineVoicePtr == track.sourcePtr,
                              excluded: state.excludedAudioSourcePtrs.contains(
                                track.sourcePtr,
                              ),
                              previewing:
                                  _previewingSourcePtr == track.sourcePtr,
                              // 逐行选轨与逐行排除都绕开「当前后端是否消费会话级选源」
                              // 那道自动门（它防的是自动误配），只要有 engine 就能用。
                              selectable: widget.session.hasEngineSource,
                              selectTooltip: t.game_line_track_use,
                              onSelect: () => unawaited(
                                _useForLine(line.id, track.sourcePtr),
                              ),
                              onPreview: () =>
                                  unawaited(_preview(line.id, track)),
                              onToggleExcluded: (bool excluded) => widget
                                  .session
                                  .setTrackExcluded(track.sourcePtr, excluded),
                            ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

extension on _LineTracksCardState {
  /// Cupertino「本句」：标题行（刷新 / 关闭）→ 动作条 → 台词正文 → 元信息分组 →
  /// 音轨分组（[GalTrackTile] 的 Apple 行）。数据与动作和 M3E 侧板同一份。
  Widget _buildApple(
    BuildContext context,
    TexthookerLineEntry? line,
    GalHookSessionState state,
    int? lineVoicePtr,
    bool tracksLoading,
  ) {
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    final TextStyle secondary = metrics
        .subtitleStyle(context)
        .copyWith(color: apple.secondaryLabel);
    Widget meta(String label, String value) => Padding(
      padding: EdgeInsets.symmetric(
        horizontal: metrics.rowHorizontal,
        vertical: 6,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(child: Text(label, style: metrics.titleStyle(context))),
          const SizedBox(width: 8),
          Flexible(
            child: Text(value, textAlign: TextAlign.end, style: secondary),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: EdgeInsets.fromLTRB(metrics.rowHorizontal, 10, 6, 4),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  t.game_stream_line,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: metrics
                      .titleStyle(context)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              FushiIconButton(
                icon: FushiIcons.refresh,
                tooltip: t.game_refresh_tracks,
                focusId: const FushiFocusId('game-line-tracks-refresh'),
                onTap: () => unawaited(_syncTracks(force: true)),
              ),
              if (widget.onClose != null)
                FushiIconButton(
                  key: const ValueKey<String>('game-line-tracks-close'),
                  icon: FushiIcons.close,
                  tooltip: t.game_workbench_detail_close,
                  focusId: const FushiFocusId('game-line-tracks-close'),
                  onTap: widget.onClose,
                ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
            child: line == null
                ? Padding(
                    padding: EdgeInsets.all(metrics.rowHorizontal),
                    child: Text(t.game_no_active_line, style: secondary),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (widget.actions != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: widget.actions,
                        ),
                      Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: metrics.rowHorizontal,
                          vertical: 6,
                        ),
                        child: Consumer(
                          builder: (_, WidgetRef ref, _) => Text(
                            line.text,
                            style: ref.watch(gameTextFontProvider)(
                              context.fushiType.titleMedium.copyWith(
                                height: 1.5,
                                color: apple.label,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      FushiAppleGroupSurface(
                        borderRadius: metrics.groupBorderRadius,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            meta(
                              t.game_health_audio,
                              texthookerLineAudioSummary(line),
                            ),
                            if (line.audioDurationMs != null)
                              meta(
                                t.game_audio_duration,
                                '${(line.audioDurationMs! / 1000).toStringAsFixed(2)}s',
                              ),
                            if (line.fallbackReason != null)
                              meta(
                                t.game_line_audio_fallback,
                                line.fallbackReason!,
                              ),
                          ],
                        ),
                      ),
                      _AppleSectionTitle(t.game_line_tracks),
                      if (tracksLoading)
                        const _TrackSkeleton()
                      else if (_tracks.isEmpty)
                        Padding(
                          padding: EdgeInsets.all(metrics.rowHorizontal),
                          child: Text(t.game_no_tracks, style: secondary),
                        )
                      else
                        FushiAppleGroupSurface(
                          borderRadius: metrics.groupBorderRadius,
                          child: Column(
                            children: <Widget>[
                              for (final GalAudioTrack track in _tracks)
                                GalTrackTile(
                                  track: track,
                                  selected: lineVoicePtr == track.sourcePtr,
                                  excluded: state.excludedAudioSourcePtrs
                                      .contains(track.sourcePtr),
                                  previewing:
                                      _previewingSourcePtr == track.sourcePtr,
                                  selectable: widget.session.hasEngineSource,
                                  selectTooltip: t.game_line_track_use,
                                  onSelect: () => unawaited(
                                    _useForLine(line.id, track.sourcePtr),
                                  ),
                                  onPreview: () =>
                                      unawaited(_preview(line.id, track)),
                                  onToggleExcluded: (bool excluded) =>
                                      widget.session.setTrackExcluded(
                                        track.sourcePtr,
                                        excluded,
                                      ),
                                ),
                            ],
                          ),
                        ),
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          metrics.rowHorizontal,
                          6,
                          metrics.rowHorizontal,
                          0,
                        ),
                        child: Text(
                          t.game_line_tracks_hint,
                          style: metrics
                              .footnoteStyle(context)
                              .copyWith(color: apple.secondaryLabel),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

/// 本句音轨快照取回前的骨架：三行与 [GalTrackTile] 同轮廓的占位（试听圆钮 +
/// 两行文字），一道共享闪光扫过整组。
class _TrackSkeleton extends StatelessWidget {
  const _TrackSkeleton();

  @override
  Widget build(BuildContext context) {
    return FushiSkeletonShimmer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: <Widget>[
                  const FushiSkeleton(width: 36, height: 36, circle: true),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        FushiSkeleton.line(widthFactor: 0.7, height: 12),
                        const SizedBox(height: 6),
                        FushiSkeleton.line(widthFactor: 0.45, height: 10),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 窄屏底部的「本句」条：选中一句台词时从底部升起，显示整句与音频状态，
/// 「查看本句音轨」打开底部 sheet（与宽屏侧板同一张 [_LineTracksCard]）。
class _SelectedLineBar extends StatelessWidget {
  const _SelectedLineBar({
    required this.line,
    required this.onOpenTracks,
    required this.onClose,
    super.key,
  });

  final TexthookerLineEntry line;
  final VoidCallback onOpenTracks;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    // 与列表里选中那一格同色（secondaryContainer）：这条就是「选中的那句」的
    // 窄屏化身。前景统一取 onSecondaryContainer（主题字阶自带 onSurface，要覆盖）。
    final Color? foreground = fushiCardToneColors(
      context,
      FushiCardTone.secondary,
    )?.onContainer;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: FushiCard(
        tone: FushiCardTone.secondary,
        padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
        child: Row(
          children: <Widget>[
            FushiListLeadingIcon(
              line.hasAudio ? Icons.graphic_eq : Icons.notes_outlined,
              tone: line.hasAudio
                  ? FushiCardTone.primary
                  : FushiCardTone.neutral,
              size: 36,
              iconSize: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    line.text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: foreground,
                    ),
                  ),
                  Text(
                    texthookerLineAudioSummary(line),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: foreground ?? theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            // secondaryContainer 底上 tonal 按钮会与底同色，换成 filled 主按钮。
            FushiFilledButton.icon(
              key: const ValueKey<String>('game-selected-line-open-tracks'),
              onPressed: onOpenTracks,
              icon: const FushiIcon(Icons.multitrack_audio_outlined, size: 18),
              label: Text(t.game_workbench_detail_open),
            ),
            FushiIconButton(
              icon: FushiIcons.close,
              tooltip: t.game_workbench_detail_close,
              size: 18,
              focusId: const FushiFocusId('game-selected-line-close'),
              onTap: onClose,
            ),
          ],
        ),
      ),
    );
  }
}

class _CaptureHealthCard extends StatelessWidget {
  const _CaptureHealthCard({
    required this.state,
    required this.endpoints,
    required this.ankiConfigured,
  });

  final GalHookSessionState state;
  final List<TexthookerEndpointStatus> endpoints;

  /// Anki 输出是否已配置（牌组 + 笔记类型均已选，BUG-1007）。
  final bool ankiConfigured;

  @override
  Widget build(BuildContext context) {
    final int connected = endpoints
        .where((e) => e.phase == TexthookerEndpointPhase.connected)
        .length;
    final List<Widget> rows = <Widget>[
      _HealthRow(
        label: t.game_health_process,
        value: state.gamePid == null ? '—' : 'PID ${state.gamePid}',
        ready: state.gamePid != null,
      ),
      _HealthRow(
        label: t.game_health_window,
        value: state.hasWindow ? t.game_window_bound : t.game_window_missing,
        ready: state.hasWindow,
      ),
      // 窗口超分：与上面的「窗口」相邻，因为说的是同一个游戏窗口。整行在用户
      // 关掉超分 / 没在跑时自动消失，不给不关心的人制造噪音。
      const _UpscalingHealthRows(),
      _HealthRow(
        label: t.game_health_text,
        value: endpoints.isEmpty
            ? t.game_status_not_configured
            : '$connected/${endpoints.length}',
        ready: state.hasText || connected > 0,
      ),
      _HealthRow(
        label: t.game_health_audio,
        value: galHookAudioBackendLabel(state.audioBackend),
        ready: state.hasAudio,
      ),
      _HealthRow(
        label: t.game_health_helper,
        value: galHookSessionPhaseLabel(state.phase),
        ready: state.isActive && state.phase != GalHookSessionPhase.error,
      ),
      // BUG-1007：接真实 Anki 配置状态，不再写死「未配置」。
      _HealthRow(
        label: t.game_health_anki,
        value: ankiConfigured
            ? t.game_status_ready
            : t.game_status_not_configured,
        ready: ankiConfigured,
      ),
    ];
    return FushiSkinSwitch(
      // Apple：标题由外层 sheet / popover / 整页给，这里只是一组分组行。
      apple: (BuildContext context) => FushiAppleGroupSurface(
        key: const ValueKey<String>('game-health-apple'),
        borderRadius: FushiAppleMetrics.of(context).groupBorderRadius,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: FushiAppleMetrics.of(context).rowHorizontal,
            vertical: 4,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          ),
        ),
      ),
      material: (BuildContext context) {
        return FushiCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const FushiListLeadingIcon(
                    Icons.monitor_heart_outlined,
                    shape: FushiLeadingShape.square,
                    size: 36,
                    iconSize: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      t.game_health,
                      style: context.fushiType.titleMediumEmphasized,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ...rows,
            ],
          ),
        );
      },
    );
  }
}

/// 健康卡里的「窗口超分」两行：状态行 + 可执行处置行。
///
/// 为什么处置要单独一行而不是塞进 `_HealthRow.value`：`value` 是 `maxLines: 1` 的右对齐
/// 短值，装不下「按 Win+Shift+A，下次启动就自动放大了」这种话。而只说「未开启」不说
/// 怎么办，正是「装完第一次没反应」变成用户报 bug 的原因。
///
/// 文案一律经 `magpie_upscaling_text.dart` 翻成人话，**绝不把 `bootstrapFailed` 这类
/// 内部枚举名甩到界面上**（同 `gal_hook_failure_text.dart` 的纪律）。
class _UpscalingHealthRows extends StatelessWidget {
  const _UpscalingHealthRows();

  @override
  Widget build(BuildContext context) {
    final MagpieUpscalingService? service =
        GalHookSessionController.instance.magpieUpscaling;
    // 没注入编排器（非 Windows / 测试替身）时整块不存在。
    if (service == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: service,
      builder: (BuildContext context, Widget? child) {
        final MagpieUpscalingReport report = service.report;
        if (!magpieUpscalingWorthShowing(report)) {
          return const SizedBox.shrink();
        }
        // 只有真的收到 Magpie 的「缩放开始」广播才算就绪。拉起了进程不等于放大了，
        // 不拿意图冒充结果。
        final bool on =
            report.status == MagpieUpscalingStatus.active &&
            report.scalingActive;
        final String? hint = magpieUpscalingActionHint(report);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _HealthRow(
              label: t.game_health_upscaling,
              value: magpieUpscalingStatusLabel(report),
              ready: on,
            ),
            if (hint != null)
              Padding(
                padding: const EdgeInsets.only(left: 25, bottom: 6),
                child: Text(
                  hint,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: FushiRoleColors.of(context).warning,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _HealthRow extends StatelessWidget {
  const _HealthRow({
    required this.label,
    required this.value,
    required this.ready,
  });

  final String label;
  final String value;
  final bool ready;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: <Widget>[
          FushiIcon(
            ready ? Icons.check_circle_outline : Icons.schedule_outlined,
            size: 17,
            color: fushiStyleBySkin<_HealthGlyphStyle>(
              context,
              material: () => _HealthGlyphStyle(
                ready: Theme.of(context).colorScheme.primary,
                pending: Theme.of(context).colorScheme.outline,
              ),
              apple: () => _HealthGlyphStyle(
                ready: appleColorsOf(context).success,
                pending: appleColorsOf(context).tertiaryLabel,
              ),
            ).of(ready: ready),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(label)),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetadataRow extends StatelessWidget {
  const _MetadataRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 92,
            child: Text(label, style: Theme.of(context).textTheme.bodySmall),
          ),
          Expanded(
            child: Text(value, style: Theme.of(context).textTheme.bodySmall),
          ),
        ],
      ),
    );
  }
}

/// 台词计数签：标题旁的 tonal 小胶囊（MD3 secondaryContainer / Apple 强调色淡底 /
/// 墨水屏描边），等宽数字；数字变化时淡入换场。
class _LineCountBadge extends StatelessWidget {
  const _LineCountBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final _CountBadgeStyle style = fushiStyleBySkin<_CountBadgeStyle>(
      context,
      // M3E：secondaryContainer 签；墨水屏无底、正文色。
      material: () => eink
          ? _CountBadgeStyle(fill: null, ink: cs.onSurface)
          : _CountBadgeStyle(
              fill: cs.secondaryContainer,
              ink: cs.onSecondaryContainer,
            ),
      // Apple：强调色 14% 淡染 + 强调色字。
      apple: () {
        final Color accent = appleColorsOf(context).accent;
        return _CountBadgeStyle(
          fill: accent.withValues(alpha: 0.14),
          ink: accent,
        );
      },
    );
    final Color? fill = style.fill;
    final Color foreground = style.ink;
    final FushiMotionScheme motion = context.fushiMotion;
    return Semantics(
      label: '${t.game_live_lines} $count',
      excludeSemantics: true,
      child: DecoratedBox(
        key: const ValueKey<String>('game-live-lines-count'),
        decoration: BoxDecoration(
          color: fill,
          border: eink ? Border.all(color: cs.outline) : null,
          borderRadius: const BorderRadius.all(Radius.circular(999)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          child: AnimatedSwitcher(
            duration: motion.effectsFast.duration,
            switchInCurve: motion.effectsFast.curve,
            switchOutCurve: motion.effectsFast.curve,
            child: Text(
              '$count',
              key: ValueKey<int>(count),
              style: context.fushiType.labelLargeEmphasized.tabular.copyWith(
                color: foreground,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.tone});

  final String label;
  final FushiTagTone tone;

  @override
  Widget build(BuildContext context) {
    // 共享状态标签：就绪 = 成功色（MD3 harmonize 绿淡底 / Apple 空心胶囊 +
    // 系统绿字），降级 = 警告、出错 = 错误、其余中性。图标与色调双通道。
    return GalWorkbenchStatusChip(
      key: const ValueKey<String>('game-session-status-chip'),
      icon: switch (tone) {
        FushiTagTone.success => Icons.check_circle_outline,
        FushiTagTone.warning => Icons.warning_amber_rounded,
        FushiTagTone.error => Icons.error_outline,
        FushiTagTone.accent || FushiTagTone.neutral => Icons.schedule_outlined,
      },
      label: label,
      tone: tone,
      tooltip: t.game_health_helper,
    );
  }
}

/// 一行文本：日语分词成可点 span。
/// [words] 由页级 [TexthookerWordCache] 按行 id + 文本分词后注入（分好之前 / 分词失败时
/// 是未分词的一整段），本 widget 不自行分词，避免每来一行整页 rebuild 时重复分词。
class _TexthookerLine extends ConsumerWidget {
  const _TexthookerLine({
    required this.line,
    required this.index,
    required this.count,
    required this.displayText,
    required this.sourceOffset,
    required this.presentation,
    required this.words,
    required this.selected,
    required this.previewingAudio,
    required this.canPickTrack,
    required this.canRecapture,
    required this.recapturing,
    required this.onSelectLine,
    required this.onCharTap,
    required this.autoLookupCharIndex,
    required this.autoLookupAnchorKey,
    required this.onToggleFavorite,
    required this.onPreviewAudio,
    required this.onPickTrack,
    required this.onRecapture,
    required this.onCopy,
  });

  final TexthookerLineEntry line;

  /// 本行在可见列表里的位置与可见总行数：决定 M3E 分段列表的圆角（组首尾大
  /// 圆角、内侧小圆角）与行间缝。
  final int index;
  final int count;
  final String displayText;
  final int sourceOffset;
  final TexthookerLinePresentation presentation;
  final List<String> words;
  final bool selected;

  /// 本行是否正被行内试听（播放按钮显示为停止）。
  final bool previewingAudio;

  /// 是否显示「改音轨」按钮：会话有 engine helper、有音轨快照、且本行属于当前会话。
  final bool canPickTrack;

  /// 是否显示「补录」按钮：Windows 会话进行中且本行属于当前会话。
  final bool canRecapture;

  /// 本行是否正开着补录窗口（按钮显示为停止收束）。
  final bool recapturing;
  final ValueChanged<TexthookerLineEntry> onSelectLine;
  final ValueChanged<TexthookerLineEntry> onToggleFavorite;

  /// 行内试听已配音频（仅 [TexthookerLineEntry.hasAudio] 行显示按钮）。
  final ValueChanged<TexthookerLineEntry> onPreviewAudio;

  /// 为本行单独改选语音轨（自动配对配错时的用户裁决出口）。
  final ValueChanged<TexthookerLineEntry> onPickTrack;

  /// 开/收本行补录窗口（missing/兜底行的一键补救，与浮窗「重播并录音」同出口）。
  final ValueChanged<TexthookerLineEntry> onRecapture;

  /// 把整句复制到剪贴板（用户诉求：方便丢给 AI 分析）。
  final ValueChanged<TexthookerLineEntry> onCopy;

  /// 命中正文里的某个字：回调带该字在整行文本里的 UTF-16 偏移（BUG-1478）。
  final void Function(TexthookerLineEntry line, int charIndex, Rect rect)
  onCharTap;

  /// 本行若是「新句自动查词」的目标，起查字的整行 UTF-16 下标；否则 null。
  final int? autoLookupCharIndex;

  /// 挂到起查字命中区上的锚点，宿主帧后据此取该字的屏幕矩形。
  final GlobalKey autoLookupAnchorKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final String source =
        line.sourceLabel ?? texthookerLineSourceLabel(line.source);
    // 台词字体在**行级**解析一次再传给正文（[_TexthookerLineText] 按换行拆出的每一排共用）。
    final TextStyle? wordStyle = ref.watch(gameTextFontProvider)(
      Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.6),
    );
    // M3E 分段列表（[FushiGroupedListItem] 同口径）：每句一格分段卡，组首尾 24 /
    // 内侧 4 圆角、行间 2px 缝；悬停 / 按下 / 选中时内侧角弹簧形变，选中底
    // secondaryContainer。卡片自己就是焦点站点（键 / 焦点 id 不变）。Apple 维持
    // 独立圆角卡 + 上下 4 间距（iOS 列表无分段缝）。
    final bool last = index >= count - 1;
    final Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '${formatGameClockTime(line.receivedAt)} · $source'
                '${line.textThreadLabel == null ? '' : ' · ${line.textThreadLabel}'}'
                '${line.sourceSequence == null ? '' : ' · #${line.sourceSequence}'}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: 8),
            // 已制卡徽章优先于音频态并列显示（样式对齐 _LineAudioChip）。
            if (line.mined) ...<Widget>[
              const _LineMinedChip(),
              const SizedBox(width: 6),
            ],
            _LineAudioChip(
              status: line.audioStatus,
              backend: line.audioBackend,
              fallbackReason: line.fallbackReason,
            ),
            const SizedBox(width: 4),
            // 行内试听已配音频（用户实拍：音频就绪却听不了）。仅 hasAudio 行显示；
            // 试听中变停止钮。样式对齐收藏星。
            if (line.hasAudio) ...<Widget>[
              FushiIconButton(
                icon: previewingAudio
                    ? Icons.stop_circle_outlined
                    : Icons.play_circle_outline,
                tooltip: previewingAudio
                    ? t.game_track_preview_stop
                    : t.game_line_preview_tooltip,
                size: 18,
                enabledColor: previewingAudio ? colors.primary : null,
                focusId: FushiFocusId('game-line-preview-${line.id}'),
                onTap: () => onPreviewAudio(line),
              ),
              const SizedBox(width: 4),
            ],
            // 逐行改音轨（BUG-1102）：自动选源在真机上会误选 BGM/旁白轨，
            // 用户必须能对**这一句**直接指定用哪条轨重抓。
            if (canPickTrack) ...<Widget>[
              FushiIconButton(
                icon: Icons.multitrack_audio_outlined,
                tooltip: t.game_line_track_tooltip,
                size: 18,
                focusId: FushiFocusId('game-line-track-${line.id}'),
                onTap: () => onPickTrack(line),
              ),
              const SizedBox(width: 4),
            ],
            // 行内补录：missing/兜底行的一键补救此前只在浮窗有入口，工作台里
            // 用户对着红标没有任何补救手段。录音中变停止钮（收束并落定）。
            if (canRecapture) ...<Widget>[
              FushiIconButton(
                icon: recapturing
                    ? Icons.stop_circle_outlined
                    : Icons.mic_none_outlined,
                tooltip: recapturing
                    ? t.game_line_recapture_stop
                    : t.game_line_recapture,
                size: 18,
                enabledColor: recapturing ? colors.error : null,
                focusId: FushiFocusId('game-line-recapture-${line.id}'),
                onTap: () => onRecapture(line),
              ),
              const SizedBox(width: 4),
            ],
            FushiIconButton(
              icon: Icons.copy_all_outlined,
              tooltip: t.game_line_copy_tooltip,
              size: 18,
              focusId: FushiFocusId('game-line-copy-${line.id}'),
              onTap: () => onCopy(line),
            ),
            const SizedBox(width: 4),
            // 会话内存态收藏星（不落 DB）；已收藏填充金黄星，未收藏描边星。
            FushiIconButton(
              icon: line.favorited ? Icons.star : Icons.star_border,
              tooltip: line.favorited
                  ? t.game_line_unfavorite_tooltip
                  : t.game_line_favorite_tooltip,
              size: 18,
              enabledColor: line.favorited ? colors.tertiary : null,
              onTap: () => onToggleFavorite(line),
            ),
          ],
        ),
        const SizedBox(height: 6),
        _TexthookerLineText(
          line: line,
          displayText: displayText,
          sourceOffset: sourceOffset,
          presentation: presentation,
          words: words,
          style: wordStyle,
          warningColor: colors.tertiary,
          hintColor: colors.onSurfaceVariant,
          onCharTap: onCharTap,
          autoLookupCharIndex: autoLookupCharIndex,
          autoLookupAnchorKey: autoLookupAnchorKey,
        ),
        // BUG-4206：backend 只在这行真有音频时才是事实；「匹配中 / 未匹配」的行
        // 不报来源（否则一句还没配上的台词会顶着 game_resource 字样）。
        if ((line.hasAudio && line.audioBackend != null) ||
            line.audioResourceId != null ||
            line.fallbackReason != null) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            <String>[
              if (line.hasAudio && line.audioBackend != null)
                line.audioBackend!,
              if (line.audioResourceId != null) line.audioResourceId!,
              if (line.audioDurationMs != null)
                '${(line.audioDurationMs! / 1000).toStringAsFixed(2)}s',
              if (line.fallbackReason != null) line.fallbackReason!,
            ].join(' · '),
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
          ),
        ],
      ],
    );
    Widget card({
      required bool grouped,
      required BorderRadius? radius,
      required EdgeInsets margin,
    }) => FushiCard(
      key: ValueKey<String>('game-line-${line.id}'),
      selected: selected,
      grouped: grouped,
      borderRadius: radius,
      margin: margin,
      focusId: FushiFocusId('game-line-${line.id}'),
      onTap: () => onSelectLine(line),
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      child: body,
    );
    return FushiSkinSwitch(
      material: (BuildContext context) => card(
        grouped: true,
        radius: fushiGroupedItemRadius(context, index, count),
        margin: EdgeInsets.only(
          bottom: last ? 0 : fushiGroupedListGap(context),
        ),
      ),
      apple: (_) => card(
        grouped: false,
        radius: null,
        margin: const EdgeInsets.symmetric(vertical: 4),
      ),
    );
  }
}

class _TexthookerLineText extends StatefulWidget {
  const _TexthookerLineText({
    required this.line,
    required this.displayText,
    required this.sourceOffset,
    required this.presentation,
    required this.words,
    required this.style,
    required this.warningColor,
    required this.hintColor,
    required this.onCharTap,
    required this.autoLookupCharIndex,
    required this.autoLookupAnchorKey,
  });

  final TexthookerLineEntry line;
  final String displayText;
  final int sourceOffset;
  final TexthookerLinePresentation presentation;
  final List<String> words;
  final TextStyle? style;

  /// 「整段文本已折叠」提示的警示图标色（M3E tertiary / Apple warning）。
  final Color warningColor;

  /// 折叠提示文字色（M3E onSurfaceVariant / Apple secondaryLabel）。
  final Color hintColor;
  final void Function(TexthookerLineEntry line, int charIndex, Rect rect)
  onCharTap;
  final int? autoLookupCharIndex;
  final GlobalKey autoLookupAnchorKey;

  @override
  State<_TexthookerLineText> createState() => _TexthookerLineTextState();
}

class _TexthookerLineTextState extends State<_TexthookerLineText> {
  bool _expanded = false;

  @override
  void didUpdateWidget(_TexthookerLineText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.line.id != widget.line.id) {
      _expanded = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.presentation == TexthookerLinePresentation.interactive) {
      // 按显式换行切分后，每行交单一 `Text.rich` 整段塑形（BUG-6191 / BUG-6504）：
      // 方向取自该行内容（不继承界面方向），阿拉伯 / 波斯文保持完整连写与 UAX#9 双向排布，
      // 逐字点击与悬停经 `RenderParagraph.getBoxesForSelection` 精确反查 UTF-16 偏移。
      final List<({int startOffset, String text})> rows = _indexedLineRows(
        widget.words,
      );
      Widget buildRow(({int startOffset, String text}) row) =>
          _TexthookerShapedRow(
            text: row.text,
            sourceOffset: row.startOffset + widget.sourceOffset,
            style: widget.style,
            anchorCharIndex: widget.autoLookupCharIndex,
            anchorKey: widget.autoLookupAnchorKey,
            onTapChar: (int charIndex, Rect rect) =>
                widget.onCharTap(widget.line, charIndex, rect),
          );
      if (rows.length == 1) return buildRow(rows.single);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final ({int startOffset, String text}) row in rows)
            row.text.isEmpty
                ? SizedBox(height: widget.style?.fontSize ?? 16)
                : buildRow(row),
        ],
      );
    }

    final bool collapsible =
        widget.presentation == TexthookerLinePresentation.collapsed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (collapsible) ...<Widget>[
          Row(
            children: <Widget>[
              FushiIcon(
                Icons.warning_amber_rounded,
                size: 16,
                color: widget.warningColor,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  t.game_line_bulk_text_hint,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: widget.hintColor),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
        ],
        Text(
          widget.displayText,
          key: ValueKey<String>('game-line-lightweight-text-${widget.line.id}'),
          maxLines: collapsible && !_expanded ? 4 : null,
          overflow: collapsible && !_expanded ? TextOverflow.ellipsis : null,
          style: widget.style,
        ),
        if (collapsible)
          FushiTextButton.icon(
            key: ValueKey<String>('game-line-expand-${widget.line.id}'),
            onPressed: () => setState(() => _expanded = !_expanded),
            icon: FushiIcon(_expanded ? Icons.expand_less : Icons.expand_more),
            label: Text(
              _expanded ? t.collection_collapse : t.collection_expand,
            ),
          ),
      ],
    );
  }
}

/// 「已制卡」徽章：样式对齐 [_LineAudioChip]，用 primary 面强调本行已成功制卡。
class _LineMinedChip extends StatelessWidget {
  const _LineMinedChip();

  @override
  Widget build(BuildContext context) {
    // 与 [_LineAudioChip] 同一枚共享标签：强调色调 + 卡片图标。
    return FushiTag(
      text: t.game_line_mined,
      icon: FushiIcons.filled(FushiIcons.ankiCard),
      tone: FushiTagTone.accent,
      dense: true,
    );
  }
}

class _LineAudioChip extends StatelessWidget {
  const _LineAudioChip({
    required this.status,
    this.backend,
    this.fallbackReason,
  });

  final TexthookerLineAudioStatus status;

  /// 音频来源（engine_pcm / game_resource / system_loopback），用于把「整机混音
  /// 兜底（可能混 BGM）」从正常绿标里分出来提示。
  final String? backend;

  /// 语义化 fallbackReason（见 [kGalLineNoVoiceReason] / [kGalOverlongSliceSuspectReason]
  /// / [kGalCleanSourceSuppressedReason]）：「无配音」灰标不吓人、「超长可疑切片」亮黄
  /// 提醒、「已按策略抑制混音」如实说明是用户的策略挡掉了唯一可用音源。
  final String? fallbackReason;

  @override
  Widget build(BuildContext context) {
    // 语义化 reason 优先于通用状态：无配音是常态不是故障；超长切片是可疑不是正常。
    // loopback 兜底切片经人声检测判定无人声（BUG-5550）时状态仍是 fallback（切片照样
    // 留着可入卡），但对用户说的是同一件事：这句没配音。
    if ((status == TexthookerLineAudioStatus.missing ||
            status == TexthookerLineAudioStatus.fallback) &&
        fallbackReason == kGalLineNoVoiceReason) {
      return _chip(t.game_line_audio_no_voice, FushiTagTone.neutral);
    }
    // 「已按干净源策略抑制」绝不能和「无配音」共用灰标：前者是「没证据」，后者是
    // 「有证据判定没配音」。混成一句会让用户以为游戏这句本来就没语音。
    // 资源模式越过配对容差仍没有原件：中性「无原件」+ 悬停说明，不是红色故障。
    if (status == TexthookerLineAudioStatus.missing &&
        fallbackReason == kGalResourceNotPairedReason) {
      return FushiTooltip(
        message: t.game_line_audio_not_paired_hint,
        child: _chip(t.game_line_audio_not_paired, FushiTagTone.neutral),
      );
    }
    if (status == TexthookerLineAudioStatus.missing &&
        fallbackReason == kGalCleanSourceSuppressedReason) {
      return FushiTooltip(
        message: t.game_line_audio_suppressed_hint,
        child: _chip(t.game_line_audio_suppressed, FushiTagTone.accent),
      );
    }
    if (fallbackReason == kGalOverlongSliceSuspectReason) {
      return FushiTooltip(
        message: t.game_line_audio_overlong_hint,
        child: _chip(t.game_line_audio_overlong, FushiTagTone.warning),
      );
    }
    final (String, FushiTagTone) appearance = switch (status) {
      TexthookerLineAudioStatus.pending => (
        t.game_line_audio_pending,
        FushiTagTone.neutral,
      ),
      TexthookerLineAudioStatus.matched => (
        t.game_line_audio_matched,
        FushiTagTone.success,
      ),
      TexthookerLineAudioStatus.encoded => (
        t.game_line_audio_encoded,
        FushiTagTone.success,
      ),
      TexthookerLineAudioStatus.fallback => (
        t.game_line_audio_fallback,
        FushiTagTone.warning,
      ),
      TexthookerLineAudioStatus.missing => (
        t.game_line_audio_missing,
        FushiTagTone.error,
      ),
      TexthookerLineAudioStatus.unavailable => (
        t.game_line_audio_unavailable,
        FushiTagTone.neutral,
      ),
    };
    final Widget chip = _chip(appearance.$1, appearance.$2);
    // loopback 是整机混音兜底：状态标签照旧，但悬停要说清「可能混入 BGM」。
    if (backend == 'system_loopback') {
      return FushiTooltip(
        message: t.game_line_audio_loopback_hint,
        child: chip,
      );
    }
    return chip;
  }

  /// 共享状态标签：语义由 [tone] 决定，配色交给设计系统（MD3 tonal 容器 /
  /// 状态色淡底；Apple 中性灰底 + 语义字色；墨水屏描边）。
  Widget _chip(String label, FushiTagTone tone) =>
      FushiTag(text: label, tone: tone, dense: true);
}

/// 把分词片段按显式 `\n` 合并回整行，保留每行首字在整句里的 UTF-16 偏移。
///
/// 依赖不变式：[TokenizationService.words] 是切分不是改写，按序拼回即原文。
List<({int startOffset, String text})> _indexedLineRows(List<String> words) {
  final String full = words.join();
  final List<({int startOffset, String text})> rows =
      <({int startOffset, String text})>[];
  int offset = 0;
  final List<String> parts = full.split('\n');
  for (int i = 0; i < parts.length; i++) {
    rows.add((startOffset: offset, text: parts[i]));
    offset += parts[i].length + 1;
  }
  return rows;
}

/// 单行整段塑形的可查词 Hook 台词行（BUG-1478 / BUG-6191 / BUG-6504）。
///
/// 整行放进单一 `Text.rich`，方向取自内容（[contentTextDirection]），连写脚本与
/// UAX#9 双向混排交由 HarfBuzz / SkParagraph 完整塑形；点击与鼠标悬停经
/// [RenderParagraph.getBoxesForSelection] 反查字素簇并回报精确 UTF-16 偏移与矩形。
class _TexthookerShapedRow extends StatefulWidget {
  const _TexthookerShapedRow({
    required this.text,
    required this.sourceOffset,
    required this.style,
    required this.anchorCharIndex,
    required this.anchorKey,
    required this.onTapChar,
  });

  final String text;
  final int sourceOffset;
  final TextStyle? style;
  final int? anchorCharIndex;
  final GlobalKey anchorKey;
  final void Function(int charIndex, Rect rect) onTapChar;

  @override
  State<_TexthookerShapedRow> createState() => _TexthookerShapedRowState();
}

class _TexthookerShapedRowState extends State<_TexthookerShapedRow> {
  final GlobalKey _paragraphKey = GlobalKey();
  int? _hoveredGrapheme;
  String _cachedText = '';
  List<GraphemeUtf16Range> _ranges = const <GraphemeUtf16Range>[];

  void _ensureRanges() {
    if (_cachedText == widget.text) return;
    _cachedText = widget.text;
    _ranges = graphemeUtf16Ranges(widget.text);
  }

  ({int index, RenderParagraph paragraph, Rect localRect})? _hitAt(
    Offset globalPosition,
  ) {
    _ensureRanges();
    final BuildContext? ctx = _paragraphKey.currentContext;
    if (ctx == null || _ranges.isEmpty) return null;
    final RenderParagraph? paragraph = findDescendantRenderParagraph(
      ctx.findRenderObject(),
    );
    if (paragraph == null || !paragraph.attached || !paragraph.hasSize) {
      return null;
    }
    final ({int index, Rect rect})? hit = hitParagraphGrapheme(
      paragraph,
      _ranges,
      paragraph.globalToLocal(globalPosition),
    );
    if (hit == null) return null;
    return (index: hit.index, paragraph: paragraph, localRect: hit.rect);
  }

  @override
  Widget build(BuildContext context) {
    _ensureRanges();
    final TextDirection direction = contentTextDirection(widget.text);
    final Color hoverColor = Theme.of(
      context,
    ).colorScheme.primary.withValues(alpha: 0.1);
    final int? hoverIndex = _hoveredGrapheme;
    final ShapedParagraphHighlightSpec? hoverSpec =
        hoverIndex != null && hoverIndex >= 0 && hoverIndex < _ranges.length
        ? ShapedParagraphHighlightSpec(
            utf16Start: _ranges[hoverIndex].start,
            utf16End: _ranges[hoverIndex].end,
            color: hoverColor,
            textDirection: direction,
            cornerRadius: 4,
          )
        : null;

    Widget content = Text(
      widget.text,
      key: _paragraphKey,
      style: widget.style,
      textDirection: direction,
      textAlign: TextAlign.start,
    );
    if (hoverSpec != null) {
      content = ShapedParagraphDecoration(hover: hoverSpec, child: content);
    }

    // 「新句自动查词」锚点落在这一行时，把 [anchorKey] 挂在代理渲染层上，帧后按
    // 目标字素簇的真实段落矩形定位弹卡。
    final int? anchorIndex = widget.anchorCharIndex;
    if (anchorIndex != null &&
        anchorIndex >= widget.sourceOffset &&
        anchorIndex < widget.sourceOffset + widget.text.length) {
      final int localOffset = anchorIndex - widget.sourceOffset;
      int anchorEnd = localOffset + 1;
      for (final GraphemeUtf16Range r in _ranges) {
        if (localOffset >= r.start && localOffset < r.end) {
          anchorEnd = r.end;
          break;
        }
      }
      content = _TexthookerAutoLookupAnchor(
        key: widget.anchorKey,
        utf16Start: localOffset,
        utf16End: anchorEnd,
        child: content,
      );
    }

    return ContentDirectionality(
      text: widget.text,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onHover: (PointerHoverEvent event) {
          final int? hit = _hitAt(event.position)?.index;
          if (hit != _hoveredGrapheme) {
            setState(() => _hoveredGrapheme = hit);
          }
        },
        onExit: (_) {
          if (_hoveredGrapheme != null) {
            setState(() => _hoveredGrapheme = null);
          }
        },
        // 文字框里没有字的地方（折行行尾、短排右侧）不收指针，单击落到外层台词卡片
        // 上选行 / 开行；收了再在回调里忽略，会赢下竞技场把卡片的点击吞掉。
        child: SubtitleGlyphHitArea(
          hitTestChar: (Offset globalPosition) =>
              _hitAt(globalPosition) != null,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (TapUpDetails details) {
              final ({int index, RenderParagraph paragraph, Rect localRect})?
              hit = _hitAt(details.globalPosition);
              if (hit == null) return;
              final GraphemeUtf16Range range = _ranges[hit.index];
              final Rect globalRect = MatrixUtils.transformRect(
                hit.paragraph.getTransformTo(null),
                hit.localRect,
              );
              widget.onTapChar(widget.sourceOffset + range.start, globalRect);
            },
            child: content,
          ),
        ),
      ),
    );
  }
}

/// 承载 `_autoLookupAnchorKey` 的纯布局代理，向 `_runAutoLookup` 暴露目标字素簇的
/// 真实全局矩形（与设计系统无关）。
class _TexthookerAutoLookupAnchor extends SingleChildRenderObjectWidget {
  const _TexthookerAutoLookupAnchor({
    required this.utf16Start,
    required this.utf16End,
    required super.child,
    super.key,
  });

  final int utf16Start;
  final int utf16End;

  @override
  _RenderTexthookerAutoLookupAnchor createRenderObject(BuildContext context) =>
      _RenderTexthookerAutoLookupAnchor(
        utf16Start: utf16Start,
        utf16End: utf16End,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTexthookerAutoLookupAnchor renderObject,
  ) {
    renderObject
      ..utf16Start = utf16Start
      ..utf16End = utf16End;
  }
}

class _RenderTexthookerAutoLookupAnchor extends RenderProxyBox {
  _RenderTexthookerAutoLookupAnchor({
    required this.utf16Start,
    required this.utf16End,
  });

  int utf16Start;
  int utf16End;

  Rect resolveGlobalRect() {
    final RenderParagraph? rp = findDescendantRenderParagraph(child);
    if (rp == null) return localToGlobal(Offset.zero) & size;
    final Rect r = paragraphRangeGlobalRect(rp, utf16Start, utf16End);
    return r.isEmpty ? (localToGlobal(Offset.zero) & size) : r;
  }
}

/// 列表头「特殊码」菜单的动作。
enum _HookCodeAction { paste, save, import, export }

/// 资源模式下尚未配上原件的行的「本句音轨」对话框（BUG-4206 审查）。
///
/// 这句没有任何资源字节，PCM 轨又与资源模式无关：只说明资源模式（与右侧面板
/// [GalTrackEmptyHint.resourceMode] 同一句）和这句当前状态（匹配中 / 无原件 …），
/// 不给试听键、不列 PCM 轨。
class GalResourceUnpairedLineTrackDialog extends StatelessWidget {
  const GalResourceUnpairedLineTrackDialog({required this.line, super.key});

  final TexthookerLineEntry line;

  @override
  Widget build(BuildContext context) {
    final bool notPaired =
        line.audioStatus == TexthookerLineAudioStatus.missing &&
        line.fallbackReason == kGalResourceNotPairedReason;
    return FushiSimpleDialog(
      title: Text(t.game_line_track_dialog_title),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
          child: Text(
            t.game_tracks_resource_mode_hint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        FushiListItem(
          leading: FushiIcon(
            notPaired ? FushiIcons.volumeOff : FushiIcons.pending,
          ),
          title: Text(texthookerLineAudioSummary(line)),
          subtitle: notPaired ? Text(t.game_line_audio_not_paired_hint) : null,
          subtitleMaxLines: 4,
        ),
      ],
    );
  }
}

/// 粘贴 Hook Code 弹窗。返回 null = 取消；否则返回原文（规范化由调用方做）。
///
/// BUG-4221：两个输入框的控制器归本 State 持有、路由移除时才释放；调用方在
/// `await showAppDialog` 返回后立刻释放会撞上关窗动画里输入框的重建。
class _HookCodePasteDialog extends StatefulWidget {
  const _HookCodePasteDialog({required this.initialLabel});

  final String initialLabel;

  @override
  State<_HookCodePasteDialog> createState() => _HookCodePasteDialogState();
}

class _HookCodePasteDialogState extends State<_HookCodePasteDialog> {
  final TextEditingController _codeController = TextEditingController();
  late final TextEditingController _labelController = TextEditingController(
    text: widget.initialLabel,
  );

  @override
  void dispose() {
    _codeController.dispose();
    _labelController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FushiDialogFrame(
      maxWidth: 480,
      // 只滚正文，保存按钮始终在视野里。
      scrollable: false,
      child: FushiModalSheetFrame(
        title: t.game_hook_code_paste_title,
        scrollable: true,
        body: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(t.game_hook_code_paste_body),
              const SizedBox(height: 12),
              SettingsFieldGroup(
                bottomSpacing: 0,
                fields: <Widget>[
                  FushiTextFieldControl(
                    controller: _codeController,
                    autofocus: true,
                    maxLines: 2,
                    minLines: 1,
                    decoration: InputDecoration(
                      labelText: t.game_workbench_hook_code,
                      hintText: t.game_hook_code_paste_hint,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  FushiTextFieldControl(
                    controller: _labelController,
                    decoration: InputDecoration(
                      labelText: t.game_hook_code_label,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        footer: Align(
          alignment: Alignment.centerRight,
          child: FushiFilledButton(
            onPressed: () => Navigator.pop(context, (
              code: _codeController.text,
              label: _labelController.text,
            )),
            child: Text(t.dialog_save),
          ),
        ),
      ),
    );
  }
}

/// OCR 泵健康状况 → 状态卡提示；正常为 null。
String? _ocrIssueText(GalOcrSourceIssue issue) => switch (issue) {
  GalOcrSourceIssue.none => null,
  GalOcrSourceIssue.captureFailed => t.game_ocr_issue_capture_failed,
  GalOcrSourceIssue.recognizeFailed => t.game_ocr_issue_recognize_failed,
  GalOcrSourceIssue.recognizerUnavailable => t.game_ocr_issue_unavailable,
};

/// 健康检查行首图标色（就绪 / 未就绪）。
@immutable
final class _HealthGlyphStyle implements FushiSkinStyle {
  const _HealthGlyphStyle({required this.ready, required this.pending});

  final Color ready;
  final Color pending;

  Color of({required bool ready}) => ready ? this.ready : pending;
}

/// 实时台词计数签的底与字色。
@immutable
final class _CountBadgeStyle implements FushiSkinStyle {
  const _CountBadgeStyle({required this.fill, required this.ink});

  final Color? fill;
  final Color ink;
}
