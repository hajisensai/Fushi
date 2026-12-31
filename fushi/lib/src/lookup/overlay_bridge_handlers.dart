// 桌面全局查词浮窗与嵌入式查词卡的 popup.js 宿主。即时通知由窗口控制器
// 接收；原生层需要等待 Dart 结果的请求统一在这里处理。
//
// Every handler ALWAYS resolves (even on error / no model) so an awaiting
// popup.js button never freezes; replies are pushed through the caller's
// channel-bound [OverlayBridgeResolver] (GlobalLookupChannel.resolveBridge for
// the transient overlay, the panel channel's resolveBridge for the panel).

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory;

import 'package:flutter/foundation.dart'
    show VoidCallback, immutable, visibleForTesting;

import 'package:fushi_engine/mining/sentence_audio_format.dart'
    show SentenceAudioFormat;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/mine_failure_notice.dart';
import 'package:fushi/src/anki/mined_card_undo.dart';
import 'package:fushi/src/anki/popup_mining_settings.dart';
import 'package:fushi/src/mining/popup_mine_task.dart';
import 'package:fushi/src/dictionary/dict_script_storage.dart';
import 'package:fushi/src/anki/mined_card_main_definition.dart';
import 'package:fushi/src/anki/mined_card_tap_policy.dart';
import 'package:fushi/src/floating_ball/screen_ocr_card_frame.dart';
import 'package:fushi/src/floating_ball/screen_ocr_card_image.dart';
import 'package:fushi/src/lookup/global_lookup_log.dart';
import 'package:fushi/src/lookup/lookup_popup_settings_port.dart';
import 'package:fushi/src/lookup/overlay_stat_source.dart';
import 'package:fushi/src/lookup/overlay_queued_mines.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/srs/kanji_stroke_library.dart' show popupKanjiStrokes;
import 'package:fushi/src/lookup/pre_mine_sentence_edit.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_capture.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_clip.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_preview.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/mining/mine_settlement.dart';
import 'package:fushi/src/mining/popup_mining_decks.dart';
import 'package:fushi/src/mining/popup_mining_scheme_summary.dart'
    show popupMiningSchemeDecksBridgeReply;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/dictionary_webview_media.dart';
import 'package:fushi/src/srs/srs_app_host.dart';
import 'package:fushi/src/lookup/lookup_audio_playback.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/mining/mining_destination.dart'
    show PairedHostDestination;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/srs/lookup_event_recorder.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show popupLemmasBridgeReply;

/// Pushes a deferred-bridge reply back to the owning overlay window's JS realm
/// (window.__fushiBridgeResolve via the channel's resolveBridge).
typedef OverlayBridgeResolver = Future<void> Function(int id, Object? value);

/// 可选的场景制卡委托。瞬态查词窗仍负责解析 popup.js payload 和统计；委托只替换
/// 最终的创建/覆盖写入，以便 Hook 查词附加精确台词、游戏画面和句子音频。
typedef OverlayMiningHandler =
    Future<Map<String, Object?>> Function({
      required Map<String, String> fields,
      AnkiNoteHandle? updateNote,
    });

/// 覆盖窗桥读写偏好的唯一口：桥只拿得到宿主传来的 [AppModel]（原生回调里没有 `ref`），
/// 各处不各自经它取偏好仓库（`app_model_domain_access_ratchet_test`）。
PreferencesRepository _prefsOf(AppModel model) => model.prefsRepo;

/// 每张浮窗卡片的能力。Windows、macOS、Linux 的原生路由负责区分即时回执
/// 和等 Dart 回包的请求，后者由 [maybeHandleOverlayDeferredBridge] 实现。
/// 与 JS 的按钮偏好（例如关闭制卡模块）分开：这里回答宿主有没有这条调用路径。
final class OverlayPopupBridgeHost implements PopupBridgeHost {
  const OverlayPopupBridgeHost({
    required this.advancedMiningHandoff,
    required this.sourceStrip,
    required this.crossAppAudio,
    this.cardTextInput = false,
  });

  final bool advancedMiningHandoff;
  final bool sourceStrip;
  final bool crossAppAudio;

  /// 原生窗口能临时把键盘交给这张卡（Windows / macOS），句子就在卡里改。
  final bool cardTextInput;

  @override
  bool supports(PopupBridge bridge) => switch (bridge) {
    // 同一个 iframe 会被不同来源的卡复用，不能缓存上张卡的能力。
    PopupBridge.openAdvancedMining => advancedMiningHandoff,
    PopupBridge.sourceStripLookup => sourceStrip,
    PopupBridge.crossAppAudioAvailable ||
    PopupBridge.crossAppAudioPreview => crossAppAudio,
    PopupBridge.cardTextInput => cardTextInput,
    // 消息在控制器或 iframe 宿主中消费，不等 Dart 回包。
    PopupBridge.popupRendered ||
    PopupBridge.popupEntriesFetchFailed ||
    PopupBridge.wordAudioPlayed ||
    PopupBridge.popupZoomFontStep ||
    PopupBridge.tapOutside ||
    PopupBridge.topPullReleased ||
    PopupBridge.sideSwipeReleased ||
    PopupBridge.mineFailureUnseen ||
    PopupBridge.onLinkClick ||
    PopupBridge.textSelected ||
    PopupBridge.reportJsError ||
    PopupBridge.openLink => true,
    // 必须与各平台的原生 deferred 路由和 Dart 分发一致，见 overlay_popup_bridge_host_test。
    PopupBridge.resolveWordAudio ||
    PopupBridge.queryLocalAudio ||
    PopupBridge.dictStorage ||
    PopupBridge.getDictAsset ||
    PopupBridge.popupLemmas ||
    PopupBridge.listWordAudioSources ||
    PopupBridge.favoriteEntry ||
    PopupBridge.favoriteCheck ||
    PopupBridge.mineEntry ||
    PopupBridge.duplicateCheck ||
    PopupBridge.miningSchemeDecks ||
    PopupBridge.miningDecks ||
    PopupBridge.popupSettings ||
    PopupBridge.srsTermStatus ||
    PopupBridge.kanjiStrokes ||
    PopupBridge.srsTermStatusBatch ||
    PopupBridge.srsOpenCard ||
    PopupBridge.findMinedMatches ||
    PopupBridge.openMinedNote ||
    PopupBridge.swapMainDefinition ||
    PopupBridge.openInAnki ||
    PopupBridge.overwriteTargetNoteId ||
    PopupBridge.queueOverwrite ||
    PopupBridge.retryQueuedMine ||
    PopupBridge.updateEntry => true,
    // 裸窗口的已制卡面板由 popup.js 自绘，不走主窗的 minedCardAction。
    PopupBridge.minedCardAction ||
    // 撤销覆写目前只有浏览器扩展接了。
    PopupBridge.undoUpdateEntry ||
    // 词典翻阅只在 app 内（翻阅页 / 查词结果页）。
    PopupBridge.onEntryLink ||
    PopupBridge.onArticleSwipe ||
    PopupBridge.openInBrowse ||
    PopupBridge.hostInputToken ||
    PopupBridge.popupZoomFont ||
    PopupBridge.scrolledToBottom ||
    PopupBridge.popupHostAction ||
    PopupBridge.popupHostScroll ||
    PopupBridge.popupSelectionChanged ||
    PopupBridge.popupContentResized ||
    PopupBridge.copySentence ||
    // 目录黄点读原句只在 app 内（宿主注入 __fushiLookupSentenceHost）。
    PopupBridge.lookupSentence ||
    PopupBridge.appendSentence ||
    PopupBridge.setSentenceContext ||
    PopupBridge.clearSentenceDraft ||
    PopupBridge.openSentenceContextModal ||
    PopupBridge.sentenceContextPreview ||
    PopupBridge.playWordAudioNative => false,
  };
}

/// Dispatches [handler] if it is one of the natively-DEFERRED bridges.
/// Returns true when handled (the caller's _onJsMessage returns immediately);
/// false = not a deferred bridge, the caller keeps its own dispatch.
///
/// [sentenceContext] is the surface's captured sentence (剪贴板全文 for the
/// clipboard panel, UIA-captured foreground line for the transient overlay). It
/// is the mine/overwrite `{sentence}` fallback: JS `buildMinePayload` never
/// sends a `sentence` field for these app-external surfaces (the source text
/// lives in another app), so without this the mined card's sentence field was
/// always empty. The controller already holds this string for the sentence
/// banner; here it doubles as the mine sentence (per the clipboard-panel spec
/// intent). [resolveMineSentence] still prefers a JS-sent `fields['sentence']`
/// when present, so this is a pure fallback and never overrides real data.
///
/// [mineSettlement]：制卡 / 覆写 / 重写怎样收尾，派发这条消息时就记下是哪张查词卡发起的
/// （[MineSettlement.begin]）。回包时那张卡已不在：失败原因改由宿主 toast（BUG-3652 续，
/// [MineFailureNotice.settle]），卡被收下也不执行「制卡后行为」（屏上的已是后来的查词，
/// BUG-6937）。null = 视为一直在屏上、收下后不动弹窗。
///
/// [sentenceAudio]（拍板 design-cross-app-audio-desktop）：应用外查词那一刻钉住的
/// 「最近一段其他 app 声音」（跨应用语音缓存开着才有）。默认制卡 / 覆写路径（没有
/// [miningHandler]）据此截出查词前最后一句语音当句子音频；带委托的表面自己决定。
///
/// [preMineSentenceEditor]（反馈 uEnwXmBIR0）：卡上点了「编辑例句后制卡」时宿主用来弹
/// 编辑框的出口（Linux 借主窗弹）。null = 宿主给不出编辑框，照常制卡。
///
/// [cardTextInput]（拍板 7kbmnugTRi-window）：Windows / macOS 覆盖窗把键盘临时交给这张卡
/// （true）/ 还回去（false），返回卡片此刻有没有拿到键盘。句子在卡里改完后以
/// [kEditedSentenceOverrideKey] 随制卡请求上来，不再经过 [preMineSentenceEditor]。
/// 覆盖窗上收下的一张卡交给发起它的那次查词（spec 2026-12-11「实现契约 B」，见 [LookupEventSessionSet.noteMined]）。
typedef OverlayLookupMined = void Function(LookupMinedCard card);

bool maybeHandleOverlayDeferredBridge({
  required AppModel? model,
  required PopupBridge? handler,
  required Map<String, Object?> message,
  required OverlayBridgeResolver resolveBridge,
  String sentenceContext = '',
  OverlayMiningHandler? miningHandler,
  MineSettlement? mineSettlement,
  Future<CrossAppAudioSnapshot?>? sentenceAudio,
  PreMineSentenceEditor? preMineSentenceEditor,
  Future<bool> Function(bool active)? cardTextInput,
  OverlayLookupMined? onLookupMined,
  LookupPopupSettingsSurface settingsSurface =
      LookupPopupSettingsSurface.overlay,
  LookupPopupSurfaceGeometry? Function()? settingsGeometry,
  VoidCallback? onSettingsChanged,
}) {
  if (handler == null) return false;
  switch (handler) {
    // playWordAudio 桥已删：popup.js 三端统一自己用 HTML5 <audio> 播放解析好的
    // URL（bridge-shim.js 同步删除，native deferred 名单同步删除）。旧分支若被调
    // 只会失败——resolveWordAudio 返回的 data: URL 进 playAudioRef 会被分类成
    // 本地文件路径。
    case PopupBridge.resolveWordAudio:
    case PopupBridge.queryLocalAudio:
      unawaited(_handleAudioBridge(model, handler, message, resolveBridge));
      return true;
    case PopupBridge.listWordAudioSources:
      unawaited(_handleAudioListBridge(model, message, resolveBridge));
      return true;
    // BUG-6132：词典脚本源码 / 词典媒体字节（沙箱 srcdoc 内联用）。与 app 内弹窗同一个
    // 出口 [dictAssetBridgeReply]；应用外查词结果只来自本机，不带远端资源源。
    case PopupBridge.getDictAsset:
      unawaited(
        _resolveBridgeValue(message, resolveBridge, () {
          final Object? args = message['args'];
          return dictAssetBridgeReply(
            args is List && args.isNotEmpty ? args.first : null,
          );
        }, fallback: null),
      );
      return true;
    // 「内容内搜索」变形匹配：与 app 内弹窗同一个出口 [popupLemmasBridgeReply]；应用外
    // 查词结果只来自本机，走本机词典引擎。
    case PopupBridge.popupLemmas:
      unawaited(
        _resolveBridgeValue(message, resolveBridge, () {
          final Object? args = message['args'];
          return popupLemmasBridgeReply(
            args is List && args.isNotEmpty ? args.first : null,
          );
        }, fallback: null),
      );
      return true;
    // 词典自带脚本的 localStorage（拍板台 c3n-b6Qmjg）：与 app 内弹窗同一个出口
    // [dictStorageBridgeReply]。
    case PopupBridge.dictStorage:
      unawaited(
        _resolveBridgeValue(message, resolveBridge, () {
          final Object? args = message['args'];
          return dictStorageBridgeReply(
            args is List && args.isNotEmpty ? args.first : null,
          );
        }, fallback: null),
      );
      return true;
    case PopupBridge.favoriteEntry:
    case PopupBridge.favoriteCheck:
      unawaited(
        _handleFavoriteBridge(
          model,
          handler,
          message,
          resolveBridge,
          sentenceContext,
        ),
      );
      return true;
    case PopupBridge.mineEntry:
      unawaited(
        _handleMineBridge(
          model,
          message,
          resolveBridge,
          sentenceContext,
          miningHandler,
          mineSettlement?.begin(),
          sentenceAudio,
          preMineSentenceEditor,
          onLookupMined,
        ),
      );
      return true;
    // BUG-3652 续：popup.js 收到失败回包时发起制卡的按钮已被换掉（同一窗口里换了词 /
    // 嵌套卡复用），原因无处可画，交回宿主 toast。不是 deferred 桥（native 已即时回
    // null），这里只消费。
    case PopupBridge.mineFailureUnseen:
      final Object? args = message['args'];
      MineFailureNotice.reportUnseen(
        args is List && args.isNotEmpty ? args.first : null,
      );
      return true;
    // 每颗额外制卡按钮此刻写进哪个牌组（提示的牌组一行，拍板台 pr5389b）。
    case PopupBridge.miningSchemeDecks:
      unawaited(
        _resolveBridgeValue(
          message,
          resolveBridge,
          () async => model == null
              ? null
              : await popupMiningSchemeDecksBridgeReply(
                  config: _prefsOf(model).popupHeaderButtons,
                  repository: model.miningAnkiRepository,
                  pairedHost: model.miningDestination is PairedHostDestination,
                ),
          fallback: null,
        ),
      );
      return true;
    // 长按 / 右键「＋」的菜单里可选的牌组（与 app 内弹窗同一份回包）。
    case PopupBridge.miningDecks:
      unawaited(
        _resolveBridgeValue(
          message,
          resolveBridge,
          () async => model == null
              ? null
              : await popupMiningDecksBridgeReply(
                  repository: model.miningAnkiRepository,
                  destination: model.miningDestination,
                  srsDestination: model.srsMiningDestination,
                ),
          fallback: null,
        ),
      );
      return true;
    // 弹窗里的「弹窗设置」面板与拖侧边把手：读写同一份设置，写完 [onSettingsChanged] 重渲，
    // 打开着的卡立刻跟着变（popup.js 开着面板时重渲不丢滚动位置）。
    case PopupBridge.popupSettings:
      unawaited(
        _resolveBridgeValue(message, resolveBridge, () async {
          final Object? args = message['args'];
          final Object? request = args is List && args.isNotEmpty
              ? args.first
              : null;
          final LookupPopupSettingsHandler? settings =
              lookupPopupSettingsHandler;
          if (settings == null || request is! Map) return null;
          final Map<String, Object?>? reply = await settings(
            request.cast<String, Object?>(),
            settingsSurface,
            geometry: settingsGeometry?.call(),
          );
          if (reply != null && request['op'] == 'write') {
            onSettingsChanged?.call();
          }
          return reply;
        }, fallback: null),
      );
      return true;
    case PopupBridge.duplicateCheck:
      unawaited(_handleDuplicateBridge(model, message, resolveBridge));
      return true;
    // Fushi 复习词状态 / 打开卡片（popup.js createSrsStatusBadge）。复习模块关着时
    // SrsAppHost.current 为 null：注入的 __fushiSrsEnabled=false 已让 JS 不发这两根桥，
    // 这里照样秒回 null / false，绝不让按钮挂起。
    case PopupBridge.srsTermStatus:
      unawaited(_handleSrsTermStatusBridge(message, resolveBridge));
      return true;
    case PopupBridge.kanjiStrokes:
      unawaited(
        _resolveBridgeValue(
          message,
          resolveBridge,
          () => popupKanjiStrokes(_firstMapArg(message)),
          fallback: null,
        ),
      );
      return true;
    case PopupBridge.srsTermStatusBatch:
      unawaited(_handleSrsTermStatusBatchBridge(message, resolveBridge));
      return true;
    case PopupBridge.srsOpenCard:
      unawaited(_handleSrsOpenCardBridge(message, resolveBridge));
      return true;
    // BUG-1064 —— app 外「卡已存在」操作面板的两根数据桥。面板本身画在 popup.js
    // 自己的 WebView 里（app 外没有 Flutter 层可以呈现对话框，见文件尾注），Dart
    // 只提供数据与「在 Anki 中打开」这一个副作用；覆写/新增复用既有
    // updateEntry / mineEntry 两根桥，不另开写路径。
    case PopupBridge.findMinedMatches:
      unawaited(_handleFindMinedMatchesBridge(model, message, resolveBridge));
      return true;
    case PopupBridge.openMinedNote:
      unawaited(_handleOpenMinedNoteBridge(model, message, resolveBridge));
      return true;
    // 拍板 b3m0LAqu-p：页内面板的「换主释义」与撤销，写卡与 app 内对话框同一处。
    case PopupBridge.swapMainDefinition:
      unawaited(
        _resolveBridgeValue(
          message,
          resolveBridge,
          () => swapMainDefinitionBridgeReply(
            model?.miningAnkiRepository,
            _firstMapArg(message),
          ),
          fallback: <String, Object?>{
            'ok': false,
            'message': t.anki_card_action_failed,
          },
        ),
      );
      return true;
    // BUG-2051 —— ↗「在 Anki 中打开这个词的卡」。app 内外走同一个仓库方法，
    // 判据与画 ✓ 的查重同源；app 外此前只能走 popup.js 的页内面板（先 findMinedMatches
    // 反查再 openMinedNote），那条反查按字段名查，跨笔记类型的卡永远查不到。
    case PopupBridge.openInAnki:
      unawaited(_handleOpenInAnkiBridge(model, message, resolveBridge));
      return true;
    case PopupBridge.overwriteTargetNoteId:
      unawaited(_handleOverwriteTargetBridge(model, message, resolveBridge));
      return true;
    // 跨应用语音缓存 · 制卡前试听 + 调起止（拍板 design-cross-app-audio-trim-ui）：
    // popup.js 的「调整句子音频」面板画在这张查词卡自己的 WebView 里（不抢游戏前台
    // 焦点），这两根桥只给数据——有没有录到声音、波形 + 默认区间 + 试听 WAV。用户拖出的
    // 起止随 mineEntry / updateEntry 字段里的覆盖项回来，没有新的写路径。
    case PopupBridge.crossAppAudioAvailable:
      unawaited(
        _resolveBridgeValue(
          message,
          resolveBridge,
          () => crossAppAudioAvailableReply(sentenceAudio),
          fallback: false,
        ),
      );
      return true;
    case PopupBridge.crossAppAudioPreview:
      unawaited(
        _resolveBridgeValue(
          message,
          resolveBridge,
          () => crossAppAudioPreviewReply(sentenceAudio),
          fallback: null,
        ),
      );
      return true;
    case PopupBridge.cardTextInput:
      final Object? args = message['args'];
      final bool active = args is List && args.isNotEmpty && args.first == true;
      unawaited(
        _resolveBridgeValue(message, resolveBridge, () async {
          final bool focused = await cardTextInput?.call(active) ?? false;
          if (!active) return null;
          return <String, Object?>{
            'sentence': resolveMineSentence(
              const <String, String>{},
              sentenceContext,
            ),
            'focused': focused,
          };
        }, fallback: null),
      );
      return true;
    // review-gal-overlay-mine-fail：「已加入」（后台写卡）的 ✓ 再点一次。native 以前
    // 不 defer 它、即时回 null，popup.js 读成「还在写入」——写卡早已失败也这么说，永远
    // 撤不掉。现在照后台写卡台账如实回答（还在写 / 已落地 / 已失败 + 原因），恒回非 null
    // （与 app 内 queueOverwrite 同契约，BUG-1918）。
    case PopupBridge.queueOverwrite:
      final int? queueOverwriteId = _bridgeIdOf(message);
      if (queueOverwriteId != null) {
        unawaited(
          resolveBridge(
            queueOverwriteId,
            queueOverwriteBridgeReply(_firstMapArg(message)).toJson(),
          ),
        );
      }
      return true;
    // review-gal-overlay-mine-fail：后台写卡失败、宿主说还能重写的那颗按钮再点 +。
    // 用台账里同一个一次性入口（与主窗 toast 的「重试」共用）拿原样画面与句音重写，
    // 回 {accepted}：false = 入口已失效（toast 上已点过 / 被挤出），popup.js 就地说明。
    case PopupBridge.retryQueuedMine:
      final int? retryBridgeId = _bridgeIdOf(message);
      final bool accepted = retryQueuedMineBridgeReply(message['args']);
      if (retryBridgeId != null) {
        unawaited(
          resolveBridge(retryBridgeId, <String, Object?>{'accepted': accepted}),
        );
      }
      if (accepted) _settleMineAccepted(mineSettlement?.begin());
      return true;
    case PopupBridge.updateEntry:
      unawaited(
        _handleUpdateBridge(
          model,
          message,
          resolveBridge,
          sentenceContext,
          miningHandler,
          mineSettlement?.begin(),
          sentenceAudio,
          preMineSentenceEditor,
        ),
      );
      return true;
    default:
      return false;
  }
}

/// BUG-1139 — app 外两个裸 WebView2 表面的 Ctrl+滚轮内容缩放落地点（瞬态查词覆盖窗
/// 与常驻剪贴板面板共用同一实现，与上面的 deferred 桥同一条红线：绝不复制）。
///
/// JS 侧（popup_settings_injection 的 `_globalLookupZoomWheelJs`）只回传 rAF 合帧后的
/// **净档数**，步长与夹紧仍在 Dart：逐档过 [DictionaryPopupWebViewState
/// .steppedPopupZoomFontSize]（内含 8..72 夹紧），与 in-app Ctrl+滚轮、弹窗顶栏
/// A−/A+ 完全同一条语义，四端不可能漂开。
///
/// 返回 true = 已处理（调用方 `_onJsMessage` 直接 return）。字号真的变了才回调
/// [onFontSizeChanged] 重渲：顶到 8 或 72 后继续滚不再触发无意义的整栈重渲。
/// 重渲是几何正确性的关键一环——新字号经 buildFrameSettingsJs 重新排版后，卡片高度
/// / bbox / window region 沿现有链路自然更新，不需要任何 zoom 感知的几何补偿。
bool maybeHandleOverlayZoomFontStep({
  required AppModel? model,
  required PopupBridge? handler,
  required Map<String, Object?> message,
  required void Function() onFontSizeChanged,
}) {
  if (handler != PopupBridge.popupZoomFontStep) {
    return false;
  }
  if (model == null) {
    return true;
  }
  final Object? args = message['args'];
  final Object? raw = (args is List && args.isNotEmpty) ? args.first : null;
  final int steps = raw is num ? raw.toInt() : (int.tryParse('$raw') ?? 0);
  if (steps == 0) {
    return true;
  }
  final PreferencesRepository prefs = _prefsOf(model);
  final double current = prefs.dictionaryFontSize;
  final double next = zoomFontSizeAfterSteps(current, steps);
  if (next == current) {
    return true;
  }
  prefs.setDictionaryFontSize(next);
  onFontSizeChanged();
  return true;
}

/// BUG-1139 — 把「净档数」折算成新的词典字号（纯函数，直接单测）。
///
/// 逐档过 [DictionaryPopupWebViewState.steppedPopupZoomFontSize]（每档 ±1，内含
/// 8..72 夹紧），而不是 `current + steps` 一步到位：步长与边界只有那一处真值，
/// 将来改档距/改边界不会在这里留下第二份镜像。已顶到边界后继续同向滚返回原值，
/// 调用方据此跳过整栈重渲。[steps] 为 0 或非有限的当前值时原样返回。
double zoomFontSizeAfterSteps(double current, int steps) {
  if (steps == 0) {
    return current;
  }
  double next = current;
  final int magnitude = steps.abs();
  for (int i = 0; i < magnitude; i++) {
    next = DictionaryPopupWebViewState.steppedPopupZoomFontSize(
      next,
      zoomIn: steps > 0,
    );
  }
  return next;
}

/// The `{sentence}` value for an app-external mine/overwrite: a JS-sent
/// `fields['sentence']` wins when non-empty (future-proof), otherwise the
/// surface's captured [sentenceContext] (剪贴板全文 / UIA 前台句). Pure so the
/// resolution is unit-testable without a live Anki backend or Windows overlay.
String resolveMineSentence(Map<String, String> fields, String sentenceContext) {
  final String fromJs = fields['sentence'] ?? '';
  return fromJs.isNotEmpty ? fromJs : sentenceContext;
}

/// deferred `queueOverwrite` 桥的回答：[payload] 是 popup.js `buildMinePayload` 组出的
/// 制卡字段（只用 expression / reading）。见 [OverlayQueuedMines.queueOverwriteReply]。
@visibleForTesting
QueuedOverwriteReply queueOverwriteBridgeReply(Map<Object?, Object?> payload) {
  final String expression = payload['expression']?.toString() ?? '';
  if (expression.trim().isEmpty) return const QueuedOverwriteReply();
  return OverlayQueuedMines.queueOverwriteReply(
    expression: expression,
    reading: payload['reading']?.toString() ?? '',
  );
}

/// deferred `retryQueuedMine` 桥：[args] 是 popup.js 传来的参数表（首个是 token）。
/// 返回是否真的接下了这次重写（见 [OverlayQueuedMines.retry]）。
@visibleForTesting
bool retryQueuedMineBridgeReply(Object? args) {
  final Object? first = args is List && args.isNotEmpty ? args.first : args;
  if (first is! num) return false;
  return OverlayQueuedMines.retry(first.toInt());
}

int? _bridgeIdOf(Map<String, Object?> message) => (message['__bridgeId'] is num)
    ? (message['__bridgeId'] as num).toInt()
    : null;

Map<Object?, Object?> _firstMapArg(Map<String, Object?> message) {
  final Object? args = message['args'];
  return (args is List && args.isNotEmpty && args.first is Map)
      ? (args.first as Map)
      : const <Object?, Object?>{};
}

/// Resolves a deferred audio bridge call and pushes the reply back to the
/// overlay (resolveBridge). Always resolves — even on error / no model — so
/// the awaiting ♪ button never freezes.
Future<void> _handleAudioBridge(
  AppModel? model,
  PopupBridge handler,
  Map<String, Object?> message,
  OverlayBridgeResolver resolveBridge,
) async {
  final int? id = _bridgeIdOf(message);
  Object? reply;
  try {
    final Map<Object?, Object?> data = _firstMapArg(message);
    if (model == null) {
      reply = null;
    } else {
      // resolveWordAudio / queryLocalAudio -> the configured-source URL.
      // popup.js 的 wordAudioRequestOf(entry)：整个词条上下文（BUG-5946）。
      final WordAudioRequest request = WordAudioRequest.fromJson(data);
      // Diagnostic: which audio sources are configured/enabled? A null reply
      // with 0 enabled sources = nothing to query (config), not a wiring bug.
      glog(
        'audio: resolve $request '
        'enabled=${model.enabledAudioSources} '
        'configs=${model.audioSourceConfigs.length}',
      );
      reply = request.isEmpty
          ? null
          : await resolveWordAudioWebViewUrl(model, request);
    }
  } on Exception catch (e, st) {
    glog('audio: EXCEPTION $e\n$st');
    reply = null;
  }
  if (id != null) {
    glog('audio: ${handler.wireName} -> reply=$reply (id=$id)');
    unawaited(resolveBridge(id, reply));
  }
}

/// 「选择音频源」菜单（♪ 长按 / 右键）：回每个启用源各自解析出的全部候选
/// `[{name, variant, url}]`（与 in-app 弹窗的 `listWordAudioSources` 同一实现
/// [listWordAudioWebViewChoices]）。失败 / 无模型一律回空列表，popup.js 据此显示
/// 「暂无发音」，绝不让桥悬空。
Future<void> _handleAudioListBridge(
  AppModel? model,
  Map<String, Object?> message,
  OverlayBridgeResolver resolveBridge,
) async {
  final int? id = _bridgeIdOf(message);
  Object? reply = const <Map<String, String>>[];
  try {
    final WordAudioRequest request = WordAudioRequest.fromJson(
      _firstMapArg(message),
    );
    if (model != null && !request.isEmpty) {
      reply = await listWordAudioWebViewChoices(model, request);
    }
  } on Exception catch (e, st) {
    glog('audio list: EXCEPTION $e $st');
  }
  if (id != null) unawaited(resolveBridge(id, reply));
}

/// TODO-1188 — resolves a DEFERRED favorite bridge call (favoriteEntry toggles
/// the FavoriteWords row and returns the NEW state; favoriteCheck just reads
/// the current state) and pushes the resulting bool back to the overlay iframe
/// so popup.js flips the ☆/★ star. Always resolves — even on error / no model.
/// The DB logic mirrors the in-app
/// [DictionaryPageMixin.onFavoriteEntry]/[onFavoriteCheck].
Future<void> _handleFavoriteBridge(
  AppModel? model,
  PopupBridge handler,
  Map<String, Object?> message,
  OverlayBridgeResolver resolveBridge,
  String sentenceContext,
) async {
  final int? id = _bridgeIdOf(message);
  bool reply = false;
  try {
    final Map<Object?, Object?> data = _firstMapArg(message);
    final String expression = data['expression']?.toString() ?? '';
    final String reading = data['reading']?.toString() ?? '';
    if (model != null && expression.isNotEmpty) {
      reply = await _toggleOrCheckFavorite(
        model,
        toggle: handler == PopupBridge.favoriteEntry,
        expression: expression,
        reading: reading,
        glossary: data['glossary']?.toString() ?? '',
        sentence: sentenceContext,
      );
    }
  } catch (e, st) {
    glog('favorite: EXCEPTION $e\n$st');
    reply = false;
  }
  if (id != null) {
    glog('favorite: ${handler.wireName} -> reply=$reply (id=$id)');
    unawaited(resolveBridge(id, reply));
  }
}

/// TODO-1188 — favorite toggle ([toggle] true) or read ([toggle] false)
/// against the FavoriteWords table. 判据与写入在 [overlayToggleOrCheckFavoriteWord]
/// （那里有跨源 ★ 一致性的三条纪律：跨源判、跨源删、单源写），本函数只把 AppModel
/// 拆成它要的 db + 当前来源 + 今日键——这样那三条纪律能用内存 DB 直接测行为，而
/// 不是只剩源码扫描守卫。新增收藏的来源由 [overlayStatSourceType] 判：有归属的
/// galgame 会话在跑 → [kStatSourceGame]，否则 [kStatSourceBook]（与书内弹窗收藏
/// 同一行，(expression, reading, sourceType) 唯一键共享）。
///
/// No toast: the main window is backgrounded behind the external app; the star
/// flip is the feedback.
Future<bool> _toggleOrCheckFavorite(
  AppModel model, {
  required bool toggle,
  required String expression,
  required String reading,
  required String glossary,
  required String sentence,
}) async {
  final FushiDatabase db = model.database;
  return overlayToggleOrCheckFavoriteWord(
    db: db,
    toggle: toggle,
    expression: expression,
    reading: reading,
    addSourceType: overlayStatSourceType(),
    dateKey: await db.resolveActiveStatDateKey(DateTime.now()),
    glossary: glossary,
    sentence: sentence,
  );
}

/// 宿主自己制卡（[model] 非空、表面没给 [miningHandler] 委托）时的句子音频格式；
/// 有委托或没有 model 时为 null，不读宿主偏好。
///
/// 制卡 / 覆写两根桥共用这一处判据：委托路径由表面自己出句子音频与制卡，宿主在派发前
/// 碰 [AppModel] 的成员就是走错了路（`pre_mine_sentence_edit_test.dart` 的
/// `_UntouchedModel` 钉着）。09707225aa 把这次读挪到 try 之前时漏了这条，委托路径也去读
/// 宿主偏好（BUG-5972）。
SentenceAudioFormat? _hostMiningAudioFormat(
  AppModel? model,
  OverlayMiningHandler? miningHandler,
) => miningHandler == null && model != null
    ? _prefsOf(model).miningAudioFormat
    : null;

/// 先登记发起查词的落地句柄，再执行关窗。委托宿主已有的 queued 回执
/// 也从这里进，绝不重复触发。返回的 JSON 仍然描述实际写入或已有队列。
Future<Map<String, Object?>> _submitOverlayMine({
  required Map<String, String> fields,
  required MineOriginOnScreen? visible,
  required VoidCallback? onAccepted,
  required Future<Map<String, Object?>> Function() write,
  OverlayLookupMined? report,
}) async {
  final Completer<MinePopupResult> landing = Completer<MinePopupResult>();
  final PopupMineTask task = PopupMineTask(
    isCurrent: visible ?? () => true,
    onAccepted: () {
      try {
        report?.call(
          MinePopupResult.queuedLanding(
            landing.future,
          ).lookupMinedCard(fields)!,
        );
        onAccepted?.call();
      } catch (error, stack) {
        ErrorLogService.instance.log(
          'overlay.mine.afterAccepted',
          error,
          stack,
        );
      }
    },
  );
  return task.run(() async {
    try {
      final Map<String, Object?> reply = await write();
      final MinePopupResult result = reply['queued'] == true
          ? const MinePopupResult.queued()
          : MinePopupResult(
              ankiConnect: reply['ankiConnect'] == true,
              note: AnkiNoteHandle.fromMap(reply),
            );
      if (result.accepted) PopupMineTask.accept();
      landing.complete(result);
      return reply;
    } finally {
      if (!landing.isCompleted) landing.complete(const MinePopupResult());
    }
  });
}

/// TODO-1188 follow-up — resolves a DEFERRED mineEntry bridge call and pushes
/// the {ankiConnect, noteId} result back so popup.js flips the ➕ button
/// (parseMineResult). Mirrors the in-app [DictionaryPageMixin.onMineEntry].
/// Always resolves — even on error / no model — so ➕ never freezes.
Future<void> _handleMineBridge(
  AppModel? model,
  Map<String, Object?> message,
  OverlayBridgeResolver resolveBridge,
  String sentenceContext,
  OverlayMiningHandler? miningHandler,
  PendingMine? pending,
  Future<CrossAppAudioSnapshot?>? sentenceAudio,
  PreMineSentenceEditor? preMineSentenceEditor,
  OverlayLookupMined? onLookupMined,
) async {
  final int? id = _bridgeIdOf(message);
  Map<String, Object?> reply = const <String, Object?>{
    'ankiConnect': false,
    'noteId': null,
  };
  // 句子音频格式在 try 之外读：下面的 catch 接所有失败，偏好没装载完的失败不能被它当成
  // 「制卡失败」吞掉走另一条路（preferences_via_prefs_core 的 ready-check）。
  // 只有宿主自己制卡（没有表面委托）的那条路用它；委托路径（gal 卡片 / 截屏识字 /
  // 网页视频）自带句子音频，不碰宿主偏好（BUG-5972）。
  final SentenceAudioFormat? audioFormat = _hostMiningAudioFormat(
    model,
    miningHandler,
  );
  try {
    final Map<Object?, Object?> raw = _firstMapArg(message);
    final Map<String, String> requested = <String, String>{
      for (final MapEntry<Object?, Object?> e in raw.entries)
        e.key.toString(): e.value?.toString() ?? '',
    };
    final String expression = requested['expression'] ?? '';
    final int payloadChars = requested.values.fold<int>(
      0,
      (int sum, String value) => sum + value.length,
    );
    glog(
      'mine: begin term=$expression payloadChars=$payloadChars '
      'keys=${requested.length}',
    );
    // 反馈 uEnwXmBIR0：卡上点的是「编辑例句后制卡」就先让用户改例句（默认路径与各表面
    // 委托共用这一处；委托自己的截图 / 句子音频照旧带上）。取消 = 不制这张卡。
    final Map<String, String>? fields = model == null || expression.isEmpty
        ? requested
        : await applyPreMineSentenceEdit(
            requested,
            initialSentence: resolveMineSentence(requested, sentenceContext),
            editor: preMineSentenceEditor,
          );
    if (fields == null) {
      reply = const MinePopupResult.cancelled().toJson();
    } else if (model != null && expression.isNotEmpty) {
      reply = await _submitOverlayMine(
        fields: fields,
        visible: pending?.originOnScreen,
        onAccepted: pending?.settleAccepted,
        report: onLookupMined,
        write: () async {
          glog('mine: handler-start term=$expression');
          if (miningHandler == null) {
            return _mineEntry(
              model,
              fields,
              sentenceContext,
              sentenceAudio: sentenceAudio,
              // model 非空且没有委托时 audioFormat 必非空（[_hostMiningAudioFormat]）。
              audioFormat: audioFormat!,
            );
          } else {
            await writeDictionaryMediaCache(fields['dictionaryMedia'] ?? '');
            final Map<String, Object?> handled = await miningHandler(
              fields: fields,
            );

            if (handled['ankiConnect'] == true) {
              await recordOverlayMinedStats(
                model,
                fields,
                AnkiNoteHandle.fromMap(handled),
                resolveMineSentence(fields, sentenceContext),
              );
            }
            return handled;
          }
        },
      );
      glog('mine: handler-done term=$expression');
    }
  } on NativeLibraryUnavailableError {
    rethrow;
  } catch (e, st) {
    glog('mine: EXCEPTION $e\n$st');
    // BUG-1908：异常此前只写进磁盘日志（glog），浮窗那边什么都不显示。
    // 诊断细节仍只进日志（不把 e.toString() 塞给用户），但**必须**告诉用户失败了。
    reply = <String, Object?>{
      'ankiConnect': false,
      'noteId': null,
      'message': t.card_export_failed,
    };
  } finally {
    // 失败原因恰好说一次：卡还在就交给它就地说，卡已关 / 换了词就宿主 toast。
    // 收尾自身抛异常也必须继续 resolve，否则按钮会永久停在忙碌态。
    try {
      reply = MineFailureNotice.settle(
        reply,
        originOnScreen: pending?.originOnScreen() ?? true,
      );
    } catch (error, stack) {
      ErrorLogService.instance.log('overlay.mine.settle', error, stack);
      reply = <String, Object?>{
        'ankiConnect': false,
        'noteId': null,
        'message': t.card_export_failed,
      };
    }
    if (id != null) {
      glog('mine: mineEntry -> reply=$reply (id=$id)');
      try {
        final Future<void> resolved = resolveBridge(id, reply);
        unawaited(
          resolved.catchError((Object error, StackTrace stack) {
            ErrorLogService.instance.log('overlay.mine.resolve', error, stack);
          }),
        );
      } catch (error, stack) {
        ErrorLogService.instance.log('overlay.mine.resolve', error, stack);
      }
    }
  }
}

/// 卡被收下后交宿主按「制卡后行为」处理弹窗。应用外的每个制卡出口（新制 / 覆写 / 后台
/// 写卡失败后重写）都经这里，回包之后调——按钮先翻成已制，再关窗。
void _settleMineAccepted(PendingMine? pending) {
  try {
    pending?.settleAccepted();
  } catch (error, stack) {
    ErrorLogService.instance.log('overlay.mine.afterAccepted', error, stack);
  }
}

/// app 外浮窗写卡的唯一出口：[note] 为 null 新建，否则覆写那张。制卡上下文只在这里构造
/// 一次，新建与覆写带的出处 / 标题 / 音频信息因此总是同一份——覆写漏带游戏出处时，游戏
/// 句子会被当成没有原声的文字去配朗读音（`sentenceTtsAppliesTo`）。覆写时旧卡的出处身份
/// 由后端保留（`contextForExistingSourceNote`）。[gameOrigin] 只有测试才传。
@visibleForTesting
Future<MineOutcome> writeOverlayNote(
  BaseAnkiRepository repo,
  Map<String, String> fields, {
  required String sentence,
  AnkiNoteHandle? note,
  String? coverPath,
  Future<CrossAppAudioSnapshot?>? sentenceAudio,
  required SentenceAudioFormat audioFormat,
  ({String gameId, String? title})? Function() gameOrigin =
      overlayMinedSentenceGameOrigin,
}) async {
  // galgame 会话在跑：卡片带游戏出处（复习时「回到出处」打开该游戏），书域不带。
  final ({String gameId, String? title})? game = gameOrigin();
  return withPopupMiningSettings(
    repo,
    () => withOwnedLookupAudio(sentenceAudio, (
      CrossAppAudioFileSnapshot? owned,
    ) async {
      PopupMineTask.accept();
      await writeDictionaryMediaCache(fields['dictionaryMedia'] ?? '');
      final ({String path, Directory dir})? audio =
          await prepareOverlaySentenceAudio(
            owned == null ? null : Future<CrossAppAudioSnapshot?>.value(owned),
            repo: repo,
            fields: fields,
            audioFormat: audioFormat,
            into: note == null ? null : ExistingNoteTarget.note(note),
          );
      try {
        final String rawPayloadJson = jsonEncode(fields);
        final AnkiMiningContext context = AnkiMiningContext(
          sentence: sentence,
          coverPath: coverPath,
          sentenceAudioPath: audio?.path,
          originalSentenceAudioMissed:
              audio == null && await _capturingSentenceAudio(sentenceAudio),
          source: AnkiMiningSource.book,
          documentTitle: game?.title,
          sourceLink: game == null
              ? null
              : CardSourceLink.tryGame(gameId: game.gameId),
        );
        return note == null
            ? await repo.mineEntry(
                rawPayloadJson: rawPayloadJson,
                context: context,
              )
            : await repo.updateMinedNote(
                note: note,
                rawPayloadJson: rawPayloadJson,
                context: context,
              );
      } finally {
        if (audio != null) await deleteCrossAppAudioDir(audio.dir);
      }
    }),
    overwrite: note != null,
    fields: fields,
    suppressAcceptance: PopupMineTask.suppressAcceptance,
  );
}

/// TODO-1188 follow-up — mines [fields] to Anki through the same
/// [BaseAnkiRepository.mineEntry] path the in-app dictionary popup uses,
/// records mined-count + mined-sentence stats on success (source
/// [overlayStatSourceType]), and returns the popup.js-shaped {ankiConnect, noteId}
/// reply. Gaiji bytes are flushed to the Anki media cache first
/// ([writeDictionaryMediaCache]) so dictionary media embeds rather than
/// degrading to alt text. App-external lookup has NO screenshot /
/// sentence-audio media context (the source text lives in another app), but the
/// SENTENCE itself is the surface's captured text ([sentenceContext] — 剪贴板全文
/// for the clipboard panel, UIA 前台句 for the transient overlay), resolved via
/// [resolveMineSentence]. `{sentence}` bolds the matched word from
/// `payload.matched`, same as in-app onMineEntry.
Future<Map<String, Object?>> _mineEntry(
  AppModel model,
  Map<String, String> fields,
  String sentenceContext, {
  String? coverPath,
  bool recordStats = true,
  Future<CrossAppAudioSnapshot?>? sentenceAudio,
  required SentenceAudioFormat audioFormat,
  bool toastOutcome = false,
}) async {
  final String sentence = resolveMineSentence(fields, sentenceContext);
  final repo = model.miningAnkiRepository;
  final game = overlayMinedSentenceGameOrigin();
  final visible = PopupMineTask.captureOrigin();
  final MineOutcome outcome = await writeOverlayNote(
    repo,
    fields,
    sentence: sentence,
    gameOrigin: () => game,
    coverPath: coverPath,
    sentenceAudio: sentenceAudio,
    audioFormat: audioFormat,
  );
  // 与 in-app 入口（texthooker 页）同判据：describeMineOutcome 决定成败与记不记，
  // 回包由 MinePopupResult 构造——成功回 ankiConnect + noteId，进了待发队列回
  // queued（popup.js 画 ✓ 不回查），重复回 duplicate（BUG-1908）。
  final described = describeMineOutcome(outcome);
  if (recordStats && described.record) {
    await recordOverlayMinedStats(
      model,
      fields,
      outcome.note,
      sentence,
      gameOrigin: () => game,
    );
  }
  if (toastOutcome || (described.success && !visible())) {
    // 发起制卡的浮窗已经收起（截屏识字框选页在主窗里，见
    // [screenOcrOverlayMiningHandler]）：结果只能在主窗里说，说一次。
    FushiToast.showMine(
      msg: described.message,
      action: mineResultToastAction(
        repo,
        outcome,
        expression: fields['expression'],
      ),
      status: described.status,
      detail: described.detail,
      term: fields['expression'],
      reading: fields['reading'],
    );
    return <String, Object?>{
      ...overlayMineReply(outcome, described),
      MineFailureNotice.hostReportedKey: true,
    };
  }
  return overlayMineReply(outcome, described);
}

/// app 外浮窗（全局查词 / 剪贴板面板 / 截屏识字）制卡的回包：popup.js 形状的
/// `{ankiConnect, noteId, ...}`，外加一句要在浮窗按钮旁就地说的话（`message`）。
///
/// - 失败：`described.message` 是 [describeMineOutcome] 算出的原因。BUG-1908：app 外的裸浮窗连
///   Flutter toast 都没有（FushiToast 在拿不到 Overlay 时直接 return），此前失败就是纯静默。
/// - 成功但结果带了提示（[mineOutcomeNoticeText]，如「保存到」被主机退回默认）：只回这句提示，
///   浮窗的 ➕→✓ 已经表达了成功。这条路径宿主不弹结果 toast，提示不回浮窗就无处可见（BUG-4287）。
Map<String, Object?> overlayMineReply(
  MineOutcome outcome,
  ({
    String message,
    String? detail,
    bool success,
    bool record,
    MineToastStatus status,
  })
  described,
) {
  final MinePopupResult reply = described.success
      ? MinePopupResult.mined(outcome)
      : MinePopupResult.failed(outcome, message: described.message);
  final String? hint = described.success
      ? mineOutcomeNoticeText(outcome)
      : described.message;
  return <String, Object?>{
    ...reply.toJson(),
    if (hint != null && hint.isNotEmpty) 'message': hint,
  };
}

/// 截屏识字「制卡时框选截图」框好的结果（[screenOcrOverlayMiningHandler] 的
/// `pickFrame` 返回值）。
@immutable
class ScreenOcrFramePick {
  const ScreenOcrFramePick(this.overrides, {required this.reportOutcomeOnHost});

  /// 用户框出的卡图范围 / 打码 / 不带图。
  final MiningRequestOverrides overrides;

  /// 发起制卡的查词卡没能放回屏上：制卡结果只能由宿主在主窗说（主窗这时留在
  /// 前台）。卡放回来了就为 false，结果照常回给卡片就地说。
  final bool reportOutcomeOnHost;
}

/// 桌面截屏识字（冻结层点字）的制卡委托（反馈 Gz7z6Y6Mbr）：与默认的 [_mineEntry] /
/// [_updateEntry] 同一条写入路径，只多带一张卡图——识别用的整屏截图里所点文字所在的
/// 文本块（[ScreenOcrCardImage]），按制卡图片质量档裁好走 `coverPath`。偏好「截屏识字
/// 制卡带图」关着时不带图。统计由桥接层在委托返回成功后统一记（委托路径的约定），
/// 这里不再记一遍。
///
/// 拍板 EuOLprw_dV（选 b）：开了「制卡时框选截图」时，新制卡先经 [pickFrame] 让用户
/// 框截图范围（宿主负责收起冻结层与查词卡、把主窗拉到前台再推框选页，框完把主窗
/// 放回原处、前台还给原程序、查词卡放回原位，反馈 6RETmKY1TH）；返回 null = 用户
/// 放弃，这张卡不制。结果照常回给放回来的查词卡就地说；卡放不回来时
/// （[ScreenOcrFramePick.reportOutcomeOnHost]）才由宿主在主窗 toast。覆盖已制卡片
/// （[updateNote]）不弹框选，照旧自动裁。
OverlayMiningHandler screenOcrOverlayMiningHandler({
  required AppModel model,
  required ScreenOcrCardImage cardImage,
  required String sentenceContext,
  Future<CrossAppAudioSnapshot?>? sentenceAudio,
  Future<ScreenOcrFramePick?> Function(ScreenOcrCardImage source)? pickFrame,
}) {
  return ({
    required Map<String, String> fields,
    AnkiNoteHandle? updateNote,
  }) async {
    final PreferencesRepository prefs = _prefsOf(model);
    final bool cardImageEnabled = prefs.screenOcrCardImage;
    ScreenOcrFramePick? frame;
    if (updateNote == null &&
        pickFrame != null &&
        screenOcrCardFrameNeeded(
          cardImageEnabled: cardImageEnabled,
          frameOnMine: prefs.screenOcrCardFrameOnMine,
          overrides: MiningRequestOverrides.readFrom(fields),
        )) {
      frame = await pickFrame(cardImage);
      if (frame == null) return const MinePopupResult.cancelled().toJson();
    }
    final ScreenOcrCardImagePlan plan = resolveScreenOcrCardImagePlan(
      frame?.overrides,
    );
    final ({String path, Directory dir})? cover =
        !cardImageEnabled || plan.kind == ScreenOcrCardImageKind.omit
        ? null
        : await writeScreenOcrCardImage(
            cardImage,
            imageTier: prefs.miningImageQuality,
            crop: plan.crop,
            mosaic: plan.mosaic,
          );
    final SentenceAudioFormat audioFormat = prefs.miningAudioFormat;
    try {
      return updateNote == null
          ? await _mineEntry(
              model,
              fields,
              sentenceContext,
              coverPath: cover?.path,
              recordStats: false,
              sentenceAudio: sentenceAudio,
              audioFormat: audioFormat,
              toastOutcome: frame?.reportOutcomeOnHost ?? false,
            )
          : await _updateEntry(
              model,
              updateNote,
              fields,
              sentenceContext,
              coverPath: cover?.path,
              sentenceAudio: sentenceAudio,
              audioFormat: audioFormat,
            );
    } finally {
      if (cover != null) unawaited(deleteScreenOcrCardDir(cover.dir));
    }
  };
}

/// TODO-1188 follow-up — records one mined-count + one mined-sentence history
/// row on a successful app-external mine (来源按 [overlayStatSourceType] 分流：
/// galgame 会话在跑 → 游戏域，否则书域；no book locator). 两个写入点的值域**不同**：
/// `recordMiningEvent` 吃统计来源值域（`kStatSource*`），`addMinedSentence.source`
/// 吃收藏句 / 制卡句值域（`kFavoriteSentenceSource*`，那一列还有 audiobook /
/// lyrics），故各取各的判据包装器。Best-effort: any failure is logged and swallowed.
Future<void> recordOverlayMinedStats(
  AppModel model,
  Map<String, String> fields,
  AnkiNoteHandle? note,
  String sentence, {
  ({String gameId, String? title})? Function() gameOrigin =
      overlayMinedSentenceGameOrigin,
}) async {
  try {
    final game = gameOrigin();
    final FushiDatabase db = model.database;
    final DateTime now = DateTime.now();
    final String dateKey = await db.resolveActiveStatDateKey(now);
    // P4 写侧收敛：全局汇总 + per-book 计数走 DB 复合入口（同事务；app 外查词
    // 无书 → bookKey/title 空，只进汇总桶）。制卡历史行与之共用同一时刻的 dateKey。
    await db.recordMiningEvent(
      sourceType: statSourceTypeForGameKey(game?.gameId),
      at: now,
    );
    // 游戏域时记下「哪个游戏」（回到出处 = 打开该游戏的详情 / 文本钩子历史）。
    await db.addMinedSentence(
      source: minedSentenceSourceForGameKey(game?.gameId),
      dateKey: dateKey,
      bookKey: game?.gameId,
      documentTitle: game?.title,
      expression: fields['expression'] ?? '',
      reading: fields['reading'] ?? '',
      glossary: fields['glossary'] ?? '',
      // 与制卡卡片同一句（剪贴板全文 / UIA 前台句），制卡历史行不再空句。
      sentence: sentence,
      note: note?.stored,
    );
  } catch (e, st) {
    glog('mine: record stats FAILED (non-fatal): $e\n$st');
  }
}

/// TODO-1188 follow-up — resolves a DEFERRED duplicateCheck bridge call via
/// [BaseAnkiRepository.isDuplicate] (the same repo path in-app checkDuplicate
/// uses) so popup.js paints ✓ (already mined) / ➕ (mineable). Always resolves.
/// popup.js 随查重 / 反查同词卡一起发来的制卡方案覆盖项（`overrides`，与
/// [MiningRequestOverrides.toJson] 同形）；一键「+」不带 → null。
MiningRequestOverrides? _overridesArg(Map<Object?, Object?> data) {
  final Object? raw = data['overrides'];
  return raw is Map ? MiningRequestOverrides.fromJson(raw) : null;
}

Future<void> _handleDuplicateBridge(
  AppModel? model,
  Map<String, Object?> message,
  OverlayBridgeResolver resolveBridge,
) async {
  final int? id = _bridgeIdOf(message);
  bool reply = false;
  try {
    final Map<Object?, Object?> data = _firstMapArg(message);
    final String expression = data['expression']?.toString() ?? '';
    final String reading = data['reading']?.toString() ?? '';
    if (model != null && expression.isNotEmpty) {
      final BaseAnkiRepository repo = model.miningAnkiRepository;
      // 制卡方案按钮（拍板台 b1JDe8McbS）带着它的覆盖项来问「这种卡」制过没有。
      reply = await repo.isDuplicateFor(
        expression,
        reading,
        _overridesArg(data),
      );
    }
  } catch (e, st) {
    glog('duplicate: EXCEPTION $e\n$st');
    reply = false;
  }
  if (id != null) {
    glog('duplicate: duplicateCheck -> reply=$reply (id=$id)');
    unawaited(resolveBridge(id, reply));
  }
}

/// Fushi 复习词状态批量版（deferred）：一轮可见批次一次往返，回 `{statuses: [...]}`；
/// 模块关着 / 参数不对回 null（popup.js 退回逐条 srsTermStatus）。
Future<void> _handleSrsTermStatusBatchBridge(
  Map<String, Object?> message,
  OverlayBridgeResolver resolveBridge,
) async {
  final int? id = _bridgeIdOf(message);
  Map<String, Object?>? reply;
  try {
    reply = await srsHandleTermStatusBatchBridge(<Object?>[
      _firstMapArg(message),
    ], SrsAppHost.current);
  } catch (e, st) {
    ErrorLogService.instance.log('overlay.srsTermStatusBatch', e, st);
    reply = null;
  }
  if (id != null) unawaited(resolveBridge(id, reply));
}

/// Fushi 复习词状态（deferred）：回 null 或 popup.js 的状态对象。
Future<void> _handleSrsTermStatusBridge(
  Map<String, Object?> message,
  OverlayBridgeResolver resolveBridge,
) async {
  final int? id = _bridgeIdOf(message);
  Map<String, Object?>? reply;
  try {
    final SrsAppHost? host = SrsAppHost.current;
    final Map<Object?, Object?> data = _firstMapArg(message);
    final String expression = data['expression']?.toString() ?? '';
    final String reading = data['reading']?.toString() ?? '';
    if (host != null && expression.isNotEmpty) {
      reply = await host.termStatus(expression, reading);
    }
  } catch (e, st) {
    ErrorLogService.instance.log('overlay.srsTermStatus', e, st);
    reply = null;
  }
  if (id != null) unawaited(resolveBridge(id, reply));
}

/// 点复习标记（deferred）：在主窗口打开那张卡的笔记编辑页，回是否打开。
Future<void> _handleSrsOpenCardBridge(
  Map<String, Object?> message,
  OverlayBridgeResolver resolveBridge,
) async {
  final int? id = _bridgeIdOf(message);
  bool reply = false;
  try {
    final SrsAppHost? host = SrsAppHost.current;
    final Map<Object?, Object?> data = _firstMapArg(message);
    final String cardId = data['cardId']?.toString() ?? '';
    final String noteId = data['noteId']?.toString() ?? '';
    if (host != null && cardId.isNotEmpty) {
      reply = await host.openCard(cardId: cardId, noteId: noteId);
    }
  } catch (e, st) {
    ErrorLogService.instance.log('overlay.srsOpenCard', e, st);
    reply = false;
  }
  if (id != null) unawaited(resolveBridge(id, reply));
}

/// BUG-1064 — resolves a DEFERRED `findMinedMatches` call: the app-external
/// surfaces' equivalent of the in-app [runAnkiMinedCardAction] pre-step. Returns
/// EVERY Anki note matching [expression]/[reading]
/// ([BaseAnkiRepository.findMatchingNotes] — the same call the in-app action
/// dialog makes) as a popup.js-shaped list `[{noteId, noteCollection, preview}, ...]`
/// (each row a whole note handle, decision pr5240a), so the
/// in-page action panel can list the existing cards. An empty list means「探测时
/// 显示已制卡但现在查不到」(deleted elsewhere) — popup.js then falls through to a
/// plain re-mine, mirroring the in-app `matches.isEmpty -> mineNew()` branch.
/// Always resolves so the ✓ button never freezes.
///
/// 反馈 E0sdqm4h-F / PR #2980 审查：单击 ✓（请求不带 `openChooser: true`）且
/// [ankiMinedTapMinesNewDirectly]（「允许重复」开着）时**不反查**，回
/// `{mineNew: true}`——popup.js 据此不弹页内面板、直接再制一张，与 app 内
/// `runAnkiMinedCardAction` 同一判据。右键 / 长按（`openChooser: true`）照旧列命中卡。
Future<void> _handleFindMinedMatchesBridge(
  AppModel? model,
  Map<String, Object?> message,
  OverlayBridgeResolver resolveBridge,
) async {
  final int? id = _bridgeIdOf(message);
  Object reply = const <Map<String, Object?>>[];
  try {
    final Map<Object?, Object?> data = _firstMapArg(message);
    final String expression = data['expression']?.toString() ?? '';
    final String reading = data['reading']?.toString() ?? '';
    final bool openChooser = data['openChooser'] == true;
    if (model != null && expression.isNotEmpty) {
      final BaseAnkiRepository repo = model.miningAnkiRepository;
      if (!openChooser && await ankiMinedTapMinesNewDirectly(repo)) {
        glog('mined-matches: allowDupes on -> mineNew (id=$id)');
        if (id != null) {
          unawaited(
            resolveBridge(id, const <String, Object?>{'mineNew': true}),
          );
        }
        return;
      }
      final List<MinedNoteRef> matches = await repo.findMatchingNotesFor(
        expression,
        reading,
        _overridesArg(data),
      );
      reply = <Map<String, Object?>>[
        for (final MinedNoteRef note in matches)
          <String, Object?>{
            ...note.toJson(),
            // 面板据此出不出「换主释义」/「撤销」。
            if (repo.canSwapMainDefinition) 'canSwapMainDefinition': true,
            if (MinedCardMainDefinition.instance.canUndo(note.note))
              'canUndoMainDefinition': true,
          },
      ];
    }
  } catch (e, st) {
    glog('mined-matches: EXCEPTION $e\n$st');
    reply = const <Map<String, Object?>>[];
  }
  if (id != null) {
    glog(
      'mined-matches: findMinedMatches -> '
      '${reply is List ? reply.length : 0} hit(s) (id=$id)',
    );
    unawaited(resolveBridge(id, reply));
  }
}

/// BUG-1064 — resolves a DEFERRED `openMinedNote` call by opening the note handle
/// popup.js sends back (`noteId` + `noteCollection`)
/// in Anki ([BaseAnkiRepository.openNoteInAnki]: AnkiConnect guiBrowse /
/// AnkiDroid ACTION_VIEW), the same jump the in-app action dialog's 「查看·打开」
/// performs. Replies with the bool so the panel can show a failure hint instead
/// of pretending it worked. Always resolves.
Future<void> _handleOpenMinedNoteBridge(
  AppModel? model,
  Map<String, Object?> message,
  OverlayBridgeResolver resolveBridge,
) async {
  final int? id = _bridgeIdOf(message);
  bool reply = false;
  try {
    final Map<Object?, Object?> data = _firstMapArg(message);
    final AnkiNoteHandle? note = AnkiNoteHandle.fromMap(data);
    if (model != null && note != null) {
      final BaseAnkiRepository repo = model.miningAnkiRepository;
      reply = await repo.openNoteInAnki(note);
    }
  } catch (e, st) {
    glog('mined-open: EXCEPTION $e\n$st');
    reply = false;
  }
  if (id != null) {
    glog('mined-open: openMinedNote -> reply=$reply (id=$id)');
    unawaited(resolveBridge(id, reply));
  }
}

/// 桥 `swapMainDefinition` 的答复（拍板 b3m0LAqu-p）。[data] =
/// `{noteId, noteCollection, dictionary, fields}` 换主释义，
/// `{noteId, noteCollection, undo: true}` 撤销；回 `{ok, message, canUndo}`，
/// 面板把 message 就地说出来。
@visibleForTesting
Future<Map<String, Object?>> swapMainDefinitionBridgeReply(
  BaseAnkiRepository? repo,
  Map<Object?, Object?> data,
) async {
  final AnkiNoteHandle? note = AnkiNoteHandle.fromMap(data);
  if (repo == null || note == null) {
    return <String, Object?>{
      'ok': false,
      'message': t.anki_card_action_failed,
      'canUndo': false,
    };
  }
  final MinedCardMainDefinition executor = MinedCardMainDefinition.instance;
  final MainDefinitionReply reply;
  if (data['undo'] == true) {
    reply = await executor.undo(repo: repo, note: note);
  } else {
    final Object? raw = data['fields'];
    final Map<String, String> fields = <String, String>{
      if (raw is Map)
        for (final MapEntry<Object?, Object?> e in raw.entries)
          e.key.toString(): e.value?.toString() ?? '',
    };
    await writeDictionaryMediaCache(fields['dictionaryMedia'] ?? '');
    reply = await executor.swap(
      repo: repo,
      note: note,
      fields: fields,
      dictionary: data['dictionary']?.toString() ?? '',
    );
  }
  return <String, Object?>{
    'ok': reply.ok,
    'message': reply.message,
    'canUndo': executor.canUndo(note),
  };
}

/// BUG-2051 — resolves a DEFERRED `openInAnki` call by filtering Anki's browser
/// to the cards Anki itself considers duplicates of [expression]
/// ([BaseAnkiRepository.openWordInAnki] — the same criterion that paints the ✓,
/// and the same repo call the in-app lane makes). Replies with the outcome NAME
/// ('opened' / 'noMatch' / 'failed') so the popup button can say which of the
/// two failures happened; app 外没有 Flutter toast，提示只能画在按钮旁边。
/// Always resolves — never null, that value means「这个宿主没接这根桥」.
Future<void> _handleOpenInAnkiBridge(
  AppModel? model,
  Map<String, Object?> message,
  OverlayBridgeResolver resolveBridge,
) async {
  final int? id = _bridgeIdOf(message);
  String reply = AnkiOpenWordOutcome.failed.name;
  try {
    final Map<Object?, Object?> data = _firstMapArg(message);
    final String expression = data['expression']?.toString() ?? '';
    final String reading = data['reading']?.toString() ?? '';
    if (model != null && expression.isNotEmpty) {
      final BaseAnkiRepository repo = model.miningAnkiRepository;
      reply = (await repo.openWordInAnki(expression, reading)).name;
    }
  } catch (e, st) {
    glog('anki-open-word: EXCEPTION $e\n$st');
    reply = AnkiOpenWordOutcome.failed.name;
  }
  if (id != null) {
    glog('anki-open-word: openInAnki -> reply=$reply (id=$id)');
    unawaited(resolveBridge(id, reply));
  }
}

/// TODO-1225 — resolves a DEFERRED `overwriteTargetNoteId` probe via
/// [BaseAnkiRepository.findOverwriteTargetNote] (same path as the in-app
/// [DictionaryPageMixin.findOverwriteTargetNote]). Non-null only when
/// [AnkiSettings.overwriteScope] is `all` AND the backend can resolve one;
/// popup.js expects a note handle `{noteId, noteCollection}` (or null). Always
/// resolves.
Future<void> _handleOverwriteTargetBridge(
  AppModel? model,
  Map<String, Object?> message,
  OverlayBridgeResolver resolveBridge,
) async {
  final int? id = _bridgeIdOf(message);
  Map<String, Object?>? reply;
  try {
    final Map<Object?, Object?> data = _firstMapArg(message);
    final String expression = data['expression']?.toString() ?? '';
    final String reading = data['reading']?.toString() ?? '';
    if (model != null && expression.isNotEmpty) {
      final BaseAnkiRepository repo = model.miningAnkiRepository;
      reply = (await repo.findOverwriteTargetNote(
        expression,
        reading,
      ))?.toJson();
    }
  } catch (e, st) {
    glog('overwrite-target: EXCEPTION $e\n$st');
    reply = null;
  }
  if (id != null) {
    glog('overwrite-target: overwriteTargetNoteId -> reply=$reply (id=$id)');
    unawaited(resolveBridge(id, reply));
  }
}

/// TODO-1225 — resolves a DEFERRED `updateEntry` bridge call: OVERWRITES an
/// EXISTING note (a whole handle) in place via [BaseAnkiRepository.updateMinedNote]
/// (the SAME contract as the in-app [DictionaryPageMixin.onUpdateEntry]).
/// popup.js sends `{ noteId, noteCollection, fields }` (fields one level down). Always
/// resolves — even on error / no model / missing note id.
Future<void> _handleUpdateBridge(
  AppModel? model,
  Map<String, Object?> message,
  OverlayBridgeResolver resolveBridge,
  String sentenceContext,
  OverlayMiningHandler? miningHandler,
  PendingMine? pending,
  Future<CrossAppAudioSnapshot?>? sentenceAudio,
  PreMineSentenceEditor? preMineSentenceEditor,
) async {
  final int? id = _bridgeIdOf(message);
  Map<String, Object?> reply = const <String, Object?>{
    'ankiConnect': false,
    'noteId': null,
  };
  // 同 [_handleMineBridge]：偏好在接所有失败的 try 之外读，且只有宿主自己制卡时读。
  final SentenceAudioFormat? audioFormat = _hostMiningAudioFormat(
    model,
    miningHandler,
  );
  try {
    final Map<Object?, Object?> envelope = _firstMapArg(message);
    final AnkiNoteHandle? note = AnkiNoteHandle.fromMap(envelope);
    final Object? rawFields = envelope['fields'];
    final Map<Object?, Object?> raw = rawFields is Map
        ? rawFields
        : const <Object?, Object?>{};
    final Map<String, String> requested = <String, String>{
      for (final MapEntry<Object?, Object?> e in raw.entries)
        e.key.toString(): e.value?.toString() ?? '',
    };
    final String expression = requested['expression'] ?? '';
    // 反馈 uEnwXmBIR0：覆写已制卡片同样可以先改例句（同 [_handleMineBridge]）。
    final Map<String, String>? fields =
        model == null || note == null || expression.isEmpty
        ? requested
        : await applyPreMineSentenceEdit(
            requested,
            initialSentence: resolveMineSentence(requested, sentenceContext),
            editor: preMineSentenceEditor,
          );
    if (fields == null) {
      reply = const MinePopupResult.cancelled().toJson();
    } else if (model != null && note != null && expression.isNotEmpty) {
      reply = await _submitOverlayMine(
        fields: fields,
        visible: pending?.originOnScreen,
        onAccepted: pending?.settleAccepted,
        write: () async {
          if (miningHandler == null) {
            return _updateEntry(
              model,
              note,
              fields,
              sentenceContext,
              sentenceAudio: sentenceAudio,
              audioFormat: audioFormat!,
            );
          } else {
            await writeDictionaryMediaCache(fields['dictionaryMedia'] ?? '');
            return miningHandler(fields: fields, updateNote: note);
          }
        },
      );
    }
  } on NativeLibraryUnavailableError {
    rethrow;
  } catch (e, st) {
    glog('update: EXCEPTION $e\n$st');
    // BUG-1908：同 mine 那条——覆写失败也必须在浮窗里说出来。
    reply = <String, Object?>{
      'ankiConnect': false,
      'noteId': null,
      'message': t.card_export_failed,
    };
  }
  reply = MineFailureNotice.settle(
    reply,
    originOnScreen: pending?.originOnScreen() ?? true,
  );
  if (id != null) {
    glog('update: updateEntry -> reply=$reply (id=$id)');
    unawaited(resolveBridge(id, reply));
  }
}

/// TODO-1225 — overwrites note [note] with [fields] through
/// [BaseAnkiRepository.updateMinedNote] WITHOUT recording stats (an overwrite
/// fixes an existing card in place; it does not count). Returns the
/// popup.js-shaped {ankiConnect, noteId, noteCollection} reply.
Future<Map<String, Object?>> _updateEntry(
  AppModel model,
  AnkiNoteHandle note,
  Map<String, String> fields,
  String sentenceContext, {
  String? coverPath,
  Future<CrossAppAudioSnapshot?>? sentenceAudio,
  required SentenceAudioFormat audioFormat,
}) async {
  final MineOutcome outcome = await writeOverlayNote(
    model.miningAnkiRepository,
    fields,
    sentence: resolveMineSentence(fields, sentenceContext),
    note: note,
    coverPath: coverPath,
    sentenceAudio: sentenceAudio,
    audioFormat: audioFormat,
  );
  final bool success = outcome.result == MineResult.success;
  if (success && !PopupMineTask.captureOrigin()()) {
    final described = describeMineOutcome(outcome, overwrite: true);
    FushiToast.showMine(
      msg: described.message,
      status: described.status,
      term: fields['expression'],
      reading: fields['reading'],
    );
  }
  // BUG-1908：覆写失败同样带原因回浮窗（口径与 _mineEntry 一致，overwrite: true
  // 让 describeMineOutcome 给出「已覆写/覆写失败」而不是「已导出」）。
  final String? message = success
      ? null
      : describeMineOutcome(outcome, overwrite: true).message;
  return <String, Object?>{
    'ankiConnect': success,
    'noteId': success ? outcome.note?.noteId : null,
    if (success && outcome.note?.collection != null)
      AnkiNoteHandle.collectionKey: outcome.note!.collection,
    if (message != null && message.isNotEmpty) 'message': message,
  };
}

/// 只读数据桥的通用收尾：算 [compute]，异常记日志回 [fallback]；有 `__bridgeId` 才回包。
/// 永远回包，popup.js 那头的 await 不会挂住。
Future<void> _resolveBridgeValue(
  Map<String, Object?> message,
  OverlayBridgeResolver resolveBridge,
  Future<Object?> Function() compute, {
  required Object? fallback,
}) async {
  final int? id = _bridgeIdOf(message);
  Object? value = fallback;
  try {
    value = await compute();
  } on Exception catch (error, stack) {
    ErrorLogService.instance.log('overlay.deferredBridgeValue', error, stack);
  }
  if (id != null) unawaited(resolveBridge(id, value));
}

/// 查词那一刻正在捕获应用声音：这句可能有原声，截不出来时不拿朗读声音顶替。
Future<bool> _capturingSentenceAudio(
  Future<CrossAppAudioSnapshot?>? snapshot,
) async {
  if (snapshot == null) return false;
  try {
    return await snapshot != null;
  } on Exception {
    // 快照失败的原因由 [prepareOverlaySentenceAudio] 记过日志。
    return true;
  }
}

/// 跨应用语音缓存：把应用外查词那一刻钉住的 [snapshot] 截出查词前最后一句语音、编码成
/// 句子音频（拍板 design-cross-app-audio-desktop）。没开缓存 / 快照已被顶替 / 整段静音 /
/// 编码失败返回 null——这张卡照常制，只是不带句子音频。调用方制卡后删 `dir`。
///
/// [fields] 是这次制卡的字段：查词卡「调整句子音频」面板拖出的起止偏移（或高级制卡的
/// 「不要句子音频」）作为 [MiningRequestOverrides] 随它而来（拍板
/// design-cross-app-audio-trim-ui）。[into] = 这次覆写的那条现存笔记（新建不给）。
Future<({String path, Directory dir})?> prepareOverlaySentenceAudio(
  Future<CrossAppAudioSnapshot?>? snapshot, {
  required BaseAnkiRepository repo,
  required SentenceAudioFormat audioFormat,
  Map<String, String> fields = const <String, String>{},
  ExistingNoteTarget? into,
}) async {
  if (snapshot == null) return null;
  try {
    final CrossAppAudioSnapshot? taken = await snapshot;
    if (taken == null) return null;
    return await CrossAppAudioCapture.instance.prepareSentenceAudio(
      taken,
      overrides: MiningRequestOverrides.readFrom(fields),
      audioFormat: audioFormat,
      repo: repo,
      into: into,
    );
  } on Exception catch (error, stack) {
    // 句子音频是附加项：取不到要留痕，但不能让整张卡制不出来。
    ErrorLogService.instance.log('overlay.crossAppAudio', error, stack);
    return null;
  }
}
