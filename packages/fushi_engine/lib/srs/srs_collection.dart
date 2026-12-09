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

import 'package:fushi_core/fushi_core.dart' show SrsCardCacheRow;
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_edit_history.dart' show SrsHistoryEntry;
import 'package:fushi_engine/srs/srs_note_type_store.dart'
    show SrsNoteTypeChangePreview;
import 'package:fushi_engine/srs/srs_rwkv_scheduling.dart';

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
  Future<Map<String, SrsNoteView?>> notes(Iterable<String> ids);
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

  /// 按 RWKV-Instant 排队的复习卡此刻的 RWKV 回忆率（卡 id → R，打不了分的不在表里）：浏览页的保持率列与统计页的
  /// 可提取度同一来源。RWKV 用不了（没装配 / 没就绪 / 远程主机不认这个操作）时 null，调用方照旧用 FSRS。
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
  Future<bool> undo(String cardId, String logId);

  /// 批量撤销日志 `(cardId, logId)`；返回撤不了的条数（那条已不是该卡最后一条有效日志）。
  Future<int> undoLogs(List<(String, String)> targets);
  Future<void> resetCard(String cardId);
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
  Future<SrsEditUndoResult> revertEdits(SrsEditUndo undo);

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
