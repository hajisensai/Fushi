import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';

import 'audiobook_model.dart';
import 'srt_book_model.dart';

/// 有声书正文绑定（v183 I1，设计 §3.7）：一本有声书的正文是什么、cue / 进度挂在哪个
/// 命名空间。由 `audiobook_identities.text_binding` 解析，是「这本有声书是 EPUB 配音、
/// 漫画配音还是独立字幕书」的唯一判据——不再看「有没有 audiobooks 行」「book_key 空不空」
/// 「uid 长什么样」。
sealed class AudiobookTextBinding {
  const AudiobookTextBinding();
}

/// 正文是本机的 EPUB / PDF 书 [bookKey]；cue 与进度挂在 [bookKey] 上。
final class EpubTextBinding extends AudiobookTextBinding {
  /// 见字段。
  const EpubTextBinding(this.bookKey);

  /// 正文书。
  final String bookKey;
}

/// 正文是漫画 [bookKey]（漫画有声成品）；cue 与进度挂在 [bookKey] 上。
final class MangaTextBinding extends AudiobookTextBinding {
  /// 见字段。
  const MangaTextBinding(this.bookKey);

  /// 正文漫画。
  final String bookKey;
}

/// 独立字幕书 [srtUid]：cue 挂在 uid 命名空间的扁平章节下，进度挂在 uid 上。
final class StandaloneSrtTextBinding extends AudiobookTextBinding {
  /// 见字段。
  const StandaloneSrtTextBinding(this.srtUid);

  /// `srt_books.uid`。
  final String srtUid;
}

/// 一本有声书的单一身份（`audiobook_identities` 一行）。
final class AudiobookIdentity {
  /// 见字段。
  const AudiobookIdentity({
    required this.audiobookId,
    required this.binding,
    required this.progressKey,
  });

  /// 由库行解析。
  factory AudiobookIdentity.fromRow(AudiobookIdentityRow row) {
    final AudiobookTextBinding binding = switch (AudiobookTextBindingKind.parse(
      row.textBinding,
    )) {
      AudiobookTextBindingKind.epub => EpubTextBinding(row.bookKey!),
      AudiobookTextBindingKind.manga => MangaTextBinding(row.bookKey!),
      AudiobookTextBindingKind.standaloneSrt => StandaloneSrtTextBinding(
        row.srtUid!,
      ),
    };
    return AudiobookIdentity(
      audiobookId: row.audiobookId,
      binding: binding,
      progressKey: row.progressKey,
    );
  }

  /// 稳定 id：`bk:<bookKey>` / `srt:<uid>`。
  final String audiobookId;

  /// 正文绑定。
  final AudiobookTextBinding binding;

  /// 互联 / 云同步 / 播放进度用的身份（`bk:` 取 bookKey，`srt:` 取 uid）。
  final String progressKey;

  /// 有正文书时的正文 bookKey；独立字幕书为 null。
  String? get bookKey => switch (binding) {
    EpubTextBinding(:final String bookKey) => bookKey,
    MangaTextBinding(:final String bookKey) => bookKey,
    StandaloneSrtTextBinding() => null,
  };
}

/// [resolveAudiobookSession] 的结果：身份 + 它名下的两张表的行。
///
/// - 有正文书（EPUB / 漫画）：[audiobook] 是 `audiobooks` 行（播放的权威来源）；
///   [srtBook] 是同一身份的配对 `srt_books` 行（`srtbook_epub_<bookKey>`，与 audiobooks
///   行登记同一批音频，只为互联旧对端齐备两表而写），可能没有。
/// - 独立字幕书：[srtBook] 必有，[audiobook] 恒为 null。
final class AudiobookSessionRecord {
  /// 见字段。
  const AudiobookSessionRecord({
    required this.identity,
    required this.audiobook,
    required this.srtBook,
  });

  /// 身份。
  final AudiobookIdentity identity;

  /// `audiobooks` 行。
  final Audiobook? audiobook;

  /// 同一身份的 `srt_books` 行。
  final SrtBook? srtBook;
}

/// 一个身份与它名下的库行（行级；[AudiobookSessionRecord] 是它的模型版）。
///
/// [audiobook] 只有有正文书的身份才可能有；[srtBook] 是同一身份的 `srt_books` 行：同一
/// 身份挂着多条时（旧版书架误落的非配对行与配对行共用正文）取配对形态的 uid，其次最早
/// 导入的。
final class AudiobookIdentityRows {
  /// 见字段。
  const AudiobookIdentityRows({
    required this.identity,
    required this.audiobook,
    required this.srtBook,
  });

  /// 身份。
  final AudiobookIdentity identity;

  /// `audiobooks` 行。
  final AudiobookRow? audiobook;

  /// 同一身份的 `srt_books` 行。
  final SrtBookRow? srtBook;

  /// 互联 host / 同步口径的「这本有声书在不在」：有正文书的要有 `audiobooks` 行，独立
  /// 字幕书要有 `srt_books` 行。
  bool get exists => switch (identity.binding) {
    StandaloneSrtTextBinding() => srtBook != null,
    EpubTextBinding() || MangaTextBinding() => audiobook != null,
  };
}

SrtBookRow? _pickSrtRow(Iterable<SrtBookRow> rows) {
  SrtBookRow? first;
  for (final SrtBookRow row in rows) {
    if (row.uid == '$kEpubBackedSrtUidPrefix${row.bookKey}') return row;
    if (first == null ||
        row.importedAt < first.importedAt ||
        (row.importedAt == first.importedAt && row.id < first.id)) {
      first = row;
    }
  }
  return first;
}

Future<AudiobookIdentityRows?> _rowsFor(
  FushiDatabase db,
  AudiobookIdentityRow? identityRow,
) async {
  if (identityRow == null) return null;
  final AudiobookIdentity identity = AudiobookIdentity.fromRow(identityRow);
  final String id = identity.audiobookId;
  final AudiobookRow? abRow = switch (identity.binding) {
    StandaloneSrtTextBinding() => null,
    EpubTextBinding() || MangaTextBinding() => await (db.select(
      db.audiobooks,
    )..where((t) => t.audiobookId.equals(id))).getSingleOrNull(),
  };
  final List<SrtBookRow> srtRows = await (db.select(
    db.srtBooks,
  )..where((t) => t.audiobookId.equals(id))).get();
  return AudiobookIdentityRows(
    identity: identity,
    audiobook: abRow,
    srtBook: _pickSrtRow(srtRows),
  );
}

/// 按单一身份 [audiobookId] 取身份与它名下的行；身份不存在时 null。
Future<AudiobookIdentityRows?> loadAudiobookIdentityRows(
  FushiDatabase db,
  String audiobookId,
) async => _rowsFor(
  db,
  await (db.select(
    db.audiobookIdentities,
  )..where((t) => t.audiobookId.equals(audiobookId))).getSingleOrNull(),
);

/// 互联 / 云同步的边界换算：wire 上收发的有声书身份（host 清单的 `identity`：有正文书是
/// bookKey、独立字幕书是 uid）就是 `audiobook_identities.progress_key`。查无时 null。
Future<AudiobookIdentityRows?> loadAudiobookIdentityRowsByWireIdentity(
  FushiDatabase db,
  String wireIdentity,
) async => _rowsFor(
  db,
  await (db.select(
    db.audiobookIdentities,
  )..where((t) => t.progressKey.equals(wireIdentity))).getSingleOrNull(),
);

/// 全部身份与它们名下的行（三条整表查询，按身份建行时刻、id 排序）。
Future<List<AudiobookIdentityRows>> loadAllAudiobookIdentityRows(
  FushiDatabase db,
) async {
  final List<AudiobookIdentityRow> identities =
      await (db.select(db.audiobookIdentities)
            ..orderBy(<OrderClauseGenerator<$AudiobookIdentitiesTable>>[
              (t) => OrderingTerm.asc(t.createdAt),
              (t) => OrderingTerm.asc(t.audiobookId),
            ]))
          .get();
  final Map<String, AudiobookRow> audiobooks = <String, AudiobookRow>{
    for (final AudiobookRow r in await db.getAllAudiobooks())
      if (r.audiobookId.isNotEmpty) r.audiobookId: r,
  };
  final Map<String, List<SrtBookRow>> srtRows = <String, List<SrtBookRow>>{};
  for (final SrtBookRow r in await db.getAllSrtBooks()) {
    if (r.audiobookId.isEmpty) continue;
    (srtRows[r.audiobookId] ??= <SrtBookRow>[]).add(r);
  }
  return <AudiobookIdentityRows>[
    for (final AudiobookIdentityRow row in identities)
      () {
        final AudiobookIdentity identity = AudiobookIdentity.fromRow(row);
        return AudiobookIdentityRows(
          identity: identity,
          audiobook: identity.binding is StandaloneSrtTextBinding
              ? null
              : audiobooks[identity.audiobookId],
          srtBook: _pickSrtRow(
            srtRows[identity.audiobookId] ?? const <SrtBookRow>[],
          ),
        );
      }(),
  ];
}

/// 读一本有声书：按 [audiobookId] 取身份与它名下的行（设计 §3.7「唯一读口」）。身份不存在
/// 或身份名下一行都没有时返回 null。
Future<AudiobookSessionRecord?> resolveAudiobookSession(
  FushiDatabase db,
  String audiobookId, {
  required Audiobook Function(AudiobookRow row) audiobookFromRow,
  required SrtBook Function(SrtBookRow row) srtBookFromRow,
}) async {
  final AudiobookIdentityRows? rows = await loadAudiobookIdentityRows(
    db,
    audiobookId,
  );
  if (rows == null) return null;
  final AudiobookRow? abRow = rows.audiobook;
  final SrtBookRow? srtRow = rows.srtBook;
  if (abRow == null && srtRow == null) return null;
  return AudiobookSessionRecord(
    identity: rows.identity,
    audiobook: abRow == null ? null : audiobookFromRow(abRow),
    srtBook: srtRow == null ? null : srtBookFromRow(srtRow),
  );
}

/// 阅读器 / 书架拿到的是正文书的 bookKey（独立字幕书是它生成的正文 bookKey）：换算成
/// 有声书身份。`audiobooks` 行优先（EPUB / 漫画有声书），否则取 `book_key` 指向它的
/// `srt_books` 行的身份（配对行或独立字幕书）；都没有时 null。
Future<String?> audiobookIdForReaderBookKey(
  FushiDatabase db,
  String bookKey,
) async {
  final AudiobookRow? abRow = await db.getAudiobookByBookKey(bookKey);
  if (abRow != null && abRow.audiobookId.isNotEmpty) return abRow.audiobookId;
  final SrtBookRow? srtRow = await db.getSrtBookByBookKey(bookKey);
  if (srtRow != null && srtRow.audiobookId.isNotEmpty) {
    return srtRow.audiobookId;
  }
  return null;
}

/// 独立字幕书交给播放控制器的有声书描述：对齐文件就是它的 SRT，持久化身份是 uid
/// （[AudiobookIdentity.progressKey]）。控制器以 [Audiobook] 描述「在播的那本」，
/// 独立字幕书没有 `audiobooks` 行，描述只在这一处按身份构造（会话启动器不再各自拼）。
Audiobook standaloneSrtPlaybackAudiobook(SrtBook book) => Audiobook()
  ..bookKey = book.uid
  ..audioRoot = book.audioRoot
  ..audioPaths = book.audioPaths
  ..alignmentFormat = 'srt'
  ..alignmentPath = book.srtPath;
