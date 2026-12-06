/// I1 有声书单一身份的派生规则（设计 §3.7）——**唯一**一份 SQL。
///
/// 同一组表达式用在两处，保证新装库、升级库、运行期任何写入口算出的身份逐字相同：
/// - 触发器（[audiobookIdentityTriggers]）：`audiobooks` / `srt_books` 插入时建
///   `audiobook_identities` 行并回写本行 `audiobook_id`；两表里最后一个引用它的行删掉时
///   删身份行。所以同步收包、备份合并的原始 SQL 插入、仓库写入口……哪条路径落的行都带
///   身份，不靠每个写入口各自记得。
/// - `i1/identity` 段（`i1_identity.dart`）：对存量行按同一表达式回填。
///
/// 派生规则（建行时算一次、之后不重算）——**只看本行自己的列**，与别的表此刻有没有行、
/// 行落库的先后无关：
/// - `audiobooks` 行 → `bk:<book_key>`。
/// - `srt_books` 行是 EPUB / 漫画有声书的配对行 → 同一个 `bk:<book_key>`。配对的标记是
///   写入口落下的 uid 形态：只有「我写的是某本正文书的配对行」的写入口
///   （`writeEpubBackedSrtBook`、有声书包 srt-backed 分支）用 `srtbook_epub_` 前缀建 uid，
///   独立字幕书的 uid 是 `srtbook_<毫秒>`。判据只认前缀、不要求后缀等于 `book_key`：
///   v182 的 `bookKeyOverride` 下载沿用了对端的 uid（`srtbook_epub_<对端 bookKey>`），
///   落地 `book_key` 是本机键，它同样是配对行。
/// - 其余 `srt_books` 行（独立字幕书，含 BUG-4197 那种 `book_key` 指向生成正文的）→
///   `srt:<uid>`。
///
/// 不用「该 `book_key` 已有 `audiobooks` 行」这种跨表判据：它跟插入顺序有关——备份合并
/// 先插 `srt_books` 后插 `audiobooks` 时触发器算出的值与源库不同，回写撞上 immutable
/// 触发器、整次合并回滚；运行期先有独立字幕书、后补 `audiobooks` 行时，运行期结果与升级
/// 回填也不同。只看本行的列，回填与任何顺序的运行期写入对同一行集给出同一结果。
///
/// 与设计 §3.7 回填表的偏离：设计写的是「`srt_books.book_key` 非空 → `bk:`」。但独立字幕书
/// 导入时会由 cue 生成正文 EPUB，`book_key` 指向那本正文（BUG-4197），它的进度、cue、
/// 互联身份一直是 uid（会话启动器 SRT 分支、host 清单都按 uid）。按设计原文会把这类书的
/// `progress_key` 算成正文 bookKey，旧进度全部对不上，所以以代码现状为准。
///
/// `text_binding` 只分「有正文书」（`book`）与「独立字幕书」（`standalone_srt`），同样只看
/// 本行的列。正文书是 EPUB 还是漫画不存进身份：那是 `epub_books.format` 的事实，正文书行
/// 可能比有声书行晚落库（互联 / 资产包先到、合并只勾了有声书类别），之后格式也可能变；
/// 身份里存一份就要跟着同步，任何一次没跟上，两台设备与升级库就会给出不同的值。需要区分
/// 的读方在读的时候按正文 bookKey 查 `epub_books`。与设计 §3.7 回填表（`epub` / `manga`
/// 两值按 `epub_books.format` 派生）的偏离由此而来。
///
/// `progress_key`：`bk:` 取 `book_key`，`srt:` 取 uid（与 host 清单 `identity` 同公式）。
/// 它是 UNIQUE：两本书撞同一个 `progress_key`（某本独立字幕书的 uid 恰好等于另一本书的
/// bookKey）时，升级与运行期一律写入失败（冲突即失败），不静默丢身份行。
library;

import 'package:drift/drift.dart';

/// `audiobook_identities.text_binding` 的取值（封闭集合，`sqlValue` 冻结）。
enum AudiobookTextBindingKind {
  /// 正文是本机的书（EPUB / PDF / 漫画，格式看 `epub_books.format`，不存进身份）。
  book('book'),

  /// 独立字幕书（正文由字幕生成或没有正文）。
  standaloneSrt('standalone_srt');

  const AudiobookTextBindingKind(this.sqlValue);

  /// 落库值（冻结）。
  final String sqlValue;

  /// 由落库值解析；未知值抛 [FormatException]。列没有 CHECK 约束，库可能来自备份恢复 /
  /// 合并导入（别的版本写的），读到的值按持久化数据解码，不当本进程的不变式。
  static AudiobookTextBindingKind parse(String raw) {
    for (final AudiobookTextBindingKind kind in values) {
      if (kind.sqlValue == raw) return kind;
    }
    throw FormatException('unknown audiobook text_binding', raw);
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

/// 身份 [audiobookId] 绑定的正文书 bookKey：`bk:<bookKey>` 返回 bookKey，独立字幕书
/// （`srt:<uid>`）或还没落库的空串返回 null。「一条 `srt_books` 行是 EPUB / 漫画有声书的
/// 第二份登记还是独立字幕书」只认它（行上的 `audiobook_id` 由触发器写定），不看「这个
/// bookKey 有没有 `audiobooks` 行」——只剩配对行的有声书没有那一行，照样是正文书的配音。
String? bookKeyOfAudiobookId(String audiobookId) =>
    audiobookId.startsWith(kAudiobookIdBookPrefix)
    ? audiobookId.substring(kAudiobookIdBookPrefix.length)
    : null;

/// 独立字幕书 [uid] 的身份（Dart 侧换算用，与 SQL 同公式）。
String audiobookIdForStandaloneSrt(String uid) => '$kAudiobookIdSrtPrefix$uid';

/// `audiobooks` 行（别名 [row]）的身份表达式。
String audiobooksRowIdSql(String row) =>
    "'$kAudiobookIdBookPrefix' || $row.book_key";

/// `srt_books` 行（别名 [row]）是不是配对行（身份落在正文书上）。只读本行的列，与
/// [isPairedSrtBookRow] 同一判据。
String _srtRowIsPairedSql(String row) =>
    "($row.book_key != '' AND substr($row.uid, 1, "
    "${kEpubBackedSrtUidPrefix.length}) = '$kEpubBackedSrtUidPrefix')";

/// Dart 侧的配对行判据（与 [_srtRowIsPairedSql] 同义）：`book_key` 非空、uid 带
/// `srtbook_epub_` 前缀。「这本字幕书的正文是不是用户自己的书」「能不能补 EPUB」「能不能
/// 按 cue 重建正文」都只认它，不再各自比 `uid == srtbook_epub_<bookKey>`。
bool isPairedSrtBookRow({required String uid, required String bookKey}) =>
    bookKey.isNotEmpty && uid.startsWith(kEpubBackedSrtUidPrefix);

/// `srt_books` 行（别名 [row]）的身份表达式。
String srtBooksRowIdSql(String row) =>
    'CASE WHEN ${_srtRowIsPairedSql(row)} '
    "THEN '$kAudiobookIdBookPrefix' || $row.book_key "
    "ELSE '$kAudiobookIdSrtPrefix' || $row.uid END";

const String _identityColumns =
    'audiobook_id, text_binding, book_key, srt_uid, progress_key, created_at';

/// 建身份行语句的尾部：同一身份的行先到（身份行已在）时不做处理；`progress_key` UNIQUE
/// 冲突**照常报错**，整条写入失败（升级与运行期同一口径：冲突即失败，不静默丢身份行）。
/// `WHERE true` 是 SQLite 对 `INSERT … SELECT … ON CONFLICT` 的语法要求（消除 `ON` 的
/// 联接歧义）。
String _identityInsertTail(String from, String orderBy) =>
    '$from WHERE true$orderBy ON CONFLICT(audiobook_id) DO NOTHING';

/// 为 `audiobooks` 行（别名 [row]）建身份行的 `INSERT … SELECT`（冲突口径见
/// [_identityInsertTail]）。[createdAtSql] 是建行时刻表达式；[from] 为空时是触发器里的
/// 单行 SELECT；[orderBy] 是带前导空格的 ` ORDER BY …`（批量回填用）。
String insertIdentityForAudiobooksRowSql({
  required String row,
  required String createdAtSql,
  String from = '',
  String orderBy = '',
}) =>
    'INSERT INTO audiobook_identities ($_identityColumns) SELECT '
    "${audiobooksRowIdSql(row)}, '${AudiobookTextBindingKind.book.sqlValue}', "
    '$row.book_key, NULL, $row.book_key, $createdAtSql'
    '${_identityInsertTail(from, orderBy)}';

/// 为 `srt_books` 行（别名 [row]）建身份行的 `INSERT … SELECT`（参数同
/// [insertIdentityForAudiobooksRowSql]）。
String insertIdentityForSrtBooksRowSql({
  required String row,
  required String createdAtSql,
  String from = '',
  String orderBy = '',
}) {
  final String paired = _srtRowIsPairedSql(row);
  return 'INSERT INTO audiobook_identities ($_identityColumns) SELECT '
      '${srtBooksRowIdSql(row)}, '
      "CASE WHEN $paired THEN '${AudiobookTextBindingKind.book.sqlValue}' "
      "ELSE '${AudiobookTextBindingKind.standaloneSrt.sqlValue}' END, "
      'CASE WHEN $paired THEN $row.book_key ELSE NULL END, '
      'CASE WHEN $paired THEN NULL ELSE $row.uid END, '
      'CASE WHEN $paired THEN $row.book_key ELSE $row.uid END, '
      '$createdAtSql${_identityInsertTail(from, orderBy)}';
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
