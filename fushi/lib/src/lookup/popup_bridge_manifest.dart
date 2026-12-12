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
/// 参数按 JS 实参顺序列出，{} 表示单个对象，? 表示可空，- 表示无参数。
/// 扩展脚本由 tools/browser-extension/scripts/sync-mirrors.mjs 派生。
/// 原生插件的 _fushiLockBridge 握手独立于业务协议，绝不注册为业务 handler。
enum PopupBridge {
  getDictAsset(
    'getDictAsset',
    PopupBridgeGroup.media,
    '{dictionary,path}',
    'string?',
    PopupExtensionRoute.content,
  ),
  reportJsError(
    'reportJsError',
    PopupBridgeGroup.diagnostics,
    'error',
    'void',
    PopupExtensionRoute.none,
  ),
  hostInputToken(
    'hostInputToken',
    PopupBridgeGroup.input,
    'token',
    'void',
    PopupExtensionRoute.none,
  ),
  wordAudioPlayed(
    'wordAudioPlayed',
    PopupBridgeGroup.audio,
    'token,ok,error?',
    'void',
    PopupExtensionRoute.none,
  ),
  tapOutside(
    'tapOutside',
    PopupBridgeGroup.selection,
    '-',
    'void',
    PopupExtensionRoute.local,
  ),
  popupZoomFont(
    'popupZoomFont',
    PopupBridgeGroup.input,
    'fontSize',
    'void',
    PopupExtensionRoute.none,
  ),
  scrolledToBottom(
    'scrolledToBottom',
    PopupBridgeGroup.layout,
    '-',
    'void',
    PopupExtensionRoute.none,
  ),
  popupScrolledUnder(
    'popupScrolledUnder',
    PopupBridgeGroup.layout,
    'under',
    'void',
    PopupExtensionRoute.none,
  ),
  popupHostScroll(
    'popupHostScroll',
    PopupBridgeGroup.layout,
    'delta',
    'void',
    PopupExtensionRoute.none,
  ),
  popupSelectionChanged(
    'popupSelectionChanged',
    PopupBridgeGroup.selection,
    'hasSelection',
    'void',
    PopupExtensionRoute.none,
  ),
  topPullReleased(
    'topPullReleased',
    PopupBridgeGroup.layout,
    '-',
    'void',
    PopupExtensionRoute.none,
  ),
  popupContentResized(
    'popupContentResized',
    PopupBridgeGroup.layout,
    'height,epoch?',
    'void',
    PopupExtensionRoute.none,
  ),
  popupEntriesFetchFailed(
    'popupEntriesFetchFailed',
    PopupBridgeGroup.diagnostics,
    'epoch,error?',
    'void',
    PopupExtensionRoute.none,
  ),
  popupRendered(
    'popupRendered',
    PopupBridgeGroup.layout,
    'height,epoch?,metrics?',
    'void',
    PopupExtensionRoute.local,
  ),
  mineEntry(
    'mineEntry',
    PopupBridgeGroup.mining,
    'fields',
    'mineResult',
    PopupExtensionRoute.all,
  ),
  mineFailureUnseen(
    'mineFailureUnseen',
    PopupBridgeGroup.mining,
    'failure',
    'void',
    PopupExtensionRoute.none,
  ),
  minedCardAction(
    'minedCardAction',
    PopupBridgeGroup.mining,
    'action',
    'actionResult',
    PopupExtensionRoute.none,
  ),
  queueOverwrite(
    'queueOverwrite',
    PopupBridgeGroup.mining,
    'fields',
    'queueResult',
    PopupExtensionRoute.none,
  ),
  openInAnki(
    'openInAnki',
    PopupBridgeGroup.mining,
    '{expression,reading}',
    'outcome',
    PopupExtensionRoute.all,
  ),
  updateEntry(
    'updateEntry',
    PopupBridgeGroup.mining,
    '{noteId,fields}',
    'mineResult',
    PopupExtensionRoute.none,
  ),
  duplicateCheck(
    'duplicateCheck',
    PopupBridgeGroup.mining,
    'entry',
    'bool?',
    PopupExtensionRoute.all,
  ),
  srsTermStatus(
    'srsTermStatus',
    PopupBridgeGroup.srs,
    'term',
    'status?',
    PopupExtensionRoute.all,
  ),
  srsTermStatusBatch(
    'srsTermStatusBatch',
    PopupBridgeGroup.srs,
    'terms',
    'statuses?',
    PopupExtensionRoute.all,
  ),
  srsOpenCard(
    'srsOpenCard',
    PopupBridgeGroup.srs,
    'card',
    'bool',
    PopupExtensionRoute.all,
  ),
  overwriteTargetNoteId(
    'overwriteTargetNoteId',
    PopupBridgeGroup.mining,
    'entry',
    'noteId?',
    PopupExtensionRoute.none,
  ),
  favoriteEntry(
    'favoriteEntry',
    PopupBridgeGroup.favorite,
    'fields',
    'bool',
    PopupExtensionRoute.all,
  ),
  favoriteCheck(
    'favoriteCheck',
    PopupBridgeGroup.favorite,
    '{expression,reading}',
    'bool',
    PopupExtensionRoute.all,
  ),
  appendSentence(
    'appendSentence',
    PopupBridgeGroup.sentence,
    '-',
    'count',
    PopupExtensionRoute.none,
  ),
  setSentenceContext(
    'setSentenceContext',
    PopupBridgeGroup.sentence,
    '{prev,next}',
    'count',
    PopupExtensionRoute.relay,
  ),
  clearSentenceDraft(
    'clearSentenceDraft',
    PopupBridgeGroup.sentence,
    '-',
    'count',
    PopupExtensionRoute.relay,
  ),
  openAdvancedMining(
    'openAdvancedMining',
    PopupBridgeGroup.mining,
    'entry',
    'bool?',
    PopupExtensionRoute.none,
  ),
  crossAppAudioAvailable(
    'crossAppAudioAvailable',
    PopupBridgeGroup.audio,
    '-',
    'bool',
    PopupExtensionRoute.none,
  ),
  crossAppAudioPreview(
    'crossAppAudioPreview',
    PopupBridgeGroup.audio,
    '-',
    'bool',
    PopupExtensionRoute.none,
  ),
  textSelected(
    'textSelected',
    PopupBridgeGroup.selection,
    'text,rect,ruby?,sentence?',
    'void',
    PopupExtensionRoute.local,
  ),
  openLink(
    'openLink',
    PopupBridgeGroup.selection,
    'url',
    'void',
    PopupExtensionRoute.all,
  ),
  onLinkClick(
    'onLinkClick',
    PopupBridgeGroup.selection,
    'query,rect',
    'void',
    PopupExtensionRoute.local,
  ),
  queryLocalAudio(
    'queryLocalAudio',
    PopupBridgeGroup.audio,
    'request',
    'url?',
    PopupExtensionRoute.none,
  ),
  resolveWordAudio(
    'resolveWordAudio',
    PopupBridgeGroup.audio,
    'request',
    'url?',
    PopupExtensionRoute.all,
  ),
  listWordAudioSources(
    'listWordAudioSources',
    PopupBridgeGroup.audio,
    'request',
    'sources',
    PopupExtensionRoute.all,
  ),
  playWordAudioNative(
    'playWordAudioNative',
    PopupBridgeGroup.audio,
    'url',
    'bool',
    PopupExtensionRoute.content,
  ),
  findMinedMatches(
    'findMinedMatches',
    PopupBridgeGroup.mining,
    'query',
    'matches?',
    PopupExtensionRoute.relay,
  ),
  openMinedNote(
    'openMinedNote',
    PopupBridgeGroup.mining,
    'noteId',
    'bool',
    PopupExtensionRoute.none,
  ),
  retryQueuedMine(
    'retryQueuedMine',
    PopupBridgeGroup.mining,
    'token',
    'result',
    PopupExtensionRoute.none,
  ),
  sourceStripLookup(
    'sourceStripLookup',
    PopupBridgeGroup.selection,
    'index',
    'void',
    PopupExtensionRoute.none,
  ),
  popupZoomFontStep(
    'popupZoomFontStep',
    PopupBridgeGroup.input,
    'steps',
    'void',
    PopupExtensionRoute.none,
  ),
  sideSwipeReleased(
    'sideSwipeReleased',
    PopupBridgeGroup.input,
    'kind,dx',
    'void',
    PopupExtensionRoute.none,
  ),
  sentenceContextPreview(
    'sentenceContextPreview',
    PopupBridgeGroup.sentence,
    'context',
    'preview',
    PopupExtensionRoute.relay,
  ),
  openSentenceContextModal(
    'openSentenceContextModal',
    PopupBridgeGroup.sentence,
    'entry',
    'void',
    PopupExtensionRoute.modal,
  );

  const PopupBridge(
    this.wireName,
    this.group,
    this.arguments,
    this.reply,
    this.extension,
  );

  final String wireName;
  final PopupBridgeGroup group;
  final String arguments;
  final String reply;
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
