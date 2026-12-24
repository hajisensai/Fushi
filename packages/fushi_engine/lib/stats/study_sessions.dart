import 'package:drift/drift.dart' show Value;
// 引擎只准 import 纯 Dart 子 barrel：全 barrel 会导出 just_audio /
// shared_preferences / file_picker，把 Flutter 拖进无头服务端的 AOT 编译
// （analyzer 规则 fushi_pure_dart_package_imports，packages/fushi_lints）。
// StudyClock 就在子 barrel 里（fushi_audio_core.dart 导出 src/audiobook/study_clock.dart）。
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/stat_derive.dart';
import 'package:fushi_engine/stats/stat_facts.dart'
    show StatFacts, loadStatFacts;

/// 同一媒体相邻两段间隔不超过这个值就归成同一次会话（与首页活动流的
/// `kActivitySessionGap` 同值：一条纪律，两处消费）。
const Duration kStudySessionGap = Duration(minutes: 30);

/// 删一次会话的**唯一**入口：先让段 uid 在所有在跑的 `StudyClock` 上退役，再删库。
///
/// 顺序不能反。时钟按 uid upsert **绝对值**，删库与退役之间落下的任何一个 tick 都会
/// 把刚写零的行原样写回去——用户删掉「刚刚那次」（有声书在放 / galgame hook 在跑，
/// 段还开着）时必然撞上，表现为「删了又回来」。
/// 页面**不要**直接调 `FushiDatabase.deleteStudySession`。
Future<void> deleteStudySession(FushiDatabase db, StudySession s) async {
  retireStudySegmentUids(s.segmentUids);
  await db.deleteStudySession(
    segmentUids: s.segmentUids.toSet(),
    gameSessionId: s.gameSessionId,
  );
}

/// 清空全部学习会话（统计页会话区块的「清除全部会话」）的**唯一**入口。
///
/// 逐会话走 [deleteStudySession] 的同一条纪律（先在 `StudyClock` 上退役 uid 再写库），
/// 只是把退役与写库各批成一次：会话流常年几十上百条，逐条一个事务在移动端能卡住
/// 整个 UI 帧。语义与逐条删逐字节一致——段写零、游戏骨架行硬删、不立墓碑。
///
/// 只清 [sessions] 里这一批（调用页传自己域的切片，总览传跨域全量），不是「清空
/// 本域全部统计」——legacy 日行、收藏、制卡历史、查词计数一个都不动。
Future<void> deleteStudySessions(
  FushiDatabase db,
  List<StudySession> sessions,
) async {
  if (sessions.isEmpty) return;
  final Set<String> uids = <String>{
    for (final StudySession s in sessions) ...s.segmentUids,
  };
  final List<int> gameIds = <int>[
    for (final StudySession s in sessions)
      if (s.gameSessionId != null) s.gameSessionId!,
  ];
  retireStudySegmentUids(uids.toList());
  await db.deleteStudySessions(segmentUids: uids, gameSessionIds: gameIds);
}

/// 用户对一次会话的编辑意图（统计页会话行的铅笔）：`null` = 该项不改。
///
/// 只开放**日期**与**字数**两项（用户 2026-09-10）：日期只挪日历日、保留时分秒，
/// 段「不跨本地小时边界」的不变式因此原样成立（[StudySegments.hour] 恒等于新
/// [StudySegments.startAt] 的小时）；时长不开放——它是段的活跃时长求和，改它要么
/// 得凭空发明分摊、要么破坏 `endAt - startAt >= durationMs`。
class StudySessionEdit {
  const StudySessionEdit({this.date, this.chars});

  /// 目标日历日（只取 y/m/d，时分秒忽略）；null = 不挪日期。
  final DateTime? date;

  /// 会话新的**总**字数；null = 不改字数。
  final int? chars;

  bool get isEmpty => date == null && chars == null;
}

/// 纯函数：把会话新的总字数 [total] 分摊回各段。
///
/// [current] 是各段**现有**字数（顺序即段顺序）。按现有字数比例分，除不尽的余数
/// 全给第一段（保证 `sum(out) == total` 逐字节成立）；各段现有字数全为 0（纯时长
/// 段 / 游戏骨架）时整数落在第一段——没有任何信息能支持更细的分法，把它摊平反而
/// 让每段都带上一个凭空捏造的数字。
List<int> distributeSessionChars(List<int> current, int total) {
  if (current.isEmpty) return const <int>[];
  final int clamped = total < 0 ? 0 : total;
  final int sum = current.fold<int>(0, (int a, int b) => a + b);
  if (sum <= 0) {
    return <int>[clamped, for (int i = 1; i < current.length; i++) 0];
  }
  final List<int> out = <int>[
    for (final int c in current) (clamped * c) ~/ sum,
  ];
  out[0] += clamped - out.fold<int>(0, (int a, int b) => a + b);
  return out;
}

/// 纯函数：日期平移量（毫秒）。[from] 是会话原起始时刻，[to] 是目标日历日。
///
/// 按**日历日之差**平移整个会话（不是「把 startAt 的年月日换掉」）：会话可以跨午夜，
/// 逐段各自换年月日会把跨午夜的后半段拉回同一天、打乱段间相对关系。
int studySessionDateShiftMs(DateTime from, DateTime to) => DateTime(
  to.year,
  to.month,
  to.day,
).difference(DateTime(from.year, from.month, from.day)).inMilliseconds;

/// 编辑一次学习会话的**唯一**入口。顺序与 [deleteStudySession] 同一条纪律：
/// 先让段 uid 在所有在跑的 `StudyClock` 上退役，再写库——时钟按 uid upsert 绝对值，
/// 改库与退役之间落下的任何一个 tick 都会把刚改完的段按旧值原样写回去（「改了又弹
/// 回来」）。页面**不要**直接调 `FushiDatabase.updateStudySession`。
///
/// 游戏会话另有两处特例：骨架行 `galgame_sessions` 的起止与 dateKey 跟着平移；
/// 骨架一条字数段都没有时，改字数会新建一条与骨架区间相交的 chars-only 段
/// （与 hook 记字数写的行同形，下次派生被同一个骨架吸收回去）。
Future<void> applyStudySessionEdit(
  FushiDatabase db,
  StudySession s,
  StudySessionEdit edit,
) async {
  if (edit.isEmpty) return;
  final int shiftMs = edit.date == null
      ? 0
      : studySessionDateShiftMs(
          DateTime.fromMillisecondsSinceEpoch(s.startAt),
          edit.date!,
        );
  final List<StudySegmentRow> rows = await db.getStudySegmentsByUids(
    s.segmentUids.toSet(),
  );
  // 段顺序按 startAt 定死，分摊结果才与「哪一段是第一段」无关于查询返回顺序。
  rows.sort(
    (StudySegmentRow a, StudySegmentRow b) => a.startAt.compareTo(b.startAt),
  );
  final List<int> newChars = edit.chars == null
      ? <int>[for (final StudySegmentRow r in rows) r.chars]
      : distributeSessionChars(<int>[
          for (final StudySegmentRow r in rows) r.chars,
        ], edit.chars!);
  final int now = DateTime.now().millisecondsSinceEpoch;
  // 日键和小时是写入地当时的事实，既可能跨时区同步，也可能早于本机日界变更。
  // 只在挪日期或新建段时派生。单改字数不触碰已有段或游玩骨架的时间字段。
  final bool move = shiftMs != 0;
  final bool createSegment = rows.isEmpty && s.isGame && (edit.chars ?? 0) > 0;
  final StatCalendar? calendar = move || createSegment
      ? await db.resolveActiveStatCalendar()
      : null;
  final List<StudySegmentsCompanion> updates = <StudySegmentsCompanion>[];
  for (int i = 0; i < rows.length; i++) {
    final StudySegmentRow r = rows[i];
    final StudySegmentsCompanion update = StudySegmentsCompanion(
      uid: Value(r.uid),
      chars: Value(newChars[i]),
      updatedAt: Value(now),
    );
    if (!move) {
      updates.add(update);
      continue;
    }
    final int startAt = r.startAt + shiftMs;
    final DateTime startDay = DateTime.fromMillisecondsSinceEpoch(startAt);
    updates.add(
      update.copyWith(
        startAt: Value(startAt),
        endAt: Value(r.endAt + shiftMs),
        dateKey: Value(calendar!.dateKeyOf(startDay)),
        hour: Value(startDay.hour),
      ),
    );
  }
  // 游戏纯时长会话改字数：没有任何段可写，新建一条与骨架区间相交的 chars-only 段。
  final List<StudySegmentsCompanion> inserts = <StudySegmentsCompanion>[];
  if (createSegment) {
    final int startAt = s.startAt + shiftMs;
    final DateTime startDay = DateTime.fromMillisecondsSinceEpoch(startAt);
    inserts.add(
      StudySegmentsCompanion.insert(
        uid: FushiDatabase.newStudySegmentUid(),
        // 手动补记的会话补字数仍是同一次补记，来源不能变成本机计时器。
        deviceId: s.isManual ? s.deviceId : await db.getOrCreateStudyDeviceId(),
        mediaKind: s.mediaKind,
        mediaKey: s.mediaKey,
        title: s.title,
        startAt: startAt,
        endAt: s.endAt + shiftMs,
        dateKey: calendar!.dateKeyOf(startDay),
        hour: startDay.hour,
        chars: Value(edit.chars!),
        updatedAt: now,
      ),
    );
  }
  retireStudySegmentUids(s.segmentUids);
  final bool moveGame = move && s.gameSessionId != null;
  await db.updateStudySession(
    segments: updates,
    insertSegments: inserts,
    gameSessionId: moveGame ? s.gameSessionId : null,
    gameStartMs: moveGame ? s.startAt + shiftMs : null,
    // 骨架行的 dateKey 由 DB 层按新的结束时刻重派生（统计日，与落库同一实现）。
    gameEndMs: moveGame ? s.endAt + shiftMs : null,
  );
}

/// 一次学习会话（统计页「最近会话」一行）：**派生视图，不落库**。
///
/// 事实只有两处：`study_segments`（一段一行、整点切段、uid 键控）与 `galgame_sessions`
/// （游玩时长；hook 字数走 chars-only 段，两表之间没有外键）。会话 = 同
/// (deviceId, mediaKind, mediaKey) 的相邻段按 [kStudySessionGap] 归并；游戏会话以
/// `galgame_sessions` 行为骨架，吸收时间区间相交的同游戏字数段。
///
/// 删除一次会话 = 它的段按 uid **写零**（`FushiDatabase.deleteStudySession`，与按天删同一
/// 原语：零值是一次新的绝对值写，经 uid LWW 同步自然传到对端；**不**立按身份的墓碑——
/// 那会压死这本书的全部历史）+ 游戏骨架行硬删（游戏统计不出本机，BUG-2221）。
class StudySession {
  StudySession({
    required this.mediaKind,
    required this.mediaKey,
    required this.title,
    required this.format,
    required this.deviceId,
    required this.startAt,
    required this.endAt,
    required this.durationMs,
    required this.chars,
    required this.pages,
    required List<String> segmentUids,
    this.gameSessionId,
  }) : segmentUids = List<String>.unmodifiable(segmentUids);

  final String mediaKind;
  final String mediaKey;

  /// 展示快照（段的 title / 游戏当前显示名）；空串时展示层回退 [mediaKey]。
  final String title;
  final String format;
  final String deviceId;
  final int startAt;
  final int endAt;
  final int durationMs;
  final int chars;
  final int pages;

  /// 组成本会话的段 uid（删除时写零的行集）。
  final List<String> segmentUids;

  /// 游戏会话的骨架行 `galgame_sessions.id`（删除时硬删）；非游戏为 null。
  final int? gameSessionId;

  /// 这次会话是计时器记下的、文件导入的，还是手动补记的。
  StudyEntryOrigin get origin => StudyEntryOrigin.of(deviceId);
  bool get isManual => origin == StudyEntryOrigin.manual;

  bool get isBook => mediaKind == kActivityMediaBook;
  bool get isVideo => mediaKind == kActivityMediaVideo;
  bool get isGame => mediaKind == kActivityMediaGame;

  /// 按一次编辑生成**同一条**会话的展示副本（起止平移、总字数替换）。
  ///
  /// 只表达单行显示值，不反映真实段集。保存后必须从重聚合结果读取会话，
  /// 不能用此副本继续写入或删除：首次补字数会新增段，日期变化也可能引起合并。
  StudySession withEdit(StudySessionEdit edit) {
    final int shiftMs = edit.date == null
        ? 0
        : studySessionDateShiftMs(
            DateTime.fromMillisecondsSinceEpoch(startAt),
            edit.date!,
          );
    return StudySession(
      mediaKind: mediaKind,
      mediaKey: mediaKey,
      title: title,
      format: format,
      deviceId: deviceId,
      startAt: startAt + shiftMs,
      endAt: endAt + shiftMs,
      durationMs: durationMs,
      chars: edit.chars ?? chars,
      pages: pages,
      segmentUids: segmentUids,
      gameSessionId: gameSessionId,
    );
  }

  /// 展示 / 删除的稳定键（同一派生结果内唯一）。
  String get key => gameSessionId != null
      ? 'game:$gameSessionId'
      : 'seg:${segmentUids.first}';
}

/// 从事实派生会话列表，按结束时刻倒序（派生在 Rust：
/// `native/fushi_compute/src/stats/state.rs`，BUG-4960 起没有 Dart 实现）。
///
/// 规则：游戏以 [gameSessions]（`galgame_sessions` 行）为骨架，一行一会话，吸收时间区间
/// 相交的同游戏非零段；骨架窗口（最早一条骨架的起点）之前的游戏段不做会话（调用方按
/// `kRecentGameSessionsLimit` 截断骨架，更早的游玩没有骨架行，做出来是「0 分钟、只有
/// 字数」的孤儿会话）；其余段按 (deviceId, mediaKind, mediaKey) 分组、组内按起始时刻，
/// 相邻间隔 ≤ [gap] 归并（会话 title 取组内最后一段非空的 title 快照）。[segments] 里写零
/// 的行（用户已删）不进任何会话；legacy 日行没有 uid、没有起止时刻，本来就不在这里。
///
/// 统计页读的是 [StatFacts.sessions]（随 [loadStatFacts] 一并派生）；
/// 本函数是同一派生的小输入入口，会同步调原生库。
List<StudySession> deriveStudySessions({
  required List<StudySegmentRow> segments,
  List<GalgameSessionRow> gameSessions = const <GalgameSessionRow>[],
  Map<String, String> gameNamesById = const <String, String>{},
  Duration gap = kStudySessionGap,
}) => deriveStatFacts(
  StatChanges()
    ..gameSessions(gameSessions)
    ..gameNames(gameNamesById)
    ..upsertSegments(segments),
  StatViewRequest(skeletonLimit: gameSessions.length),
  gap: gap,
).sessions;
