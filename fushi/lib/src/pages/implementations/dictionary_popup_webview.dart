import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show FlutterView;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_anki/fushi_anki.dart'
    show
        AnkiNoteHandle,
        AnkiOpenWordOutcome,
        MineOutcome,
        MineResult,
        MiningRequestOverrides;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/mining/mining_destination.dart'
    show PairedHostDestination;
import 'package:fushi/src/lookup/popup_jump/popup_jump_controller.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_state.dart';
import 'package:fushi/src/lookup/popup_nav_options.dart';
import 'package:fushi/src/anki/anki_view_model.dart'
    show
        AnkiUiState,
        ankiRepositoryChainLabel,
        ankiRepositoryProvider,
        ankiViewModelProvider;
import 'package:fushi/src/anki/mine_failure_notice.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart'
    show AdvancedMiningSubmission;
import 'package:fushi/src/anki/mined_state_signal.dart';
import 'package:fushi/src/focus/native_surface_focus_arbiter.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/dictionary/dict_script_storage.dart';
import 'package:fushi/src/diagnostics/lookup_perf_trace.dart';
import 'package:fushi/src/diagnostics/video_diag_log.dart';
import 'package:fushi/src/anki/anki_mined_card_action_sheet.dart'
    show kMinedCardButtonLabelField;
import 'package:fushi/src/mining/mine_settlement.dart';
import 'package:fushi/src/mining/popup_mining_decks.dart';
import 'package:fushi/src/mining/popup_mining_scheme_summary.dart'
    show popupMiningSchemeDecksBridgeReply;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/popup_header_buttons.dart'
    show PopupHeaderButton, kPopupTocSearchFeatureEnabled;
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/pages/implementations/confirm_mine_round_trip.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_presentation.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_chrome.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart'
    show
        DictionaryPopupShortcutRouting,
        dictionaryPopupRealmHooks,
        kPopupSearchingPlaceholderResult;
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart'
    show SentenceContextCounts, kNoSentenceContext;
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_mining_target.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_queued_overwrite.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_realm.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_resource_source.dart';
import 'package:fushi/src/pages/implementations/dictionary_webview_media.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_clip.dart'
    show CrossAppAudioSnapshot;
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_preview.dart'
    show crossAppAudioAvailableReply, crossAppAudioPreviewReply;
import 'package:fushi/src/pages/implementations/popup_settings_injection.dart';
import 'package:fushi/src/reader/custom_font_file_serving.dart'
    show enabledFontFilePaths;
import 'package:fushi/src/platform/selection_external_actions.dart';
import 'package:fushi/src/reader/dictionary_font_css.dart';
import 'package:fushi/src/reader/popup_swipe_close_script.dart';
import 'package:fushi/src/reader/reader_caret_scripts.dart';
import 'package:fushi/src/reader/reader_settings.dart' show ReaderSettings;
import 'package:fushi/src/reader/reader_selection_scripts.dart';
import 'package:fushi/src/shortcuts/input_binding.dart' show activeModifierKeys;
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show kReaderWebViewCreationFailedSentinel;
import 'package:fushi/src/srs/lookup_event_recorder.dart';
import 'package:fushi/src/srs/srs_app_host.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/reader_space_override.dart'
    show desktopShouldHandleCopyGesture;
import 'package:fushi/src/utils/misc/dictionary_external_link.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/srs/kanji_stroke_library.dart' show popupKanjiStrokes;
import 'package:fushi/src/lookup/popup_js_error_log.dart';
import 'package:fushi/src/lookup/lookup_audio_playback.dart';
import 'package:fushi/src/utils/misc/webview_scroll_notification_bridge.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/webview/webview_content_gestures.dart';
import 'package:fushi/src/webview/webview_death_guard.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/webview_asset_url.dart';
import 'package:fushi/src/profile/profile_view_model.dart'
    show ProfileUiState, profileViewModelProvider;
import 'package:fushi/src/utils/popup_theme_css.dart';
import 'package:fushi/src/webview/webview_keyboard_focus.dart';
import 'package:fushi/src/webview/webview_menu_dismiss_bridge.dart';
import 'package:fushi/src/webview/webview_new_window.dart';
import 'package:fushi/src/webview/webview_resource_response.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

export 'package:fushi/src/pages/implementations/dictionary_popup_queued_overwrite.dart'
    show QueuedOverwriteReply, QueuedOverwriteSettled;

/// TODO-426：查词弹窗的句子上下文加减句（「⋯」菜单里原句下面的「上 N 句 / 下 N 句」）按用户
/// 要求暂时移除。这里只切断 UI 入口：为 false 时注入的 `window.sentenceDraftEnabled` 恒 false，
/// 菜单不画加减句与清空按钮（80-entry-head.js 的 `__fushiMoreHasContext`）。后端链路
/// （[MiningSentenceDraft]、reader / video 的 `onSetSentenceContextToDraft`、制卡时合并）原样
/// 保留，草稿恒空时退化为「只制当前句」。
///
/// 恢复：把本常量改成 true，回调链、JS 处理器、i18n 注入都还在。
const bool kSentenceContextPickerEnabled = false;

/// 弹窗 popup.js **自己接管右键（contextmenu）** 的元素——Windows 宿主右键菜单
/// （[DictionaryPopupWebViewState] 的搜索 / 复制 showMenu）命中它们时必须让位，否则两张
/// 菜单叠在一起、宿主那张还抢在前面（反馈 3UHYaFPP8g：右键已制卡 ✓ 弹出的是「搜索 /
/// 复制」而不是覆写 / 查看选择单）。与 popup.js 的 contextmenu 处理器一一对应：
///   - `.audio-button` / `.fushi-audio-menu`：`bindAudioSourceMenuTriggers`（手势走共享的
///     `bindPopupSecondaryActionTriggers`）弹选源菜单，
///     菜单本身吞 contextmenu；
///   - 已制卡的 `.mine-button` 与制卡方案按钮 `.mine-scheme-button`（拍板台 b1JDe8McbS，
///     每颗都是同一个 `buildMineButton` 造的）：`bindMinedCardManageTriggers` 只在
///     `data-mined === '1' && data-mining !== '1'` 时拦截，选择器按同一判据收窄；
///   - 未制卡的 `.mine-button`：制卡菜单（牌组 / 方案 / 高级制卡）有东西可列时 popup.js 标
///     `data-mine-menu`，没有就不拦、宿主菜单照常。
/// popup.js 新增自管右键的元素时同步这里。
const String kPopupOwnedContextMenuSelector =
    '.audio-button, .fushi-audio-menu, '
    '.mine-button[data-mined="1"]:not([data-mining="1"]), '
    '.mine-button[data-mine-menu="1"]:not([data-mining="1"]), '
    '.mine-scheme-button[data-mined="1"]:not([data-mining="1"])';

/// 在 WebView 视口 CSS px 坐标 ([dx], [dy]) 处做命中测试的脚本：命中
/// [kPopupOwnedContextMenuSelector] 任一元素（或其后代）返回 true。
@visibleForTesting
String popupOwnedContextMenuHitTestJs(double dx, double dy) =>
    '(function(){var e=document.elementFromPoint('
    '${dx.toStringAsFixed(1)},${dy.toStringAsFixed(1)});'
    'return !!(e&&e.closest&&e.closest('
    '${jsonEncode(kPopupOwnedContextMenuSelector)}));'
    '})()';

/// BUG-2790 根因修复（Android）：查词 WebView 是否走老式 Hybrid Composition。
///
/// app 外查词窗（`:popup` 进程，`popupMain`）的引擎缓存在 `FlutterEngineCache` 里、关窗
/// 只 detach 不销毁。HC 平台视图一出现，引擎就把 raster 线程并进 platform 线程，GL 上下文
/// 在 platform 线程上 make current；detach 时 `Rasterizer::Teardown` 先 reset surface，
/// Impeller 的 `~GPUSurfaceGLImpeller` 不像 Skia 那样清当前上下文，上下文永远挂在 platform
/// 线程上，下一个 Activity 挂回热引擎后每帧 `EGL_BAD_ACCESS`（flutter#174495）。
/// Texture Layer Hybrid Composition（`useHybridComposition: false`）不合并线程，这条路径
/// 根本不出现——热引擎里的查词 WebView 一律走它（`popupMain` 置 false）。主进程的引擎
/// 从不 detach / 复挂，保持原有 HC 行为。之前的兼容层是 `:popup` 引擎单独关 Impeller；
/// 全线 Impeller 后（2026-10-24 拍板，不留 Skia 回退）改为这里。
bool dictionaryPopupWebViewUsesHybridComposition = true;

/// P1-B（2026-10-20）：in-app 弹窗能否让页面经宿主资源拦截器 `fetch` 词条 JSON。
///
/// 与 [kInAppPopupFontUrlSupported]（字体 URL 投递）是**同一种能力**：页面向
/// 宿主虚拟主机发子资源请求、宿主把字节交回去，且页面合法拿得到响应体——
///   - Android：`shouldInterceptRequest` 接住包括 `fetch` 在内的所有请求，响应带
///     `Access-Control-Allow-Origin`（文档是 file:// / opaque origin，跨源要它）；
///   - Windows：fork 的 `WebResourceRequested` 以 `CONTEXT_ALL` 注册，`fetch` 同样
///     进拦截器，响应头照灌；
///   - iOS / macOS：文档本身由 `fushi-popup://` 供，词条 URL 同 scheme 同 host，同源
///     请求不需要 CORS（`CustomSchemeResponse` 也带不了头）。响应是非 HTTP 的
///     `URLResponse`，`fetch` 看到的 status 恒为 0——页面侧按正文判成败
///     （[buildPopupFetchedEntriesJs]，BUG-4956）；
///   - Linux（WPE）：两者都不具备，继续字面量投递。
/// 运行时若某个 WebView 取回失败（`popupEntriesFetchFailed`），该 WebView 退回字面量
/// 并记错误日志，见 [DictionaryPopupWebViewState]。
bool get kPopupEntriesFetchSupported => kInAppPopupFontUrlSupported;

/// 词条投递 URL 前缀：与字体同一套虚拟主机，iOS / macOS 用文档自己的 scheme（同源）。
String get kPopupEntriesUrlPrefix => kPopupDocumentServedViaCustomScheme
    ? '$kPopupDocumentScheme://${ReaderFushiSource.kHost}/popup-entries/'
    : 'https://${ReaderFushiSource.kHost}/popup-entries/';

/// 仅在 Dart 侧携带交接句柄。序列化、普通「+」与方案字段不受影响。
class AdvancedMineFields extends MapView<String, String> {
  AdvancedMineFields(super.map, this.handoff);
  final AdvancedMiningSubmission handoff;

  /// 「新增为重复卡」会复制字段，仍须使用同一份媒体和句子快照。
  static Map<String, String> preserve(
    Map<String, String> original,
    Map<String, String> copy,
  ) => original is AdvancedMineFields
      ? AdvancedMineFields(copy, original.handoff)
      : copy;

  /// 提交那一刻冻结的宿主输入（高级制卡 = 按下「制卡」，一键「+」= 点下「+」）；不经弹窗提交的
  /// 制卡（没有提交对象）为 null，由宿主当场现取。
  static T? inputsOf<T extends Object>(Map<String, String> fields) =>
      switch (fields) {
        AdvancedMineFields(
          handoff: AdvancedMiningSubmission(:final T inputs),
        ) =>
          inputs,
        _ => null,
      };

  /// 宿主此刻的句子草稿还属于这一笔（期间没查别的词、没再开窗），可以随它清空。
  static bool ownsDraft(Map<String, String> fields) =>
      fields is! AdvancedMineFields || fields.handoff.isCurrent();
}

class _ExpiredConfirmation implements Exception {
  const _ExpiredConfirmation();
}

/// 在路上的一次提交，由 [DictionaryPopupWebViewState] 持有：「高级制卡」的确认回点，或点下
/// 一键「+」。后者从点下到内容送达隔着查重与取音，其间弹窗可以关掉、换词或停驻——宿主出口、
/// 查词身份与制卡输入都在点下那一刻定在这里。
class _ConfirmRequest {
  _ConfirmRequest.confirm(
    ConfirmMineRoundTrip this.trip,
    this.releaseWhenConsumed,
    this.overrides,
    this.audio,
    this.handoff, {
    required this.prepareFields,
  }) : run = null,
       host = null,
       fields = const <String, String>{},
       foreignResult = null;

  _ConfirmRequest.tap({
    required _MineRun this.run,
    required AppPopupBridgeHost this.host,
    required this.handoff,
    required this.fields,
    required bool this.foreignResult,
  }) : trip = null,
       releaseWhenConsumed = false,
       overrides = null,
       audio = null,
       prepareFields = null;

  /// 「高级制卡」确认的往返；一键「+」没有窗口在等它，为 null。
  final ConfirmMineRoundTrip? trip;
  final bool releaseWhenConsumed;
  final MiningRequestOverrides? overrides;
  final String? audio;
  final AdvancedMiningSubmission? handoff;

  /// 宿主按层补字段的函数，确认那一刻取定；一键「+」的已在 [run] 里。
  final PrepareMineFields? prepareFields;

  /// 一键「+」：点下那一刻取定的宿主出口与查词身份。
  final _MineRun? run;

  /// 一键「+」：点下时这一层接着的宿主。走完之前页面按它的制卡能力走
  /// （[_DeliveringPopupBridgeHost]）。
  final AppPopupBridgeHost? host;

  /// 一键「+」：内容迟迟不来时收尾的定时器（[kMineDeliveryTimeout]）。
  MineDeliveryDeadline? deadline;

  /// 一键「+」：是哪个词（`expression` / `reading`）。
  final Map<String, String> fields;

  /// 一键「+」：点下时结果是不是来自别的设备（本机没有那部词典的媒体）。
  final bool? foreignResult;

  /// 内容已经交到宿主手上；此后弹窗文档还在不在都不影响这张卡。
  bool claimed = false;

  /// 弹窗提前收起时交给查词事件的结局（见 [MinePopupResult.queuedLanding]）。
  final Completer<MinePopupResult> landing = Completer<MinePopupResult>();

  void settle(FutureOr<MinePopupResult> result) {
    if (!landing.isCompleted) landing.complete(result);
  }

  /// 已经为这一笔说过「制卡中」。
  bool announced = false;

  void hostStarted() {
    if (releaseWhenConsumed) {
      trip?.markPayloadConsumed();
    } else {
      trip?.markHostEntered();
    }
  }
}

/// 有「+」还没走完时，这一层向页面申报的能力：此刻挂着的宿主，加上点下那一刻的制卡能力。
///
/// 提交之后弹窗可能已经停驻，挂的是什么都不接的空壳；照空壳申报，页面正要送的覆盖、查重、
/// 已制卡操作就会在 JS 那头被当成「宿主没有这根桥」直接丢掉。桥的实现本来就按点下时的宿主走
/// （[_MineRun]），申报跟它用同一个来源。
final class _DeliveringPopupBridgeHost implements PopupBridgeHost {
  const _DeliveringPopupBridgeHost(this.current, this.atTap);

  final PopupBridgeHost current;
  final List<PopupBridgeHost> atTap;

  @override
  bool supports(PopupBridge bridge) =>
      current.supports(bridge) ||
      (bridge.group == PopupBridgeGroup.mining &&
          atTap.any((PopupBridgeHost h) => h.supports(bridge)));
}

/// 一次制卡此刻要走的宿主出口，与「发起它的那次查词还在不在屏上」。
typedef _MineRun = ({PopupMiningBridge? mining, MineOriginOnScreen onScreen});

/// 宿主把一次制卡的字段补齐（例句……）；用到的页面状态在取得它的那一刻就定下了。
typedef PrepareMineFields =
    Map<String, String> Function(Map<String, String> fields);

/// TODO-270 D：制卡（mineEntry）回传给弹窗 JS 的结构化结果。
///
/// [ankiConnect] 沿用旧的 `Future<bool>` 字段名，但现在作为「制卡成功，可立即
/// 刷新 Anki 真实状态」信号；false 表示失败/重复/未配置/不确定，popup.js 不再安排
/// 延时 duplicateCheck 把失败后验改成成功。[note] 带回后端的笔记句柄（note id + 收藏，
/// 拍板台 pr5240a），供 popup.js 把刚制的这张标记为「最新可改」第三态，再点 ✓ 时把
/// 整个句柄（`noteId` + `noteCollection`）原样送回 `updateEntry` 覆盖而非新建——宿主按
/// 收藏比对，切换过 Anki 应用 / profile 的旧句柄被拒绝。失败/重复/未配置时为 `null`。
///
/// 没有「空结果」：每个构造都说清了结局。没被收下的只有三种——[MinePopupResult.failed]（必带
/// 原因，由弹窗或 [MineFailureNotice] 说一次）、[MinePopupResult.told]（宿主自己已经说过）、
/// [MinePopupResult.cancelled]（用户自己放弃）。漏说原因的写法编不过，卡就不会悄悄没了。
class MinePopupResult {
  /// 卡已经落进 Anki（或覆盖好了）；[note] 是后端回的句柄，没回为 null。
  const MinePopupResult.success({this.note})
    : ankiConnect = true,
      duplicate = false,
      queued = false,
      cancelled = false,
      hostReported = false,
      message = null,
      landed = null;

  /// 没被收下，而原因宿主**已经自己提示过**（OSD / toast / 页面上的结果行）：弹窗不再说第二遍。
  ///
  /// [duplicate] 见同名字段。页面可能已经不在、提示没说出口的，不是这一种，用
  /// [MinePopupResult.failed]。
  const MinePopupResult.told({this.duplicate = false})
    : ankiConnect = false,
      note = null,
      queued = false,
      cancelled = false,
      hostReported = true,
      message = null,
      landed = null;

  /// 制卡请求已接下、在后台进行（在线视频：抽媒体要时间，弹窗不陪着等）。
  ///
  /// 弹窗把按钮画成「已加入」✓（popup.js `result.queued` 分支，网页播放器队列早就在用），
  /// 不回查 Anki、也不把它当成功记「最新可改」——那张卡此刻还不存在。真实结局由宿主
  /// 在后台完成时用 OSD 报告。
  ///
  /// 宿主手里有这次后台写入的结局时用 [MinePopupResult.queuedLanding]。
  const MinePopupResult.queued()
    : ankiConnect = false,
      note = null,
      duplicate = false,
      queued = true,
      cancelled = false,
      hostReported = false,
      message = null,
      landed = null;

  /// 同 [MinePopupResult.queued]，并交出这次后台写入的结局 [landing]（查词事件据此把落地的卡关联到发起它的那次
  /// 查词，见 [lookupMinedCard]；不进 popup.js 回包）。
  ///
  /// [landed] 的契约在这里收成一处：**永不以错误完成**，失败也是一个结果（[accepted] 为 false 的
  /// [MinePopupResult]）。[landing] 出错（后台任务抛错、落地收尾抛错）时映射成失败结果；错误本身由宿主自己那条
  /// 链报告与重试（视频车道 `_trackBackgroundMine`，SRS 车道的后台写入本来就不抛），不靠 [landed] 的监听者。
  /// 这样从 [landed] 派生出的 future（[lookupMinedCard] 的句柄）无论有没有人等，都不会成为未处理的异步错误。
  MinePopupResult.queuedLanding(Future<MinePopupResult> landing)
    : ankiConnect = false,
      note = null,
      duplicate = false,
      queued = true,
      cancelled = false,
      hostReported = false,
      message = null,
      landed = landing.then<MinePopupResult>(
        (MinePopupResult r) => r,
        onError: (Object _, StackTrace _) => const MinePopupResult.told(),
      );

  /// 用户自己放弃了这次制卡（截屏识字「制卡时框选」页点了「×」，拍板 EuOLprw_dV）。
  ///
  /// 不是失败：popup.js 把按钮放回可点的「+」，不说「制卡失败」、不回查 Anki。
  const MinePopupResult.cancelled()
    : ankiConnect = false,
      note = null,
      duplicate = false,
      queued = false,
      cancelled = true,
      hostReported = false,
      message = null,
      landed = null;

  /// 一次**被收下**的制卡结果（成功，或进了待发制卡队列）。
  ///
  /// 进了队列的卡此刻还不在 Anki 里：必须走 [MinePopupResult.queued]（画 ✓、不回查
  /// Anki）。若按成功返回 `ankiConnect:true`，popup.js 会去问 Anki 查重、查不到就把
  /// 按钮翻回「+」，诱导用户再制一张。判据只在这里。
  factory MinePopupResult.mined(MineOutcome outcome) {
    if (outcome.result != MineResult.queued) {
      return MinePopupResult.success(note: outcome.note);
    }
    final Future<MineOutcome>? landed = outcome.landed;
    if (landed == null) return const MinePopupResult.queued();
    return MinePopupResult.queuedLanding(
      landed.then(
        (MineOutcome o) => o.result == MineResult.success
            ? MinePopupResult.mined(o)
            : MinePopupResult.failed(
                o,
                message: describeMineOutcome(o).message,
              ),
      ),
    );
  }

  /// BUG-1915：一次**未成功**的制卡结果。
  ///
  /// 此前所有失败结局（重复 / 未配置 / 出错 / addNote 响应丢失）都被压成同一个
  /// 空结果，弹窗只能看到 `ankiConnect:false`，于是它无法区分
  /// 「Anki 明说这张卡已经在库里」和「这次 addNote 的结果根本不知道」。
  ///
  /// 两者该走相反的动作：
  ///   * [MineResult.duplicate] 是**确定已知**的状态——Anki 查过了，卡就在那儿。
  ///     弹窗应当立刻按真实状态把按钮重画成已制卡 ✓，否则就会出现「toast 说重复、
  ///     按钮说可制卡」两个互相打架的说法。
  ///   * 其余失败（尤其 addNote 送达但响应丢失的 commit-unknown）结果未知，必须
  ///     维持 TODO-448 定的「不重画」——把未知结局粉饰成成功比不刷新更糟。
  ///
  /// 这个工厂是**唯一**的失败构造入口：8 个制卡表面（弹窗 mixin / 漫画 / 阅读器
  /// 正文与覆写 / PDF / texthooker / 视频页 / gal 浮窗）此前各自散写
  /// `MinePopupResult(duplicate: outcome.result == MineResult.duplicate)`，
  /// 漏一处就是漏一个用户可见的表面——用户实报的正是被漏掉的视频页。
  ///
  /// [message] 是给用户看的失败原因（`describeMineOutcome(...).message`，已本地化），
  /// 弹窗在制卡按钮旁就地显示它，弹窗已不在就由 [MineFailureNotice.settle] 提示。必传：
  /// 内容已经交给宿主，这里不说就没有别人会说。
  MinePopupResult.failed(MineOutcome outcome, {required String message})
    : message = message.isEmpty ? t.card_export_failed : message,
      ankiConnect = false,
      note = null,
      duplicate = outcome.result == MineResult.duplicate,
      queued = false,
      cancelled = false,
      hostReported = false,
      landed = null;

  /// 后端还没给出结局就出错的一次失败（抛异常、前提不满足）。[cause] 是能给用户看的细节，
  /// 没有就只说「导出卡片失败」。
  MinePopupResult.error([Object? cause])
    : this.failed(
        const MineOutcome(MineResult.error),
        message: cause == null
            ? t.card_export_failed
            : t.card_export_failed_detail(reason: '$cause'),
      );

  /// 旧 `isAnkiConnect` 语义：true 表示制卡后可同步刷新 ✓ 状态。
  final bool ankiConnect;

  /// 后端返回的笔记句柄；仅成功制卡且后端回了句柄时非空。
  final AnkiNoteHandle? note;

  /// BUG-1908 / BUG-1915：这次失败是不是**因为 Anki 里已经有这张卡**
  /// （[MineResult.duplicate]，见 [MinePopupResult.failed]）。
  ///
  /// [ankiConnect] 一位布尔把「重复」和「没配置 / 字段对不上 / 连接断了」压成同一个
  /// false，弹窗只能猜。TODO-448 又（正确地）禁止弹窗在失败后回查 Anki 把按钮翻成 ✓
  /// ——「先失败后成功」正是那次的用户投诉。于是 duplicate 被迫画成「可制卡 ＋」，
  /// 但那张卡**确定**在 Anki 里，↗「在 Anki 中打开」还会跟着藏起来。
  ///
  /// 这一位把宿主手里的确定事实直接送到弹窗：不是猜、也不是回查，是同一条 reply 里的
  /// 权威答复。仅重复时为真。
  final bool duplicate;

  /// 见 [MinePopupResult.queued]。
  final bool queued;

  /// 见 [MinePopupResult.cancelled]。
  final bool cancelled;

  /// 见 [MinePopupResult.told]。
  final bool hostReported;

  /// 见 [MinePopupResult.queuedLanding]：后台写入的结局（没有为 null）；永不以错误完成。
  final Future<MinePopupResult>? landed;

  /// 失败原因（仅 [MinePopupResult.failed] 非空），见那里。
  ///
  /// 弹窗发起的制卡，失败**只在弹窗里**说一次（宿主只在被收下时弹 toast）：此前
  /// 宿主另弹一条 Flutter toast、弹窗再冒一个不带原因的「导出卡片失败。」，同一次失败
  /// 报两遍；iOS 上那条 toast 还落在底部停靠的弹窗上，被弹窗边缘裁掉半截（用户
  /// 2026-10-21 截图）。
  final String? message;

  /// 序列化成 JS 可读的 Map（经 inappwebview callHandler 回传）。
  Map<String, Object?> toJson() => <String, Object?>{
    'ankiConnect': ankiConnect,
    // 句柄两半成对出去：popup.js 原样存、原样送回（`noteId` + `noteCollection`）。
    'noteId': note?.noteId,
    if (note?.collection != null)
      AnkiNoteHandle.collectionKey: note!.collection,
    // 只在为真时带上：popup.js 的 `reply.duplicate === true` 对缺字段与 false
    // 同解，省一个恒 false 的字段；守卫 popup_mine_failure_hint_test 逐字钉这行。
    if (duplicate) 'duplicate': true,
    if (queued) 'queued': true,
    if (cancelled) 'cancelled': true,
    if (hostReported) MineFailureNotice.hostReportedKey: true,
    if (message != null && message!.isNotEmpty) 'message': message,
  };

  /// 这次制卡被收下了：成功落卡（[MinePopupResult.mined] 恒带 `ankiConnect: true`，
  /// AnkiDroid 也一样），或进了待发队列（[queued]）。失败 / 重复 / 未知结局都不算。
  bool get accepted => ankiConnect || queued;

  /// 本地复习库只认自己发出的 UUID 数字映射。外部收藏与未知收藏的同号笔记
  /// 不能作为本地卡片关联依据，查词本身仍照常记录。
  int? get _reviewLookupHandle {
    final AnkiNoteHandle? handle = note;
    if (!ankiConnect ||
        handle == null ||
        handle.collection != AnkiNoteHandle.fushiReviewCollection) {
      return null;
    }
    return handle.noteId;
  }

  /// 这次收下的卡交给查词事件（[LookupEventSessionSet.noteMined]）的形状：同步落卡带回包句柄，后台写入
  /// 带落地后的句柄。没被收下时为 null。[fields] 是这次制卡的字段（`expression` / `reading`）。
  LookupMinedCard? lookupMinedCard(Map<String, String> fields) {
    if (!accepted) return null;
    final Future<MinePopupResult>? pending = landed;
    return LookupMinedCard(
      headword: fields['expression'] ?? '',
      reading: fields['reading'] ?? '',
      noteHandle: _reviewLookupHandle,
      landedNoteHandle: pending?.then(
        (MinePopupResult r) => r._reviewLookupHandle,
      ),
    );
  }
}

/// TODO-896 症状②：Windows 桌面右键 Flutter 上下文菜单的动作枚举（替代被禁用的
/// WebView2 原生菜单）。两项：查词（平移自原 WebView2 自定义项）+ 复制（自补，BUG-402）。
enum _PopupContextMenuAction { search, copy }

/// BUG-1651：选择可信的 WebView 视口高度。
///
/// BUG-2640：**优先用 Flutter 布局高度** [layoutHeight]。宿主的自适应公式
/// `当前外壳高 + 内容高 − 视口高` 里，「当前外壳高」是 Flutter 布局值，视口高必须与它
/// 同源，结果才是幂等的 `顶栏高 + 内容高`。JS `window.innerHeight` 是量化后的整数：
/// Windows fork 先把逻辑尺寸截断成整数（`custom_platform_view.cc` 的 setSize），125%
/// 缩放下物理像素再截一次（165×1.25=206.25→206 → 164.8 CSS px），盒高的小数部分被整体
/// 抹掉。拿它去减带小数的外壳高，每轮都恰好差 ±1 px、越过宿主 `<1` 去抖门，热槽弹窗
/// 就在 164.967/165.967 两个高度间永久振荡：每次都触发 native setSize → WGC 帧池重建，
/// 视频窗口模式卡顿、切全屏整个 UI 卡死。100% 缩放下量化恰好对齐，所以看不出来。
///
/// JS 值只在布局尚不可用时兜底；macOS 离屏 runner / 原生视图尚未挂到 CGWindow 时 JS
/// 会报 0。两边都无效才返回 null，让宿主保持当前尺寸。
double? resolvePopupViewportHeight({
  required double? reportedHeight,
  required double? layoutHeight,
}) {
  if (layoutHeight != null && layoutHeight.isFinite && layoutHeight > 0) {
    return layoutHeight;
  }
  if (reportedHeight != null && reportedHeight.isFinite && reportedHeight > 0) {
    return reportedHeight;
  }
  return null;
}

/// BUG-1868：字体 URL 拦截器（`/dictfonts/`）的**条目**白名单——当前真正启用在词典
/// 字体里的那几个文件的规范化绝对路径。
///
/// 光有目录白名单不够：`custom_fonts/` 里常年躺着历次导入的一堆字体文件，而注入的
/// CSS 是可被内容影响的，所以只放行「此刻确实启用了的路径」，把可读集合收敛到最小。
///
/// 两条判据都必须与注入侧同源，否则就是哑失败：
///   * **设置从哪来**：走 [ReaderFushiSource.resolveEffectiveReaderSettings]。直接读
///     `ReaderFushiSource.readerSettings` 在 Android 独立 `:popup` 进程恒为 null，
///     于是注入侧照常产出 `https://fushi.local/dictfonts/...` 的 CSS、拦截器却拿到空
///     白名单，每条字体请求都 403 → 词典字体在 app 外查词时静默失效。
///   * **哪些条目算数**：用 [DictionaryFontCss.isEntryEnabled]，与产 CSS 的
///     `DictionaryFontCss.build` 同一个谓词。少过滤一次 `enabled`，被用户停用的字体
///     文件仍可经 `/dictfonts/` 读出。
///
/// 顶层函数而不是 State 私有方法：这是唯一能被测试**直接**调到的真实取值路径，
/// 而这条回归当初正是因为所有用例都手工构造白名单才零成本溜过去的。
///
/// 偏好没装载就抛（查词界面只在初始化完成后出现），不当成「没有配置任何字体」。
Set<String> configuredDictionaryFontPaths(AppModel appModel) {
  final ReaderSettings settings =
      ReaderFushiSource.resolveEffectiveReaderSettings(appModel);
  // 弹窗里界面文案节点用软件界面字体（appUi 目标），其 @font-face 走同一个 `/dictfonts/`
  // 拦截器，所以白名单要并上这一份（注入侧见 popup_settings_injection 的 uiCss）。
  return <String>{
    ...enabledDictionaryFontPaths(settings.dictionaryFonts),
    ...enabledDictionaryFontPaths(settings.appUiFonts),
  };
}

/// 词典字体列表里**启用中**条目的规范化路径（[configuredDictionaryFontPaths] 与浏览器
/// 扩展所选配置的视图共用这一份判据）。
Set<String> enabledDictionaryFontPaths(List<Map<String, dynamic>> fonts) =>
    enabledFontFilePaths(fonts);

/// 「高级制卡」确认往返回点出来的制卡 fields 在交宿主前要并进的两样选择：
///
/// * [wordAudioUrl]：单词音频就是 fields 的 `audio`（popup.js 自己取的那条）。
///   null = 不改；空串 = 不要（清空）；其余 = 换成这条 URL。原地换掉后下游各车道
///   （本机、互联转发、待发队列）按原样处理，不必认识新字段。
/// * [overrides]：对话框里的其余调整，经 [MiningRequestOverrides.attach] 附上。
///
/// 纯函数、不读 State：`mineEntry` / `updateEntry` / `queueOverwrite` /
/// `minedCardAction` 四个桥 handler 经 [DictionaryPopupWebViewState] 的
/// `_withConfirmMineOverrides` 共用这一处，测试直接调它验合并规则。
Map<String, String> applyConfirmMineChoices(
  Map<String, String> fields, {
  MiningRequestOverrides? overrides,
  String? wordAudioUrl,
}) {
  Map<String, String> out = fields;
  if (wordAudioUrl != null) {
    out = <String, String>{...out, 'audio': wordAudioUrl};
  }
  if (overrides == null) return out;
  return MiningRequestOverrides.attach(out, overrides);
}

/// 词条「高级制卡」按钮的宿主回调。
///
/// * [entryIndex]：该词条在 `:scope > .entry` 里的稳定 DOM 序，确认时
///   [DictionaryPopupWebViewState.mineEntryByIndex] 按它精确回点同一颗「+」。
/// * [matched]：查到的词在句中的表现形（对话框里当前句高亮用）。
/// * [expression]：词条原形（对话框标题行用；老 popup.js 不传时为空串）。
/// * [wordAudio]：单词音频分区的请求——popup.js 用 `wordAudioRequestOf(entry)` 构造、
///   宿主用 [WordAudioRequest.fromJson] 解析（BUG-5946），与 ♪ 同一组音源、同一个 TTS
///   兜底口径（含词条的词典）。
/// * [slot]：从哪颗制卡按钮进来的（一键「+」= [kPopupMineSlot]；绑了方案的按钮是它的槽位名），
///   对话框以那套方案为默认值，确认时回点同一颗。
typedef OpenAdvancedMiningCallback =
    Future<void> Function(
      int entryIndex,
      String matched,
      String expression,
      WordAudioRequest wordAudio,
      String slot,
    );

/// 一键「+」的槽位名（popup.js `fushiPopupMineEntryByIndex` 的默认 `slot`）。
const String kPopupMineSlot = 'mine';

/// 查词弹窗 / 结果区 WebView 里「选中了一段文本要查」的回调。
///
/// [rubySpans]：被点文本上来源自带的振假名（释义里的 ruby，`textSelected` 第 3 参），
/// 以 [text] 为坐标系；右键菜单「查词」等没有 ruby 的路径传空表。
///
/// [contextSentence]：被点处所在的那一句（selection.js `getSentence`，`textSelected`
/// 第 4 参，反馈 TnKWBi4C-9）；右键「查词」等不是点在某处的路径传空串。宿主自行决定
/// 用不用它当制卡例句。
typedef DictionaryTextSelected =
    void Function(
      String text,
      Rect localRect,
      List<FushiRubySpan> rubySpans,
      String contextSentence,
    );

/// App 内 WebView 的宿主。接线时必须逐组给出能力，没有的组传 null。
/// 局部能力（例如只允许新增、没有覆写的副屏）还要按实际回调逐项申报。
/// 固定由 WebView 实现的能力（如复习、词典资源、音频）不需要各页面重复接。
final class AppPopupBridgeHost implements PopupBridgeHost {
  const AppPopupBridgeHost({
    required this.mining,
    required this.favorites,
    required this.sentences,
    required this.selection,
    required this.layout,
    required this.input,
    required this.crossAppAudio,
    required this.shortcutRouting,
    required this.reading,
    required this.browse,
    this.chrome,
  });

  final PopupMiningBridge? mining;
  final PopupFavoriteBridge? favorites;
  final PopupSentenceBridge? sentences;
  final PopupSelectionBridge? selection;
  final PopupLayoutBridge? layout;
  final PopupInputBridge? input;

  /// 词典翻阅阅读区的整条阅读（正文链接按键路由、横排左右滑翻条）；只有翻阅页接。
  final PopupArticleBridge? reading;

  /// 查词结果里的「在 X 中翻阅」/「本词典还有」；只有能打开翻阅的宿主接。
  final PopupBrowseBridge? browse;

  /// 词头那一行里归宿主的控件（关闭 / 后退 / 弹窗设置 / 收藏句子……）。null = 宿主自己的
  /// 界面已经有这些（查词页、副屏面板），网页词头行只画词条自己的按钮。
  final PopupChromeBridge? chrome;

  /// 跨应用语音缓存（拍板 design-cross-app-audio-trim-ui）：应用外查词那一刻落下的最近一段
  /// 其他 app 声音（Android `:popup` 查词窗）。非空 = 本表面可能有句子音频可调：注入
  /// `window.__fushiCrossAppAudioHost = true`，popup.js 问 `crossAppAudioAvailable` 后在
  /// 「+」旁渲染「调整句子音频」，面板经 `crossAppAudioPreview` 取波形与试听音频。
  /// app 内表面为 null（不渲染、不发探测）。
  final Future<CrossAppAudioSnapshot?>? crossAppAudio;

  /// 谁把这层弹窗登记为查词弹窗动作（键盘 / 手柄的上 / 下一个词条、制卡、发音）的执行体。
  /// 默认本 WebView 自己登记（见 [DictionaryPopupShortcutRouting]）。
  final DictionaryPopupShortcutRouting shortcutRouting;

  @override
  bool supports(PopupBridge bridge) => switch (bridge) {
    PopupBridge.mineEntry => mining?.onMineEntry != null,
    PopupBridge.updateEntry => mining?.onUpdateEntry != null,
    PopupBridge.duplicateCheck => mining?.onDuplicateCheck != null,
    PopupBridge.miningSchemeDecks ||
    PopupBridge.mineSubmission => mining?.onMineEntry != null,
    PopupBridge.popupSettings => true,
    PopupBridge.miningDecks =>
      mining?.onMineEntry != null && (mining?.deckChoice ?? false),
    PopupBridge.overwriteTargetNoteId =>
      mining?.onOverwriteTargetNoteId != null,
    PopupBridge.minedCardAction => mining?.onMinedCardAction != null,
    PopupBridge.queueOverwrite => mining?.onQueueOverwrite != null,
    PopupBridge.openInAnki => mining?.onOpenInAnki != null,
    PopupBridge.openAdvancedMining => mining?.onOpenAdvancedMining != null,
    PopupBridge.favoriteEntry => favorites?.onFavoriteEntry != null,
    PopupBridge.favoriteCheck => favorites?.onFavoriteCheck != null,
    PopupBridge.copySentence ||
    PopupBridge.lookupSentence => sentences?.onCopySentence != null,
    PopupBridge.appendSentence => sentences?.onAppendSentence != null,
    PopupBridge.setSentenceContext => sentences?.onSetSentenceContext != null,
    PopupBridge.clearSentenceDraft => sentences?.onClearSentenceDraft != null,
    PopupBridge.crossAppAudioAvailable ||
    PopupBridge.crossAppAudioPreview => crossAppAudio != null,
    PopupBridge.textSelected => selection?.onTextSelected != null,
    PopupBridge.onLinkClick => selection?.onLinkClick != null,
    PopupBridge.onEntryLink => reading?.onEntryLink != null,
    PopupBridge.onArticleSwipe => reading?.onArticleSwipe != null,
    PopupBridge.openInBrowse => browse != null,
    PopupBridge.tapOutside => layout?.onTapOutside != null,
    PopupBridge.scrolledToBottom => layout?.onScrolledToBottom != null,
    PopupBridge.popupHostAction => !(chrome?.isEmpty ?? true),
    PopupBridge.popupHostScroll => layout?.forwardScrollToHost ?? false,
    PopupBridge.topPullReleased => layout?.onTopPullReleased != null,
    PopupBridge.sideSwipeReleased => layout?.onSideSwipeReleased != null,
    PopupBridge.popupContentResized => layout?.onContentMetrics != null,
    PopupBridge.hostInputToken =>
      input != null ||
          shortcutRouting == DictionaryPopupShortcutRouting.webView,
    PopupBridge.dictStorage ||
    PopupBridge.getDictAsset ||
    PopupBridge.popupLemmas ||
    PopupBridge.reportJsError ||
    PopupBridge.mineFailureUnseen ||
    PopupBridge.wordAudioPlayed ||
    PopupBridge.popupZoomFont ||
    PopupBridge.popupSelectionChanged ||
    PopupBridge.popupNavState ||
    PopupBridge.popupEntriesFetchFailed ||
    PopupBridge.popupRendered ||
    PopupBridge.srsTermStatus ||
    PopupBridge.kanjiStrokes ||
    PopupBridge.srsTermStatusBatch ||
    PopupBridge.srsOpenCard ||
    PopupBridge.openLink ||
    PopupBridge.queryLocalAudio ||
    PopupBridge.resolveWordAudio ||
    PopupBridge.listWordAudioSources ||
    PopupBridge.playWordAudioNative => true,
    PopupBridge.findMinedMatches ||
    PopupBridge.undoUpdateEntry ||
    PopupBridge.openMinedNote ||
    PopupBridge.swapMainDefinition ||
    PopupBridge.retryQueuedMine ||
    PopupBridge.sourceStripLookup ||
    PopupBridge.cardTextInput ||
    PopupBridge.popupZoomFontStep ||
    PopupBridge.sentenceContextPreview ||
    PopupBridge.openSentenceContextModal => false,
  };
}

/// 制卡、查重与已制卡操作。局部接入的宿主须明确未接的动作。
final class PopupMiningBridge {
  const PopupMiningBridge({
    required this.onMineEntry,
    required this.onUpdateEntry,
    required this.settlement,
    required this.onDuplicateCheck,
    required this.onOverwriteTargetNoteId,
    required this.onMinedCardAction,
    required this.onQueueOverwrite,
    required this.onOpenInAnki,
    required this.onOpenAdvancedMining,
    required this.deckChoice,
    required this.createSubmission,
    required this.prepareFields,
    required this.onLookupMined,
  }) : _settleOnSubmit = null;

  const PopupMiningBridge._run({
    required this.onMineEntry,
    required this.onUpdateEntry,
    required this.settlement,
    required this.onDuplicateCheck,
    required this.onOverwriteTargetNoteId,
    required this.onMinedCardAction,
    required this.onQueueOverwrite,
    required this.onOpenInAnki,
    required this.onOpenAdvancedMining,
    required this.deckChoice,
    required bool Function(
      Map<String, String> fields,
      Future<MinePopupResult> landing, {
      required bool overwrite,
    })
    settleOnSubmit,
  }) : createSubmission = null,
       prepareFields = null,
       onLookupMined = null,
       _settleOnSubmit = settleOnSubmit;

  final Future<MinePopupResult> Function(Map<String, String> fields)?
  onMineEntry;

  /// 点下「+」时建这一笔的提交对象：宿主冻结自己的制卡输入（与「高级制卡」同一个
  /// `createMiningHandoff`）。null = 宿主没有随查词变化的输入。
  final AdvancedMiningSubmission Function()? createSubmission;

  /// 取这一层补字段的函数（浮层词的例句……）；发起时调一次，取到的函数只认那一刻的查词。
  /// null = 字段原样交给宿主。
  final PrepareMineFields Function()? prepareFields;

  /// 收下的卡记给哪一次查词；发起时取一次（见 `DictionaryPopupLayer.onLookupMined`）。
  final void Function(Map<String, String> fields, MinePopupResult result)
  Function()?
  onLookupMined;

  /// 提交那一刻就收尾：条件允许（[PendingMine.settlesOnSubmit]）时先把这张还在写的卡
  /// （[landing]）记给那次查词，再关弹窗 / 续播，返回 true。只有 [begin] 返回的桥有。
  final bool Function(
    Map<String, String> fields,
    Future<MinePopupResult> landing, {
    required bool overwrite,
  })?
  _settleOnSubmit;

  /// 长按「＋」能不能给这一张另选牌组。卡落在另一台设备上（远端视频）时本机的牌组列表对不上，
  /// 宿主关掉它。
  final bool deckChoice;

  /// TODO-270 D：覆盖「最新制的那张卡」。[note] 是要覆盖的卡片句柄（popup.js 原样送回的
  /// `noteId` + `noteCollection`），[fields] 是新内容。返回 [MinePopupResult]（成功时带回
  /// 同一句柄，保持 ✓ 第三态）。
  final Future<MinePopupResult> Function(
    AnkiNoteHandle note,
    Map<String, String> fields,
  )?
  onUpdateEntry;

  /// 这一层发起的制卡怎样收尾：记下是哪一次查词发起的（失败原因由弹窗就地说还是宿主
  /// toast，见 [MineFailureNotice]），以及卡被收下后的「制卡后行为」。每次制卡经 [begin]
  /// 起头。null = 本 WebView 挂载期间一直在屏上、也没有弹窗可关（整页嵌入的查词结果区）。
  final MineSettlement? settlement;

  /// 查重。[overrides] 非 null = 制卡方案按钮（拍板台 b1JDe8McbS）问「这种卡」制过没有
  /// （卡组 / 笔记类型 / 第一字段按方案算，`BaseAnkiRepository.isDuplicateFor`）。
  final Future<bool> Function(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  )?
  onDuplicateCheck;

  /// TODO-614：覆写范围=「全部」时，按与查重同一条件反查一张可覆写的已存在笔记的句柄
  /// （多张取最近一张），供 popup.js 把更早的卡也标成「最新可改」✓↩ 态。范围为默认
  /// latest 或后端拿不到时返回 `null` → 弹窗维持旧两态行为（Never break userspace）。
  final Future<AnkiNoteHandle?> Function(String expression, String reading)?
  onOverwriteTargetNoteId;

  /// TODO-1007/1008：点 ✓（卡已存在）时弹宿主操作选择（覆写/新增重复卡/查看·在 Anki
  /// 中打开），命中多张让用户选哪张。[fields] 是当前词条的制卡 payload（与 onMineEntry
  /// 同一份），宿主据其 expression/reading 反查全部命中卡并据用户选择执行。返回执行后
  /// 的 [MinePopupResult]（驱动 popup.js 刷新 ✓/+ 与第三态）。null 时 popup 回退到旧的
  /// 「重验 + 静默」两态行为（Never break userspace）。
  ///
  /// `openChooser`：用户用的是「管理」手势（右键 / 长按 ✓），宿主必须弹选择单；单击时
  /// 为 false，「允许重复」开着就直接新增（`ankiMinedTapMinesNewDirectly`）。
  final Future<MinePopupResult> Function(
    Map<String, String> fields, {
    bool openChooser,
  })?
  onMinedCardAction;

  /// BUG-3492：这个词刚交给后台写入（弹窗显示「已加入」），卡还没进 Anki 时用户又要
  /// 覆盖它（再点 ✓ / 从「高级制卡」确认）。宿主把覆盖请求排到那次写入之后（见
  /// [PendingMineOverwrites]），落地后自动覆盖。[fields] 与 onMineEntry 同一份 payload。
  /// null（宿主没有后台写入这条路）时 popup.js 就地提示「还没写进 Anki」。
  final Future<QueuedOverwriteReply> Function(Map<String, String> fields)?
  onQueueOverwrite;

  /// TODO-1360 / BUG-2051：已制卡的词旁 ↗「在 Anki 中打开卡片」按钮回调。宿主把 Anki
  /// 浏览器过滤到「Anki 认为 [expression] 已有的卡」（判据与画 ✓ 的查重同源，见
  /// [BaseAnkiRepository.openWordInAnki]），并回传三态结局——弹窗按钮据此就地提示
  /// 「没有找到已制的卡片」/「无法在 Anki 中打开」，不再由宿主 toast：app 外表面
  /// 根本没有 Flutter toast 可用，提示只能画在按钮旁边，两条车道共用同一份文案。
  /// 与 [onMinedCardAction]（点 ✓ 弹覆写·新增·查看操作单）解耦：本回调不改卡片。
  /// 未接时不向 popup 宣告该按钮可用。
  final Future<AnkiOpenWordOutcome> Function(String expression, String reading)?
  onOpenInAnki;

  /// 「高级制卡」：popup 里点某词条的「高级制卡」按钮经 `openAdvancedMining` JS 处理器
  /// 触发本回调，宿主弹 **app 原生顶层对话框**（`showAdvancedMiningDialog`，不画在弹窗
  /// WebView 内——BUG-763/766 的教训）。确认后宿主经
  /// [DictionaryPopupWebViewState.mineEntryByIndex] 带上覆盖项回点该词条的「+」。
  /// 非空才在 popup 渲染这颗按钮（经 `window.advancedMiningEnabled`）；宿主只在制卡
  /// 模块开着时接线。参数语义见 [OpenAdvancedMiningCallback]。
  final OpenAdvancedMiningCallback? onOpenAdvancedMining;

  /// 一次制卡请求的起点：此刻就记下发起它的查词（[MineSettlement.begin]），返回的桥上每个
  /// 会让卡落地的出口都已包好——结果被收下（[MinePopupResult.accepted] /
  /// [QueuedOverwriteReply.accepted]）且那次查词仍在屏上，才执行「制卡后行为」；取消、
  /// 失败、重复与「只看不改」都不执行。
  ///
  /// 动作只从这里触发，出口之间不会各接各的——此前只有 [onMineEntry] 接了，给已有卡的词
  /// 再制一张走 [onMinedCardAction]，弹窗就不关（反馈 Pj1CjbIZel）。新增出口字段时构造
  /// 参数是必填的，编译会要求在这里表态。
  ///
  /// 必须在制卡消息一到、首个 await 之前调：覆写要等整张卡落地，这期间用户可能已经关掉
  /// 弹窗查了下一个词，晚取的身份就是后来那次查词的（BUG-6937）。
  ///
  /// 动作默认等结果回来再执行。宿主的输入在提交那一刻冻结（[createSubmission]），所以偏好是
  /// 「制卡后关闭」时可以在提交时就执行（[MineSettlement.settleOnSubmit]）——以前不行：阅读器
  /// 车道经制卡串行队列入队，草稿要等排到才被读走，提前关栈会把它们清掉（BUG-2627 第二轮）。
  /// 包装是 async 函数，首个 await 之前同步跑完宿主回调的同步前缀，BUG-2634 依赖的时序不变。
  ///
  /// [requestCurrent]：这次请求自己还作不作数（见 [MineSettlement.begin]）。[prepare]：已在
  /// 提交时取好的补字段函数（高级制卡）。[dialogClosed]：「高级制卡」窗口关掉的时刻，弹窗与
  /// 播放跟在它后面收（[AdvancedMiningSubmission.dialogClosed]）。
  PopupMiningBridge begin({
    MineOriginOnScreen? requestCurrent,
    PrepareMineFields? prepare,
    Future<void>? Function()? dialogClosed,
  }) {
    final PendingMine? pending = settlement?.begin(
      requestCurrent: requestCurrent,
    );
    final PrepareMineFields complete =
        prepare ??
        prepareFields?.call() ??
        (Map<String, String> fields) => fields;
    final void Function(Map<String, String> fields, MinePopupResult result)?
    report = onLookupMined?.call();
    bool reported = false;
    void reportOnce(Map<String, String> fields, MinePopupResult result) {
      if (reported) return;
      reported = true;
      report?.call(fields, result);
    }

    void settlePending() {
      if (pending == null) return;
      final Future<void>? closed = dialogClosed?.call();
      if (closed == null) {
        pending.settleAccepted();
      } else {
        unawaited(closed.then((_) => pending.settleAccepted()));
      }
    }

    Future<MinePopupResult> settle(Future<MinePopupResult> landing) async {
      final MinePopupResult result = await landing;
      if (result.accepted) settlePending();
      return result;
    }

    final Future<MinePopupResult> Function(Map<String, String> fields)? mine =
        onMineEntry;
    final Future<MinePopupResult> Function(
      AnkiNoteHandle note,
      Map<String, String> fields,
    )?
    update = onUpdateEntry;
    final Future<MinePopupResult> Function(
      Map<String, String> fields, {
      bool openChooser,
    })?
    cardAction = onMinedCardAction;
    final Future<QueuedOverwriteReply> Function(Map<String, String> fields)?
    queueOverwrite = onQueueOverwrite;
    return PopupMiningBridge._run(
      onMineEntry: mine == null
          ? null
          : (Map<String, String> fields) => settle(() async {
              final MinePopupResult result = await mine(complete(fields));
              // 先记给那次查词再收尾：关掉弹窗那次查词就结束了，之后再记没有用。
              if (result.accepted) reportOnce(fields, result);
              return result;
            }()),
      onUpdateEntry: update == null
          ? null
          : (AnkiNoteHandle note, Map<String, String> fields) =>
                settle(update(note, complete(fields))),
      onMinedCardAction: cardAction == null
          ? null
          : (Map<String, String> fields, {bool openChooser = false}) =>
                settle(cardAction(complete(fields), openChooser: openChooser)),
      onQueueOverwrite: queueOverwrite == null
          ? null
          : (Map<String, String> fields) async {
              final QueuedOverwriteReply reply = await queueOverwrite(
                complete(fields),
              );
              if (reply.accepted) settlePending();
              return reply;
            },
      // 身份已定：之后再问「还在不在」答的都是这一次查词，收下后的动作已在出口里。
      settlement: pending == null
          ? null
          : MineSettlement(
              captureOrigin: () => pending.originOnScreen,
              onAccepted: null,
            ),
      settleOnSubmit:
          (
            Map<String, String> fields,
            Future<MinePopupResult> landing, {
            required bool overwrite,
          }) {
            if (pending == null || !pending.settlesOnSubmit) return false;
            if (!overwrite) {
              reportOnce(fields, MinePopupResult.queuedLanding(landing));
            }
            settlePending();
            return true;
          },
      onDuplicateCheck: onDuplicateCheck,
      onOverwriteTargetNoteId: onOverwriteTargetNoteId,
      onOpenInAnki: onOpenInAnki,
      onOpenAdvancedMining: onOpenAdvancedMining,
      deckChoice: deckChoice,
    );
  }
}

/// 收藏与初始状态查询。
final class PopupFavoriteBridge {
  const PopupFavoriteBridge({
    required this.onFavoriteEntry,
    required this.onFavoriteCheck,
  });

  /// 切换收藏：返回切换后的新状态（true=已收藏）。供弹窗「☆/★」按钮回调。
  final Future<bool> Function(Map<String, String> fields)? onFavoriteEntry;

  /// 查询某词条当前是否已收藏，用于按钮初始 ☆/★ 状态。
  final Future<bool> Function(String expression, String reading)?
  onFavoriteCheck;
}

/// 当前查词会话的例句草稿。
final class PopupSentenceBridge {
  const PopupSentenceBridge({
    required this.onCopySentence,
    required this.onAppendSentence,
    required this.onSetSentenceContext,
    required this.onClearSentenceDraft,
    required this.contextCounts,
    required this.contextLocked,
  }) : assert(
         (onSetSentenceContext == null) == (contextCounts == null),
         '能加减句的宿主必须给出草稿的实际句数，否则弹窗显示不出真正会制进卡片的上下文',
       );

  /// TODO-270 F/G「查词窗口多句合一制卡」(乙方案)：把当前正查的这一句追加进会话级
  /// 制卡草稿缓冲。popup 点「+句」按钮经 `appendSentence` JS 处理器触发本回调；宿主
  /// 把当前句（+句子音频区间）推入草稿，并返回草稿现累积的句数（含本句）。返回值给
  /// popup 更新「已攒 N 句」角标。非空才在 popup 渲染「+句」按钮（书籍/有声书启用；
  /// 视频 E 后续复用同一入口）。
  final Future<int> Function()? onAppendSentence;

  /// 取本次查词所在的句子；为 null 时不显示复制按钮。宿主一律经 [copyHandlerOf] 给值。
  final Future<String> Function()? onCopySentence;

  /// [onCopySentence] 的唯一构造口：此刻 [sentenceOf] 取不到非空句子就是 null。给一个恒
  /// 返回空串的回调，按钮照画、点了只提示没有内容（BUG-6307）。点按时再取一次，读到的是
  /// 当时的句子。
  static Future<String> Function()? copyHandlerOf(
    String? Function() sentenceOf,
  ) {
    String read() => sentenceOf()?.trim() ?? '';
    return read().isEmpty ? null : () async => read();
  }

  /// TODO-393「上 N 句 / 下 N 句」上下文选择：popup 点「上 N 句 / 下 N 句」经
  /// `setSentenceContext` JS 处理器触发本回调，[prevCount]/[nextCount] 是当前句之前/
  /// 之后想纳入制卡的句数。宿主解析出那些上下文句（+各自音频区间）**整体替换**草稿，
  /// 返回上下文句总数（上 N + 下 N），供 popup 更新角标。非空才在 popup 渲染上下文
  /// 选择器（与 [onAppendSentence] 同生命周期；reader/视频启用）。
  final Future<int> Function(int prevCount, int nextCount)?
  onSetSentenceContext;

  /// 宿主草稿里前文 / 后文此刻的实际句数。弹窗「上 N 句 / 下 N 句」只显示它：变了就推，
  /// 每次全量重推也带上，页面不自己加减、不自己归零。与 [onSetSentenceContext] 同有同无。
  final ValueListenable<SentenceContextCounts>? contextCounts;

  /// 宿主草稿的上下文锁（[MiningSentenceDraft.locked]）：锁着时每个词条的「高级制卡」按钮
  /// 换成锁形，用户不开对话框也看得见后面的卡用的是锁住的那一段。null = 这个表面没有锁。
  final ValueListenable<bool>? contextLocked;

  /// TODO-382「+句」可撤销：popup 点「清空已加句子」经 `clearSentenceDraft` JS
  /// 处理器触发本回调，宿主清空草稿并回传清空后句数（恒 0）；计数随 [contextCounts] 归零。
  /// 非空才在 popup 渲染清空入口（与 [onAppendSentence] 同生命周期）。
  final Future<int> Function()? onClearSentenceDraft;
}

/// 释义点词和词条内链接。
final class PopupSelectionBridge {
  const PopupSelectionBridge({
    required this.onTextSelected,
    required this.onLinkClick,
  });

  /// [DictionaryTextSelected]：在释义正文里点词 / 右键「查词」。
  final DictionaryTextSelected? onTextSelected;
  final void Function(String query, Rect localRect)? onLinkClick;
}

/// 页面交互、滚动与渲染生命周期。
final class PopupLayoutBridge {
  const PopupLayoutBridge({
    required this.onTapOutside,
    required this.onScrolledToBottom,
    required this.forwardScrollToHost,
    required this.onTopPullReleased,
    required this.onSideSwipeReleased,
    required this.onRendered,
    required this.onContentMetrics,
    required this.onRenderError,
  });

  final VoidCallback? onTapOutside;
  final VoidCallback? onScrolledToBottom;

  /// BUG-3064：把正文（WebView 文档）的纵向滚动以 Flutter [ScrollNotification]
  /// 冒泡给宿主树。WebView 原生滚动不产生 Flutter 滚动通知，首页外壳的底栏
  /// 随下滑收起 / 大标题收起都靠通知驱动；首页查词结果卡打开它，与库页
  /// ListView 走同一台状态机（[WebViewScrollNotificationBridge]）。
  final bool forwardScrollToHost;
  final VoidCallback? onTopPullReleased;

  /// 鼠标 / 触控板从网页词头行横划完了，参数是横向位移（逻辑像素，左负右正）。只有指针归
  /// WebView 的平台会来（[kPopupHeadSwipeReleaseJs]）；要不要关由宿主按开关与阈值判。
  final void Function(double dx)? onSideSwipeReleased;

  /// Fired after the popup content finishes rendering (the `popupRendered` JS
  /// handler). Used by the reader to hand the char-level cursor to this popup.
  final VoidCallback? onRendered;

  /// `popupRendered` 同步带回的 DOM 内容高度与 WebView 当前视口高度。
  ///
  /// BUG-1651 单位铁律：两个值都是 **host CSS px**。popup.js 侧的
  /// `__fushiReportedContentHeight()` 已把容器 `scrollHeight`（未乘 CSS `zoom` 的
  /// layout px）乘回当前 zoom；`viewportHeight` 来自 `window.innerHeight`（不随元素
  /// zoom 变）或 Flutter 平台视图的布局高度，本就是 host CSS px。消费方
  /// （[resolveAutoFitPopupHeight]）直接作差，不得再乘任何缩放。
  final void Function(double contentHeight, double viewportHeight)?
  onContentMetrics;

  /// TODO-058 fail-safe：主框架加载失败（`onReceivedError`）时触发。挂起到
  /// `popupRendered` 才显示的冷层若加载失败，`popupRendered` 永不会发；宿主据此
  /// 立即把该层翻可见（加载失败也显示空壳，至少不卡死「点查词什么都不出」）。
  final VoidCallback? onRenderError;
}

/// 词典翻阅阅读区的整条阅读（spec docs/specs/2026-12-10-mdx-browse-mode.md §6）。
/// 呈现本身（竖排 / 字号）是 [DictionaryPopupWebView.article]，这里只放页面发起的调用。
final class PopupArticleBridge {
  const PopupArticleBridge({
    required this.onEntryLink,
    required this.onArticleSwipe,
  });

  /// 整条阅读里点了正文链接：原始 href、可见文字（退路）与链接的局部矩形。
  final void Function(String href, String text, Rect localRect)? onEntryLink;

  /// 横排整条阅读里的左右滑（页面里认的，见 popup.js `__fushiArticleSwipe`）：1 = 往后读
  /// （左滑），-1 = 往回。WebView 在手势竞技场里声明了水平拖（TODO-896 框选要用），外层的
  /// 手势检测器拿不到，窄屏词条页的翻条只能经这里。
  final ValueChanged<int>? onArticleSwipe;
}

/// 查词结果里的「在 X 中翻阅」/「本词典还有」（spec §7.2）。两样同生同灭：有桥数据才画
/// 按钮，画了按钮就必须能打开。
final class PopupBrowseBridge {
  const PopupBrowseBridge({required this.links, required this.onOpenInBrowse});

  /// 可翻阅的词典与候选（推给页面画按钮，也用来校验页面发回的打开请求）。
  final DictionaryBrowseBridge links;

  /// 桥上点了：（词典真名, 键）。
  final void Function(String dictionary, String key) onOpenInBrowse;
}

/// 由页面接管的输入集合及其分派回调。
final class PopupInputBridge {
  const PopupInputBridge({
    required this.inputSpec,
    required this.onHostInputToken,
  });

  /// 弹窗内要交回宿主的输入集合（键盘 token + 鼠标按钮），由宿主从快捷键注册表
  /// 实时导出（见 [dictionaryPopupInputSpecFor]）。
  ///
  /// 弹窗是纯原生 WebView：指针一落在它上面，键盘与鼠标事件就只存在于弹窗 DOM 里，
  /// 宿主的 Flutter `Focus` / `Listener` 全部收不到。点词后弹窗恰好贴在光标旁，所以
  /// 这是常态——「关闭词典」的鼠标键与快捷键失灵都源于此（BUG-1071 复诉）。
  ///
  /// 空 spec（默认）= 不拦任何输入，与本桥存在前的行为一致。
  final DictionaryPopupInputSpec inputSpec;

  /// [inputSpec] 命中时弹窗回传的 token（键盘 `Ctrl+KeyD` / 鼠标 `Mouse3`）。
  /// 宿主用 [resolveDictionaryPopupInputToken] 解析成动作后执行，与键盘路径共用同一
  /// 个 `resolve*`，保证改键对两条路径同时生效。
  final ValueChanged<String> onHostInputToken;
}

class DictionaryPopupWebView extends ConsumerStatefulWidget {
  const DictionaryPopupWebView({
    required this.result,
    required this.host,
    super.key,
    this.hasChildPopup = false,
    this.visibleViewportHeight,
    this.bottomCoverInset = 0,
    this.transparentDocumentBackground = false,
    this.mineShortcutAction,
    this.preMineSentenceEdit = false,
    this.nudgeSurfaceOnRender = false,
    this.restoreScrollTop,
    this.lookupSession = 0,
    this.lookupPending = false,
    this.resourceSource,
    this.layerOnScreen = true,
    this.article,
  });

  final DictionarySearchResult result;

  final AppPopupBridgeHost host;

  /// 非 null = 词典翻阅阅读区的整条阅读呈现（见 [DictionaryArticlePresentation]）。
  /// 页面发起的整条阅读调用在 [AppPopupBridgeHost.reading]。
  final DictionaryArticlePresentation? article;

  /// 所在弹窗层此刻是否真的在屏上（[DictionaryPopupLayer] 按停驻 / 对话框挪屏外传入）。
  /// 与 `TickerMode` 一起决定自己登记时算不算「可见弹窗」。
  final bool layerOnScreen;

  /// 结果来自别的设备（手机字幕遥控器查电脑的词典）时，词典样式 / 词典媒体 / ♪ 发音
  /// 一律取自那台设备（见 [DictionaryPopupResourceSource]）。null = 本机结果，走
  /// `FushiDicts` 老路径。由宿主按表面注入，不是全局开关。
  final DictionaryPopupResourceSource? resourceSource;

  /// 注入页面的 `window.lookupPending`：本层可见且确有一次查询在进行中（唯一派生点
  /// `popupLookupPending`，`DictionaryPopupLayer` 按控制器状态 + 层可见性算好传入）。
  /// 热槽停驻 / seed / 复位一律 false——页面画静态空占位，绝不起循环加载动画。
  ///
  /// 与 [result] **独立**比较：复用热槽查词时结果仍是同一个占位单例（身份不变），
  /// 只有这个标志在变；不单独比较它，页面就永远收不到「真的在查了」。
  final bool lookupPending;

  /// 弹窗内原地跳转（[DictionaryPopupEntry.restoreScrollTop]）：后退 / 前进回到历史
  /// 页时，[result] 渲染完成后要恢复到的 `scrollTop`（CSS px）。null（新词 / load-more
  /// / 常态）= 每次全量渲染照旧从顶部开始。只在 [_pushResults] 推全量渲染的那一刻读
  /// 一次，交给 popup.js 的 `window.__fushiPendingScrollTop`，由渲染管线在内容够高时
  /// 应用（尾批渲染完兜底应用一次）——Dart 侧渲染后直接 scrollTo 不可靠：内容分批
  /// 进 DOM，首发 popupRendered 时文档往往还不够高，滚不到目标位。
  final double? restoreScrollTop;

  /// 本层查词会话编号（[DictionaryPopupEntry.lookupSession]）。换了会话就必须全量重推
  /// （归零滚动、重置句子上下文 / 词典选择），即使 [result] 还是同一个对象——本地缓存
  /// 命中时同一个词再查会拿回同一个结果实例，只比身份会把新会话当成「没变」，弹窗带着
  /// 上一次的滚动位翻出。不按 entry 驱动的宿主留默认 0（只按结果身份判）。
  final int lookupSession;

  /// TODO-869：本层弹窗是否有子（后代）弹窗。注入 `window.__hasChildPopup`，让
  /// popup.js 在点卡片本体留白时据此决定是否发 `tapOutside`（有子层才关后代，叶子层
  /// 不发，保持 TODO-859）。宿主按 `index < entries.length - 1` 派生传入。
  final bool hasChildPopup;

  /// BUG-2734：宿主让本 WebView 按外壳最大高度布局、外壳只裁剪时，用户实际看得见的
  /// 视口高度（逻辑像素 = WebView 视觉 px）。注入 popup.js 的
  /// `__fushiSetVisibleViewportHeight`：tooltip / 按钮提示 / 图片灯箱据此定位，并开启
  /// 内容尺寸复报（`popupContentResized` → [PopupLayoutBridge.onContentMetrics]）。null = 不裁剪，JS 用
  /// `innerHeight`。
  final double? visibleViewportHeight;

  /// 宿主的悬浮控件（手机查词页下面的底部导航胶囊）盖住本 WebView 底部多高（逻辑像素）。
  /// 注入 `__fushiSetBottomCover`：结果末尾垫出这一截，侧边跳转按钮排与浮层也让开它。
  final double bottomCoverInset;

  /// TODO-1065：本弹窗宿主是「app 外 / 悬浮字幕」独立查词窗（popup_main 宿主）时置 true。
  /// 该路径的圆角卡由 Flutter [FushiPopupSurface] 画，弹窗 WebView 跑在透明浮动窗里；
  /// 若 `<html>` documentElement 被填不透明近白的主题 surface（`--background-color`）铺满
  /// 整个 WebView 视口，就盖在 Flutter 卡片之上、浅色主题下读成整窗泛白。为 true 时给
  /// `<html>` 加 `mobile-external` class（popup.css `html.mobile-external{background:transparent}`）
  /// 令 documentElement 透明，只留 `<body>` 的主题填充（同一变量，被 Flutter 卡片裁圆角），
  /// 消除泛白。默认 false = 原 in-app 行为，桌面 global-lookup 走独立 `.global-lookup` 路径，
  /// 二者均不受影响（零回归）。
  final bool transparentDocumentBackground;

  /// 宿主页面上「点＋制卡」真正响应的键盘动作（阅读器
  /// [ShortcutAction.readerCreateCardFromPopup]、视频 / texthooker
  /// [ShortcutAction.popupMineEntry]）。只用来给「＋」按钮写快捷键提示；null = 宿主没有
  /// 键盘制卡派发，不提示。见 [PopupSettingsOptions.mineShortcutAction]。
  final ShortcutAction? mineShortcutAction;

  /// 反馈 uEnwXmBIR0：应用外查词表面（Android `:popup` 查词窗）在「+」旁给「编辑例句后
  /// 制卡」（注入 `window.__fushiPreMineSentenceEdit = true`）。点了回点同一颗「+」、
  /// payload 带「先编辑例句」标记，宿主的 [PopupMiningBridge.onMineEntry] 据此先弹编辑框
  /// （`applyPreMineSentenceEdit`）。app 内表面为 false（不渲染）。
  final bool preMineSentenceEdit;

  /// TODO-1152：内容渲染完成（`popupRendered`）后是否补一次「表面重绘 nudge」。
  /// 仅用于把 WebView 撑满一块固定大区域（如 in-app 查词页的结果区，[Expanded] 全高）
  /// 的宿主：Windows 上 WebView2 内容在尺寸增大后 render 完即 idle 无 damage，宿主
  /// WGC 帧池采不到新暴露的下半区（下半屏黑）。渲染完逼一帧合成即可让 WGC 捕获完整
  /// 视口。默认 false，保持 nested 弹窗等内容自适应宿主的原行为不变（Never break
  /// userspace）。非 Windows 平台恒为 no-op（原生 WebView 正常合成）。
  final bool nudgeSurfaceOnRender;

  @override
  ConsumerState<DictionaryPopupWebView> createState() =>
      DictionaryPopupWebViewState();
}

class DictionaryPopupWebViewState
    extends DictionaryPopupRealmState<DictionaryPopupWebView>
    with WidgetsBindingObserver, StateResourceScope<DictionaryPopupWebView> {
  InAppWebViewController? _controller;

  /// BUG-3064：正文滚动 → Flutter 滚动通知（[PopupLayoutBridge.forwardScrollToHost]）。
  final WebViewScrollNotificationBridge _hostScrollBridge =
      WebViewScrollNotificationBridge();

  /// [DictionaryPopupShortcutRouting.webView] 时本层在登记处的钩子；其余路由为 null。
  /// 进 / 出登记处都经 [StateResourceScope] 的 [_kOwnHooksSlot] 槽位（BUG-5604）：
  /// 挂载半途抛错或正常退场时随撤销清单 pop。
  DictionaryPopupGamepadHooks? _ownHooks;
  static const Symbol _kOwnHooksSlot = #popupShortcutHooks;

  /// 本层是否在台上：所在层在屏上（[DictionaryPopupWebView.layerOnScreen]）且
  /// `TickerMode` 开着（被别的整页路由盖住、或宿主让它停摆时为 false），驱动 [_ownHooks]
  /// 的可见性通知。
  final ValueNotifier<bool> _onStage = ValueNotifier<bool>(true);
  ValueListenable<bool>? _tickerMode;
  FlutterView? _attachedView;

  bool get _ownsShortcuts =>
      widget.host.shortcutRouting == DictionaryPopupShortcutRouting.webView;

  void _syncOnStage() =>
      _onStage.value = (_tickerMode?.value ?? true) && widget.layerOnScreen;

  /// 按 [DictionaryPopupWebView.shortcutRouting] 进 / 出登记处（BUG-5968）。
  void _syncOwnRegistration() {
    if (_ownsShortcuts) {
      if (_ownHooks != null) return;
      final DictionaryPopupGamepadHooks hooks = dictionaryPopupRealmHooks(
        hasVisiblePopup: () => mounted && _onStage.value,
        target: () => mounted ? this : null,
        visibilityChanges: _onStage,
      );
      _ownHooks = hooks;
      DictionaryPopupGamepadRegistry.push(hooks);
      onTeardown(() {
        if (identical(_ownHooks, hooks)) _ownHooks = null;
        DictionaryPopupGamepadRegistry.pop(hooks);
      }, slot: _kOwnHooksSlot);
    } else {
      releaseSlot(_kOwnHooksSlot);
    }
  }

  @override
  void initState() {
    super.initState();
    // 「切回前台就复核」与 texthooker 的已制卡徽章同口径（BUG-1799）：用户的原始路径
    // 正是「制卡 → 切到 Anki 里删掉那张卡 → 切回 Fushi」，`resumed` 就是回到 app 的
    // 那一刻，而弹窗上的 ✓ 是查词那一刻探测出来的、自己不会再变。
    WidgetsBinding.instance.addObserver(this);
    onTeardown(() => WidgetsBinding.instance.removeObserver(this));
    // 最先登记、最后撤：登记处的钩子与 TickerMode 监听都读它。
    onTeardown(_onStage.dispose);
    // 制卡态失效通知的订阅（见 [MinedStateSignal]）。
    ownSubscription(
      MinedStateSignal.instance.changes.listen(
        (MinedStateChange change) =>
            unawaited(_refreshMineStates(expression: change.expression)),
      ),
    );
    _bindHostChrome();
    _bindSentenceContext();
  }

  // ── 打开着的弹窗跟着设置变 ─────────────────────────────────────────

  /// 第一次推结果时才订阅：那之前没有东西要跟着变。随本 State 一起取消。
  ProviderSubscription<PreferencesRepository>? _preferencesWatch;

  bool _settingsRefreshScheduled = false;

  /// 偏好变了：同一帧里的多次写入合成一次，再看静态段有没有真的换。
  void _onPreferencesChanged() {
    if (_settingsRefreshScheduled) return;
    _settingsRefreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _settingsRefreshScheduled = false;
      if (!mounted) return;
      if (_ready) _jump.update(config: _readJumpConfig());
      _applySettingsToOpenResult();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 把变了的设置应用到正在显示的结果：不换查询、不动滚动位置。还没推过结果的（热槽、页面未就绪）
  /// 不用管，下一次 [_pushResults] 自带最新的静态段。
  void _applySettingsToOpenResult() {
    if (_controller == null ||
        !_ready ||
        _lastSentStaticRevision == null ||
        identical(widget.result, kPopupSearchingPlaceholderResult)) {
      return;
    }
    final PopupStaticSettingsJs settings = _buildStaticSettings();
    if (settings.revision == _lastSentStaticRevision) return;
    final bool contentChanged =
        settings.contentRevision != _lastSentContentRevision;
    final bool themeChanged = settings.themeVarsJs != _lastThemeVarsJs;
    _controller!.evaluateJavascript(
      source:
          '''
      ${_takeSettingsJs(settings).js}
      ${themeChanged ? 'window.__fushiRetoneDictColors && window.__fushiRetoneDictColors();' : ''}
      window.fushiSettingsChanged && window.fushiSettingsChanged($contentChanged);
    ''',
    );
  }

  // ── 卡片外侧的跳转条（[PopupJumpFrame]）────────────────────────────

  /// 本网页的跳转状态；跟着 WebView 搬到哪一层，就登记进哪一层的外壳。
  late final PopupJumpSource _jump = PopupJumpSource(
    runJs: (String source) {
      if (_ready) _controller?.evaluateJavascript(source: source);
    },
    evalJs: (String source) async =>
        _ready ? await _controller?.evaluateJavascript(source: source) : null,
    savePosition: (int percent) async {
      if (!mounted) return;
      await ref
          .read(preferencesRepositoryProvider)
          .setPopupNavPosition(percent);
    },
  );

  PopupJumpConfig _readJumpConfig() {
    final PreferencesRepository prefs = ref.read(preferencesRepositoryProvider);
    return PopupJumpConfig(
      display: prefs.popupNavDisplay,
      left: prefs.popupNavLeft,
      position: prefs.popupNavPosition,
      size: prefs.popupNavSize / 100,
      groups: PopupNavGroup.values.where(prefs.popupNavGroupEnabled).toSet(),
      touch: isMobilePlatform,
      scale: ref.read(themeProvider).appUiScale,
    );
  }

  /// 只有在屏上、上面没有再盖一层、真有词条的网页才画跳转条：换词时旧词条的状态不留在外面。
  void _syncJumpActive() => _jump.update(
    active:
        widget.layerOnScreen &&
        !widget.hasChildPopup &&
        !widget.lookupPending &&
        (widget.result.entries.isNotEmpty ||
            widget.result.kanjiResults.isNotEmpty),
  );

  // ── 词头行里归宿主的控件（[PopupChromeBridge]）──────────────────────

  // 订阅各占 [StateResourceScope] 的一个槽位：重挂、撤掉、随本 State 释放都只走那一处。
  static const Object _kHostChromeSlot = #hostChrome;
  static const Object _kAnkiTargetSlot = #ankiMiningTarget;
  static const Object _kProfileTargetSlot = #profileMiningTarget;
  static const Object _kSentenceContextSlot = #sentenceContext;
  static const Object _kSentenceLockSlot = #sentenceContextLock;

  Listenable? _chromeListenable;
  bool _watchesMiningTarget = false;

  /// 上次推给页面的 `fushiSetHostChrome` 实参（JSON）；文档换代时清空。
  String? _lastSentChromeJson;

  /// 最近一次点击的按钮矩形（页面坐标），「切换牌组」的菜单从这里展开。
  Rect _hostActionAnchor = Rect.zero;

  /// 订阅跟着 [PopupChromeBridge] 的声明走：宿主状态变了只重推这一段，不重建 WebView。
  void _bindHostChrome() {
    final PopupChromeBridge? chrome = widget.host.chrome;
    if (!identical(_chromeListenable, chrome?.actionsListenable)) {
      _chromeListenable = chrome?.actionsListenable;
      listenTo(_chromeListenable, _pushHostChrome, slot: _kHostChromeSlot);
    }
    final bool watch = chrome?.miningTargetSwitch ?? false;
    if (watch == _watchesMiningTarget) return;
    _watchesMiningTarget = watch;
    if (!watch) {
      releaseSlot(_kAnkiTargetSlot);
      releaseSlot(_kProfileTargetSlot);
      return;
    }
    onTeardown(
      ref
          .listenManual<AnkiUiState>(
            ankiViewModelProvider,
            (_, _) => _pushHostChrome(),
          )
          .close,
      slot: _kAnkiTargetSlot,
    );
    onTeardown(
      ref
          .listenManual<ProfileUiState>(
            profileViewModelProvider,
            (_, _) => _pushHostChrome(),
          )
          .close,
      slot: _kProfileTargetSlot,
    );
  }

  // ── 句子上下文的计数（[PopupSentenceBridge.contextCounts]）──────────

  ValueListenable<SentenceContextCounts>? _contextCounts;
  ValueListenable<bool>? _contextLocked;

  void _bindSentenceContext() {
    final ValueListenable<SentenceContextCounts>? counts =
        widget.host.sentences?.contextCounts;
    final ValueListenable<bool>? locked = widget.host.sentences?.contextLocked;
    if (identical(counts, _contextCounts) &&
        identical(locked, _contextLocked)) {
      return;
    }
    _contextCounts = counts;
    _contextLocked = locked;
    listenTo(counts, _pushSentenceContext, slot: _kSentenceContextSlot);
    listenTo(locked, _pushSentenceContext, slot: _kSentenceLockSlot);
    _pushSentenceContext();
  }

  void _pushSentenceContext() {
    if (_ready) _controller?.evaluateJavascript(source: _sentenceContextJs());
  }

  /// 草稿此刻的句数；宿主没有草稿时是 0 / 0（页面也不画加减句）。
  String _sentenceContextJs() {
    final SentenceContextCounts counts =
        _contextCounts?.value ?? kNoSentenceContext;
    return 'window.setSentenceContextMirror && '
        'window.setSentenceContextMirror(${counts.prev}, ${counts.next});'
        'window.setSentenceContextLocked && '
        'window.setSentenceContextLocked(${_contextLocked?.value ?? false});';
  }

  /// 弹窗自己补的宿主动作：切换制卡目标（配置 / 牌组，用户建议 #fiwDIpFep7）。两个视图模型
  /// 都是构造后异步装载的，装载完成前列表是空占位，按钮先画成不可点。
  List<DictionaryPopupHostAction> _ownHostActions() =>
      !(widget.host.chrome?.miningTargetSwitch ?? false)
      ? const <DictionaryPopupHostAction>[]
      : <DictionaryPopupHostAction>[
          DictionaryPopupHostAction(
            slot: PopupHeaderButton.miningTarget,
            glyph: DictionaryPopupHostGlyph.miningTarget,
            label: t.popup_header_button_mining_target,
            enabled: dictionaryPopupMiningTargetReady(
              anki: ref.read(ankiViewModelProvider),
              profiles: ref.read(profileViewModelProvider),
            ),
            onTap: () {
              final RenderObject? box = context.findRenderObject();
              if (box is! RenderBox || !box.hasSize) return;
              final Rect anchor = _hostActionAnchor;
              unawaited(
                showDictionaryPopupMiningTargetMenu(
                  context,
                  ref,
                  fushiMenuBoxPosition(box, rect: (_) => anchor),
                ),
              );
            },
          ),
        ];

  void _pushHostChrome() {
    final InAppWebViewController? controller = _controller;
    if (controller == null || !_ready) return;
    final String source = _hostChromeJs();
    if (source.isNotEmpty) controller.evaluateJavascript(source: source);
  }

  /// 把宿主控件的现状推给页面；和上次推的一样时为空串。
  String _hostChromeJs() {
    final PopupChromeBridge? chrome = widget.host.chrome;
    final String json = jsonEncode(
      chrome == null || chrome.isEmpty
          ? null
          : chrome.toJson(extra: _ownHostActions()),
    );
    if (json == _lastSentChromeJson) return '';
    _lastSentChromeJson = json;
    return 'window.fushiSetHostChrome && window.fushiSetHostChrome($json);';
  }

  /// 手柄 / 方向键驱动的词头行焦点（popup.js `fushiPopupHeadNav`）：[command] 是 enter /
  /// exit / left / right / up / down / activate / back。返回 `'head'`（焦点在这一行或「⋯」
  /// 菜单里）、`'content'`（交回正文）或 `'blocked'`（没有词头行）。
  Future<String> headNav(String command) async {
    final Object? raw = await _controller?.evaluateJavascript(
      source:
          'window.fushiPopupHeadNav'
          ' ? window.fushiPopupHeadNav(${jsonEncode(command)}) : "blocked"',
    );
    final String result = '$raw'.replaceAll('"', '');
    return result == 'head' || result == 'content' ? result : 'blocked';
  }

  /// 弹窗右键菜单盖在弹窗 WebView 上：点 WebView 即关（[WebViewMenuDismissBridge]）。
  final WebViewMenuDismissBridge _menuDismiss = WebViewMenuDismissBridge();

  @override
  void dispose() {
    // 仍处于在屏态就卸载（低内存模式关层不停驻、parkedRealms 淘汰、清栈等）：
    // 若该 WebView 握着 OS 键盘焦点，用挂载期缓存的视图句柄把 OS 焦点交回 FlutterView，
    // 避免在已失活的 context 上查 View.maybeOf。
    if (widget.layerOnScreen) {
      NativeSurfaceFocusArbiter.reclaimFlutterViewFocus(_attachedView);
    }
    _attachedView = null;
    _menuDismiss.detach();
    _jump.dispose();
    _abandonUndeliveredMines();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state != AppLifecycleState.resumed) return;
    // 范围未知：popup.js 只重问**已经探测过**的按钮，不把懒探测退化成整屏发桥。
    unawaited(_refreshMineStates());
  }

  /// 重问已渲染词条的制卡态并重画 ✓ / +。
  ///
  /// [expression] 非空 = 只刷这个词（iOS `x-success` 落账只带回词头）；null = 范围未知。
  ///
  /// 弹窗还没渲染出来（controller 未建 / 文档没就绪）时什么都不做——那种情况下下一次
  /// 查词本来就会重新探测，屏幕上也没有过期的 ✓ 挂着。
  Future<void> _refreshMineStates({String? expression}) async {
    final InAppWebViewController? controller = _controller;
    if (controller == null || !_ready || !mounted) return;
    final String target = expression == null
        ? 'null'
        : jsonEncode(<String, String>{'expression': expression});
    try {
      await controller.evaluateJavascript(
        source:
            '''(function(){
  if (typeof window.fushiRefreshMineStates === 'function') {
    window.fushiRefreshMineStates($target);
  }
})();''',
      );
    } catch (e, stack) {
      // 纯装饰态纠正，任何失败都不得冒泡打断查词（WebView 可能正在被摘除）。
      debugPrint('DictPopupWebview._refreshMineStates: $e\n$stack');
    }
  }

  /// Debug eval on THIS popup's WebView. The reader routes through its
  /// `topPopupState` (gated behind its own @visibleForTesting hook + assert) so
  /// integration tests reach the top visible popup with production's lazy
  /// resolution, avoiding a stale last-writer static.
  Future<dynamic> debugEval(String source) async =>
      _controller?.evaluateJavascript(source: source);

  /// Captures native WebView pixels, which Flutter layer screenshots omit.
  @visibleForTesting
  Future<List<int>?> debugCaptureWebView() async =>
      _controller?.takeScreenshot();

  /// Replaces the document through the same native API as initial inline data.
  @visibleForTesting
  Future<void> debugLoadDocument(String html) async {
    await _controller?.loadData(data: html);
  }

  bool _ready = false;
  bool _refreshWhenReady = false;
  int _documentGeneration = 0;

  /// BUG-3002: the result cache belongs to a document, not to this State.
  /// Navigation and native controller replacement both discard the JS realm.
  void _invalidatePopupDocument() {
    _abandonUndeliveredMines();
    _documentGeneration++;
    _renderToken++;
    _ready = false;
    _refreshWhenReady = true;
    _lastSearchTerm = null;
    _lastEntryCount = 0;
    _lastPushedResult = null;
    _lastRenderedResult = null;
    _lastPushedPending = false;
    _lastRenderedPending = false;
    _lastPushedSession = null;
    _lastRenderedSession = null;
    _lastSentStaticRevision = null;
    _lastSentRemoteStyles = null;
    _lastSentInAppExtrasKey = null;
    _lastThemeVarsJs = null;
    _entriesPayload = null;
    _lastSentArticle = null;
    _lastSentBridgeJson = null;
    _lastSentChromeJson = null;
    _jump.pageGone();
  }

  // The plugin creates separate Dart wrappers for onWebViewCreated and load
  // callbacks. Their platform controller, rather than the wrapper, is identity.
  bool _isCurrentPopupController(InAppWebViewController controller) =>
      identical(_controller?.platform, controller.platform);

  bool _isCurrentPopupDocument(
    InAppWebViewController controller,
    int generation,
  ) =>
      mounted &&
      _isCurrentPopupController(controller) &&
      _documentGeneration == generation;

  /// 一次制卡 / 覆写请求的起点，桥消息一到就调（先于落盘词典媒体等任何 await）：取本次
  /// 要走的宿主出口，并记下「是哪个弹窗、哪份文档、哪一次查词」。`onScreen` 在回包时问它
  /// 还在不在：State 已卸载（弹窗被关 / 页面被导航销毁）、文档已重载、这一层已离栈 / 停驻
  /// （热槽在两次查词之间隐身）/ 换了词都算不在（BUG-3652 续、BUG-6937）。
  ///
  /// [request] 是「高级制卡」确认触发的那一次回点：用户在同一次查词里又开了下一次「高级
  /// 制卡」也算不在——先前那张落地不能把正开着的下一次连弹窗一起关掉。
  ///
  /// 一键「+」在点下那一刻就取定了（[_beginTapSubmission]）；内容送达时弹窗可能已经停驻或
  /// 换了词，不能再按此刻的层重取。
  _MineRun _beginMine([_ConfirmRequest? request]) {
    final _MineRun? tapped = request?.run;
    if (tapped != null) return tapped;
    final AdvancedMiningSubmission? handoff = request?.handoff;
    final PopupMiningBridge? mining = widget.host.mining?.begin(
      requestCurrent: handoff?.isCurrent,
      prepare: request?.prepareFields,
      dialogClosed: handoff == null ? null : () => handoff.dialogClosed,
    );
    final MineOriginOnScreen? lookupOnScreen = mining?.settlement
        ?.captureOrigin();
    final int generation = _documentGeneration;
    final Object? platform = _controller?.platform;
    return (
      mining: mining,
      onScreen: () =>
          mounted &&
          _documentGeneration == generation &&
          identical(_controller?.platform, platform) &&
          (lookupOnScreen?.call() ?? true),
    );
  }

  /// 制卡 / 覆写 / 已制卡动作三根桥共用的收尾：交给宿主，回包时按发起时的身份 [origin]
  /// （[_beginMine]）经 [MineFailureNotice.settle] 决定失败原因由弹窗就地说还是宿主 toast。
  ///
  /// [afterHostEntered] 在 [hostCall] 同步前缀跑完之后、首个 await 之前调用（BUG-2634：
  /// 宿主担保在首个 await 前读完草稿时据此提前关「高级制卡」对话框）。
  Future<Map<String, Object?>> _runMineBridge(
    Future<MinePopupResult> Function() hostCall, {
    required MineOriginOnScreen origin,
    VoidCallback? afterHostEntered,
    _ConfirmRequest? request,
    Map<String, String> fields = const <String, String>{},
  }) async {
    final AdvancedMiningSubmission? handoff = request?.handoff;
    // 只有「高级制卡」会被后一次开窗取代；一键「+」换了词照样算数。
    final bool confirmed = request?.trip != null;
    final String? term = fields['expression'];
    request?.trip?.markDispatched();
    bool landed = false;
    Future<MinePopupResult>? background;
    try {
      final Future<MinePopupResult> pending = hostCall();
      afterHostEntered?.call();
      final MinePopupResult result = await pending;
      landed = result.accepted;
      background = result.landed;
      request?.settle(background ?? result);
      final bool stale = confirmed && handoff != null && !handoff.isCurrent();
      final Map<String, Object?> reply = MineFailureNotice.settle(
        result.toJson(),
        originOnScreen: handoff?.detached != true && !stale && origin(),
        term: term,
      );
      if (stale) reply['staleConfirmation'] = true;
      return reply;
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (error, stack) {
      if (request == null) rethrow;
      ErrorLogService.instance.log('DictPopupWebview.mineHost', error, stack);
      return MineFailureNotice.settle(
        <String, Object?>{
          'ankiConnect': false,
          'message': t.card_export_failed,
        },
        originOnScreen: !confirmed && origin(),
        term: term,
      );
    } finally {
      // 中止、异常、用户取消覆写都必须归还保留的资源。
      handoff?.captured();
      handoff?.settled(landed: landed);
      request?.settle(const MinePopupResult.told());
      request?.trip?.hostFinished(detached: handoff?.detached ?? false);
      // 有结果要说的早已把「制卡中」换成了结果；还挂着的是没有下文的。宿主还在后台写
      // 就等它写完。
      if (term != null && term.isNotEmpty) {
        unawaited(
          (background ?? Future<MinePopupResult?>.value()).then(
            (_) => FushiToast.dismissPendingMine(term),
          ),
        );
      }
    }
  }

  /// 测试入口：走与 `mineEntry` / `updateEntry` / `minedCardAction` 三根桥**同一条**
  /// 收尾（[_runMineBridge]），返回交给 popup.js 的回包。真 WebView 的 JS 桥在单测
  /// 里建不起来（假平台从不触发 onWebViewCreated），只有这条路能在 widget 测试里验证
  /// 「弹窗还在 / 已关」两种回包。
  @visibleForTesting
  Future<Map<String, Object?>> debugRunMineBridge(
    Future<MinePopupResult> Function() hostCall,
  ) => _runMineBridge(hostCall, origin: _beginMine().onScreen);

  double? _layoutWidth;
  double? _layoutHeight;

  void _capturePopupLayout(BoxConstraints constraints) {
    final double? width =
        constraints.hasBoundedWidth &&
            constraints.maxWidth.isFinite &&
            constraints.maxWidth > 0
        ? constraints.maxWidth
        : null;
    final double? height =
        constraints.hasBoundedHeight &&
            constraints.maxHeight.isFinite &&
            constraints.maxHeight > 0
        ? constraints.maxHeight
        : null;
    if (_layoutWidth == width && _layoutHeight == height) return;
    _layoutWidth = width;
    _layoutHeight = height;
    if (!_ready) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_applyPopupViewportSize());
    });
  }

  /// 文档竖向滚动条占掉的宽度（视口 px）：`innerWidth` 含滚动条、根元素 `clientWidth`
  /// 不含，两者都按视口 px 报（WebKit / Blink 的 CSS zoom 都不折算这两个值，探针实测）。
  /// overlay 滚动条为 0；BUG-1812 的 `innerWidth == 0` 态两边取不到值也按 0。
  static const String kPopupScrollbarGutterJsExpr =
      '(function(){var iw=window.innerWidth||0,'
      'cw=document.documentElement.clientWidth||0;'
      'return (iw>0&&cw>0)?Math.max(0,iw-cw):0;})()';

  bool _selectionVertical = false;

  /// 被点的字 / 链接的框（WebView 自己的坐标），顺带记下它的排向（[takeSelectionVertical]）。
  Rect _takeWireRect(List<dynamic> args, int index) {
    final Object? raw = args.length > index ? args[index] : null;
    _selectionVertical = raw is Map && raw['vertical'] == true;
    if (raw is! Map) return Rect.zero;
    return Rect.fromLTWH(
      (raw['x'] as num?)?.toDouble() ?? 0,
      (raw['y'] as num?)?.toDouble() ?? 0,
      (raw['width'] as num?)?.toDouble() ?? 1,
      (raw['height'] as num?)?.toDouble() ?? 1,
    );
  }

  /// 取走最近一次点词 / 点链接的排向：被点的字是竖排时，从它弹出的查词窗放在那一
  /// 列的左右侧。取一次就清掉——不经点词弹出的查词（右键「查词」等）不沿用上一次的。
  bool takeSelectionVertical() {
    final bool vertical = _selectionVertical;
    _selectionVertical = false;
    return vertical;
  }

  /// BUG-1812：iOS WKWebView 的 popup 文档可出现 `window.innerWidth == 0`，
  /// 即使 Flutter platform view 已有真实非零布局。把 Flutter 约束发布给弹窗 JS，
  /// 并按当前 document zoom 折回 layout px 后约束 `#entries-container`；不能直接写
  /// html/body width，否则 zoom != 1 时实占宽度会再次越过真实视口。
  ///
  /// BUG-4042（反馈 SwFjAzjBqq，macOS 查词弹窗最右的「高级制卡」按钮与第三列词典被
  /// 右缘裁掉）：Flutter 给的是平台视图**整宽**，而文档出现占位式竖向滚动条（macOS
  /// 「始终显示滚动条」/ 接鼠标时的 legacy 滚动条）时可排版宽度要再减掉 gutter。
  /// 旧算法把容器钉在整宽，内容比可见区宽出 `gutter − body 右内边距`，被视口裁掉。
  /// 减去 [kPopupScrollbarGutterJsExpr]，并在 gutter 变化（内容变长后滚动条才出现）时
  /// 经 ResizeObserver 重算。
  Future<void> _applyPopupViewportSize() async {
    final InAppWebViewController? controller = _controller;
    final double? width = _layoutWidth;
    final double? height = _layoutHeight;
    if (controller == null || width == null || width <= 0) return;
    try {
      await controller.evaluateJavascript(
        source: popupViewportScript(width, height),
      );
    } catch (e, stack) {
      // macOS WKWebView may tear down its platform controller after this
      // asynchronous call has started (for example when a lookup is cleared).
      // That is a normal lifecycle completion, not an app error. A live
      // controller failure is logged, but must not skip the first result push.
      if (!mounted || !identical(_controller, controller)) return;
      ErrorLogService.instance.log(
        'DictPopupWebview.applyPopupViewportSize',
        e,
        stack,
      );
    }
  }

  /// [_applyPopupViewportSize] 注入的脚本（宽高为 Flutter 平台视图的逻辑 px）。
  @visibleForTesting
  static String popupViewportScript(double width, double? height) {
    final String heightValue = height == null ? '0' : '$height';
    return '''(function(){
  var w = $width, h = $heightValue;
  document.documentElement.style.setProperty('--fushi-popup-viewport-width', w + 'px');
  if (h > 0) {
    document.documentElement.style.setProperty('--fushi-popup-viewport-height', h + 'px');
  }
  window.__fushiPopupViewportWidth = w;
  window.__fushiPopupViewportHeight = h;
  window.__fushiApplyPopupViewport = function(){
    var width = Number(window.__fushiPopupViewportWidth) || 0;
    var z = parseFloat(document.documentElement.style.zoom);
    if (!(z > 0) || !isFinite(z)) z = 1;
    var container = document.getElementById('entries-container');
    var gutter = $kPopupScrollbarGutterJsExpr;
    window.__fushiPopupScrollbarGutter = gutter;
    if (container && width > 0) {
      var bodyStyle = getComputedStyle(document.body);
      var leftInset = parseFloat(bodyStyle.paddingLeft) || 0;
      var rightInset = parseFloat(bodyStyle.paddingRight) || 0;
      // 整条阅读把字号倍数写在容器自己的 zoom 上：容器宽度按放大后的 px 算，要再除一次，
      // 不然 175% 时正文被撑到 1.75 倍宽、右边切掉。
      var article = window.__fushiArticle;
      var scale = article && article.scale > 0 ? article.scale : 1;
      var layoutWidth = Math.max(0, ((width - gutter) / z - leftInset - rightInset) / scale);
      container.style.width = layoutWidth + 'px';
      container.style.maxWidth = layoutWidth + 'px';
    }
    window.__fushiRelayoutPopupColumns && window.__fushiRelayoutPopupColumns();
  };
  // 竖向滚动条是内容变长后才出现的（换词 / 展开词典），宽度约束要跟着 gutter 重算。
  // 回调里只读 gutter、不写布局：重算会改 #entries-container 宽度，进而改被观察的
  // documentElement 自身尺寸。投递期间这样写，规范要求把新变化留到下一帧，浏览器就抛
  // 「ResizeObserver loop completed with undelivered notifications」，经 window.onerror
  // 桥每次查词落一条错误日志（与 popup.js 词头观察者 BUG-4106 同一机理）。所以写挪到
  // 下一帧 rAF；那一帧再核一次 gutter，期间已被别的重算追平就不重复铺。
  if (!window.__fushiPopupGutterObserver && window.ResizeObserver) {
    window.__fushiPopupGutterRaf = 0;
    window.__fushiPopupGutterObserver = new window.ResizeObserver(function(){
      if (window.__fushiPopupGutterRaf) return;
      if ($kPopupScrollbarGutterJsExpr === window.__fushiPopupScrollbarGutter) return;
      window.__fushiPopupGutterRaf = window.requestAnimationFrame(function(){
        window.__fushiPopupGutterRaf = 0;
        if ($kPopupScrollbarGutterJsExpr !== window.__fushiPopupScrollbarGutter) {
          window.__fushiApplyPopupViewport();
        }
      });
    });
    window.__fushiPopupGutterObserver.observe(document.documentElement);
  }
  window.__fushiApplyPopupViewport();
})();''';
  }

  /// 冷建 / 换文档后的首轮引导。
  ///
  /// P2-G（2026-10-20）：此前这里**串行 await 两次 eval**（caret 脚本、视口约束）之后
  /// 才推第一份结果——冷建 WebView（嵌套第三层起、低内存模式每一次）首帧前凭空多两个
  /// 平台通道往返。现在两段引导脚本与首推**连发不等**：同一个 WebView 的
  /// `evaluateJavascript` 按发出顺序执行（FIFO），caret 引擎与视口约束仍先于结果生效，
  /// 只是不再为它们的返回值空等。两段各自 catch：失败只记日志，不拖住结果渲染（视口是
  /// best-effort，与此前同语义）。
  ///
  /// 没有把 caret 脚本内联进初始 HTML：iOS / macOS 的文档由 `fushi-popup://` scheme
  /// handler 现拼、Linux 走 file:// 的 popup.html，要三处各改才能覆盖五个平台；连发
  /// 在五个平台上是同一条路径，省掉的往返一样多。
  Future<void> _completePopupLoad(
    InAppWebViewController controller,
    int generation,
  ) async {
    if (!_isCurrentPopupDocument(controller, generation)) return;
    unawaited(_evaluateCaretBootstrap(controller, generation));
    unawaited(_applyPopupViewportSize());
    _ready = true;
    // 载入期间宿主换过的能力此刻补上；没换过是 no-op。
    _offerBridgeCapabilities();
    // 先于结果：词头行一出来就带着宿主的控件，不先画一行再补按钮。
    _pushHostChrome();
    // 同样先于结果：跳转条画在哪先说好，正文里不先留一行再撤掉。
    _jump.pageReady(_readJumpConfig());
    unawaited(_pushInstantScrollPreference());
    if (_refreshWhenReady || _lastSearchTerm == null) {
      _pushResults();
    }
    _setHasChildPopupJs(widget.hasChildPopup);
    _setVisibleViewportHeightJs(widget.visibleViewportHeight);
    if (widget.bottomCoverInset > 0) {
      _setBottomCoverJs(widget.bottomCoverInset);
    }
  }

  /// [_completePopupLoad] 的 caret 引擎注入（不 await，见那里）。
  Future<void> _evaluateCaretBootstrap(
    InAppWebViewController controller,
    int generation,
  ) async {
    try {
      await controller.evaluateJavascript(source: ReaderCaretScripts.source());
    } catch (e, stack) {
      if (_isCurrentPopupDocument(controller, generation)) {
        ErrorLogService.instance.log(
          'DictPopupWebview.loadBootstrap',
          e,
          stack,
        );
      }
    }
  }

  /// renderer 死亡处置（救命动作 = 下面 [InAppWebView.onRenderProcessGone] 传了
  /// 非 null 回调，否则 Android 会连坐杀掉整个 app）。
  ///
  /// 这块表面**几乎零损失**：查询词、结果、嵌套层级栈全在 Dart
  /// （`widget.result` / 宿主的 popup 栈），WebView 只是渲染面。死掉丢的是滚动
  /// 位置和 popup.js 的角标态；重建后 [refreshCurrentResult] 会把当前结果全量
  /// 重推。flush 要做的就是把「已推过 / 已渲染过」的去重基线清空 —— 否则
  /// [refreshCurrentResult] 会认为「这个结果已经推过了」而直接早退，新 WebView
  /// 永远拿不到内容。
  late final WebViewDeathGuard _deathGuard = WebViewDeathGuard(
    surface: 'dictionary_popup',
    flushBeforeRebuild: () async {
      _controller = null;
      _invalidatePopupDocument();
    },
    afterRebuild: () {
      if (mounted) setState(() {});
    },
  );

  /// 平台视图创建失败的原因；非 null 时就地显示说明。下一次查词重新创建。
  String? _creationFailure;

  String? _lastSearchTerm;
  int _lastEntryCount = 0;
  int _renderToken = 0;

  /// 最近一次**真正发出注入**（controller 就绪、evaluateJavascript 已下发）的
  /// [DictionarySearchResult]。`!_ready` 早退分支不记录（那次没推出去）。
  /// 与 [_lastRenderedResult] 一起支撑 [refreshCurrentResult] 的去重：同一结果
  /// 不再盲目二次全量重推（此前每次查词渲染两遍、可见时刻=第二遍完成）。
  DictionarySearchResult? _lastPushedResult;

  /// 最近一次收到 `popupRendered`（render token 命中）时对应的已推结果。
  /// `identical(_lastRenderedResult, widget.result)` 即「当前结果已渲染完成，
  /// 不会再有渲染信号」——等信号的宿主必须立即按已渲染处理。
  DictionarySearchResult? _lastRenderedResult;

  /// 与 [_lastPushedResult] / [_lastRenderedResult] 配对的 `lookupPending`：同一个占位
  /// 单例在「空闲」与「查询中」两态下渲染结果不同，去重必须连这一位一起比。
  bool _lastPushedPending = false;
  bool _lastRenderedPending = false;

  /// 与上两组配对的查词会话号（[DictionaryPopupWebView.lookupSession]）。null = 本文档
  /// 还没推过 / 没渲染完过。同结果同 pending 但会话换了，也必须重推（见 didUpdateWidget）。
  int? _lastPushedSession;
  int? _lastRenderedSession;

  /// 当前这次推送是不是「还没有内容」的占位渲染（搜索期占位单例：空闲空占位或加载
  /// 指示器）。这种 DOM 的高度不是内容高度，不能拿去自适应外壳——否则复用热槽查词
  /// 时外壳先缩到加载盒子的高度、结果一到再撑开（跳一下）。
  bool get _pushedPlaceholder =>
      identical(_lastPushedResult, kPopupSearchingPlaceholderResult);

  /// The theme-derived CSS variable JS last pushed to the WebView. Used to
  /// re-inject (and only re-inject) when the app theme actually changes while
  /// the popup is open — see [didChangeDependencies].
  String? _lastThemeVarsJs;

  /// BUG-712 ③ / BUG-717 ③：最近一次已注入的静态设置负载的版本号
  /// （[PopupStaticSettingsJs.revision]）。热槽 WebView 的 `window.*` 状态跨渲染
  /// 持久，静态段（主题/字体/词典样式/自定义 CSS/开关/名单）只在版本变化时随
  /// 下一次推送重发；每次查词只发 entries + renderPopup。原来这里常驻整个 MB 级
  /// 串做全串比较，现在只存 int（builder 侧按输入 memo，同内容 ⇒ 同 revision）。
  /// 页面重载（onLoadStop）时置 null 强制重发（新页面无状态）。
  int? _lastSentStaticRevision;

  /// 与 [_lastSentStaticRevision] 同一次注入的 [PopupStaticSettingsJs.contentRevision]。
  int? _lastSentContentRevision;

  /// 最近一次注入的远端词典样式表（[DictionaryPopupResourceSource.dictionaryStyles]
  /// 的实例身份）。静态段重发会把 `window.dictionaryStyles` 换回本机样式，所以静态段
  /// 一变远端样式必须跟着重发；样式表身份变了（会话中途拉到新词典）同样重发。
  Map<String, String>? _lastSentRemoteStyles;

  /// P1-B：当前这次推送经拦截器投递的词条 JSON（UTF-8 字节）与它所属的渲染令牌。
  /// 只留最新一份——更早令牌的取回一律 404，页面那边也会按令牌作废。
  ({int token, Uint8List bytes})? _entriesPayload;

  /// P1-B：本 WebView 上拦截投递取回失败过（平台 / 文档 origin 不放行）。此后本
  /// WebView 一律走字面量投递；换文档（[_invalidatePopupDocument]）不复位——失败
  /// 原因是平台能力，换了文档也一样。
  bool _entriesFetchUnavailable = false;

  /// 同一个结果对象（三级缓存命中、热槽重推、回退重推）的 UTF-8 字节只编码一次。
  /// 连同编码时的 JSON 串身份一起记（文档的弹窗投影只算一次，串身份稳定）。
  static final Expando<({String json, Uint8List bytes})> _entriesUtf8Cache =
      Expando<({String json, Uint8List bytes})>('popupEntriesUtf8');

  static Uint8List _popupEntriesUtf8(
    DictionarySearchResult result,
    String entriesJson,
  ) {
    final ({String json, Uint8List bytes})? cached = _entriesUtf8Cache[result];
    if (cached != null && identical(cached.json, entriesJson)) {
      return cached.bytes;
    }
    final Uint8List bytes = utf8.encode(entriesJson);
    _entriesUtf8Cache[result] = (json: entriesJson, bytes: bytes);
    return bytes;
  }

  /// 本 WebView 的词条投递 URL。路径带本 State 的身份与渲染令牌：Android / Windows
  /// 的 HTTP 缓存跨 WebView 共享，令牌又是每个 State 各自计数——同一路径绝不能指向
  /// 两份不同的结果（响应另带 `no-store`，这里是第二道保险）。
  String _entriesFetchUrlFor(int renderToken) =>
      '$kPopupEntriesUrlPrefix${identityHashCode(this)}/$renderToken.json';

  /// 拦截器侧：[url] 是本 WebView 的词条投递请求时返回字节，否则 null（不是它，或
  /// 令牌已过期——过期时页面那边本来就会作废这次取回）。
  Uint8List? _entriesPayloadFor(Uri url) {
    final ({int token, Uint8List bytes})? payload = _entriesPayload;
    if (payload == null) return null;
    if (url.toString() != _entriesFetchUrlFor(payload.token)) return null;
    return payload.bytes;
  }

  /// Android / Windows 拦截器的词条投递响应：跨源（文档是 file:// / opaque origin）
  /// 必须带 `Access-Control-Allow-Origin`；`no-store` 让共享的 HTTP 缓存不留这份一次性
  /// 字节。令牌过期 / 路径不认识回 404，页面侧 `fetch` 失败，但它本来就按令牌作废。
  Future<WebResourceResponse> _entriesWebResourceResponse(Uri url) {
    final Uint8List? bytes = _entriesPayloadFor(url);
    if (bytes == null) {
      return Future<WebResourceResponse>.value(
        webViewEmptyResponse(
          contentType: 'text/plain',
          statusCode: 404,
          reasonPhrase: 'Not Found',
          headers: const <String, String>{
            'Access-Control-Allow-Origin': '*',
            'Cache-Control': 'no-store',
          },
        ),
      );
    }
    // 词条 JSON 大查询可到数 MB：经 [webViewResponse]，Android 上不走平台通道（BUG-5671）。
    return webViewResponse(
      contentType: 'application/json',
      contentEncoding: 'utf-8',
      statusCode: 200,
      reasonPhrase: 'OK',
      headers: const <String, String>{
        'Access-Control-Allow-Origin': '*',
        'Cache-Control': 'no-store',
      },
      data: bytes,
    );
  }

  /// 字体 URL 拦截器的目录白名单：只有导入字体落盘的那一个目录。
  ///
  /// 与注入侧 [buildPopupStaticSettingsJs] 用的白名单同源——两边不一致的话，会出现
  /// 「CSS 里引了某个字体，拦截器却拒绝供给」的哑失败（字体静默不生效）。
  ///
  /// 惰性解析并缓存，三个约束一起满足：
  ///   * **不每次请求都读**：`useShouldInterceptRequest` 让本 WebView 的每一条子资源
  ///     请求都进拦截器闭包，在那里 `ref.read` + 拼路径是白付的重复开销；
  ///   * **dispose 之后不碰 `ref`**：资源请求回调由平台侧驱动，完全可能在 widget 已
  ///     dispose、WebView 尚未销毁完的窗口里到达，那时 `ref.read` 会抛 StateError，
  ///     而且是在 async 回调里抛 → 未捕获异常。故先看 `mounted`；
  ///   * **AppModel 未初始化时不炸**：`appDirectory` 是 late 字段，widget 测试里的裸
  ///     AppModel 读它会抛 LateInitializationError。拿不到就返回 null，让字体分支
  ///     整个短路——真实 app 里等到 appDirectory 就绪自然会拿到，而那之前也不可能有
  ///     字体 URL 请求（URL 是注入侧产的，注入侧同样要 appDirectory）。
  List<String>? _dictionaryFontRootsCache;

  List<String>? _resolveDictionaryFontRoots() {
    final List<String>? cached = _dictionaryFontRootsCache;
    if (cached != null) return cached;
    if (!mounted) return null;
    try {
      final String appDir = ref.read(appProvider).appDirectory.path;
      return _dictionaryFontRootsCache = <String>[
        AppStorageArea.customFonts.pathUnder(appDir),
      ];
    } catch (_) {
      return null;
    }
  }

  /// 字体 URL 拦截器的**条目**白名单：当前真正配置在词典字体里的那几个文件。
  ///
  /// 取值全部委托给顶层的 [configuredDictionaryFontPaths]——与注入侧共用同一份
  /// ReaderSettings 解析入口，且那是唯一能被测试直接调到的真实取值路径。这里只补
  /// widget 生命周期守卫：`ref` 在 dispose 之后不能碰（资源请求回调由平台侧驱动，
  /// 完全可能在 widget 已 dispose、WebView 尚未销毁完的窗口里到达）。
  Set<String> _configuredDictionaryFontPaths() {
    if (!mounted) return const <String>{};
    return configuredDictionaryFontPaths(ref.read(appProvider));
  }

  /// BUG-717 ③：最近一次已注入的 in-app 固定块（句子上下文 i18n 文案 + `advancedMiningEnabled`）的键。该块只随静态段
  /// 版本（含语言切换——locale 在 builder 的 memo 键里）与「高级制卡」回调的有无变化，
  /// 此前每次查词都重发约 1-2KB。页面重载时同样置 null。
  ({
    int revision,
    bool advancedMining,
    bool crossAppAudio,
    bool preMineSentenceEdit,
    bool copySentence,
  })?
  _lastSentInAppExtrasKey;

  Future<T> _guardJsBridge<T>(
    String logTag,
    T fallback,
    ErrorLogService errorLogService,
    FutureOr<T> Function() callback,
  ) async {
    try {
      return await callback();
    } catch (e, stack) {
      errorLogService.log(logTag, e, stack);
      return fallback;
    }
  }

  /// 划词弹窗内容缩放的字号基准。CSS 写死的 px 字号对应「词典字号=16」的视觉，
  /// 故 zoom = appUiScale × (dictionaryFontSize / 16)：默认(16, 100%)时 zoom=1，
  /// 与改动前观感一致；调大词典字号或界面大小时按比例放大。CSS zoom 会按放大尺寸
  /// 重新排版栅格化（不像 FittedBox 拉位图），所以在中和器的原生密度下依旧清晰。
  static const double _popupFontBaseline = 16.0;

  /// 划词弹窗内容 CSS `zoom` 系数：跟随「界面大小」与「词典字号」一起放大，
  /// 与 Dart 侧盒子尺寸（base_source_page / dictionary_page_mixin 乘 appUiScale）一致。
  /// 默认 (appUiScale=1, fontSize=16) → 1.0，保持改动前观感。clamp 防御非法输入。
  /// 反馈 2jGkpD-iD6：调用方传的 [appUiScale] 是弹窗生效缩放 `PopupDictionaryEntry.popupUiScale`
  /// （界面大小 × 弹窗缩放系数），盒子尺寸则只乘界面大小。
  static double popupContentZoom({
    required double appUiScale,
    required double dictionaryFontSize,
  }) {
    final double raw = appUiScale * (dictionaryFontSize / _popupFontBaseline);
    if (!raw.isFinite || raw <= 0) return 1.0;
    return raw.clamp(0.3, 8.0).toDouble();
  }

  /// TODO-1353: Ctrl+滚轮缩放查词内容时词典字号的合法区间（与注入 JS 的 wheel 监听
  /// [_zoomWheelJs] 用同一组界，两侧一致）。太小看不见、太大撑爆弹窗，故双侧夹死。
  static const double _popupZoomFontMin = 8.0;
  static const double _popupZoomFontMax = 72.0;

  /// TODO-1353: 把词典字号夹进 [_popupZoomFontMin].._popupZoomFontMax（纯函数，供守卫）。
  /// 非法（非有限 / 非正）值回退到 [_popupFontBaseline]。Ctrl+滚轮回传字号落 DB 前的
  /// 权威兜底——即便 JS 侧越界也不会写坏 `dictionaryFontSize`。
  static double clampPopupZoomFontSize(double fontSize) {
    if (!fontSize.isFinite || fontSize <= 0) return _popupFontBaseline;
    return fontSize.clamp(_popupZoomFontMin, _popupZoomFontMax).toDouble();
  }

  /// TODO-1353: 单格 Ctrl+滚轮的词典字号步进（纯函数，供守卫）。[zoomIn] 为 true（滚轮
  /// 上滚 / deltaY<0）放大一档，否则缩小一档，结果经 [clampPopupZoomFontSize] 夹紧。
  /// 与 [_zoomWheelJs] 里 `fs += (deltaY<0?1:-1)` 的语义镜像。
  static double steppedPopupZoomFontSize(
    double current, {
    required bool zoomIn,
  }) {
    final double base = (current.isFinite && current > 0)
        ? current
        : _popupFontBaseline;
    return clampPopupZoomFontSize(base + (zoomIn ? 1.0 : -1.0));
  }

  /// TODO-1353: Ctrl+滚轮缩放查词内容的 wheel 监听（onLoadStop 装一次，幂等 guard）。
  /// 只拦 `e.ctrlKey` 的 wheel（普通滚动不受影响），preventDefault 抑制 WebView 自带的
  /// 页面缩放，读注入的 `window.__fushiPopupFontSize` / `__fushiPopupUiScale`（见
  /// popup_settings_injection buildPopupSettingsJs，每次注入刷新）算新字号并**就地**改
  /// documentElement.style.zoom 给即时反馈，再回调 Dart 的 `popupZoomFont` 持久化到
  /// `dictionaryFontSize`（下次开弹窗记住）。字号界与缩放界与 Dart 侧
  /// [_popupZoomFontMin]/[_popupZoomFontMax] / [popupContentZoom] 一致。
  ///
  /// TODO-1353 复诉：步进本体抽成 `window.__fushiPopupZoomStep(dir)`——Ctrl+滚轮与
  /// 「⋯」菜单里的字号 − / ＋（触屏没有 Ctrl+滚轮，这是唯一入口）共用同一
  /// 份夹紧 + 就地 zoom + 持久化路径，杜绝两处步进语义漂移。
  static final String _zoomWheelJs =
      '''
(function(){
  if (window.__fushiZoomWheelInstalled) return;
  window.__fushiZoomWheelInstalled = true;
  var MIN = 8, MAX = 72, STEP = 1;
  window.__fushiPopupZoomStep = function(dir){
    var fs = window.__fushiPopupFontSize;
    if (typeof fs !== 'number' || !isFinite(fs) || fs <= 0) fs = 16;
    fs += (dir > 0 ? STEP : -STEP);
    if (fs < MIN) fs = MIN;
    if (fs > MAX) fs = MAX;
    window.__fushiPopupFontSize = fs;
    var scale = window.__fushiPopupUiScale;
    if (typeof scale !== 'number' || !isFinite(scale) || scale <= 0) scale = 1;
    var z = scale * fs / 16;
    if (z < 0.3) z = 0.3;
    if (z > 8) z = 8;
    document.documentElement.style.zoom = z.toFixed(4);
    window.__fushiApplyPopupViewport?.();
    try { window.flutter_inappwebview.callHandler('${PopupBridge.popupZoomFont.wireName}', fs); } catch (err) {}
  };
  window.addEventListener('wheel', function(e){
    if (!e.ctrlKey) return;
    e.preventDefault();
    window.__fushiPopupZoomStep(e.deltaY < 0 ? 1 : -1);
  }, { passive: false });
})();
''';

  /// 安装 capture 阶段的键盘 + 鼠标桥；后续注入只热更新 token 表（listener 只装
  /// 一次）。热槽 WebView 跨查词长期存活，用户随时可能改键，故表必须可更新——
  /// 旧版把键表冻结在首次注入的闭包里，改键后弹窗持焦时仍按老键位响应。
  ///
  /// [hostOwnsPointer] 透传给生成器：守卫必须显式声明是哪条指针所有权下的脚本，
  /// 否则同一份断言在 Windows（指针归宿主、桥不装鼠标监听）与 Linux CI 上测的不是
  /// 同一件事（BUG-1347）。
  @visibleForTesting
  static String debugHostInputBridgeScript(
    DictionaryPopupInputSpec spec, {
    bool? hostOwnsPointer,
  }) =>
      dictionaryPopupInputBridgeScript(spec, hostOwnsPointer: hostOwnsPointer);

  void _setHostInputBridge() {
    if (_controller == null || !_ready) return;
    _controller!.evaluateJavascript(
      source: dictionaryPopupInputBridgeScript(_effectiveInputSpec),
    );
  }

  /// 实际下发给弹窗桥的输入表。宿主接了回传桥就用宿主的表；没接、且本层自己登记
  /// （[DictionaryPopupShortcutRouting.webView]）时只交回弹窗自己四个动作的键——app 内
  /// popup.js 的键盘判定是关的，弹窗持焦时这些键只能经桥回到 Dart（BUG-5968）。
  DictionaryPopupInputSpec get _effectiveInputSpec {
    if (widget.host.input case final PopupInputBridge input) {
      return input.inputSpec;
    }
    if (!_ownsShortcuts) return const DictionaryPopupInputSpec();
    return dictionaryPopupInputSpecFor(
      registry: ref.read(appProvider).shortcutRegistry,
      actions: const <ShortcutAction>{},
    );
  }

  /// 弹窗桥回传的 token：交给宿主；宿主没接且本层自己登记时交给弹窗覆盖层。
  void _onHostInputToken(String token) {
    final ValueChanged<String>? sink = widget.host.input?.onHostInputToken;
    if (sink != null) {
      sink(token);
      return;
    }
    if (!_ownsShortcuts) return;
    routeDictionaryPopupInputToken(
      registry: ref.read(appProvider).shortcutRegistry,
      token: token,
      hostSurface: null,
      onHostToken: (String _) => false,
    );
  }

  /// 开 / 关总目录（全部词条 × 词典）：快捷键 popupToggleToc
  /// （默认 T / 手柄 Select，经分派计划的弹窗覆盖层）与弹窗里词条头的目录按钮同一个入口
  /// `window.fushiPopupToggleToc`。WebView 未就绪时 no-op。
  @override
  void toggleTableOfContents() {
    if (!kPopupTocSearchFeatureEnabled) return;
    _controller?.evaluateJavascript(
      source: 'window.fushiPopupToggleToc && window.fushiPopupToggleToc();',
    );
  }

  /// 打开内容内搜索（快捷键 popupOpenFind，默认 Ctrl/⌘+F）。搜索框在网页里，快捷键却
  /// 是在 Flutter 持焦时按下的：`fushiPopupOpenFind` 只把 DOM 焦点放进输入框，系统焦点
  /// 还在 Flutter 视图上，打的字落不进去。所以真打开了就再把键盘焦点交进本 WebView
  /// （[moveKeyboardFocusIntoWebView]，等于用户点了一下弹窗，WebView 恢复到刚聚焦的
  /// 输入框）。之后按键归网页：搜索框里的 Esc / Enter 由 popup.js 处理（搜索条开着时
  /// 宿主键桥按 `__fushiPopupModalDepth` 让位），关掉搜索后宿主动作的键照旧经键桥回传。
  /// 没有词条（打不开）时不挪焦点。WebView 未就绪时 no-op。
  @override
  Future<void> openFind() async {
    if (!kPopupTocSearchFeatureEnabled) return;
    final InAppWebViewController? controller = _controller;
    if (controller == null) return;
    final Object? opened = await controller.evaluateJavascript(
      source:
          'window.fushiPopupOpenFind'
          ' ? window.fushiPopupOpenFind() === true : false',
    );
    if (!mounted || opened != true || !identical(controller, _controller)) {
      return;
    }
    await moveKeyboardFocusIntoWebView(controller);
  }

  static final String _scrollCheckJs =
      '''
(function(){
  if(!window.__fushiScrollInstalled){
    window.__fushiScrollInstalled=true;
    var t=0;
    function check(force){
      var now=Date.now();
      if(!force&&now-t<500) return;
      var sh=document.documentElement.scrollHeight;
      var st=window.scrollY||document.documentElement.scrollTop;
      var ch=window.innerHeight;
      if(sh>0&&sh-st-ch<200){
        t=now;
        window.flutter_inappwebview.callHandler('${PopupBridge.scrolledToBottom.wireName}');
      }
    }
    window.__fushiScrollCheck=check;
    window.addEventListener('scroll',function(){check(false);},true);
  }
  setTimeout(function(){window.__fushiScrollCheck(true);},0);
  setTimeout(function(){window.__fushiScrollCheck(true);},150);
})();
''';

  // BUG-802：查词弹窗把每张词条卡渲染成独立**同源** iframe（global_lookup_host.js），
  // 用户在词典正文里拖选的原生文本落在 CHILD iframe 的 `window.getSelection()` 里。桌面
  // flutter_inappwebview_windows fork 根本没实现 `getSelectedText`（channel delegate 无
  // 分支 → `NotImplemented()` → Dart 侧返回 null），移动端 `getSelectedText` 也只读顶层
  // 文档 → 两端都取不到 iframe 内选区，右键「复制/搜索」拿到空串直接早退（表现为无效）。
  // 改用已实现的 `evaluateJavascript` 递归遍历同源子 frame（无 sandbox，可跨 frame 读
  // contentWindow），返回第一个非空选区文本。`JSON.stringify` 收口成确定的字符串回传，
  // 与 [ReaderCaretScripts] 同惯例；跨源 frame 访问抛异常被 try/catch 吞成空串。
  static const String _selectedTextAcrossFramesJs = r'''
JSON.stringify((function(){
  function readSel(win){
    var out = '';
    try {
      var s = win.getSelection && win.getSelection();
      // 注音不进复制文本（popup.js __fushiSelectionPlainText，与 Yomitan 同口径）。
      if (s) out = win.__fushiSelectionPlainText ? win.__fushiSelectionPlainText(s) : String(s);
    } catch (e) {}
    if (out) return out;
    var frames;
    try { frames = win.document.querySelectorAll('iframe,frame'); } catch (e) { return ''; }
    for (var i = 0; i < frames.length; i++) {
      try { var r = readSel(frames[i].contentWindow); if (r) return r; } catch (e) {}
    }
    return '';
  }
  return readSel(window) || '';
})())
''';

  // TODO-854 M1a-2：下滑关闭弹窗的注入 JS 收口到 kPopupTopPullReleaseJs（单一真相，
  // 桌面 in-app 弹窗与 Windows 全局查词覆盖窗共用）。touch + pointer/mouse 两套识别，
  // 解决桌面 WebView2 不触发 touch 导致下滑关闭失效。
  static const String _topPullReleaseJs = kPopupTopPullReleaseJs;

  // BUG-4925：选区变成新的非空选区时上报，宿主冒泡 [PopupSelectionChangedNotification]
  // 让正文横滑检测器作废这一划（拖选区柄不再被当成滑动关闭）。
  static const String _selectionChangeReportJs = kPopupSelectionChangeReportJs;

  // TODO-1152：内容渲染完成后逼一帧合成的「表面重绘 nudge」JS。put_Bounds 增大后
  // WebView2 已按新视口重排/重栅格，但内容随即 idle、compositor 不再产帧，宿主 WGC
  // 帧池（尺寸已随 setSurfaceSize 重建为全高）采不到新暴露下半区 → 下半屏黑。改 opacity
  // 到 0.9999（肉眼不可辨）触发一次全页合成，下一帧还原：这一帧 WebView2 产出 →
  // OnFrameArrived → WGC 捕获到完整视口。opacity<1 只建立层叠上下文、不为 fixed 后代
  // 建立包含块（不像 transform），故不动图片放大 .overlay 的 fixed 定位。幂等、无害。
  static const String _surfaceRepaintNudgeJs = r'''
(function(){
  try {
    var el = document.documentElement;
    if (!el) return;
    var prev = el.style.opacity;
    el.style.opacity = '0.9999';
    requestAnimationFrame(function(){
      requestAnimationFrame(function(){ el.style.opacity = prev; });
    });
  } catch (e) {}
})();
''';

  /// TODO-1152：渲染完成后（`popupRendered`）对 WebView 表面补一次重绘 nudge，逼
  /// WebView2 产出一帧让宿主 WGC 帧池捕获完整视口，消除下半屏黑。仅在
  /// [DictionaryPopupWebView.nudgeSurfaceOnRender] 且 Windows 平台执行；其余平台/宿主
  /// 恒 no-op（原生 WebView 正常合成，改动零行为影响）。
  void _nudgeSurfaceRepaint() {
    if (!isWindowsPlatform) return;
    _controller?.evaluateJavascript(source: _surfaceRepaintNudgeJs);
  }

  /// BUG-2054：高亮被查词，并返回它在**本 WebView 视口内**的整词 bbox（CSS px），
  /// 供调用方把刚打开的子弹窗从「点击的首字符」重锚到整词矩形。
  ///
  /// selection.js 的 `highlightSelection` 早就把跨行的多段 `getClientRects()` 聚合
  /// 成一个 bbox 并 `return`（跨行选区时它的 bottom 落在**最后一行**），此前这里裸
  /// eval 把返回值丢了：子弹窗只能锚在 `getSelectionRect` 给的首字符矩形上，于是
  /// 跨行选区的子弹窗贴在第一行下方，正好盖住选区所在的第二行。与阅读器正文车道
  /// （BUG-717②/BUG-767，`reader_fushi/lookup.part.dart`）同一范式，共用
  /// [ReaderSelectionScripts] 的调用串与解析器，不另造第二份。
  ///
  /// 返回 null = 没拿到可用 bbox（无匹配 / WebView 已半销毁 / 解析失败）：调用方
  /// 保持原锚点，重锚失败绝不打断查词。
  Future<Rect?> highlightSelection(int charCount) async {
    final InAppWebViewController? controller = _controller;
    if (controller == null) return null;
    try {
      final Object? raw = await controller.evaluateJavascript(
        source:
            'window.fushiSelection?.highlightSelection ? '
            '${ReaderSelectionScripts.highlightInvocation(charCount)} : null',
      );
      return ReaderSelectionScripts.highlightRectFromResult(raw);
    } catch (e, stack) {
      // BUG-005 同根因（TODO-678）：WebView 半销毁时其 per-instance method channel
      // 已摘除，evaluateJavascript 抛 MissingPluginException。`controller != null`
      // 防不了通道已废 —— 必须 try/catch；重锚是锦上添花，绝不冒泡打断查词。
      ErrorLogService.instance.log(
        'DictPopupWebview.highlightSelection',
        e,
        stack,
      );
      return null;
    }
  }

  void clearSelection() {
    _controller?.evaluateJavascript(
      source:
          'window.fushiSelection?.clearSelection && window.fushiSelection.clearSelection()',
    );
  }

  // ── Char-level reading cursor (driven from the reader page) ──────────
  // The same window.fushiCaret as the reader, injected on load and scoped to the
  // definition body. The popup has no chrome insets (the WebView IS the popup)
  // and no fushiReader, so the cursor runs in horizontal + continuous-scroll
  // mode automatically. The reader reaches these via the popup's webViewKey.

  String _caretRingColorCss() {
    final Color accent = Theme.of(context).colorScheme.primary;
    return 'rgba(${(accent.r * 255).round()},${(accent.g * 255).round()},'
        '${(accent.b * 255).round()},0.98)';
  }

  Future<void> caretInit() async {
    if (!mounted) return;
    await _pushInstantScrollPreference();
    // No scopeSelector: the cursor navigates the whole popup (definition body,
    // headword, tags, and interactive controls), so gamepad users can reach
    // every kanji and every clickable control, not just the definition body.
    await _controller?.evaluateJavascript(
      source: ReaderCaretScripts.initInvocation(
        color: _caretRingColorCss(),
        insetTop: 0,
        insetBottom: 0,
      ),
    );
  }

  /// BUG-802：读取当前拖选文本，穿透词条卡的同源 iframe（见 [_selectedTextAcrossFramesJs]）。
  /// 替代桌面上未实现、且天然只读顶层文档的 `_controller.getSelectedText()`——右键
  /// 「复制/搜索」都靠它拿选区。空选区（或 controller 未就绪）返回空串，调用方据此早退。
  Future<String> _selectedTextAcrossFrames() async {
    final Object? raw = await _controller?.evaluateJavascript(
      source: _selectedTextAcrossFramesJs,
    );
    if (raw == null) return '';
    final String trimmed = raw.toString().trim();
    if (trimmed.isEmpty || trimmed == 'null') return '';
    try {
      final Object? decoded = jsonDecode(trimmed);
      if (decoded is String) return decoded;
    } catch (_) {
      // 某些平台已返回裸字符串（非 JSON），直接用原值。
      return raw.toString();
    }
    return '';
  }

  Future<void> _clearSelectedTextAcrossFrames() async {
    try {
      await _controller?.evaluateJavascript(
        source: r'''
        (() => {
          const clear = (win) => {
            try {
              win.getSelection()?.removeAllRanges();
              for (let i = 0; i < win.frames.length; i += 1) {
                clear(win.frames[i]);
              }
            } catch (_) {}
          };
          clear(window);
        })()
      ''',
      );
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'DictionaryPopup.clearSelectedTextAcrossFrames',
        e,
        stack,
      );
    }
  }

  Future<String> caretEnter({
    PopupCaretLanding landing = PopupCaretLanding.text,
  }) async {
    final Object? raw = await _controller?.evaluateJavascript(
      source: ReaderCaretScripts.enterInvocation(landing: landing),
    );
    return ReaderCaretScripts.moveStatus(raw);
  }

  void caretExit() {
    _controller?.evaluateJavascript(
      source: ReaderCaretScripts.exitInvocation(),
    );
  }

  /// Hide the caret ring without dropping it (user switched to the mouse).
  void caretSuspend() {
    _controller?.evaluateJavascript(
      source: ReaderCaretScripts.suspendInvocation(),
    );
  }

  /// Re-show the caret ring (user switched back to keyboard/gamepad).
  void caretResume() {
    _controller?.evaluateJavascript(
      source: ReaderCaretScripts.resumeInvocation(),
    );
  }

  Future<String> caretMove(String dir) async {
    final Object? raw = await _controller?.evaluateJavascript(
      source: ReaderCaretScripts.moveInvocation(dir),
    );
    return ReaderCaretScripts.moveStatus(raw);
  }

  Future<String> caretReanchor(String edge) async {
    final Object? raw = await _controller?.evaluateJavascript(
      source: ReaderCaretScripts.reanchorInvocation(edge),
    );
    return ReaderCaretScripts.moveStatus(raw);
  }

  /// LB/RB whole-page scroll of the popup content, re-anchoring the caret ring
  /// to the next line so the cursor follows the view. Popups never paginate, so
  /// the status is only ever 'moved'/'blocked'.
  Future<String> caretScrollPage(bool forward) async {
    final Object? raw = await _controller?.evaluateJavascript(
      source: ReaderCaretScripts.scrollPageInvocation(forward),
    );
    return ReaderCaretScripts.moveStatus(raw);
  }

  /// Jump the popup caret to the next/previous dictionary section header
  /// (Yomitan-style "go to dictionary"). [forward] true jumps to the dictionary
  /// below the cursor, false above. Returns 'moved' when a header was reached or
  /// 'blocked' when there is no further dictionary (single-dictionary results or
  /// already at the last/first section).
  Future<String> caretJumpDict(bool forward) async {
    final Object? raw = await _controller?.evaluateJavascript(
      source: ReaderCaretScripts.jumpDictInvocation(forward),
    );
    return ReaderCaretScripts.moveStatus(raw);
  }

  /// TODO-1325 #5 part1: move the ENTRY-level focus (the blue-triangle
  /// `.entry-current` indicator, driven by popup.js `fushiFocusDictionaryEntryMove`)
  /// to the next/previous word entry in a multi-entry result, scrolling it into
  /// view. [forward] true → next entry below, false → previous above. Returns
  /// 'moved' when the focus advanced or 'blocked' at the first/last entry (or a
  /// single-entry / empty result). Orthogonal to the char caret — moves only the
  /// entry indicator + viewport, never the caret ring.
  @override
  Future<String> focusEntryMove(bool forward) async {
    final Object? raw = await _controller?.evaluateJavascript(
      source:
          'window.fushiFocusDictionaryEntryMove'
          " ? window.fushiFocusDictionaryEntryMove('${forward ? 'next' : 'prev'}')"
          " : 'blocked'",
    );
    return raw?.toString() ?? 'blocked';
  }

  Future<void> caretLookup() async {
    await _controller?.evaluateJavascript(
      source: ReaderCaretScripts.lookupInvocation(),
    );
  }

  /// A / Enter "context click" at the cursor: follow a cross-reference link,
  /// click an interactive control, or look up plain text — decided by
  /// [ReaderCaretScripts.activate].
  Future<void> caretActivate() async {
    await _controller?.evaluateJavascript(
      source: ReaderCaretScripts.activateInvocation(),
    );
  }

  Future<void> caretLongPress() async {
    await _controller?.evaluateJavascript(
      source: ReaderCaretScripts.longPressInvocation(),
    );
  }

  @override
  Future<void> mineFirstVisibleEntry() async {
    await _controller?.evaluateJavascript(
      source:
          'window.fushiPopupMineFirstEntry'
          ' ? window.fushiPopupMineFirstEntry() : false',
    );
  }

  /// 手柄（dictionaryPopup scope）：播放第一个可见词条的发音——点既有发音按钮，
  /// 复用其全部音源解析/回退逻辑（与制卡同一「点按钮不另起桥」纪律）。
  @override
  Future<void> playFirstVisibleAudio() async {
    await _controller?.evaluateJavascript(
      source:
          'window.fushiPopupPlayFirstAudio'
          ' ? window.fushiPopupPlayFirstAudio() : false',
    );
  }

  /// 弹窗内容当前的 `scrollTop`（CSS px）。原地跳转 / 后退 / 前进前由宿主读一次，
  /// 存进被离开那一页的历史快照（[DictionaryPopupHistoryPage.scrollTop]）。WebView
  /// 未就绪 / 通道已废 / 返回值非数 → null，调用方按 0 处理（回来时停在顶部，只是
  /// 少恢复一次滚动位，绝不打断跳转）。
  Future<double?> currentScrollTop() async {
    final InAppWebViewController? controller = _controller;
    if (controller == null) return null;
    try {
      final Object? raw = await controller.evaluateJavascript(
        source:
            '(document.scrollingElement || document.documentElement)'
            '.scrollTop',
      );
      if (raw is num) return raw.toDouble();
      if (raw is String) return double.tryParse(raw);
      return null;
    } catch (e, stack) {
      // 与 highlightSelection 同理：半销毁的 WebView 通道已摘，evaluateJavascript
      // 抛 MissingPluginException；滚动位是锦上添花，吞掉记日志即可。
      ErrorLogService.instance.log(
        'DictPopupWebview.currentScrollTop',
        e,
        stack,
      );
      return null;
    }
  }

  /// 手柄右摇杆：连续滚动弹窗内容 [dy] CSS 像素（正=向下）。
  /// 弹窗动作统一执行体 `fushiPopupRunAction(actionId)`（与 popup.js 的键盘 / 滚轮监听、
  /// app 外宿主的手柄转发同一个）：目录菜单开着时上 / 下一个词条改为在菜单里移动、搜索条
  /// 开着时改为跳上 / 下一处命中，都在这一处判定。返回动作是否真的执行了。
  @override
  Future<bool> runPopupAction(String actionId) async {
    final Object? raw = await _controller?.evaluateJavascript(
      source:
          'window.fushiPopupRunAction'
          ' ? window.fushiPopupRunAction(${jsonEncode(actionId)}) === true'
          ' : false',
    );
    return raw == true;
  }

  @override
  Future<void> scrollContentBy(double dy) async {
    await _controller?.evaluateJavascript(
      source:
          'window.fushiPopupScrollBy'
          ' ? window.fushiPopupScrollBy(${dy.round()}) : false',
    );
  }

  /// BUG-763/766：确认「制卡前调整」原生对话框时，回 WebView 精确点中第 [idx] 个词条
  /// （`:scope > .entry` DOM 序）的制卡按钮，复用其全部制卡/查重/覆写逻辑（Dart 侧无
  /// 「制卡指定词条」直接入口——mineEntry 契约要求 JS 先构造 payload）。
  ///
  /// 返回**这次是否真的点到了那颗按钮**。BUG-2627：此前返回值（JS 侧三条
  /// `return false`：容器里一个 `.entry` 都没有 / `entries[idx]` 越界 / 该词条没有
  /// `.mine-button` 或按钮 disabled）与 `_controller == null` 一样被整个丢掉，于是
  /// 「弹窗栈在回点前被关掉」这类竞态长成同一个无声症状——对话框关了、卡没制、
  /// 零提示零日志。现在如实回传并落一条日志，调用方（`AdvancedMiningDialog`）据此
  /// 提示用户。
  /// 「回点前」这一段（下发 JS → 查重 → 取音 → 组 payload）的上限。BUG-2634：这个
  /// 超时**只盖到宿主接手为止**——宿主的 Dart 代码一旦在跑（可能在等用户从「已有卡」
  /// 操作单里选），桥就已经回过话了，再计时只会制造假失败。判据见
  /// [ConfirmMineRoundTrip]。
  static const Duration _kMineRoundTripTimeout = kMineDeliveryTimeout;

  /// 在路上的「高级制卡」确认，按一次性随机标识存（[_newConfirmToken]）。热槽可以复用：
  /// 超时的旧回点和其间的普通「+」都不能命中另一笔请求。往返结束即删。
  final Map<String, _ConfirmRequest> _confirmRequests =
      <String, _ConfirmRequest>{};

  /// 一次确认往返的标识：随回点交给 popup.js、再随那一次制卡消息带回来，用完即弃。
  /// 用随机数不用自增号——WebView 文档可能比发起它的 State 活得久，号码重来会让旧文档
  /// 迟到的回点认领新请求。
  static String _newConfirmToken() {
    final math.Random random = math.Random.secure();
    return List<String>.generate(
      16,
      (int _) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  bool Function() captureLookupIdentity() {
    final int session = widget.lookupSession;
    final int generation = _documentGeneration;
    return () =>
        mounted &&
        widget.lookupSession == session &&
        _documentGeneration == generation;
  }

  /// 「选择音频源」的候选 `[{name, variant, url}]`：弹窗 ♪ 菜单（`listWordAudioSources`
  /// 桥）与「高级制卡」的单词音频分区共用这一处，两边列出来的永远是同一份。
  /// [request] 是整个词条上下文（BUG-5946），TTS 兜底按它念。
  Future<List<Map<String, String>>> listWordAudioChoices(
    WordAudioRequest request,
  ) async {
    if (widget.resourceSource != null) {
      // 别的设备的结果：「选择音频源」只剩那台设备给的默认一条。
      final String? url = await _resolveWordAudio(request);
      return <Map<String, String>>[
        if (url != null && url.isNotEmpty)
          <String, String>{
            'name': '',
            'variant': '',
            'url': url,
            kWordAudioChoiceSourceIndexKey: '-1',
          },
      ];
    }
    return listWordAudioWebViewChoices(ref.read(appProvider), request);
  }

  /// 只重新解析第 [sourceIndex] 个音频源（「高级制卡」确认时刷新互联源的短时令牌）。
  /// 别的设备的结果没有可刷新的源，回空列表（调用方退回打开时那条）。
  Future<List<Map<String, String>>> listWordAudioChoicesForSource(
    WordAudioRequest request,
    int sourceIndex,
  ) async {
    if (widget.resourceSource != null) return const <Map<String, String>>[];
    return listWordAudioWebViewChoicesForSource(
      ref.read(appProvider),
      request,
      sourceIndex,
    );
  }

  /// 一键「+」的提交（popup.js `beginMineSubmission`）。[raw] 是 `{phase, id, …}`：
  /// `begin` 点下「+」，同步冻结；`commit` 查过重、确定直接制卡，偏好是「制卡后关闭」就在
  /// 这里收起弹窗；`end` 页面那头走完了。
  void _onMineSubmission(Object? raw) {
    if (raw is! Map) return;
    final Object? id = raw['id'];
    if (id is! String || id.isEmpty) return;
    switch (raw['phase']) {
      case 'begin':
        _beginTapSubmission(id, raw);
      case 'commit':
        final _ConfirmRequest? request = _confirmRequests[id];
        if (request == null) return;
        _settleOnSubmit(request, overwrite: raw['overwrite'] == true);
        request.deadline?.restart();
      case 'end':
        final _ConfirmRequest? request = _confirmRequests[id];
        if (request == null || request.trip != null) return;
        _forgetTap(id);
        if (!request.claimed) {
          final bool failed = raw['failed'] == true;
          // 弹窗还在、页面也说了就不说第二遍。
          final bool told = raw['shown'] == true && request.run!.onScreen();
          _closeUndelivered(request, failed: failed && !told);
        }
        _signalMinesDelivered();
    }
  }

  /// 一键「+」走完了（或放弃了）：销掉登记，页面能力降回此刻这一层真正接着的。
  void _forgetTap(String id) {
    _confirmRequests.remove(id)?.deadline?.cancel();
    if (mounted && _offerBridgeCapabilities()) _pushResults(forceFull: true);
  }

  void _armDeliveryDeadline(String id, _ConfirmRequest request) {
    request.deadline = MineDeliveryDeadline(
      visible: () => !request.announced && request.run!.onScreen(),
      onExpired: () {
        // 已经到宿主手上的由宿主收尾，等页面说 end。
        if (request.claimed) return;
        _forgetTap(id);
        _closeUndelivered(request, failed: true);
        _signalMinesDelivered();
      },
    );
  }

  void _beginTapSubmission(String id, Map<dynamic, dynamic> raw) {
    final PopupMiningBridge? mining = widget.host.mining;
    if (mining?.onMineEntry == null || _confirmRequests.containsKey(id)) return;
    AdvancedMiningSubmission? handoff;
    try {
      handoff =
          mining!.createSubmission?.call() ??
          AdvancedMiningSubmission(captureLookupIdentity());
      handoff.begin(
        MiningRequestOverrides.readFrom(<String, dynamic>{
              MiningRequestOverrides.wireKey:
                  raw[MiningRequestOverrides.wireKey],
            }) ??
            const MiningRequestOverrides(),
      );
    } on Object catch (error, stack) {
      // 冻结不了就不带快照：宿主收到内容时当场取，取不到由它报失败。
      ErrorLogService.instance.log(
        'DictPopupWebview.mineSubmission',
        error,
        stack,
      );
      handoff = null;
    }
    final _ConfirmRequest request = _ConfirmRequest.tap(
      run: _beginMine(),
      host: widget.host,
      handoff: handoff,
      fields: <String, String>{
        'expression': raw['expression']?.toString() ?? '',
        'reading': raw['reading']?.toString() ?? '',
      },
      foreignResult: widget.resourceSource != null,
    );
    _confirmRequests[id] = request;
    _armDeliveryDeadline(id, request);
  }

  /// 条件允许就现在收起弹窗，并说一声「制卡中」——弹窗没了，页内按钮的状态也看不见了。
  void _settleOnSubmit(_ConfirmRequest request, {required bool overwrite}) {
    final bool settled =
        request.run?.mining?._settleOnSubmit?.call(
          request.fields,
          request.landing.future,
          overwrite: overwrite,
        ) ??
        false;
    if (!settled) return;
    request.announced = true;
    _showMinePending(request.fields);
  }

  /// 宿主跑完同步前缀、已经接走内容。「高级制卡」：偏好是制卡后关闭时窗口先关，底下的弹窗
  /// 与播放跟着收；否则按宿主的担保决定是提前关窗还是只解除超时。一键「+」在提交时
  /// （`commit`）已经收过。
  void _hostTookPayload(
    _ConfirmRequest? request,
    PopupMiningBridge? mining,
    Map<String, String> fields, {
    required bool overwrite,
  }) {
    final ConfirmMineRoundTrip? trip = request?.trip;
    if (request == null || trip == null) return;
    final bool settles =
        mining?._settleOnSubmit?.call(
          fields,
          request.landing.future,
          overwrite: overwrite,
        ) ??
        false;
    if (!settles) {
      request.hostStarted();
      return;
    }
    _showMinePending(fields);
    trip.markPayloadConsumed();
  }

  /// [raw] 这份内容要走的宿主出口：带着一键「+」标识的走点下时取定的那份。
  PopupMiningBridge? _exitsFor(Object? raw) =>
      (raw is Map
          ? _confirmRequests[raw['__fushiConfirmId']]?.run?.mining
          : null) ??
      widget.host.mining;

  static void _showMinePending(Map<String, String> fields) =>
      FushiToast.showMine(
        msg: t.card_mining_pending,
        status: MineToastStatus.pending,
        term: fields['expression'],
        reading: fields['reading'],
      );

  /// 内容没能交到宿主手上的一笔：归还它占着的东西；[failed] 时说出来，不让卡悄悄没了。
  void _closeUndelivered(_ConfirmRequest request, {required bool failed}) {
    request.handoff
      ?..captured()
      ..settled(landed: false);
    request.settle(const MinePopupResult.told());
    final String term = request.fields['expression'] ?? '';
    if (failed) {
      MineFailureNotice.settle(
        <String, Object?>{
          'ankiConnect': false,
          'message': t.card_export_failed,
        },
        originOnScreen: false,
        term: term,
      );
    }
    if (request.announced) FushiToast.dismissPendingMine(term);
  }

  /// 弹窗文档要没了（State 销毁 / 重载）：还没把内容送出来的「+」不会再有下文，逐笔报失败。
  /// 已经交给宿主的不受影响，由宿主写完。
  void _abandonUndeliveredMines() {
    final List<_ConfirmRequest> lost = <_ConfirmRequest>[];
    _confirmRequests.removeWhere((String _, _ConfirmRequest request) {
      if (request.trip != null) return false;
      request.deadline?.cancel();
      if (!request.claimed) lost.add(request);
      return true;
    });
    _signalMinesDelivered();
    if (lost.isEmpty) return;
    // 正在拆 widget 树，提示要等这一轮拆完再进 overlay。
    scheduleMicrotask(() {
      for (final _ConfirmRequest request in lost) {
        _closeUndelivered(request, failed: true);
      }
    });
  }

  Completer<void>? _minesDelivered;

  /// 还有「+」的内容没送出来时非 null，送完（或放弃）时完成。这期间页面文档必须活着，
  /// 弹窗栈据此不拆这一层（[DictionaryPopupController]）。
  @override
  Future<void>? get undeliveredMines =>
      _confirmRequests.values.any(
        (_ConfirmRequest r) => r.trip == null && !r.claimed,
      )
      ? (_minesDelivered ??= Completer<void>()).future
      : null;

  void _signalMinesDelivered() {
    if (undeliveredMines != null) return;
    _minesDelivered?.complete();
    _minesDelivered = null;
  }

  /// 查重 / 反查要问谁：正在制卡的那个词问点下「+」时的宿主——这一层可能已经停驻，此刻挂的
  /// 是不查重的空壳。
  PopupMiningBridge? _miningFor(String expression, String reading) {
    for (final _ConfirmRequest request in _confirmRequests.values) {
      if (request.run != null &&
          !request.claimed &&
          request.fields['expression'] == expression &&
          request.fields['reading'] == reading) {
        return request.run!.mining;
      }
    }
    return widget.host.mining;
  }

  _ConfirmRequest? _confirmationFor(
    Map<dynamic, dynamic> raw, {
    bool probe = false,
  }) {
    final Object? id = raw['__fushiConfirmId'];
    if (id == null) return null;
    final _ConfirmRequest? request = _confirmRequests[id];
    if (request == null || request.claimed) {
      throw const _ExpiredConfirmation();
    }
    // queueOverwrite 拒收后仍要由同一次点击发起 minedCardAction。
    if (!probe) {
      request.claimed = true;
      _signalMinesDelivered();
    }
    // 收到带标识的 payload 就说明桥已返回。字典媒体落盘也不受桥超时限制。
    request.trip?.markHostEntered();
    return request;
  }

  // 落盘外字等准备步骤也可能失败。过期的回点已经报过错，不再画第二条提示。
  Map<String, Object?> _failedConfirmation(Object? raw) {
    if (raw is! Map || raw['__fushiConfirmId'] == null) {
      return MinePopupResult.error().toJson();
    }
    final _ConfirmRequest? request = _confirmRequests[raw['__fushiConfirmId']];
    final _MineRun? tapped = request?.run;
    if (tapped != null) _closeUndelivered(request!, failed: false);
    return MineFailureNotice.settle(
      {'ankiConnect': false, 'message': t.card_export_failed},
      originOnScreen: tapped?.onScreen() ?? false,
      term: raw['expression']?.toString(),
    );
  }

  Map<String, String> _withConfirmMineOverrides(
    _ConfirmRequest? request,
    Map<String, String> fields,
  ) {
    fields.remove('__fushiConfirmId');
    if (request == null) return fields;
    final Map<String, String> merged = applyConfirmMineChoices(
      fields,
      overrides: request.overrides,
      wordAudioUrl: request.audio,
    );
    final AdvancedMiningSubmission? handoff = request.handoff;
    return handoff == null ? merged : AdvancedMineFields(merged, handoff);
  }

  /// [releaseWhenPayloadConsumed]：本次往返的宿主是否保证**在首个 `await` 之前**把
  /// 草稿 / 制卡上下文同步读完。
  ///
  /// * 视频车道（mixin 的 `_openAdvancedMiningDialog`）传 true：`_onMineEntryImpl`
  ///   保留原来的提前自动关闭时机。锁帧与缓存由 handoff 单独保留到引擎接管。
  /// * 阅读器仍等落地自动关闭。手动退出时，读取的是提交时的独立快照，
  ///   宿主可以在接管请求后先释放查词层，无需等前一张卡写完。
  ///
  /// [overrides]：「高级制卡」对话框里用户为这张卡做的调整。只并进**本次往返**回点
  /// 出来的 `mineEntry` / `updateEntry` / `minedCardAction` 桥调用的 fields（见
  /// [_withConfirmMineOverrides]），往返结束即清。
  ///
  /// [wordAudioUrl]：同一往返选定的单词音频（null = 不改，空串 = 不要），语义见
  /// `AdvancedMiningConfirm`。
  Future<bool> mineEntryByIndex(
    int idx, {
    String slot = kPopupMineSlot,
    required bool releaseWhenPayloadConsumed,
    MiningRequestOverrides? overrides,
    String? wordAudioUrl,
    AdvancedMiningSubmission? handoff,
  }) async {
    final InAppWebViewController? controller = _controller;
    if (controller == null || (handoff != null && !handoff.isCurrent())) {
      ErrorLogService.instance.log(
        'DictPopupWebview.mineEntryByIndex',
        'original lookup gone before the confirm round-trip',
        StackTrace.current,
      );
      return false;
    }
    final ConfirmMineRoundTrip trip = ConfirmMineRoundTrip(
      preHostTimeout: _kMineRoundTripTimeout,
    );
    final String id = _newConfirmToken();
    _confirmRequests[id] = _ConfirmRequest.confirm(
      trip,
      releaseWhenPayloadConsumed,
      overrides == null || overrides.isEmpty ? null : overrides,
      wordAudioUrl,
      handoff,
      prepareFields: widget.host.mining?.prepareFields?.call(),
    );
    try {
      // popup.js 那头的 promise 在 mine 按钮的 onclick（查重 → 取音 → mineEntry
      // 回执）跑完后才 resolve；三条「没点到」的 return false 是同步的。
      final Future<bool> landed = controller
          .callAsyncJavaScript(
            functionBody:
                'return await (window.fushiPopupMineEntryByIndex'
                ' ? window.fushiPopupMineEntryByIndex('
                'entryIndex, null, slot, confirmId) : false);',
            arguments: <String, dynamic>{
              'entryIndex': idx,
              'slot': slot,
              'confirmId': id,
            },
          )
          .then<bool>(
            (CallAsyncJavaScriptResult? result) {
              if (result?.error != null) {
                ErrorLogService.instance.log(
                  'DictPopupWebview.mineEntryByIndex',
                  'popup.js threw during the confirm round-trip: ${result!.error}',
                  StackTrace.current,
                );
                return false;
              }
              final Object? raw = result?.value;
              // WebView 桥按平台可能回 bool / 'true' / 1，统一折成一个判据。
              final bool clicked =
                  raw == true ||
                  raw == 1 ||
                  raw.toString().toLowerCase() == 'true';
              if (!clicked) {
                ErrorLogService.instance.log(
                  'DictPopupWebview.mineEntryByIndex',
                  'popup.js refused to click entry #$idx (entry or mine button gone)',
                  StackTrace.current,
                );
              }
              return clicked;
            },
            onError: (Object e, StackTrace stack) {
              // 半销毁的 WebView 通道已摘（MissingPluginException）或对话框关窗后弹窗被
              // 关栈 / 重建让 promise 死在半路：记日志，按「没点到」回——若此时任务已被
              // 接受，下面的赛跑早已返回 true，这里只剩一条日志。
              ErrorLogService.instance.log(
                'DictPopupWebview.mineEntryByIndex',
                e,
                stack,
              );
              return false;
            },
          );
      final ConfirmMineOutcome outcome = await trip.run(landed);
      if (outcome == ConfirmMineOutcome.bridgeTimedOut) {
        ErrorLogService.instance.log(
          'DictPopupWebview.mineEntryByIndex',
          'popup bridge did not even reach the host within '
              '${_kMineRoundTripTimeout.inSeconds}s (half-dead WebView channel); '
              'this is NOT "the host is slow" — once the host is in there is no deadline',
          StackTrace.current,
        );
      }
      return outcome.clickedOrAccepted;
    } finally {
      _confirmRequests.remove(id);
    }
  }

  /// 收藏夹一键制卡：在**当前已渲染的结果**里为 [expression] / [reading] 挑词条，取回
  /// 与手动点「+」逐字段相同的制卡 payload（popup.js `fushiPopupBuildMinePayloadFor`
  /// → `buildMinePayload`）。不点按钮、不走 `mineEntry` 桥、不画任何 UI——落卡与句子
  /// 媒体由调用方负责（调用方还须先 [writeDictionaryMediaCache] 落外字字节）。
  ///
  /// 没有词条 / WebView 已摘 / JS 抛错 / 超时 → null（失败原因写 [ErrorLogService]）。
  /// 值一律折成字符串，与 `mineEntry` 桥交给宿主的字段形状一致（null → 空串）。
  Future<Map<String, String>?> buildMinePayloadFor({
    required String expression,
    required String reading,
    Duration timeout = _kMineRoundTripTimeout,
  }) => _buildPayloadViaJs(
    // 参数经 jsonEncode 内联成 JS 字面量（与本文件其余注入同法），不依赖各平台
    // `arguments` 通道的实现差异。
    functionBody:
        'return await (window.fushiPopupBuildMinePayloadFor'
        ' ? window.fushiPopupBuildMinePayloadFor('
        '${jsonEncode(expression)}, ${jsonEncode(reading)})'
        ' : null);',
    logTag: 'DictPopupWebview.buildMinePayloadFor',
    timeout: timeout,
  );

  /// 「高级制卡」字段预填（反馈 -K86qlwBg6）：取回第 [idx] 个词条（与
  /// [mineEntryByIndex] 同一套 DOM 序）的「+」**点下去会发出的那份** payload
  /// （popup.js `fushiPopupBuildMinePayloadByIndex`），不点按钮、不走 `mineEntry` 桥。
  /// 失败 → null（失败原因写 [ErrorLogService]）。
  Future<Map<String, String>?> buildMinePayloadByIndex(
    int idx, {
    String slot = kPopupMineSlot,
    Duration timeout = _kMineRoundTripTimeout,
  }) => _buildPayloadViaJs(
    functionBody:
        'return await (window.fushiPopupBuildMinePayloadByIndex'
        ' ? window.fushiPopupBuildMinePayloadByIndex('
        '$idx, ${jsonEncode(slot)}) : null);',
    logTag: 'DictPopupWebview.buildMinePayloadByIndex',
    timeout: timeout,
  );

  /// 当前推给 WebView 的结果是否就是 [result] 且已经渲染完一遍（收到了它那一轮的
  /// `popupRendered`）。宿主据此确认 [PopupLayoutBridge.onRendered] 报的是哪份结果，不把旧结果的迟到
  /// 复报当成新结果画好了。
  bool hasRenderedResult(DictionarySearchResult result) =>
      identical(_lastRenderedResult, result);

  /// 拍板台 rf--UcsGta-overlay：按词条身份（表记 / 读音 / 命中文本）在当前已渲染的结果
  /// 里找回词条的 DOM 序（popup.js `fushiPopupEntryDomIndexFor`），即
  /// [mineEntryByIndex] / [buildMinePayloadByIndex] 用的那套下标。尾批词条还在分片
  /// 渲染时回 -2（`kPopupEntryIndexStillRendering`，等下一次 `popupRendered` 再问），找不到 /
  /// WebView 不在 / 出错回 -1。
  Future<int> entryDomIndexFor({
    required String expression,
    required String reading,
    required String matched,
    Duration timeout = _kMineRoundTripTimeout,
  }) async {
    final InAppWebViewController? controller = _controller;
    if (controller == null) return -1;
    try {
      final CallAsyncJavaScriptResult? result = await controller
          .callAsyncJavaScript(
            functionBody:
                'return window.fushiPopupEntryDomIndexFor'
                ' ? window.fushiPopupEntryDomIndexFor(expression, reading, matched)'
                ' : -1;',
            arguments: <String, Object?>{
              'expression': expression,
              'reading': reading,
              'matched': matched,
            },
          )
          .timeout(timeout);
      if (result?.error != null) {
        ErrorLogService.instance.log(
          'DictPopupWebview.entryDomIndexFor',
          'popup.js threw while locating the entry: ${result!.error}',
          StackTrace.current,
        );
        return -1;
      }
      final Object? raw = result?.value;
      if (raw is num) return raw.toInt();
      return int.tryParse(raw?.toString() ?? '') ?? -1;
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'DictPopupWebview.entryDomIndexFor',
        e,
        stack,
      );
      return -1;
    }
  }

  /// 跑一段返回 payload 对象的 JS，值一律折成字符串（与 `mineEntry` 桥同形）。
  Future<Map<String, String>?> _buildPayloadViaJs({
    required String functionBody,
    required String logTag,
    required Duration timeout,
  }) async {
    final InAppWebViewController? controller = _controller;
    if (controller == null) return null;
    try {
      final CallAsyncJavaScriptResult? result = await controller
          .callAsyncJavaScript(functionBody: functionBody)
          .timeout(timeout);
      if (result?.error != null) {
        ErrorLogService.instance.log(
          logTag,
          'popup.js threw while building the payload: ${result!.error}',
          StackTrace.current,
        );
        return null;
      }
      final Object? raw = result?.value;
      if (raw is! Map) return null;
      return raw.map<String, String>(
        (dynamic k, dynamic v) => MapEntry<String, String>(
          k.toString(),
          v == null ? '' : v.toString(),
        ),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log(logTag, e, stack);
      return null;
    }
  }

  Future<void> caretRefresh({
    PopupCaretLanding landing = PopupCaretLanding.text,
  }) async {
    await _controller?.evaluateJavascript(
      source: ReaderCaretScripts.refreshInvocation(landing: landing),
    );
  }

  /// Resolves the word audio into a URL popup.js can play directly with an HTML5
  /// `<audio>` element (remote `http(s)://` pass-through, local file → base64
  /// `data:` URL). Shared single source of truth with the overlay + auto-read so
  /// every surface plays word audio the same way (see [resolveWordAudioWebViewUrl]).
  /// 制卡前要落进本机 Anki 媒体缓存的词典媒体清单（`fields['dictionaryMedia']`）。
  /// 结果来自别的设备时返回空清单：本机没有那部词典，卡也由那台设备用它自己的
  /// 词典与 Anki 落地。
  ///
  /// [foreignResult]：点下「+」时记的来源；这一层可能已经停驻 / 换词，不看此刻挂的是什么。
  String _dictionaryMediaForLocalMining(
    Map<String, String> fields, {
    bool? foreignResult,
  }) => foreignResult ?? widget.resourceSource != null
      ? ''
      : (fields['dictionaryMedia'] ?? '');

  Future<String?> _resolveWordAudio(WordAudioRequest request) async {
    if (request.isEmpty) return null;
    final DictionaryPopupResourceSource? resources = widget.resourceSource;
    if (resources == null) {
      return resolveWordAudioWebViewUrl(ref.read(appProvider), request);
    }
    // 结果来自别的设备：♪ 也问那台设备（本机音频源未必有、也不是同一份配置），
    // 整个词条上下文一起上送。
    return audioRefToWebViewUrl(await resources.wordAudioRef(request));
  }

  /// BUG-1093：等待 JS 真实播放结果的 pending 表。`evaluateJavascript` 不会 await
  /// JS Promise，之前本方法无条件返回 true——WebView2 的 autoplay 策略在 document
  /// 尚无 user activation 时把首次 `audio.play()` 静默 reject（Windows fork 不解析
  /// `mediaPlaybackRequiresUserGesture`），Dart 兜底永不触发、彻底无声且零日志。
  /// 现在 popup.js 播完经 `wordAudioPlayed` 桥回报 `(token, ok)`，按 token 兑现。
  int _wordAudioPlayToken = 0;
  final Map<int, Completer<bool>> _pendingWordAudioPlays =
      <int, Completer<bool>>{};

  /// popup.js 侧 `audio.play()` 结果最长等待。data:/已缓存 URL 即刻回报；远端 URL
  /// 要等首帧可播（play() resolve），弱网下给足余量。超时按失败处理走 Dart 兜底。
  static const Duration _kWordAudioPlayReportTimeout = Duration(seconds: 5);

  /// 自动发音的 WebView 播放目标：**本次查词那一层**的 state，在解析完音频、真正要播
  /// 时才经 [resolve] 取（BUG-5278）。
  ///
  /// 不能在触发自动发音的当下取：自动发音在查词结果一到就触发，同一帧新建的层此刻
  /// state 可能还没挂上；更不能用「最上层**可见**弹窗」——本层这时还挂在「等首帧渲染
  /// 再翻出」上、尚不可见，拿到的是 null（顶层查词）或下面那层旧弹窗（嵌套查词）。
  /// 两种情况都让自动发音错过弹窗 `<audio>` 快路径、回落 media_kit（每次播放重建 mpv，
  /// 首次还要先排完静音预热）——「第一次自动发音要等一会」。
  ///
  /// [resolve] 回 null（层已关 / 未挂载）时答 false，[playResolvedLookupAudio] 回落
  /// Dart 播放器，不会无声。
  static Future<bool> Function(String url) lazyWordAudioPlayer(
    DictionaryPopupWebViewState? Function() resolve,
  ) => (String url) async {
    final DictionaryPopupWebViewState? state = resolve();
    if (state == null || !state.mounted) return false;
    return state.playWordAudioUrl(url);
  };

  /// Auto-read entry point: drives the popup's own `<audio>` element to play an
  /// already-resolved URL (from [resolveWordAudioWebViewUrl]). Returns whether
  /// playback truly started — false when the WebView is not ready, the JS side
  /// is missing, `audio.play()` rejected (autoplay policy, decode error), or the
  /// result never came back — so the Dart caller can fall back to its player and
  /// never lose auto-read (Never break userspace, BUG-1093).
  Future<bool> playWordAudioUrl(String url) async {
    final InAppWebViewController? controller = _controller;
    if (controller == null || !_ready || url.isEmpty) return false;
    final int token = ++_wordAudioPlayToken;
    final Completer<bool> completer = Completer<bool>();
    _pendingWordAudioPlays[token] = completer;
    try {
      // BUG-1204：与 app 外 host 同一契约——回报第三个参数 = 失败原因（popup.js 存在
      // window.__fushiWordAudioLastError 上），让 app 内首播失败也能定位到 DOMException
      // 名字，而不是只看到一个 false。
      await controller.evaluateJavascript(
        source:
            '''
(function () {
  var reason = function () {
    try { return String(window.__fushiWordAudioLastError || ''); }
    catch (_) { return ''; }
  };
  var report = function (ok, why) {
    try {
      window.flutter_inappwebview.callHandler('${PopupBridge.wordAudioPlayed.wireName}', $token, ok === true,
          String(why == null ? reason() : why));
    } catch (_) { /* bridge gone: Dart side times out and falls back */ }
  };
  try {
    var play = window.__fushiPlayWordAudioUrl;
    if (!play) { report(false, 'PlayFunctionMissing'); return; }
    Promise.resolve(play(${jsonEncode(url)}))
        .then(function (r) { report(r === true); },
              function (e) { report(false, (e && e.name) || 'PlayThrew'); });
  } catch (e) { report(false, (e && e.name) || 'EvalThrew'); }
})();
''',
      );
      return await completer.future.timeout(_kWordAudioPlayReportTimeout);
    } on TimeoutException {
      return false;
    } catch (_) {
      // evaluateJavascript threw (controller torn down mid-flight): treat as a
      // normal "WebView could not play" so the caller falls back.
      return false;
    } finally {
      _pendingWordAudioPlays.remove(token);
    }
  }

  // No dispose() override that disposes _controller here.
  //
  // The InAppWebView widget owns its InAppWebViewController and disposes it
  // during its OWN unmount. Since build() returns InAppWebView directly, that
  // widget is a child element of this State, and Flutter unmounts children
  // before their parent — so the controller is already disposed by the time
  // this State would dispose. Calling _controller!.dispose() here was a double
  // dispose: a harmless no-op on Android/iOS, but a hard FlutterError on the
  // Windows fork, whose disposeChannel() asserts the channel isn't already
  // disposed ("WindowsInAppWebViewController was used after being disposed").
  // Let the widget own the controller lifecycle on every platform.

  /// 渲染后安装滚动钩子。结果不变而宿主新增能力时，只补装新需要的钩子。
  String _scrollHooksJs({AppPopupBridgeHost? previous}) {
    bool install(PopupBridge bridge) =>
        widget.host.supports(bridge) && previous?.supports(bridge) != true;
    return <String>[
      if (install(PopupBridge.scrolledToBottom)) _scrollCheckJs,
      if (install(PopupBridge.popupHostScroll)) kWebViewHostScrollReportJs,
    ].join('\n');
  }

  /// 只有能力集合改变才重新下发，宿主在 build 中重建的闭包不影响能力。
  /// 输入与布局独立同步；尤其不能因翻页后撤掉触底回调而丢失滚动位。
  ///
  /// 比的是页面手里那一份（[_offeredBridges]）与现在该给的，不比新旧 widget：还有「+」没走完时
  /// 该给的不只由 widget 决定，走完了再降回去也没有新 widget 可比。返回要不要重画按钮。
  /// [freshDocument]：刚载入的文档，什么能力都还没收到，必发一次。
  bool _offerBridgeCapabilities({InAppWebViewController? freshDocument}) {
    final InAppWebViewController? controller =
        freshDocument ?? (_ready ? _controller : null);
    if (controller == null) return false;
    if (freshDocument != null) _offeredBridges = null;
    final PopupBridgeHost host =
        _DeliveringPopupBridgeHost(widget.host, <PopupBridgeHost>[
          for (final _ConfirmRequest request in _confirmRequests.values)
            if (request.host case final AppPopupBridgeHost atTap) atTap,
        ]);
    final Set<PopupBridge> offer = <PopupBridge>{
      for (final PopupBridge bridge in PopupBridge.values)
        if (host.supports(bridge)) bridge,
    };
    final Set<PopupBridge>? offered = _offeredBridges;
    if (offered != null && setEquals(offered, offer)) return false;
    _offeredBridges = offer;
    controller.evaluateJavascript(source: popupBridgeCapsScript(host));
    return offered != null &&
        PopupBridge.values.any(
          (PopupBridge bridge) =>
              offered.contains(bridge) != offer.contains(bridge) &&
              bridge.group != PopupBridgeGroup.layout &&
              bridge.group != PopupBridgeGroup.input,
        );
  }

  /// 已经下发给当前页面文档的能力；null = 还没发过。
  Set<PopupBridge>? _offeredBridges;

  @override
  void didUpdateWidget(DictionaryPopupWebView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.result, widget.result)) _creationFailure = null;
    final bool rebuildButtons = _offerBridgeCapabilities();
    _bindHostChrome();
    _pushHostChrome();
    _syncJumpActive();
    _bindSentenceContext();
    if (rebuildButtons || oldWidget.result != widget.result) {
      _pushResults(forceFull: rebuildButtons);
    } else if (widget.lookupSession != _lastPushedSession &&
        !identical(widget.result, kPopupSearchingPlaceholderResult)) {
      // 同一个结果对象、新的查词会话（本地缓存命中时同词再查拿回同一实例，宿主在同一帧
      // 里走完 复位→beginTop→fillResult，WebView 只看到 A→A）：必须当新会话全量重推，
      // 否则不归零滚动、旧 DOM 原样翻出。占位单例不在此推——搜索期不推送（mixin 约定），
      // 真结果到达时按结果身份变化推。
      _pushResults();
    } else if (oldWidget.lookupPending != widget.lookupPending) {
      // 结果对象没变、查询状态变了：复用热槽查词（占位单例 → 占位单例）激活时翻 true，
      // 停驻 / 结果前被关掉时翻 false。只比结果身份会漏掉这两次，页面要么收不到
      // 「真的在查」，要么停驻后加载动画一直转。占位渲染很轻（空盒子），全量推即可。
      _pushResults();
    } else if (_ready &&
        !identical(oldWidget.host.layout, widget.host.layout)) {
      final String hooks = _scrollHooksJs(previous: oldWidget.host);
      if (hooks.isNotEmpty) _controller!.evaluateJavascript(source: hooks);
    }
    // TODO-869：独立比较，不搭 result 便车——子弹窗增减时 result 可能没变（卡片内容
    // 不变），但 hasChildPopup 翻转必须重新注入，否则父窗点卡片关不掉刚 push 的子窗。
    if (oldWidget.hasChildPopup != widget.hasChildPopup) {
      _setHasChildPopupJs(widget.hasChildPopup);
    }
    if (oldWidget.visibleViewportHeight != widget.visibleViewportHeight ||
        (!oldWidget.host.supports(PopupBridge.popupContentResized) &&
            widget.host.supports(PopupBridge.popupContentResized))) {
      _setVisibleViewportHeightJs(widget.visibleViewportHeight);
    }
    if (oldWidget.bottomCoverInset != widget.bottomCoverInset) {
      _setBottomCoverJs(widget.bottomCoverInset);
    }
    // 整条阅读：竖排变了，沙箱文档按它生成，整条重渲染；只改字号就只改 CSS 变量。
    final DictionaryArticlePresentation? article = widget.article;
    if (article != null &&
        article != _lastSentArticle &&
        _lastSentArticle != null) {
      if (article.vertical != _lastSentArticle!.vertical ||
          article.dictionary != _lastSentArticle!.dictionary) {
        _pushResults();
      } else if (_controller != null && _ready) {
        _lastSentArticle = article;
        _controller!.evaluateJavascript(
          source:
              'window.__fushiSetArticle && '
              'window.__fushiSetArticle(${jsonEncode(article.toJson())});',
        );
      }
    }
    if (oldWidget.host.browse?.links != widget.host.browse?.links &&
        jsonEncode(widget.host.browse?.links.toJson()) != _lastSentBridgeJson &&
        _controller != null &&
        _ready) {
      final String bridgeJson = jsonEncode(widget.host.browse?.links.toJson());
      _lastSentBridgeJson = bridgeJson;
      _controller!.evaluateJavascript(
        source:
            'window.__fushiSetBrowseBridge && '
            'window.__fushiSetBrowseBridge($bridgeJson);',
      );
    }
    if (oldWidget.layerOnScreen != widget.layerOnScreen) {
      _syncOnStage();
      // 弹窗层离屏（嵌套层关栈后转入 parkedRealms 停驻、热槽隐藏、或对话框压下）：
      // Windows 上 BUG-3858 后点击弹窗不再抢回 Flutter 焦点，OS 焦点留在 Chromium 子窗；
      // 而离屏后下方 _setHostInputBridge 会把停驻层的键表清空为 []，不收回 OS 焦点就会
      // 导致后续按键（如嵌套查词逐层关到最后一层再按 Esc）全部落进屏外停驻 WebView 被丢弃。
      // 在此单点经 NativeSurfaceFocusArbiter 交回 FlutterView，覆盖全部弹窗宿主且保持
      // BUG-1619 主窗前台不变量；ViewFocusDirection.undefined 只恢复已有焦点记忆，不抢对话框。
      if (oldWidget.layerOnScreen && !widget.layerOnScreen) {
        NativeSurfaceFocusArbiter.reclaimViewFocus(context);
      }
    }
    if (oldWidget.host.shortcutRouting != widget.host.shortcutRouting) {
      _syncOwnRegistration();
    }
    // 键表随用户改键而变，故比较 spec 本身而不是「回调有没有」——只比回调会让改键
    // 在弹窗持焦时不生效（BUG-1071 复诉的一半）。
    if (oldWidget.host.input?.inputSpec != widget.host.input?.inputSpec ||
        oldWidget.host.shortcutRouting != widget.host.shortcutRouting) {
      _setHostInputBridge();
    }
  }

  /// TODO-869：把本层是否有子弹窗注入 WebView 的 `window.__hasChildPopup`。门控与
  /// [_pushResults] 同步（controller 就绪且页面 loadStop 后才下发），未就绪时由
  /// onLoadStop 旁的种子调用补发当前值。
  void _setHasChildPopupJs(bool hasChild) {
    if (_controller == null || !_ready) return;
    _controller!.evaluateJavascript(
      source: 'window.__hasChildPopup = $hasChild;',
    );
  }

  /// BUG-2734：把 [visibleViewportHeight] 交给 popup.js（门控同 [_setHasChildPopupJs]，
  /// 未就绪时由 onLoadStop 旁的种子调用补发当前值）。
  void _setVisibleViewportHeightJs(double? height) {
    if (_controller == null || !_ready) return;
    final String value = height != null && height.isFinite && height > 0
        ? '$height'
        : 'null';
    _controller!.evaluateJavascript(
      source:
          'window.__fushiSetVisibleViewportHeight && '
          'window.__fushiSetVisibleViewportHeight($value);',
    );
  }

  void _setBottomCoverJs(double height) {
    if (_controller == null || !_ready) return;
    _controller!.evaluateJavascript(
      source:
          'window.__fushiSetBottomCover && '
          'window.__fushiSetBottomCover($height);',
    );
  }

  /// 已挂上监听的快捷键注册表实例，避免无关依赖变化反复摘挂。
  Listenable? _shortcutRegistry;

  void _onShortcutsChanged() {
    if (!mounted || !_ready || _controller == null) return;
    final String wheelBindingsJson = popupWheelBindingsJson(
      ref.read(appProvider).shortcutRegistry,
    );
    _controller!.evaluateJavascript(
      source: 'window.__fushiPopupWheelBindings = $wheelBindingsJson;',
    );
    _setHostInputBridge();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attachedView = View.maybeOf(context);
    final ValueListenable<bool> tickerMode = TickerMode.getNotifier(context);
    if (!identical(tickerMode, _tickerMode)) {
      _tickerMode = tickerMode;
      // 同一槽位重挂：换了 TickerMode 通知源时旧监听自动摘掉。
      listenTo(tickerMode, _syncOnStage, slot: #popupTickerMode);
      _syncOnStage();
    }
    final Listenable shortcutRegistry = ref.read(appProvider).shortcutRegistry;
    if (!identical(shortcutRegistry, _shortcutRegistry)) {
      _shortcutRegistry = shortcutRegistry;
      listenTo(shortcutRegistry, _onShortcutsChanged, slot: #shortcuts);
    }
    _syncOwnRegistration();
    _jump.bind(PopupJumpScope.maybeOf(context));
    _syncJumpActive();
    // Re-push the theme CSS when the app theme changes while the popup is open
    // (light/dark toggle or seed-colour change rebuilds the inherited Theme).
    // Without this the WebView keeps the colours captured when results were
    // last rendered. CSS variables apply live to the existing DOM, so we only
    // re-inject the variables — no entry re-render. The string compare dedupes
    // unrelated dependency changes (MediaQuery, locale, …).
    if (!_ready || _controller == null) return;
    unawaited(_pushInstantScrollPreference());
    // 主题变量段与静态段同源（builder 按输入 memo，无关的依赖变化命中缓存、零
    // 拼串）。只重注这一段；静态段版本基线不动，下一次查词若真变了会整体重发。
    final String themeVarsJs = _buildStaticSettings().themeVarsJs;
    if (themeVarsJs == _lastThemeVarsJs) return;
    _lastThemeVarsJs = themeVarsJs;
    // HBK-AUDIT-015：M3E 暗色下词典浅底的调色是 JS 写进词条的内联色，CSS 变量换了它不会跟着变；
    // 注入新变量后让 popup.js 复原再按新明暗重调（不重建词条，选区 / 展开状态不受影响）。
    _controller!.evaluateJavascript(
      source:
          '$themeVarsJs\n'
          'window.__fushiRetoneDictColors && window.__fushiRetoneDictColors();',
    );
  }

  /// in-app 弹窗的静态段（主题变量 + 字体 + 全部 window.* 设置）。与
  /// [_pushResults] 共用同一组实参，保证主题热切换与查词注入拿到的是同一份产物。
  PopupStaticSettingsJs _buildStaticSettings() {
    return buildPopupStaticSettingsJs(
      appModel: ref.read(appProvider),
      theme: Theme.of(context),
      // 导入字体以 URL 引用下发，字节由本 WebView 的 shouldInterceptRequest 供
      // （Android/Windows，见 dictionaryFontWebResourceResponse），或由与文档同源的
      // fushi-popup:// scheme handler 供（iOS/macOS，BUG-2916）。仅在字体真能被合法
      // 取到时启用——否则字体会被静默拒绝，那比慢更糟。见 kInAppPopupFontUrlSupported。
      fontUrlBuilder: kInAppPopupFontUrlSupported
          ? inAppDictionaryFontUrl
          : null,
      options: PopupSettingsOptions(
        // TODO-1065：app 外 / 悬浮字幕独立查词窗令 <html> 透明消除泛白（见字段 doc）。
        mobileExternal: widget.transparentDocumentBackground,
        mineShortcutAction: widget.mineShortcutAction,
        sentenceDraftEnabled:
            kSentenceContextPickerEnabled &&
            widget.host.sentences?.onSetSentenceContext != null,
      ),
    );
  }

  Future<void> _pushInstantScrollPreference() async {
    if (_controller == null || !mounted) return;
    final bool enabled = ref
        .read(preferencesRepositoryProvider)
        .popupInstantScroll;
    await _controller!.evaluateJavascript(
      source: ReaderCaretScripts.instantScrollInvocation(enabled),
    );
  }

  /// 最近一次推送的整条阅读呈现（竖排变了要整条重渲染，字号变了只改 CSS 变量）。
  DictionaryArticlePresentation? _lastSentArticle;

  /// 最近一次下发的翻阅桥 JSON（变了才重发：重发会清掉已推的候选）。null = 本文档
  /// 还没发过。
  String? _lastSentBridgeJson;

  /// 翻阅桥：查词结果渲染之后单独检索出的「本词典还有」候选（键 = 词头 + `\u0000` +
  /// 词典真名，值 = `{rows: [键…], more: N}`）。
  void setBrowseCandidates(Map<String, Object?> candidates) {
    if (_controller == null || !_ready) return;
    _controller!.evaluateJavascript(
      source:
          'window.__fushiSetBrowseCandidates && '
          'window.__fushiSetBrowseCandidates(${jsonEncode(candidates)});',
    );
  }

  /// 整条阅读：滚到正文里的锚点（`entry://X#id`）。
  void scrollArticleToAnchor(String id) {
    if (_controller == null || !_ready) return;
    _controller!.evaluateJavascript(
      source:
          'window.__fushiArticleScrollTo && '
          'window.__fushiArticleScrollTo(${jsonEncode(id)});',
    );
  }

  /// 整条阅读：翻一页（[forward] 往后读；竖排是向左）。
  void articlePage({required bool forward}) {
    if (_controller == null || !_ready) return;
    _controller!.evaluateJavascript(
      source:
          'window.__fushiArticlePage && '
          'window.__fushiArticlePage(${forward ? 1 : -1});',
    );
  }

  /// 这次注入要带上的设置：静态段、远端词典样式、in-app 固定块里变了的那几段，都没变时是空白。
  /// 取走即记为已注入，调用方必须真的执行它。
  ({String js, int staticBytes, int extrasBytes}) _takeSettingsJs(
    PopupStaticSettingsJs staticSettings,
  ) {
    // 结果来自别的设备时整表换成那台设备的词典样式（见 [_lastSentRemoteStyles]）。
    // 两个来源：宿主注入的资源源（手机遥控 / 游戏串流，整个表面都是对端结果），或
    // 结果自己带的 host 样式（BUG-3612：`AppModel` remote-first 查词——同一个表面
    // 这次可能是电脑查的、下次是本机查的，只能按结果逐次判断）。
    final Map<String, String>? remoteStyles =
        widget.resourceSource?.dictionaryStyles ??
        widget.result.remoteDictionaryStyles;
    // 从远端来源换回本机：页面里还是远端样式，静态段（含本机样式）必须重发。
    if (remoteStyles == null && _lastSentRemoteStyles != null) {
      _lastSentStaticRevision = null;
    }
    final bool staticChanged =
        staticSettings.revision != _lastSentStaticRevision;
    if (staticChanged) {
      _lastSentStaticRevision = staticSettings.revision;
      _lastSentContentRevision = staticSettings.contentRevision;
    }
    final String staticSettingsJs = staticChanged
        ? staticSettings.combined
        : '';
    // 远端样式排在静态段之后，覆盖它写入的本机样式；静态段一重发就得跟着重发。
    final bool remoteStylesChanged =
        remoteStyles != null &&
        (staticChanged || !identical(remoteStyles, _lastSentRemoteStyles));
    _lastSentRemoteStyles = remoteStyles;
    final String remoteStylesJs = remoteStylesChanged
        ? 'window.dictionaryStyles = ${jsonEncode(remoteStyles)};'
        : '';
    // BUG-717 ③：in-app 固定块（句子上下文 i18n +
    // advancedMiningEnabled）并入静态段的失效节奏：随静态段版本重发
    // （语言切换 → builder memo 键含 locale → 新 revision → 必然重发），另跟踪
    // 「高级制卡」回调有无（热槽 WebView 换宿主 / 制卡模块开关翻转时，旧的
    // window.advancedMiningEnabled 会跨渲染残留，必须随之重发）。原来每次查词都重发这 1-2KB。
    final bool advancedMiningEnabled =
        widget.host.mining?.onOpenAdvancedMining != null;
    final bool crossAppAudioHost = widget.host.crossAppAudio != null;
    final ({
      int revision,
      bool advancedMining,
      bool crossAppAudio,
      bool preMineSentenceEdit,
      bool copySentence,
    })
    extrasKey = (
      revision: staticSettings.revision,
      advancedMining: advancedMiningEnabled,
      crossAppAudio: crossAppAudioHost,
      preMineSentenceEdit: widget.preMineSentenceEdit,
      copySentence: widget.host.sentences?.onCopySentence != null,
    );
    final bool extrasChanged = extrasKey != _lastSentInAppExtrasKey;
    if (extrasChanged) {
      _lastSentInAppExtrasKey = extrasKey;
    }
    final String inAppExtrasJs = extrasChanged
        ? _inAppStaticExtrasJs(
            advancedMiningEnabled: advancedMiningEnabled,
            crossAppAudioHost: crossAppAudioHost,
            preMineSentenceEdit: widget.preMineSentenceEdit,
            copySentenceHost: widget.host.sentences?.onCopySentence != null,
          )
        : '';
    // 主题变量段随静态段一起（或已经）在 WebView 里生效；记下它供
    // didChangeDependencies 的主题热切换去重，不再另拼一份删减版拷贝。
    _lastThemeVarsJs = staticSettings.themeVarsJs;
    return (
      js: '$staticSettingsJs\n$remoteStylesJs\n$inAppExtrasJs',
      staticBytes: staticSettingsJs.length,
      extrasBytes: inAppExtrasJs.length,
    );
  }

  void _pushResults({bool forceFull = false}) {
    if (_controller == null || !_ready) {
      _refreshWhenReady = true;
      return;
    }
    _refreshWhenReady = false;
    // 同一结果更换按钮时，旧的 popupRendered 不能代替本轮重绘的回执。
    if (forceFull) _lastRenderedResult = null;
    // load-more 只可能发生在同一会话里；换会话（哪怕同词同结果）一律全量渲染、归零滚动。
    final bool sameSession = _lastPushedSession == widget.lookupSession;
    _lastPushedResult = widget.result;
    _lastPushedPending = widget.lookupPending;
    _lastPushedSession = widget.lookupSession;

    final int renderToken = ++_renderToken;
    final bool isLoadMore =
        !forceFull &&
        sameSession &&
        _lastSearchTerm == widget.result.searchTerm &&
        widget.result.entries.length > _lastEntryCount;
    _lastSearchTerm = widget.result.searchTerm;
    _lastEntryCount = widget.result.entries.length;

    // TODO-895: entries / kanji / styles serialization now lives inside the single
    // source of truth buildPopupSettingsJs (shared with the app-outside window), so
    // _pushResults no longer pre-builds them here.

    final appModel = ref.read(appProvider);
    // TODO-895: the SHARED settings body (theme vars + dictionary font + content
    // zoom + every window.* flag, incl. autoExpandRows) is produced by the
    // single source of truth in popup_settings_injection.dart — the SAME builder
    // the app-outside global-lookup window uses (options.globalLookup:false here).
    // The in-app-only wiring (instant-scroll pref, __fushiResetPopupScroll call,
    // sentence-context i18n labels, load-more vs scroll-reset beforeRenderJs,
    // scroll-check) layers around it below. _lastThemeVarsJs still tracks the
    // in-app theme-vars string for the live theme-switch dedup in
    // didChangeDependencies.
    //
    // BUG-712 ③：静态段与词条段分开注入——静态段变了才重发（热槽 WebView 的
    // window.* 跨渲染持久，真实词典下重复注入是数十 KB 的纯浪费）；每次查词只发
    // entries + renderPopup。任何主题/设置/词典集变化都会换 revision → 自动随
    // 下一次推送重发。BUG-717 ③：比较从 MB 级全串换成 revision 整数（builder 按
    // 输入 memo，同内容 ⇒ 同实例同 revision），combined 只在真要发时才拼一次。
    final ({String js, int staticBytes, int extrasBytes}) settings =
        _takeSettingsJs(_buildStaticSettings());
    _preferencesWatch ??= ref.listenManual<PreferencesRepository>(
      preferencesRepositoryProvider,
      (_, _) => _onPreferencesChanged(),
    );
    final bool idle = identical(
      widget.result,
      kPopupSearchingPlaceholderResult,
    );
    // P1-B：大结果的词条 JSON 不再塞进脚本——见 [_entriesFetchUrlFor]。
    // 词典可见性的执行点（popup.js 不过滤）：见 [buildPopupEntriesJs]。
    final DictionarySelection selection = appModel.lookupSelection;
    final String entriesJson = widget.result.popupJsonFor(selection);
    final bool fetchEntries =
        kPopupEntriesFetchSupported &&
        !_entriesFetchUnavailable &&
        entriesJson.length >= kPopupEntriesFetchMinChars;
    final String entriesJs;
    if (fetchEntries) {
      _entriesPayload = (
        token: renderToken,
        bytes: _popupEntriesUtf8(widget.result, entriesJson),
      );
      entriesJs = '';
    } else {
      _entriesPayload = null;
      entriesJs = buildPopupEntriesJs(
        widget.result,
        selection: selection,
        pending: widget.lookupPending,
        idle: idle,
      );
    }
    final bool popupInstantScroll = appModel.prefsRepo.popupInstantScroll;

    // 原地跳转回到历史页：渲染管线在内容够高 / 尾批完成时把滚动位恢复到该页离开时
    // 的位置（popup.js `__fushiApplyPendingScrollTop`）。其余全量渲染 0 = 不恢复。
    final double pendingScrollTop = widget.restoreScrollTop ?? 0;
    final String beforeRenderJs = isLoadMore
        ? 'window.updatePopupIncremental();'
        : '''
          window.__fushiArticleHold && window.__fushiArticleHold();
          window.__fushiResetPopupScroll();
          window.__fushiPendingScrollTop = ${pendingScrollTop.toStringAsFixed(1)};
          // BUG-297 / TODO-393：全量重推带上宿主草稿的实际句数。换词时宿主已清空草稿，推的
          // 就是 0 / 0；同一次查词里的重推（原地跳转、能力变化、嵌套层）草稿还在，归零会让
          // 卡片带上界面没显示的句子。
          ${_sentenceContextJs()}
          // TODO-645 / BUG-358：词典选择（{selected-glossary}）同样一次性。换词复用热槽
          // WebView 时 selectedDictionaries 不像页面刷新那样自动归零，renderPopup 重建 DOM 后
          // 残留的 summary label 引用已失效，必须整体清空回到无选中态，否则下一张卡静默带上
          // 一个词选的词典。
          window.resetSelectedDictionaries();
          window.renderPopup();
        ''';
    // 依赖词条就绪的收尾（渲染 + 渲染后的滚动钩子）。字面量投递时同步紧跟在词条段
    // 后面执行；拦截投递时由取回回调在令牌仍有效时执行（[buildPopupFetchedEntriesJs]）。
    final String afterEntriesJs =
        '''
      ${isLoadMore ? '' : kWebViewHostScrollDisarmJs}
      $beforeRenderJs
      ${_scrollHooksJs()}
    ''';
    // 词典翻阅的整条阅读：每次推送都重设（静态段重发会改回 expandedDictionaryNames，
    // 这里随后补上；沙箱文档按它生成，必须在 renderPopup 之前）。
    final DictionaryArticlePresentation? article = widget.article;
    final String articleJs = article == null
        ? ''
        : 'window.__fushiSetArticle && '
              'window.__fushiSetArticle(${jsonEncode(article.toJson())});';
    _lastSentArticle = article;
    final String bridgeJson = jsonEncode(widget.host.browse?.links.toJson());
    final String bridgeJs = bridgeJson == _lastSentBridgeJson
        ? ''
        : 'window.__fushiSetBrowseBridge && '
              'window.__fushiSetBrowseBridge($bridgeJson);';
    _lastSentBridgeJson = bridgeJson;
    _controller!.evaluateJavascript(
      source:
          '''
      ${settings.js}
      $articleJs
      $bridgeJs
      $entriesJs
      ${ReaderCaretScripts.instantScrollInvocation(popupInstantScroll)};
      window.__fushiRenderToken = $renderToken;
      ${fetchEntries ? buildPopupFetchedEntriesJs(result: widget.result, url: _entriesFetchUrlFor(renderToken), renderToken: renderToken, pending: widget.lookupPending, idle: idle, afterEntriesJs: afterEntriesJs) : afterEntriesJs}
    ''',
    );
    // 拦截投递时词条不在脚本里，记取回的字节数（fetch:）以便与字面量区分。
    final String entriesDiag = fetchEntries
        ? 'fetch:${_entriesPayload?.bytes.length ?? 0}B'
        : '${entriesJs.length}B';
    // 诊断（2026-09-22）：注入量是「查词为什么卡」的直接证据。冷建 WebView 时
    // staticChanged 恒为真 ⇒ 数十 KB 的静态设置段要跟着每次查词一起发；命中热槽时它
    // 是 0，只发 entries。两种模式的 static= 一栏一眼可辨。
    LookupPerfTrace.current?.mark(
      'push',
      detail:
          'static=${settings.staticBytes}B '
          'extras=${settings.extrasBytes}B '
          'entries=$entriesDiag '
          'load-more=$isLoadMore token=$renderToken',
    );
  }

  /// BUG-717 ③：in-app 专属的固定注入块。不再每次查词重发——注入时机由
  /// [_lastSentInAppExtrasKey]（静态段 revision + 「高级制卡」回调有无）门控，热槽
  /// WebView 的 window.* 跨渲染持久。语言切换经静态段 revision 失效（builder memo
  /// 键含 locale），文案随之重发。
  String _inAppStaticExtrasJs({
    required bool advancedMiningEnabled,
    required bool crossAppAudioHost,
    required bool preMineSentenceEdit,
    required bool copySentenceHost,
  }) {
    // `window.__fushiResetPopupScroll`（全量推送前的滚动归零）定义在 popup.js，与 app 外
    // 查词窗 / galgame 内嵌查词的常驻根 iframe 共用一份，不在这里另写。
    return '''
      // TODO-382/393：注入「上 N 句 / 下 N 句」选择器的方向标签与「清空」tooltip
      // （popup.js 无自带 i18n 机制，按钮文字硬编码；文案走宿主 i18n 注入）。仅 in-app
      // 路径需要（app 外 sentenceDraftEnabled 恒 false，不渲染选择器）。
      window.i18nAppendSentenceTooltip = ${jsonEncode(t.popup_append_sentence_tooltip)};
      window.i18nClearSentenceDraftTooltip = ${jsonEncode(t.popup_clear_sentence_draft_tooltip)};
      window.i18nContextPrevLabel = ${jsonEncode(t.popup_sentence_context_prev_label)};
      window.i18nContextNextLabel = ${jsonEncode(t.popup_sentence_context_next_label)};
      // 「高级制卡」入口门控：宿主接了 onOpenAdvancedMining（只在制卡模块开着时接）才为真，
      // popup.js 据此在每个词条头渲染「高级制卡」按钮。所有挂 DictionaryPopupWebView 的
      // 表面都接（纯查词页的对话框只有卡组分区）。app 外 / 悬浮独立窗不走本注入块，
      // 该 flag undefined → 按钮不渲染。
      window.advancedMiningEnabled = $advancedMiningEnabled;
      // 「高级制卡」按钮提示文案（popup.js 无自带 i18n，靠宿主注入）。对话框本体是原生
      // Flutter 对话框，文案走 slang，不经这里。
      window.i18nCtx = {
        advancedMining: ${jsonEncode(t.popup_advanced_mining_button)},
        advancedMiningLocked: ${jsonEncode(t.popup_advanced_mining_button_locked)},
      };
      // 跨应用语音缓存「调整句子音频」入口门控（见 [AppPopupBridgeHost.crossAppAudio]）。
      window.__fushiCrossAppAudioHost = $crossAppAudioHost;
      // 反馈 uEnwXmBIR0：「编辑例句后制卡」入口门控（见 [DictionaryPopupWebView.preMineSentenceEdit]）。
      window.__fushiPreMineSentenceEdit = $preMineSentenceEdit;
      // 「复制当前句」入口门控（见 [PopupSentenceBridge.onCopySentence]）：宿主接得出
      // 当前句才为真；是否露出还要看用户在「查词弹窗按钮」排布里有没有打开它。
      window.__fushiCopySentenceHost = $copySentenceHost;
      // 目录黄点读原句（lookupSentence 处理器）的门控：同一个来源，接得出才问。
      window.__fushiLookupSentenceHost = $copySentenceHost;
''';
  }

  /// Ensures the current [widget.result] is (or will be) rendered in the WebView.
  ///
  /// BUG-523（原 BUG-480 编号）：隐藏/屏外 warm slot 的结果推送可能被漏掉（如
  /// didUpdateWidget 未触发、页面尚未 loadStop），宿主在该层翻可见后一帧调用
  /// 本方法兜底补推，避免露出空白 WebView 壳。
  ///
  /// 性能：此前这里**无条件**全量重推——每次查词渲染两遍、且第二遍的 render
  /// token 作废第一遍的 `popupRendered`，内容可见时刻被推迟到第二遍渲染完成。
  /// 现在只在当前结果确实没推出去过时才补推：
  ///
  /// 返回 `true` = 渲染信号还会到来（本次补推了，或此前的推送仍在渲染中，
  /// `popupRendered` 稍后必发）；返回 `false` = 当前结果已渲染完成、不会再有
  /// `popupRendered`——等信号撤盖板/翻可见的宿主必须立即按已渲染处理，否则会
  /// 空等到 failsafe 超时。
  bool refreshCurrentResult() {
    if (identical(_lastRenderedResult, widget.result) &&
        _lastRenderedPending == widget.lookupPending &&
        _lastRenderedSession == widget.lookupSession) {
      return false;
    }
    if (identical(_lastPushedResult, widget.result) &&
        _lastPushedPending == widget.lookupPending &&
        _lastPushedSession == widget.lookupSession) {
      // 已发出注入、渲染在途：popupRendered 会带当前 token 到达，别重推。
      return true;
    }
    _refreshWhenReady = true;
    _pushResults();
    return true;
  }

  static String _colorToHex(Color c) {
    final int r = (c.r * 255).round().clamp(0, 255);
    final int g = (c.g * 255).round().clamp(0, 255);
    final int b = (c.b * 255).round().clamp(0, 255);
    return '#${r.toRadixString(16).padLeft(2, '0')}'
        '${g.toRadixString(16).padLeft(2, '0')}'
        '${b.toRadixString(16).padLeft(2, '0')}';
  }

  // Some platform WebViews cannot reliably bootstrap popup.html as a file://
  // main frame. Read the popup assets from disk once and embed them inline.
  static String? _inlineCss;
  static String? _inlineDictMediaJs;
  static String? _inlineSelectionJs;
  static String? _inlinePopupJs;

  static bool get _shouldInlinePopupAssets =>
      isWindowsPlatform || defaultTargetPlatform == TargetPlatform.iOS;

  /// 本平台的 in-app 弹窗是否要用内联 popup HTML：除 [_shouldInlinePopupAssets]
  /// 外，iOS / macOS 的弹窗文档经 [kPopupDocumentScheme] 供的也是这份 HTML。
  static bool get _needsInlinePopupHtml =>
      _shouldInlinePopupAssets || kPopupDocumentServedViaCustomScheme;

  static void _ensureInlinePopupAssetsLoaded() {
    // BUG-912 #2：成功后 _inlineCss 非空即可防重复读盘；不再用进程级
    // 永久失败闩——一次瞬时读盘异常（文件锁 / 磁盘抖动）不该把内联资产
    // 永久降级到不可靠的 file:// 路径，失败时下次唤起自然重试。
    if (_inlineCss != null) return;
    try {
      // BUG-717 ②：四个文件全部读成功后再原子赋值——原实现逐个赋值，第一个
      // 成功后若后续抛异常，_inlineCss 非空闩死重试、其余恒 null，内联路径
      // 永久失效（静默降级 file://）。
      final String css = _readPopupAsset('popup.css');
      final String dictMediaJs = _readPopupAsset('dict-media.js');
      final String selectionJs = _readPopupAsset('selection.js');
      final String popupJs = _readPopupAsset('popup.js');
      _assignInlinePopupAssets(
        css: css,
        dictMediaJs: dictMediaJs,
        selectionJs: selectionJs,
        popupJs: popupJs,
      );
    } catch (e, stack) {
      debugPrint(
        '[PopupWebView] Popup asset inlining failed, '
        'falling back to file:// URL loading: $e',
      );
      ErrorLogService.instance.log(
        'PopupWebView._ensureInlinePopupAssetsLoaded',
        e,
        stack,
      );
    }
  }

  /// BUG-717 ②：内联资产的异步预读钩子，供启动 / WebView 预热路径在首个弹窗
  /// build 之前调用（幂等，多次调用共享同一 Future），把 4 次同步读盘挪出 UI
  /// 帧。不需要内联资产的平台（非 Windows/iOS）与已装载时为 no-op。
  ///
  /// 注意 widget 自身不在 initState 里 kick：initState 与首次 build 同帧，同步
  /// 兜底（[_ensureInlinePopupAssetsLoaded]）必然先跑赢，在 initState 发起只会
  /// 产生一次多余 IO，且真实文件 IO 在 widget 测试的 FakeAsync 里完成时序不可
  /// 控。同步兜底始终保留，内联语义不降级；异步路径若晚到则让位（同 isolate 内
  /// 检查-赋值原子，无撕裂）。失败静默：同步兜底仍在，且这里自行记日志。
  static Future<void>? _inlineAssetsPreload;

  static Future<void> preloadInlinePopupAssets() {
    if (!_needsInlinePopupHtml || _inlineCss != null) {
      return Future<void>.value();
    }
    return _inlineAssetsPreload ??= _preloadInlinePopupAssets();
  }

  static Future<void> _preloadInlinePopupAssets() async {
    try {
      final String css = await _readPopupAssetAsync('popup.css');
      final String dictMediaJs = await _readPopupAssetAsync('dict-media.js');
      final String selectionJs = await _readPopupAssetAsync('selection.js');
      final String popupJs = await _readPopupAssetAsync('popup.js');
      if (_inlineCss != null) return; // 同步兜底路径已先完成。
      _assignInlinePopupAssets(
        css: css,
        dictMediaJs: dictMediaJs,
        selectionJs: selectionJs,
        popupJs: popupJs,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'PopupWebView._preloadInlinePopupAssets',
        e,
        stack,
      );
    } finally {
      // 允许失败后下次调用重试（与同步路径的「失败不闩死」语义一致）。
      _inlineAssetsPreload = null;
    }
  }

  static void _assignInlinePopupAssets({
    required String css,
    required String dictMediaJs,
    required String selectionJs,
    required String popupJs,
  }) {
    // BUG-717 ②：`</style` 转义从每次 _buildInlinePopupHtml 挪到装载时一次
    // （css 只在 <style> 里使用；产物字节与原实现一致）。
    _inlineCss = css.replaceAll('</style', r'<\/style');
    _inlineDictMediaJs = dictMediaJs;
    _inlineSelectionJs = selectionJs;
    _inlinePopupJs = popupJs;
    _inlineHtmlCacheKey = null;
    _inlineHtmlCache = null;
  }

  // BUG-717 ②：内联 popup HTML（约 300KB，含 69KB css）按 (themeAttr, bgHex)
  // 单槽 memo。它此前在每次 build()（拖拽调整弹窗大小时每个指针事件一次）重拼
  // 并对 css 做整串 replaceAll；InAppWebView 只在创建平台视图时消费 initialData，
  // 重复构造是纯浪费。键覆盖两个真实输入：主题明暗与词典底色（换主题/改底色
  // 换键重建）；资产重载（_assignInlinePopupAssets）清空 memo。
  static String? _inlineHtmlCacheKey;
  static String? _inlineHtmlCache;

  static String _buildInlinePopupHtml({
    required String themeAttr,
    required String bgHex,
  }) {
    final String cacheKey = '$themeAttr|$bgHex';
    final String? cached = _inlineHtmlCache;
    if (cached != null && cacheKey == _inlineHtmlCacheKey) return cached;
    final String html =
        '<!DOCTYPE html>'
        '<html data-theme="$themeAttr" style="--background-color:$bgHex">'
        '<head>'
        '<meta name="viewport" content="width=device-width,initial-scale=1.0,maximum-scale=1.0,user-scalable=no">'
        '<style>$_inlineCss</style>'
        '<script>$_inlineDictMediaJs</script>'
        '<script>$_inlineSelectionJs</script>'
        '<script>$_inlinePopupJs</script>'
        '</head>'
        '<body>'
        '<div id="entries-container"></div>'
        '</body></html>';
    _inlineHtmlCacheKey = cacheKey;
    _inlineHtmlCache = html;
    return html;
  }

  /// 测试专用：注入假内联资产并清空 HTML memo（供 memo 命中/失效用例驱动）。
  @visibleForTesting
  static void debugSetInlinePopupAssets({
    required String css,
    required String dictMediaJs,
    required String selectionJs,
    required String popupJs,
  }) {
    _assignInlinePopupAssets(
      css: css,
      dictMediaJs: dictMediaJs,
      selectionJs: selectionJs,
      popupJs: popupJs,
    );
  }

  /// 测试专用：清空内联资产与 HTML memo，回到「未装载」初始态。
  @visibleForTesting
  static void debugResetInlinePopupAssets() {
    _inlineCss = null;
    _inlineDictMediaJs = null;
    _inlineSelectionJs = null;
    _inlinePopupJs = null;
    _inlineHtmlCacheKey = null;
    _inlineHtmlCache = null;
    _inlineAssetsPreload = null;
  }

  /// 本平台的 WebView 能否可靠地把 popup.html 当 file:// 主框架加载。
  ///
  /// 公开给别的 popup 宿主（如设置里的样式预览）复用同一判断——各处自己抄一份
  /// 平台清单，迟早在某个平台上分叉成两种加载行为。
  static bool get shouldInlinePopupAssets => _shouldInlinePopupAssets;

  /// 内联资产**就绪时**返回内联 popup HTML，否则返回 null（调用方回退 file:// URL）。
  ///
  /// 与 in-app 弹窗同一份 memo 路径，故预览与真实弹窗吃的是同一份 popup.js /
  /// popup.css，不会出现「预览好看、真弹窗不一样」。
  ///
  /// BUG-1918 ②：此前对外只暴露裸的 [_buildInlinePopupHtml]，它假定四个
  /// `_inline*` 静态字段已装载——而装载有两条路径：启动时 fire-and-forget 的
  /// [preloadInlinePopupAssets]，以及真弹窗 build 里的同步兜底
  /// [_ensureInlinePopupAssetsLoaded]。词典样式预览只调了裸构造，于是在预读
  /// 尚未完成（或曾瞬时失败）时拼出 `<style></style><script></script>` 的空壳：
  /// 没有 popup.css 也没有 popup.js，预览白屏且连 `window.renderPopup` 都不存在。
  ///
  /// 「确保装载 + 四项非空 + 拼装」是一个不可分的原语，任何调用点都不该再自己
  /// 拼这三步——真弹窗的 build 也改用它，两个入口从此不可能漂移。
  static String? buildInlinePopupHtmlIfReady({
    required String themeAttr,
    required String bgHex,
  }) {
    _ensureInlinePopupAssetsLoaded();
    if (_inlineCss == null ||
        _inlineDictMediaJs == null ||
        _inlineSelectionJs == null ||
        _inlinePopupJs == null) {
      return null;
    }
    return _buildInlinePopupHtml(themeAttr: themeAttr, bgHex: bgHex);
  }

  /// 测试专用别名，保留既有调用点。
  @visibleForTesting
  static String debugBuildInlinePopupHtml({
    required String themeAttr,
    required String bgHex,
  }) => _buildInlinePopupHtml(themeAttr: themeAttr, bgHex: bgHex);

  static String _popupAssetFilePath(String name) =>
      Uri.parse(webViewAssetUrl('assets/popup/$name')).toFilePath();

  static String _readPopupAsset(String name) {
    final content = File(_popupAssetFilePath(name)).readAsStringSync();
    return content.replaceAll('</script', r'<\/script');
  }

  static Future<String> _readPopupAssetAsync(String name) async {
    final String content = await File(_popupAssetFilePath(name)).readAsString();
    return content.replaceAll('</script', r'<\/script');
  }

  @override
  Widget build(BuildContext context) {
    // 不变式（根因守卫，BUG-039/054 同因）：词典 WebView 必须在「净缩放=1」的原生
    // 密度空间里渲染。全局「界面大小」用 FittedBox 把整棵树当一张画布拉伸，WebView
    // 是平台视图纹理、被拉大必糊；唯一干净解法是让它永远在原生密度渲染（内容大小走
    // WebView 自带字号），即必须处在 FushiAppUiScaleNeutralizer 之下。
    // of()==defaultScale 同时覆盖「全局未缩放」与「已被中和器中和」两种合法情形；
    // 唯一会触发的是「被全局缩放且未中和」——正是发糊的精确条件。任何新增词典
    // WebView 表面若忘了套中和器，会在此 debug/集成测试里立刻炸，而非等用户撞糊。
    final double appUiScale = FushiAppUiScale.of(context);
    assert(
      appUiScale == FushiAppUiScale.defaultScale,
      'DictionaryPopupWebView 必须渲染在 FushiAppUiScaleNeutralizer 之下'
      '（净缩放=1），否则会被全局界面缩放的 FittedBox 拉糊。'
      '当前 scale=$appUiScale。'
      '修法：把承载本 WebView 及其同坐标系弹窗的整块区域用 '
      'FushiAppUiScaleNeutralizer 包裹（参见 reader_fushi_source / '
      'home_dictionary_page / popup_dictionary_page）。',
    );
    final t = Translations.of(context);
    final appModel = ref.read(appProvider);
    // 初始 HTML 底色与主题注入器同源（popupCardSurface），
    // 避免两路底色不一致造成的一帧闪变。
    // Apple 设计系统：注入后文档背景透明（html.fushi-glass-host），卡面是 Flutter
    // 画的材质面板；注入前的首帧先用面板实际底色（[fushiPopupPanelColor]）。
    final Color cardSurface = popupCardSurface(
      scheme: Theme.of(context).colorScheme,
      override: appModel.overrideDictionaryColor,
    );
    final Color bgColor = appModel.overrideDictionaryColor == null
        ? fushiPopupPanelColor(context, cardSurface)
        : cardSurface;
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final String bgHex = _colorToHex(bgColor);
    final String themeAttr = isDark ? 'dark' : 'light';

    // iOS / macOS：文档从 fushi-popup:// 加载，取得与字体 URL 同源的 origin
    // （见 kPopupDocumentServedViaCustomScheme）；其余平台保持原加载方式。
    final bool servedViaScheme = kPopupDocumentServedViaCustomScheme;
    InAppWebViewInitialData? popupInitialData;
    final bool shouldInlinePopupAssets =
        _shouldInlinePopupAssets && !servedViaScheme;
    if (shouldInlinePopupAssets) {
      final String? inlineHtml = buildInlinePopupHtmlIfReady(
        themeAttr: themeAttr,
        bgHex: bgHex,
      );
      if (inlineHtml != null) {
        popupInitialData = InAppWebViewInitialData(
          data: inlineHtml,
          mimeType: 'text/html',
          encoding: 'utf-8',
        );
      }
    }

    if (_creationFailure case final String failure) {
      return _PopupWebViewUnavailable(
        detail: failure
            .replaceFirst(kReaderWebViewCreationFailedSentinel, '')
            .replaceFirst(RegExp(r'^[:\s]+'), ''),
      );
    }

    final Widget webView = InAppWebView(
      initialUserScripts: UnmodifiableListView<UserScript>(<UserScript>[
        WebViewMenuDismissBridge.userScript,
      ]),
      initialData: popupInitialData,
      initialUrlRequest: popupInitialData != null
          ? null
          : URLRequest(
              url: WebUri(
                servedViaScheme
                    ? popupDocumentUrl(themeAttr: themeAttr, bgHex: bgHex)
                    : webViewAssetUrl('assets/popup/popup.html'),
              ),
            ),
      contextMenu: ContextMenu(
        settings: ContextMenuSettings(
          // TODO-896 症状②：Windows 上禁掉 WebView2 的原生上下文菜单——它是独立的
          // top-level Win32 popup，按「WebView 内部未拉伸的逻辑光标坐标 + HWND 原点」
          // 定位，而用户的真实鼠标在被 FittedBox（界面大小 appUiScale）拉伸后的空间，
          // 故离 WebView 左上角越远菜单偏得越狠（用户报「跑到很远」）。改走下面
          // [_showWindowsContextMenu] 的 Flutter showMenu（BUG-261 锚点范式，吃掉缩放
          // 残差）。非 Windows 平台保持原生菜单不变（false）。
          // BUG-1237：Android 自定义 ContextMenu 会先 finish 系统 ActionMode，
          // 所以系统默认「复制」不可用；Android 隐藏默认项并由 Dart 直做。
          // iOS 保持原生菜单，Windows 仍由下方 Flutter 右键菜单接管。
          hideDefaultSystemContextMenuItems:
              Platform.isAndroid || isWindowsPlatform,
        ),
        // 非 Windows：保留原生菜单 + 自定义「查词」项（原行为）。Windows 下原生菜单已
        // 被上面禁用，这里的 menuItems 不渲染，右键改由 [_showWindowsContextMenu] 接管。
        menuItems: [
          ContextMenuItem(
            id: 1,
            title: t.search,
            action: () async {
              // BUG-802：选区在同源子 iframe 里，`getSelectedText` 只读顶层文档取不到，
              // 改用穿透 iframe 的 [_selectedTextAcrossFrames]（否则「查词」项无效）。
              final String text = await _selectedTextAcrossFrames();
              if (text.isNotEmpty) {
                widget.host.selection?.onTextSelected?.call(
                  text,
                  Rect.zero,
                  const <FushiRubySpan>[],
                  '',
                );
              }
            },
          ),
          if (Platform.isAndroid)
            ContextMenuItem(
              id: 2,
              title: t.copy,
              action: () async {
                // BUG-1451：与 Windows 两条入口收口到同一个 [_copySelectionToClipboard]
                // （写剪贴板 + 成功反馈），空选区也不再静默——三条入口语义一致。
                final String text = await _selectedTextAcrossFrames();
                if (text.isEmpty) {
                  _showCopyToast(copied: false);
                  return;
                }
                await _copySelectionToClipboard(text);
                await _clearSelectedTextAcrossFrames();
              },
            ),
          if (Platform.isAndroid)
            ContextMenuItem(
              id: 3,
              title: t.share,
              action: () async {
                final String text = await _selectedTextAcrossFrames();
                if (text.isEmpty) return;
                final bool shared = await SelectionExternalActions.instance
                    .shareText(text);
                if (!shared) {
                  FushiToast.show(
                    msg: t.selection_share_failed,
                    severity: ToastSeverity.error,
                  );
                }
                await _clearSelectedTextAcrossFrames();
              },
            ),
          if (Platform.isAndroid)
            ContextMenuItem(
              id: 4,
              title: t.selection_web_search,
              action: () async {
                final String text = await _selectedTextAcrossFrames();
                if (text.isEmpty) return;
                final bool opened = await SelectionExternalActions.instance
                    .searchWeb(text);
                if (!opened) {
                  FushiToast.show(
                    msg: t.selection_web_search_unavailable,
                    severity: ToastSeverity.error,
                  );
                }
                await _clearSelectedTextAcrossFrames();
              },
            ),
        ],
      ),
      // TODO-896 症状①：WebView 在手势竞技场必须争得正文区的「水平拖」，否则
      // 用户在正文里左键拖动框选（一个水平位移序列）时，包住整张 surface 的
      // [_BodySwipeDismissDetector]（dictionary_popup_layer.dart，TODO-880 本体横拖关）
      // 会赢走横拖、累加位移过阈→误关弹窗（BUG-299 隔离被 TODO-880 重新打穿）。新增
      // [HorizontalDragGestureRecognizer] 让 WebView 吃掉正文区水平拖（转给原生选区
      // 扩展），detector 只在非 WebView 区（顶栏 / 外框留白）收到横拖关窗——TODO-880
      // 的「顶栏/留白横拖关」保留，仅正文区让位给框选。边界由「谁渲染谁吃手势」自然
      // 划定，无坐标特判。
      gestureRecognizers: webViewContentGestureRecognizers(
        claimsVerticalDrag: true,
      ),
      initialSettings: InAppWebViewSettings(
        transparentBackground: true,
        // BUG-2790：热引擎（:popup）里走 TLHC，见
        // [dictionaryPopupWebViewUsesHybridComposition]。只对 Android 有意义。
        useHybridComposition: dictionaryPopupWebViewUsesHybridComposition,
        supportZoom: false,
        horizontalScrollBarEnabled: false,
        allowFileAccessFromFileURLs: true,
        allowUniversalAccessFromFileURLs: true,
        useShouldInterceptRequest: true,
        resourceCustomSchemes: <String>[
          ...dictionaryMediaCustomSchemes,
          if (servedViaScheme) kPopupDocumentScheme,
        ],
        // 单词发音统一走弹窗自己的 HTML5 <audio>（见 resolveWordAudioWebViewUrl）。
        // 自动发音（打开词条自动读）没有用户手势，默认的 autoplay 策略
        // （mediaPlaybackRequiresUserGesture=true）会静默拦截 audio.play() —— 手动 ♪
        // 有手势不受影响，但自动发音会哑。这里放行媒体自动播放，让 <audio> 统一路径的
        // 自动发音真正出声（手动路径不受影响）。
        mediaPlaybackRequiresUserGesture: false,
        // BUG-477（BUG-468 同根，弹窗 WebView 漏修）：Windows 上压制 WebView2 原生右键
        // 菜单的唯一真值是 `disableContextMenu`→`put_AreDefaultContextMenusEnabled`；
        // 上面 `ContextMenu` 的 `hideDefaultSystemContextMenuItems` 是跨平台 API，在
        // flutter_inappwebview_windows fork 上**不接到**原生菜单开关，故弹窗里右键仍同时
        // 弹原生菜单（返回/刷新/另存为/打印/更多工具）与自定义 [_showWindowsContextMenu]
        // 的搜索/复制菜单（用户报「右键出现清空」=双菜单）。Windows 关原生菜单只留 Flutter
        // 菜单；移动端为 false 不动原生 ContextMenu（查词项），不回归。
        disableContextMenu: isWindowsPlatform,
      ),
      shouldInterceptRequest: (controller, request) async {
        // P1-B：本 WebView 的词条 JSON 投递（Android / Windows）。前缀判定零成本，
        // 命中才去比令牌。
        if (request.url.toString().startsWith(kPopupEntriesUrlPrefix)) {
          return _entriesWebResourceResponse(request.url);
        }
        // 前缀判定必须在**最前面**：`useShouldInterceptRequest: true` 让本闭包接住
        // 这个 WebView 的**每一条**子资源请求（popup.html / popup.css / popup.js /
        // 每张词典图 / 每条发音）。把两个白名单当实参写在调用处，它们会在前缀判定
        // 之前就被求值——而 _configuredDictionaryFontPaths() 内部要把 font_catalog
        // 和 font_targets 两串 JSON 全量 decode 一遍。那等于在一个「消除重复开销」
        // 的改动里新引入一条同形状的重复开销（与本轮 popup.js 门控踩的是同一个坑：
        // 参数在传参之前就求值了，只挡输出挡不住开销）。
        if (isDictionaryFontUrl(request.url)) {
          final List<String>? roots = _resolveDictionaryFontRoots();
          // 根解析不出来（widget 已 dispose / appDirectory 还是未初始化的 late
          // 字段）时同样要**干脆地拒绝**。返回 null 会让请求穿透到真实网络，而
          // `fushi.local` 并不存在，于是变成一次 DNS 失败的干等；403 让 WebView
          // 立刻回退到字体链的下一位。
          if (roots == null) return dictionaryFontDeniedResponse();
          return dictionaryFontWebResourceResponse(
            request.url,
            allowedRoots: roots,
            whitelistedPaths: _configuredDictionaryFontPaths(),
          );
        }
        final DictionaryPopupResourceSource? resources = mounted
            ? widget.resourceSource
            : null;
        if (resources != null) {
          return remoteDictionaryMediaWebResourceResponse(
            request.url,
            resources,
          );
        }
        return dictionaryMediaWebResourceResponse(request.url);
      },
      onWebViewCreated: (controller) {
        _controller = controller;
        _menuDismiss.attach(controller);
        _invalidatePopupDocument();

        // 不支持的桥也要注册（BUG-1918）。按清单穷尽分派，闭包每次读取
        // 当前 widget.host，热槽复用后不会继续调用上一页的回调。
        for (final PopupBridge bridge in PopupBridge.values) {
          controller.addJavaScriptHandler(
            handlerName: bridge.wireName,
            callback: _callbackFor(bridge, controller),
          );
        }
      },
      // 词典内容来自导入的词典（不可信）： 不可信内容不开新窗口（BUG-6140 同类；不开窗的应答只经 declineWebViewNewWindow，BUG-5963）。
      onCreateWindow:
          (InAppWebViewController controller, CreateWindowAction action) =>
              declineWebViewNewWindow(controller, action),
      onLoadStart: (controller, url) {
        if (!mounted || !_isCurrentPopupController(controller)) return;
        _invalidatePopupDocument();
      },
      onLoadStop: (controller, url) {
        if (!mounted || !_isCurrentPopupController(controller)) return;
        // Also handle platforms that finish a fresh document without a start
        // callback. Results arriving during bootstrap remain queued; only this
        // controller/document pair may mark the surface ready afterwards.
        _invalidatePopupDocument();
        final int generation = _documentGeneration;
        // 诊断（2026-09-22）：这一段只在**冷建**路径上出现——复用热槽 / 停驻 realm 的
        // 查词根本不会重新 loadStop。它在流水里现身本身就说明这次查词付了整页（约
        // 300KB 内联 HTML/CSS/JS）的解析成本。
        LookupPerfTrace.current?.mark('loadStop');
        videoDiag(
          VideoDiagCategory.popup,
          VideoDiagLevel.info,
          'webview loadStop (cold page parse completed)',
        );
        // Inject the same char caret as the reader (selection.js, a head script,
        // has already defined window.fushiSelection by load-stop). It stays
        // dormant until the reader hands it the cursor on lookup.
        _offerBridgeCapabilities(freshDocument: controller);
        controller.evaluateJavascript(source: _topPullReleaseJs);
        controller.evaluateJavascript(source: _selectionChangeReportJs);
        if (!hostOwnsDictionaryPopupPointerInput) {
          controller.evaluateJavascript(source: kPopupHeadSwipeReleaseJs);
        }
        // TODO-1353: 装一次 Ctrl+滚轮缩放监听（幂等 guard；warm 热槽也只装一次）。
        controller.evaluateJavascript(source: _zoomWheelJs);
        controller.evaluateJavascript(
          source: dictionaryPopupInputBridgeScript(_effectiveInputSpec),
        );
        unawaited(_completePopupLoad(controller, generation));
      },
      onReceivedError: (controller, request, error) {
        // BUG-7076：平台视图没建起来（Windows 图形环境建不出来等）时页面永远不会有内容，
        // 就地说明原因，不留一块空白。
        if (error.description.contains(kReaderWebViewCreationFailedSentinel)) {
          ErrorLogService.instance.log(
            'DictPopupWebview.creationFailed',
            error.description,
          );
          if (!mounted) return;
          setState(() => _creationFailure = error.description);
          widget.host.layout?.onRenderError?.call();
          return;
        }
        // TODO-058 fail-safe：主框架加载失败（弹窗 WebView 进程异常 / 资源拦截
        // 失败等）时 `popupRendered` 永不会发，挂起的冷层会永久不可见（点查词什么
        // 都不出）。这里通知宿主立即把该层翻可见（revealRendered），加载失败也至少
        // 显示空壳，不卡死。仅主框架失败触发，子资源失败不影响整体可见性。
        if (request.isForMainFrame ?? false) {
          debugPrint(
            '[PopupWebView] onReceivedError: ${error.description} '
            'url=${request.url}',
          );
          widget.host.layout?.onRenderError?.call();
        }
      },
      onConsoleMessage: (controller, consoleMessage) {
        final msg = consoleMessage.message;
        debugPrint('[PopupWebView] $msg');
        if (msg.startsWith('[LONGPRESS]')) {
          ErrorLogService.instance.log('PopupLongPress', msg);
        } else if (msg.startsWith('[RENDER_CONTENT]') ||
            msg.startsWith('[RICHTEXT]') ||
            msg.startsWith('[GLOSS_SECTION]') ||
            msg.startsWith('[RICHTEXT_HTML]')) {
          ErrorLogService.instance.log('PopupDebug', msg);
        }
      },
      onLoadResourceWithCustomScheme: (controller, request) async {
        final Uri url = request.url;
        final CustomSchemeResponse? document =
            popupDocumentCustomSchemeResponse(
              url,
              buildHtml: (String theme, String bg) {
                final String? html = buildInlinePopupHtmlIfReady(
                  themeAttr: theme,
                  bgHex: bg,
                );
                // 空文档能「加载成功」，onReceivedError 不会触发，popupRendered 也
                // 永不到来——必须在这里显式报渲染失败，否则冷层永久不可见（TODO-058）。
                if (html == null && mounted) {
                  widget.host.layout?.onRenderError?.call();
                }
                return html;
              },
            );
        if (document != null) return document;
        // P1-B：词条 JSON 投递（iOS / macOS，与文档同源）。
        if (url.toString().startsWith(kPopupEntriesUrlPrefix)) {
          final Uint8List? bytes = _entriesPayloadFor(url);
          return CustomSchemeResponse(
            data: bytes ?? Uint8List(0),
            // 过期 / 不认识的令牌回空体 + text/plain：JSON.parse 失败落空列表，而
            // 页面那边本来就按令牌作废了这次取回，不会画出来。
            contentType: bytes == null ? 'text/plain' : 'application/json',
            contentEncoding: 'utf-8',
          );
        }
        // 前缀判定在前，白名单只在真是字体请求时求值（理由同 shouldInterceptRequest）。
        if (isDictionaryFontUrl(url)) {
          final List<String>? roots = _resolveDictionaryFontRoots();
          if (roots == null) {
            return CustomSchemeResponse(
              data: Uint8List(0),
              contentType: 'text/plain',
              contentEncoding: '',
            );
          }
          return dictionaryFontCustomSchemeResponse(
            url,
            allowedRoots: roots,
            whitelistedPaths: _configuredDictionaryFontPaths(),
          );
        }
        final DictionaryPopupResourceSource? resources = mounted
            ? widget.resourceSource
            : null;
        if (resources != null) {
          return remoteDictionaryMediaCustomSchemeResponse(url, resources);
        }
        return dictionaryMediaCustomSchemeResponse(url);
      },
      // 非 null 本身就是救命动作：Java 侧据此 `return true`，不再连坐杀 app。
      onWebContentProcessDidTerminate: (InAppWebViewController _) =>
          unawaited(_deathGuard.handleWebContentTerminated()),
      onRenderProcessGone:
          (InAppWebViewController _, RenderProcessGoneDetail detail) =>
              unawaited(
                _deathGuard.handleDeath(
                  didCrash: detail.didCrash,
                  rendererPriorityAtExit: detail.rendererPriorityAtExit,
                ),
              ),
    );

    // TODO-896 症状②：Windows 上原生 WebView2 菜单已禁（hideDefaultSystemContextMenuItems
    // = isWindowsPlatform），右键改由 Flutter 层 [showMenu] 接管，锚点经 BUG-261 范式映射到
    // appUiScale 空间。非 Windows 平台不包 ContextMenuTrigger，保持原生菜单行为不变。
    // [HitTestBehavior.translucent] 让右键之外的所有指针事件照常落到 WebView（不抢左键
    // 框选 / 滚动 / 点击）。
    Widget menuWrappedWebView = webView;
    if (isWindowsPlatform) {
      menuWrappedWebView = ContextMenuTrigger(
        // 右键菜单改由绑定表决定唤出键（默认仍是右键）；右键被别的动作占用时自动让位。
        onInvoke: (Offset position) =>
            _showWindowsContextMenu(context, position),
        child: webView,
      );
    }
    // BUG-1451 键盘那一半：Windows 的 WebView2 走合成模式，fork 只转发鼠标、**不转发
    // 键盘**，复制键到不了 WebView2 的原生 copy。Flutter 焦点在弹窗平台视图的 FocusNode
    // 上时（它是本节点的后代），KeyEvent 沿焦点链冒泡到这里，就地接住。是否接管全由
    // 平台谓词 [desktopShouldHandleCopyGesture] 决定，本层不按平台包裹。
    //
    // ⚠️ 本层只在 Flutter 焦点**进了弹窗子树**时才收得到按键。macOS 上这件事不发生：
    // `AppKitView` 只在引擎回调 `onFocus` 时 requestFocus，macOS 引擎不发 viewFocused
    // （BUG-3131 排除路径里的真机事实），焦点一直停在宿主（阅读器 `_focusNode`）上。
    // 所以 macOS 的 ⌘C 由宿主分派：阅读器经 `visiblePopupStatesTopDown` 自顶向下调
    // [copyNativeSelectionForHost]（BUG-4204），不靠这一层。
    // `canRequestFocus:false` + `skipTraversal`：只做拦截，不参与遍历、不抢焦点，与
    // BUG-1347 那层宿主键桥同范式、互不干扰（它只转发宿主动作 token，不含复制键）。
    final Widget guardedWebView = KeyedSubtree(
      key: _deathGuard.rebuildKey,
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _handleDesktopCopyKey,
        child: menuWrappedWebView,
      ),
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        _capturePopupLayout(constraints);
        return guardedWebView;
      },
    );
  }

  JavaScriptHandlerCallback _callbackFor(
    PopupBridge bridge,
    InAppWebViewController controller,
  ) => switch (bridge) {
    // TODO-1392：查词弹窗 JS 渲染路径（renderPopup / __fushiContainer 等）抛异常，此前
    // 只 console.error → onConsoleMessage → debugPrint（永不进错误日志），uncaught 更彻底
    // 静默（popup.js 此前无 window.onerror）。BUG-706 那类 __fushiRoot 命名冲突致 renderPopup
    // TypeError 中止渲染时，用户看到「弹窗空白 + 错误日志为空」无从排查。popup.js 顶层现装
    // 全局 window.onerror / unhandledrejection + 渲染 catch，经此桥把 {source,message,stack}
    // 回传，落 ErrorLogService（错误日志页可见）。四查词表面（书内 / 视频 / 首页 / app 外悬浮）
    // 共用本 WebView，一处接通全覆盖。
    // 词典自带资源的取回通道（dict-media.js 的 fetchDictAsset / 沙箱媒体内联）：
    // 脚本源码与词典媒体字节都由 [dictAssetBridgeReply] 一个出口回答，应用外查词窗
    // 的同名桥（overlay_bridge_handlers）走同一个函数。
    PopupBridge.copySentence => (args) async {
      try {
        final Future<String> Function()? resolve =
            widget.host.sentences?.onCopySentence;
        if (resolve == null) return false;
        final String sentence = (await resolve()).trim();
        if (!mounted) return false;
        if (sentence.isEmpty) {
          FushiToast.show(
            msg: Translations.of(context).popup_copy_sentence_empty,
          );
          return false;
        }
        await _copySelectionToClipboard(sentence);
        return true;
      } on Exception catch (e, stack) {
        ErrorLogService.instance.log('DictPopupWebview.copySentence', e, stack);
        return false;
      }
    },
    // 目录「和原句有关」黄点：popup.js 要本次查词所在的句子，只读、不写剪贴板、不弹
    // toast。与「复制当前句」同一个来源（[PopupSentenceBridge.onCopySentence]）；
    // 门控 window.__fushiLookupSentenceHost。拿不到回空串，popup.js 只用词性判据。
    PopupBridge.lookupSentence => (args) async {
      try {
        final Future<String> Function()? resolve =
            widget.host.sentences?.onCopySentence;
        if (resolve == null) return '';
        return (await resolve()).trim();
      } on Exception catch (e, stack) {
        ErrorLogService.instance.log(
          'DictPopupWebview.lookupSentence',
          e,
          stack,
        );
        return '';
      }
    },
    // 「内容内搜索」变形匹配（搜 take 命中 took）：popup.js 把弹窗正文的去重词形 / 文字段
    // 一批送来，回每段的词元 + 原形。结果来自哪台设备就问哪台的词典引擎
    // （[DictionaryPopupResourceSource.lemmaTokens]），本机结果走本机引擎；应用外查词窗
    // 的同名桥（overlay_bridge_handlers）走同一个 [popupLemmasBridgeReply]。
    PopupBridge.popupLemmas => (args) {
      final DictionaryPopupResourceSource? resources = mounted
          ? widget.resourceSource
          : null;
      return _guardJsBridge<Object?>(
        'DictPopupWebview.popupLemmas',
        null,
        ErrorLogService.instance,
        () => popupLemmasBridgeReply(
          args.isNotEmpty ? args.first : null,
          resolve: resources?.lemmaTokens,
        ),
      );
    },
    PopupBridge.dictStorage => (args) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.dictStorage',
        null,
        ErrorLogService.instance,
        () => dictStorageBridgeReply(args.isNotEmpty ? args.first : null),
      );
    },
    PopupBridge.getDictAsset => (args) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.getDictAsset',
        null,
        ErrorLogService.instance,
        () => dictAssetBridgeReply(
          args.isNotEmpty ? args.first : null,
          resources: mounted ? widget.resourceSource : null,
        ),
      );
    },

    PopupBridge.reportJsError => (args) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.reportJsError',
        null,
        ErrorLogService.instance,
        () {
          logPopupJsError(ErrorLogService.instance, args);
          return null;
        },
      );
    },

    PopupBridge.hostInputToken => (args) {
      final Object? value = args.isEmpty ? null : args.first;
      if (value is String) _onHostInputToken(value);
      return null;
    },

    // BUG-1093：单词音频真实播放结果回传（见 playWordAudioUrl）。args =
    // [token, ok]；未知/迟到的 token 直接丢弃（Dart 侧已超时走了兜底）。
    PopupBridge.wordAudioPlayed => (args) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.wordAudioPlayed',
        null,
        ErrorLogService.instance,
        () {
          final int? token = args.isNotEmpty
              ? (args[0] as num?)?.toInt()
              : null;
          final bool ok = args.length > 1 && args[1] == true;
          // BUG-1204：失败原因（args[2]）记进诊断日志——首播失败到底是 autoplay
          // 拦截还是解码失败，决定了修法，不能再只留一个 false。成功不记。
          if (!ok) {
            final String reason = (args.length > 2 ? '${args[2]}' : '').trim();
            ErrorLogService.instance.logDiagnostic(
              'DictPopupWebview.wordAudioPlayed',
              'WebView 播放失败 token=$token '
                  'reason=${reason.isEmpty ? 'unreported' : reason}',
            );
          }
          if (token != null) {
            final Completer<bool>? pending = _pendingWordAudioPlays.remove(
              token,
            );
            if (pending != null && !pending.isCompleted) {
              pending.complete(ok);
            }
          }
          return null;
        },
      );
    },

    PopupBridge.tapOutside => (_) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.tapOutside',
        null,
        ErrorLogService.instance,
        () {
          widget.host.layout?.onTapOutside?.call();
          return null;
        },
      );
    },

    // TODO-1353: Ctrl+滚轮缩放回传的新词典字号 → 夹紧后持久化到 dictionaryFontSize。
    // JS 侧已就地改了 zoom（即时反馈），这里落 DB 让缩放跨弹窗 / 重开后记住。
    // setDictionaryFontSize 走 preferences（notifyListeners），下次 buildPopupSettingsJs
    // 注入的 zoom 与 __fushiPopupFontSize 即为新值，四端（书内 / 首页 / 视频 / 外部
    // 悬浮）共用同一 WebView 均生效。
    PopupBridge.popupZoomFont => (args) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.popupZoomFont',
        null,
        ErrorLogService.instance,
        () {
          final Object? raw = args.isNotEmpty ? args[0] : null;
          final double? fs = raw is num
              ? raw.toDouble()
              : double.tryParse(raw?.toString() ?? '');
          if (fs == null) return null;
          ref
              .read(preferencesRepositoryProvider)
              .setDictionaryFontSize(clampPopupZoomFontSize(fs));
          return null;
        },
      );
    },

    PopupBridge.scrolledToBottom => (_) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.scrolledToBottom',
        null,
        ErrorLogService.instance,
        () {
          widget.host.layout?.onScrolledToBottom?.call();
          return null;
        },
      );
    },

    // 词头行里宿主声明的按钮（关闭 / 后退 / 弹窗设置 / 收藏句子……）被点了。
    PopupBridge.popupHostAction => (args) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.popupHostAction',
        null,
        ErrorLogService.instance,
        () {
          final Object? raw = args.isNotEmpty ? args.first : null;
          if (raw is! Map) return null;
          _hostActionAnchor = _takeWireRect(args, 0);
          widget.host.chrome?.run('${raw['action']}', extra: _ownHostActions());
          return null;
        },
      );
    },

    PopupBridge.popupHostScroll => (args) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.popupHostScroll',
        null,
        ErrorLogService.instance,
        () {
          if (!mounted || widget.host.layout?.forwardScrollToHost != true) {
            return null;
          }
          final WebViewScrollSample? sample = WebViewScrollSample.fromJs(
            args.isEmpty ? null : args.first,
          );
          if (sample != null) _hostScrollBridge.dispatch(context, sample);
          return null;
        },
      );
    },

    PopupBridge.popupNavState => (args) {
      if (mounted && _isCurrentPopupController(controller)) {
        _jump.update(
          state: PopupJumpState.parse(args.isNotEmpty ? args.first : null),
        );
      }
      return null;
    },

    PopupBridge.popupSelectionChanged => (_) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.popupSelectionChanged',
        null,
        ErrorLogService.instance,
        () {
          if (mounted) {
            const PopupSelectionChangedNotification().dispatch(context);
          }
          return null;
        },
      );
    },

    PopupBridge.topPullReleased => (_) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.topPullReleased',
        null,
        ErrorLogService.instance,
        () {
          widget.host.layout?.onTopPullReleased?.call();
          return null;
        },
      );
    },

    PopupBridge.sideSwipeReleased => (args) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.sideSwipeReleased',
        null,
        ErrorLogService.instance,
        () {
          final Object? dx = args.length > 1 ? args[1] : null;
          if (dx is num && dx.isFinite) {
            widget.host.layout?.onSideSwipeReleased?.call(dx.toDouble());
          }
          return null;
        },
      );
    },

    // BUG-2734：裁剪模式下内容在两次渲染之间变高的复报（见 popup.js
    // __fushiObserveContentResize）。只更新外壳高度，不碰渲染 token / reveal。
    PopupBridge.popupContentResized => (args) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.popupContentResized',
        null,
        ErrorLogService.instance,
        () {
          if (!_ready || !_isCurrentPopupController(controller)) {
            return null;
          }
          final Object? rawContent = args.isNotEmpty ? args[0] : null;
          final double? contentHeight = rawContent is num
              ? rawContent.toDouble()
              : double.tryParse(rawContent?.toString() ?? '');
          final Object? rawViewport = args.length > 1 ? args[1] : null;
          final RenderObject? renderObject = context.findRenderObject();
          final double? viewportHeight = resolvePopupViewportHeight(
            reportedHeight: rawViewport is num
                ? rawViewport.toDouble()
                : double.tryParse(rawViewport?.toString() ?? ''),
            layoutHeight:
                renderObject is RenderBox &&
                    renderObject.attached &&
                    renderObject.hasSize
                ? renderObject.size.height
                : null,
          );
          if (contentHeight != null &&
              viewportHeight != null &&
              !_pushedPlaceholder) {
            widget.host.layout?.onContentMetrics?.call(
              contentHeight,
              viewportHeight,
            );
          }
          return null;
        },
      );
    },

    // P1-B：拦截投递的词条 JSON 取不回来（平台 / 文档 origin 不放行）。本 WebView
    // 停用拦截投递、记错误日志（不静默），并用字面量重推当前结果——用户看到的仍是
    // 这次查词的结果，只是慢一档。旧令牌的失败不理（已被更新的推送取代）。
    PopupBridge.popupEntriesFetchFailed => (args) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.popupEntriesFetchFailed',
        null,
        ErrorLogService.instance,
        () {
          if (!_ready || !_isCurrentPopupController(controller)) {
            return null;
          }
          final Object? rawToken = args.isNotEmpty ? args[0] : null;
          final int? token = rawToken is num
              ? rawToken.toInt()
              : int.tryParse(rawToken?.toString() ?? '');
          if (token != _renderToken) return null;
          final String reason = args.length > 1
              ? (args[1]?.toString() ?? '')
              : '';
          _entriesFetchUnavailable = true;
          _entriesPayload = null;
          ErrorLogService.instance.log(
            'DictPopupWebview.popupEntriesFetch',
            'entries fetch failed, falling back to inline literal: '
                '$reason',
          );
          _pushResults();
          return null;
        },
      );
    },

    PopupBridge.popupRendered => (args) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.popupRendered',
        null,
        ErrorLogService.instance,
        () {
          if (!_ready || !_isCurrentPopupController(controller)) {
            return null;
          }
          final Object? rawToken = args.length > 1 ? args[1] : null;
          final int? token = rawToken is num
              ? rawToken.toInt()
              : int.tryParse(rawToken?.toString() ?? '');
          if (token != null && token != _renderToken) {
            // 作废的渲染信号（这一批结果已被更新的一次推送取代）。记一行：
            // 「渲染了两遍」本身就是一种可感知的慢，且会让第一遍的 reveal 空等。
            videoDiag(
              VideoDiagCategory.popup,
              VideoDiagLevel.v,
              'popupRendered stale token=$token current=$_renderToken',
            );
            return null;
          }
          // 诊断（2026-09-22）：JS 侧 renderPopup() 画完的时刻。push → rendered
          // 这一段是 WebView 内部的真实渲染耗时，与 Dart 侧注入耗时分开计。
          LookupPerfTrace.current?.mark('rendered');
          final double? contentHeight =
              (args.isNotEmpty ? args[0] : null) is num
              ? (args[0] as num).toDouble()
              : double.tryParse(
                  (args.isNotEmpty ? args[0] : null)?.toString() ?? '',
                );
          final Object? rawViewport = args.length > 2 ? args[2] : null;
          final double? reportedViewportHeight = rawViewport is num
              ? rawViewport.toDouble()
              : double.tryParse(rawViewport?.toString() ?? '');
          final RenderObject? renderObject = context.findRenderObject();
          final double? viewportHeight = resolvePopupViewportHeight(
            reportedHeight: reportedViewportHeight,
            layoutHeight:
                renderObject is RenderBox &&
                    renderObject.attached &&
                    renderObject.hasSize
                ? renderObject.size.height
                : null,
          );
          if (contentHeight != null &&
              viewportHeight != null &&
              !_pushedPlaceholder) {
            widget.host.layout?.onContentMetrics?.call(
              contentHeight,
              viewportHeight,
            );
          }
          // 记录「当前已推结果渲染完成」，供 refreshCurrentResult 去重判定
          // （识别渲染信号早于宿主盖板架起的竞态）。
          _lastRenderedResult = _lastPushedResult;
          _lastRenderedPending = _lastPushedPending;
          _lastRenderedSession = _lastPushedSession;
          // 翻阅桥：渲染（含尾批）每落一次就幂等地补上可翻阅词典的按钮。
          if (widget.host.browse != null) {
            controller.evaluateJavascript(
              source:
                  'window.__fushiDecorateBrowseBridges && '
                  'window.__fushiDecorateBrowseBridges();',
            );
          }
          // 只有当前这次 popupRendered 对应的是本层当前真实结果（非空闲 / 搜索期占位，且
          // widget.result / lookupSession 没在帧间隙换成更新的一次查词），才发 onRendered
          // 驱动宿主翻可见。否则复用热槽换词时，占位渲染（或上一轮旧结果）的 popupRendered
          // 若抢在新结果 push 前抵达，会把尚未推入新结果的旧 DOM 提前翻出来。
          final bool renderedCurrentResult =
              !_pushedPlaceholder &&
              identical(_lastPushedResult, widget.result) &&
              _lastPushedSession == widget.lookupSession;
          if (renderedCurrentResult) {
            widget.host.layout?.onRendered?.call();
          }
          // TODO-1152：全高填充宿主（in-app 查词结果区）渲染完成后补一次表面
          // 重绘 nudge，逼 Windows WebView2/WGC 捕获完整视口，消除下半屏黑。
          if (widget.nudgeSurfaceOnRender) _nudgeSurfaceRepaint();
          return null;
        },
      );
    },

    PopupBridge.mineEntry => (args) async {
      // BUG-293: the mine/update bridge handlers MUST always return a
      // MinePopupResult JSON and never let an exception escape into the
      // native inappwebview JS-handler bridge. An override
      // (e.g. VideoFushiPage._mineVideoCard) or writeDictionaryMediaCache
      // can throw during the re-mine media-capture path (ffmpeg / window
      // screenshot / WebView2 frame); an unhandled exception crossing the
      // Dart->native JS-handler boundary takes the whole process down
      // (crash). Honour the same "return, never throw" contract BUG-077
      // established for the repository layer and surface the cause
      // (BUG-089) instead of crashing.
      try {
        if (args.isNotEmpty &&
            args[0] is Map &&
            _exitsFor(args[0])?.onMineEntry != null) {
          // 「高级制卡」往返的覆盖项在这里同步并进 fields（解析后、交宿主前，
          // 不隔 await），普通点「+」时原样不动。
          final _ConfirmRequest? request = _confirmationFor(args[0] as Map);
          final mine = _beginMine(request);
          final fields = _withConfirmMineOverrides(
            request,
            Map<String, String>.from(
              (args[0] as Map).map(
                (k, v) => MapEntry(k.toString(), v.toString()),
              ),
            ),
          );
          // 落盘词典媒体（gaiji）字节供 repo 嵌进卡片；必须在 onMineEntry
          // （->repo.mineEntry 读缓存）之前完成。空/无媒体时内部直接返回。
          // 结果来自别的设备时清单留空（本机没有那部词典，卡由那台设备落地）。
          await writeDictionaryMediaCache(
            _dictionaryMediaForLocalMining(
              fields,
              foreignResult: request?.foreignResult,
            ),
          );
          // BUG-2634：Dart 的 async 函数同步执行到首个 await，所以这一行返回
          // 时宿主已经跑完它的同步前缀。**只有担保「草稿在首个 await 之前读完」
          // 的宿主**（`releaseWhenPayloadConsumed`）才据此提前关窗；不担保的
          // （阅读器经制卡串行队列入队）在内部降级成「只解除超时」。
          // TODO-270 D：回传结构化结果（ankiConnect + noteId）给 popup.js，
          // 让它把刚制的这张标记为「最新可改」第三态。失败原因经
          // MineFailureNotice 恰好说一次（弹窗已不在就改由宿主 toast）。
          return await _runMineBridge(
            () => mine.mining!.onMineEntry!(fields),
            origin: mine.onScreen,
            afterHostEntered: () => _hostTookPayload(
              request,
              mine.mining,
              fields,
              overwrite: false,
            ),
            fields: fields,
            request: request,
          );
        }
      } on _ExpiredConfirmation {
        return <String, Object?>{
          'ankiConnect': false,
          'staleConfirmation': true,
        };
      } on NativeLibraryUnavailableError {
        rethrow;
      } catch (e, stack) {
        ErrorLogService.instance.log('DictPopupWebview.mineEntry', e, stack);
        if (args.isNotEmpty) return _failedConfirmation(args.first);
      }
      return MinePopupResult.error().toJson();
    },

    // 一键「+」的登记：点下 / 提交 / 走完，见 [_onMineSubmission]。
    PopupBridge.mineSubmission => (args) {
      try {
        _onMineSubmission(args.isNotEmpty ? args[0] : null);
      } on Exception catch (e, stack) {
        ErrorLogService.instance.log(
          'DictPopupWebview.mineSubmission',
          e,
          stack,
        );
      }
      return null;
    },

    // BUG-3652 续：失败回包到达时发起制卡的按钮已被重渲染摘掉（同一层换了词 /
    // 原地跳转 / 热槽复用），popup.js 不画提示，回这条桥让宿主 toast 一次。
    PopupBridge.mineFailureUnseen => (args) {
      try {
        MineFailureNotice.reportUnseen(args.isNotEmpty ? args[0] : null);
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'DictPopupWebview.mineFailureUnseen',
          e,
          stack,
        );
      }
      return null;
    },

    // TODO-1007/1008：点 ✓（卡已存在）时 popup.js 调本处理器（带当前词条制卡
    // payload）。宿主据 expression/reading 反查全部命中卡并弹操作选择（覆写指定
    // 张 / 新增重复卡 / 查看·在 Anki 中打开），执行后回 MinePopupResult 刷新 ✓。
    // 与 mineEntry 同样：先落盘词典媒体字节（覆写/新增都要嵌外字），自带 try/catch
    // 永不让异常穿过原生桥（BUG-293），返回结构化结果。
    PopupBridge.minedCardAction => (args) async {
      try {
        if (args.isNotEmpty &&
            args[0] is Map &&
            _exitsFor(args[0])?.onMinedCardAction != null) {
          // 覆盖项并进这份 fields：宿主的 mineNew / overwrite 两条分支都从它
          // 出发，用户在操作单里选哪条都带着本次的调整。
          final _ConfirmRequest? request = _confirmationFor(args[0] as Map);
          final mine = _beginMine(request);
          final fields = _withConfirmMineOverrides(
            request,
            Map<String, String>.from(
              (args[0] as Map).map(
                (k, v) => MapEntry(k.toString(), v.toString()),
              ),
            ),
          );
          // 结果来自别的设备时清单留空（本机没有那部词典，卡由那台设备落地）。
          await writeDictionaryMediaCache(
            _dictionaryMediaForLocalMining(
              fields,
              foreignResult: request?.foreignResult,
            ),
          );
          // BUG-2634 第二轮：这条路（这个词以前制过卡）会弹「覆写 / 新增重复
          // / 取消」的模态操作单，**无限等用户做选择**，选完还要等整张卡落地。
          // 所以这里只解除超时、**不**提前关窗：
          //   * 不解除 → 45 秒计时盖住「等人」，超时后报的正是用户原话那句
          //     「查词弹窗已经关掉了」，还会把用户正在用的操作单 pop 掉；
          //   * 提前关窗 → 草稿是用户选完之后、在 mineNew / overwrite 里才被
          //     读走的，关早了就会被弹窗关栈清掉（= 另一头的静默丢草稿）。
          // 对话框在整条链路落地时关，这正是这条路该有的样子：用户本来就在
          // 上面那张模态单里忙着。
          // 第二个参数是 popup.js 的手势意图（右键 / 长按 = 管理，必须弹选择单）。
          final Object? intent = args.length > 1 ? args[1] : null;
          final bool openChooser =
              intent is Map && intent['openChooser'] == true;
          // 点的是哪颗制卡方案按钮：操作单顶上写它的名字与牌组（拍板台 pr5389b）。
          if (intent is Map) {
            if (intent['buttonLabel'] case final String label
                when label.isNotEmpty) {
              fields[kMinedCardButtonLabelField] = label;
            }
          }
          return await _runMineBridge(
            () => mine.mining!.onMinedCardAction!(
              fields,
              openChooser: openChooser,
            ),
            origin: mine.onScreen,
            fields: fields,
            request: request,
          );
        }
      } on _ExpiredConfirmation {
        return <String, Object?>{
          'ankiConnect': false,
          'staleConfirmation': true,
        };
      } on NativeLibraryUnavailableError {
        rethrow;
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'DictPopupWebview.minedCardAction',
          e,
          stack,
        );
        if (args.isNotEmpty) return _failedConfirmation(args.first);
      }
      return MinePopupResult.error().toJson();
    },

    // BUG-3492：卡还在后台写入时的覆盖请求 → 宿主排队，落地后自动覆盖。与
    // minedCardAction 同样带上「高级制卡」的覆盖项、先落盘词典媒体；永不让异常穿过
    // 原生桥（BUG-293），也**绝不回 null**（Windows 原生桥对 null 答复曾直接崩，
    // BUG-1918）——没接线的宿主回 accepted:false。
    PopupBridge.queueOverwrite => (args) async {
      try {
        if (args.isNotEmpty &&
            args[0] is Map &&
            _exitsFor(args[0])?.onQueueOverwrite != null) {
          final _ConfirmRequest? request = _confirmationFor(
            args[0] as Map,
            probe: true,
          );
          final mine = _beginMine(request);
          final fields = _withConfirmMineOverrides(
            request,
            Map<String, String>.from(
              (args[0] as Map).map(
                (k, v) => MapEntry(k.toString(), v.toString()),
              ),
            ),
          );
          await writeDictionaryMediaCache(
            _dictionaryMediaForLocalMining(
              fields,
              foreignResult: request?.foreignResult,
            ),
          );
          // 宿主在首个 await 之前同步冻结覆盖要用的全部输入（区间 / 覆盖项 /
          // 锁帧）。只有**收下了**才算读走 payload、允许对话框提前关：没收下时
          // popup.js 会在同一次点击里接着走 minedCardAction（已落地）等正常
          // 路径，那条桥还要读本次往返的覆盖项，提前关窗会把它们清掉。
          //
          // 一键「+」从这里起算交到宿主手上；没收下就退回去，同一次点击接着走别的路。
          final bool tapped = request != null && request.trip == null;
          if (tapped) request.claimed = true;
          final QueuedOverwriteReply reply;
          try {
            reply = await mine.mining!.onQueueOverwrite!(fields);
          } on Object {
            if (tapped) request.claimed = false;
            rethrow;
          }
          if (reply.accepted) {
            request?.hostStarted();
            if (tapped) {
              request.handoff
                ?..captured()
                ..settled(landed: true);
              request.settle(const MinePopupResult.queued());
              _signalMinesDelivered();
            }
          } else if (tapped) {
            request.claimed = false;
          }
          return reply.toJson();
        }
      } on NativeLibraryUnavailableError {
        rethrow;
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'DictPopupWebview.queueOverwrite',
          e,
          stack,
        );
      }
      return const QueuedOverwriteReply().toJson();
    },

    // TODO-1360 / BUG-2051：已制卡的词旁 ↗「在 Anki 中打开卡片」按钮 → popup.js 调
    // 本处理器（带 expression/reading）。宿主把 Anki 浏览器过滤到这个词已有的卡，
    // 并回传三态结局名（'opened' / 'noMatch' / 'failed'），popup.js 据此就地提示。
    // 自带 try/catch 永不让异常穿过原生桥（BUG-293）；异常与未接线一律回
    // 'failed'——**绝不回 null**：null 是「这个宿主根本没接这根桥」的专用信号，
    // popup.js 靠它区分「打不开」与「没人管」，两者混一起就又变回点了没反应。
    PopupBridge.openInAnki => (args) async {
      try {
        if (args.isNotEmpty &&
            args[0] is Map &&
            widget.host.mining?.onOpenInAnki != null) {
          final data = args[0] as Map;
          final expression = (data['expression'] ?? '').toString();
          final reading = (data['reading'] ?? '').toString();
          final AnkiOpenWordOutcome outcome =
              await widget.host.mining!.onOpenInAnki!(expression, reading);
          if (outcome == AnkiOpenWordOutcome.failed) {
            // 反馈 6lORfLyhXd：「找到了卡却打不开」此前只在弹窗里提示一句、日志里
            // 什么都没有，反馈带回来的日志无从判断是哪一步、哪个后端。
            final String backend = ankiRepositoryChainLabel(
              ref.read(ankiRepositoryProvider),
            );
            ErrorLogService.instance.log(
              'DictPopupWebview.openInAnki',
              'openWordInAnki failed '
                  '(backend: $backend, expression: $expression)',
              null,
            );
          }
          return outcome.name;
        }
      } on Exception catch (e, stack) {
        ErrorLogService.instance.log('DictPopupWebview.openInAnki', e, stack);
      }
      return AnkiOpenWordOutcome.failed.name;
    },

    // TODO-270 D：覆盖「最新制的那张卡」——popup.js 点绿 ✓ 时带笔记句柄和新字段
    // 调本处理器，走 repo.updateMinedNote 按句柄 真实覆盖（不删旧建新、不查重）。
    PopupBridge.updateEntry => (args) async {
      // BUG-293: same boundary contract as mineEntry above — an escaping
      // exception from the update-in-place override (re-mining the just-
      // mined word after deleting its Anki card hits this green check path)
      // must become a logged failure, not an unhandled exception across
      // the native bridge that crashes the app.
      try {
        if (args.isNotEmpty &&
            args[0] is Map &&
            _exitsFor((args[0] as Map)['fields'])?.onUpdateEntry != null) {
          final data = args[0] as Map;
          final AnkiNoteHandle? note = AnkiNoteHandle.fromMap(data);
          final fieldsRaw = data['fields'];
          if (note == null || fieldsRaw is! Map) {
            return MinePopupResult.error().toJson();
          }
          // 覆写同样带上本次「高级制卡」的覆盖项（媒体类调整照样生效；
          // 卡组覆盖对覆写无效——卡留在原卡组）。
          final _ConfirmRequest? request = _confirmationFor(fieldsRaw);
          final mine = _beginMine(request);
          final fields = _withConfirmMineOverrides(
            request,
            Map<String, String>.from(
              fieldsRaw.map((k, v) => MapEntry(k.toString(), v.toString())),
            ),
          );
          // 与制卡同链路：先落盘词典媒体字节，再覆盖卡片（repo 从缓存读外字）。
          // 结果来自别的设备时清单留空（本机没有那部词典，卡由那台设备落地）。
          await writeDictionaryMediaCache(
            _dictionaryMediaForLocalMining(
              fields,
              foreignResult: request?.foreignResult,
            ),
          );
          // BUG-2634：与 mineEntry 同一条纪律（覆写路径同样在首个 await 之前
          // 读走草稿），同样按宿主的担保决定是提前关窗还是只解除超时。
          return await _runMineBridge(
            () => mine.mining!.onUpdateEntry!(note, fields),
            origin: mine.onScreen,
            afterHostEntered: () =>
                _hostTookPayload(request, mine.mining, fields, overwrite: true),
            fields: fields,
            request: request,
          );
        }
      } on _ExpiredConfirmation {
        return <String, Object?>{
          'ankiConnect': false,
          'staleConfirmation': true,
        };
      } on NativeLibraryUnavailableError {
        rethrow;
      } catch (e, stack) {
        ErrorLogService.instance.log('DictPopupWebview.updateEntry', e, stack);
        if (args.isNotEmpty && args.first is Map) {
          return _failedConfirmation((args.first as Map)['fields']);
        }
      }
      return MinePopupResult.error().toJson();
    },

    PopupBridge.miningSchemeDecks => (args) async {
      try {
        final AppModel app = ref.read(appProvider);
        return await popupMiningSchemeDecksBridgeReply(
          config: ref.read(preferencesRepositoryProvider).popupHeaderButtons,
          repository: ref.read(ankiRepositoryProvider),
          pairedHost: app.miningDestination is PairedHostDestination,
        );
      } on Exception catch (e, stack) {
        ErrorLogService.instance.log(
          'DictPopupWebview.miningSchemeDecks',
          e,
          stack,
        );
        return null;
      }
    },

    // 应用内的「弹窗设置」面板是 Flutter 画的，页面这边只有拖侧边把手要存位置。
    PopupBridge.popupSettings => (args) async {
      final Object? request = args.isNotEmpty ? args.first : null;
      if (request is! Map ||
          request['op'] != 'write' ||
          request['id'] != kPopupNavPositionSettingId) {
        return null;
      }
      final Object? value = request['value'];
      if (value is! num) return null;
      await ref
          .read(preferencesRepositoryProvider)
          .setPopupNavPosition(value.round());
      return const <String, Object?>{};
    },

    PopupBridge.miningDecks => (args) async {
      try {
        final AppModel app = ref.read(appProvider);
        return await popupMiningDecksBridgeReply(
          repository: ref.read(ankiRepositoryProvider),
          destination: app.miningDestination,
          srsDestination: app.srsMiningDestination,
        );
      } on Exception catch (e, stack) {
        ErrorLogService.instance.log('DictPopupWebview.miningDecks', e, stack);
        return null;
      }
    },

    PopupBridge.duplicateCheck => (args) async {
      return _guardJsBridge<bool>(
        'DictPopupWebview.duplicateCheck',
        false,
        ErrorLogService.instance,
        () async {
          if (args.isNotEmpty && args[0] is Map) {
            final data = args[0] as Map;
            final expression = data['expression']?.toString() ?? '';
            final reading = data['reading']?.toString() ?? '';
            if (expression.isEmpty) return false;
            final Object? overrides = data['overrides'];
            return await _miningFor(
                  expression,
                  reading,
                )?.onDuplicateCheck?.call(
                  expression,
                  reading,
                  overrides is Map
                      ? MiningRequestOverrides.fromJson(overrides)
                      : null,
                ) ??
                false;
          }
          return false;
        },
      );
    },

    // Fushi 复习词状态 / 打开卡片（popup.js createSrsStatusBadge）。不经各宿主的
    // 回调：所有挂本 WebView 的表面（app 内弹窗、独立查词页、阅读器 / 视频 / 漫画 /
    // 游戏串流……）都在这里一次接上，入口新增时不会漏。复习模块关着时
    // SrsAppHost.current 为 null → 恒回 null / false；注入的 __fushiSrsEnabled=false
    // 已让 JS 根本不发这两根桥。
    PopupBridge.srsTermStatus =>
      (args) => _guardJsBridge<Map<String, Object?>?>(
        'DictPopupWebview.srsTermStatus',
        null,
        ErrorLogService.instance,
        () => srsHandleTermStatusBridge(args, SrsAppHost.current),
      ),
    // 批量版：popup.js 把一轮可见 / 预取范围内的词合成一次桥往返。
    PopupBridge.kanjiStrokes => (args) => _guardJsBridge<Map<String, Object?>?>(
      'DictPopupWebview.kanjiStrokes',
      null,
      ErrorLogService.instance,
      () => popupKanjiStrokes(args.isEmpty ? null : args.first),
    ),
    PopupBridge.srsTermStatusBatch =>
      (args) => _guardJsBridge<Map<String, Object?>?>(
        'DictPopupWebview.srsTermStatusBatch',
        null,
        ErrorLogService.instance,
        () => srsHandleTermStatusBatchBridge(args, SrsAppHost.current),
      ),
    PopupBridge.srsOpenCard => (args) => _guardJsBridge<bool>(
      'DictPopupWebview.srsOpenCard',
      false,
      ErrorLogService.instance,
      () => srsHandleOpenCardBridge(args, SrsAppHost.current),
    ),

    // TODO-614：覆写范围=「全部」时，popup.js 在 lookup-time 探测到已制卡且不是
    // 本会话最近一张时调本处理器，按与查重同一条件反查一张可覆写的已存在 note id
    // （多张取最近一张）。回 null（默认 latest / 无匹配 / 后端拿不到 id）时 popup.js
    // 不改态，维持旧两态行为。
    PopupBridge.overwriteTargetNoteId => (args) async {
      return _guardJsBridge<Map<String, Object?>?>(
        'DictPopupWebview.overwriteTargetNoteId',
        null,
        ErrorLogService.instance,
        () async {
          if (args.isEmpty || args[0] is! Map) return null;
          final data = args[0] as Map;
          final expression = data['expression']?.toString() ?? '';
          final reading = data['reading']?.toString() ?? '';
          if (expression.isEmpty) return null;
          return (await _miningFor(
            expression,
            reading,
          )?.onOverwriteTargetNoteId?.call(expression, reading))?.toJson();
        },
      );
    },

    PopupBridge.favoriteEntry => (args) async {
      return _guardJsBridge<bool>(
        'DictPopupWebview.favoriteEntry',
        false,
        ErrorLogService.instance,
        () async {
          if (args.isNotEmpty &&
              args[0] is Map &&
              widget.host.favorites?.onFavoriteEntry != null) {
            final fields = Map<String, String>.from(
              (args[0] as Map).map(
                (k, v) => MapEntry(k.toString(), v.toString()),
              ),
            );
            if ((fields['expression'] ?? '').isEmpty) return false;
            return widget.host.favorites!.onFavoriteEntry!(fields);
          }
          return false;
        },
      );
    },

    PopupBridge.favoriteCheck => (args) async {
      return _guardJsBridge<bool>(
        'DictPopupWebview.favoriteCheck',
        false,
        ErrorLogService.instance,
        () async {
          if (args.isNotEmpty &&
              args[0] is Map &&
              widget.host.favorites?.onFavoriteCheck != null) {
            final data = args[0] as Map;
            final expression = data['expression']?.toString() ?? '';
            final reading = data['reading']?.toString() ?? '';
            if (expression.isEmpty) return false;
            return widget.host.favorites!.onFavoriteCheck!(expression, reading);
          }
          return false;
        },
      );
    },

    // TODO-270 F/G：弹窗「+句」追加当前句到本卡草稿（乙方案）。不碰 mineEntry
    // 字段契约——只发「append 当前句」信号给宿主，宿主把当前句推进草稿并回传
    // 草稿现有句数（含本句），popup 据此更新「已攒 N 句」角标。三表面共用入口。
    // 已废弃（TODO-393 用「上 N 句 / 下 N 句」方向选择器取代单按钮逐句追加）：popup.js
    // 不再调用 appendSentence，onAppendSentence 链路成死码；保留待 TODO-393 稳定后清理。
    PopupBridge.appendSentence => (_) async {
      return _guardJsBridge<int>(
        'DictPopupWebview.appendSentence',
        0,
        ErrorLogService.instance,
        () async {
          if (widget.host.sentences?.onAppendSentence != null) {
            return widget.host.sentences!.onAppendSentence!();
          }
          return 0;
        },
      );
    },

    // TODO-393：popup 点「上 N 句 / 下 N 句」把当前句前/后 N 句作上下文整体设进
    // 宿主草稿（不掺历史累积），回传上下文句总数（上 N + 下 N）供 popup 更新角标。
    PopupBridge.setSentenceContext => (args) async {
      return _guardJsBridge<int>(
        'DictPopupWebview.setSentenceContext',
        0,
        ErrorLogService.instance,
        () async {
          if (widget.host.sentences?.onSetSentenceContext == null) return 0;
          int prevCount = 0;
          int nextCount = 0;
          if (args.isNotEmpty && args[0] is Map) {
            final Map<dynamic, dynamic> data = args[0] as Map;
            prevCount = (data['prev'] as num?)?.toInt() ?? 0;
            nextCount = (data['next'] as num?)?.toInt() ?? 0;
          }
          return widget.host.sentences!.onSetSentenceContext!(
            prevCount,
            nextCount,
          );
        },
      );
    },

    // TODO-382「+句」可撤销：popup 点「清空已加句子」清空宿主草稿，回传清空后句数
    // （恒 0）。与 appendSentence 对称——只发「清空草稿」信号，不碰 mineEntry 字段契约。
    PopupBridge.clearSentenceDraft => (_) async {
      return _guardJsBridge<int>(
        'DictPopupWebview.clearSentenceDraft',
        0,
        ErrorLogService.instance,
        () async {
          if (widget.host.sentences?.onClearSentenceDraft != null) {
            return widget.host.sentences!.onClearSentenceDraft!();
          }
          return 0;
        },
      );
    },

    // 「高级制卡」：popup 点某词条的「高级制卡」→ 宿主弹 app 原生顶层对话框
    // （BUG-763/766：不画在弹窗 WebView 内，那受弹窗尺寸/半透明限制）。
    // args[0] = {entryIndex, matched, expression, reading, wordAudio}。
    PopupBridge.openAdvancedMining => (args) async {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.openAdvancedMining',
        null,
        ErrorLogService.instance,
        () async {
          final OpenAdvancedMiningCallback? open =
              widget.host.mining?.onOpenAdvancedMining;
          if (open == null) return null;
          // BUG-1326：popup.js 传对象；也兼容 JSON 字符串（老的扩展 vendor 副本
          // 曾经 stringify 过），否则 entryIndex 静默退化成 0 → 确认制卡永远点
          // 第一个词条。
          final Map<dynamic, dynamic>? data = decodeBridgeMap(
            args.isEmpty ? null : args[0],
          );
          await open(
            (data?['entryIndex'] as num?)?.toInt() ?? 0,
            data?['matched']?.toString() ?? '',
            data?['expression']?.toString() ?? '',
            // popup.js 的 wordAudioRequestOf(entry)（BUG-5946）。
            WordAudioRequest.fromJson(data?['wordAudio']),
            data?['slot']?.toString() ?? kPopupMineSlot,
          );
          return null;
        },
      );
    },

    // 跨应用语音缓存 · 制卡前试听 + 调起止（拍板 design-cross-app-audio-trim-ui）：
    // 面板画在 popup.js 里，这两根桥只给数据（与电脑端覆盖窗同一份实现，见
    // cross_app_audio_preview.dart）。用户拖出的起止随 mineEntry 字段的覆盖项回来。
    PopupBridge.crossAppAudioAvailable => (args) async => _guardJsBridge<bool>(
      'DictPopupWebview.crossAppAudioAvailable',
      false,
      ErrorLogService.instance,
      () => crossAppAudioAvailableReply(widget.host.crossAppAudio),
    ),
    PopupBridge.crossAppAudioPreview =>
      (args) async => _guardJsBridge<Map<String, Object?>?>(
        'DictPopupWebview.crossAppAudioPreview',
        null,
        ErrorLogService.instance,
        () => crossAppAudioPreviewReply(widget.host.crossAppAudio),
      ),

    PopupBridge.textSelected => (args) async {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.textSelected',
        null,
        ErrorLogService.instance,
        () {
          if (args.isNotEmpty && args[0] is String) {
            final text = args[0] as String;
            if (text.isNotEmpty) {
              final Rect localRect = _takeWireRect(args, 1);
              widget.host.selection?.onTextSelected?.call(
                text,
                localRect,
                FushiRubySpan.listFromWire(args.length > 2 ? args[2] : null),
                // 反馈 TnKWBi4C-9：被点处所在的那一句（旧 selection.js 不带）。
                args.length > 3 && args[3] is String ? args[3] as String : '',
              );
            }
          }
          return null;
        },
      );
    },

    PopupBridge.openLink => (args) async {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.openLink',
        null,
        ErrorLogService.instance,
        () async {
          if (args.isNotEmpty) {
            await openDictionaryExternalLink(args[0].toString());
          }
          return null;
        },
      );
    },

    PopupBridge.onLinkClick => (args) async {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.onLinkClick',
        null,
        ErrorLogService.instance,
        () {
          if (args.isNotEmpty) {
            final text = args[0].toString();
            if (text.isNotEmpty) {
              final Rect localRect = _takeWireRect(args, 1);
              widget.host.selection?.onLinkClick?.call(text, localRect);
            }
          }
          return null;
        },
      );
    },

    PopupBridge.queryLocalAudio => (args) async {
      return _guardJsBridge<String?>(
        'DictPopupWebview.queryLocalAudio',
        null,
        ErrorLogService.instance,
        () async => _resolveWordAudio(
          // popup.js 的 wordAudioRequestOf(entry)（BUG-5946）。
          WordAudioRequest.fromJson(args.isEmpty ? null : args[0]),
        ),
      );
    },

    PopupBridge.resolveWordAudio => (args) async {
      return _guardJsBridge<String?>(
        'DictPopupWebview.resolveWordAudio',
        null,
        ErrorLogService.instance,
        () async => _resolveWordAudio(
          // popup.js 的 wordAudioRequestOf(entry)（BUG-5946）。
          WordAudioRequest.fromJson(args.isEmpty ? null : args[0]),
        ),
      );
    },

    // 「选择音频源」菜单（♪ 长按 / 右键 / Shift+F10）：每个启用源各自解析出的
    // 全部候选 `[{name, variant, url}]`，url 与 resolveWordAudio 同样可直接播放。
    PopupBridge.listWordAudioSources => (args) async {
      return _guardJsBridge<List<Map<String, String>>>(
        'DictPopupWebview.listWordAudioSources',
        const <Map<String, String>>[],
        ErrorLogService.instance,
        () async {
          final WordAudioRequest request = WordAudioRequest.fromJson(
            args.isEmpty ? null : args[0],
          );
          if (request.isEmpty) return const <Map<String, String>>[];
          return listWordAudioChoices(request);
        },
      );
    },

    // Word audio normally plays in popup.js itself with an HTML5 <audio>
    // element (unified with the browser extension and every desktop
    // surface — see resolveWordAudioWebViewUrl). Exception (BUG-3311): on
    // the Android main engine the host injects
    // `window.__fushiWordAudioViaHost` and popup.js hands the URL back here,
    // because WebView <audio> requests GAIN_TRANSIENT_MAY_DUCK audio focus
    // and some ROMs duck the app's own video with it. The native
    // MediaPlayer requests no focus. Returns whether playback started;
    // popup.js falls back to <audio> on false.
    PopupBridge.playWordAudioNative => (args) async {
      return _guardJsBridge<bool>(
        'DictPopupWebview.playWordAudioNative',
        false,
        ErrorLogService.instance,
        () async {
          if (!lookupWordAudioPlaysNatively) return false;
          final Object? url = args.isNotEmpty ? args[0] : null;
          if (url is! String || url.isEmpty) return false;
          return playWordAudioUrlNatively(url);
        },
      );
    },
    // 仅扩展或覆盖窗支持的桥，WebView 不对页面宣告。
    // 词典翻阅整条阅读：正文链接的原始 href（spec §6.2，路由在宿主）。
    PopupBridge.onEntryLink => (args) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.onEntryLink',
        null,
        ErrorLogService.instance,
        () {
          if (args.isEmpty) return null;
          final String href = '${args[0] ?? ''}';
          final String text = args.length > 1 ? '${args[1] ?? ''}' : '';
          final Rect localRect = _takeWireRect(args, 2);
          if (href.isNotEmpty) {
            widget.host.reading?.onEntryLink?.call(href, text, localRect);
          }
          return null;
        },
      );
    },

    // 词典翻阅整条阅读：横排时页面里认出的左右滑（窄屏词条页翻条）。
    PopupBridge.onArticleSwipe => (args) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.onArticleSwipe',
        null,
        ErrorLogService.instance,
        () {
          final DictionaryArticlePresentation? article = widget.article;
          // 竖排的页面自己不发左右滑；竖排词典里的横排附录照样能滑。
          if (args.isEmpty || article == null) {
            return null;
          }
          final num? dir = args[0] is num ? args[0] as num : null;
          if (dir == null || dir == 0) return null;
          widget.host.reading?.onArticleSwipe?.call(dir > 0 ? 1 : -1);
          return null;
        },
      );
    },

    // 查词结果里「在 X 中翻阅」/「本词典还有」的候选（spec §7.2）。
    PopupBridge.openInBrowse => (args) {
      return _guardJsBridge<Object?>(
        'DictPopupWebview.openInBrowse',
        null,
        ErrorLogService.instance,
        () {
          // 只认宿主推过去的可翻阅词典：页面脚本不能拿任意词典名驱动翻阅。
          final PopupBrowseBridge? browse = widget.host.browse;
          final ({String dictionary, String key})? request = browse?.links
              .acceptOpenRequest(args);
          if (browse != null && request != null) {
            browse.onOpenInBrowse(request.dictionary, request.key);
          }
          return null;
        },
      );
    },

    PopupBridge.findMinedMatches ||
    PopupBridge.undoUpdateEntry ||
    PopupBridge.openMinedNote ||
    PopupBridge.swapMainDefinition ||
    PopupBridge.retryQueuedMine ||
    PopupBridge.sourceStripLookup ||
    PopupBridge.cardTextInput ||
    PopupBridge.popupZoomFontStep ||
    PopupBridge.sentenceContextPreview ||
    PopupBridge.openSentenceContextModal => (args) => null,
  };

  /// 桌面弹窗内的「复制选中文字」兼容层（BUG-1451 Windows Ctrl+C、BUG-4204 macOS ⌘C，
  /// 与 BUG-402 同根）。
  ///
  /// 判据复用阅读器正文那条**同一个纯谓词** [desktopShouldHandleCopyGesture]（Windows
  /// 仅 Ctrl / macOS 仅 ⌘ + 键 C），两条复制路径不会漂开。未命中一律返回 [KeyEventResult.ignored]
  /// 继续冒泡——弹窗内的制卡（Ctrl+Enter）、切词条、宿主的关词典键全部不受影响。
  ///
  /// 取的是**浏览器原生选区**（[_selectedTextAcrossFrames] 穿透同源 iframe），刻意不碰
  /// `window.fushiSelection`——那是查词高亮的另一套坐标/状态（BUG-368/402 注释）。
  KeyEventResult _handleDesktopCopyKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (!desktopShouldHandleCopyGesture(
      key: event.logicalKey,
      modifiers: activeModifierKeys(),
      isWindows: isWindowsPlatform,
      isMacOS: isMacOSPlatform,
    )) {
      return KeyEventResult.ignored;
    }
    unawaited(_copyNativeSelectionToClipboard());
    return KeyEventResult.handled;
  }

  /// BUG-4204：宿主键盘路径的复制入口。Flutter 焦点不在弹窗子树里时（macOS 恒如此，
  /// 见 [build] 里复制拦截层的注释），复制键落在宿主上，宿主按可见层叠顺序逐层调本
  /// 方法：本层原生选区（穿透同源 iframe，与 [_handleDesktopCopyKey] 同一来源）非空就
  /// 写剪贴板、给成功提示并返回 true；空选区返回 false 且**不提示**——空不代表失败，
  /// 宿主还要接着问下一层，「没选中」的提示不该由某一层抢先给。
  Future<bool> copyNativeSelectionForHost() async {
    final String text = await _selectedTextAcrossFrames();
    if (!mounted || text.isEmpty) return false;
    await _copySelectionToClipboard(text);
    return true;
  }

  /// Ctrl+C 落地：读原生选区 → 写系统剪贴板。空选区不覆盖剪贴板已有内容，但给出提示
  /// （BUG-1451：静默失败正是这个 bug 长期被当成「偶发」的原因）。
  Future<void> _copyNativeSelectionToClipboard() async {
    final String text = await _selectedTextAcrossFrames();
    if (!mounted) return;
    if (text.isEmpty) {
      _showCopyToast(copied: false);
      return;
    }
    await _copySelectionToClipboard(text);
  }

  /// TODO-896 症状②：Windows 桌面右键弹统一右键菜单 [showFushiContextMenu]（替代偏移的
  /// WebView2 原生菜单）。锚点只交窗口坐标，由菜单路由在它自己所在的 [Overlay] 里换算
  /// （界面大小 FittedBox 缩放残差一并吸收，反馈 LfgX1EKRTa），菜单行是统一的 M3E
  /// 菜单行（反馈 1gDCLJDr8C）。菜单项：「查词」（平移自原 WebView2 自定义项）+「复制」（原是
  /// WebView2 原生项，禁原生后自补 [Clipboard.setData]）。BUG-802：选区读取从早年的
  /// `getSelectedText`（桌面 fork 未实现 + 只读顶层文档）改为穿透同源 iframe 的
  /// [_selectedTextAcrossFrames]，否则复制/搜索拿到空串永远无效。
  /// [globalPosition] 处是不是弹窗自管右键的元素（[kPopupOwnedContextMenuSelector]：
  /// 音频按钮 ♪ / 已打开的音频源菜单 / 已制卡 ✓）。WebView
  /// 视口 CSS px 与本 widget 的本地逻辑坐标一一对应（缩放已由 globalToLocal 吃掉），
  /// 直接 `elementFromPoint`。WebView 未就绪 / 脚本失败一律按「不是」处理，宿主菜单照旧。
  Future<bool> _secondaryClickHitsPopupOwnedMenu(Offset globalPosition) async {
    final InAppWebViewController? controller = _controller;
    final RenderObject? box = context.findRenderObject();
    if (controller == null || box is! RenderBox || !box.hasSize) return false;
    final Offset p = box.globalToLocal(globalPosition);
    try {
      final Object? hit = await controller.evaluateJavascript(
        source: popupOwnedContextMenuHitTestJs(p.dx, p.dy),
      );
      return hit == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _showWindowsContextMenu(
    BuildContext context,
    Offset globalPosition,
  ) async {
    // BUG-1451 根因：选区是**易失状态**，而 [showMenu] 是一个真实 route——打开到用户
    // 点中项之间，Flutter 焦点转移到菜单、弹窗可能被 dismiss / 热槽换页 / WebView2 因
    // 右键落在选区外而清掉 caret。旧实现在 `await showMenu` **之后**才去读选区，读到的
    // 是「菜单关闭那一刻」的状态而非「用户右键那一刻」的状态，任一环变动就拿空串，
    // 再被 `if (text.isEmpty) return` 静默吞掉 —— 用户看到的就是「菜单弹了、点复制没反应」。
    // 正确的数据流是在**事件源头**取快照：右键按下即发起读取，菜单只是选择动作的 UI。
    // 右键落在 ♪ / 已制卡 ✓ 上：popup.js 收到 DOM contextmenu 会自己弹「选择音频源」
    // 菜单 / 覆写·查看选择单，宿主的搜索 / 复制菜单让位（否则两张菜单叠在一起）。按下即判，不等 DOM 事件
    // ——fork 把指针转给 WebView2 是异步的，此刻 DOM 还没见到这次按下。
    // 选区快照仍在最前发起（BUG-1451），再判让位。
    final Future<String> selectionAtRightClick = _selectedTextAcrossFrames();
    if (await _secondaryClickHitsPopupOwnedMenu(globalPosition)) return;
    if (!mounted || !context.mounted) return;
    // 反馈 1gDCLJDr8C：菜单走全应用统一的右键菜单（M3E 图标 + 文字行，Apple 下是
    // 原生菜单行），锚点只给窗口坐标，由 [showFushiContextMenu] 在菜单路由自己的
    // Overlay 里换算（此前在这里用 `Overlay.of(context)` 自算 RelativeRect：算坐标的
    // Overlay 与菜单真正压进去的不一定是同一个，且菜单项是裸文字，与其它右键菜单
    // 长得不一样）。
    final t = Translations.of(context);
    final _PopupContextMenuAction? action =
        await showFushiContextMenu<_PopupContextMenuAction>(
          context: context,
          globalPosition: globalPosition,
          items: <PopupMenuEntry<_PopupContextMenuAction>>[
            FushiPopupMenuItem<_PopupContextMenuAction>(
              value: _PopupContextMenuAction.search,
              icon: FushiIcons.search,
              label: t.search,
            ),
            FushiPopupMenuItem<_PopupContextMenuAction>(
              value: _PopupContextMenuAction.copy,
              icon: FushiIcons.copy,
              label: t.copy,
            ),
          ],
        );
    if (action == null) return;
    // BUG-802：桌面 fork 未实现 getSelectedText 且选区在同源子 iframe 内，改用穿透 iframe
    // 的 [_selectedTextAcrossFrames]，否则复制/搜索永远拿到空串直接早退（表现为无效）。
    // BUG-1451：优先用右键那一刻的快照；快照为空才回退实时读一次（快照发起时 WebView
    // 尚未就绪等边缘情况），两条都空才是「用户真的没选中文本」。
    String text = await selectionAtRightClick;
    if (text.isEmpty) text = await _selectedTextAcrossFrames();
    // BUG-1451：空选区不再**静默**早退。原实现在这里直接 return，用户无从分辨「我没选中」
    // 和「复制链路断了」，一个真 bug 因此被当成偶发忍了很久。给出明确提示（不覆盖剪贴板
    // 已有内容这一行为不变）。
    if (text.isEmpty) {
      _showCopyToast(copied: false);
      return;
    }
    switch (action) {
      case _PopupContextMenuAction.search:
        widget.host.selection?.onTextSelected?.call(
          text,
          Rect.zero,
          const <FushiRubySpan>[],
          '',
        );
      case _PopupContextMenuAction.copy:
        // BUG-402 范式：桌面 WebView2 合成模式下原生复制键转发受限，自己把选区文本写
        // 系统剪贴板。
        await _copySelectionToClipboard(text);
    }
  }

  /// 把选区文本写系统剪贴板并给出成功反馈。
  ///
  /// BUG-1451：Windows 右键「复制」原本成功也**毫无反馈**（Android 的 ContextMenuItem
  /// 分支一直有 toast），成功与失败在用户眼里长得一模一样。三条复制入口（Windows 右键
  /// 菜单 / Windows Ctrl+C / Android 原生菜单）统一走同一反馈语义。
  Future<void> _copySelectionToClipboard(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    _showCopyToast(copied: true);
  }

  /// 弹出复制结果 toast。context 已失活（弹窗在 await 期间被关掉）时静默跳过而不是
  /// 抛异常——反馈是锦上添花，绝不能让它把复制这条主路径带崩。
  void _showCopyToast({required bool copied}) {
    // State.mounted 是这里唯一正确的存活判据：本方法恒在 await 之后调用，弹窗可能
    // 已被 dismiss。unmounted 时读 State.context 会抛异常，故必须先 return。
    if (!mounted) return;
    final t = Translations.of(context);
    FushiToast.show(
      msg: copied ? t.copied_to_clipboard : t.selection_copy_empty,
    );
  }

  static String? _cachedStylesJson;
  static Map<String, String>? _cachedStylesRef;

  // 引擎每次装载推一份新快照（新 Map），所以身份变 == 内容变。
  // TODO-895: public so the shared buildPopupSettingsJs uses the SAME cached encoding.
  static String dictionaryStylesJson() {
    final Map<String, String> styles = FushiDicts.dictionaryStyles;
    if (!identical(styles, _cachedStylesRef)) {
      _cachedStylesJson = jsonEncode(styles);
      _cachedStylesRef = styles;
    }
    return _cachedStylesJson!;
  }
}

/// BUG-1326：把 JS 桥送来的单个参数解析成 Map。
///
/// popup.js 的 `callHandler` 一律传**对象**，宿主收到 `Map`。但浏览器扩展的 vendor 副本
/// 是用户自己装在浏览器里的、与 app 不同步更新，老副本可能仍传 `JSON.stringify(...)` 的
/// 字符串；只认 `is Map` 会让字段静默退化成默认值（`openAdvancedMining` 的
/// `entryIndex` 退化成 0 → 确认制卡永远点第一个词条，用户只看到「没反应」）。
///
/// 认三种形态：`Map` 原样、JSON 对象字符串解出 Map、其余（含 null / JSON 数组 / 非法串）
/// 返回 null 让调用方走自己的默认值。纯函数、可单测。
Map<dynamic, dynamic>? decodeBridgeMap(Object? raw) {
  if (raw is Map) return raw;
  if (raw is String && raw.isNotEmpty) {
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is Map) return decoded;
    } catch (_) {
      // 不是 JSON：按「没有参数」处理，调用方用默认值。
    }
  }
  return null;
}

/// 把查词弹窗栈里的层键（[DictionaryPopupController] 只按窄接口
/// [DictionaryPopupRealmState] 持有）窄化回具体的 [DictionaryPopupWebViewState]，
/// 供宿主调 WebView 的其余能力（滚动位置、高亮、制卡、缩放……）。语义同
/// `GlobalKey<DictionaryPopupWebViewState>.currentState`：未挂载或挂的不是弹窗
/// WebView 时为 null。
extension DictionaryPopupRealmKeyWebView
    on GlobalKey<DictionaryPopupRealmState> {
  DictionaryPopupWebViewState? get webViewState {
    final State<StatefulWidget>? state = currentState;
    return state is DictionaryPopupWebViewState ? state : null;
  }
}

/// 网页视图建不起来时弹窗里的说明：占位文字，选区外观归 [FushiSelectableText]。
class _PopupWebViewUnavailable extends StatelessWidget {
  const _PopupWebViewUnavailable({required this.detail});

  /// 平台报的错误原文（含错误码），给反馈用。
  final String detail;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: SingleChildScrollView(
        child: FushiSelectableText.rich(
          TextSpan(
            text: Translations.of(context).popup_webview_unavailable,
            style: theme.textTheme.bodyMedium,
            children: <InlineSpan>[
              TextSpan(
                text: '\n\n$detail',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
