import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';

import 'audiobook_model.dart';
import 'audiobook_playback_files.dart' show AudiobookPlaybackFiles;
import 'srt_book_model.dart';

/// 一本有声书此刻可播放的 cue 与音频文件（[AudiobookRepository.playbackMaterial]）。
final class AudiobookPlaybackMaterial {
  /// 见字段。
  const AudiobookPlaybackMaterial({
    required this.cues,
    required this.audioFiles,
  });

  /// 命名空间 [AudiobookSessionRecord.stateKey] 下的 cue。
  final List<AudioCue> cues;

  /// 登记的音频槽位，下标 = cue 的 `audioFileIndex`；缺失的文件也占着它的下标
  /// （BUG-6019），按 cue 取文件用 [AudiobookPlaybackFiles.fileAt]。
  final AudiobookPlaybackFiles audioFiles;
}

/// 有声书正文绑定（v183 I1，设计 §3.7）：一本有声书有没有正文书、cue / 进度挂在哪个
/// 命名空间。由 `audiobook_identities.text_binding` 解析，是「这本有声书是正文书的配音还是
/// 独立字幕书」的唯一判据——不再看「有没有 audiobooks 行」「book_key 空不空」「uid 长
/// 什么样」。正文书是 EPUB 还是漫画不在身份里（看 `epub_books.format`，见
/// `i1_audiobook_identity_sql.dart` 库文档）。
sealed class AudiobookTextBinding {
  const AudiobookTextBinding();
}

/// 正文是本机的书 [bookKey]（EPUB / PDF / 漫画）；cue 与进度挂在 [bookKey] 上。
final class BookTextBinding extends AudiobookTextBinding {
  /// 见字段。
  const BookTextBinding(this.bookKey);

  /// 正文书。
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
      AudiobookTextBindingKind.book => BookTextBinding(row.bookKey!),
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
    BookTextBinding(:final String bookKey) => bookKey,
    StandaloneSrtTextBinding() => null,
  };
}

/// [resolveAudiobookSession] 的结果：身份 + 它名下的两张表的行。
///
/// - 有正文书（EPUB / 漫画）：[audiobooksRow] 是 `audiobooks` 行（播放的权威来源）；
///   [srtBook] 是同一身份的配对 `srt_books` 行（`srtbook_epub_*`，与 audiobooks 行登记
///   同一批音频，只为互联旧对端齐备两表而写），可能没有。
/// - 独立字幕书：[srtBook] 必有，[audiobooksRow] 恒为 null。
///
/// cue 与播放状态挂在哪个命名空间只看绑定：[stateKey]（身份的 `progress_key`）。「这本有声书
/// 是哪一种」只看 [identity] 的绑定，不看 [audiobooksRow] 在不在：只剩配对行的正文书配音
/// 没有那一行，照样是正文书绑定（守卫 `audiobook_identity_single_lookup_guard_test.dart`
/// 只放行列明理由的行级读写处读这个字段）。
final class AudiobookSessionRecord {
  /// 见字段。
  const AudiobookSessionRecord({
    required this.identity,
    required this.audiobooksRow,
    required this.srtBook,
  });

  /// 身份。
  final AudiobookIdentity identity;

  /// `audiobooks` 行（行级读写用；判种类看 [identity]，取播放登记看 [playbackAudiobook]）。
  final Audiobook? audiobooksRow;

  /// 同一身份的 `srt_books` 行。
  final SrtBook? srtBook;

  /// cue 与播放状态（进度 / 调轴 / 倍速……）的命名空间：正文书绑定是正文 bookKey，
  /// 独立字幕书是 uid。会话、阅读器、写入口一律按它读写，不再看「是哪张表的行」。
  String get stateKey => identity.progressKey;

  /// 交给播放控制器的有声书描述（`bookKey` 恒为 [stateKey]）：正文书绑定取 `audiobooks`
  /// 行；只有配对行（`audiobooks` 行被删掉、配对行还在）时按配对行登记的音频与字幕构造——
  /// 同一身份的第二份登记，命名空间不变。独立字幕书按它的音频与 SRT 构造。没有任何一行
  /// 时 null。
  Audiobook? get playbackAudiobook {
    final Audiobook? own = audiobooksRow;
    if (own != null && identity.binding is! StandaloneSrtTextBinding) {
      return own;
    }
    final SrtBook? srt = srtBook;
    if (srt == null) return null;
    return Audiobook()
      ..bookKey = stateKey
      ..audioRoot = srt.audioRoot
      ..storedAudioRoot = srt.storedAudioRoot
      ..storedAudioPaths = srt.storedAudioPaths
      ..audioPaths = srt.audioPaths
      ..alignmentFormat = 'srt'
      ..alignmentPath = srt.srtPath;
  }
}

/// 一个身份与它名下的库行（行级；[AudiobookSessionRecord] 是它的模型版）。
///
/// [audiobooksRow] 只有有正文书的身份才可能有（有没有它不决定种类，种类看 [identity]）；[srtBook] 是同一身份的 `srt_books` 行：同一
/// 身份挂着多条时按 [pickIdentitySrtRow] 取一条。
final class AudiobookIdentityRows {
  /// 见字段。
  const AudiobookIdentityRows({
    required this.identity,
    required this.audiobooksRow,
    required this.srtBook,
  });

  /// 身份。
  final AudiobookIdentity identity;

  /// `audiobooks` 行（行级读写用；判种类看 [identity]）。
  final AudiobookRow? audiobooksRow;

  /// 同一身份的 `srt_books` 行。
  final SrtBookRow? srtBook;

  /// 互联 host / 同步口径的「这本有声书在不在」：有正文书的要有 `audiobooks` 行，独立
  /// 字幕书要有 `srt_books` 行。
  bool get exists => switch (identity.binding) {
    StandaloneSrtTextBinding() => srtBook != null,
    BookTextBinding() => audiobooksRow != null,
  };
}

Future<AudiobookIdentityRows?> _rowsFor(
  FushiDatabase db,
  AudiobookIdentityRow? identityRow,
) async => identityRow == null
    ? null
    : (await _rowsForAll(db, <AudiobookIdentityRow>[identityRow])).single;

/// [identityRows] 各自名下的行（两条查询，与身份数无关），顺序与传入一致。
Future<List<AudiobookIdentityRows>> _rowsForAll(
  FushiDatabase db,
  List<AudiobookIdentityRow> identityRows,
) async {
  if (identityRows.isEmpty) return const <AudiobookIdentityRows>[];
  final List<AudiobookIdentity> identities = <AudiobookIdentity>[
    for (final AudiobookIdentityRow row in identityRows)
      AudiobookIdentity.fromRow(row),
  ];
  final List<String> bookBound = <String>[
    for (final AudiobookIdentity i in identities)
      if (i.binding is BookTextBinding) i.audiobookId,
  ];
  final List<AudiobookRow> audiobooks = bookBound.isEmpty
      ? const <AudiobookRow>[]
      : await (db.select(
          db.audiobooks,
        )..where((t) => t.audiobookId.isInIndexedKeys(bookBound))).get();
  final List<SrtBookRow> srtBooks =
      await (db.select(db.srtBooks)..where(
            (t) => t.audiobookId.isInKeys(<String>[
              for (final AudiobookIdentity i in identities) i.audiobookId,
            ]),
          ))
          .get();
  return _assembleIdentityRows(identities, audiobooks, srtBooks);
}

/// 把两张表的行挂到各自的身份上：独立字幕书没有 `audiobooks` 行，同一身份挂着多条
/// `srt_books` 时按 [pickIdentitySrtRow] 取一条。
List<AudiobookIdentityRows> _assembleIdentityRows(
  List<AudiobookIdentity> identities,
  List<AudiobookRow> audiobooks,
  List<SrtBookRow> srtBooks,
) {
  final Map<String, AudiobookRow> audiobookById = <String, AudiobookRow>{
    for (final AudiobookRow r in audiobooks)
      if (r.audiobookId.isNotEmpty) r.audiobookId: r,
  };
  final Map<String, List<SrtBookRow>> srtById = <String, List<SrtBookRow>>{};
  for (final SrtBookRow r in srtBooks) {
    if (r.audiobookId.isEmpty) continue;
    (srtById[r.audiobookId] ??= <SrtBookRow>[]).add(r);
  }
  return <AudiobookIdentityRows>[
    for (final AudiobookIdentity identity in identities)
      AudiobookIdentityRows(
        identity: identity,
        audiobooksRow: identity.binding is StandaloneSrtTextBinding
            ? null
            : audiobookById[identity.audiobookId],
        srtBook: pickIdentitySrtRow(
          srtById[identity.audiobookId] ?? const <SrtBookRow>[],
        ),
      ),
  ];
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
  return _assembleIdentityRows(
    <AudiobookIdentity>[
      for (final AudiobookIdentityRow row in identities)
        AudiobookIdentity.fromRow(row),
    ],
    await db.getAllAudiobooks(),
    await db.getAllSrtBooks(),
  );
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
  return rows == null
      ? null
      : audiobookSessionRecordOf(
          rows,
          audiobookFromRow: audiobookFromRow,
          srtBookFromRow: srtBookFromRow,
        );
}

/// 行级的 [rows] → 模型版；身份名下一行都没有时 null。
AudiobookSessionRecord? audiobookSessionRecordOf(
  AudiobookIdentityRows rows, {
  required Audiobook Function(AudiobookRow row) audiobookFromRow,
  required SrtBook Function(SrtBookRow row) srtBookFromRow,
}) {
  final AudiobookRow? abRow = rows.audiobooksRow;
  final SrtBookRow? srtRow = rows.srtBook;
  if (abRow == null && srtRow == null) return null;
  return AudiobookSessionRecord(
    identity: rows.identity,
    audiobooksRow: abRow == null ? null : audiobookFromRow(abRow),
    srtBook: srtRow == null ? null : srtBookFromRow(srtRow),
  );
}

/// 正文书 [bookKey]（阅读器 / 书架拿到的那个；独立字幕书是它生成的正文）名下的全部
/// 有声书身份：绑定在它上面的 `bk:<bookKey>`，以及正文指向它的独立字幕书 `srt:<uid>`。
/// `bk:` 在前，其余按身份建行时刻。这是「按正文 bookKey 找有声书 / 字幕书」的**唯一**
/// 入口（`srt_books.book_key` 只在这里按正文查；守卫
/// `audiobook_identity_single_lookup_guard_test.dart`）。
Future<List<AudiobookIdentityRows>> loadAudiobookIdentityRowsForBody(
  FushiDatabase db,
  String bookKey,
) async =>
    (await loadAudiobookIdentityRowsForBodies(db, <String>[
      bookKey,
    ]))[bookKey] ??
    const <AudiobookIdentityRows>[];

/// [loadAudiobookIdentityRowsForBody] 的批量版：语句数与 [bookKeys] 多少无关。没有任何
/// 有声书身份的 bookKey（和空串）不出现在结果里。
Future<Map<String, List<AudiobookIdentityRows>>>
loadAudiobookIdentityRowsForBodies(
  FushiDatabase db,
  Iterable<String> bookKeys,
) async {
  final List<String> keys = <String>{
    for (final String k in bookKeys)
      if (k.isNotEmpty) k,
  }.toList(growable: false);
  if (keys.isEmpty) return const <String, List<AudiobookIdentityRows>>{};
  final List<QueryRow> matches = await db
      .customSelect(
        'SELECT body.value AS body_key, i.* '
        'FROM json_each(?1) AS body CROSS JOIN audiobook_identities i '
        'WHERE i.book_key = body.value OR '
        'i.audiobook_id IN (SELECT s.audiobook_id FROM srt_books s '
        'WHERE s.book_key = body.value) ORDER BY '
        "CASE WHEN substr(i.audiobook_id, 1, ${kAudiobookIdBookPrefix.length}) "
        "= '$kAudiobookIdBookPrefix' THEN 0 ELSE 1 END, i.created_at, "
        'i.audiobook_id',
        variables: <Variable<Object>>[Variable<String>(jsonEncode(keys))],
      )
      .get();
  // 一个身份至多归两本正文（自己的正文与指向它的字幕书正文），行只装一次。
  final Map<String, AudiobookIdentityRow> identityById =
      <String, AudiobookIdentityRow>{};
  for (final QueryRow row in matches) {
    final AudiobookIdentityRow identity = db.audiobookIdentities.map(row.data);
    identityById[identity.audiobookId] = identity;
  }
  final Map<String, AudiobookIdentityRows> rowsById =
      <String, AudiobookIdentityRows>{
        for (final AudiobookIdentityRows rows in await _rowsForAll(
          db,
          identityById.values.toList(growable: false),
        ))
          rows.identity.audiobookId: rows,
      };
  final Map<String, List<AudiobookIdentityRows>> out =
      <String, List<AudiobookIdentityRows>>{};
  for (final QueryRow row in matches) {
    (out[row.read<String>('body_key')] ??= <AudiobookIdentityRows>[]).add(
      rowsById[row.read<String>('audiobook_id')]!,
    );
  }
  return out;
}

/// 正文书 [bookKey] 名下全部有声书身份（[loadAudiobookIdentityRowsForBody]）的**全部**
/// `srt_books` 行——那里每个身份只挑一行，删书要清的是每一行（持久目录按 uid、原件按行
/// 登记）。顺序：按身份的顺序，每个身份挑出的那行在前，其余按导入时刻。app 删书与互联
/// host 删书共用。
Future<List<SrtBookRow>> loadSrtBookRowsForBody(
  FushiDatabase db,
  String bookKey,
) async {
  final List<SrtBookRow> out = <SrtBookRow>[];
  for (final AudiobookIdentityRows rows
      in await loadAudiobookIdentityRowsForBody(db, bookKey)) {
    final String id = rows.identity.audiobookId;
    final SrtBookRow? picked = rows.srtBook;
    if (picked != null) out.add(picked);
    out.addAll(
      (await (db.select(db.srtBooks)
                ..where((t) => t.audiobookId.equals(id))
                ..orderBy(<OrderClauseGenerator<$SrtBooksTable>>[
                  (t) => OrderingTerm.asc(t.importedAt),
                  (t) => OrderingTerm.asc(t.id),
                ]))
              .get())
          .where((SrtBookRow r) => r.uid != picked?.uid),
    );
  }
  return out;
}

/// 字幕书卡 / 互联 / 导出拿到的是 `srt_books.uid`：换算成它所属的身份与名下的行。查无时
/// null。
Future<AudiobookIdentityRows?> loadAudiobookIdentityRowsBySrtUid(
  FushiDatabase db,
  String uid,
) async {
  final SrtBookRow? row = await db.getSrtBookByUid(uid);
  if (row == null || row.audiobookId.isEmpty) return null;
  return loadAudiobookIdentityRows(db, row.audiobookId);
}
