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
/// 读是**书级进度**（[findByBookUid] / [findAllByBookUid]，单章漫画是章状态的投影）；写只收
/// 文字书 / PDF / 字幕书：漫画的进度唯一真相源是 `manga_chapter_states`（经
/// `MangaProgressStore`），`reader_positions` 的写入口拒收漫画书（v183 L1）。
///
/// 现在所有写入都是一份 [ReaderProgressWrite] 交给 [commit] / [commitAll]，读当前行、裁决、
/// 写入在同一个事务里完成，裁决规则只在本文件（[_decide]、[arbitrateSessionWrite]、
/// [reconcileSessionLanding]），外来时间戳的未来截断（BUG-3367 / BUG-5612）也只在这里做。
/// 写入 API（`FushiDatabase.upsertReaderPosition*`、表对象、companion、manager API、手写
/// SQL）在本文件之外一处都不许碰——analyzer 规则 `fushi_reader_position_single_writer`
/// （`packages/fushi_lints`）在全 app 作用域里守着。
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

  /// 一本书的**书级进度**（[FushiDatabase.getBookPosition]）：文字书 / PDF / 字幕书是
  /// `reader_positions` 那一行；单章漫画是它那一章状态的投影；章节式漫画没有书级位置，
  /// 恒 null（设计 §3.9）。
  Future<ReaderPosition?> findByBookUid(String bookUid) async {
    final BookPosition? position = await _db.getBookPosition(bookUid);
    return position == null ? null : readerPositionOfBookPosition(position);
  }

  /// 全部书级进度按 bookUid 建表（书架列书一次取完，替代每本一查的 N+1；口径同
  /// [findByBookUid]）。
  Future<Map<String, ReaderPosition>> findAllByBookUid() async {
    final Map<String, BookPosition> positions = await _db.getAllBookPositions();
    return <String, ReaderPosition>{
      for (final MapEntry<String, BookPosition> entry in positions.entries)
        entry.key: readerPositionOfBookPosition(entry.value),
    };
  }

  /// 提交一次写入：在一个事务里读当前行、按 [write] 的来源裁决、需要时写入。
  ///
  /// [alongside]（与位置必须一起落或一起不落的附带写入，例如漫画的章级进度，BUG-5358）
  /// 在「位置已在位」时于同一个事务里执行：写进去了（[ReaderProgressWritten]），或会话
  /// 的位置库里本来就是（[ReaderProgressAligned]）。[alongside] 抛错时位置一并回滚。
  @progressWriter
  Future<ReaderProgressOutcome> commit(
    ReaderProgressWrite write, {
    Future<void> Function()? alongside,
  }) => _commit(write, alongside: alongside, origin: null);

  /// 一批写入在一个事务里逐条裁决、提交（备份合并）。返回写进去的条数；每条落地照常
  /// 广播。
  @progressWriter
  Future<int> commitAll(List<ReaderProgressWrite> writes) async {
    final _TransactionTicket ticket = _TransactionTicket();
    final List<ReaderPosition> landed;
    try {
      landed = await _db.transaction<List<ReaderPosition>>(() async {
        ticket.spend();
        final List<ReaderPosition> out = <ReaderPosition>[];
        for (final ReaderProgressWrite write in writes) {
          final ReaderProgressOutcome outcome = await _commitInTransaction(
            write,
            alongside: null,
          );
          if (outcome case ReaderProgressWritten(
            :final ReaderPosition position,
          )) {
            out.add(position);
          }
        }
        return out;
      });
    } finally {
      ticket.expire();
    }
    for (final ReaderPosition position in landed) {
      _landings.add(ReaderProgressLanding._(position, null));
    }
    return landed.length;
  }

  /// [writes] 里有多少条按现在的库会写进去（只读：不开事务、不写；备份合并的预览）。
  Future<int> countLandings(List<ReaderProgressWrite> writes) async {
    int n = 0;
    for (final ReaderProgressWrite write in writes) {
      final ReaderPositionRow? current = await _db.getReaderPosition(
        write.bookUid,
      );
      if (_decide(write, current) is _WriteRow) n++;
    }
    return n;
  }

  /// 为一个阅读器会话开写口。[opened] 是会话开书时读到的那一行（没有行传 null）。
  ///
  /// [anchorOf]：库里一行在本阅读器坐标里的精确锚——阅读器从这一行恢复后会报告的那个
  /// 锚（见 [ReaderAnchorOf]）。会话的一切「动没动」判断（基线、库里现行行、外部落地对
  /// 会话位置）都在比较的那一刻经它换到阅读器当下的坐标再比较（它可以读阅读器可变的
  /// 状态，如漫画的阅读模式；开书时模式还没定、会话中途切模式都不影响）：别的写者（云同步、Kavita、重置、
  /// 导入）写的是 [ReaderCharAnchor.none]，阅读器报告的是它自己的锚（PDF 恒 exact(0)），
  /// 直接拿库里的列比，没动过的会话也会被判成动过。
  ///
  /// [onExternalLanding]：别的写者落到本书的位置（会话自己的写入不算），会话据
  /// [ReaderProgressSession.reconcile] 决定要不要跟过去。用完调
  /// [ReaderProgressSession.close]。
  ReaderProgressSession openSession(
    String bookUid, {
    required ReaderPosition? opened,
    required ReaderAnchorOf anchorOf,
    void Function(ReaderPosition landed)? onExternalLanding,
  }) => ReaderProgressSession._(
    this,
    bookUid,
    anchorOf,
    ReaderProgressMark.of(opened),
    onExternalLanding,
  );

  /// 落库内核（一个事务 + 落地广播）。私有，但同样打 `@progressWriter`：进度仓文件里
  /// 对它的每个引用都登记在账（见 [ProgressWriter]）。
  ///
  /// 交给事务的 action 带一张 [_TransactionTicket]：只能跑一次、事务调用返回后作废（见
  /// [_TransactionTicket]），数据库对象就算截留了它也重放不了这次写入。
  @progressWriter
  Future<ReaderProgressOutcome> _commit(
    ReaderProgressWrite write, {
    required Future<void> Function()? alongside,
    required ReaderProgressSession? origin,
  }) async {
    final _TransactionTicket ticket = _TransactionTicket();
    final ReaderProgressOutcome outcome;
    try {
      outcome = await _db.transaction<ReaderProgressOutcome>(() {
        ticket.spend();
        return _commitInTransaction(write, alongside: alongside);
      });
    } finally {
      ticket.expire();
    }
    if (outcome case ReaderProgressWritten(:final ReaderPosition position)) {
      _landings.add(ReaderProgressLanding._(position, origin));
    }
    return outcome;
  }

  /// 已在事务里：读当前行、裁决、写入 / 跑附带写入。唯一调数据库写入 API 的地方。
  @progressWriter
  Future<ReaderProgressOutcome> _commitInTransaction(
    ReaderProgressWrite write, {
    required Future<void> Function()? alongside,
  }) async {
    final ReaderPositionRow? current = await _db.getReaderPosition(
      write.bookUid,
    );
    final ReaderPosition? currentPosition = current == null
        ? null
        : readerPositionOfRow(current);
    switch (_decide(write, current)) {
      case _KeepRow():
        return ReaderProgressKept(currentPosition);
      case _AlreadyInPlace():
        if (alongside != null) await alongside();
        return ReaderProgressAligned(currentPosition!);
      case _WriteRow(:final ReaderPositionsCompanion row):
        await _db.upsertReaderPosition(row);
        if (alongside != null) await alongside();
        final ReaderPositionRow? landed = await _db.getReaderPosition(
          write.bookUid,
        );
        return ReaderProgressWritten(readerPositionOfRow(landed!));
    }
  }

  /// 裁决：写哪一整行、不写，或（会话写入）位置已经在库里。
  ///
  /// 时间戳纪律（BUG-3367 / BUG-5612，口径同寄存器内核与备份合并的 [capFutureSyncStamp] /
  /// [trustedStoredSyncStamp]）：本地已存的超出未来余量的毒戳在一切比较里按 0（本机之后
  /// 的写入不再「毒戳 + 1」往上叠，下一次正常写入就把它换掉）；外来写入的来源时刻在比较
  /// 时同样按可信值看、落地时截到余量内（毒戳不进本库）。只有 [DecidedAgainst] 的前置
  /// 条件比较已存原值：它问的是「这一行还是不是决定时读到的那一行」。
  _Decision _decide(ReaderProgressWrite write, ReaderPositionRow? current) {
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final int storedStamp = current?.updatedAt ?? 0;
    final int localStamp = trustedStoredSyncStamp(storedStamp, nowMs: nowMs);
    final int stamp;
    switch (write) {
      case LocalProgressWrite(:final bool onlyIfPresent, :final int? atMs):
        if (onlyIfPresent && current == null) return const _KeepRow();
        stamp = _localStamp(localStamp, atMs ?? nowMs);
      case AdoptedProgressWrite(:final ReaderProgressGuard guard):
        final int sourceStamp = trustedStoredSyncStamp(
          write.sourceStamp,
          nowMs: nowMs,
        );
        switch (guard) {
          case DecidedAgainst(:final int expectedUpdatedAt):
            if (storedStamp != expectedUpdatedAt) return const _KeepRow();
          case SourceNewer():
            if (current != null && localStamp >= sourceStamp) {
              return const _KeepRow();
            }
          case AbsentLocally():
            if (current != null) return const _KeepRow();
        }
        stamp = write.raiseAboveLocal && sourceStamp <= localStamp
            ? localStamp + 1
            : capFutureSyncStamp(write.sourceStamp, nowMs: nowMs);
      case _SessionProgressWrite(
        :final ReaderProgressMark base,
        :final ReaderAnchorOf anchorOf,
      ):
        switch (arbitrateSessionWrite(
          base: base,
          current: current == null ? null : readerPositionOfRow(current),
          sectionIndex: write.sectionIndex,
          normCharOffset: write.normCharOffset,
          charAnchor: write.charAnchor,
          anchorOf: anchorOf,
        )) {
          case ReaderSessionVerdict.keepCurrent:
            return const _KeepRow();
          // 库里已是同一个位置（只差时间戳）：不再写一遍，但位置在位——附带写入照跑、
          // 会话基线挪到现行行（与 [ReaderProgressSession.reconcile] 的 aligned 同一条规则）。
          case ReaderSessionVerdict.aligned:
            return const _AlreadyInPlace();
          case ReaderSessionVerdict.keepSession:
            stamp = _localStamp(localStamp, nowMs);
        }
    }
    return _WriteRow(
      ReaderPositionsCompanion(
        bookUid: Value<String>(write.bookUid),
        sectionIndex: Value<int>(write.sectionIndex),
        normCharOffset: Value<int>(write.normCharOffset),
        charOffset: _charOffsetValue(write, current),
        updatedAt: Value<int>(stamp),
      ),
    );
  }

  /// 本机动作的时间戳：动作时刻 [atMs]，且严格新于被替换那一行的可信戳 [localStamp]
  /// （云通道按时间戳三方判定，同毫秒会被判成「没变」）。
  static int _localStamp(int localStamp, int atMs) =>
      atMs > localStamp ? atMs : localStamp + 1;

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

/// 进度仓上会落库的公开写口的标记。
///
/// analyzer 规则 `fushi_reader_position_single_writer` 的 commitKind 按这个注解认写口
/// （不按方法名写死）：每个引用打了它的成员（含子类覆写、tear-off、级联）的地方都要在
/// 账本里登记。进度仓 / 会话新增会落库的公开成员一律打上它。
///
/// 私有的落库内核（[ReaderProgressStore._commit] / `_commitInTransaction`）也打。
///
/// 落库函数靠结构收在本库里（BUG-5655 第 10 轮）：
/// - 落库内核是本库私有成员，库外引用编译不过；[ReaderProgressStore] /
///   [ReaderProgressSession] 是 `final class`（会话构造函数私有），库外继承、实现、覆写
///   写口编译不过。库外只能拿着进度快照（[ReaderProgressWrite] / 会话的位置）调写口。
/// - 本文件里，数据库写入 API 与打了本注解的成员只许在打了本注解的方法 / getter /
///   setter / 顶层函数**自己的函数体里当场调用**：不取 tear-off，不套闭包 / 局部函数
///   （drift 事务的 action 除外），不在生成器体里，不写在 `late` 变量的初始化式里（第一次
///   读时才求值）；本文件也不许 `dynamic` 接收者上的成员访问（按元素判的规则看不见它）。
///   于是本库里能落库的函数值只有写口成员
///   本身，而它们只能被调用，字段、集合、`Future` 都装不下落库函数。违反报
///   `progressUnmarkedWriter`（额度恒为 0）；新写口忘了打注解写不出来，打了注解，外部
///   对它的引用就进 `progressCommit` 的账。
/// - 本文件是受审的唯一写者：写口执行期间读本仓自己的状态不归 lint 管（与裁决规则的
///   正确性一样，由本仓的行为测试与评审守）。
final class ProgressWriter {
  const ProgressWriter._();
}

/// [ProgressWriter] 的唯一实例（`@progressWriter`）。
const ProgressWriter progressWriter = ProgressWriter._();

/// [ReaderProgressStore._decide] 的结论。
sealed class _Decision {
  const _Decision();
}

/// 写这一整行。
final class _WriteRow extends _Decision {
  const _WriteRow(this.row);
  final ReaderPositionsCompanion row;
}

/// 不写。
final class _KeepRow extends _Decision {
  const _KeepRow();
}

/// 会话写入的位置库里已经是（只差时间戳）：不写，但位置在位。
final class _AlreadyInPlace extends _Decision {
  const _AlreadyInPlace();
}

/// 落库行 → 模型。
ReaderPosition readerPositionOfRow(ReaderPositionRow r) => ReaderPosition()
  ..bookUid = r.bookUid
  ..sectionIndex = r.sectionIndex
  ..normCharOffset = r.normCharOffset
  ..charOffset = r.charOffset >= 0 ? r.charOffset : null
  ..updatedAt = r.updatedAt;

/// 书级进度（文字书行或单章漫画的章状态投影）→ 模型。
ReaderPosition readerPositionOfBookPosition(BookPosition p) => ReaderPosition()
  ..bookUid = p.bookUid
  ..sectionIndex = p.sectionIndex
  ..normCharOffset = p.normCharOffset
  ..charOffset = p.charOffset >= 0 ? p.charOffset : null
  ..updatedAt = p.updatedAt;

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

  /// 同一个阅读器坐标里的两个锚是不是同一个精确位置（两边都须已经是阅读器的坐标，库里
  /// 的行先经 [ReaderAnchorOf] 换过来）。任一边测不到（[unmeasured]）就不区分精确位置，
  /// 只由分数坐标判断。
  bool sameAs(ReaderCharAnchor other) => switch ((this, other)) {
    (UnmeasuredCharAnchor(), _) || (_, UnmeasuredCharAnchor()) => true,
    (
      ExactCharAnchor(offset: final int a),
      ExactCharAnchor(offset: final int b),
    ) =>
      a == b,
    (NoCharAnchor(), NoCharAnchor()) => true,
    _ => false,
  };
}

/// 库里一行 [row] 在某个阅读器坐标里的精确锚：阅读器从这一行恢复后会报告的锚。
///
/// 会话的「动没动」判断只在阅读器自己的坐标里做（[ReaderProgressStore.openSession]），
/// 每次比较现调：返回值跟随阅读器此刻的状态，进度仓不缓存它的结果。
/// 例：PDF 恒 `exact(0)`（页就是位置）；漫画按当前模式把行的页内千分比换回它报告的锚；
/// 小说行有精确锚给 `exact`，没有（别的写者只给了分数）给 [ReaderCharAnchor.unmeasured]
/// ——恢复走分数，量出的精确偏移与这一行是同一个位置。
typedef ReaderAnchorOf = ReaderCharAnchor Function(ReaderPosition row);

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

/// 外来位置的落地条件。来源时刻 [AdoptedProgressWrite.sourceStamp] 原样交来即可：超出
/// 未来余量的毒戳由进度仓统一截断，调用方不各自截。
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

/// 来源时刻严格新于本地行（或本地没有行）才写：一次性的导入 / 回填 / 备份合并，没有
/// 基线可比。两边的超限毒戳都按 0 比较（见 [ReaderProgressStore._decide]）。
final class SourceNewer extends ReaderProgressGuard {
  const SourceNewer();
}

/// 本地没有这本书的行才写（备份合并的「只补缺」）。
final class AbsentLocally extends ReaderProgressGuard {
  const AbsentLocally();
}

/// 会话写入（只经 [ReaderProgressSession.commit] 产生）。
final class _SessionProgressWrite extends ReaderProgressWrite {
  const _SessionProgressWrite({
    required super.bookUid,
    required super.sectionIndex,
    required super.normCharOffset,
    required super.charAnchor,
    required this.base,
    required this.anchorOf,
  });

  final ReaderProgressMark base;
  final ReaderAnchorOf anchorOf;
}

/// [ReaderProgressStore.commit] 的结果。
sealed class ReaderProgressOutcome {
  const ReaderProgressOutcome();

  bool get written => this is ReaderProgressWritten;

  /// 提交的位置此刻就是库里的现行位置：写进去了，或（会话写入）库里本来就是。
  bool get inPlace => this is! ReaderProgressKept;
}

/// 写进去了；[position] 是落库后的整行。
final class ReaderProgressWritten extends ReaderProgressOutcome {
  const ReaderProgressWritten(this.position);
  final ReaderPosition position;
}

/// 会话写入的位置库里本来就是（只差时间戳），没有再写一遍；[current] 是现行行。位置
/// 在位：附带写入照跑，会话基线挪到 [current]。
final class ReaderProgressAligned extends ReaderProgressOutcome {
  const ReaderProgressAligned(this.current);
  final ReaderPosition current;
}

/// 裁决没让写；[current] 是现行的那一行（没有行为 null）。
final class ReaderProgressKept extends ReaderProgressOutcome {
  const ReaderProgressKept(this.current);
  final ReaderPosition? current;
}

/// 会话最后一次「看见」的库里位置：开书时恢复所用的行、会话自己最后一次写入（或判为
/// 已在位）的行、或会话最后一次采纳的外部落地。没有行时时间戳为 0、位置为书首。
///
/// 存的是库里那一行本身（原始列），不存换算好的锚：位置的比较一律在比较的那一刻经
/// 阅读器的 [ReaderAnchorOf] 换到阅读器当下的坐标（[samePlace]）。锚若在建标记时就算
/// 好，它就固定在当时的坐标里——漫画开书时阅读模式还没定下、或会话中途切了
/// webtoon / 翻页，基线锚与阅读器之后报告的锚不在同一个坐标里，没动过的会话会被判成
/// 动过（BUG-5655 第 4 轮复审）。
///
/// 位置是完整的：分数坐标 ([sectionIndex], [normCharOffset]) 加精确锚。漫画 webtoon /
/// 连续模式的页内滚动只体现在精确锚上（分数恒 0），只比分数会把「同一张长图里滚过」
/// 判成没动过；精确锚不换坐标直接拿库里的列比，又会把「别的写者只给了分数的行」判成
/// 动过。
final class ReaderProgressMark {
  /// 库里的行 [position] 的标记（没有行 = 书首、无精确锚、时间戳 0）。
  ReaderProgressMark.of(ReaderPosition? position)
    : updatedAt = position?.updatedAt ?? 0,
      sectionIndex = position?.sectionIndex ?? 0,
      normCharOffset = position?.normCharOffset ?? 0,
      charOffset = position?.charOffset,
      _bookUid = position?.bookUid ?? '';

  final int updatedAt;
  final int sectionIndex;
  final int normCharOffset;

  /// 库里的精确锚列（`null` = 无锚），未换坐标。
  final int? charOffset;

  final String _bookUid;

  /// 会话位置 ([section], [normCharOffset], [charAnchor]，阅读器坐标) 是不是本标记的
  /// 位置。本标记的行此刻经 [anchorOf] 换到阅读器坐标再比（每次比较都现算，跟随阅读器
  /// 当下的模式）。
  bool samePlace(
    int section,
    int normCharOffset,
    ReaderCharAnchor charAnchor, {
    required ReaderAnchorOf anchorOf,
  }) =>
      sectionIndex == section &&
      this.normCharOffset == normCharOffset &&
      charAnchor.sameAs(anchorOf(_row()));

  /// 交给 [ReaderAnchorOf] 的行（每次新建：换算函数拿到的是副本，改不动标记）。
  ReaderPosition _row() => ReaderPosition()
    ..bookUid = _bookUid
    ..sectionIndex = sectionIndex
    ..normCharOffset = normCharOffset
    ..charOffset = charOffset
    ..updatedAt = updatedAt;
}

/// 交给数据库事务的落库 action 的一次性票据（BUG-5655 复审）。
///
/// 落库闭包是进度仓唯一交到别的对象手里的落库路径：`FushiDatabase.transaction` 是
/// `@nonVirtual`、`FushiDatabase` 是 `base class`，静态上库外截留不了它；这张票据是运行期的
/// 那一半——action 第一次运行时 [spend]，再运行（被截留后重放、被事务实现跑了两遍）或在
/// 事务调用返回之后才运行（[expire] 过了）都抛 [ReaderProgressActionReplayed]，写不进库。
final class _TransactionTicket {
  bool _open = true;

  /// action 开始运行：只许一次，且只在事务调用返回前。
  void spend() {
    if (!_open) throw ReaderProgressActionReplayed();
    _open = false;
  }

  /// 事务调用已返回（成功或失败）：之后再跑 action 一律拒绝。
  void expire() => _open = false;
}

/// 进度仓交给数据库事务的落库 action 被第二次运行，或在事务返回后才运行（被截留重放）。
/// 是程序错误，不是可恢复的状态。
final class ReaderProgressActionReplayed extends Error {
  @override
  String toString() =>
      'ReaderProgressActionReplayed: 进度仓的落库 action 只能在它那次事务里运行一次';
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
/// 位置一律按完整位置（分数坐标 + 精确锚，[ReaderCharAnchor.sameAs]）比较，且都在会话
/// 阅读器此刻的坐标里：[base] 与库里现行行 [current] 都在这一次比较里经同一个
/// [anchorOf] 换过来（基线不带建标记时的旧坐标）。
/// - 库里的行仍是会话最后看见的那一行（[base]）：没有别人写过，写。
/// - 别人写过，库里已经是会话的位置（只差时间戳）：已在位，不写，基线挪到现行行。
/// - 别人写过，而会话要写的位置还是它最后看见的位置——会话里用户没动过（例如关书
///   flush 一个打开后没翻过的位置）：外部落地是更新的事实，不写。
/// - 别人写过、会话的位置也动过：用户在本机的移动是最新的动作，写（时间戳严格新于
///   现行行，按时间戳的同步随之把它推出去）。
ReaderSessionVerdict arbitrateSessionWrite({
  required ReaderProgressMark base,
  required ReaderPosition? current,
  required int sectionIndex,
  required int normCharOffset,
  required ReaderCharAnchor charAnchor,
  required ReaderAnchorOf anchorOf,
}) {
  if ((current?.updatedAt ?? 0) == base.updatedAt) {
    return ReaderSessionVerdict.keepSession;
  }
  if (current != null &&
      ReaderProgressMark.of(current).samePlace(
        sectionIndex,
        normCharOffset,
        charAnchor,
        anchorOf: anchorOf,
      )) {
    return ReaderSessionVerdict.aligned;
  }
  return base.samePlace(
        sectionIndex,
        normCharOffset,
        charAnchor,
        anchorOf: anchorOf,
      )
      ? ReaderSessionVerdict.keepCurrent
      : ReaderSessionVerdict.keepSession;
}

/// 外部落地到达开着的会话时的裁决：会话现在停在 ([sectionIndex], [normCharOffset],
/// [charAnchor])。
///
/// 与 [arbitrateSessionWrite] 是同一条规则：会话没动过（还停在 [base]）→ 跟到外部位置；
/// 动过 → 保持会话，它下一次写入会按同一规则胜出；已经同位 → 只挪基线。
ReaderSessionVerdict reconcileSessionLanding({
  required ReaderProgressMark base,
  required ReaderPosition landed,
  required int sectionIndex,
  required int normCharOffset,
  required ReaderCharAnchor charAnchor,
  required ReaderAnchorOf anchorOf,
}) => arbitrateSessionWrite(
  base: base,
  current: landed,
  sectionIndex: sectionIndex,
  normCharOffset: normCharOffset,
  charAnchor: charAnchor,
  anchorOf: anchorOf,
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
    this._anchorOf,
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

  /// 库里一行 → 本阅读器的锚（[ReaderProgressStore.openSession]）。
  final ReaderAnchorOf _anchorOf;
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

  /// 提交会话当前的位置（按 [arbitrateSessionWrite] 裁决）。写进去了基线挪到新行；库里
  /// 本来就是这个位置（[ReaderProgressAligned]）基线挪到现行行。
  @progressWriter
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
        anchorOf: _anchorOf,
      ),
      alongside: alongside,
      origin: this,
    );
    // 被挡下时基线不动：会话停的还是它最后看见的位置，之后同一个没动过的位置再写仍会
    // 让位给外部落地；用户真的挪了位置才会胜出。
    switch (outcome) {
      case ReaderProgressWritten(:final ReaderPosition position):
      case ReaderProgressAligned(current: final ReaderPosition position):
        _base = ReaderProgressMark.of(position);
      case ReaderProgressKept():
    }
    return outcome;
  }

  /// 外部落地 [landed] 到达时，会话停在 ([sectionIndex], [normCharOffset], [charAnchor])：
  /// 按同一条规则裁决。[ReaderSessionVerdict.aligned] 当场把基线挪到 [landed]；
  /// [ReaderSessionVerdict.keepCurrent] 表示会话应跟到 [landed]——页面真的跳过去了再调
  /// [follow]。页面此刻跳不了（有声书正在跟读、临时浏览）就不调：基线不动，会话没动过的
  /// 位置在下一次写入时仍按同一规则让位给外部落地，不会把它盖回去。
  ReaderSessionVerdict reconcile(
    ReaderPosition landed, {
    required int sectionIndex,
    required int normCharOffset,
    required ReaderCharAnchor charAnchor,
  }) {
    final ReaderSessionVerdict verdict = reconcileSessionLanding(
      base: _base,
      landed: landed,
      sectionIndex: sectionIndex,
      normCharOffset: normCharOffset,
      charAnchor: charAnchor,
      anchorOf: _anchorOf,
    );
    if (verdict == ReaderSessionVerdict.aligned) {
      _base = ReaderProgressMark.of(landed);
    }
    return verdict;
  }

  /// 页面已跟到外部落地的 [landed]：它成为会话最后看见的位置。
  void follow(ReaderPosition landed) => _base = ReaderProgressMark.of(landed);
}
