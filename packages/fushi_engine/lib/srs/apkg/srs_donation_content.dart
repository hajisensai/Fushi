/// 捐赠内容（卡片的词 + 查词事件）的明文：gzip 压缩的列存 JSON（格式定义在
/// docs/specs/2026-12-11-srs-rwkv-content-lookup.md「C · 明文格式」，训练端
/// `tool/rwkv_train/fushi_rwkv_train/content.py` 按它读；改格式就升 [srsDonationContentVersion] 并两边同改）。
///
/// 明文只在内存里存在：`exportSrsDonationFile`（srs_donation_export.dart）拿 [buildSrsDonationContent] 的结果直接交给
/// Rust 内核加密（`FfiFsrsEngine.ageEncrypt`，后量子 age 收件人 `age1pq1…`），落盘与上传的只有密文。
///
/// - 卡：`.revlog` 的 `cards` 每张一行，id 是同一套映射（[SrsRevlogDatasetExport.cardSources]，不另算）。词取笔记缓存的
///   `term_key` / `reading_key`——内核按笔记类型的单词字段算好的那一份（去 HTML / 注音括号 / 空白、全角 ASCII 转半角、
///   小写；查词弹窗的复习标记、制卡查重用的也是它），Dart 不另写一份「哪个字段是词」的判据。卡片其它字段一律不碰。
/// - 黑名单：① 逐卡排除或在捐赠页排除的牌组（含子牌组）里的卡只留 id（`excluded`），这些卡上的词也不从查词里出去：
///   关联到被排除的卡、或词键（[srsDonationWordKeyFold] 折叠后的词头 + 读音）与任一被排除的卡相同的查词同样标
///   `excluded`，只留相对时刻 / 来源 / 停留；其余查词的候选里等于被排除词的丢掉。② 格式确定的私密信息
///   （[srsDonationTextIsPrivate]：邮箱、URL、带分隔符的电话号码）只传属性（`private`）。不做「像随机串」之类的启发式。
/// - 查词：全部事件，按内核的 (时刻, 事件 ID) 顺序原样写出，时间换成相对复习日 + 当日毫秒；卡 ID 换成同一套数字 id，
///   卡被排除或不在 `.revlog` 里时为 null。不含事件 ID。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart'
    show foldWidthCodePoint, fullwidthAsciiToHalfwidth, katakanaToHiragana;
import 'package:fushi_engine/srs/apkg/srs_apkg_export.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart'
    show SrsColumns, SrsDeckTree, SrsStringColumn;

/// 明文 JSON 的 `format`。
const String srsDonationContentFormat = 'fushi-srs-donation-content';

/// 明文 JSON 的 `version`。
const int srsDonationContentVersion = 1;

/// 内容文件（密文）的文件名后缀（`<donorId>.content.age`，与服务端 R2 键同名）。
const String srsDonationContentFileSuffix = 'content.age';

/// 一天的毫秒数：相对时间的换算是纯算术（`nextDayAt*1000 + day*86400000 + msInDay`），不按时区日历走。
const int _dayMs = 86400000;

/// 卡 / 查词的种类（下标即 `kindNames` 里的位置）。
enum SrsDonationContentKind {
  /// 有词：`headword` / `reading` 是原文。
  word,

  /// 黑名单②命中：只传属性。
  private,

  /// 取不到词（句子卡等）。
  none,

  /// 黑名单①：逐卡或按牌组排除的卡，除 id 外全为 null；查词关联到这样的卡、或词键与它相同时，
  /// 只留 `day` / `msInDay` / `source` / `dwellMs`，其余为 null。
  excluded,
}

/// `kindNames`（与 [SrsDonationContentKind] 同序）。
final List<String> srsDonationContentKindNames = <String>[
  for (final SrsDonationContentKind k in SrsDonationContentKind.values) k.name,
];

/// `keySrcNames`：冻结只加不改，与查词操作的 `key_src` 码表同序（spec「A · 线格式」）。
const List<String> srsDonationContentKeySrcNames = <String>['jmdict', 'local'];

/// `sourceNames`：冻结只加不改，与查词操作的 `source` 码表同序。
const List<String> srsDonationContentSourceNames = <String>[
  'reader',
  'video',
  'galgame',
  'global',
  'srs_review',
  'other',
];

/// 文字种类位掩码（`scripts` 列）。
abstract final class SrsDonationScript {
  static const int hiragana = 1;
  static const int katakana = 2;
  static const int kanji = 4;
  static const int latin = 8;
  static const int digit = 16;
  static const int other = 32;
}

/// [text] 里出现过的文字种类（[SrsDonationScript] 位或）；空串 0。
int srsDonationScriptsOf(String text) {
  int mask = 0;
  for (final int c in text.runes) {
    mask |= _scriptOf(c);
  }
  return mask;
}

int _scriptOf(int c) {
  if (c >= 0x3041 && c <= 0x309F) return SrsDonationScript.hiragana;
  if ((c >= 0x30A0 && c <= 0x30FF) ||
      (c >= 0x31F0 && c <= 0x31FF) ||
      (c >= 0xFF66 && c <= 0xFF9F)) {
    return SrsDonationScript.katakana;
  }
  if ((c >= 0x4E00 && c <= 0x9FFF) ||
      (c >= 0x3400 && c <= 0x4DBF) ||
      (c >= 0xF900 && c <= 0xFAFF) ||
      (c >= 0x20000 && c <= 0x3FFFF) ||
      c == 0x3005 || // 々
      c == 0x3006 || // 〆
      c == 0x3007 || // 〇
      c == 0x303B) {
    // 〻
    return SrsDonationScript.kanji;
  }
  if ((c >= 0x30 && c <= 0x39) || (c >= 0xFF10 && c <= 0xFF19)) {
    return SrsDonationScript.digit;
  }
  if ((c >= 0x41 && c <= 0x5A) ||
      (c >= 0x61 && c <= 0x7A) ||
      (c >= 0xFF21 && c <= 0xFF3A) ||
      (c >= 0xFF41 && c <= 0xFF5A) ||
      (c >= 0xC0 && c <= 0x24F && c != 0xD7 && c != 0xF7)) {
    return SrsDonationScript.latin;
  }
  return SrsDonationScript.other;
}

final RegExp _email = RegExp(
  r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}',
);
final RegExp _url = RegExp(
  r'(?:\b[a-z][a-z0-9+.\-]*://\S|\bwww\.[a-z0-9\-]+\.[a-z]{2,})',
  caseSensitive: false,
);

/// 至少三段数字、段间是一个分隔符（空格 / `.` / `-`；括号先换成空格），可带 `+` 国家码。
final RegExp _phone = RegExp(r'(?<!\d)\+?\d{1,5}(?:[ .\-]\d{1,5}){2,5}(?!\d)');
final RegExp _digitRun = RegExp(r'\d+');
final RegExp _spaces = RegExp(r'\s+');

/// 电话号码里会出现的各种横线（含日文输入法常打出的长音符 `ー` 与全角 `－`）。
const String _dashes = '‐‑‒–—−ー－';

/// 黑名单②：[text] 里有格式确定的私密信息——邮箱、URL（`scheme://` 或 `www.域名`）、带分隔符的电话号码
/// （三段及以上数字、段间用空格 / `.` / `-` / 括号分开，数字共 9～15 位、最后一段至少 3 位；日期 `2024-12-11`
/// 只有 8 位、ISBN 末段 1 位，都不算）。全角 ASCII 先转半角。不做「像随机串」之类的启发式（误判两头都有）。
bool srsDonationTextIsPrivate(String text) {
  if (text.isEmpty) return false;
  final StringBuffer sb = StringBuffer();
  for (final int c in text.runes) {
    if (_dashes.runes.contains(c)) {
      sb.write('-');
    } else {
      // 全角 ASCII → 半角、全角空格 → 半角空格（fushi_compute 的码点原语，与全仓同一口径）。
      sb.writeCharCode(foldWidthCodePoint(c));
    }
  }
  final String t = sb.toString();
  if (_email.hasMatch(t) || _url.hasMatch(t)) return true;
  final String p = t
      .replaceAll('(', ' ')
      .replaceAll(')', ' ')
      .replaceAll(_spaces, ' ');
  for (final RegExpMatch m in _phone.allMatches(p)) {
    final List<String> runs = <String>[
      for (final RegExpMatch r in _digitRun.allMatches(m[0]!)) r[0]!,
    ];
    final int digits = runs.fold(0, (int n, String r) => n + r.length);
    if (digits >= 9 && digits <= 15 && runs.last.length >= 3) return true;
  }
  return false;
}

/// 内容文件里词头的 `chars` 特征：**码点数**。这是与训练端 `tool/rwkv_train/fushi_rwkv_train/content.py` 的线上契约
/// （Python `len(str)` 就是码点数，两边逐条对得上，`tests/test_content_interop.py` 钉住）；不是学习字数，所以不走
/// `countStudyChars`，改口径要两边一起改、并升内容格式版本。
int srsDonationCharCount(String headword) => headword.runes.length;

/// 一张卡上的词（笔记缓存的 `term_key` / `reading_key`；读音空串 = 不知道）。
typedef SrsDonationCardWord = ({String headword, String reading});

/// 比较「是不是同一个词」用的折叠：全角 ASCII 转半角、小写、片假名转平假名、去空白。卡的词是内核的
/// `term_key` / `reading_key`（已去 HTML / 注音、全角转半角、小写），查词的词头 / 读音是 JMdict 或本机词典的原样，
/// 两边都过这一道才可比。
String srsDonationWordKeyFold(String text) {
  final StringBuffer sb = StringBuffer();
  for (final int c in text.runes) {
    if (c <= 0x20 || c == 0x3000) continue;
    sb.writeCharCode(katakanaToHiragana(fullwidthAsciiToHalfwidth(c)));
  }
  return sb.toString().toLowerCase();
}

/// 被排除的卡上的词：折叠后的词头 → 折叠后的读音集合（含空串 = 这张卡不知道读音，同词头的查词一律算命中）。
final class _ExcludedWords {
  final Map<String, Set<String>> _readingsOf = <String, Set<String>>{};

  void add(String headword, String reading) {
    final String h = srsDonationWordKeyFold(headword);
    if (h.isEmpty) return;
    (_readingsOf[h] ??= <String>{}).add(srsDonationWordKeyFold(reading));
  }

  /// 词头相同，且读音相同或任一边读音未知（宁可多藏：排除牌组的词不出设备是对用户的承诺）。
  bool contains(String headword, String reading) {
    final Set<String>? readings = _readingsOf[srsDonationWordKeyFold(headword)];
    if (readings == null) return false;
    final String r = srsDonationWordKeyFold(reading);
    return r.isEmpty || readings.contains('') || readings.contains(r);
  }
}

/// 列存编码器：卡一次给齐（构造时），查词按内核顺序逐条 [addLookup]（全库查词可能是复习的数倍，边读边写列，
/// 不先攒一份事件对象列表）。[finish] 出 gzip 字节。
final class SrsDonationContentEncoder {
  /// [wordOfNote]：笔记 ID → 词（没有词的笔记不必出现；[excludedCardNotes] 里的笔记也要给，查词按它们的词藏起来）；
  /// [excludedDecks]：已展开到子牌组的排除牌组集合；[excludedCardNotes]：逐卡排除的卡和这些牌组里的**全部**卡（含没复习过、
  /// 不在 `.revlog` 里的）→ 笔记 ID。
  SrsDonationContentEncoder({
    required SrsRevlogDatasetExport export,
    required Map<String, SrsDonationCardWord> wordOfNote,
    required Set<String> excludedDecks,
    required Map<String, String> excludedCardNotes,
    required String appVersion,
    required int exportedAtMs,
  }) : _nextDayAtMs = export.dataset.nextDayAt * 1000,
       _head = <String, Object?>{
         'format': srsDonationContentFormat,
         'version': srsDonationContentVersion,
         'appVersion': appVersion,
         'exportedAt': exportedAtMs,
         'nextDayAt': export.dataset.nextDayAt,
         'utcOffsetMin': export.utcOffsetMin,
         'rolloverHour': export.rolloverHour,
         'kindNames': srsDonationContentKindNames,
         'keySrcNames': srsDonationContentKeySrcNames,
         'sourceNames': srsDonationContentSourceNames,
       } {
    void exclude(String cardId, String noteId) {
      if (!_excludedCards.add(cardId)) return;
      final SrsDonationCardWord? w = wordOfNote[noteId];
      if (w != null) _excludedWords.add(w.headword, w.reading);
    }

    excludedCardNotes.forEach(exclude);
    for (final SrsRevlogCardSource c in export.cardSources) {
      _cId.add(c.id);
      if (_excludedCards.contains(c.cardId) ||
          excludedDecks.contains(c.deckId)) {
        _addCard(SrsDonationContentKind.excluded, null, null, null, null);
        exclude(c.cardId, c.noteId);
        continue;
      }
      _idOfCard[c.cardId] = c.id;
      final SrsDonationCardWord? w = wordOfNote[c.noteId];
      if (w == null || w.headword.isEmpty) {
        _addCard(SrsDonationContentKind.none, null, null, null, null);
        continue;
      }
      final int chars = srsDonationCharCount(w.headword);
      final int scripts = srsDonationScriptsOf(w.headword);
      if (srsDonationTextIsPrivate(w.headword) ||
          srsDonationTextIsPrivate(w.reading)) {
        _addCard(SrsDonationContentKind.private, null, null, chars, scripts);
      } else {
        _addCard(
          SrsDonationContentKind.word,
          w.headword,
          w.reading.isEmpty ? null : w.reading,
          chars,
          scripts,
        );
      }
    }
  }

  final int _nextDayAtMs;
  final Map<String, Object?> _head;

  /// 未排除的卡：Fushi 卡 ID → 数字 id（查词的 `cardId` 只换这些）。
  final Map<String, int> _idOfCard = <String, int>{};

  /// 被排除的卡（Fushi 卡 ID，含不在 `.revlog` 里的）与它们上面的词：关联到它们或词键相同的查词标 `excluded`。
  final Set<String> _excludedCards = <String>{};
  final _ExcludedWords _excludedWords = _ExcludedWords();

  final List<int> _cId = <int>[];
  final List<int> _cKind = <int>[];
  final List<String?> _cHead = <String?>[];
  final List<String?> _cRead = <String?>[];
  final List<int?> _cChars = <int?>[];
  final List<int?> _cScripts = <int?>[];

  final List<int> _lDay = <int>[];
  final List<int> _lMs = <int>[];
  final List<int> _lKind = <int>[];
  final List<String?> _lHead = <String?>[];
  final List<String?> _lRead = <String?>[];
  final List<int?> _lChars = <int?>[];
  final List<int?> _lScripts = <int?>[];
  final List<int?> _lKeySrc = <int?>[];
  final List<int> _lSource = <int>[];
  final List<int> _lDwell = <int>[];
  final List<int?> _lCard = <int?>[];
  final List<List<List<String?>>?> _lCands = <List<List<String?>>?>[];

  /// 已写入的查词条数。
  int get lookupCount => _lDay.length;

  void _addCard(
    SrsDonationContentKind kind,
    String? headword,
    String? reading,
    int? chars,
    int? scripts,
  ) {
    _cKind.add(kind.index);
    _cHead.add(headword);
    _cRead.add(reading);
    _cChars.add(chars);
    _cScripts.add(scripts);
  }

  /// 追加一条查词（调用方按内核的 (时刻, 事件 ID) 顺序给）。
  void addLookup(SrsLookupEvent e) {
    final int rel = e.atMs - _nextDayAtMs;
    final int msInDay = rel % _dayMs; // Dart 的 % 对正除数恒非负：向下取整的余数。
    _lDay.add((rel - msInDay) ~/ _dayMs);
    _lMs.add(msInDay);
    _lSource.add(_indexOf(srsDonationContentSourceNames, e.source.wire));
    _lDwell.add(e.dwellMs);
    final String? card = e.cardId;
    if ((card != null && _excludedCards.contains(card)) ||
        _excludedWords.contains(e.headword, e.reading)) {
      // 黑名单①：被排除的词不出设备——只留时刻、来源、停留（误点过滤与「查词量」还用得上）。
      _lKind.add(SrsDonationContentKind.excluded.index);
      _lHead.add(null);
      _lRead.add(null);
      _lChars.add(null);
      _lScripts.add(null);
      _lKeySrc.add(null);
      _lCard.add(null);
      _lCands.add(null);
      return;
    }
    final bool private =
        srsDonationTextIsPrivate(e.headword) ||
        srsDonationTextIsPrivate(e.reading);
    _lKind.add(
      (private ? SrsDonationContentKind.private : SrsDonationContentKind.word)
          .index,
    );
    _lHead.add(private ? null : e.headword);
    _lRead.add(private || e.reading.isEmpty ? null : e.reading);
    _lChars.add(srsDonationCharCount(e.headword));
    _lScripts.add(srsDonationScriptsOf(e.headword));
    _lKeySrc.add(_indexOf(srsDonationContentKeySrcNames, e.keySource.wire));
    _lCard.add(card == null ? null : _idOfCard[card]);
    final List<List<String?>> cands = private
        ? const <List<String?>>[]
        : <List<String?>>[
            for (final SrsLookupKey k in e.candidates)
              if (!srsDonationTextIsPrivate(k.headword) &&
                  !srsDonationTextIsPrivate(k.reading) &&
                  !_excludedWords.contains(k.headword, k.reading))
                <String?>[k.headword, k.reading.isEmpty ? null : k.reading],
          ];
    _lCands.add(cands.isEmpty ? null : cands);
  }

  /// 名表里的下标。值都来自冻结码表的 Dart 枚举（[SrsLookupSource] / [SrsLookupKeySource] 的 `wire`），
  /// 名表与枚举对不上是编码错误，不是数据问题：直接抛。
  static int _indexOf(List<String> names, String wire) {
    final int i = names.indexOf(wire);
    if (i < 0) {
      throw StateError('donation content: `$wire` is not in $names');
    }
    return i;
  }

  /// gzip 压缩的明文 JSON。
  Uint8List finish() {
    final String json = jsonEncode(<String, Object?>{
      ..._head,
      'cards': <String, Object?>{
        'id': _cId,
        'kind': _cKind,
        'headword': _cHead,
        'reading': _cRead,
        'chars': _cChars,
        'scripts': _cScripts,
      },
      'lookups': <String, Object?>{
        'day': _lDay,
        'msInDay': _lMs,
        'kind': _lKind,
        'headword': _lHead,
        'reading': _lRead,
        'chars': _lChars,
        'scripts': _lScripts,
        'keySrc': _lKeySrc,
        'source': _lSource,
        'dwellMs': _lDwell,
        'cardId': _lCard,
        'candidates': _lCands,
      },
    });
    return Uint8List.fromList(GZipCodec(level: 9).encode(utf8.encode(json)));
  }
}

/// 导出、补传前复核共用同一份排除规则，包含没有复习记录的卡。
Future<({Set<String> decks, Map<String, String> notes})> srsDonationExclusions(
  SrsDbStore store,
  List<String> excludedDeckIds,
) async {
  final SrsDeckTree tree = await store.deckTree();
  final Set<String> excluded = <String>{
    for (final String d in excludedDeckIds)
      if (tree[d] != null) ...tree.subtree(d),
  };
  final Map<String, String> excludedCardNotes = await store
      .donationExcludedCardNotes();
  if (excluded.isNotEmpty) {
    final SrsColumns c = await store.cardColumnsWhere(
      const <String>['id', 'note_id'],
      <String, Object?>{'decks': excluded.toList()},
    );
    final SrsStringColumn id = c.strings('id');
    final SrsStringColumn note = c.strings('note_id');
    for (int r = 0; r < c.rows; r++) {
      excludedCardNotes[id[r]] = note[r];
    }
  }
  return (decks: excluded, notes: excludedCardNotes);
}

/// 读库建内容明文：[export] 是同一次导出的研究数据集（id 映射与卡范围以它为准），[excludedDeckIds] 是捐赠页排除的
/// 牌组（含子牌组；已删的牌组忽略）。被排除牌组里全部卡（含没复习过的）的词也要读：只在内存里用来藏查词，不写出。
/// 整库读（全部查词事件）：在后台 isolate 里调（`exportSrsDonationFile`）。
Future<Uint8List> buildSrsDonationContent({
  required SrsDbStore store,
  required SrsRevlogDatasetExport export,
  required List<String> excludedDeckIds,
  required String appVersion,
  required int exportedAtMs,
  void Function(Iterable<String> ids)? onExcludedCards,
}) async {
  final ({Set<String> decks, Map<String, String> notes}) exclusions =
      await srsDonationExclusions(store, excludedDeckIds);
  final Map<String, String> excludedCardNotes = exclusions.notes;
  final Set<String> excluded = exclusions.decks;
  onExcludedCards?.call(excludedCardNotes.keys);
  final List<String> notes = <String>{
    for (final SrsRevlogCardSource c in export.cardSources) c.noteId,
    ...excludedCardNotes.values,
  }.toList();
  final Map<String, SrsDonationCardWord> words =
      <String, SrsDonationCardWord>{};
  for (int i = 0; i < notes.length; i += _noteChunk) {
    final SrsColumns c = await store.noteColumns(
      const <String>['id', 'term_key', 'reading_key'],
      <String, Object?>{
        'ids': notes.sublist(i, (i + _noteChunk).clamp(0, notes.length)),
      },
    );
    final SrsStringColumn id = c.strings('id');
    final SrsStringColumn term = c.strings('term_key');
    final SrsStringColumn reading = c.strings('reading_key');
    for (int r = 0; r < c.rows; r++) {
      if (term[r].isEmpty) continue;
      words[id[r]] = (headword: term[r], reading: reading[r]);
    }
  }
  final SrsDonationContentEncoder enc = SrsDonationContentEncoder(
    export: export,
    wordOfNote: words,
    excludedDecks: excluded,
    excludedCardNotes: excludedCardNotes,
    appVersion: appVersion,
    exportedAtMs: exportedAtMs,
  );
  await for (final SrsLookupEvent e in store.lookupEventsAll()) {
    enc.addLookup(e);
  }
  return enc.finish();
}

/// 一次读多少条笔记的词（只三列，几千条一块）。
const int _noteChunk = 4000;
