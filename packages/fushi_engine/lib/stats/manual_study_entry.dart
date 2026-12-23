/// 统计中心手动补记一条学习记录（反馈 9NDvo0LHas）：线下读的书、影院看的片子、没开着
/// 计时器的那一段。
///
/// 与计时器 / 文件导入的分界只有一处：[StudyEntryOrigin.manual]（写在 `device_id` 里，随同步
/// 与备份走）。本机统计、目标、日历照常算它；排行榜上报不算（`buildLocalShelf` 用
/// `loadStatFacts(includeManual: false)` 取数）。
///
/// 每次补记是独立的一次会话（自己的 `device_id`），撤销只动它自己：[undoManualStudyEntry]，
/// 与会话列表里删这一行是同一个入口。
///
/// 不重复统计：同一部作品在同一时段已经有记录就拒绝；别的作品在同一时段有记录时先交回
/// 调用方提示，用户确认后带 `allowOverlap: true` 再写。legacy 按天记录没有起止时刻，查不到。
library;

import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/study_sessions.dart';
import 'package:fushi_engine/stats/study_span_split.dart';

/// 一次补记最长多久：一天。更长的多半是填错，也没法按天归账。
const Duration kManualStudyMaxDuration = Duration(hours: 24);

/// 字数 / 页数上限：远大于一天能读的量，只挡误输入。
const int kManualStudyMaxAmount = 10000000;

/// 补记哪部作品。
final class ManualStudyWork {
  /// 库里的作品：[mediaKey] 是它的稳定身份（书 bookKey / 有声书 uid / 视频 bookUid /
  /// 游戏 galgames.id），[format] 是书的格式（`BookFormat.dbValue`），其余为空串。
  const ManualStudyWork.library({
    required this.mediaKind,
    required String this.mediaKey,
    required this.title,
    this.format = '',
  });

  /// 不在库里的书 / 视频，只有标题。游戏必须在库里：游玩会话按游戏行归属，备份合并也只带
  /// 得走有宿主的会话。
  const ManualStudyWork.titled({required this.mediaKind, required this.title})
    : mediaKey = null,
      format = '',
      assert(mediaKind != kActivityMediaGame, '游戏只能选库里的');

  final String mediaKind;
  final String? mediaKey;
  final String title;
  final String format;
}

/// 一次补记的内容。时长就是起止之差。
final class ManualStudyEntry {
  const ManualStudyEntry({
    required this.work,
    required this.start,
    required this.duration,
    this.chars = 0,
    this.pages = 0,
  });

  final ManualStudyWork work;
  final DateTime start;
  final Duration duration;
  final int chars;
  final int pages;

  int get startMs => start.millisecondsSinceEpoch;
  int get endMs => startMs + duration.inMilliseconds;

  /// 填得对不对（界面据此给提示；[saveManualStudyEntry] 对不合格的直接抛）。
  ManualStudyEntryIssue? issueAt(DateTime now) {
    if (work.title.trim().isEmpty) return ManualStudyEntryIssue.noWork;
    if (duration < const Duration(minutes: 1) ||
        duration > kManualStudyMaxDuration) {
      return ManualStudyEntryIssue.badDuration;
    }
    if (endMs > now.millisecondsSinceEpoch) {
      return ManualStudyEntryIssue.inFuture;
    }
    if (chars < 0 ||
        chars > kManualStudyMaxAmount ||
        pages < 0 ||
        pages > kManualStudyMaxAmount) {
      return ManualStudyEntryIssue.badAmount;
    }
    return null;
  }
}

enum ManualStudyEntryIssue { noWork, badDuration, inFuture, badAmount }

/// [saveManualStudyEntry] 拒收的条目：界面校验之后又变得不合格（例如跨过了整点）也走这里。
final class ManualStudyEntryInvalid implements Exception {
  const ManualStudyEntryInvalid(this.issue);

  final ManualStudyEntryIssue issue;

  @override
  String toString() => 'ManualStudyEntryInvalid: ${issue.name}';
}

/// [saveManualStudyEntry] 的结果。
sealed class ManualStudyEntryResult {
  const ManualStudyEntryResult();
}

/// 已写入；[undoManualStudyEntry] 用它撤销。
final class ManualStudyEntrySaved extends ManualStudyEntryResult {
  const ManualStudyEntrySaved({required this.segmentUids, this.gameSessionId});

  final Set<String> segmentUids;
  final int? gameSessionId;
}

/// 这个时段已有记录，什么都没写。
final class ManualStudyEntryOverlaps extends ManualStudyEntryResult {
  const ManualStudyEntryOverlaps({
    required this.sessions,
    required this.sameWork,
  });

  /// 相交的记录，按会话归并，结束时刻倒序。
  final List<StudySession> sessions;

  /// 其中有同一部作品的记录：再记一遍就是重复统计，不能用 `allowOverlap` 放行。
  final bool sameWork;
}

/// 用户清空过这部作品的统计，而补记的时段早于那一刻：删除会跨设备压掉更早的记录
/// （墓碑语义），什么都没写。
final class ManualStudyEntrySuppressed extends ManualStudyEntryResult {
  const ManualStudyEntrySuppressed();
}

/// 写一次手动补记，记在当前激活的 Profile 下。
///
/// [allowOverlap]：用户看过提示、确认同一时段还在学别的作品（边听边读）。
Future<ManualStudyEntryResult> saveManualStudyEntry(
  FushiDatabase db,
  ManualStudyEntry entry, {
  bool allowOverlap = false,
  DateTime? now,
}) async {
  final DateTime at = now ?? DateTime.now();
  final ManualStudyEntryIssue? issue = entry.issueAt(at);
  if (issue != null) throw ManualStudyEntryInvalid(issue);

  final ManualStudyWork work = entry.work;
  final String title = work.title.trim();
  final String entryId = FushiDatabase.newStudySegmentUid();
  final String mediaKey =
      work.mediaKey ??
      await db.findManualStudyMediaKey(
        mediaKind: work.mediaKind,
        title: title,
      ) ??
      '$kManualStudyMediaKeyPrefix$entryId';

  final ({List<StudySegmentRow> segments, List<GalgameSessionRow> games})
  existing = await db.getStudyRecordsOverlapping(
    startMs: entry.startMs,
    endMs: entry.endMs,
  );
  if (existing.segments.isNotEmpty || existing.games.isNotEmpty) {
    final bool sameWork =
        existing.segments.any(
          (StudySegmentRow s) =>
              s.mediaKind == work.mediaKind && s.mediaKey == mediaKey,
        ) ||
        (work.mediaKind == kActivityMediaGame &&
            existing.games.any((GalgameSessionRow g) => g.gameId == mediaKey));
    if (sameWork || !allowOverlap) {
      return ManualStudyEntryOverlaps(
        sameWork: sameWork,
        sessions: deriveStudySessions(
          segments: existing.segments,
          gameSessions: existing.games,
          gameNamesById: existing.games.isEmpty
              ? const <String, String>{}
              : <String, String>{
                  for (final GalgameRow g in await db.getAllGalgames())
                    g.id: g.name,
                },
        ),
      );
    }
  }

  final String deviceId = '$kManualStudyDevicePrefix$entryId';
  final bool isGame = work.mediaKind == kActivityMediaGame;
  // 游戏时长只有 galgame_sessions 一本账；段只带字数（与 hook 字数段同形），没有字数就不写。
  final List<StudySpanPiece> pieces = isGame && entry.chars == 0
      ? const <StudySpanPiece>[]
      : splitStudySpanByLocalHour(
          startAt: entry.startMs,
          endAt: entry.endMs,
          durationMs: isGame ? 0 : entry.duration.inMilliseconds,
          chars: entry.chars,
        );
  final StatCalendar calendar = await db.resolveActiveStatCalendar();
  final int updatedAt = at.millisecondsSinceEpoch;
  int pagesLeft = isGame ? 0 : entry.pages;
  final List<StudySegmentsCompanion> segments = <StudySegmentsCompanion>[];
  for (int i = 0; i < pieces.length; i++) {
    final StudySpanPiece piece = pieces[i];
    // 页数很小，按片平均分、余数给最后一片，合计精确。
    final int pages = i == pieces.length - 1
        ? pagesLeft
        : (isGame ? 0 : entry.pages ~/ pieces.length);
    pagesLeft -= pages;
    final DateTime start = DateTime.fromMillisecondsSinceEpoch(piece.startAt);
    segments.add(
      StudySegmentsCompanion.insert(
        uid: FushiDatabase.newStudySegmentUid(),
        deviceId: deviceId,
        mediaKind: work.mediaKind,
        mediaKey: mediaKey,
        format: Value<String>(work.format),
        title: title,
        startAt: piece.startAt,
        endAt: piece.endAt,
        dateKey: calendar.dateKeyOf(start),
        hour: start.hour,
        durationMs: Value<int>(piece.durationMs),
        chars: Value<int>(piece.chars),
        pages: Value<int>(pages),
        updatedAt: updatedAt,
      ),
    );
  }
  final ({bool suppressed, int? gameSessionId}) written = await db
      .insertManualStudyEntry(
        segments: segments,
        gameSession: !isGame
            ? null
            : GalgameSessionsCompanion.insert(
                gameId: mediaKey,
                startMs: entry.startMs,
                endMs: entry.endMs,
                durationSeconds: entry.duration.inSeconds,
                // DAO 按结束时刻重新派生（与计时器落的行同一实现）。
                dateKey: '',
                deviceId: Value<String>(deviceId),
              ),
      );
  if (written.suppressed) return const ManualStudyEntrySuppressed();
  return ManualStudyEntrySaved(
    segmentUids: <String>{
      for (final StudySegmentsCompanion s in segments) s.uid.value,
    },
    gameSessionId: written.gameSessionId,
  );
}

/// 撤销一次补记：只动它自己写下的行（段写零、经同步传到别的设备；游玩会话硬删）。
Future<void> undoManualStudyEntry(
  FushiDatabase db,
  ManualStudyEntrySaved saved,
) => db.deleteStudySession(
  segmentUids: saved.segmentUids,
  gameSessionId: saved.gameSessionId,
);
