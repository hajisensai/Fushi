import 'dart:typed_data';

/// 阅读器章节里「第 N 个字」的各套口径。
///
/// 同一个「第 N 个字」在阅读器里有好几种数法，以前全是裸 `int`，跨口径混用成类出 bug
/// （BUG-2333：收藏把学习单位当可匹配字符、音频把可匹配偏移拿学习单位总数去除）。现在
/// 每种口径一个 extension type，口径之间的换算**只**经 [ChapterTextMap]，编译期挡住混用。
///
/// 口径盘点（新增一种 = Rust `native/fushi_compute/src/parse/text_map.rs` 加一列 + 这里加
/// 一个 extension type）：
///
/// | 口径 | 数什么 | 谁在用 | Dart 类型 |
/// |---|---|---|---|
/// | 学习单位 | `countStudyChars`：无空格文字每码点一个、空格分词文字一个词一个，标点不计；逐文本节点断词 | DB `char_offset`、书签字符锚、书 / 有声书收藏的 `normCharOffset`（导航提示；视频收藏同名字段存的是毫秒）、JS `nodeStartOffsets` | [StudyOffset] |
/// | 章节纯文本学习字数 | 同一套 `countStudyChars`，但数在章节纯文本上（`chapterPlainText`：空白折叠、相邻文本节点直接拼接、**跨节点不断词**），不经映射表 | 导入时写进 `chaptersJson` 的章字数（统计字数、进度分母 `_chapterCharCounts`）、目录锚点 `charOffsetInChapter`、插图位置 | `int`（与学习单位只在空格分词文字的一个词被拆进相邻节点时不同，BUG-5736，随第 3 批迁移收口） |
/// | 可匹配字符 | `AudioTextNormalizer` 白名单 + 值折叠后的 UTF-16 码元；章节纯文本与映射表的可匹配文本逐码元相同 | 有声书 fragment `normCharStart/End`（匹配器在 `chapterPlainText` 上归一化）、JS `getMatchableOffset`、查词 cue 反查 | [MatchableOffset] |
/// | DOM 码元 | 单个文本节点内的 UTF-16 下标 | 只在 JS 引擎内部（Range / 选区），不过桥 | — |
/// | 搜索文本 | reader 文本节点直接拼接（不折叠空白）的 UTF-16 下标 | 全书搜索 `chapterSearchText` → JS `scrollToSearchMatch` | — |
/// | 收藏锚文本 | 去掉排版空白后的 UTF-16 码元 | 只在 `HighlightBridge` 的 JS 内部按文本找回收藏 | — |
/// | 章内分数 | 学习单位 / 章学习单位总数 | 阅读位置 `normCharOffset`（0..10000 定点）、页内 `progress`（0..1） | `int` / `double` |
///
/// 「—」的口径只在单一实现内部使用、不跨模块传递，不设类型；哪天要跨模块传，先在这里
/// 加类型与映射列。持久化里的 `char_offset`、收藏 / 高亮坐标是冻结口径：这些类型只包住
/// 现有语义，不改变它。
///
/// 「哪些文本算正文」所有口径共用一个判据：ruby 注释（`rt` / `rp` / `rtc`）与 `script` /
/// `style` / `template` / `noscript` 等从不渲染的元素（连同其中的文字）不算。Rust 只在
/// `native/fushi_compute/src/parse/epub.rs` 的 `is_non_body_text` 写一次（章节纯文本、映射表的文本节点序列、目录锚点、插图位置、
/// 全书搜索都问它），JS 只在 `selection.js` 的 `isNonBodyText` 写一次（分页 / 连续的正文
/// 遍历、VN 的 contentStream、选区都委托它）；两边对齐由共享夹具
/// `test/js/fixtures/chapter_text_map_cases.json` 钉住（Rust / Dart / JS 三侧读同一份）。
/// 这个判据在 G4 之前的 JS 侧只排除 `rt` / `rp`：`rtc` 直接带的文字（不在 `rt` 里的部分）
/// 当时算正文，按那个口径写进库的学习单位 / 可匹配坐标在含这类文字的章节里会一次性偏移
/// ——是一次性口径变更，随第 3 批迁移重算或校验（BUG-5739）。从不渲染的元素同理：此前
/// Rust 与 JS 分页 / 连续把它们的文字算正文（VN 只排除 `script` / `style`），按旧口径
/// 存的坐标在 body 带这类文字的章节里同样一次性偏移（BUG-5742）。
extension type const StudyOffset(int value) {
  bool operator <(StudyOffset other) => value < other.value;
  bool operator <=(StudyOffset other) => value <= other.value;
  bool operator >(StudyOffset other) => value > other.value;
  bool operator >=(StudyOffset other) => value >= other.value;

  /// 往后数 [units] 个学习单位。
  StudyOffset operator +(int units) => StudyOffset(value + units);

  /// 两个学习单位偏移之间隔了几个单位。
  int operator -(StudyOffset other) => value - other.value;
}

/// 可匹配字符偏移（见 [StudyOffset] 上的口径盘点）。
extension type const MatchableOffset(int value) {
  bool operator <(MatchableOffset other) => value < other.value;
  bool operator <=(MatchableOffset other) => value <= other.value;
  bool operator >(MatchableOffset other) => value > other.value;
  bool operator >=(MatchableOffset other) => value >= other.value;

  /// 往后数 [units] 个可匹配码元。
  MatchableOffset operator +(int units) => MatchableOffset(value + units);

  /// 两个可匹配偏移之间隔了几个码元。
  int operator -(MatchableOffset other) => value - other.value;
}

/// 学习单位区间 `[offset, offset + length)`。
typedef StudySpan = ({StudyOffset offset, int length});

/// 一章的坐标映射表：由 Rust 清洗链在产出章节 HTML 的同一次调用里生成
/// （`ReaderSanitizeNative.chapterDocument(...)`），与下发给 WebView 的 DOM
/// 同源。文本节点序列 = JS 引擎 `createWalker` 走的序列（body 下文本节点，跳过 ruby 注释
/// `rt` / `rp` / `rtc` 子树），学习单位逐节点断词——与 JS `countChars(node.textContent)` 同口径。
///
/// JS 引擎启动时拿 [studyUnitCount] / [matchableLength] 与自己数出来的对账，不一致就上报
/// （`onTextMapMismatch`）：映射表与运行时 DOM 失步会让所有消费方一起错，必须看得见。
final class ChapterTextMap {
  ChapterTextMap._(
    this.matchableText,
    this._studyStarts,
    this._studyEnds,
    this.studyUnitCount,
  );

  /// 解 Rust `TextMap::encode` 的字节：`u32 n`、`u32 study_total`、`n × u16` 可匹配文本、
  /// `n × u32` 学习起点、`n × u32` 学习终点（小端）。
  factory ChapterTextMap.decode(Uint8List bytes) {
    final ByteData data = ByteData.sublistView(bytes);
    final int n = data.getUint32(0, Endian.little);
    final int studyTotal = data.getUint32(4, Endian.little);
    if (bytes.length != 8 + n * 10) {
      throw FormatException(
        'chapter text map: ${bytes.length} bytes for $n matchable units',
      );
    }
    final Uint16List text = Uint16List(n);
    final Uint32List starts = Uint32List(n);
    final Uint32List ends = Uint32List(n);
    int at = 8;
    for (int i = 0; i < n; i++, at += 2) {
      text[i] = data.getUint16(at, Endian.little);
    }
    for (int i = 0; i < n; i++, at += 4) {
      starts[i] = data.getUint32(at, Endian.little);
    }
    for (int i = 0; i < n; i++, at += 4) {
      ends[i] = data.getUint32(at, Endian.little);
    }
    return ChapterTextMap._(
      String.fromCharCodes(text),
      starts,
      ends,
      studyTotal,
    );
  }

  /// 本章可匹配文本（下标即 [MatchableOffset]）。
  final String matchableText;

  /// 每个可匹配码元所在码点的学习单位起点 / 终点（终点 = 起点 + 该码点是否收尾一个单位）。
  final Uint32List _studyStarts;
  final Uint32List _studyEnds;

  /// 整章学习单位总数。
  final int studyUnitCount;

  /// 可匹配文本的码元数。
  int get matchableLength => matchableText.length;

  /// 可匹配区间 `[start, end)` 对应的学习单位区间。区间越界、为空、首尾落在代理对中间时
  /// 返回 null。不按文本重新匹配：fragment 可能是模糊 / ASR 匹配出来的，这里只换算坐标。
  StudySpan? studySpanOfMatchable(MatchableOffset start, MatchableOffset end) {
    final int s = start.value;
    final int e = end.value;
    if (s < 0 ||
        e <= s ||
        e > matchableText.length ||
        !_isCodePointBoundary(s) ||
        !_isCodePointBoundary(e)) {
      return null;
    }
    final int studyStart = _studyStarts[s];
    return (
      offset: StudyOffset(studyStart),
      length: _studyEnds[e - 1] - studyStart,
    );
  }

  /// 第一个学习单位起点不小于 [offset] 的可匹配码元；没有就是章末。
  MatchableOffset matchableFrom(StudyOffset offset) {
    // 起点单调不减。
    int lo = 0;
    int hi = _studyStarts.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (_studyStarts[mid] < offset.value) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return MatchableOffset(lo);
  }

  /// 学习单位区间覆盖的可匹配文本（[studySpanOfMatchable] 的逆）。区间首尾不恰好落在某个
  /// 可匹配字符的学习单位边界上（越界、落在标点 / 词中）时返回 null。
  String? matchableTextOfStudySpan(StudySpan span) {
    final int offset = span.offset.value;
    final int length = span.length;
    if (offset < 0 || length <= 0 || _studyEnds.isEmpty) return null;
    final int end = offset + length;
    final int start = matchableFrom(span.offset).value;
    if (start >= _studyEnds.length || _studyStarts[start] != offset) {
      return null;
    }
    // 最后一个落在区间里的码元之后：终点 <= end，且起点 < end（起点、终点都单调不减）。
    // 只看终点会把紧跟在区间后面那个多码点词的首码点也算进来——它还没收尾，终点仍等于
    // 区间终点。
    int lo = start;
    int hi = _studyEnds.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (_studyEnds[mid] <= end && _studyStarts[mid] < end) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final int stop = lo;
    if (stop <= start || _studyEnds[stop - 1] != end) return null;
    return matchableText.substring(start, stop);
  }

  /// [needle]（已按可匹配口径归一化）在本章的全部出现起点，升序，允许重叠。空串返回空表。
  List<MatchableOffset> matchableOccurrences(String needle) {
    if (needle.isEmpty) return const <MatchableOffset>[];
    final List<MatchableOffset> out = <MatchableOffset>[];
    for (
      int at = matchableText.indexOf(needle);
      at >= 0;
      at = matchableText.indexOf(needle, at + 1)
    ) {
      out.add(MatchableOffset(at));
    }
    return out;
  }

  /// [needle]（已归一化）在本章**只出现一次**时它的学习单位区间；没出现或出现多次返回
  /// null（多处命中不猜）。
  StudySpan? studySpanOfUniqueText(String needle) {
    if (needle.isEmpty) return null;
    final int start = matchableText.indexOf(needle);
    if (start < 0 || matchableText.indexOf(needle, start + 1) >= 0) return null;
    return studySpanOfMatchable(
      MatchableOffset(start),
      MatchableOffset(start + needle.length),
    );
  }

  bool _isCodePointBoundary(int offset) =>
      offset == matchableText.length ||
      matchableText.codeUnitAt(offset) < 0xdc00 ||
      matchableText.codeUnitAt(offset) > 0xdfff;
}
