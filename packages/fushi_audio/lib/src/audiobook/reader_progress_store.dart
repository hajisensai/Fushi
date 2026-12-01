import 'dart:async';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';

import 'reader_position_model.dart';

/// `reader_positions` 的唯一写者（单一进度仓，BUG-5655）。
///
/// 这张表的写者曾经各写各的：阅读器（小说 / PDF / 漫画）、云同步收尾、互联 client 落地、
/// 本机作互联 host 时对端的 PUT、Kavita（开书对账 / 后台采用 / 标已读未读）、重置进度、
/// 外部阅读器导入、远程书架下载回填。每处自己决定「新旧谁赢」——有的比较后写、有的比
/// 时间戳、有的直接覆盖，时间戳也各取各的（现在 / 来源时刻 / 旧行 +1）。阅读器开着时
/// 别的写者落进来，关书 flush 又按会话里没动过的位置盖回去。
///
/// 现在所有写入都是一份 [ReaderProgressWrite] 交给 [commit]，读当前行、裁决、写入在同一
/// 个事务里完成，裁决规则只在本文件（[_decide]、[arbitrateSessionWrite]、
/// [reconcileSessionLanding]）。写入 API（`FushiDatabase.upsertReaderPosition*`、表对象、
/// companion）在本文件之外一处都不许碰——analyzer 规则
/// `fushi_reader_position_single_writer`（`packages/fushi_lints`）在全 app 作用域里守着。
///
/// 同一个数据库只有一个实例（[ReaderProgressStore.new] 按库复用），[landings] 才能把每次
/// 落地广播给同进程里所有订阅者（阅读器会话据此判断要不要跟到外部落地的位置）。
final class ReaderProgressStore {
  /// [db] 的进度仓（同一个库恒为同一个实例）。
  factory ReaderProgressStore(FushiDatabase db) =>
      _byDatabase[db] ??= ReaderProgressStore._(db);

  ReaderProgressStore._(this._db);

  static final Expando<ReaderProgressStore> _byDatabase =
      Expando<ReaderProgressStore>('ReaderProgressStore');

  final FushiDatabase _db;

  final StreamController<ReaderProgressLanding> _landings =
      StreamController<ReaderProgressLanding>.broadcast(sync: false);

  /// 经本仓落地的每一次写入（写进去了才发；被裁决挡下的不发）。
  Stream<ReaderProgressLanding> get landings => _landings.stream;

  Future<ReaderPosition?> findByBookUid(String bookUid) async {
    final ReaderPositionRow? row = await _db.getReaderPosition(bookUid);
    return row == null ? null : readerPositionOfRow(row);
  }

  /// 全部阅读位置按 bookUid 建表（书架列书一次取完，替代每本一查的 N+1）。
  Future<Map<String, ReaderPosition>> findAllByBookUid() async {
    final List<ReaderPositionRow> rows = await _db.getAllReaderPositions();
    return <String, ReaderPosition>{
      for (final ReaderPositionRow row in rows)
        row.bookUid: readerPositionOfRow(row),
    };
  }

  /// 提交一次写入：在一个事务里读当前行、按 [write] 的来源裁决、需要时写入，并在写入
  /// 成功的同一个事务里跑 [alongside]（与位置必须一起落或一起不落的附带写入，例如
  /// 漫画的章级进度，BUG-5358）。[alongside] 抛错时位置一并回滚。
  Future<ReaderProgressOutcome> commit(
    ReaderProgressWrite write, {
    Future<void> Function()? alongside,
  }) => _commit(write, alongside: alongside, origin: null);

  /// 为一个阅读器会话开写口。[opened] 是会话开书时读到的那一行（没有行传 null）。
  /// [onExternalLanding]：别的写者落到本书的位置（会话自己的写入不算），会话据
  /// [ReaderProgressSession.reconcile] 决定要不要跟过去。用完调
  /// [ReaderProgressSession.close]。
  ReaderProgressSession openSession(
    String bookUid, {
    required ReaderPosition? opened,
    void Function(ReaderPosition landed)? onExternalLanding,
  }) => ReaderProgressSession._(
    this,
    bookUid,
    ReaderProgressMark.of(opened),
    onExternalLanding,
  );

  Future<ReaderProgressOutcome> _commit(
    ReaderProgressWrite write, {
    required Future<void> Function()? alongside,
    required ReaderProgressSession? origin,
  }) async {
    final ReaderProgressOutcome outcome = await _db
        .transaction<ReaderProgressOutcome>(() async {
          final ReaderPositionRow? current = await _db.getReaderPosition(
            write.bookUid,
          );
          final ReaderPositionsCompanion? row = _decide(write, current);
          if (row == null) {
            return ReaderProgressKept(
              current == null ? null : readerPositionOfRow(current),
            );
          }
          await _db.upsertReaderPosition(row);
          if (alongside != null) await alongside();
          final ReaderPositionRow? landed = await _db.getReaderPosition(
            write.bookUid,
          );
          return ReaderProgressWritten(readerPositionOfRow(landed!));
        });
    if (outcome case ReaderProgressWritten(:final ReaderPosition position)) {
      _landings.add(ReaderProgressLanding._(position, origin));
    }
    return outcome;
  }

  /// 裁决：要写就给出整行，不写返回 null。
  ReaderPositionsCompanion? _decide(
    ReaderProgressWrite write,
    ReaderPositionRow? current,
  ) {
    final int currentStamp = current?.updatedAt ?? 0;
    final int stamp;
    switch (write) {
      case LocalProgressWrite(:final bool onlyIfPresent, :final int? atMs):
        if (onlyIfPresent && current == null) return null;
        stamp = _localStamp(currentStamp, atMs);
      case AdoptedProgressWrite(:final ReaderProgressGuard guard):
        switch (guard) {
          case DecidedAgainst(:final int expectedUpdatedAt):
            if (currentStamp != expectedUpdatedAt) return null;
          case SourceNewer():
            if (current != null && currentStamp >= write.sourceStamp) {
              return null;
            }
        }
        stamp = write.raiseAboveLocal && write.sourceStamp <= currentStamp
            ? currentStamp + 1
            : write.sourceStamp;
      case _SessionProgressWrite(:final ReaderProgressMark base):
        final ReaderSessionVerdict verdict = arbitrateSessionWrite(
          base: base,
          current: current == null ? null : readerPositionOfRow(current),
          sectionIndex: write.sectionIndex,
          normCharOffset: write.normCharOffset,
        );
        // aligned：库里已是同一个位置，只差时间戳，不再写一遍。
        if (verdict != ReaderSessionVerdict.keepSession) return null;
        stamp = _localStamp(currentStamp, null);
    }
    return ReaderPositionsCompanion(
      bookUid: Value<String>(write.bookUid),
      sectionIndex: Value<int>(write.sectionIndex),
      normCharOffset: Value<int>(write.normCharOffset),
      charOffset: _charOffsetValue(write, current),
      updatedAt: Value<int>(stamp),
    );
  }

  /// 本机动作的时间戳：现在，且严格新于被替换的那一行（云通道按时间戳三方判定，同毫秒
  /// 会被判成「没变」）。
  static int _localStamp(int currentStamp, int? atMs) {
    final int now = atMs ?? DateTime.now().millisecondsSinceEpoch;
    return now > currentStamp ? now : currentStamp + 1;
  }

  /// 精确锚（char_offset 列）怎么写。
  ///
  /// TODO-1292 / BUG（退出图1重进图2）：char_offset（精确锚）与 norm_char_offset（分数）
  /// 是同一位置的两套坐标，恢复时精确锚优先。[ReaderCharAnchor.unmeasured]（阅读器当帧
  /// 算不出精确偏移：竖排 / ruby caret 失败、有声书 cue 派生位置）的不变量：精确锚绝不能
  /// 比分数陈旧——同 section 且分数未变（只是当帧测不到、位置没动）才保留旧锚；分数变了
  /// 或跨了 section，旧锚已陈旧，置 -1 失效，恢复回退到（始终最新的）分数。
  static Value<int> _charOffsetValue(
    ReaderProgressWrite write,
    ReaderPositionRow? current,
  ) {
    switch (write.charAnchor) {
      case ExactCharAnchor(:final int offset):
        return Value<int>(offset);
      case NoCharAnchor():
        return const Value<int>(-1);
      case UnmeasuredCharAnchor():
        if (current == null ||
            current.sectionIndex != write.sectionIndex ||
            current.normCharOffset != write.normCharOffset) {
          return const Value<int>(-1);
        }
        return const Value<int>.absent();
    }
  }
}

/// 落库行 → 模型。
ReaderPosition readerPositionOfRow(ReaderPositionRow r) => ReaderPosition()
  ..id = r.id
  ..bookUid = r.bookUid
  ..sectionIndex = r.sectionIndex
  ..normCharOffset = r.normCharOffset
  ..charOffset = r.charOffset >= 0 ? r.charOffset : null
  ..updatedAt = r.updatedAt;

/// 一次落地：哪本书落到了哪个位置。[fromSession] 判断是不是某个会话自己写的。
final class ReaderProgressLanding {
  const ReaderProgressLanding._(this.position, this._origin);

  final ReaderPosition position;
  final ReaderProgressSession? _origin;

  bool fromSession(ReaderProgressSession session) =>
      identical(_origin, session);
}

/// 精确锚（char_offset 列）的写法。
sealed class ReaderCharAnchor {
  const ReaderCharAnchor();

  /// 有精确偏移（小说：章内绝对字符偏移；漫画 webtoon：页内千分比；PDF / 双页：0）。
  const factory ReaderCharAnchor.exact(int offset) = ExactCharAnchor;

  /// 这个位置没有精确偏移（来源只有分数 / 页码）：写 -1，旧锚不残留。
  static const ReaderCharAnchor none = NoCharAnchor();

  /// 阅读器当帧测不到精确偏移：位置没动就保留旧锚，动了就失效（见
  /// [ReaderProgressStore._charOffsetValue]）。
  static const ReaderCharAnchor unmeasured = UnmeasuredCharAnchor();
}

final class ExactCharAnchor extends ReaderCharAnchor {
  const ExactCharAnchor(this.offset);
  final int offset;
}

final class NoCharAnchor extends ReaderCharAnchor {
  const NoCharAnchor();
}

final class UnmeasuredCharAnchor extends ReaderCharAnchor {
  const UnmeasuredCharAnchor();
}

/// 交给 [ReaderProgressStore.commit] 的一次写入。来源决定裁决规则。
sealed class ReaderProgressWrite {
  const ReaderProgressWrite({
    required this.bookUid,
    required this.sectionIndex,
    required this.normCharOffset,
    required this.charAnchor,
  });

  final String bookUid;
  final int sectionIndex;
  final int normCharOffset;
  final ReaderCharAnchor charAnchor;
}

/// 本机用户在阅读器之外的动作：重置进度、标已读 / 未读。
///
/// 时间戳 = 现在且严格新于被替换的行（本机最新的用户动作）。[onlyIfPresent]：本来就没有
/// 位置时不凭空造一行（「重置 / 标未读」一本没读过的书，否则它会顶进「最近阅读」）。
final class LocalProgressWrite extends ReaderProgressWrite {
  const LocalProgressWrite({
    required super.bookUid,
    required super.sectionIndex,
    required super.normCharOffset,
    required super.charAnchor,
    this.onlyIfPresent = false,
    this.atMs,
  });

  final bool onlyIfPresent;

  /// 动作发生的时刻（缺省为现在）。
  final int? atMs;
}

/// 从别处带来的位置（云同步、互联、Kavita、外部阅读器导入、远程书架下载）。
///
/// 时间戳是来源上那次进度真实发生的时刻 [sourceStamp]（用「现在」会把书顶到「最近阅读」
/// 最前，并在按时间戳的同步里压过另一台设备之后真实读过的进度）。[raiseAboveLocal]：来源
/// 时刻不晚于本地行时取本地行 +1，只让新行严格新于旧行（Kavita 服务器时刻是分钟级的）。
final class AdoptedProgressWrite extends ReaderProgressWrite {
  const AdoptedProgressWrite({
    required super.bookUid,
    required super.sectionIndex,
    required super.normCharOffset,
    required super.charAnchor,
    required this.sourceStamp,
    required this.guard,
    this.raiseAboveLocal = false,
  });

  final int sourceStamp;
  final ReaderProgressGuard guard;
  final bool raiseAboveLocal;
}

/// 外来位置的落地条件。
sealed class ReaderProgressGuard {
  const ReaderProgressGuard();
}

/// 比较后写入（BUG-3537）：采用的决定是对着时间戳为 [expectedUpdatedAt] 的本地行做的
/// （无行按 0）。决定与写入之间隔着网络，本地行若已被别的写者改写，旧决定作废、放弃
/// 落地，交给下一轮按新的本地事实重判——绝不能用决定时的旧值盖掉。
final class DecidedAgainst extends ReaderProgressGuard {
  const DecidedAgainst(this.expectedUpdatedAt);
  final int expectedUpdatedAt;
}

/// 来源时刻严格新于本地行（或本地没有行）才写：一次性的导入 / 回填，没有基线可比。
final class SourceNewer extends ReaderProgressGuard {
  const SourceNewer();
}

/// 会话写入（只经 [ReaderProgressSession.commit] 产生）。
final class _SessionProgressWrite extends ReaderProgressWrite {
  const _SessionProgressWrite({
    required super.bookUid,
    required super.sectionIndex,
    required super.normCharOffset,
    required super.charAnchor,
    required this.base,
  });

  final ReaderProgressMark base;
}

/// [ReaderProgressStore.commit] 的结果。
sealed class ReaderProgressOutcome {
  const ReaderProgressOutcome();

  bool get written => this is ReaderProgressWritten;
}

/// 写进去了；[position] 是落库后的整行。
final class ReaderProgressWritten extends ReaderProgressOutcome {
  const ReaderProgressWritten(this.position);
  final ReaderPosition position;
}

/// 裁决没让写；[current] 是现行的那一行（没有行为 null）。
final class ReaderProgressKept extends ReaderProgressOutcome {
  const ReaderProgressKept(this.current);
  final ReaderPosition? current;
}

/// 会话最后一次「看见」的库里位置：开书时恢复所用的行、会话自己最后一次写入的行、或
/// 会话最后一次采纳的外部落地。没有行时时间戳为 0、位置为书首。
final class ReaderProgressMark {
  const ReaderProgressMark({
    required this.updatedAt,
    required this.sectionIndex,
    required this.normCharOffset,
  });

  factory ReaderProgressMark.of(ReaderPosition? position) => position == null
      ? const ReaderProgressMark(
          updatedAt: 0,
          sectionIndex: 0,
          normCharOffset: 0,
        )
      : ReaderProgressMark(
          updatedAt: position.updatedAt,
          sectionIndex: position.sectionIndex,
          normCharOffset: position.normCharOffset,
        );

  final int updatedAt;
  final int sectionIndex;
  final int normCharOffset;

  bool samePlace(int section, int normCharOffset) =>
      sectionIndex == section && this.normCharOffset == normCharOffset;
}

/// 会话写入 / 外部落地的裁决结果。
enum ReaderSessionVerdict {
  /// 会话的位置是更新的用户事实：写入（或保持会话，不跟外部）。
  keepSession,

  /// 外部落地是更新的事实：会话的写入作废（或会话跟到外部位置）。
  keepCurrent,

  /// 两边已经是同一个位置（只是时间戳不同）：会话把基线挪到现行行，不写也不跳。
  aligned,
}

/// 会话写入的裁决（与 [reconcileSessionLanding] 同一条规则）。
///
/// - 库里的行仍是会话最后看见的那一行（[base]）：没有别人写过，写。
/// - 别人写过，而会话要写的位置还是它最后看见的位置——会话里用户没动过（例如关书
///   flush 一个打开后没翻过的位置）：外部落地是更新的事实，不写。
/// - 别人写过、会话的位置也动过：用户在本机的移动是最新的动作，写（时间戳严格新于
///   现行行，按时间戳的同步随之把它推出去）。
ReaderSessionVerdict arbitrateSessionWrite({
  required ReaderProgressMark base,
  required ReaderPosition? current,
  required int sectionIndex,
  required int normCharOffset,
}) {
  if ((current?.updatedAt ?? 0) == base.updatedAt) {
    return ReaderSessionVerdict.keepSession;
  }
  if (current != null &&
      current.sectionIndex == sectionIndex &&
      current.normCharOffset == normCharOffset) {
    return ReaderSessionVerdict.aligned;
  }
  return base.samePlace(sectionIndex, normCharOffset)
      ? ReaderSessionVerdict.keepCurrent
      : ReaderSessionVerdict.keepSession;
}

/// 外部落地到达开着的会话时的裁决：会话现在停在 ([sectionIndex], [normCharOffset])。
///
/// 与 [arbitrateSessionWrite] 是同一条规则：会话没动过（还停在 [base]）→ 跟到外部位置；
/// 动过 → 保持会话，它下一次写入会按同一规则胜出；已经同位 → 只挪基线。
ReaderSessionVerdict reconcileSessionLanding({
  required ReaderProgressMark base,
  required ReaderPosition landed,
  required int sectionIndex,
  required int normCharOffset,
}) => arbitrateSessionWrite(
  base: base,
  current: landed,
  sectionIndex: sectionIndex,
  normCharOffset: normCharOffset,
);

/// 一个阅读器会话（小说 / PDF / 漫画阅读器页面各持一个）在进度仓里的写口。
///
/// 会话记着它最后看见的库里位置（[base]）：写入按 [arbitrateSessionWrite] 裁决，外部
/// 落地按 [reconcileSessionLanding] 裁决——会话开着时别的写者（互联、云同步、Kavita）
/// 落进来，没动过的会话不会在关书时把它盖回去，而是跟过去。
final class ReaderProgressSession {
  ReaderProgressSession._(
    this._store,
    this.bookUid,
    this._base,
    void Function(ReaderPosition landed)? onExternalLanding,
  ) {
    if (onExternalLanding != null) {
      _landings = _store.landings
          .where(
            (ReaderProgressLanding l) =>
                l.position.bookUid == bookUid && !l.fromSession(this),
          )
          .listen((ReaderProgressLanding l) => onExternalLanding(l.position));
    }
  }

  final ReaderProgressStore _store;
  final String bookUid;
  ReaderProgressMark _base;
  StreamSubscription<ReaderProgressLanding>? _landings;

  /// 会话结束（页面销毁 / 换书重开）：不再收外部落地。
  Future<void> close() async {
    final StreamSubscription<ReaderProgressLanding>? landings = _landings;
    _landings = null;
    await landings?.cancel();
  }

  /// 会话最后看见的库里位置。
  ReaderProgressMark get base => _base;

  /// 提交会话当前的位置（按 [arbitrateSessionWrite] 裁决）。写进去了基线挪到新行。
  Future<ReaderProgressOutcome> commit({
    required int sectionIndex,
    required int normCharOffset,
    required ReaderCharAnchor charAnchor,
    Future<void> Function()? alongside,
  }) async {
    final ReaderProgressOutcome outcome = await _store._commit(
      _SessionProgressWrite(
        bookUid: bookUid,
        sectionIndex: sectionIndex,
        normCharOffset: normCharOffset,
        charAnchor: charAnchor,
        base: _base,
      ),
      alongside: alongside,
      origin: this,
    );
    // 被挡下时基线不动：会话停的还是它最后看见的位置，之后同一个没动过的位置再写仍会
    // 让位给外部落地；用户真的挪了位置才会胜出。
    if (outcome case ReaderProgressWritten(:final ReaderPosition position)) {
      _base = ReaderProgressMark.of(position);
    }
    return outcome;
  }

  /// 外部落地 [landed] 到达时，会话停在 ([sectionIndex], [normCharOffset])：按同一条规则
  /// 裁决。[ReaderSessionVerdict.aligned] 当场把基线挪到 [landed]；
  /// [ReaderSessionVerdict.keepCurrent] 表示会话应跟到 [landed]——页面真的跳过去了再调
  /// [follow]。页面此刻跳不了（有声书正在跟读、临时浏览）就不调：基线不动，会话没动过的
  /// 位置在下一次写入时仍按同一规则让位给外部落地，不会把它盖回去。
  ReaderSessionVerdict reconcile(
    ReaderPosition landed, {
    required int sectionIndex,
    required int normCharOffset,
  }) {
    final ReaderSessionVerdict verdict = reconcileSessionLanding(
      base: _base,
      landed: landed,
      sectionIndex: sectionIndex,
      normCharOffset: normCharOffset,
    );
    if (verdict == ReaderSessionVerdict.aligned) {
      _base = ReaderProgressMark.of(landed);
    }
    return verdict;
  }

  /// 页面已跟到外部落地的 [landed]：它成为会话最后看见的位置。
  void follow(ReaderPosition landed) => _base = ReaderProgressMark.of(landed);
}
