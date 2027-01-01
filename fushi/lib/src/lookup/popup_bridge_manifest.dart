import 'dart:convert';

/// 同一页内的布局和输入变化只需替换钩子，其余组会影响词条按钮。
enum PopupBridgeGroup {
  layout,
  input,
  selection,
  mining,
  favorite,
  srs,
  audio,
  sentence,
  media,
  diagnostics,

  /// 词典翻阅：整条阅读的正文链接 / 翻条与查词结果上的「在 X 中翻阅」。
  browse,

  /// 查词弹窗目录与内容内搜索：`popupLemmas`（正文词形一批送宿主，回词元 + 原形，
  /// 搜 take 命中 took）与 `lookupSentence`（目录「和原句有关」黄点读本次查词所在句，
  /// 只读，与「复制当前句」同源）。
  toc,
}

/// 浏览器扩展中方法的路由。嵌套卡片的本地处理与转发是两个不同权限。
enum PopupExtensionRoute {
  /// 不交给浏览器扩展。
  none,

  /// 只由网页宿主处理，例如携带媒体凭据的取件。
  content,

  /// 网页与侧栏均实现，嵌套卡片交给父层转发。
  all,

  /// 网页实现、嵌套卡片转发，侧栏不实现。
  relay,

  /// 网页与侧栏实现，嵌套宿主在本层处理。
  local,

  /// 网页与嵌套宿主各自在本层处理。
  modal,
}

/// 词典弹窗协议。字符串显式保留线上拼写，避免枚举名称变更影响旧扩展。
/// 只登记有消费方的属性：线上名（Dart 分发 / 扩展路由）、分组、扩展路由。实参与回包的
/// 形态由各宿主的处理器与 popup.js 调用点自己约定，这里不另写一份无人校验的说明。
/// 扩展脚本由 tools/browser-extension/scripts/sync-mirrors.mjs 派生。
/// popupHostAction = 词条头一行里宿主声明的按钮（关闭 / 后退 / 弹窗设置 / 重播……）被点了，
/// 实参 `{action, x, y, width, height}`：槽位名与按钮的屏幕矩形。
/// popupSettings = 弹窗内改设置：拖侧边把手存位置；应用外查词窗与扩展另用它画整页「弹窗设置」面板
/// （请求形状见 `lookup_popup_settings_port.dart`）。扩展只在网页里的第一层给，嵌套卡片与侧栏没有自己的
/// 尺寸盒。
/// popupNavState = 跳转条的状态（第几本词典 / 第几个词条、能往哪走、当前词条有哪些词典），宿主据此
/// 把跳转条画在卡片外侧（`lookup/popup_jump/popup_jump_state.dart`）；只在变化时发，不等回包。
/// 原生插件的 _fushiLockBridge 握手独立于业务协议，绝不注册为业务 handler。
enum PopupBridge {
  dictStorage(
    'dictStorage',
    PopupBridgeGroup.media,
    PopupExtensionRoute.content,
  ),
  copySentence(
    'copySentence',
    PopupBridgeGroup.sentence,
    PopupExtensionRoute.none,
  ),
  getDictAsset(
    'getDictAsset',
    PopupBridgeGroup.media,
    PopupExtensionRoute.content,
  ),
  reportJsError(
    'reportJsError',
    PopupBridgeGroup.diagnostics,
    PopupExtensionRoute.none,
  ),
  hostInputToken(
    'hostInputToken',
    PopupBridgeGroup.input,
    PopupExtensionRoute.none,
  ),
  wordAudioPlayed(
    'wordAudioPlayed',
    PopupBridgeGroup.audio,
    PopupExtensionRoute.none,
  ),
  tapOutside(
    'tapOutside',
    PopupBridgeGroup.selection,
    PopupExtensionRoute.local,
  ),
  popupZoomFont(
    'popupZoomFont',
    PopupBridgeGroup.input,
    PopupExtensionRoute.none,
  ),
  scrolledToBottom(
    'scrolledToBottom',
    PopupBridgeGroup.layout,
    PopupExtensionRoute.none,
  ),
  popupHostAction(
    'popupHostAction',
    PopupBridgeGroup.layout,
    PopupExtensionRoute.none,
  ),
  popupHostScroll(
    'popupHostScroll',
    PopupBridgeGroup.layout,
    PopupExtensionRoute.none,
  ),
  popupSelectionChanged(
    'popupSelectionChanged',
    PopupBridgeGroup.selection,
    PopupExtensionRoute.none,
  ),
  topPullReleased(
    'topPullReleased',
    PopupBridgeGroup.layout,
    PopupExtensionRoute.none,
  ),
  popupContentResized(
    'popupContentResized',
    PopupBridgeGroup.layout,
    PopupExtensionRoute.none,
  ),
  popupEntriesFetchFailed(
    'popupEntriesFetchFailed',
    PopupBridgeGroup.diagnostics,
    PopupExtensionRoute.none,
  ),
  popupRendered(
    'popupRendered',
    PopupBridgeGroup.layout,
    PopupExtensionRoute.local,
  ),
  mineEntry('mineEntry', PopupBridgeGroup.mining, PopupExtensionRoute.all),
  mineSubmission(
    'mineSubmission',
    PopupBridgeGroup.mining,
    PopupExtensionRoute.none,
  ),
  mineFailureUnseen(
    'mineFailureUnseen',
    PopupBridgeGroup.mining,
    PopupExtensionRoute.none,
  ),
  miningSchemeDecks(
    'miningSchemeDecks',
    PopupBridgeGroup.mining,
    PopupExtensionRoute.none,
  ),
  miningDecks('miningDecks', PopupBridgeGroup.mining, PopupExtensionRoute.none),
  popupSettings(
    'popupSettings',
    PopupBridgeGroup.layout,
    PopupExtensionRoute.content,
  ),
  popupNavState(
    'popupNavState',
    PopupBridgeGroup.layout,
    PopupExtensionRoute.none,
  ),
  minedCardAction(
    'minedCardAction',
    PopupBridgeGroup.mining,
    PopupExtensionRoute.none,
  ),
  queueOverwrite(
    'queueOverwrite',
    PopupBridgeGroup.mining,
    PopupExtensionRoute.none,
  ),
  openInAnki('openInAnki', PopupBridgeGroup.mining, PopupExtensionRoute.all),
  updateEntry('updateEntry', PopupBridgeGroup.mining, PopupExtensionRoute.all),
  undoUpdateEntry(
    'undoUpdateEntry',
    PopupBridgeGroup.mining,
    PopupExtensionRoute.all,
  ),
  duplicateCheck(
    'duplicateCheck',
    PopupBridgeGroup.mining,
    PopupExtensionRoute.all,
  ),
  srsTermStatus('srsTermStatus', PopupBridgeGroup.srs, PopupExtensionRoute.all),
  kanjiStrokes('kanjiStrokes', PopupBridgeGroup.srs, PopupExtensionRoute.none),
  srsTermStatusBatch(
    'srsTermStatusBatch',
    PopupBridgeGroup.srs,
    PopupExtensionRoute.all,
  ),
  srsOpenCard('srsOpenCard', PopupBridgeGroup.srs, PopupExtensionRoute.all),
  overwriteTargetNoteId(
    'overwriteTargetNoteId',
    PopupBridgeGroup.mining,
    PopupExtensionRoute.none,
  ),
  favoriteEntry(
    'favoriteEntry',
    PopupBridgeGroup.favorite,
    PopupExtensionRoute.all,
  ),
  favoriteCheck(
    'favoriteCheck',
    PopupBridgeGroup.favorite,
    PopupExtensionRoute.all,
  ),
  appendSentence(
    'appendSentence',
    PopupBridgeGroup.sentence,
    PopupExtensionRoute.none,
  ),
  setSentenceContext(
    'setSentenceContext',
    PopupBridgeGroup.sentence,
    PopupExtensionRoute.relay,
  ),
  clearSentenceDraft(
    'clearSentenceDraft',
    PopupBridgeGroup.sentence,
    PopupExtensionRoute.relay,
  ),
  openAdvancedMining(
    'openAdvancedMining',
    PopupBridgeGroup.mining,
    PopupExtensionRoute.none,
  ),
  crossAppAudioAvailable(
    'crossAppAudioAvailable',
    PopupBridgeGroup.audio,
    PopupExtensionRoute.none,
  ),
  crossAppAudioPreview(
    'crossAppAudioPreview',
    PopupBridgeGroup.audio,
    PopupExtensionRoute.none,
  ),
  cardTextInput(
    'cardTextInput',
    PopupBridgeGroup.input,
    PopupExtensionRoute.none,
  ),
  textSelected(
    'textSelected',
    PopupBridgeGroup.selection,
    PopupExtensionRoute.local,
  ),
  openLink('openLink', PopupBridgeGroup.selection, PopupExtensionRoute.all),
  onLinkClick(
    'onLinkClick',
    PopupBridgeGroup.selection,
    PopupExtensionRoute.local,
  ),
  onEntryLink('onEntryLink', PopupBridgeGroup.browse, PopupExtensionRoute.none),
  onArticleSwipe(
    'onArticleSwipe',
    PopupBridgeGroup.browse,
    PopupExtensionRoute.none,
  ),
  openInBrowse(
    'openInBrowse',
    PopupBridgeGroup.browse,
    PopupExtensionRoute.none,
  ),
  queryLocalAudio(
    'queryLocalAudio',
    PopupBridgeGroup.audio,
    PopupExtensionRoute.none,
  ),
  resolveWordAudio(
    'resolveWordAudio',
    PopupBridgeGroup.audio,
    PopupExtensionRoute.all,
  ),
  listWordAudioSources(
    'listWordAudioSources',
    PopupBridgeGroup.audio,
    PopupExtensionRoute.all,
  ),
  playWordAudioNative(
    'playWordAudioNative',
    PopupBridgeGroup.audio,
    PopupExtensionRoute.content,
  ),
  findMinedMatches(
    'findMinedMatches',
    PopupBridgeGroup.mining,
    PopupExtensionRoute.all,
  ),
  openMinedNote(
    'openMinedNote',
    PopupBridgeGroup.mining,
    PopupExtensionRoute.all,
  ),
  swapMainDefinition(
    'swapMainDefinition',
    PopupBridgeGroup.mining,
    PopupExtensionRoute.none,
  ),
  retryQueuedMine(
    'retryQueuedMine',
    PopupBridgeGroup.mining,
    PopupExtensionRoute.none,
  ),
  sourceStripLookup(
    'sourceStripLookup',
    PopupBridgeGroup.selection,
    PopupExtensionRoute.none,
  ),
  popupZoomFontStep(
    'popupZoomFontStep',
    PopupBridgeGroup.input,
    PopupExtensionRoute.none,
  ),
  sideSwipeReleased(
    'sideSwipeReleased',
    PopupBridgeGroup.input,
    PopupExtensionRoute.none,
  ),
  sentenceContextPreview(
    'sentenceContextPreview',
    PopupBridgeGroup.sentence,
    PopupExtensionRoute.relay,
  ),
  openSentenceContextModal(
    'openSentenceContextModal',
    PopupBridgeGroup.sentence,
    PopupExtensionRoute.modal,
  ),
  popupLemmas('popupLemmas', PopupBridgeGroup.toc, PopupExtensionRoute.all),
  lookupSentence(
    'lookupSentence',
    PopupBridgeGroup.toc,
    PopupExtensionRoute.none,
  );

  const PopupBridge(this.wireName, this.group, this.extension);

  final String wireName;
  final PopupBridgeGroup group;
  final PopupExtensionRoute extension;

  static final Map<String, PopupBridge> _byName = <String, PopupBridge>{
    for (final PopupBridge bridge in values) bridge.wireName: bridge,
  };

  static PopupBridge? fromWire(Object? name) =>
      name is String ? _byName[name] : null;
}

/// 具体宿主通过穷尽匹配逐项声明可用性。预览宿主不发起业务动作。
abstract interface class PopupBridgeHost {
  const factory PopupBridgeHost.inert() = _InertPopupBridgeHost;

  bool supports(PopupBridge bridge);
}

final class _InertPopupBridgeHost implements PopupBridgeHost {
  const _InertPopupBridgeHost();

  @override
  bool supports(PopupBridge bridge) => false;
}

Map<String, bool> popupBridgeCaps(PopupBridgeHost host) => <String, bool>{
  for (final PopupBridge bridge in PopupBridge.values)
    bridge.wireName: host.supports(bridge),
};

/// 每次覆盖整个能力对象，复用窗口时上一张卡片的能力不应残留。
String popupBridgeCapsScript(PopupBridgeHost host) =>
    'window.__fushiBridgeCaps = Object.freeze(${jsonEncode(popupBridgeCaps(host))});';
