part of 'srs_remote_store.dart';

/// 远程复习库的操作目录：[SrsCollection] 里每个要过线的能力在这里登记**一次**——线上的名字、请求与回包的
/// 类型、两个方向的编解码、是不是写操作。主机的分派表（[SrsRemoteStoreService]）与客户端的 stub（app 的
/// `SrsRemoteStore`）都只从这里取：
///
/// - 主机按 [SrsCollectionOp.values] 穷举绑定处理函数（`switch` 不全编译不过），请求经 [decodeRequest] 解成
///   [Req]、结果经 [encodeResult] 编回线上；
/// - 客户端用 [encodeRequest] / [decodeResult]，调用点写的是枚举值，不是操作名字符串；
/// - 握手回包带上主机支持的全部操作名（[kSrsRemoteOpsKey]），客户端据此在本机就能判断「这台主机不认这个操作」。
///
/// 加一个远程能力 = 在这里加一项 + 在 [SrsCollection] 里加方法：主机没绑处理函数、`SrsDbStore` / 远程 stub 没实现
/// 都是编译错误。线上的名字、请求键名与回包形状是存量协议，只增不改：线格式金样
/// （packages/fushi_engine/test/srs/srs_collection_ops_test.dart）逐操作钉住，改名 / 改形状要换代
/// （srs_remote_generation.dart 的 `kSrsRemoteWireGeneration`）。
///
/// [Res] 是线上搬的那一层：实体搬内核读命令算好的视图（[SrsKernelView]）与引用（[SrsRemoteTypeRef]），客户端经与本机
/// 同一份解码得到视图，不物化；
/// 解码要用牌组树的（牌组摘要、学习状态）标了 [needsTree]，客户端解码前先取到当前的树。
enum SrsCollectionOp<Req, Res> {
  // ------------------------------------------------------------ 读
  hello<void, void>('hello', _noArgs, _noReq, _noRes, _nullFrom),

  /// 让主机（重新）准备 RWKV：不是库的写入，不走幂等 id、不触发同步。请求是「强制重来」。
  rwkvStart<bool, void>('rwkvStart', _forceArgs, _forceReq, _noRes, _nullFrom),
  dayContext<void, SrsDayContext>(
    'dayContext',
    _noArgs,
    _noReq,
    SrsRemoteWire.dayContext,
    SrsRemoteWire.dayContextFrom,
  ),
  deckTree<void, List<SrsKernelView>>(
    'deckTree',
    _noArgs,
    _noReq,
    _viewsRes,
    SrsRemoteWire.kernelViewsFrom,
  ),
  deckSummaries<void, List<SrsDeckSummary>>(
    'deckSummaries',
    _noArgs,
    _noReq,
    _summariesRes,
    _treeOnly,
    inTree: SrsRemoteWire.summariesFrom,
  ),
  limitUnitLegacyDecks<void, List<String>>(
    'limitUnitLegacyDecks',
    _noArgs,
    _noReq,
    _asIs,
    SrsRemoteWire.stringsFrom,
  ),
  todayReviewSummary<void, SrsTodayReviewSummary>(
    'todayReviewSummary',
    _noArgs,
    _noReq,
    SrsRemoteWire.todayReviews,
    SrsRemoteWire.todayReviewsFrom,
  ),
  dueCost<void, SrsDueCosts>(
    'dueCost',
    _noArgs,
    _noReq,
    SrsRemoteWire.dueCost,
    SrsRemoteWire.dueCostFrom,
  ),
  deckSummary<String, SrsDeckSummary?>(
    'deckSummary',
    _deckArgs,
    _deckReq,
    _summaryRes,
    _treeOnly,
    inTree: SrsRemoteWire.summaryFrom,
  ),
  studyState<SrsStudyQuery, SrsStudyState?>(
    'studyState',
    _studyArgs,
    _studyReq,
    _studyRes,
    _treeOnly,
    inTree: SrsRemoteWire.studyFrom,
  ),
  cardRow<String, SrsCardCacheRow?>(
    'cardRow',
    _cardArgs,
    _cardReq,
    _cardRowRes,
    SrsRemoteWire.cardRowFrom,
  ),
  cardRows<List<String>, List<SrsCardCacheRow>>(
    'cardRows',
    _cardsArgs,
    _cardsReq,
    _cardRowsRes,
    SrsRemoteWire.cardRowsFrom,
  ),
  cardsOfNote<String, List<SrsCardCacheRow>>(
    'cardsOfNote',
    _noteArgs,
    _noteReq,
    _cardRowsRes,
    SrsRemoteWire.cardRowsFrom,
  ),
  cardDetail<String, SrsRemoteCardDetail?>(
    'cardDetail',
    _cardArgs,
    _cardReq,
    _cardDetailRes,
    SrsRemoteWire.cardDetailFrom,
  ),

  /// 请求带朗读选项（srs_card_tts.dart）；老客户端不带 `tts` = 默认（认 `{{tts}}`、不填字段）。
  renderCard<SrsRenderCardRequest, SrsRenderedCard?>(
    'renderCard',
    _renderArgs,
    _renderReq,
    _renderedRes,
    SrsRemoteWire.renderedFrom,
  ),
  preview<String, SrsAnswerPreview>(
    'preview',
    _cardArgs,
    _cardReq,
    SrsRemoteWire.preview,
    SrsRemoteWire.previewFrom,
  ),

  /// 笔记的物化视图；一次至多 [kSrsNoteViewsMax] 个不同的 ID（[SrsCollection.notes] 的同一上限，客户端按块问）。
  notes<List<String>, List<SrsKernelView>>(
    'notes',
    _idsArgs,
    _noteViewsReq,
    _viewsRes,
    SrsRemoteWire.kernelViewsFrom,
  ),
  noteTypeRefs<List<String>, List<SrsRemoteTypeRef>>(
    'noteTypeRefs',
    _idsArgs,
    _idsReq,
    _typeRefsRes,
    SrsRemoteWire.typeRefsFrom,
  ),
  allNoteTypeRefs<void, List<SrsRemoteTypeRef>>(
    'allNoteTypeRefs',
    _noArgs,
    _noReq,
    _typeRefsRes,
    SrsRemoteWire.typeRefsFrom,
  ),
  noteTypeViews<List<String>, List<SrsKernelView>>(
    'noteTypeViews',
    _idsArgs,
    _idsReq,
    _viewsRes,
    SrsRemoteWire.kernelViewsFrom,
  ),
  history<String, SrsCardHistory>(
    'history',
    _cardArgs,
    _cardReq,
    _historyRes,
    SrsRemoteWire.historyFrom,
  ),

  /// 一个实体按类判定活着的修改记录（取自它的视图）；不存在 = 空。
  entityEdits<SrsEntityRef, List<SrsEditItem>>(
    'entityEdits',
    _entityArgs,
    _entityReq,
    SrsRemoteWire.editItems,
    SrsRemoteWire.editItemsFrom,
  ),
  expandFields<SrsExpandFieldsRequest, Map<String, String>>(
    'expandFields',
    _expandArgs,
    _expandReq,
    _asIs,
    SrsRemoteWire.stringMapFrom,
  ),

  /// 请求 null = 全部冲突；给了就只查那一个实体（牌组设置页）。
  syncConflicts<SrsEntityRef?, SrsRemoteConflicts>(
    'syncConflicts',
    _conflictArgs,
    _conflictReq,
    SrsRemoteWire.conflicts,
    SrsRemoteWire.conflictsFrom,
  ),
  instantDueCardIds<void, List<String>?>(
    'instantDueCardIds',
    _noArgs,
    _noReq,
    _asIs,
    _optStringsFrom,
  ),

  /// 卡 id → 此刻 RWKV 回忆率（只有有限值）；null = RWKV 用不了。
  instantRecallNow<void, Map<String, double>?>(
    'instantRecallNow',
    _noArgs,
    _noReq,
    _asIs,
    _optDoubleMapFrom,
  ),

  /// 一张按 RWKV 排队的卡在各个时刻的 RWKV 回忆率（与请求的时刻同序）；null = 画不了。
  instantRecallAt<SrsRecallAtRequest, List<double>?>(
    'instantRecallAt',
    _recallAtArgs,
    _recallAtReq,
    _asIs,
    _optDoublesFrom,
  ),
  previewNoteTypeChange<SrsNoteTypeChangeRequest, SrsRemoteNoteTypeChange>(
    'previewNoteTypeChange',
    _typeChangeArgs,
    _typeChangeReq,
    SrsRemoteWire.noteTypeChange,
    SrsRemoteWire.noteTypeChangeFrom,
  ),
  editHistory<SrsEntityRef, List<SrsHistoryEntry>>(
    'editHistory',
    _entityArgs,
    _entityReq,
    _historyEntriesRes,
    SrsRemoteWire.historyEntriesFrom,
  ),

  /// 规范 ID（主机内核 `canonical_ids`，只读），逐项对应；一次最多 [kSrsEntityViewsBatchMax] 条。
  canonicalIds<List<String>, List<String>>(
    'canonicalIds',
    _idsArgs,
    _canonicalReq,
    _asIs,
    SrsRemoteWire.stringsFrom,
  ),
  deviceNames<void, Map<String, String>>(
    'deviceNames',
    _noArgs,
    _noReq,
    _asIs,
    SrsRemoteWire.stringMapFrom,
  ),
  noteIdsOfType<SrsNoteIdsOfTypeRequest, List<String>>(
    'noteIdsOfType',
    _idsOfTypeArgs,
    _idsOfTypeReq,
    _asIs,
    SrsRemoteWire.stringsFrom,
  ),

  /// 「更改笔记类型」认源类型：回类型引用，或说明为什么认不出（类型不一、笔记不存在）——客户端据此抛与本机库相同的
  /// [ArgumentError]（主机的异常过线只剩一个 400，分不出这两种情况）。
  sourceTypeOf<List<String>, SrsRemoteSourceType>(
    'sourceTypeOf',
    _idsArgs,
    _idsReq,
    SrsRemoteWire.sourceType,
    SrsRemoteWire.sourceTypeFrom,
  ),

  /// 笔记的类型 / 标签 / 删除 / 创建时刻（[SrsCollection.noteStates]，不带正文）；一次至多 [kSrsEntityViewsBatchMax]
  /// 个 ID，客户端分批。
  noteStates<List<String>, Map<String, SrsNoteState>>(
    'noteStates',
    _idsArgs,
    _canonicalReq,
    SrsRemoteWire.noteStates,
    SrsRemoteWire.noteStatesFrom,
  ),

  /// 「已删除笔记」的一段（[SrsCollection.trash]）。恢复走 [editFieldsUndoable]；彻底清除没有远程入口（内核命令策略
  /// `SrsKernelOpPolicy.remote` 不放清除），只在库所在的那一端做。一次至多 [kSrsNoteViewsMax] 条，不给 `limit` 也按它截。
  trash<SrsTrashRequest, SrsTrashPage>(
    'trash',
    _trashArgs,
    _trashReq,
    SrsRemoteWire.trash,
    SrsRemoteWire.trashFrom,
  ),

  /// 浏览命令是查询会话（结果可能很大），不进幂等缓存；浏览里的批量改走写操作。请求里的命令只能是内核目录里
  /// 标了浏览会话、且宿主策略放行远程的那几条（[_browseReq]）。
  browseCommand<SrsBrowseRequest, SrsSync2Result>(
    'browseCommand',
    _browseArgs,
    _browseReq,
    SrsRemoteWire.sync2Result,
    SrsRemoteWire.sync2ResultFrom,
  ),

  // ------------------------------------------------------------ 写
  answerAndStudy<SrsAnswerRequest, SrsAnswerOutcome>(
    'answerAndStudy',
    _answerArgs,
    _answerReq,
    _answerRes,
    _treeOnly,
    inTree: SrsRemoteWire.answerFrom,
    write: true,
  ),
  undo<({String card, String log}), bool>(
    'undo',
    _undoArgs,
    _undoReq,
    _asIs,
    _boolFrom,
    write: true,
  ),
  resetCard<String, void>(
    'resetCard',
    _cardArgs,
    _cardReq,
    _noRes,
    _nullFrom,
    write: true,
  ),
  // 原 resetCard 的回包冻结为 null。新客户端只请求带回执的版本，不分两次读写。
  resetCardWithReceipt<String, String?>(
    'resetCardWithReceipt',
    _cardArgs,
    _cardReq,
    _asIs,
    _receiptFrom,
    write: true,
  ),
  resetCards<List<String>, List<SrsReviewLog>>(
    'resetCards',
    _cardsArgs,
    _cardsReq,
    _logsRes,
    SrsRemoteWire.logsFrom,
    write: true,
  ),
  setDueDays<Map<String, int>, List<SrsReviewLog>>(
    'setDueDays',
    _dueDaysArgs,
    _dueDaysReq,
    _logsRes,
    SrsRemoteWire.logsFrom,
    write: true,
  ),
  extendTodayLimits<
    ({String deck, int newCards, int reviews}),
    ({int newCards, int reviews})
  >(
    'extendTodayLimits',
    _extendArgs,
    _extendReq,
    _extendRes,
    SrsRemoteWire.extendedLimitsFrom,
    write: true,
  ),
  changeNoteType<SrsNoteTypeChangeRequest, void>(
    'changeNoteType',
    _typeChangeArgs,
    _typeChangeReq,
    _noRes,
    _nullFrom,
    write: true,
  ),
  migrateLegacyLapis<SrsLegacyLapisRequest, int>(
    'migrateLegacyLapis',
    _lapisArgs,
    _lapisReq,
    _asIs,
    SrsRemoteWire.intFrom,
    write: true,
  ),
  rescheduleDeck<String, int>(
    'rescheduleDeck',
    _deckArgs,
    _deckReq,
    _asIs,
    SrsRemoteWire.intFrom,
    write: true,
  ),
  createNote<SrsCreateNoteRequest, String>(
    'createNote',
    _createNoteArgs,
    _createNoteReq,
    _asIs,
    SrsRemoteWire.stringFrom,
    write: true,
  ),
  updateNote<SrsUpdateNoteRequest, void>(
    'updateNote',
    _updateNoteArgs,
    _updateNoteReq,
    _noRes,
    _nullFrom,
    write: true,
  ),
  deleteNote<String, void>(
    'deleteNote',
    _noteArgs,
    _noteReq,
    _noRes,
    _nullFrom,
    write: true,
  ),
  restoreNote<String, void>(
    'restoreNote',
    _noteArgs,
    _noteReq,
    _noRes,
    _nullFrom,
    write: true,
  ),

  setSuspended<({String card, bool value}), void>(
    'setSuspended',
    _suspendArgs,
    _suspendReq,
    _noRes,
    _nullFrom,
    write: true,
  ),
  buryUntil<({String card, int? day}), void>(
    'buryUntil',
    _buryArgs,
    _buryReq,
    _noRes,
    _nullFrom,
    write: true,
  ),
  setFlag<({String card, int flag}), void>(
    'setFlag',
    _flagArgs,
    _flagReq,
    _noRes,
    _nullFrom,
    write: true,
  ),
  moveCard<({String card, String deck}), void>(
    'moveCard',
    _moveArgs,
    _moveReq,
    _noRes,
    _nullFrom,
    write: true,
  ),
  editFields<SrsEditFieldsRequest, List<SrsFieldEdit>?>(
    'editFields',
    _editFieldsArgs,
    _editFieldsReq,
    _optEditsRes,
    _optEditsFrom,
    write: true,
  ),
  editFieldsBatch<List<SrsFieldChange>, List<SrsFieldEdit>>(
    'editFieldsBatch',
    _changesArgs,
    _changesReq,
    _editsRes,
    SrsRemoteWire.editsFrom,
    write: true,
  ),

  /// 编辑类撤销（srs_edit_undo.dart）：写入交回撤销凭据、撤销在主机的写锁里按修改记录裁决。
  editFieldsUndoable<List<SrsFieldChange>, SrsEditUndo>(
    'editFieldsUndoable',
    _changesArgs,
    _changesReq,
    _undoRes,
    _undoFrom,
    write: true,
  ),
  revertEdits<SrsEditUndo, SrsEditUndoResult>(
    'revertEdits',
    _revertArgs,
    _revertReq,
    _undoResultRes,
    _undoResultFrom,
    write: true,
  ),

  /// 只收编辑规格：身份记录（任意种类的实体定义）远程不开——建实体走有意图的写（[createNote] 等）。
  writeEdits<List<SrsEditSpec>, List<SrsFieldEdit>>(
    'writeEdits',
    _specsArgs,
    _specsReq,
    _editsRes,
    SrsRemoteWire.editsFrom,
    write: true,
  ),

  /// 批量撤销日志；回包是撤不了的条数。
  undoLogs<List<(String, String)>, int>(
    'undoLogs',
    _undoLogsArgs,
    _undoLogsReq,
    _asIs,
    SrsRemoteWire.intFrom,
    write: true,
  ),
  resetDeckParams<String, void>(
    'resetDeckParams',
    _deckArgs,
    _deckReq,
    _noRes,
    _nullFrom,
    write: true,
  );

  const SrsCollectionOp(
    this.wire,
    this._encodeReq,
    this._decodeReq,
    this._encodeRes,
    this._decodeRes, {
    this.write = false,
    Res Function(Object? json, SrsDeckTree tree)? inTree,
  }) : _decodeResInTree = inTree;

  /// 线上的操作名（请求体的 `op`）。
  final String wire;

  /// 改库：按请求 id 幂等，成功后主机照常发出自己的写入信号。
  final bool write;

  // 这几个函数的类型里 [Req] / [Res] 出现在参数位置：只经下面的方法调用，不从外面读（按擦除后的类型读会在
  // 运行时类型检查上失败）。
  final Map<String, Object?> Function(Req request) _encodeReq;
  final Req Function(_Args args) _decodeReq;
  final Object? Function(Res result) _encodeRes;
  final Res Function(Object? json) _decodeRes;
  final Res Function(Object? json, SrsDeckTree tree)? _decodeResInTree;

  /// 回包解码要用牌组树（[decodeResult] 的 `tree` 必须给）。
  bool get needsTree => _decodeResInTree != null;

  /// 客户端：请求 → 请求体的 `args`。
  Map<String, Object?> encodeRequest(Req request) => _encodeReq(request);

  /// 主机：`args` → 请求。不合契约抛 400 [SrsRemoteStoreError.badRequest] 或 [SrsRemoteWireError]（主机同样回 400）。
  Req decodeRequest(Map<String, Object?> args) => _decodeReq(_Args(args));

  /// 主机：结果 → 回包的 `result`。
  Object? encodeResult(Res result) => _encodeRes(result);

  /// 客户端：回包的 `result` → 结果。不合契约抛 [SrsRemoteWireError]。
  Res decodeResult(Object? json, {SrsDeckTree? tree}) {
    final Res Function(Object? json, SrsDeckTree tree)? inTree =
        _decodeResInTree;
    if (inTree == null) return _decodeRes(json);
    if (tree == null) {
      throw InvariantError(
        'SrsCollectionOp.$name: decoding needs the deck tree',
      );
    }
    return inTree(json, tree);
  }

  static final Map<String, SrsCollectionOp<Object?, Object?>> _byWire =
      <String, SrsCollectionOp<Object?, Object?>>{
        for (final SrsCollectionOp<Object?, Object?> op in values) op.wire: op,
      };

  /// 线上的名字 → 操作；不认识的 null。
  static SrsCollectionOp<Object?, Object?>? tryParse(Object? wire) =>
      _byWire[wire];

  /// 全部操作的线上名字（握手回包的 [kSrsRemoteOpsKey]）。
  static List<String> get wireNames => <String>[
    for (final SrsCollectionOp<Object?, Object?> op in values) op.wire,
  ];
}

/// 握手（`hello`）回包里主机支持的操作名列表的键。本代主机必带（没带的是第 4 代以前的主机，客户端在握手时就按
/// 「主机需要升级」拒绝，srs_remote_generation.dart）。客户端以它为准：列表里没有的操作不发，直接报 `unknown_op`
/// ——以后目录加了操作，连着还没有它的本代主机时由此得知，不靠试错，也不为它另留一条退路。
const String kSrsRemoteOpsKey = 'ops';

typedef SrsEntityRef = ({SrsEntityKind kind, String id});
typedef SrsStudyQuery = ({
  String deck,
  Set<String> exclude,
  SrsCustomStudy? custom,
});
typedef SrsRecallAtRequest = ({String cardId, List<int> atMs});
typedef SrsExpandFieldsRequest = ({
  Map<String, String> fields,
  bool dropMissing,
});
typedef SrsNoteTypeChangeRequest = ({
  List<String> noteIds,
  String targetTypeId,
  Map<String, String?> fieldMap,
  Map<String, String?> templateMap,
});
typedef SrsRenderCardRequest = ({String card, SrsCardTtsOptions tts});
typedef SrsNoteIdsOfTypeRequest = ({String type, int? limit});
typedef SrsBrowseRequest = ({SrsKernelOp op, Map<String, Object?> args});

/// [checkBase] 为真时主机核对 [base]（这张卡出题时的最后一条日志）：期间卡变了回 409 `stale`。
typedef SrsAnswerRequest = ({
  String card,
  int rating,
  int durationMs,
  int? questionMs,
  String? deck,
  SrsCustomStudy? custom,
  bool checkBase,
  String? base,
});
typedef SrsLegacyLapisRequest = ({
  String source,
  List<String>? notes,
  String? deck,
});
typedef SrsCreateNoteRequest = ({
  String type,
  Map<String, String> fields,
  String? deck,
  List<String> tags,
  SrsSourceRef? source,
  String? guid,
  int? createdAt,
});
typedef SrsUpdateNoteRequest = ({
  String note,
  Map<String, String>? fields,
  List<String>? tags,
});
typedef SrsEditFieldsRequest = ({
  SrsEntityKind kind,
  String id,
  Map<String, Object?> values,
  bool machine,
});

/// `syncConflicts` 的回包：每个冲突 `(kind, id, 寄存器键)` + 涉及实体的修改记录（键 `<kind>/<id>`），寄存器在
/// 客户端按同一个内核算出。
typedef SrsRemoteConflicts = ({
  List<(SrsEntityKind, String, String)> items,
  Map<String, List<SrsEditItem>> edits,
});

Never _badRequest() =>
    throw const SrsRemoteStoreError(400, SrsRemoteStoreError.badRequest);

// ---------------------------------------------------------------- 请求

Map<String, Object?> _noArgs(void _) => const <String, Object?>{};
void _noReq(_Args a) {}

Map<String, Object?> _forceArgs(bool force) => <String, Object?>{
  'force': force,
};
bool _forceReq(_Args a) => a.flag('force');

Map<String, Object?> _cardArgs(String card) => <String, Object?>{'card': card};
String _cardReq(_Args a) => a.str('card');

Map<String, Object?> _renderArgs(SrsRenderCardRequest r) => <String, Object?>{
  'card': r.card,
  'tts': r.tts.toJson(),
};
SrsRenderCardRequest _renderReq(_Args a) =>
    (card: a.str('card'), tts: SrsCardTtsOptions.fromJson(a.raw('tts')));

Map<String, Object?> _deckArgs(String deck) => <String, Object?>{'deck': deck};
String _deckReq(_Args a) => a.str('deck');

Map<String, Object?> _noteArgs(String note) => <String, Object?>{'note': note};
String _noteReq(_Args a) => a.str('note');

Map<String, Object?> _cardsArgs(List<String> cards) => <String, Object?>{
  'cards': cards,
};
List<String> _cardsReq(_Args a) => a.strings('cards');

Map<String, Object?> _idsArgs(List<String> ids) => <String, Object?>{
  'ids': ids,
};
List<String> _idsReq(_Args a) => a.strings('ids');

List<String> _noteViewsReq(_Args a) {
  final List<String> ids = a.strings('ids');
  if (ids.toSet().length > kSrsNoteViewsMax) _badRequest();
  return ids;
}

/// 「已删除笔记」的一段：[ids] 给了就只看其中的。
typedef SrsTrashRequest = ({List<String>? ids, int limit, int offset});

Map<String, Object?> _trashArgs(SrsTrashRequest r) => <String, Object?>{
  'ids': ?r.ids,
  'limit': r.limit,
  'offset': r.offset,
};
SrsTrashRequest _trashReq(_Args a) {
  final List<String>? ids = a.raw('ids') == null ? null : a.strings('ids');
  final int limit = a.optInt('limit') ?? kSrsNoteViewsMax;
  final int offset = a.optInt('offset') ?? 0;
  if (limit < 1 ||
      limit > kSrsNoteViewsMax ||
      offset < 0 ||
      (ids?.length ?? 0) > kSrsNoteViewsMax) {
    _badRequest();
  }
  return (ids: ids, limit: limit, offset: offset);
}

List<String> _canonicalReq(_Args a) {
  final List<String> ids = a.strings('ids');
  if (ids.length > kSrsEntityViewsBatchMax) _badRequest();
  return ids;
}

Map<String, Object?> _studyArgs(SrsStudyQuery q) => <String, Object?>{
  'deck': q.deck,
  'exclude': q.exclude.toList(),
  'custom': SrsRemoteWire.customStudy(q.custom),
};
SrsStudyQuery _studyReq(_Args a) => (
  deck: a.str('deck'),
  exclude: a.strings('exclude').toSet(),
  custom: SrsRemoteWire.customStudyFrom(a.raw('custom')),
);

Map<String, Object?> _entityArgs(SrsEntityRef e) => <String, Object?>{
  'kind': e.kind.wire,
  'id': e.id,
};
SrsEntityRef _entityReq(_Args a) => (kind: a.kind('kind'), id: a.str('id'));

Map<String, Object?> _conflictArgs(SrsEntityRef? e) => <String, Object?>{
  if (e != null) 'entityKind': e.kind.wire,
  if (e != null) 'entityId': e.id,
};
SrsEntityRef? _conflictReq(_Args a) {
  final String? id = a.optStr('entityId');
  return id == null ? null : (kind: a.kind('entityKind'), id: id);
}

Map<String, Object?> _recallAtArgs(SrsRecallAtRequest r) => <String, Object?>{
  'cardId': r.cardId,
  'at': r.atMs,
};
SrsRecallAtRequest _recallAtReq(_Args a) => (
  cardId: a.str('cardId'),
  atMs: <int>[
    for (final Object? v
        in (a.raw('at') as List<Object?>?) ?? const <Object?>[])
      (v! as num).toInt(),
  ],
);

Map<String, Object?> _expandArgs(SrsExpandFieldsRequest r) => <String, Object?>{
  'fields': r.fields,
  'dropMissing': r.dropMissing,
};
SrsExpandFieldsRequest _expandReq(_Args a) => (
  fields: a.optStrMap('fields') ?? const <String, String>{},
  dropMissing: a.flag('dropMissing'),
);

Map<String, Object?> _typeChangeArgs(SrsNoteTypeChangeRequest r) =>
    <String, Object?>{
      'notes': r.noteIds,
      'target': r.targetTypeId,
      'fieldMap': r.fieldMap,
      'templateMap': r.templateMap,
    };
SrsNoteTypeChangeRequest _typeChangeReq(_Args a) => (
  noteIds: a.strings('notes'),
  targetTypeId: a.str('target'),
  fieldMap: _nullableMap(a.raw('fieldMap')),
  templateMap: _nullableMap(a.raw('templateMap')),
);

Map<String, String?> _nullableMap(Object? json) {
  if (json is! Map) _badRequest();
  final Map<String, String?> out = <String, String?>{};
  for (final MapEntry<Object?, Object?> e in json.entries) {
    final Object? k = e.key;
    final Object? v = e.value;
    if (k is! String || (v != null && v is! String)) _badRequest();
    out[k] = v is String ? v : null;
  }
  return out;
}

Map<String, Object?> _idsOfTypeArgs(SrsNoteIdsOfTypeRequest r) =>
    <String, Object?>{'type': r.type, 'limit': r.limit};
SrsNoteIdsOfTypeRequest _idsOfTypeReq(_Args a) =>
    (type: a.str('type'), limit: a.optInt('limit'));

Map<String, Object?> _browseArgs(SrsBrowseRequest r) => <String, Object?>{
  'request': <String, Object?>{...r.args, 'op': r.op.wire},
};

/// 只放行浏览会话命令（内核目录 [SrsKernelOp.session]）且宿主策略标了 `remote` 的：其余内核命令（按请求给的路径
/// 读写主机文件的、改库的）一律 400，不进 store。
SrsBrowseRequest _browseReq(_Args a) {
  final Map<String, Object?> request = a.map('request');
  final SrsKernelOp? op = SrsKernelOp.tryParse(request['op']);
  if (op == null ||
      op.session != SrsKernelOpSession.browse ||
      !op.policy.remote) {
    _badRequest();
  }
  return (op: op, args: <String, Object?>{...request}..remove('op'));
}

Map<String, Object?> _answerArgs(SrsAnswerRequest r) => <String, Object?>{
  'card': r.card,
  'rating': r.rating,
  'durationMs': r.durationMs,
  // 旧主机不认这个键（原样忽略，日志照旧只记总用时）；旧客户端不发 = null（没记）。
  if (r.questionMs != null) 'questionMs': r.questionMs,
  'deck': r.deck,
  'custom': SrsRemoteWire.customStudy(r.custom),
  if (r.checkBase) 'checkBase': true,
  if (r.checkBase) 'base': r.base,
};
SrsAnswerRequest _answerReq(_Args a) => (
  card: a.str('card'),
  rating: a.integer('rating'),
  durationMs: a.integer('durationMs'),
  questionMs: a.optInt('questionMs'),
  deck: a.optStr('deck'),
  custom: SrsRemoteWire.customStudyFrom(a.raw('custom')),
  checkBase: a.flag('checkBase'),
  base: a.optStr('base'),
);

Map<String, Object?> _undoArgs(({String card, String log}) r) =>
    <String, Object?>{'card': r.card, 'log': r.log};
({String card, String log}) _undoReq(_Args a) =>
    (card: a.str('card'), log: a.str('log'));

Map<String, Object?> _undoLogsArgs(List<(String, String)> targets) =>
    <String, Object?>{
      'logs': <Object?>[
        for (final (String card, String log) in targets) <Object?>[card, log],
      ],
    };
List<(String, String)> _undoLogsReq(_Args a) {
  final List<Object?> l = _J.list(a.raw('logs'), 'logs');
  return <(String, String)>[
    for (int i = 0; i < l.length; i++)
      if (l[i] case [final String card, final String log])
        (card, log)
      else
        _J.bad('logs[$i]'),
  ];
}

Map<String, Object?> _dueDaysArgs(Map<String, int> days) => <String, Object?>{
  'days': days,
};
Map<String, int> _dueDaysReq(_Args a) => <String, int>{
  for (final MapEntry<String, Object?> e in a.map('days').entries)
    e.key: switch (e.value) {
      final int v => v,
      _ => _badRequest(),
    },
};

Map<String, Object?> _extendArgs(
  ({String deck, int newCards, int reviews}) r,
) => <String, Object?>{
  'deck': r.deck,
  'newCards': r.newCards,
  'reviews': r.reviews,
};
({String deck, int newCards, int reviews}) _extendReq(_Args a) => (
  deck: a.str('deck'),
  newCards: a.optInt('newCards') ?? 0,
  reviews: a.optInt('reviews') ?? 0,
);

Map<String, Object?> _lapisArgs(SrsLegacyLapisRequest r) => <String, Object?>{
  'source': r.source,
  'notes': r.notes,
  'deck': r.deck,
};
SrsLegacyLapisRequest _lapisReq(_Args a) => (
  source: a.str('source'),
  notes: a.raw('notes') == null ? null : a.strings('notes'),
  deck: a.optStr('deck'),
);

Map<String, Object?> _createNoteArgs(SrsCreateNoteRequest r) =>
    <String, Object?>{
      'type': r.type,
      'fields': r.fields,
      'deck': r.deck,
      'tags': r.tags,
      'source': r.source?.toJson(),
      'guid': r.guid,
      'createdAt': r.createdAt,
    };
SrsCreateNoteRequest _createNoteReq(_Args a) => (
  type: a.str('type'),
  fields: a.optStrMap('fields') ?? const <String, String>{},
  deck: a.optStr('deck'),
  tags: a.strings('tags'),
  source: SrsSourceRef.fromJson(a.raw('source')),
  guid: a.optStr('guid'),
  createdAt: a.optInt('createdAt'),
);

Map<String, Object?> _updateNoteArgs(SrsUpdateNoteRequest r) =>
    <String, Object?>{'note': r.note, 'fields': r.fields, 'tags': r.tags};
SrsUpdateNoteRequest _updateNoteReq(_Args a) => (
  note: a.str('note'),
  fields: a.optStrMap('fields'),
  tags: a.raw('tags') == null ? null : a.strings('tags'),
);

Map<String, Object?> _suspendArgs(({String card, bool value}) r) =>
    <String, Object?>{'card': r.card, 'value': r.value};
({String card, bool value}) _suspendReq(_Args a) =>
    (card: a.str('card'), value: a.flag('value'));

Map<String, Object?> _buryArgs(({String card, int? day}) r) =>
    <String, Object?>{'card': r.card, 'day': r.day};
({String card, int? day}) _buryReq(_Args a) =>
    (card: a.str('card'), day: a.optInt('day'));

Map<String, Object?> _flagArgs(({String card, int flag}) r) =>
    <String, Object?>{'card': r.card, 'flag': r.flag};
({String card, int flag}) _flagReq(_Args a) =>
    (card: a.str('card'), flag: a.integer('flag'));

Map<String, Object?> _moveArgs(({String card, String deck}) r) =>
    <String, Object?>{'card': r.card, 'deck': r.deck};
({String card, String deck}) _moveReq(_Args a) =>
    (card: a.str('card'), deck: a.str('deck'));

Map<String, Object?> _editFieldsArgs(SrsEditFieldsRequest r) =>
    <String, Object?>{
      'kind': r.kind.wire,
      'id': r.id,
      'values': r.values,
      'machine': r.machine,
    };
SrsEditFieldsRequest _editFieldsReq(_Args a) => (
  kind: a.kind('kind'),
  id: a.str('id'),
  values: a.map('values'),
  machine: a.flag('machine'),
);

/// 编辑规格（不合形 400）：种类只能是 [kSrsRemoteEntityKinds]。
List<SrsEditSpec> _remoteSpecs(Object? json, String at) {
  final List<SrsEditSpec> specs = SrsRemoteWire.editSpecsFrom(json, at);
  for (final SrsEditSpec x in specs) {
    srsRemoteEntityKind(x.kind.wire);
  }
  return specs;
}

Map<String, Object?> _changesArgs(List<SrsFieldChange> changes) =>
    <String, Object?>{
      'changes': SrsRemoteWire.editSpecs(<SrsEditSpec>[
        for (final SrsFieldChange c in changes)
          SrsEditSpec(c.kind, c.entityId, c.key, c.value),
      ]),
    };
List<SrsFieldChange> _changesReq(_Args a) => <SrsFieldChange>[
  for (final SrsEditSpec x in _remoteSpecs(a.raw('changes'), 'changes'))
    SrsFieldChange(x.kind, x.entityId, x.key, x.value),
];

Map<String, Object?> _revertArgs(SrsEditUndo undo) => <String, Object?>{
  'undo': undo.toJson(),
};
SrsEditUndo _revertReq(_Args a) {
  final SrsEditUndo undo = SrsEditUndo.fromJson(a.raw('undo'));
  for (final SrsEditUndoItem x in undo.items) {
    srsRemoteEntityKind(x.kind.wire);
  }
  return undo;
}

Map<String, Object?> _specsArgs(List<SrsEditSpec> specs) => <String, Object?>{
  'specs': SrsRemoteWire.editSpecs(specs),
};

/// 带了非空的 `records`（旧客户端可能带一个空表）一律 400：身份记录远程不开。
List<SrsEditSpec> _specsReq(_Args a) {
  if (a.raw('records') case final Object records
      when records is! List || records.isNotEmpty) {
    _badRequest();
  }
  return _remoteSpecs(a.raw('specs'), 'specs');
}

// ---------------------------------------------------------------- 回包

Object? _noRes(void _) => null;
void _nullFrom(Object? _) {}

/// 本来就是 JSON 值（字符串 / 整数 / 布尔 / 它们的表）的结果原样搬。
Object? _asIs(Object? v) => v;

/// 解码要用牌组树的操作没有不带树的解码器（[SrsCollectionOp.decodeResult] 走 `inTree`）。
Never _treeOnly(Object? _) =>
    throw InvariantError('SrsCollectionOp: this result decodes in a deck tree');

String? _receiptFrom(Object? json) =>
    json == null ? null : SrsRemoteWire.stringFrom(json);

bool _boolFrom(Object? json) =>
    json is bool ? json : throw const SrsRemoteWireError('result');

List<String>? _optStringsFrom(Object? json) =>
    json == null ? null : SrsRemoteWire.stringsFrom(json);

List<double>? _optDoublesFrom(Object? json) => json == null
    ? null
    : <double>[
        for (final Object? v in json as List<Object?>) (v! as num).toDouble(),
      ];

Map<String, double>? _optDoubleMapFrom(Object? json) => json == null
    ? null
    : <String, double>{
        for (final MapEntry<String, Object?> e
            in (json as Map<String, Object?>).entries)
          e.key: (e.value! as num).toDouble(),
      };

Object? _viewsRes(List<SrsKernelView> views) => <Object?>[
  for (final SrsKernelView v in views) SrsRemoteWire.kernelView(v),
];

Object? _typeRefsRes(List<SrsRemoteTypeRef> refs) => <Object?>[
  for (final SrsRemoteTypeRef r in refs) SrsRemoteWire.typeRef(r),
];

Object? _summariesRes(List<SrsDeckSummary> all) => <Object?>[
  for (final SrsDeckSummary d in all) SrsRemoteWire.summary(d),
];

Object? _summaryRes(SrsDeckSummary? d) =>
    d == null ? null : SrsRemoteWire.summary(d);

Object? _studyRes(SrsStudyState? s) =>
    s == null ? null : SrsRemoteWire.study(s);

Object? _cardRowRes(SrsCardCacheRow? r) => r?.toJson();

Object? _cardRowsRes(List<SrsCardCacheRow> rows) => <Object?>[
  for (final SrsCardCacheRow r in rows) r.toJson(),
];

Object? _cardDetailRes(SrsRemoteCardDetail? d) => d == null
    ? null
    : <String, Object?>{
        'card': d.card.toJson(),
        'note': SrsRemoteWire.kernelView(d.note),
        'type': SrsRemoteWire.typeRef(d.type),
        'tpl': d.templateId,
        'deckName': d.deckName,
      };

Object? _renderedRes(SrsRenderedCard? r) =>
    r == null ? null : SrsRemoteWire.rendered(r);

Object? _historyRes(SrsCardHistory h) => h.toWire();

Object? _historyEntriesRes(List<SrsHistoryEntry> entries) => <Object?>[
  for (final SrsHistoryEntry e in entries) e.toJson(),
];

Object? _answerRes(SrsAnswerOutcome out) => <String, Object?>{
  'log': out.log.toJson(),
  'study': _studyRes(out.study),
};

Object? _logsRes(List<SrsReviewLog> logs) => <Object?>[
  for (final SrsReviewLog l in logs) l.toJson(),
];

Object? _extendRes(({int newCards, int reviews}) total) => <String, Object?>{
  'n': total.newCards,
  'r': total.reviews,
};

Object? _editsRes(List<SrsFieldEdit> edits) => <Object?>[
  for (final SrsFieldEdit e in edits) e.toJson(),
];

Object? _optEditsRes(List<SrsFieldEdit>? edits) =>
    edits == null ? null : _editsRes(edits);

List<SrsFieldEdit>? _optEditsFrom(Object? json) =>
    json == null ? null : SrsRemoteWire.editsFrom(json);

Object? _undoRes(SrsEditUndo undo) => undo.toJson();
SrsEditUndo _undoFrom(Object? json) =>
    _J.guard('result', () => SrsEditUndo.fromJson(json));

Object? _undoResultRes(SrsEditUndoResult r) => r.toJson();
SrsEditUndoResult _undoResultFrom(Object? json) {
  // 本地历史的容错解析会把坏回包读成空结果；撤销栈需要明确的写入结果才能消费凭据。
  final Map<String, Object?> data = _J.map(json, 'result');
  final int reverted = _J.integer(data['reverted'], 'result.reverted');
  final List<Object?> kept = _J.list(data['kept'], 'result.kept');
  final SrsEditUndoResult result = _J.guard(
    'result',
    () => SrsEditUndoResult.fromJson(data),
  );
  if (reverted < 0 || result.kept.length != kept.length) _J.bad('result');
  return result;
}
