import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/epub/epub_book.dart';

/// 一条 cue 的显示文本：正文原文（命中时）或听写稿，外加落在这段原文里的
/// ruby（区间相对 [text]）。未命中 / 无 EPUB 时 [rubies] 为空。
class LyricsCueText {
  const LyricsCueText(this.text, this.rubies);

  const LyricsCueText.plain(String text)
    : this(text, const <EpubRubyAnnotation>[]);

  final String text;
  final List<EpubRubyAnnotation> rubies;
}

/// 两条 cue 之间的未认领正文至少这么多个有读音的字才整段在歌词页灰显
/// （[LyricsCueTextResolver.skippedTextBetween]）。门槛只滤有读音的字（模糊命中
/// 漏掉的词尾）：缝里夹着的整段只有符号的段落（「…………」「――」「◇」）两侧
/// 歌词行都不认领，不论缝里有没有漏掉的字都照样灰显。
const int kLyricsSkippedTextMinChars = 2;

/// Resolves display text without changing transcript cues or their token timing.
/// Uses the same ruby-free chapter text and UTF-16 normalization as the matcher.
///
/// 章文本走 [EpubBook.chapterPlainTextWithRuby]——与 `chapterPlainText` 逐码元
/// 相同，顺手带回 ruby 区间，歌词页才能把振假名画回去（[resolveForCue]）。
class LyricsCueTextResolver {
  LyricsCueTextResolver(this.book);

  final EpubBook book;
  final Map<int, _Chapter> _chapters = <int, _Chapter>{};

  String textForCue(AudioCue cue) => resolveForCue(cue).text;

  LyricsCueText resolveForCue(AudioCue cue) {
    final SubtitleRematchFragment? fragment = SubtitleRematchCodec.tryDecode(
      cue.textFragmentId,
    );
    if (fragment == null ||
        fragment.sectionIndex < 0 ||
        fragment.sectionIndex >= book.chapters.length ||
        fragment.normCharStart < 0 ||
        fragment.normCharEnd <= fragment.normCharStart) {
      return LyricsCueText.plain(cue.text);
    }

    int start = fragment.normCharStart;
    int remaining = fragment.normCharEnd - start;
    final StringBuffer result = StringBuffer();
    final List<EpubRubyAnnotation> rubies = <EpubRubyAnnotation>[];
    for (
      int section = fragment.sectionIndex;
      section < book.chapters.length;
      section++
    ) {
      final _Chapter chapter = _chapter(section);
      final String normalized = chapter.norm.text;
      final bool first = section == fragment.sectionIndex;
      if (first &&
          (start >= normalized.length || !_isBoundary(normalized, start))) {
        return LyricsCueText.plain(cue.text);
      }
      final int available = normalized.length - start;
      // 句首开括号 / 破折号（「『――…）被归一化剥掉、落在匹配区间之外——按
      // [_gapSplit] 往回补上，歌词行才是「月が替わると…」而不是缺了左括号的半句。
      final int from = first ? _headStart(chapter, start) : 0;
      if (remaining <= available) {
        final int end = start + remaining;
        if (!_isBoundary(normalized, end)) return LyricsCueText.plain(cue.text);
        // 句末标点 / 闭括号 / 破折号（。」』！？…――）同样被归一化剥掉：matcher 的
        // 区间止于最后一个「有读音」的字，直接按它截取正文会让每行都丢掉句号（用户
        // 2026-10-04 报「歌词模式没有标点」）。往后补到 [_gapSplit] 的切点。
        final int to = _tailEnd(chapter, end);
        _collectRubies(rubies, chapter, from, to, result.length);
        result.write(chapter.text.substring(from, to));
        return LyricsCueText(result.toString(), rubies);
      }
      // The matcher concatenates chapters; a cue may span chapter boundaries.
      // Keep intervening punctuation, but never clamp an invalid end to the book.
      _collectRubies(rubies, chapter, from, chapter.text.length, result.length);
      result.write(chapter.text.substring(from));
      remaining -= available;
      start = 0;
    }
    return LyricsCueText.plain(cue.text);
  }

  /// 片段视频导出的画面文本：把一组**同章、按播放序**的 cue 连同用户选区，取成首尾
  /// 相接的正文段（带 ruby），返回与 [cues] 同下标的段。
  ///
  /// 覆盖契约（导出「选区的字一个不少，可以多」）：各段拼起来 ⊇ 选区正文 ∪ 每条 cue
  /// 的正文。
  /// - 首段起点取「首条 cue 起点」与「选区起点」中靠前者，末段终点取「各 cue 终点」
  ///   与「选区终点」中靠后者；首尾按歌词行同一规则补回开括号 / 句末标点。
  /// - 相邻两段的切点 = 后一条 cue 的行首：两条 cue 之间没被任何 cue 认领的正文
  ///   （跳读、ASR 漏转）归前一段，不丢、也不另起不计时的段。
  /// - 切点 / 首尾落在 ruby 基底内部时向外挪到整颗 ruby 的边界：读音不被切开，
  ///   也不因切开而丢掉（[_collectRubies] 会丢弃被切开的 ruby）。
  ///
  /// [selectionSectionIndex] / [selectionNormStart] / [selectionNormEnd] 是选区的
  /// 归一化区间（与 cue `normCharStart/End` 同口径，章内坐标）；与 cue 不同章或
  /// 区间非法时忽略选区。任一 cue 没有 fushi-cue 区间、跨章、区间非法时返回 null：
  /// 调用方退回 cue 自带文本（字幕合成书的正文本来就是 cue 文本）。
  List<LyricsCueText>? resolveClipSegments({
    required List<AudioCue> cues,
    int? selectionSectionIndex,
    int? selectionNormStart,
    int? selectionNormEnd,
  }) {
    if (cues.isEmpty) return null;
    final List<SubtitleRematchFragment> fragments = <SubtitleRematchFragment>[];
    for (final AudioCue cue in cues) {
      final SubtitleRematchFragment? f = SubtitleRematchCodec.tryDecode(
        cue.textFragmentId,
      );
      if (f == null ||
          (fragments.isNotEmpty &&
              f.sectionIndex != fragments.first.sectionIndex) ||
          f.normCharStart < 0 ||
          f.normCharEnd <= f.normCharStart) {
        return null;
      }
      fragments.add(f);
    }
    final int section = fragments.first.sectionIndex;
    if (section < 0 || section >= book.chapters.length) return null;
    final _Chapter chapter = _chapter(section);
    final String normalized = chapter.norm.text;
    for (final SubtitleRematchFragment f in fragments) {
      if (f.normCharEnd > normalized.length ||
          !_isBoundary(normalized, f.normCharStart) ||
          !_isBoundary(normalized, f.normCharEnd)) {
        return null;
      }
    }

    int startNorm = fragments.first.normCharStart;
    int endNorm = fragments.first.normCharEnd;
    for (final SubtitleRematchFragment f in fragments) {
      if (f.normCharStart < startNorm) startNorm = f.normCharStart;
      if (f.normCharEnd > endNorm) endNorm = f.normCharEnd;
    }
    final int? selStart = selectionNormStart;
    final int? selEnd = selectionNormEnd;
    if (selectionSectionIndex == section &&
        selStart != null &&
        selEnd != null &&
        selStart >= 0 &&
        selEnd > selStart &&
        selEnd <= normalized.length &&
        _isBoundary(normalized, selStart) &&
        _isBoundary(normalized, selEnd)) {
      if (selStart < startNorm) startNorm = selStart;
      if (selEnd > endNorm) endNorm = selEnd;
    }

    final int from = _rubyStartAt(chapter, _headStart(chapter, startNorm));
    final int to = _rubyEndAt(chapter, _tailEnd(chapter, endNorm));
    if (to <= from) return null;

    final List<int> cuts = <int>[from];
    for (int i = 1; i < fragments.length; i++) {
      int cut = _rubyEndAt(
        chapter,
        _headStart(chapter, fragments[i].normCharStart),
      );
      if (cut < cuts.last) cut = cuts.last;
      if (cut > to) cut = to;
      cuts.add(cut);
    }
    cuts.add(to);

    return <LyricsCueText>[
      for (int i = 0; i < fragments.length; i++)
        _segment(chapter, cuts[i], cuts[i + 1]),
    ];
  }

  static LyricsCueText _segment(_Chapter chapter, int from, int to) {
    final List<EpubRubyAnnotation> rubies = <EpubRubyAnnotation>[];
    _collectRubies(rubies, chapter, from, to, 0);
    return LyricsCueText(chapter.text.substring(from, to), rubies);
  }

  /// [offset] 落在某颗 ruby 基底内部时挪到它的起点，否则原样返回。
  static int _rubyStartAt(_Chapter chapter, int offset) {
    for (final EpubRubyAnnotation r in chapter.rubies) {
      if (r.start >= offset) break;
      if (offset < r.end) return r.start;
    }
    return offset;
  }

  /// [offset] 落在某颗 ruby 基底内部时挪到它的终点，否则原样返回。
  static int _rubyEndAt(_Chapter chapter, int offset) {
    for (final EpubRubyAnnotation r in chapter.rubies) {
      if (r.start >= offset) break;
      if (offset < r.end) return r.end;
    }
    return offset;
  }

  /// 两条相邻 cue 之间**没有任何 cue 认领**的正文（朗读者跳读，或合缝也认领不下
  /// 的 ASR 漏转），按歌词行同一取法带回 ruby；没有这样的正文返回 null。
  ///
  /// 只在同章、区间都合法、[prev] 止于 [next] 起点之前时产生——跨章、开头结尾、
  /// 区间重叠或乱序一律不算。文本区间与两侧歌词行首尾相接：从 [prev] 补完收尾
  /// 标点之后起，到 [next] 往回补的开括号之前止，再去掉两端空白。段内的标点缝
  /// 被 [_gapSplit] 分给两侧歌词行、取出来是空串；夹在段落之间、两侧都不认领的
  /// 整段符号（「…………」）留下来（用户反馈 Mvgfc0Ervz：单独成段的省略号 / 引号
  /// 此前因「标点算 0 字」整段被丢）。缝里有读音的字为 1 ~
  /// [kLyricsSkippedTextMinChars] - 1 个（模糊命中漏掉的词尾字）时只滤掉这几个
  /// 字所在的段落，区间里不含有读音字的整段符号仍照常返回
  /// （[_symbolOnlyParagraphs]）——门槛按要显示的文本算，不按整条缝。
  ///
  /// 纯显示：不改 cue、不改匹配区间，统计 / 制卡 / 高亮仍只认 cue 区间，所以
  /// 已落库的书不用重新对齐就能看到。
  LyricsCueText? skippedTextBetween(AudioCue prev, AudioCue next) {
    final SubtitleRematchFragment? a = SubtitleRematchCodec.tryDecode(
      prev.textFragmentId,
    );
    final SubtitleRematchFragment? b = SubtitleRematchCodec.tryDecode(
      next.textFragmentId,
    );
    if (a == null ||
        b == null ||
        a.sectionIndex != b.sectionIndex ||
        a.sectionIndex < 0 ||
        a.sectionIndex >= book.chapters.length ||
        a.normCharStart < 0 ||
        a.normCharEnd <= a.normCharStart ||
        b.normCharEnd <= b.normCharStart) {
      return null;
    }
    final int readingChars = b.normCharStart - a.normCharEnd;
    if (readingChars < 0) return null;
    final _Chapter chapter = _chapter(a.sectionIndex);
    final String normalized = chapter.norm.text;
    final int gapStart = a.normCharEnd;
    final int gapEnd = b.normCharStart;
    if (gapEnd >= normalized.length ||
        !_isBoundary(normalized, gapStart) ||
        !_isBoundary(normalized, gapEnd)) {
      return null;
    }
    final String text = chapter.text;
    int from = _tailEnd(chapter, gapStart);
    int to = _headStart(chapter, gapEnd);
    if (readingChars > 0 && readingChars < kLyricsSkippedTextMinChars) {
      return _symbolOnlyParagraphs(chapter, from, to, gapStart, gapEnd);
    }
    while (from < to && _isBlank(text.codeUnitAt(from))) {
      from++;
    }
    while (to > from && _isBlank(text.codeUnitAt(to - 1))) {
      to--;
    }
    if (from >= to) return null;
    final List<EpubRubyAnnotation> rubies = <EpubRubyAnnotation>[];
    _collectRubies(rubies, chapter, from, to, 0);
    return LyricsCueText(text.substring(from, to), rubies);
  }

  /// `[from, to)` 里所有不含有读音字（归一化下标 `[gapStart, gapEnd)`）的整段
  /// 段落（两端都落在段落边界上），各自去掉两端空白后按原顺序拼起来；没有返回
  /// null。用于缝里只有模糊命中漏掉的零星字时：滤掉那几个字所在的段落，两侧都
  /// 不认领的整段符号照样灰显。
  static LyricsCueText? _symbolOnlyParagraphs(
    _Chapter chapter,
    int from,
    int to,
    int gapStart,
    int gapEnd,
  ) {
    final String text = chapter.text;
    final List<int> starts = chapter.norm.starts;
    final StringBuffer result = StringBuffer();
    final List<EpubRubyAnnotation> rubies = <EpubRubyAnnotation>[];
    int? previous;
    for (final int e in chapter.blockEnds) {
      if (e < from) continue;
      if (e > to) break;
      final int? begin = previous;
      previous = e;
      if (begin == null || begin >= e) continue;
      bool hasReading = false;
      for (int i = gapStart; i < gapEnd; i++) {
        if (starts[i] >= begin && starts[i] < e) {
          hasReading = true;
          break;
        }
      }
      if (hasReading) continue;
      int s = begin;
      int t = e;
      while (s < t && _isBlank(text.codeUnitAt(s))) {
        s++;
      }
      while (t > s && _isBlank(text.codeUnitAt(t - 1))) {
        t--;
      }
      if (s >= t) continue;
      _collectRubies(rubies, chapter, s, t, result.length);
      result.write(text.substring(s, t));
    }
    if (result.isEmpty) return null;
    return LyricsCueText(result.toString(), rubies);
  }

  static bool _isBlank(int c) =>
      c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d || c == 0x3000;

  /// 把章内 `[from, to)` 里的 ruby 平移到输出坐标（输出已有 [offset] 码元）。
  /// 被 cue 边界切开的 ruby 丢弃：半个基底配整个读音比没有更糟。
  static void _collectRubies(
    List<EpubRubyAnnotation> out,
    _Chapter chapter,
    int from,
    int to,
    int offset,
  ) {
    for (final EpubRubyAnnotation r in chapter.rubies) {
      if (r.end <= from) continue;
      if (r.start >= to) break;
      if (r.start < from || r.end > to) continue;
      out.add(
        EpubRubyAnnotation(
          start: r.start - from + offset,
          end: r.end - from + offset,
          reading: r.reading,
        ),
      );
    }
  }

  _Chapter _chapter(int section) {
    final _Chapter? cached = _chapters.remove(section);
    final _Chapter value = cached ?? _Chapter.parse(book, section);
    _chapters[section] = value;
    while (_chapters.length > 3) {
      _chapters.remove(_chapters.keys.first);
    }
    return value;
  }

  /// 从归一化下标 [normStart] 起的那条歌词行，在正文里的起点：往回认领它前面
  /// 那段无读音缝隙里 [_gapSplit] 切点之后的部分（开括号、行首破折号……），
  /// 再跳过行首空白。
  static int _headStart(_Chapter chapter, int normStart) {
    final int gapTo = chapter.norm.starts[normStart];
    final int gapFrom = normStart > 0 ? chapter.norm.ends[normStart - 1] : 0;
    int i = _gapSplit(chapter, gapFrom, gapTo, forNextLine: true);
    while (i < gapTo && _isBlank(chapter.text.codeUnitAt(i))) {
      i++;
    }
    return i;
  }

  /// 止于归一化下标 [normEnd]（不含）的那条歌词行，在正文里的终点：往后认领
  /// 它后面那段无读音缝隙里 [_gapSplit] 切点之前的部分（句末标点、闭括号、
  /// 省略号、破折号……）。
  static int _tailEnd(_Chapter chapter, int normEnd) {
    final int gapFrom = chapter.norm.ends[normEnd - 1];
    final int gapTo = normEnd < chapter.norm.text.length
        ? chapter.norm.starts[normEnd]
        : chapter.text.length;
    return _gapSplit(chapter, gapFrom, gapTo, forNextLine: false);
  }

  /// 两个有读音的字之间那段缝隙 `[gapFrom, gapTo)`（只含标点 / 符号 / 空白，
  /// 归一化把它们全剥了）归前后两行的切点：前一行认领切点之前
  /// （[forNextLine] = false 求的切点）、后一行认领切点之后（[forNextLine] =
  /// true 求的切点）。
  ///
  /// 优先切在段落边界（章纯文本不含段落分隔符，边界记在 `blockEnds`）：前一行
  /// 止于缝隙里**第一个**段落边界，后一行起于**最后一个**——缝隙里夹着整段只有
  /// 符号的段落（场景分隔「◇」「＊＊＊」）时两边都不认领它，下一行不会变成
  /// 「◇「誰だ」」。缝隙里只有一个段落边界时两个切点重合，不丢字也不重复。
  /// 没有段落边界时两行共用同一个切点：第一个空白处；其次第一个开括号前；都
  /// 没有则整段归前一行（句末的「。――」「……」、句中的「、」）。不按白名单逐个
  /// 收标点：此前白名单漏了破折号，补到「――」就停，后面的闭引号也跟着丢。
  static int _gapSplit(
    _Chapter chapter,
    int gapFrom,
    int gapTo, {
    required bool forNextLine,
  }) {
    int? split;
    for (final int e in chapter.blockEnds) {
      if (e > gapTo) break;
      if (e < gapFrom) continue;
      split = e;
      if (!forNextLine) break;
    }
    if (split != null) return split;
    final String text = chapter.text;
    for (int i = gapFrom; i < gapTo; i++) {
      final int c = text.codeUnitAt(i);
      if (_isBlank(c) || _kOpening.contains(c)) return i;
    }
    return gapTo;
  }

  static final Set<int> _kOpening = '「『（(［[｛{【〔〈《〖〘〚“‘〝«‹'.codeUnits.toSet();

  static bool _isBoundary(String text, int offset) =>
      offset == text.length ||
      text.codeUnitAt(offset) < 0xdc00 ||
      text.codeUnitAt(offset) > 0xdfff;
}

class _Chapter {
  const _Chapter({
    required this.text,
    required this.norm,
    required this.rubies,
    required this.blockEnds,
  });

  factory _Chapter.parse(EpubBook book, int section) {
    final EpubPlainTextWithRuby chapter = book.chapterPlainTextWithRuby(
      section,
    );
    return _Chapter(
      text: chapter.text,
      norm: AudioTextNormalizer.normalizeWithOffsets(chapter.text),
      rubies: chapter.rubies,
      blockEnds: chapter.blockEnds,
    );
  }

  final String text;
  final NormalizedTextWithOffsets norm;
  final List<EpubRubyAnnotation> rubies;

  /// 段落边界（升序，章纯文本坐标）。
  final List<int> blockEnds;
}
