/// I1 有声书单一身份的派生规则（设计 §3.7）——**唯一**一份 SQL。
///
/// 同一组表达式用在两处，保证新装库、升级库、运行期任何写入口算出的身份逐字相同：
/// - 触发器（[audiobookIdentityTriggers]）：`audiobooks` / `srt_books` 插入时建
///   `audiobook_identities` 行并回写本行 `audiobook_id`；两表里最后一个引用它的行删掉时
///   删身份行。所以同步收包、备份合并的原始 SQL 插入、仓库写入口……哪条路径落的行都带
///   身份，不靠每个写入口各自记得。
/// - `i1/identity` 段（`i1_identity.dart`）：对存量行按同一表达式回填。
///
/// 派生规则（建行时算一次、之后不重算）：
/// - `audiobooks` 行 → `bk:<book_key>`。
/// - `srt_books` 行是 EPUB / 漫画有声书的配对行 → 同一个 `bk:<book_key>`；判据与互联
///   host 清单的 `isStandaloneSubtitleBook` 同一条：`book_key` 非空，且 uid 是配对派生
///   形态 `srtbook_epub_<book_key>`、或该 `book_key` 已有 `audiobooks` 行。
/// - 其余 `srt_books` 行（独立字幕书，含 BUG-4197 那种 `book_key` 指向生成正文的）→
///   `srt:<uid>`。
///
/// 与设计 §3.7 回填表的偏离：设计写的是「`srt_books.book_key` 非空 → `bk:`」。但独立字幕书
/// 导入时会由 cue 生成正文 EPUB，`book_key` 指向那本正文（BUG-4197），它的进度、cue、
/// 互联身份一直是 uid（会话启动器 SRT 分支、host 清单都按 uid）。按设计原文会把这类书的
/// `progress_key` 算成正文 bookKey，旧进度全部对不上，所以以代码现状为准。
///
/// `progress_key`：`bk:` 取 `book_key`，`srt:` 取 uid（与 host 清单 `identity` 同公式）。
library;

import 'package:drift/drift.dart';

/// `audiobook_identities.text_binding` 的取值（封闭集合，`sqlValue` 冻结）。
enum AudiobookTextBindingKind {
  /// 正文是本机的 EPUB / PDF 书。
  epub('epub'),

  /// 独立字幕书（正文由字幕生成或没有正文）。
  standaloneSrt('standalone_srt'),

  /// 正文是漫画（漫画有声成品）。
  manga('manga');

  const AudiobookTextBindingKind(this.sqlValue);

  /// 落库值（冻结）。
  final String sqlValue;

  /// 由落库值解析；未知值抛 [StateError]（库里只可能出现本枚举写进去的值）。
  static AudiobookTextBindingKind parse(String raw) {
    for (final AudiobookTextBindingKind kind in values) {
      if (kind.sqlValue == raw) return kind;
    }
    throw StateError('unknown audiobook text_binding: $raw');
  }
}

/// 有正文书的身份前缀。
const String kAudiobookIdBookPrefix = 'bk:';

/// 独立字幕书的身份前缀。
const String kAudiobookIdSrtPrefix = 'srt:';

/// EPUB 有声书配对 `srt_books` 行的 uid 前缀（`epubBackedSrtBookUid` 同公式）。
const String kEpubBackedSrtUidPrefix = 'srtbook_epub_';

/// 有正文书 [bookKey] 的身份（Dart 侧换算用，与 SQL 同公式）。
String audiobookIdForBook(String bookKey) => '$kAudiobookIdBookPrefix$bookKey';

/// 独立字幕书 [uid] 的身份（Dart 侧换算用，与 SQL 同公式）。
String audiobookIdForStandaloneSrt(String uid) => '$kAudiobookIdSrtPrefix$uid';

/// `audiobooks` 行（别名 [row]）的身份表达式。
String audiobooksRowIdSql(String row) =>
    "'$kAudiobookIdBookPrefix' || $row.book_key";

/// `srt_books` 行（别名 [row]）是不是配对行（身份落在正文书上）。
String _srtRowIsPairedSql(String row) =>
    "($row.book_key != '' AND ($row.uid = '$kEpubBackedSrtUidPrefix' || "
    '$row.book_key OR EXISTS (SELECT 1 FROM audiobooks ab WHERE ab.book_key = '
    '$row.book_key)))';

/// `srt_books` 行（别名 [row]）的身份表达式。
String srtBooksRowIdSql(String row) =>
    'CASE WHEN ${_srtRowIsPairedSql(row)} '
    "THEN '$kAudiobookIdBookPrefix' || $row.book_key "
    "ELSE '$kAudiobookIdSrtPrefix' || $row.uid END";

/// 正文书 [bookKeySql] 的绑定种类：`epub_books.format = 'manga'` → manga，否则 epub
/// （正文行还没落库时也按 epub）。
String _bookBindingSql(String bookKeySql) =>
    "CASE WHEN (SELECT eb.format FROM epub_books eb WHERE eb.book_key = $bookKeySql) "
    "= 'manga' THEN '${AudiobookTextBindingKind.manga.sqlValue}' "
    "ELSE '${AudiobookTextBindingKind.epub.sqlValue}' END";

const String _identityColumns =
    'audiobook_id, text_binding, book_key, srt_uid, progress_key, created_at';

/// 为 `audiobooks` 行（别名 [row]）建身份行的 `INSERT OR IGNORE … SELECT`。[createdAtSql]
/// 是建行时刻表达式；[from] 为空时是触发器里的单行 SELECT。
String insertIdentityForAudiobooksRowSql({
  required String row,
  required String createdAtSql,
  String from = '',
}) =>
    'INSERT OR IGNORE INTO audiobook_identities ($_identityColumns) SELECT '
    '${audiobooksRowIdSql(row)}, ${_bookBindingSql('$row.book_key')}, '
    '$row.book_key, NULL, $row.book_key, $createdAtSql$from';

/// 为 `srt_books` 行（别名 [row]）建身份行的 `INSERT OR IGNORE … SELECT`（参数同
/// [insertIdentityForAudiobooksRowSql]）。
String insertIdentityForSrtBooksRowSql({
  required String row,
  required String createdAtSql,
  String from = '',
}) {
  final String paired = _srtRowIsPairedSql(row);
  return 'INSERT OR IGNORE INTO audiobook_identities ($_identityColumns) SELECT '
      '${srtBooksRowIdSql(row)}, '
      'CASE WHEN $paired THEN ${_bookBindingSql('$row.book_key')} '
      "ELSE '${AudiobookTextBindingKind.standaloneSrt.sqlValue}' END, "
      'CASE WHEN $paired THEN $row.book_key ELSE NULL END, '
      'CASE WHEN $paired THEN NULL ELSE $row.uid END, '
      'CASE WHEN $paired THEN $row.book_key ELSE $row.uid END, '
      '$createdAtSql$from';
}

/// 身份行已无任何 `audiobooks` / `srt_books` 行引用时删掉它（[idSql] 是身份表达式）。
String deleteOrphanIdentitySql(String idSql) =>
    'DELETE FROM audiobook_identities WHERE audiobook_id = $idSql '
    'AND NOT EXISTS (SELECT 1 FROM audiobooks a2 WHERE a2.audiobook_id = $idSql) '
    'AND NOT EXISTS (SELECT 1 FROM srt_books s2 WHERE s2.audiobook_id = $idSql)';

const String _nowMsSql =
    "CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER)";

/// 触发器名。
const String kAudiobookIdentityAudiobooksInsertTrigger =
    'audiobook_identity_audiobooks_ai';

/// 触发器名。
const String kAudiobookIdentitySrtBooksInsertTrigger =
    'audiobook_identity_srt_books_ai';

/// 触发器名。
const String kAudiobookIdentityAudiobooksDeleteTrigger =
    'audiobook_identity_audiobooks_ad';

/// 触发器名。
const String kAudiobookIdentitySrtBooksDeleteTrigger =
    'audiobook_identity_srt_books_ad';

/// 触发器名（`audiobooks` / `srt_books` 各一个，后缀为表名）。
String audiobookIdentityImmutableTrigger(String table) =>
    'audiobook_identity_${table}_immutable';

/// 全部有声书身份触发器（见库文档）。
///
/// 插入触发器无条件按 NEW 行重算：同步 / 合并从别的库整行搬来的行可能已带
/// `audiobook_id`（派生是确定性的，值相同），但本库的身份行要在这里建。
List<Trigger> audiobookIdentityTriggers() => <Trigger>[
  Trigger(
    'CREATE TRIGGER $kAudiobookIdentityAudiobooksInsertTrigger AFTER INSERT ON '
    'audiobooks BEGIN '
    '${insertIdentityForAudiobooksRowSql(row: 'NEW', createdAtSql: _nowMsSql)}; '
    'UPDATE audiobooks SET audiobook_id = ${audiobooksRowIdSql('NEW')} '
    'WHERE id = NEW.id AND audiobook_id != ${audiobooksRowIdSql('NEW')}; END',
    kAudiobookIdentityAudiobooksInsertTrigger,
  ),
  Trigger(
    'CREATE TRIGGER $kAudiobookIdentitySrtBooksInsertTrigger AFTER INSERT ON '
    'srt_books BEGIN '
    '${insertIdentityForSrtBooksRowSql(row: 'NEW', createdAtSql: _nowMsSql)}; '
    'UPDATE srt_books SET audiobook_id = ${srtBooksRowIdSql('NEW')} '
    'WHERE id = NEW.id AND audiobook_id != ${srtBooksRowIdSql('NEW')}; END',
    kAudiobookIdentitySrtBooksInsertTrigger,
  ),
  // 身份建行时算一次、之后不改（设计 §3.7）：已绑定的行再被改成别的值（整行覆盖带了
  // 别处的旧值、手写 UPDATE……）一律拒绝，让这类写法当场失败而不是悄悄换身份。
  for (final String table in const <String>['audiobooks', 'srt_books'])
    Trigger(
      'CREATE TRIGGER ${audiobookIdentityImmutableTrigger(table)} BEFORE UPDATE '
      "OF audiobook_id ON $table WHEN OLD.audiobook_id != '' AND "
      'NEW.audiobook_id != OLD.audiobook_id BEGIN '
      "SELECT RAISE(ABORT, '$table.audiobook_id is immutable'); END",
      audiobookIdentityImmutableTrigger(table),
    ),
  Trigger(
    'CREATE TRIGGER $kAudiobookIdentityAudiobooksDeleteTrigger AFTER DELETE ON '
    'audiobooks BEGIN ${deleteOrphanIdentitySql('OLD.audiobook_id')}; END',
    kAudiobookIdentityAudiobooksDeleteTrigger,
  ),
  Trigger(
    'CREATE TRIGGER $kAudiobookIdentitySrtBooksDeleteTrigger AFTER DELETE ON '
    'srt_books BEGIN ${deleteOrphanIdentitySql('OLD.audiobook_id')}; END',
    kAudiobookIdentitySrtBooksDeleteTrigger,
  ),
];

/// 建全部有声书身份触发器（`onCreate` 与 `s01/ddl` 共用）。
Future<void> createAudiobookIdentityTriggers(Migrator m) async {
  for (final Trigger trigger in audiobookIdentityTriggers()) {
    await m.createTrigger(trigger);
  }
}
