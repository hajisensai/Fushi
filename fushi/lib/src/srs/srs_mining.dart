/// 挖词目标「Fushi SRS」（计划 PR3a）：制卡时把卡写进内置复习，而不是发往 Anki。
///
/// - [SrsMiner]（引擎 `package:fushi_engine/srs/srs_miner.dart`）：一次制卡落进 [SrsDbStore]。字段渲染与 Anki 三个后端是同一套
///   [AnkiNoteComposer]（`renderMediaPayload` → `buildMinedFields`），映射固定用
///   Lapis 的默认映射，按 [srsLapisFieldId] 换成 SRS 的 fieldId；媒体（单词音频、
///   句子音频、截图 / 封面、词典图片）存进 [SrsMediaStore]，字段里的引用换成存储后的
///   内容哈希文件名。查重用 SRS 的词状态（词形 + 读音，同形异读不算重复）。
/// - [SrsMiningAnkiRepository]：`ankiRepositoryProvider` 装饰链最外层。只有复习模块
///   开着且目标是「Fushi 复习」时才包这一层（见 anki_view_model.dart），模块关着时链上
///   根本没有它。
///
/// 「后台制卡」（[SrsMiningAnkiRepository] 的 `backgroundMining`，反馈 Rl00Di264R）：制卡请求
/// 用待发队列同一套冻结 / 还原（[ForwardedMinePayloadBuilder] → [withMaterializedMiningContext]）
/// 搬进进程级串行队列，入队即回 [MineOutcome.queued]，随后在后台依次写进复习；后台结果
/// （失败 / 重复 / 音频缺失）经 [SrsBackgroundMineReporter] 交给装配处提示。
library;

import 'dart:async';
import 'dart:convert';

import 'package:fushi_engine/srs/srs_unavailable.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_new_card_positions.dart';
import 'package:fushi_engine/sync/forwarded_mine_payload.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:fushi/src/anki/delegating_anki_repository.dart';
import 'package:fushi/src/anki/forwarded_mine_codec.dart';
import 'package:fushi/src/mining/serial_job_queue.dart';
import 'package:fushi/src/srs/srs_generation_kind.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:fushi/src/anki/mining_chain.dart' show MiningChainLicense;

/// 打开 SRS 制卡所需的 store + 媒体目录（模块关着 / 打开失败时为 null）。
///
/// 库在换代途中（要迁移 / 别的窗口在迁移 / 上次迁移失败 / 有没迁移的旧库，[isSrsGenerationBlocked]）时**不吞成
/// null**，原样抛出那个异常：制卡要据它告诉用户去复习页完成升级，而不是笼统的「复习不可用」（BUG-5085）。
typedef SrsMinerResolver = Future<SrsMiner?> Function();

/// 打开一条 SRS 笔记的编辑页（导航器不可用时返回 false）。
typedef SrsNoteOpener = Future<bool> Function(String noteId);

/// 复习笔记的**写入**由谁执行（BUG-5542）。
///
/// 制卡链上的读（查重、同词反查、读字段、落点解析）一律在本进程的库上做；写（新建、覆写、改字段、删除）交给它。
/// 主进程（复习库的唯一写者，Primary）用 [LocalSrsNoteWriter] 直接写；只读打开复习库的辅助进程（Android `:popup`
/// 查词窗、第二块屏面板，Secondary）用转交主进程的实现（`srs_write_relay.dart` 的 `RelaySrsNoteWriter`，拍板 D10
/// 「弹窗里的制卡转交主进程」）——在这些进程里直接写，内核报 [SrsCoreReadOnlyException]。
///
/// [miner] 是本进程为这次写入取定的制卡器：转交实现从它读落点（[SrsMiner.destination]）与配置副本
/// （[SrsDbStore.profileUid]），让主进程按同一份配置、同一个落点写。
abstract interface class SrsNoteWriter {
  /// 新建一张卡（[SrsMiner.mine] 的契约：永不抛，失败变成 [MineOutcome]）。
  Future<MineOutcome> mine(
    SrsMiner miner, {
    required AnkiSettings settings,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  });

  /// 覆写现存笔记 [noteId]（[SrsMiner.overwrite] 的契约）。
  Future<MineOutcome> overwrite(
    SrsMiner miner, {
    required String noteId,
    required AnkiSettings settings,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  });

  /// 按字段名改现存笔记 [noteId] 的部分字段（[SrsMiner.writeFieldsByName]：失败抛）。
  Future<void> writeFieldsByName(
    SrsMiner miner,
    String noteId,
    Map<String, String> fields, {
    bool nsfwCover = false,
  });

  /// 删除笔记 [noteId]（[SrsDbStore.deleteNote]：失败抛）。
  Future<void> deleteNote(SrsMiner miner, String noteId);

  /// 记一条查词事件（[recordLookupInStore] 的契约：句柄换卡 UUID、同一事件 ID 只记一次；失败抛）。
  /// 查词事件与制卡写进同一份复习库（[SrsMiner.store]），这样事件里的卡 ID 指的就是那份库里的卡。
  Future<void> recordLookup(
    SrsMiner miner,
    SrsLookupEvent event, {
    int? minedNoteHandle,
  });
}

/// 把查词事件 [event] 记进 [store]（spec 2026-12-11「实现契约 B」）。[minedNoteHandle] 是这次弹窗里收下的那张卡
/// 的制卡回包句柄（[SrsIds.ankiNumericId] 派生；卡落进 Anki 时是 Anki 的笔记 id，这份库里查不到）：换成这条笔记
/// 的第一张卡（按 `clozeOrd`、卡 id 排序，不依赖 [SrsDbStore.cardsOfNote] 的返回顺序）的 UUID 填进
/// [SrsLookupEvent.cardId]；换不出来（不是复习库里的笔记 / 已删）就不关联。
Future<void> recordLookupInStore(
  SrsDbStore store,
  SrsLookupEvent event, {
  int? minedNoteHandle,
}) async {
  String? cardId;
  if (minedNoteHandle != null) {
    final String? noteId = await store.noteIdForAnkiNumericId(minedNoteHandle);
    if (noteId != null) {
      final List<SrsCardCacheRow> cards =
          List<SrsCardCacheRow>.of(await store.cardsOfNote(noteId))..sort(
            (SrsCardCacheRow a, SrsCardCacheRow b) => a.clozeOrd != b.clozeOrd
                ? a.clozeOrd.compareTo(b.clozeOrd)
                : a.id.compareTo(b.id),
          );
      if (cards.isNotEmpty) cardId = cards.first.id;
    }
  }
  await store.recordLookup(cardId == null ? event : event.withCardId(cardId));
}

/// 在本进程的库上直接写（主进程）。
final class LocalSrsNoteWriter implements SrsNoteWriter {
  const LocalSrsNoteWriter();

  @override
  Future<MineOutcome> mine(
    SrsMiner miner, {
    required AnkiSettings settings,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) => miner.mine(
    settings: settings,
    rawPayloadJson: rawPayloadJson,
    context: context,
  );

  @override
  Future<MineOutcome> overwrite(
    SrsMiner miner, {
    required String noteId,
    required AnkiSettings settings,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) => miner.overwrite(
    noteId: noteId,
    settings: settings,
    rawPayloadJson: rawPayloadJson,
    context: context,
  );

  @override
  Future<void> writeFieldsByName(
    SrsMiner miner,
    String noteId,
    Map<String, String> fields, {
    bool nsfwCover = false,
  }) => miner.writeFieldsByName(noteId, fields, nsfwCover: nsfwCover);

  @override
  Future<void> deleteNote(SrsMiner miner, String noteId) =>
      miner.store.deleteNote(noteId);

  @override
  Future<void> recordLookup(
    SrsMiner miner,
    SrsLookupEvent event, {
    int? minedNoteHandle,
  }) =>
      recordLookupInStore(miner.store, event, minedNoteHandle: minedNoteHandle);
}

/// 一张后台制卡写完（或没写成）后的结果：[expression] 是提示用的词条（取不到用句子），
/// [outcome] 是那次写入的真实结果（成功 / 重复 / 失败）。
///
/// [addAnyway]：结果是重复时非空——用同一份冻结载荷、拍上「允许重复」再排一次后台写入
/// （提示上的「仍要添加」，用户 2026-11-22 重设计）。闭包持有冻结的媒体字节，提示消失即释放。
typedef SrsBackgroundMineReporter =
    void Function(
      String expression,
      MineOutcome outcome, {
      Future<void> Function()? addAnyway,
    });

/// `ankiRepositoryProvider` 装饰链里的 SRS 层（见文件头）。挖词目标 = Fushi 复习时
/// 制卡链路上**会写卡或依赖 Anki 连接**的操作一律走复习，不再碰 Anki：
///
/// - 制卡 / 查重 / 覆写 / 同词反查 / 读字段 / 打开笔记 / 已删复核：走 SRS。笔记的
///   整数句柄 = [SrsIds.ankiNumericId]（与 AnkiConnect 兼容端点同一个派生）。
/// - 「回到出处改卡」：先在复习里找带这个出处的笔记；复习里没有才交给 Anki——出处
///   链接可能来自切换前制进 Anki 的卡，那张卡本来就在 Anki 里。
/// - 新卡按词频重排：走复习（[listNewCards] / [setNewCardPositions] 读写卡片的
///   新卡位置，见 [SrsDbStore.newCardsInDeck]），只有手动重排。复习不需要制卡后自动重排：
///   牌组「新卡顺序 = 按词频」时出卡直接按卡上的词频名次排；手动重排写的位置用于
///   「新卡顺序 = 按位置」的牌组，以及按词频时没有名次的卡。
/// - Anki 专属能力（建笔记类型 / 牌组、改模板样式、媒体去重、同步片段模板探测）：
///   在此模式下关闭（能力位为 false / 明确报不可用），设置页对应入口已隐藏。
/// - 只读写本机偏好的设置读写（loadSettings / saveSettings / updateSettings /
///   readSettingsJson）照旧委托：标签、允许重复等共用设置就存在那里。
/// - fetchConfiguration：照旧委托（只读 Anki 的牌组 / 笔记类型清单，不写任何东西；
///   刷新入口在此模式下已隐藏）。
class SrsMiningAnkiRepository extends DelegatingAnkiRepository {
  SrsMiningAnkiRepository({
    // 只能经 `buildMiningChain` 构造（[MiningChainLicense]）。
    required MiningChainLicense license,
    required super.inner,
    required SrsMinerResolver miner,
    SrsNoteOpener? openNote,
    bool Function()? backgroundMining,
    SrsBackgroundMineReporter? onBackgroundOutcome,
    ForwardedMinePayloadBuilder? payloadBuilder,
    SrsNoteWriter writer = const LocalSrsNoteWriter(),
  }) : _miner = miner,
       _writer = writer,
       _openNote = openNote,
       _backgroundMining = backgroundMining,
       _onBackgroundOutcome = onBackgroundOutcome,
       _payloadBuilder = payloadBuilder ?? ForwardedMinePayloadBuilder();

  final SrsMinerResolver _miner;
  final Object _backgroundKey = Object();

  /// 作品会话与复习落点会在取媒体期间变化，须在交接时固定制卡器。
  /// 同时保留解析失败的分类，沿原写入路径报告，不重复探测或改投其它库。
  Future<bool> captureMiningTarget(Map<Object, Object> options) async {
    options[_backgroundKey] = _backgroundMining?.call() ?? false;
    final target = await _minerForWrite();
    options[this] = target;
    return target.miner != null;
  }

  ({SrsMiner? miner, MineOutcome? failure})? get _frozenTarget =>
      AnkiMiningSettings.forLayer(this)
          as ({SrsMiner? miner, MineOutcome? failure})?;

  final SrsNoteOpener? _openNote;

  /// 写入的执行方（见 [SrsNoteWriter]）：主进程本地写，只读的辅助进程转交主进程。
  final SrsNoteWriter _writer;

  /// 「后台制卡」开关，每次制卡现读（改完立即生效，不必重建装饰链）。null = 恒同步
  /// （互联主机替对端制卡、浏览器扩展：对端要的是确定的结果，不能回「已入队」）。
  final bool Function()? _backgroundMining;

  /// 后台写入的结果出口（装配处弹提示）。成功同样回调：音频缺失要提示。
  final SrsBackgroundMineReporter? _onBackgroundOutcome;

  /// 冻结请求：与待发队列 / 互联转发同一个打包器（媒体全读成字节）。
  final ForwardedMinePayloadBuilder _payloadBuilder;

  /// 后台写入队列：进程级（provider 重建会换掉仓库实例，已入队的卡不能跟着丢、
  /// 也不能两条队列并发写同一个库），串行、永不毒化（[SerialJobQueue]）。
  static SerialJobQueue _backgroundQueue = SerialJobQueue();

  /// 测试用：直接拿到后台队列（在它前面插一个挂起的任务，验证「入队即返回」）。
  @visibleForTesting
  static SerialJobQueue get debugBackgroundQueue => _backgroundQueue;

  /// 测试用：等已入队的后台写入全部结束。
  @visibleForTesting
  static Future<void> debugBackgroundIdle() => _backgroundQueue.enqueue<void>(
    () async {},
    buildFailure: (Object error, StackTrace stack) {},
  );

  /// 测试用：换一条新的后台队列（上一个用例挂住的任务不串到下一个）。
  @visibleForTesting
  static void debugResetBackgroundQueue() {
    _backgroundQueue = SerialJobQueue();
  }

  static const String _unavailable = 'Fushi review is not available.';

  /// 一定要写 / 读复习的操作用：复习不可用抛 [SrsUnavailableException]（运行期状态，不是编程错误）；库在换代途中原样抛那个代际异常
  /// （[isSrsGenerationBlocked]），调用方看得到真正的原因。
  Future<SrsMiner> _requireMiner() async {
    final SrsMiner? miner = await _miner();
    if (miner == null) throw const SrsUnavailableException(_unavailable);
    return miner;
  }

  /// 「问不到就当没有」的探测用（查重、同词反查、读字段、打开笔记、已删复核）：库在换代途中与复习不可用同一个
  /// 答案（null → 不重复 / 没有 / 打不开），与之前的契约一致——这些是每次查词都跑的探测，不是用户要的那次写入；
  /// 原因由真正的制卡（[mineEntry] / [updateMinedNote]）报给用户。
  Future<SrsMiner?> _probeMiner() async {
    final frozen = _frozenTarget;
    if (frozen != null) return frozen.miner;
    try {
      return await _miner();
    } on Object catch (e) {
      if (isSrsGenerationBlocked(e)) return null;
      rethrow;
    }
  }

  /// 制卡 / 覆写用：复习不可用回 [_unavailable]；库在换代途中回带分类码的失败
  /// （[srsGenerationMineFailure]，提示据码说「去复习页完成升级」等）。
  Future<({SrsMiner? miner, MineOutcome? failure})> _minerForWrite() async {
    final frozen = _frozenTarget;
    if (frozen != null) return frozen;
    try {
      final SrsMiner? miner = await _miner();
      return miner == null
          ? (miner: null, failure: MineOutcome.failure(_unavailable))
          : (miner: miner, failure: null);
    } on Object catch (e, stack) {
      if (!isSrsGenerationBlocked(e)) rethrow;
      return (miner: null, failure: srsGenerationMineFailure(e, stack));
    }
  }

  /// 复习笔记的句柄：收藏是 [AnkiNoteHandle.fushiReviewCollection]，id 是笔记 UUID 的数字
  /// 哈希（[SrsIds.ankiNumericId]，跨库不撞）。
  static AnkiNoteHandle _handleOf(String srsNoteId) => AnkiNoteHandle(
    collection: AnkiNoteHandle.fushiReviewCollection,
    noteId: SrsIds.ankiNumericId(srsNoteId),
  );

  /// 句柄 → 现存 SRS 笔记 id（不存在 / 已删 / 复习不可用为 null）。句柄不是复习发的
  /// （Anki 的笔记、收藏不明的旧数据）抛 [AnkiNoteCollectionMismatch]：数字哈希与 Anki 的
  /// note id 同值域，不能拿别处的 id 来查复习（拍板台 pr5240a）。
  Future<String?> _noteIdOf(SrsMiner miner, AnkiNoteHandle handle) async {
    BaseAnkiRepository.requireNoteCollection(
      handle,
      AnkiNoteHandle.fushiReviewCollection,
    );
    final String? id = await miner.store.noteIdForAnkiNumericId(handle.noteId);
    if (id == null) return null;
    final SrsNoteView? note = await miner.store.note(id);
    return note == null || note.deletedAt != null ? null : id;
  }

  /// 落复习的卡用复习笔记类型自己的映射，不读 Anki 设置里的（反馈 fvCxyVxE9l：挖到复习的
  /// 用户被问「Anki 笔记类型没映射句子音频」）。
  ///
  /// 写进现存笔记（[into]）时按**那条笔记自己的类型**答，与 [updateMinedNote] /
  /// [prepareSourceNoteFields] 的渲染同一套解析——它的类型可以不是当前落点的类型（换过
  /// 落点类型、覆写范围「全部」命中旧类型的卡），按落点答会让原卡的句子音频被写空。
  /// 出处笔记不在复习里（切换前制进 Anki 的卡）时由 [inner] 答，答案自带它落在 Anki。
  ///
  /// 复习不可用 / 库在换代途中 / 要写的笔记读不到 = 无法判定（null），原因由真正的写入
  /// （[mineEntry] / [updateMinedNote] / 出处改卡）报给用户。
  @override
  Future<MiningFieldMappings?> effectiveFieldMappings({
    MiningRequestOverrides? overrides,
    ExistingNoteTarget? into,
  }) async {
    final SrsMiner? miner = await _probeMiner();
    if (miner == null) return null;
    // 设置卡型也改映射（与 [mineEntry] 渲染同一份设置）。
    final AnkiSettings settings = await inner.loadSettings();
    final Map<String, String>? byField;
    switch (into) {
      case null:
        byField = await miner.effectiveFieldMappings(settings, overrides);
      case ExistingNoteById(:final AnkiNoteHandle note):
        final String? id =
            note.collection == AnkiNoteHandle.fushiReviewCollection
            ? await _noteIdOf(miner, note)
            : null;
        byField = id == null
            ? null
            : await miner.fieldMappingsOfNote(id, settings, overrides);
      case ExistingNoteBySource(:final String sourceId):
        // 只认出处在哪、不建笔记句柄（[readSourceNote] 的句柄要算 Anki 数字 id，那一步走原生
        // 哈希，不能落在下面这个兜底子句之下）。
        final _ReviewSourceMatch? review;
        final AnkiSourceNote? elsewhere;
        try {
          review = await _reviewSourceMatch(sourceId);
          elsewhere = review == null
              ? await inner.readSourceNote(sourceId)
              : null;
        } on Object catch (e) {
          // 出处读不到（Anki 没开、对端离线 / 回失败、复习暂不可用、出处身份不唯一都是
          // Exception——后者是 [AnkiSourceNoteException]；后端不支持是 readSourceNote 约定的
          // UnsupportedError）：这里只是取媒体前的预判，出处改卡自己会再读一次并把原因报给
          // 用户（留草稿）。别的错误照抛。
          if (e is! Exception && e is! UnsupportedError) {
            rethrow;
          }
          return null;
        }
        if (review == null && elsewhere != null) {
          return inner.effectiveFieldMappings(overrides: overrides, into: into);
        }
        byField = review == null
            ? null
            : await miner.fieldMappingsOfNote(review.id, settings, overrides);
    }
    return byField == null
        ? null
        : MiningFieldMappings(store: MiningCardStore.review, byField: byField);
  }

  // ------------------------------------------------------------ 制卡 / 查重

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    final (:SrsMiner? miner, :MineOutcome? failure) = await _minerForWrite();
    if (miner == null) return failure!;
    final bool? background =
        AnkiMiningSettings.forLayer(_backgroundKey) as bool?;
    if (background ?? _backgroundMining?.call() ?? false) {
      return _enqueueBackground(miner, rawPayloadJson, context);
    }
    return _mineNow(miner, rawPayloadJson, context);
  }

  Future<MineOutcome> _mineNow(
    SrsMiner miner,
    String rawPayloadJson,
    AnkiMiningContext context,
  ) async {
    final MineOutcome outcome = await _writer.mine(
      miner,
      settings: await inner.loadSettings(),
      rawPayloadJson: rawPayloadJson,
      context: context,
    );
    return outcome;
  }

  /// 后台制卡：冻结 → 入队 → 立即回 [MineOutcome.queued]。
  ///
  /// 冻结必须在返回前完成（与待发队列同一条约束）：调用方在 [mineEntry] 返回后就清理
  /// 临时封面 / 句子音频。冻结失败不假装入队，原样报失败。制卡器在入队这一刻取定：
  /// 卡落进点「制卡」时那份配置的复习，排队期间切 Profile 不改道。
  ///
  /// 后台那一步与同步制卡是同一个 [SrsMiner.mine]（查重、落点解析、首字段为空拒建都在
  /// 那里），只是结果改由 [_onBackgroundOutcome] 交出去——连续挖同一个词时第二张在
  /// 后台被判重复，同样会被提示，而不是静默丢掉。
  Future<MineOutcome> _enqueueBackground(
    SrsMiner miner,
    String rawPayloadJson,
    AnkiMiningContext context,
  ) async {
    final ForwardedMinePayload payload;
    final String deckName;
    try {
      payload = await _payloadBuilder.build(
        rawPayloadJson: rawPayloadJson,
        context: context,
      );
      deckName = await miner.destinationDeckName(rawPayloadJson);
    } catch (e, stack) {
      return MineOutcome.failure(
        'Fushi review: could not queue the card: $e',
        error: e,
        stackTrace: stack,
      );
    }
    final String expression = _displayExpression(rawPayloadJson, context);
    return MineOutcome.queued(
      deckName: deckName,
      landed: _runBackground(miner, payload, expression, allowDuplicate: false),
    );
  }

  /// 把冻结好的 [payload] 排进后台写入队列，结果交 [_onBackgroundOutcome]。
  /// [allowDuplicate]：「仍要添加」那次重排——载荷拍上允许重复的标记再写。
  ///
  /// 返回这次写入的结局（[MineOutcome.queued] 的 `landed`，永不抛：写入失败也是一个 [MineOutcome]）。
  Future<MineOutcome> _runBackground(
    SrsMiner miner,
    ForwardedMinePayload payload,
    String expression, {
    required bool allowDuplicate,
  }) {
    final Future<MineOutcome> landed = _backgroundQueue.enqueue<MineOutcome>(
      () => withMaterializedMiningContext<MineOutcome>(
        payload,
        (String raw, AnkiMiningContext ctx) => _mineNow(
          miner,
          allowDuplicate ? withAllowDuplicateJson(raw) : raw,
          ctx,
        ),
      ),
      buildFailure: (Object e, StackTrace stack) =>
          MineOutcome.failure('Fushi review: $e', error: e, stackTrace: stack),
    );
    unawaited(
      // 结果出口（提示）自身抛的异常不在这里吞：照常进 zone 的未处理错误（错误日志）。
      landed.then((MineOutcome outcome) {
        _onBackgroundOutcome?.call(
          expression,
          outcome,
          addAnyway: outcome.result == MineResult.duplicate
              ? () async => _runBackground(
                  miner,
                  payload,
                  expression,
                  allowDuplicate: true,
                )
              : null,
        );
      }),
    );
    return landed;
  }

  /// 给制卡载荷 JSON 拍上「允许重复」（[AnkiMiningPayload.allowDuplicateKey]，与应用内桥
  /// 的 [AnkiMiningPayload.withAllowDuplicate] 同一个键）。载荷不是 JSON 对象时原样返回：
  /// 写入那一步会按载荷解析失败报出来。
  @visibleForTesting
  static String withAllowDuplicateJson(String rawPayloadJson) {
    final Object? json;
    try {
      json = jsonDecode(rawPayloadJson);
    } on FormatException {
      return rawPayloadJson;
    }
    if (json is! Map) return rawPayloadJson;
    return jsonEncode(<Object?, Object?>{
      ...json,
      AnkiMiningPayload.allowDuplicateKey: true,
    });
  }

  /// 提示用的词条：取 fields 的 expression，取不到用句子（与待发队列列表同口径）。
  static String _displayExpression(
    String rawPayloadJson,
    AnkiMiningContext context,
  ) {
    try {
      final Object? json = jsonDecode(rawPayloadJson);
      if (json is Map) {
        final String expression = (json['expression'] as String?)?.trim() ?? '';
        if (expression.isNotEmpty) return expression;
      }
    } on FormatException {
      // 载荷坏了：后台那一步会按「载荷解析失败」报出来，这里只取句子。
    }
    return context.sentence.trim();
  }

  @override
  Future<bool> isDuplicate(String expression, String reading) async {
    final SrsMiner? miner = await _probeMiner();
    return miner != null && await miner.isDuplicate(expression, reading);
  }

  @override
  Future<String?> miningTargetDeckName(
    MiningRequestOverrides? overrides,
  ) async => (await _probeMiner())?.targetDeckName(overrides?.deckName);

  /// 复习库按**词**（词形 + 读音）认卡，不分笔记类型 / 牌组：制卡方案按钮
  /// （拍板台 b1JDe8McbS）问的也是「这个词进没进复习」，与一键「+」同一个答案，不能转给
  /// 里层的 Anki（那是另一个后端）。
  @override
  Future<bool> isDuplicateFor(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) => isDuplicate(expression, reading);

  @override
  Future<List<MinedNoteRef>> findMatchingNotesFor(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) => findMatchingNotes(expression, reading);

  /// 本层的查重答案来自本机复习库，不经网络，每次都算「问到了」；不能沿用委派默认
  /// 转给里层的 Anki——那是另一个后端的答案。离线缓存作用域同理不属于本层。
  @override
  Future<bool?> probeDuplicate(String expression, String reading) =>
      isDuplicate(expression, reading);

  @override
  Future<String?> minedCacheScope() async => null;

  @override
  Future<List<String>?> listMinedFirstFields() async => null;

  // ------------------------------------------------------------ 覆写 / 反查

  @override
  Future<MineOutcome> updateMinedNote({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    final (:SrsMiner? miner, :MineOutcome? failure) = await _minerForWrite();
    if (miner == null) return failure!;
    final String? id;
    try {
      id = await _noteIdOf(miner, note);
    } on AnkiNoteCollectionMismatch catch (mismatch) {
      return BaseAnkiRepository.noteCollectionChangedOutcome(mismatch);
    }
    if (id == null) {
      return MineOutcome.failure(
        'Fushi review: the card to overwrite no longer exists.',
      );
    }
    try {
      // 出处身份跟着原卡走（与 Anki 覆写同口径）：覆写换了句子位置，sourceId 不变。
      context = await contextForExistingSourceNote(
        note,
        context,
        existingFields: await miner.fieldsByName(id),
      );
    } catch (e, stack) {
      return MineOutcome.failure(
        'Fushi review: $e',
        error: e,
        stackTrace: stack,
      );
    }
    return _writer.overwrite(
      miner,
      noteId: id,
      settings: await inner.loadSettings(),
      rawPayloadJson: rawPayloadJson,
      context: context,
    );
  }

  /// 「覆写范围 = 全部」时返回这个词最新的一条复习笔记；「仅最近一张」恒 null。
  @override
  Future<AnkiNoteHandle?> findOverwriteTargetNote(
    String expression,
    String reading,
  ) async {
    final AnkiSettings settings = await inner.loadSettings();
    if (settings.overwriteScope != AnkiOverwriteScope.all) return null;
    final SrsMiner? miner = await _probeMiner();
    if (miner == null) return null;
    final List<SrsNoteCacheRow> notes = await miner.matchingNotes(
      expression,
      reading,
    );
    return notes.isEmpty ? null : _handleOf(notes.first.id);
  }

  /// 新建的在前（句柄是哈希、大小不代表新旧，顺序以创建时间为准）。
  @override
  Future<List<MinedNoteRef>> findMatchingNotes(
    String expression,
    String reading,
  ) async {
    final SrsMiner? miner = await _probeMiner();
    if (miner == null) return const <MinedNoteRef>[];
    return <MinedNoteRef>[
      for (final SrsNoteCacheRow n in await miner.matchingNotes(
        expression,
        reading,
      ))
        MinedNoteRef(
          note: _handleOf(n.id),
          preview: BaseAnkiRepository.previewFromFieldValue(n.sortField),
        ),
    ];
  }

  @override
  Future<Map<String, String>?> noteFields(AnkiNoteHandle note) async {
    final SrsMiner? miner = await _probeMiner();
    if (miner == null || !_isReviewHandle(note)) return null;
    final String? id = await _noteIdOf(miner, note);
    return id == null ? null : miner.fieldsByName(id);
  }

  /// 复习卡按**它自己的**笔记类型覆写（[SrsMiner.overwrite]），覆写字段选择也按它记。
  @override
  Future<String?> overwriteNoteTypeName(AnkiNoteHandle note) async {
    final SrsMiner? miner = await _probeMiner();
    if (miner == null || !_isReviewHandle(note)) return null;
    final String? id = await _noteIdOf(miner, note);
    return id == null ? null : miner.noteTypeNameOf(id);
  }

  /// 复习是本机库，能回读：用户在复习里删掉的卡下次查词就变回「可制卡」。
  @override
  bool get canVerifyExistingCards => true;

  @override
  bool get switchesAppPerNote => false;

  @override
  Future<bool> forgetMinedCard(String expression) async => false;

  /// 反馈 JNyykxvuY9：删复习笔记走 `SrsDbStore.deleteNote`（Rust 核心记一条删除
  /// 操作，经复习同步 v2 成为墓碑传到各设备），不是物理删行。
  @override
  bool get canDeleteMinedNotes => true;

  @override
  Future<bool> deleteMinedNote(AnkiNoteHandle note) async {
    final SrsMiner miner = await _requireMiner();
    final String? id = await _noteIdOf(miner, note);
    if (id == null) return false;
    await _writer.deleteNote(miner, id);
    return true;
  }

  /// 拍板 b3m0LAqu-p：换主释义。读写都按字段名、走复习自己的写入口（[_writer]：换代 /
  /// 转发由它处理），不经里层的 Anki。
  @override
  bool get canSwapMainDefinition => true;

  @override
  Future<MainDefinitionSwap> swapMainDefinition({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required String dictionary,
    required void Function(MainDefinitionSwap pending) onWriting,
  }) async {
    final SrsMiner miner = await _requireMiner();
    final AnkiSettings settings = await inner.loadSettings();
    return runMainDefinitionSwap(
      onWriting: onWriting,
      note: note,
      request: MainDefinitionRequest.parse(rawPayloadJson, dictionary),
      render: (MainDefinitionRequest request) async =>
          miner.renderMainDefinition(
            noteId: await _requireNoteId(miner, note),
            settings: settings,
            request: request,
          ),
      read: (AnkiNoteHandle n) => _reviewFields(miner, n),
      write: (AnkiNoteHandle n, Map<String, String> fields) =>
          _writeReviewFields(miner, n, fields),
    );
  }

  @override
  Future<void> undoMainDefinitionSwap(MainDefinitionSwap swap) async {
    final SrsMiner miner = await _requireMiner();
    return runMainDefinitionUndo(
      swap: swap,
      read: (AnkiNoteHandle n) => _reviewFields(miner, n),
      write: (AnkiNoteHandle n, Map<String, String> fields) =>
          _writeReviewFields(miner, n, fields),
    );
  }

  @override
  bool get canUndoOverwrite => true;

  @override
  Future<Map<String, String>?> readMinedNoteFields(AnkiNoteHandle note) async =>
      _reviewFields(await _requireMiner(), note);

  @override
  Future<void> writeMinedNoteFields(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) async => _writeReviewFields(await _requireMiner(), note, fields);

  /// 复习笔记自己读写，不转给里层的 Anki（委派基类把下面两个转进里层）。
  @override
  Future<MinedNoteOverwrite?> editMinedNoteFields(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) => runMinedNoteFieldEdit(
    note: note,
    fields: fields,
    read: readMinedNoteFields,
    write: writeMinedNoteFields,
  );

  @override
  Future<MinedNoteMeta?> minedNoteMeta(AnkiNoteHandle note) async {
    final SrsMiner miner = await _requireMiner();
    final String? id = await _noteIdOf(miner, note);
    return id == null ? null : miner.noteMeta(id);
  }

  Future<String> _requireNoteId(SrsMiner miner, AnkiNoteHandle note) async =>
      await _noteIdOf(miner, note) ??
      (throw const MainDefinitionSwapException(
        MainDefinitionSwapFailure.noteGone,
      ));

  Future<Map<String, String>?> _reviewFields(
    SrsMiner miner,
    AnkiNoteHandle note,
  ) async {
    final String? id = await _noteIdOf(miner, note);
    return id == null ? null : miner.fieldsByName(id);
  }

  Future<void> _writeReviewFields(
    SrsMiner miner,
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) async => _writer.writeFieldsByName(
    miner,
    await _requireNoteId(miner, note),
    fields,
  );

  /// 只返回明确已不在复习里的句柄（复习不可用时返回空集：不知道 ≠ 已删；不是复习发的
  /// 句柄不复核）。
  @override
  Future<Set<AnkiNoteHandle>> findDeletedNotes(
    Set<AnkiNoteHandle> notes,
  ) async {
    final SrsMiner? miner = await _probeMiner();
    if (miner == null) return const <AnkiNoteHandle>{};
    return <AnkiNoteHandle>{
      for (final AnkiNoteHandle handle in notes)
        if (_isReviewHandle(handle) && await _noteIdOf(miner, handle) == null)
          handle,
    };
  }

  static bool _isReviewHandle(AnkiNoteHandle note) =>
      note.collection == AnkiNoteHandle.fushiReviewCollection;

  // ------------------------------------------------------------ 打开笔记

  /// BUG-3790：笔记住在 Fushi 复习里，界面不能再说「Anki」。
  @override
  MinedNoteHome get minedNoteHome => MinedNoteHome.fushiReview;

  /// 打开走装配处注入的复习笔记打开器；没注入就打不开。
  @override
  bool get canOpenMinedNote => _openNote != null;

  @override
  Future<bool> openNoteInAnki(AnkiNoteHandle note) async {
    final SrsNoteOpener? open = _openNote;
    final SrsMiner? miner = await _probeMiner();
    if (open == null || miner == null || !_isReviewHandle(note)) return false;
    final String? id = await _noteIdOf(miner, note);
    return id != null && await open(id);
  }

  /// 打开这个词**最新**的一条复习笔记（基类按句柄取最大，对哈希句柄不成立）。
  @override
  Future<AnkiOpenWordOutcome> openWordInAnki(
    String expression,
    String reading,
  ) async {
    if (expression.isEmpty) return AnkiOpenWordOutcome.failed;
    final SrsNoteOpener? open = _openNote;
    final SrsMiner? miner = await _probeMiner();
    if (open == null || miner == null) return AnkiOpenWordOutcome.failed;
    final List<SrsNoteCacheRow> notes = await miner.matchingNotes(
      expression,
      reading,
    );
    if (notes.isEmpty) return AnkiOpenWordOutcome.noMatch;
    return await open(notes.first.id)
        ? AnkiOpenWordOutcome.opened
        : AnkiOpenWordOutcome.failed;
  }

  // ------------------------------------------------------------ 回到出处改卡

  /// 复习里的出处笔记总能读写（复习里没有时再问 Anki）。
  @override
  bool get supportsSourceNotes => true;

  /// 复习里带这个出处的笔记优先（句柄带 [_ReviewSourceNoteLocation]）；复习里没有才问
  /// [inner]（切换前制进 Anki 的卡，句柄带 inner 定的位置：本机 Anki 或已配对设备）。
  @override
  Future<AnkiSourceNote?> readSourceNote(String sourceId) async {
    final _ReviewSourceMatch? match = await _reviewSourceMatch(sourceId);
    if (match == null) return inner.readSourceNote(sourceId);
    return AnkiSourceNote(
      sourceId: sourceId,
      note: _handleOf(match.id),
      fields: match.fields,
      location: _ReviewSourceNoteLocation(match.id),
    );
  }

  /// 复习里唯一带 [sourceId] 出处链接的笔记（复习笔记 id + 按字段名的字段）；复习里没有为
  /// null，不止一条抛 [StateError]（[readSourceNote] 的约定）。
  Future<_ReviewSourceMatch?> _reviewSourceMatch(String sourceId) async {
    CardSourceLink.validateSourceId(sourceId);
    final SrsMiner miner = await _requireMiner();
    final Map<String, Map<String, String>> matches =
        <String, Map<String, String>>{};
    for (final String id in await miner.sourceNoteCandidates(sourceId)) {
      final Map<String, String>? fields = await miner.fieldsByName(id);
      if (fields == null) continue;
      final bool carries = fields.values.any(
        (String f) => CardSourceLink.fromHtml(
          f,
        ).any((CardSourceLink l) => l.sourceId == sourceId),
      );
      if (carries) matches[id] = fields;
    }
    if (matches.isEmpty) return null;
    if (matches.length != 1) {
      throw const AnkiSourceNoteException('Card source identity is not unique');
    }
    final MapEntry<String, Map<String, String>> match = matches.entries.single;
    return (id: match.key, fields: match.value);
  }

  /// 句柄不带位置（从 wire / 草稿解出：主机重启或仓库重建后收到转发来的请求）时读一次定下
  /// 位置。返回带位置的句柄（比对基准仍是 [original] 的字段与句柄）和这次读到的快照——后者
  /// 给写前比对直接复用，不再重读。
  Future<(AnkiSourceNote located, AnkiSourceNote? fresh)> _locate(
    AnkiSourceNote original,
  ) async {
    if (original.location != null) return (original, null);
    final AnkiSourceNote? fresh = await readSourceNote(original.sourceId);
    if (fresh == null || !original.note.isRefoundAs(fresh.note)) {
      throw const AnkiSourceNoteException('Source note identity changed');
    }
    final AnkiSourceNoteLocation? at = fresh.location;
    return (at == null ? original : original.locatedAt(at), fresh);
  }

  /// 写到 [original] 读到的位置（句柄自带，见 [AnkiSourceNoteLocation]），不看本仓库别的
  /// 读取：原卡在 Anki / 已配对设备时交给 [inner]（由它自己做写前比对）；在复习里时乐观并发
  /// 检查同 Anki（写前重读比对、写后复核），重读换了位置就不写。
  @override
  Future<void> patchSourceNote({
    required AnkiSourceNote original,
    required Map<String, String> fields,
    bool nsfwCover = false,
  }) async {
    if (fields.isEmpty) return;
    final (AnkiSourceNote located, AnkiSourceNote? fresh) = await _locate(
      original,
    );
    final AnkiSourceNoteLocation? at = located.location;
    if (at is! _ReviewSourceNoteLocation) {
      return inner.patchSourceNote(
        original: located,
        fields: fields,
        nsfwCover: nsfwCover,
      );
    }
    final String srsId = at.noteId;
    final AnkiSourceNote? current =
        fresh ?? await readSourceNote(original.sourceId);
    _requireReviewNote(current, srsId);
    if (current == null || !original.note.isRefoundAs(current.note)) {
      throw const AnkiSourceNoteException('Source note identity changed');
    }
    for (final String field in fields.keys) {
      if (!original.fields.containsKey(field) ||
          !current.fields.containsKey(field) ||
          current.fields[field] != original.fields[field]) {
        throw AnkiSourceNoteException('Source note field changed: $field');
      }
    }
    await _writer.writeFieldsByName(
      await _requireMiner(),
      srsId,
      fields,
      nsfwCover: nsfwCover,
    );
    final AnkiSourceNote? verified = await readSourceNote(original.sourceId);
    _requireReviewNote(verified, srsId);
    if (verified == null || !verified.note.sameNoteAs(current.note)) {
      throw const AnkiSourceNoteException(
        'Source note identity changed after writing',
      );
    }
    for (final MapEntry<String, String> entry in fields.entries) {
      if (verified.fields[entry.key] != entry.value) {
        throw AnkiSourceNoteException(
          'Source note field changed after writing: ${entry.key}',
        );
      }
    }
  }

  /// 重读的快照必须还是复习里同一条笔记：位置变了（复习里没了、改由 Anki 回答，或换了一条）
  /// 就不写，绝不把写入改投到别处。
  static void _requireReviewNote(AnkiSourceNote? note, String srsId) {
    if (note == null) return;
    final AnkiSourceNoteLocation? at = note.location;
    if (at is! _ReviewSourceNoteLocation || at.noteId != srsId) {
      throw const AnkiSourceNoteException('Source note location changed');
    }
  }

  /// 出处在复习里时按那条笔记自己的类型渲染（媒体进复习的媒体库）；否则交给 [inner]。
  @override
  Future<Map<String, String>> prepareSourceNoteFields({
    required AnkiSourceNote original,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    final (AnkiSourceNote located, AnkiSourceNote? _) = await _locate(original);
    final AnkiSourceNoteLocation? at = located.location;
    if (at is! _ReviewSourceNoteLocation) {
      return inner.prepareSourceNoteFields(
        original: located,
        rawPayloadJson: rawPayloadJson,
        context: context,
      );
    }
    return (await _requireMiner()).prepareFieldsFor(
      noteId: at.noteId,
      settings: await inner.loadSettings(),
      rawPayloadJson: rawPayloadJson,
      context: context,
    );
  }

  // ------------------------------------------------------------ Anki 专属：关闭

  @override
  bool get supportsNoteTypeEditing => false;

  @override
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(
    String modelName,
  ) async => null;

  @override
  Future<bool> updateNoteTypeStyling(String modelName, String css) async =>
      false;

  @override
  Future<bool> updateNoteTypeTemplates(
    String modelName,
    List<AnkiCardTemplate> templates,
  ) async => false;

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async =>
      throw UnsupportedError(
        'Creating Anki note types is off while mining into Fushi review.',
      );

  @override
  Future<bool> createDeck(String name) async => throw UnsupportedError(
    'Creating Anki decks is off while mining into Fushi review.',
  );

  /// 复习卡面不是 Anki 模板，这条判据无从判定：null = 保持用户偏好。
  @override
  Future<bool?> rendersSynchronizedClip() async => null;

  @override
  bool get supportsMediaMaintenance => false;

  @override
  Future<bool> probeMediaMaintenance() async => false;

  @override
  Future<AnkiMediaDedupReport?> runMediaDedup({
    bool dryRun = false,
    Future<void> Function(Map<String, dynamic> entry)? onJournal,
    AnkiMediaDedupOnProgress? onProgress,
    bool Function()? shouldCancel,
  }) async => null;

  // ------------------------------------------------------------ 新卡按词频重排

  @override
  bool get supportsDeckReposition => true;

  /// 重排写的是本机复习库（[SrsDbStore]），没有「连着的那一端此刻能不能写」这回事：
  /// 恒为 true。**必须与 [supportsDeckReposition] 成对覆盖**——基类
  /// [DelegatingAnkiRepository] 把探测委派给 inner（Anki 后端），不覆盖就会拿
  /// AnkiConnect / AnkiDroid 的能力来判复习，复习下重排被误判为不支持（BUG-4122）。
  @override
  Future<bool> probeDeckReposition() async => true;

  /// 复习出卡按牌组「新卡顺序」直接读卡上的词频名次，刚挖的卡立刻就在对的位置：不需要
  /// 制卡后改写新卡位置（那样每挖一个词都要同步一批位置修改记录）。
  @override
  bool get supportsAutoReposition => false;

  /// [deckName]（复习牌组全名，含子牌组）里的新卡，形状对齐 AnkiConnect `cardsInfo`：
  /// 整数 id = [SrsIds.ankiNumericId]，`due` = 此刻的出卡位置（从没排过的卡是临时编号，
  /// `hasStoredPosition` 为 false），`fields` 只给重排取 rank 用的三种角色（见
  /// [srsRepositionRoleFields]）。
  @override
  Future<List<AnkiCardInfo>> listNewCards(String deckName) async {
    final SrsMiner miner = await _requireMiner();
    final Map<String, String> Function(SrsNoteTypeView type) mappingOf =
        await miner.miningFieldMappingLookup();
    final List<SrsNewCardEntry> entries = await miner.store.newCardsInDeck(
      deckName,
      fieldsOf: (SrsNoteTypeView type) =>
          srsRepositionRoleFields(type, mappingOf(type)),
    );
    return <AnkiCardInfo>[
      for (final SrsNewCardEntry e in entries)
        AnkiCardInfo(
          cardId: SrsIds.ankiNumericId(e.card.id),
          noteId: SrsIds.ankiNumericId(e.noteId),
          ord: e.ord,
          due: e.position,
          hasStoredPosition: e.card.newPosition != null,
          type: 0,
          queue: e.card.suspended ? -1 : 0,
          modelName: e.noteType.name,
          deckName: deckName,
          fields: e.fields,
        ),
    ];
  }

  /// 写回前重校验只要 id：只读卡片缓存的 ID 列，不读笔记、不物化。
  @override
  Future<Set<int>> newCardIdsIn(String deckName) async {
    final SrsMiner miner = await _requireMiner();
    return <int>{
      for (final String id in await miner.store.newCardIdsInDeck(deckName))
        SrsIds.ankiNumericId(id),
    };
  }

  /// 复习的新卡位置只是排序键、每改一张就是一条要同步的修改记录：只移动必须移动的卡
  /// （[srsMinimalMovePositions]），不像 Anki 那样每次连续重编 1..N。
  @override
  List<int> assignNewCardPositions(List<AnkiCardInfo> ordered) =>
      srsMinimalMovePositions(<int?>[
        for (final AnkiCardInfo c in ordered)
          c.hasStoredPosition ? c.due : null,
      ]);

  /// 写回新卡位置。此刻已不是新卡（学过了 / 删了）或找不到的卡记进 failures、不写。
  @override
  Future<AnkiCardDueWriteResult> setNewCardPositions(
    List<AnkiCardDueUpdate> updates,
  ) async {
    if (updates.isEmpty) {
      return const AnkiCardDueWriteResult(
        written: 0,
        failures: <int, String>{},
      );
    }
    final SrsMiner miner = await _requireMiner();
    final Map<String, int> positions = <String, int>{};
    final Map<String, int> handleOf = <String, int>{};
    final Map<int, String> failures = <int, String>{};
    final List<String?> ids = await miner.store.cardIdsForAnkiNumericIds(<int>[
      for (final AnkiCardDueUpdate u in updates) u.cardId,
    ]);
    for (int i = 0; i < updates.length; i++) {
      final AnkiCardDueUpdate u = updates[i];
      final String? id = ids[i];
      if (id == null) {
        failures[u.cardId] = 'card not found in Fushi review';
        continue;
      }
      positions[id] = u.due;
      handleOf[id] = u.cardId;
    }
    final Set<String> accepted = await miner.store.setNewCardPositions(
      positions,
    );
    for (final String id in positions.keys) {
      if (!accepted.contains(id)) {
        failures[handleOf[id]!] = 'card is no longer new';
      }
    }
    return AnkiCardDueWriteResult(written: accepted.length, failures: failures);
  }
}

/// 重排取 rank 用的字段（Lapis 字段名 → 字段 ID，表达式一定在内、没有对应字段时是 null）：按笔记类型**实际制卡用的映射**（[mapping]，fieldId →
/// 制卡占位符）找出表达式 / 读音 / 词频序三种角色落在哪个字段，以 Lapis 字段名
/// （`Expression` / `ExpressionReading` / `FreqSort`）交出去。`resolveNoteFieldRoles`
/// 的 Lapis 兜底按这些名字认，于是内置类型改过字段名、自建类型字段叫「正面 / 单词」
/// 都能认出词形，而不是落到「第一个字段」或整批判无词频。表达式没有映射时退到
/// 类型的词形字段，再退到第一个字段。
Map<String, String?> srsRepositionRoleFields(
  SrsNoteTypeView noteType,
  Map<String, String> mapping,
) {
  String? byToken(String token) {
    for (final SrsFieldDef f in noteType.fields) {
      if ((mapping[f.id] ?? '').contains(token)) return f.id;
    }
    return null;
  }

  final String? reading = byToken('{reading}');
  final String? rank = byToken('{frequency-harmonic-rank}');
  return <String, String?>{
    'Expression':
        byToken('{expression}') ??
        noteType.effectiveTermFieldId ??
        noteType.fields.firstOrNull?.id,
    'ExpressionReading': ?reading,
    'FreqSort': ?rank,
  };
}

/// 出处笔记读自本机复习库里的 [noteId] 那条（[AnkiSourceNote.location]）：在本机，没有对端。
class _ReviewSourceNoteLocation extends AnkiSourceNoteLocation {
  const _ReviewSourceNoteLocation(this.noteId);

  /// 复习笔记 id。
  final String noteId;
}

/// 复习里带某个出处的那条笔记：复习笔记 id 与按字段名的字段。
typedef _ReviewSourceMatch = ({String id, Map<String, String> fields});
