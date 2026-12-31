/// 复习会话可达的复习库能力（复习页、笔记编辑、牌组设置、浏览、换笔记类型、修改历史）。
///
/// 两个实现：本机的 [SrsDbStore]，和把每次调用转发到互联主机的远程库（app 的 `SrsRemoteStore`，
/// docs/specs/2026-11-01-srs-remote-review-design.md）。复习会话里的页面与流程参数类型写的是本接口，所以
/// 「远程复习时这个功能在不在」由编译器回答：页面用了接口之外的成员编译不过，接口里加了成员而某个实现没跟上
/// 也编译不过。库管理（导入导出、同步、备份、身份 / 绑定、笔记类型结构编辑、统计）不在这里——那些页面拿的是
/// [SrsDbStore]，只在本机库上开。
///
/// 要过线的能力在 [SrsCollectionOp]（srs_collection_ops.dart）里登记线格式；这里只定能力本身。
library;

import 'dart:async' show FutureOr;
import 'dart:math' show min;

import 'package:fushi_core/fushi_core.dart' show SrsCardCacheRow;
import 'package:fushi_srs/fushi_srs.dart';
import 'package:meta/meta.dart' show visibleForTesting;

import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_edit_history.dart' show SrsHistoryEntry;
import 'package:fushi_engine/srs/srs_note_type_store.dart'
    show SrsNoteTypeChangePreview;
import 'package:fushi_engine/srs/srs_rwkv_scheduling.dart';
import 'package:fushi_engine/srs/srs_trash.dart';

abstract interface class SrsCollection {
  // ---------------------------------------------------------------- 身份与状态

  String get profileUid;

  /// 集合里根上内置实体的规范 ID。
  String get defaultDeckId;
  String get lapisNoteTypeId;
  String get fushiCardNoteTypeId;

  /// 逐项对应的规范 ID（别名归一）。
  Future<List<String>> canonicalIds(List<String> ids);

  /// 库的修订号、内容指纹、牌组树标签：页面按它们判断手里的数据还新不新。
  int get revision;
  String get contentFingerprint;
  String get deckTreeKey;
  bool get isClosed;

  /// 在本机算的展示（记忆曲线、算法默认参数）用的排程内核。
  FsrsEngine get engine;

  /// 这个库上的 RWKV 排程（远程库上恒 null：RWKV 在主机上跑）。
  SrsRwkvScheduling? get rwkv;

  /// 缓存行的变化代号与「自某代以来变了哪些」；答不了时 null（调用方整份重读）。
  int get cacheGeneration;
  ({Set<String> notes, Set<String> cards})? cacheChangesSince(int generation);

  /// 这个库在同步集合里的设备 ID（修改历史据此标出「本机」）。
  String? get sync2Device;

  /// 复习时钟。
  (int, SrsTimeSource) now();

  /// 库自己发的类型化变更流。
  Stream<SrsStoreChange> get changes;

  /// 让库去认不经它写入的变化（远程库上是空操作：变化随每个回包来）。
  void checkForChanges({
    SrsChangeOrigin unattributed = SrsChangeOrigin.external,
  });

  /// 把几次读写并成一个独占区（远程库上各操作在主机上各自独占）。
  Future<T> runExclusive<T>(Future<T> Function() body);

  bool instantActiveFor(SrsDeckTree tree, String deckId);

  // ---------------------------------------------------------------- 读

  Future<SrsDayContext> dayContext();
  Future<SrsDeckTree> deckTree();
  Future<List<SrsDeckSummary>> deckSummaries();
  Future<Set<String>> limitUnitLegacyDecks();
  Future<SrsTodayReviewSummary> todayReviewSummary();
  Future<SrsDueCosts> dueCost();
  Future<SrsDeckSummary?> deckSummary(String deckId);
  Future<SrsStudyState?> studyState(
    String deckId, {
    Set<String> exclude = const <String>{},
    SrsCustomStudy? custom,
  });
  Future<String?> nextCard(
    String deckId, {
    Set<String> exclude = const <String>{},
    SrsCustomStudy? custom,
  });
  Future<SrsCardCacheRow?> cardRow(String cardId);
  Future<List<SrsCardCacheRow>> cardRows(Iterable<String> cardIds);
  Future<List<SrsCardCacheRow>> cardsOfNote(String noteId);
  Future<SrsCardDetail?> cardDetail(String cardId);
  Future<SrsRenderedCard?> renderCard(
    String cardId, {
    SrsCardDetail? detail,
    SrsCardTtsOptions tts = const SrsCardTtsOptions(),
  });
  Future<SrsAnswerPreview> preview(String cardId);
  Future<SrsNoteView?> note(String id);

  /// 一块笔记的物化视图（全部字段正文 + 全部修改记录；含已删除的，不存在的 ID 映射到 null，按块内顺序）。
  /// 只收一块（[SrsNoteIdChunk]，至多 [kSrsNoteViewsMax] 个 ID）：视图每条几十 KB（字段正文与它的整段修改历史），一次
  /// 收齐任意大的选区就是几 GB（BUG-6013）。成批的读者走 [SrsNoteViewChunks.forEachNoteViews]（一次只持有一块），只要
  /// 类型 / 标签 / 删除 / 创建时刻的走 [noteStates]。
  Future<Map<String, SrsNoteView?>> notes(SrsNoteIdChunk chunk);

  /// 一组笔记的类型 / 标签 / 删除时刻 / 创建时刻（[SrsNoteState]），不读字段正文与修改记录：与 [notes] 里同一条
  /// 笔记的同名项逐值相同，不存在的 ID 不出现（[notes] 映射到 null 的那些）。ID 数不设上限（每条几十字节）。
  Future<Map<String, SrsNoteState>> noteStates(Iterable<String> ids);

  /// 删除了、内容还在的笔记（srs_trash.dart），最近删除的在前。[ids] 给了就只看其中的（至多 [kSrsNoteViewsMax] 个）。
  Future<SrsTrashPage> trash({List<String>? ids, int? limit, int offset = 0});
  Future<SrsNoteTypeView?> noteType(String id);
  Future<Map<String, SrsNoteTypeView?>> noteTypesById(Iterable<String> ids);
  Future<List<SrsNoteTypeView>> noteTypes();
  Future<SrsCardHistory> history(String cardId);
  Future<SrsEntityEdits> entityEdits(SrsEntityKind kind, String id);
  Future<Map<String, String>> expandFields(
    Map<String, String> fields, {
    bool dropMissing = false,
  });
  Future<List<(SrsEntityKind, String, SrsRegister)>> syncConflicts({
    ({SrsEntityKind kind, String id})? entity,
  });
  Future<Set<String>?> instantDueCardIds();

  /// 按 RWKV-Instant 排队的复习卡此刻的 RWKV 回忆率（卡 id → R，打不了分的不在表里），整表打分。RWKV 用不了（没装配 /
  /// 没就绪 / 远程主机不认这个操作）时 null，调用方照旧用 FSRS。浏览页不调它（BUG-5999：保持率由浏览内核按需、按
  /// 钥匙缓存地要，见 `SrsDbStore.browseCommand`）；留着给还在用它取浏览上下文的旧版远程客户端。
  Future<Map<String, double>?> instantRecallNow();

  /// 按 RWKV-Instant 排队的复习卡 [cardId] 在 [atMs] 各个时刻（不早于它上次作答，模型状态是作答之后的）的 RWKV
  /// 回忆率，与 [atMs] 同序：浏览检查器「历史」页的保持率曲线。这张卡不按 RWKV 排队、RWKV 用不了、远程主机不认
  /// 这个操作、或有时刻打不了分时 null，调用方照旧画 FSRS 曲线。
  Future<List<double>?> instantRecallAt(String cardId, List<int> atMs);

  /// 浏览会话命令（[op] 只能是内核目录里标了浏览会话的）。
  Future<SrsSync2Result> browseCommand(
    SrsKernelOp op, [
    Map<String, Object?> args = const <String, Object?>{},
  ]);

  /// 用某个笔记类型的活着的笔记 ID；[limit] 给了就只取前几条。
  Future<List<String>> noteIdsOfType(String noteTypeId, {int? limit});

  /// 这些笔记的（共同）当前类型；不是同一个类型、或有不存在的笔记时抛 [ArgumentError]（与 Anki 一样一次只换一种
  /// 源类型）。只读每条笔记的类型，不物化笔记（BUG-5940：以前读整批笔记视图，远程复习时还整批过线）。
  Future<SrsNoteTypeView> sourceTypeOf(List<String> noteIds);

  /// 换笔记类型的预览（不写库）：只有卡片计数（会接走 / 丢掉几张卡），只取决于模板映射，与字段映射无关
  /// （BUG-5940：预演不物化笔记）。
  Future<SrsNoteTypeChangePreview> previewNoteTypeChange({
    required List<String> noteIds,
    required String targetTypeId,
    required Map<String, String?> templateMap,
  });

  /// [kind] / [entityId] 的全部修改，新的在前。
  Future<List<SrsHistoryEntry>> editHistory(
    SrsEntityKind kind,
    String entityId,
  );

  /// 设备 ID → 设备名。
  Future<Map<String, String>> sync2DeviceNames();

  // ---------------------------------------------------------------- 写

  Future<SrsAnswerOutcome> answerAndStudy(
    String cardId,
    int rating, {
    int durationMs = 0,
    int? questionMs,
    String? studyDeckId,
    SrsCustomStudy? custom,
  });

  /// [requestId] 仅远程调用使用，同一撤销步骤在回包不明时沿用同一请求，见 [revertEdits]。
  Future<bool> undo(String cardId, String logId, {String? requestId});

  /// 批量撤销日志 `(cardId, logId)`；返回撤不了的条数（那条已不是该卡最后一条有效日志）。
  Future<int> undoLogs(List<(String, String)> targets);

  /// 返回本次写入的重置日志 ID。未写入（例如非本集合的卡）则为 null。
  Future<String?> resetCard(String cardId);
  Future<List<SrsReviewLog>> resetCards(Iterable<String> cardIds);
  Future<List<SrsReviewLog>> setDueDays(Map<String, int> dueDays);
  Future<int> rescheduleDeck(String deckId);

  /// 「恢复默认参数」：清掉 [deckId] 的参数所有者当前算法的参数组，自动优化的触发基线重置为
  /// 「此刻 + 当前有效复习条数」。
  Future<void> resetDeckParams(String deckId);
  Future<({int newCards, int reviews})> extendTodayLimits(
    String deckId, {
    int newCards = 0,
    int reviews = 0,
  });
  Future<void> setSuspended(String cardId, bool value);
  Future<void> buryUntil(String cardId, int? dayIndex);
  Future<void> setFlag(String cardId, int flag);
  Future<void> moveCard(String cardId, String deckId);

  Future<String> createNote({
    required String noteTypeId,
    required Map<String, String> fieldsById,
    String? deckId,
    List<String> tags = const <String>[],
    SrsSourceRef? source,
    String? guid,
    int? createdAt,
  });
  Future<void> updateNote(
    String noteId, {
    Map<String, String>? fieldsById,
    List<String>? tags,
  });
  Future<void> deleteNote(String noteId);
  Future<void> restoreNote(String noteId);

  Future<void> changeNoteType({
    required List<String> noteIds,
    required String targetTypeId,
    required Map<String, String?> fieldMap,
    required Map<String, String?> templateMap,
  });

  /// 把旧 Lapis 笔记迁到内置 Fushi 卡片；返回迁了几条。
  Future<int> migrateLegacyLapis(
    String sourceTypeId, {
    List<String>? noteIds,
    String? targetDeckId,
  });

  Future<SrsFieldEdit?> editField(
    SrsEntityKind kind,
    String entityId,
    String key,
    Object? value, {
    bool machine = false,
  });
  Future<List<SrsFieldEdit>?> editFields(
    SrsEntityKind kind,
    String entityId,
    Map<String, Object?> values, {
    bool machine = false,
  });
  Future<List<SrsFieldEdit>> editFieldsBatch(List<SrsFieldChange> changes);
  Future<SrsEditUndo> editFieldsUndoable(List<SrsFieldChange> changes);
  Future<SrsEditUndoResult> revertEdits(SrsEditUndo undo, {String? requestId});

  /// 条件写笔记字段：现值不是期望值的笔记被拒，交回被拒的笔记。
  Future<Set<String>> editNoteFieldsIf(
    List<SrsNoteFieldWrite> writes, {
    required bool wholeNote,
  });
  Future<(Set<String>, SrsEditUndo)> editNoteFieldsIfUndoable(
    List<SrsNoteFieldWrite> writes,
  );

  /// 按编辑规格写字段（只改已有实体；建实体走 [createNote] 等有意图的写）。
  Future<List<SrsFieldEdit>> writeEdits(List<SrsEditSpec> specs);
}

/// [SrsCollection.notes] 一次最多物化的笔记数（= 本机一块内核读命令的 ID 数，SQLite IN 列表的上限内）。远程 `notes`
/// 操作按同一上限收请求（srs_collection_ops.dart）。
const int kSrsNoteViewsMax = 500;

/// [SrsCollection.notes] 一次读的一块笔记 ID：1～[kSrsNoteViewsMax] 个，去重、保序。
///
/// 只有两种来法：[SrsNoteIdChunk.split] 把任意多的 ID 切成块，[SrsNoteIdChunk.one] 只要一条。没有「把一整个选区当
/// 一块」的构造，[SrsCollection.notes] 也不收 `Iterable<String>`，所以不分块地一次物化整个选区在类型上写不出来
/// （BUG-6013：以前 notes() 收任意多的 ID，内部分块读却把每块收进同一张表，浏览页全选一万多条就是几 GB）。
final class SrsNoteIdChunk {
  /// 只要一条笔记。
  SrsNoteIdChunk.one(String id) : ids = List<String>.unmodifiable(<String>[id]);

  SrsNoteIdChunk._(List<String> ids) : ids = List<String>.unmodifiable(ids);

  /// 块里的笔记 ID（1～[kSrsNoteViewsMax] 个，互不相同）。
  final List<String> ids;

  /// [ids] 去重保序后每 [size] 个切一块（[size] 取 1～[kSrsNoteViewsMax]，默认取上限；更小的块只给要按自己的
  /// 块大小同步做别的事的调用方）。没有 ID 时是空列表，不出空块。
  static List<SrsNoteIdChunk> split(
    Iterable<String> ids, {
    int size = kSrsNoteViewsMax,
  }) {
    RangeError.checkValueInInterval(size, 1, kSrsNoteViewsMax, 'size');
    final List<String> all = ids.toSet().toList();
    return <SrsNoteIdChunk>[
      for (int at = 0; at < all.length; at += size)
        SrsNoteIdChunk._(all.sublist(at, min(at + size, all.length))),
    ];
  }
}

/// 一条笔记不带正文的几项（[SrsCollection.noteStates]）。本机库从笔记缓存行读：缓存行由内核从同一份物化写入
/// （native/fushi_fsrs/src/store/caches.rs `NoteInfo::of` 取视图的 `nt` / `t` / `da` / `ca`），与 [SrsNoteView] 的同名项
/// 逐值相同；类型是规范 ID。
class SrsNoteState {
  const SrsNoteState({
    required this.noteTypeId,
    required this.tags,
    required this.deletedAt,
    required this.createdAt,
  });

  /// 从一份物化视图取（没有缓存行的笔记，[SrsDbStore.noteStates]）。
  factory SrsNoteState.ofView(SrsNoteView v) => SrsNoteState(
    noteTypeId: v.noteTypeId,
    tags: v.tags,
    deletedAt: v.deletedAt,
    createdAt: v.createdAt,
  );

  final String noteTypeId;
  final List<String> tags;
  final int? deletedAt;
  final int createdAt;
}

/// 成批读笔记视图的唯一入口：按块（[SrsNoteIdChunk.split]，每块一次 [SrsCollection.notes]）交给访问者，一次只持有
/// 一块。本机库与远程库共用（远程库上每块一次 `notes` 往返）。
extension SrsNoteViewChunks on SrsCollection {
  /// [ids]（去重、保序）的视图按块交给 [visit]，块与块之间按输入顺序。[visit] 不应留着整块视图——只留它要的那几项，
  /// 否则又回到整批收齐（BUG-6013）。
  Future<void> forEachNoteViews(
    Iterable<String> ids,
    FutureOr<void> Function(Map<String, SrsNoteView?> chunk) visit,
  ) async {
    for (final SrsNoteIdChunk chunk in SrsNoteIdChunk.split(ids)) {
      await visit(await notes(chunk));
    }
  }

  /// 测试专用：把 [ids] 的视图按块读齐成一张表（去重、保序）。产品代码不许整批收齐（BUG-6013），所以只给测试
  /// （analyzer 的 `invalid_use_of_visible_for_testing_member` 拦住 lib 里的调用）。
  @visibleForTesting
  Future<Map<String, SrsNoteView?>> notesForTesting(
    Iterable<String> ids,
  ) async {
    final Map<String, SrsNoteView?> out = <String, SrsNoteView?>{};
    await forEachNoteViews(ids, out.addAll);
    return out;
  }
}
