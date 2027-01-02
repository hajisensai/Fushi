/// 纯文本小说的章节标题识别：输入整本书的行，输出「哪几行是标题、是卷还是章」。
///
/// TXT 没有结构，标题只能从行的写法认。写法分两档：
///
/// - **带计数词的**（`第1章 …`、`第十二回`、`卷五`、`Chapter 3`）：写法本身就说明
///   它是标题，全书有两处以上即采用。计数词后面直接接字的（`第二部风云`）正文里也有
///   （`第二部手机响了`），单看一行分不清，按整本书的编号、位置与排版判断
///   （[_resolveGluedChapters]、[_resolveGluedVolumes]）；
/// - **只有编号 / 符号的**（`12`、`1、标题`、`一、标题`、`☆、标题`）：正文里的列表
///   长得一样，所以只在全书没有带计数词的标题时才看，并且编号必须基本连续、标题
///   之间要有成章的正文（[_isChapterSequence]）。
///
/// 认不出来就返回空表，由调用方按字数切——宁可没有目录，也不把正文行当成章名。
/// 自动认错的书由用户在导入时改选写法或自己写正则（[TextChapterRule]）。
library;

import 'dart:convert';

import 'package:fushi_compute/fushi_compute.dart'
    show fullwidthAsciiToHalfwidth;

/// 标题在目录里的层级。
enum TextHeadingLevel { volume, chapter }

/// 一处标题：[line] 是它在输入行里的下标，[title] 是去掉首尾空白的原文。
typedef TextHeading = ({int line, String title, TextHeadingLevel level});

/// 标题最多多少个字符（按码点）。更长的一律当正文。
const int kMaxHeadingChars = 40;

/// 没有全角字符的标题放宽到这么多：英文章名同样的意思要写长得多。
const int kMaxLatinHeadingChars = 60;

/// 没有计数词的写法至少要有几处、相邻两处之间的正文中位数至少多少字。
const int _kWeakMinHits = 3;
const int _kWeakMinMedianBody = 300;

/// 连续多少个「章」之间没有任何正文，就算书里自带的目录页。
const int _kContentsMinRun = 3;

/// 用户能选的标题写法。[name] 随书落库（[TextChapterRule.encode]），不改名。
enum TextChapterFormat {
  /// 自动识别（默认，所有不给用户选的入口都用它）。
  automatic,

  /// 带计数词：`第1章 …`、`第十二回`、`Chapter 3`。
  counted,

  /// 编号 + 标题：`1、标题`、`一、标题`。
  numberedTitle,

  /// 只有编号：`12`、`一百七十`。
  numberOnly,

  /// 符号开头：`☆、标题`。
  symbol,

  /// 用户写的正则（[TextChapterRule.pattern]）。
  custom,

  /// 不识别，按字数切。
  none,
}

/// 一本书按哪种写法认标题。除 [TextChapterFormat.automatic] 外都是用户的明确选择，
/// 选了就照办，不再做「像不像一本书的章」的把关。
class TextChapterRule {
  const TextChapterRule(this.format) : pattern = '';

  const TextChapterRule.custom(this.pattern)
    : format = TextChapterFormat.custom;

  static const TextChapterRule automatic = TextChapterRule(
    TextChapterFormat.automatic,
  );

  final TextChapterFormat format;

  /// [TextChapterFormat.custom] 的正则：去掉首尾空白的一行里能匹配到就是标题。
  final String pattern;

  /// 随书保存的形状：OPF 的 [kTextChapterRuleMetaName] 与 `epub_books.text_chapter_rule`
  /// 存同一串。
  String encode() => jsonEncode(<String, String>{
    'format': format.name,
    if (format == TextChapterFormat.custom) 'pattern': pattern,
  });

  /// [encode] 的逆；没存过、读不懂（更新的版本加的写法、坏数据、编译不过的正则）为
  /// null。存的串会从外来书包的 OPF 进库，不能当它一定是导入框验过的。
  static TextChapterRule? tryDecode(String? stored) {
    if (stored == null) return null;
    final Object? value;
    try {
      value = jsonDecode(stored);
    } on FormatException {
      return null;
    }
    if (value is! Map<String, Object?>) return null;
    final TextChapterFormat? format = TextChapterFormat.values
        .asNameMap()[value['format']];
    if (format != TextChapterFormat.custom) {
      return format == null ? null : TextChapterRule(format);
    }
    final Object? pattern = value['pattern'];
    if (pattern is! String || pattern.isEmpty) return null;
    try {
      RegExp(pattern);
    } on FormatException {
      return null;
    }
    return TextChapterRule.custom(pattern);
  }

  @override
  bool operator ==(Object other) =>
      other is TextChapterRule &&
      other.format == format &&
      other.pattern == pattern;

  @override
  int get hashCode => Object.hash(format, pattern);
}

/// 生成的 EPUB 在 OPF 里用 `<meta name=… content=…>` 带着自己的分章写法：导入时进库，
/// 互联 / 云同步 / 服务端传的就是这份包，不用另外传。写进用户文件，不改名。
const String kTextChapterRuleMetaName = 'fushi:text-chapter-rule';

/// 用户正则认的标题最多多少个字符：比自动识别宽，但不让 `.*` 把整段正文当章名。
const int kMaxCustomHeadingChars = 100;

/// 文本拆成行：去 BOM、统一换行。预览与转换用同一份，行下标才对得上。
List<String> textBookLines(String content) =>
    (content.startsWith('\uFEFF') ? content.substring(1) : content)
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n');

/// 按 [rule] 识别 [lines] 里的章节标题，按行序返回；没有就是空表。
///
/// 自定义正则写错时抛 [FormatException]。
List<TextHeading> detectTextHeadings(
  List<String> lines, {
  TextChapterRule rule = TextChapterRule.automatic,
}) {
  switch (rule.format) {
    case TextChapterFormat.none:
      return const <TextHeading>[];
    case TextChapterFormat.custom:
      return _customHeadings(lines, RegExp(rule.pattern));
    case TextChapterFormat.numberedTitle:
      return _withNamed(_largest(_weakGroups(lines).sublist(0, 2)), lines);
    case TextChapterFormat.numberOnly:
      return _withNamed(_largest(_weakGroups(lines).sublist(2, 4)), lines);
    case TextChapterFormat.symbol:
      return _withNamed(_weakGroups(lines)[4], lines);
    case TextChapterFormat.automatic:
    case TextChapterFormat.counted:
      final List<_Hit> kept = _dropStrayNamed(
        _resolveGluedVolumes(
          _dropRepeatedTitles(
            _dropContentsPages(_strongHits(lines), lines),
            lines,
          ),
          lines,
        ),
        lines,
      );
      final int structural = kept
          .where((_Hit h) => h.kind != _Kind.named)
          .length;
      final bool counted = rule.format == TextChapterFormat.counted;
      if (structural >= (counted ? 1 : 2)) {
        return <TextHeading>[
          for (final _Hit h in _joinTitleLines(kept, lines)) h.heading,
        ];
      }
      if (counted) return const <TextHeading>[];
      return _withNamed(
        _largest(<List<_Hit>>[
          for (final List<_Hit> group in _weakGroups(lines))
            if (_isChapterSequence(group, lines)) group,
        ]),
        lines,
      );
  }
}

List<TextHeading> _customHeadings(List<String> lines, RegExp pattern) {
  final List<TextHeading> headings = <TextHeading>[];
  for (int i = 0; i < lines.length; i++) {
    if (lines[i].length > kMaxCustomHeadingChars * 4) continue;
    final String text = lines[i].trim();
    if (text.isEmpty || text.runes.length > kMaxCustomHeadingChars) continue;
    if (pattern.hasMatch(text)) {
      headings.add((line: i, title: text, level: TextHeadingLevel.chapter));
    }
  }
  return headings;
}

/// 一条目录标题 [title] 自己写明了是卷（`第一卷 …`、`卷五`、`Part 2`）。
bool isVolumeTitle(String title) =>
    _strongHit(0, title.trim())?.kind == _Kind.volume;

// ── 写法 ─────────────────────────────────────────────────────────────────────

const String _num =
    r'0-9０-９〇零○一二两兩三四五六七八九十百千万萬'
    r'壹贰貳叁參肆伍陆陸柒捌玖拾佰仟廿卅';

/// 计数词之后：行尾、空白或分隔符。
const String _sep = r'(?=$|[\s:：、，,.．·・\-—–_~～|(（【\[《「『])';

/// 计数词后面隔开了：[_sep]，或收掉行首装饰的括号（`【第一章】`）。
final RegExp _sepRe = RegExp('^(?:$_sep|[\\])）】〕〗」』〉］])');

/// 标题不拿逗号隔开：`第三集，他就死了`、`第三章，他就死了` 多半是正文，与直接接字同等
/// 对待；顿号后紧跟另一个带计数词的编号（`第一部、第二部他都买了`）也是正文并列。
final RegExp _titleSepRe = RegExp(
  '^(?![，,]|、\\s*(?:第\\s*)?[$_num]{1,9}\\s*'
  '[卷巻部篇集编編章回囘话話幕节節])(?:${_sepRe.pattern})',
);

/// 编号后面只剩标点、括号：没有章名。
final RegExp _emptyTitleRe = RegExp(r'^[\s:：、.．\])）】〕〗」』〉］]*$');

/// 标题前的装饰：`☆、第一章`、`【第一章】`、`正文 第一章`。
final RegExp _decoration = RegExp(
  r'^(?:[☆★✦✧◆◇■□●○▲△※#=\-—*]+[\s、.．]*)?'
  r'(?:正文[\s:：、]*)?'
  r'[【〔〖「『〈［\[]?\s*',
);

final RegExp _chapterRe = RegExp(
  '^第\\s{0,4}([$_num]{1,9})\\s{0,4}'
  r'(章|[回囘](?![合来來事去])|[话話](?![说說])|幕(?!后|後)|[节節](?![课課目]))',
);

/// `第二十章` 写在卷名后面（`第一卷 风云 第一章 起始`）：整行是一章，不是卷。
final RegExp _innerChapterRe = RegExp(
  '[\\s:：·・\\-—]第\\s?[$_num]{1,9}\\s?[章回话話]',
);

/// 组 1、2：`第N卷` 的编号与计数词；组 3：`卷N` 的编号；组 4：`上卷` 的计数词。
final RegExp _volumeRe = RegExp(
  '^(?:第\\s{0,4}([$_num]{1,9})\\s{0,4}'
  r'([卷巻]|部(?![分门門队隊属屬件落位名首])|篇(?![张張章幅])|集(?![合团團结結])|[编編])'
  '|[卷巻]\\s?([$_num]{1,9})$_sep'
  '|[上中下]([卷巻部篇集])$_sep)',
);

final RegExp _namedRe = RegExp(
  r'^(?:楔子|引子|引言|序[章幕言曲]?|自序|代序|前言|[终終][章幕]|最[终終]章|尾[声聲]'
  r'|[后後][记記]|番外篇?|外[传傳]|[间間]章|幕[间間]|[附付][录錄録]'
  r'|[完结結][本][感][言]|プロローグ|エピローグ|あとがき|まえがき'
  // 「閒話，吃茶吃水的」是正文，后面只认空白、编号与冒号。
  '|[閑閒][话話](?=\$|[\\s:：$_num]))'
  '(?=\$|[\\s:：、，,.．·・\\-—–_~～|(（【\\[《「『]|[$_num])',
);

final RegExp _englishRe = RegExp(
  r'^(?:(chapter|section|episode)|(volume|book|part)|(prologue|epilogue))\b'
  r'(?:\s*(\d{1,4}|[ivxlc]{1,7}|one|two|three|four|five|six|seven|eight|nine'
  r'|ten|eleven|twelve))?(?=$|\s*[:：.\-—–]|\s+\S)',
  caseSensitive: false,
);

/// 英文编号后没有冒号 / 破折号 / 句点、直接接着像句子的词（小写开头、`I <小写词>`、
/// 含限定动词 / 助动词），或关键词自己是小写的（`chapter 1 of the treaty…`）：与中文
/// 「计数词后面直接接字」同等对待，是不是标题由整本书的编号与位置定。
final RegExp _englishSepPrefixRe = RegExp(r'^\s*[:：.\-—–|]');
final RegExp _englishProseRestRe = RegExp(
  r'^(?:[a-z]|I\s+[a-z])'
  r'|\b(?:was|were|is|are|am|had|has|have|did|does|will|would|could|should'
  r'|must|might|cannot)\b',
);
final RegExp _asciiLowerStartRe = RegExp(r'^[a-z]');

bool _looksLikeEnglishProse(String core, String rest) {
  final String tail = rest.trim();
  if (tail.isEmpty) return false;
  if (_englishSepPrefixRe.hasMatch(rest)) return false;
  if (_asciiLowerStartRe.hasMatch(core)) return true;
  return _englishProseRestRe.hasMatch(tail);
}

// 下面的句法只是弱证据：真标题一样会写成短句（`第二卷我为王`、`第十三章你怎么来了？`），
// 所以它从不单独否决一处标题，只在编号、位置、排版都定不下来时才看（[_Hit.prose]）。

/// 粘连标题的后缀最多多少个 UTF-16 码元；无分隔符却拖得很长通常是折行正文。
const int _kMaxGluedRestUnits = 18;

/// 粘连后缀里出现句中标点（逗号、分号、省略号、句中感叹/问号、全角句点）或并列续号
/// （`第一部、第二部…`），说明是正文句子而不是紧跟计数词的卷/章名。
final RegExp _gluedPunctRe = RegExp(
  '([，,；;…！？!?．]|\\.{2,}|^、\\s*(?:第\\s*)?[$_num]{1,9}\\s*'
  '[卷巻部篇集编編章回囘话話幕节節])',
);

/// 紧跟计数词的汉语/日语虚词开头（卷 / 章名里少见）。
final RegExp _gluedProsePrefixRe = RegExp(
  r'^(?:的|[里裏](?!世界)|[是就也又却卻便竟已没沒被]'
  r'|[还還](?!珠)|都(?![市城会會])|才(?![子华華干幹艺藝])'
  r'|只(?![身手影])|[刚剛](?![烈毅强強])|[并並](?![蒂肩行])'
  r'|把(?!酒)|比(?![武赛賽试試])|得(?![失意道胜勝])'
  r'|我(?![的们們])|你(?![的们們])|他(?![乡鄉山人日])|[她它](?!的)'
  r'|を)',
);

/// 粘连后缀里的汉语谓语句标记：句末动态/语气助词、句中动态 `了`、程度补语、常见双字
/// 副词/连词/否定词、人称代词+谓语。
final RegExp _zhGluedClauseRe = RegExp(
  r'(?:(?<![终終])了|[吗嗎呢吧啊呀哦喔嘛呐吶啦呗唄]|(?<![目标准標])的)$'
  r'|(?<![终終未])了(?![断斷结結解无無然却卻不望情事])'
  r'|得[很太挺好坏壞不真极極非常十分特别特別]'
  r'|(?:没有|沒有|还没|還沒|也没|也沒|都没|都沒|并没|並沒|并不|並不'
  r'|还不|還不|也不|都不|却不|卻不|却没|卻沒|不能|不会|不會|不是|不敢'
  r'|不够|不夠|不行|不错|不錯|已经|已經|早已|刚刚|剛剛|刚才|剛才'
  r'|刚好|剛好|恰好|正好|正在|马上|馬上|立刻|终于|終於|居然|竟然'
  r'|其实|其實|本来|本來|原来|原來|果然|当然|當然|还是|還是|就是'
  r'|也是|都是|只是|才是|倒是|不过|不過|可是|但是|然而|虽然|雖然'
  r'|尽管|儘管|因为|因為|所以|如果|要是|哪怕|即使|只要|除非|而且'
  r'|并且|並且|简直|簡直|根本|实在|實在|确实|確實|的确|的確|似乎'
  r'|好像|大概|也许|也許|应该|應該|必须|必須|只好|只能|赶紧|趕緊'
  r'|连忙|連忙|依然|仍然|照样|照樣|一直|从来|從來|早就|差点|差點'
  r'|几乎|幾乎|差不多|什么时候|什麼時候|怎么|怎麼|为什么|為什麼'
  r'|尚未|亦不|略嫌|竟是|却是|卻是|便是|仍是|皆已|俱已)'
  r'|(?:我|你|他|她|它|他们|他們|我们|我們)'
  r'[也还還就都又只才刚剛已便却卻早没沒不把被让讓给給看写寫说說听聽'
  r'买買卖賣打拿放开開来來去到送读讀翻接拍播做]',
);

/// 日语格助词开头配谓语，或句末为日语活用谓语（`終わった`、`買った` 等）。
final RegExp _jaGluedParticlePrefixRe = RegExp(
  r'^(?:が|は|の|に|で|も|と|から|まで|より|って)',
);
final RegExp _jaGluedPredicateEndRe = RegExp(
  r'(?:ました|でした|ません|ですか|ます|です|ている|ていた|てる|てた'
  r'|なかった|ない|だった|である|だろう|でしょう|らしい|ようだ|そうだ'
  r'|った|んだ|(?<!あ)した|かった)$'
  r'|(?:が|を|は|に|で|も|と).*(?:いた|えた|きた|みた|れた|せた|けた'
  r'|げた|べた|めた|ねた|てた)$',
);
final RegExp _jaGluedParticleEndRe = RegExp(r'(?:て|た|だ|る|か|ね|よ|ぞ|わ|さ)$');

/// 行尾粘连引号或装饰右括号。
final RegExp _trailingCloseBracketRe = RegExp(r'[」』】〕〗〉］\])）]+$');

/// 上一行以逗号、顿号或分号收尾时，这一行是折行续句，不是独立标题。
final RegExp _midSentenceEndRe = RegExp(r'[，,、；;]$');

/// 行首空白（用于比较标题缩进与正文段落缩进）。
final RegExp _leadingSpaceRe = RegExp(r'^[ \t\u3000]+');

/// 只有右引号、缺少对应左引号（多行对白的尾行）。
bool _hasUnmatchedCloseQuote(String title) =>
    (title.endsWith('”') && !title.contains('“')) ||
    (title.endsWith('’') && !title.contains('‘')) ||
    (title.endsWith('」') && !title.contains('「')) ||
    (title.endsWith('』') && !title.contains('『'));

/// 粘连的计数词后缀 [rest] 像不像正文句子（而不是紧跟计数词的卷/章名）。
bool _looksLikeGluedProse(String rest, String title) {
  if (_hasUnmatchedCloseQuote(title)) return true;
  final String trimmed = rest.replaceFirst(_trailingCloseBracketRe, '');
  if (trimmed.isEmpty) return false;
  if (trimmed.length > _kMaxGluedRestUnits) return true;
  if (_gluedPunctRe.hasMatch(trimmed)) return true;
  if (_gluedProsePrefixRe.hasMatch(trimmed)) return true;
  if (_zhGluedClauseRe.hasMatch(trimmed)) return true;
  if (_jaGluedPredicateEndRe.hasMatch(trimmed)) return true;
  if (_jaGluedParticlePrefixRe.hasMatch(trimmed) &&
      _jaGluedParticleEndRe.hasMatch(trimmed)) {
    return true;
  }
  return false;
}

/// 成句的行是正文：含句号，或以逗号 / 冒号 / 分号收尾，或是对白。
final RegExp _sentenceRe = RegExp(r'。|[，,；;：:]$|^[“”"‘]');

/// CJK 部首起往后的字符（汉字、假名、谚文、全角标点）。
final RegExp _wideRe = RegExp(r'[\u2E80-\uFFFF]');

/// 只有符号的行（`--------`、`＊＊＊`）：分隔线，不算正文。
final RegExp _ruleRe = RegExp(r'^[\s\-—–―─━═=_*＊~～·・.…☆★◆◇■□●○#+]+$');

enum _Kind { volume, chapter, named }

class _Hit {
  _Hit(
    this.line,
    this.title,
    this.kind, {
    this.unit = '',
    this.number,
    this.glued = false,
    this.prose = false,
    this.bare = false,
  });

  final int line;
  final String title;
  final _Kind kind;

  /// 计数词。章的（`章` / `回` / `话` / `节` / `幕` / `chapter`）同一本书只认一种；
  /// 卷的（`卷` / `部` / `篇` / `集` / `编` / `part` …）可以并存，各自编号。
  final String unit;
  final int? number;

  /// 计数词后面没有隔开：直接接字（`第九章大團圓`，也可能是正文 `第四回中既將…`），
  /// 只隔逗号或顿号并列续号（[_titleSepRe]），英文接着像句子的词
  /// （[_looksLikeEnglishProse]）。是不是标题要看整本书。
  final bool glued;

  /// [glued] 的后缀像一句话。弱证据，见 [_looksLikeGluedProse]。
  final bool prose;

  /// 只有编号、没有章名。
  final bool bare;

  _Hit withTitle(String title) => _Hit(
    line,
    title,
    kind,
    unit: unit,
    number: number,
    glued: glued,
    prose: prose,
    bare: false,
  );

  TextHeading get heading => (
    line: line,
    title: title,
    level: kind == _Kind.volume
        ? TextHeadingLevel.volume
        : TextHeadingLevel.chapter,
  );
}

/// 可能是标题的行文本：去首尾空白后不空、不过长、不成句；否则 null。
String? _candidate(String line) {
  // 码元数超两倍上限的不可能在上限内，不必为正文长行数码点。
  if (line.length > kMaxHeadingChars * 4) return null;
  final String text = line.trim();
  if (text.isEmpty) return null;
  final int limit = _wideRe.hasMatch(text)
      ? kMaxHeadingChars
      : kMaxLatinHeadingChars;
  if (text.runes.length > limit) return null;
  return _sentenceRe.hasMatch(text) ? null : text;
}

List<_Hit> _strongHits(List<String> lines) {
  final List<_Hit> hits = <_Hit>[];
  for (int i = 0; i < lines.length; i++) {
    final String? text = _candidate(lines[i]);
    if (text == null) continue;
    final _Hit? hit = _strongHit(i, text);
    if (hit != null) hits.add(hit);
  }

  // 一本书只有一种「章」：`第3节` 是 `第一章` 下面的小节，不另起章。
  final Map<String, int> units = <String, int>{};
  for (final _Hit h in hits) {
    if (h.kind == _Kind.chapter) units[h.unit] = (units[h.unit] ?? 0) + 1;
  }
  String? unit;
  for (final MapEntry<String, int> e in units.entries) {
    if (e.key == '节' && units.length > 1) continue;
    if (unit == null || e.value > units[unit]!) unit = e.key;
  }
  if (units.containsKey('节') && units['节']! >= 2 && (units[unit] ?? 0) < 2) {
    unit = '节';
  }
  return _resolveGluedChapters(<_Hit>[
    for (final _Hit h in hits)
      if (h.kind != _Kind.chapter || h.unit == unit) h,
  ], lines);
}

// ── 计数词后面没有隔开的行 ────────────────────────────────────────────────────
//
// `第二部手机响了` 与 `第二部风云` 单看一行没有可靠的区别，能区分的是它在整本书里的
// 结构：真标题与前后的标题连号、落在章的边界上、排版与别的标题一致。所以先把隔开了的
// 标题当作定点，再在定点之间找能把编号接起来的一串（[_linkGlued]）；句法
// （[_Hit.prose]）只在结构定不下来时才看。

/// 一行的排版像标题还是像正文。
enum _Fit { heading, unknown, body }

/// 整本书的排版习惯：标题怎么缩进、前面空不空行，正文段落之间空不空行。
class _PageLayout {
  _PageLayout(this.lines, this.anchors, Iterable<_Hit> headings)
    : headingLines = <int>{for (final _Hit h in headings) h.line};

  final List<String> lines;

  /// 隔开了的卷名与章名：排版习惯从它们身上取。
  final List<_Hit> anchors;

  /// 已经确定是标题的行，不算正文。
  final Set<int> headingLines;

  bool _bodyAt(int line) =>
      line >= 0 &&
      line < lines.length &&
      _isBody(lines[line]) &&
      !headingLines.contains(line);

  /// 标题九成以上顶格写。
  late final bool _headingsUnindented =
      anchors.length >= 2 &&
      anchors.where((_Hit h) => _leadingSpace(lines[h.line]).isEmpty).length *
              10 >=
          anchors.length * 9;

  /// 标题九成以上与前面的正文隔着空行。
  late final bool _headingsSpaced = () {
    final List<_Hit> rest = <_Hit>[
      for (final _Hit h in anchors)
        if (h.line > 0) h,
    ];
    return anchors.length >= 2 &&
        rest.isNotEmpty &&
        rest.where((_Hit h) => !_bodyAt(h.line - 1)).length * 10 >=
            rest.length * 9;
  }();

  /// 正文行八成以上紧挨着别的正文行（段落之间不空行），这样的书里单独空出来的一行才
  /// 说明问题。
  late final bool _bodyTouches = () {
    int body = 0;
    int touching = 0;
    for (int i = 0; i < lines.length; i++) {
      if (!_bodyAt(i)) continue;
      body++;
      if (_bodyAt(i - 1) || _bodyAt(i + 1)) touching++;
    }
    return body > 0 && touching * 10 >= body * 8;
  }();

  /// 紧邻的正文行里有没有缩进与 [indent] 完全一致的。
  bool _nearbyBodyHasIndent(int line, String indent) {
    for (final int step in const <int>[-1, 1]) {
      int i = line + step;
      while (i >= 0 && i < lines.length && !_isBody(lines[i])) {
        i += step;
      }
      if (_bodyAt(i) && _leadingSpace(lines[i]) == indent) return true;
    }
    return false;
  }

  bool _looksLikeBody(int line) {
    // 上一行断在逗号上：这一行是折行续句。
    if (line > 0 && _midSentenceEndRe.hasMatch(lines[line - 1].trimRight())) {
      return true;
    }
    if (_headingsSpaced && _bodyAt(line - 1) && _bodyAt(line + 1)) return true;
    final String indent = _leadingSpace(lines[line]);
    return indent.isNotEmpty &&
        _headingsUnindented &&
        (indent.startsWith('\u3000') ||
            indent.startsWith('\t') ||
            _nearbyBodyHasIndent(line, indent));
  }

  /// 段落之间不空行的书里，这一行单独空了出来：前后都不挨着正文，或前面空了行。紧跟在
  /// 标题后面的第一段也隔着空行，不算。
  bool standsAlone(int line) {
    if (!_bodyTouches || _bodyAt(line - 1)) return false;
    if (!_bodyAt(line + 1)) return true;
    int above = line - 1;
    while (above >= 0 && !_isBody(lines[above])) {
      above--;
    }
    return !headingLines.contains(above);
  }

  /// [besideHeading]：这一行紧贴着层级上该挨着它的标题（卷名下面就是章名）。
  _Fit fitOf(int line, {required bool besideHeading}) {
    final bool heading = besideHeading || standsAlone(line);
    final bool body = _looksLikeBody(line);
    if (heading == body) return _Fit.unknown;
    return heading ? _Fit.heading : _Fit.body;
  }
}

String _leadingSpace(String line) => _leadingSpaceRe.stringMatch(line) ?? '';

/// 一种计数词的编号规矩：[_linkGlued] 按它在定点之间接编号。下标都是 `hits` 的下标，
/// `from` 为 null 表示从全书开头算起。
typedef _Numbering = ({
  /// 隔开了的第一处之前该是几；null 是任意编号都能开头。
  int? before,

  /// 两处之间换了更大的一级（或新的一卷），编号可以重新从 1 起。
  bool Function(int? from, int to) renewed,

  /// 编号在 `to` 处重新起头，位置说得通。
  bool Function(int? from, int to) startsAt,

  /// 相邻两个编号之间隔着该隔的东西（两卷之间要有章）。
  bool Function(int from, int to) apart,

  /// 不靠后面的编号佐证，这一处自己就够得上标题；`from` 是它前面的定点。
  bool Function(int? from, int index) stands,

  /// 同一个编号有几处候选时，像标题的程度。
  int Function(int index) rank,
});

/// [members] 是同一种计数词的各处（隔开了的与没隔开的）。返回没隔开的里面算标题的。
///
/// 隔开了的是定点。两个定点之间，挑一串编号逐一递增、整体最像标题的：
///
/// - 接得到下一个定点的（`第一卷 …`、`第二卷我为王`、`第三卷 …`），编号正好补上空缺，
///   整串都认，不看句法；
/// - 接不到的，认到最后一处自己站得住的为止：它前面的那几处由它的编号佐证，不会因为
///   中间一处像句子就把后面的全丢掉。
Set<int> _linkGlued(List<_Hit> hits, List<int> members, _Numbering rule) {
  final Set<int> accepted = <int>{};
  final List<int> gap = <int>[];
  int? previous;
  int? number = rule.before;

  void close(int? next) {
    if (gap.isNotEmpty) {
      accepted.addAll(_linkGap(hits, gap, previous, number, next, rule));
      gap.clear();
    }
    if (next != null) {
      previous = next;
      number = hits[next].number ?? number;
    }
  }

  for (final int i in members) {
    if (!hits[i].glued) {
      close(i);
    } else if (hits[i].number != null) {
      gap.add(i);
    }
  }
  close(null);
  return accepted;
}

/// [_linkGlued] 的一段：定点 [from]（编号 [before]）与 [to] 之间的 [gap]。
Set<int> _linkGap(
  List<_Hit> hits,
  List<int> gap,
  int? from,
  int? before,
  int? to,
  _Numbering rule,
) {
  final int? after = to == null ? null : hits[to].number;
  // 前后两个定点已经连号，中间放不下别的；中间换了卷的，也只可能是新一卷自己从 1 数起、
  // 接到后一个定点的那几处。
  final bool adjoining =
      from != null && to != null && before != null && after == before + 1;
  if (adjoining && !rule.renewed(from, to)) return const <int>{};
  // 后面的定点已经占了这个编号（或更小的），这一处就不是它。
  final List<int> usable = <int>[
    for (final int i in gap)
      if (after == null ||
          (!adjoining && rule.renewed(i, to!)) ||
          (after == 1 ? hits[i].number != 1 : hits[i].number! < after))
        i,
  ];

  bool continues(int i, int j) =>
      hits[j].number == hits[i].number! + 1 && rule.apart(i, j);
  bool reachesNext(int i) =>
      to != null && after == hits[i].number! + 1 && rule.apart(i, to);

  // 每一处作结尾时最像标题的一串：总分与它的前一处（-1 = 直接接在定点后面）。
  final Map<int, ({int score, int back})> attached =
      <int, ({int score, int back})>{};
  final Map<int, List<int>> byNumber = <int, List<int>>{};
  for (final int j in usable) {
    final int n = hits[j].number!;
    ({int score, int back})? best;
    if (rule.startsAt(from, j) ||
        (from != null &&
            before != null &&
            n == before + 1 &&
            rule.apart(from, j))) {
      best = (score: 0, back: -1);
    }
    for (final int i
        in n == 1
            ? attached.keys.toList()
            : (byNumber[n - 1] ?? const <int>[])) {
      final ({int score, int back})? head = attached[i];
      if (head == null || (best != null && head.score <= best.score)) continue;
      if (n == 1 ? rule.startsAt(i, j) : continues(i, j)) {
        best = (score: head.score, back: i);
      }
    }
    if (best != null) {
      attached[j] = (score: best.score + 1 + rule.rank(j), back: best.back);
    }
    (byNumber[n] ??= <int>[]).add(j);
  }

  int? endOf(Iterable<int> ends) {
    int? best;
    for (final int i in ends) {
      if (best == null || attached[i]!.score > attached[best]!.score) best = i;
    }
    return best;
  }

  List<int> chainTo(int? end) {
    final List<int> chain = <int>[];
    for (int? i = end; i != null && i != -1; i = attached[i]!.back) {
      chain.add(i);
    }
    return chain.reversed.toList();
  }

  final int? linked = endOf(attached.keys.where(reachesNext));
  if (linked != null) return chainTo(linked).toSet();

  final List<int> chain = chainTo(endOf(attached.keys));
  while (chain.isNotEmpty && !rule.stands(from, chain.last)) {
    chain.removeLast();
  }
  // 前面缺号、后面接得上下一个定点的一串：每一处都得自己站得住。
  final Set<int> result = chain.toSet();
  final int floor = chain.isEmpty ? before ?? 0 : hits[chain.last].number!;
  int? next = to;
  int? expected = after;
  for (final int i in usable.reversed) {
    if (next == null || expected == null || i <= (chain.lastOrNull ?? -1)) {
      break;
    }
    if (hits[i].number != expected - 1 || hits[i].number! <= floor) continue;
    if (!rule.apart(i, next) || !rule.stands(from, i)) continue;
    result.add(i);
    next = i;
    expected = hits[i].number;
  }
  return result;
}

int _rankOf(_Hit hit, _Fit fit) =>
    (hit.prose ? 0 : 1) +
    switch (fit) {
      _Fit.heading => 4,
      _Fit.unknown => 2,
      _Fit.body => 0,
    };

/// 章：折行的正文也会以 `第四回中既將…`、`第二章写得真不错` 开头。
///
/// 书里多数章名在计数词后有分隔时，没分隔的按编号接（[_linkGlued]）：只是漏了空格的章
/// 接得上，照认，不管章名像不像一句话；接不上、或编号已经被隔开了的章名占着的是正文。
/// 多数章名本来就不分隔的书没有定点可比，只去掉编号对不上又成句的。
List<_Hit> _resolveGluedChapters(List<_Hit> hits, List<String> lines) {
  final List<int> chapters = <int>[
    for (int i = 0; i < hits.length; i++)
      if (hits[i].kind == _Kind.chapter) i,
  ];
  final int glued = chapters.where((int i) => hits[i].glued).length;
  if (glued == 0) return hits;

  final List<_Hit> anchors = <_Hit>[
    for (final _Hit h in hits)
      if (!h.glued && h.kind != _Kind.named) h,
  ];
  final _PageLayout layout = _PageLayout(lines, anchors, anchors);
  final Map<int, _Fit> fits = <int, _Fit>{};
  _Fit fit(int i) => fits[i] ??= layout.fitOf(
    hits[i].line,
    besideHeading:
        i > 0 &&
        hits[i - 1].kind == _Kind.volume &&
        !hits[i - 1].glued &&
        !_hasBody(lines, hits[i - 1].line, hits[i].line),
  );

  // 第 i 处之前有几个卷名：新的一卷可以重新从第一章编号。
  final List<int> volumes = <int>[0];
  for (final _Hit h in hits) {
    volumes.add(
      volumes.last + (h.kind == _Kind.volume && (!h.glued || !h.prose) ? 1 : 0),
    );
  }
  bool newVolume(int? from, int to) => volumes[to] > volumes[from ?? 0];

  final Set<int> accepted = glued * 2 < chapters.length
      ? _linkGlued(hits, chapters, (
          before: null,
          renewed: newVolume,
          startsAt: (int? from, int to) => from == null || hits[to].number == 1,
          apart: (int from, int to) => true,
          stands: (int? from, int i) {
            // 没换卷却重新从 1 数起：要像标题才认。
            final bool restarted =
                from != null && hits[i].number == 1 && !newVolume(from, i);
            return !hits[i].prose ||
                fit(i) == _Fit.heading ||
                (!restarted && fit(i) == _Fit.unknown);
          },
          rank: (int i) => _rankOf(hits[i], fit(i)),
        ))
      : _numberedOrPlain(hits, chapters, newVolume, fit);
  return <_Hit>[
    for (int i = 0; i < hits.length; i++)
      if (hits[i].kind != _Kind.chapter ||
          !hits[i].glued ||
          accepted.contains(i))
        hits[i],
  ];
}

/// 多数章名不分隔的书：没分隔的里面，编号对得上、或不像一句话的算章。
Set<int> _numberedOrPlain(
  List<_Hit> hits,
  List<int> chapters,
  bool Function(int? from, int to) newVolume,
  _Fit Function(int index) fit,
) {
  final Set<int> accepted = <int>{};
  int? previous;
  for (int c = 0; c < chapters.length; c++) {
    final int i = chapters[c];
    final _Hit h = hits[i];
    final int? number = h.number;
    final int? last = previous;
    final int? before = last == null ? null : hits[last].number;
    final bool fresh = last == null || newVolume(last, i);
    if (last != null &&
        !fresh &&
        number == before &&
        hits[last].prose &&
        (!h.glued || _rankOf(h, fit(i)) > _rankOf(hits[last], fit(last)))) {
      // 同一编号后面有更像标题的一处，前面那句是正文。
      accepted.remove(last);
    } else if (h.glued && h.prose && fit(i) != _Fit.heading) {
      final int? after = c + 1 < chapters.length
          ? hits[chapters[c + 1]].number
          : null;
      final bool ordered =
          fresh ||
          number == null ||
          before == null ||
          number == before + 1 ||
          (after == number + 1 && (number > before || number == 1));
      if (!ordered) continue;
    }
    accepted.add(i);
    previous = i;
  }
  return accepted;
}

/// 卷：正文也会以 `第二部手机响了`、`第三集，他就死了` 开头，而一处误认的卷会把后面所有
/// 的章都收到自己名下。计数词后面隔开了的卷名照认；没隔开的按编号接（[_linkGlued]），
/// 并且：
///
/// - 起点 1 在第一章之前，或紧跟更大的一级、中间没有章（`第二部` 下面的 `第一卷`）；
/// - 有章的书里，两卷之间隔着章；
/// - 接不到下一个隔开了的卷名时，紧贴着章名（或排版单独成行）的才站得住；位置、排版都
///   看不出来的，后缀不成句才认；
/// - 这种计数词全书不止这一处卷名；没有一处隔开了的时，至少有一处的后缀不成句、或排版
///   单独成行：几句连号的话都恰好写在章末，编号与位置也会对得上。
List<_Hit> _resolveGluedVolumes(List<_Hit> hits, List<String> lines) {
  if (!hits.any((_Hit h) => h.kind == _Kind.volume && h.glued)) return hits;

  final _PageLayout layout = _PageLayout(lines, <_Hit>[
    for (final _Hit h in hits)
      if (!h.glued && h.kind != _Kind.named) h,
  ], hits.where((_Hit h) => h.kind != _Kind.volume || !h.glued));

  /// 往下跳过空行就是章名；中间只夹着别的卷名（`第一部天` / `第一卷风` / `第一章`）也算。
  bool opensChapter(int i) {
    for (int k = i + 1; k < hits.length; k++) {
      if (_hasBody(lines, hits[k - 1].line, hits[k].line)) return false;
      if (hits[k].kind != _Kind.volume || !hits[k].glued) return true;
    }
    return false;
  }

  final Map<int, _Fit> fits = <int, _Fit>{};
  _Fit fit(int i) =>
      fits[i] ??= layout.fitOf(hits[i].line, besideHeading: opensChapter(i));

  // 第 i 处之前有几章。第零章是序章，不算。
  final List<int> chapters = <int>[0];
  for (final _Hit h in hits) {
    chapters.add(
      chapters.last + (h.kind == _Kind.chapter && h.number != 0 ? 1 : 0),
    );
  }
  final bool hasChapters = chapters.last > 0;

  final Map<String, List<int>> units = <String, List<int>>{};
  for (int i = 0; i < hits.length; i++) {
    if (hits[i].kind == _Kind.volume) (units[hits[i].unit] ??= <int>[]).add(i);
  }

  // 大的一级先出现，所以按出现顺序逐个计数词判，前面认下的卷是后面的重新起点。
  final Set<int> volumes = <int>{
    for (final List<int> members in units.values)
      for (final int i in members)
        if (!hits[i].glued) i,
  };
  for (final MapEntry<String, List<int>> unit in units.entries) {
    final List<int> others = <int>[
      for (final int i in volumes)
        if (hits[i].unit != unit.key) i,
    ]..sort();
    int? renewedAt(int? from, int to) {
      final int i = others.lastIndexWhere((int i) => i < to);
      return i >= 0 && others[i] > (from ?? -1) ? others[i] : null;
    }

    final Set<int> linked = _linkGlued(hits, unit.value, (
      before: 0,
      renewed: (int? from, int to) => renewedAt(from, to) != null,
      startsAt: (int? from, int to) {
        if (hits[to].number != 1) return false;
        final int? larger = renewedAt(from, to);
        if (larger == null) return from == null && chapters[to] == 0;
        return chapters[to] == chapters[larger];
      },
      apart: (int from, int to) =>
          !hasChapters || chapters[to] > chapters[from],
      stands: (int? from, int i) =>
          fit(i) == _Fit.heading || (fit(i) == _Fit.unknown && !hits[i].prose),
      rank: (int i) => _rankOf(hits[i], fit(i)),
    ));
    final int separated = unit.value.where((int i) => !hits[i].glued).length;
    final bool grounded =
        separated > 0 ||
        linked.any(
          (int i) => !hits[i].prose || layout.standsAlone(hits[i].line),
        );
    if (grounded && separated + linked.length > 1) volumes.addAll(linked);
  }
  return <_Hit>[
    for (int i = 0; i < hits.length; i++)
      if (hits[i].kind != _Kind.volume || volumes.contains(i)) hits[i],
  ];
}

/// `Prologue was recited at dusk` 这样接着一句话的英文序章 / 尾声没有编号可对，看位置：
/// 序章在（这一卷的）第一章之前，尾声在最后一章之后，排版也不像正文。
List<_Hit> _dropStrayNamed(List<_Hit> hits, List<String> lines) {
  if (!hits.any((_Hit h) => h.kind == _Kind.named && h.glued)) return hits;
  final List<_Hit> anchors = <_Hit>[
    for (final _Hit h in hits)
      if (!h.glued && h.kind != _Kind.named) h,
  ];
  final _PageLayout layout = _PageLayout(
    lines,
    anchors,
    hits.where((_Hit h) => h.kind != _Kind.named || !h.glued),
  );
  bool inPlace(int index) {
    final int step = hits[index].unit == 'prologue' ? -1 : 1;
    for (int i = index + step; i >= 0 && i < hits.length; i += step) {
      if (hits[i].kind == _Kind.volume) return true;
      if (hits[i].kind == _Kind.chapter) return false;
    }
    return true;
  }

  return <_Hit>[
    for (int i = 0; i < hits.length; i++)
      if (hits[i].kind != _Kind.named ||
          !hits[i].glued ||
          (inPlace(i) &&
              layout.fitOf(hits[i].line, besideHeading: false) != _Fit.body))
        hits[i],
  ];
}

_Hit? _strongHit(int line, String text) {
  final String core = text.substring(_decoration.matchAsPrefix(text)!.end);
  final RegExpMatch? chapter = _chapterRe.firstMatch(core);
  if (chapter != null) {
    final String rest = core.substring(chapter.end);
    final bool glued = !_titleSepRe.hasMatch(rest);
    return _Hit(
      line,
      text,
      _Kind.chapter,
      unit: switch (chapter.group(2)!) {
        '囘' => '回',
        '話' => '话',
        '節' => '节',
        final String unit => unit,
      },
      number: parseChapterNumber(chapter.group(1)!),
      glued: glued,
      prose: glued && _looksLikeGluedProse(rest, text),
      bare: _emptyTitleRe.hasMatch(rest),
    );
  }
  final RegExpMatch? volume = _volumeRe.firstMatch(core);
  if (volume != null) {
    if (_innerChapterRe.hasMatch(core)) {
      return _Hit(line, text, _Kind.chapter, unit: '章');
    }
    final String? number = volume.group(1) ?? volume.group(3);
    final String rest = core.substring(volume.end);
    final bool glued = !_titleSepRe.hasMatch(rest);
    return _Hit(
      line,
      text,
      _Kind.volume,
      unit: switch (volume.group(2) ?? volume.group(4)) {
        null || '巻' => '卷',
        '編' => '编',
        final String unit => unit,
      },
      number: number == null ? null : parseChapterNumber(number),
      glued: glued,
      prose: glued && _looksLikeGluedProse(rest, text),
    );
  }
  if (_namedRe.hasMatch(core)) return _Hit(line, text, _Kind.named);

  final RegExpMatch? english = _englishRe.firstMatch(core);
  if (english == null) return null;
  final String rest = core.substring(english.end);
  final bool prose = _looksLikeEnglishProse(core, rest);
  if (english.group(3) != null) {
    return english.end == core.length || english.group(4) == null
        ? _Hit(
            line,
            text,
            _Kind.named,
            unit: english.group(3)!.toLowerCase(),
            glued: prose,
            prose: prose,
          )
        : null;
  }
  final String? number = english.group(4);
  if (number == null) return null;
  return english.group(1) != null
      ? _Hit(
          line,
          text,
          _Kind.chapter,
          unit: 'chapter',
          number: _englishNumber(number),
          glued: prose,
          prose: prose,
          bare: _emptyTitleRe.hasMatch(rest),
        )
      : _Hit(
          line,
          text,
          _Kind.volume,
          unit: english.group(2)!.toLowerCase(),
          number: _englishNumber(number),
          glued: prose,
          prose: prose,
        );
}

// ── 去掉不是正文起点的标题 ────────────────────────────────────────────────────

/// [from]（不含）到 [to]（不含）之间有没有正文（空行与分隔线不算）。
bool _hasBody(List<String> lines, int from, int to) {
  for (int i = from + 1; i < to; i++) {
    if (_isBody(lines[i])) return true;
  }
  return false;
}

bool _isBody(String line) => line.trim().isNotEmpty && !_ruleRe.hasMatch(line);

String _titleKey(String title) => title.replaceAll(RegExp(r'[\s　]+'), '');

/// 书里自带的目录页：一串标题紧挨着、中间没有正文，后面又各出现一次（章名写法可以
/// 不同，编号相同就算）。目录页里的那一份留作正文，不当章节起点。
List<_Hit> _dropContentsPages(List<_Hit> hits, List<String> lines) {
  final Map<String, int> lastLine = <String, int>{
    for (final _Hit h in hits) _titleKey(h.title): h.line,
  };
  final Map<int, int> lastNumber = <int, int>{
    for (final _Hit h in hits)
      if (h.kind == _Kind.chapter) ?h.number: h.line,
  };
  final List<_Hit> kept = <_Hit>[];
  int start = 0;
  while (start < hits.length) {
    int end = start + 1;
    while (end < hits.length &&
        !_hasBody(lines, hits[end - 1].line, hits[end].line)) {
      end++;
    }
    final List<_Hit> run = hits.sublist(start, end);
    final int chapters = run.where((_Hit h) => h.kind != _Kind.named).length;
    kept.addAll(
      chapters < _kContentsMinRun
          ? run
          : run.where(
              (_Hit h) =>
                  lastLine[_titleKey(h.title)] == h.line &&
                  (h.kind != _Kind.chapter ||
                      (lastNumber[h.number] ?? 0) <= h.line),
            ),
    );
    start = end;
  }
  return kept;
}

/// 同一章的标题连写两遍（`第一章` / `第一章 初遇`，中间没有正文）只认第一行，章名取
/// 较长的那个；第二行留作正文。
List<_Hit> _dropRepeatedTitles(List<_Hit> hits, List<String> lines) {
  final List<_Hit> kept = <_Hit>[];
  for (final _Hit h in hits) {
    final _Hit? prev = kept.isEmpty ? null : kept.last;
    final bool repeated =
        prev != null &&
        prev.kind == h.kind &&
        prev.unit == h.unit &&
        !_hasBody(lines, prev.line, h.line) &&
        (_titleKey(prev.title) == _titleKey(h.title) ||
            (h.number != null && prev.number == h.number));
    if (!repeated) {
      kept.add(h);
    } else if (h.title.length > prev.title.length) {
      kept.last = prev.withTitle(h.title);
    }
  }
  return kept;
}

/// 章名写在编号的下一行（`第三回` / `賈雨村夤緣復舊職`）时，目录里把两行拼成一个章名；
/// 正文不动。下一行可能只是短的第一段，所以要求它自成一段（后面是空行或分隔线），并且
/// 书里绝大多数光有编号的章都是这样写的。
List<_Hit> _joinTitleLines(List<_Hit> hits, List<String> lines) {
  final Map<int, String> titles = <int, String>{};
  int bare = 0;
  for (int i = 0; i < hits.length; i++) {
    if (!hits[i].bare) continue;
    bare++;
    final int end = i + 1 < hits.length ? hits[i + 1].line : lines.length;
    final String? title = _titleLineAfter(lines, hits[i].line, end);
    if (title != null) titles[i] = title;
  }
  if (titles.isEmpty || titles.length < bare * 0.8) return hits;
  return <_Hit>[
    for (int i = 0; i < hits.length; i++)
      if (titles[i] case final String title)
        hits[i].withTitle('${hits[i].title} $title')
      else
        hits[i],
  ];
}

/// 紧跟在 [heading] 行后面的章名行；中间隔了分隔线时允许有空行。
String? _titleLineAfter(List<String> lines, int heading, int end) {
  bool ruled = false;
  int i = heading + 1;
  while (i < end && !_isBody(lines[i])) {
    ruled = ruled || lines[i].trim().isNotEmpty;
    i++;
  }
  if (i >= end || (i > heading + 1 && !ruled)) return null;
  if (i + 1 >= end || _isBody(lines[i + 1])) return null;
  return _candidate(lines[i]);
}

// ── 只有编号 / 符号的写法 ─────────────────────────────────────────────────────

/// 每种写法各自成一组，不混用；第一个捕获组是编号（`☆` 没有编号）。
final List<RegExp> _weakForms = <RegExp>[
  RegExp(r'^([0-9０-９]{1,4})\s*[、.．:：\-—_ 　]\s*(?=[^\s0-9０-９])'),
  RegExp('^([〇零一二两三四五六七八九十百千]{1,7})\\s*[、.．:：\\-—_ 　]\\s*(?=\\S)'),
  RegExp(r'^[(（【\[]?([0-9０-９]{1,4})[)）】\].．、]?$'),
  RegExp(r'^[(（【\[]?([〇零一二两三四五六七八九十百千]{1,7})[)）】\].．、]?$'),
  RegExp(r'^[☆★✦✧]+[\s、.．]*(?=\S)'),
];

/// 每种写法（[_weakForms] 的下标）各自命中的行。
List<List<_Hit>> _weakGroups(List<String> lines) {
  final List<List<_Hit>> groups = <List<_Hit>>[
    for (int i = 0; i < _weakForms.length; i++) <_Hit>[],
  ];
  for (int i = 0; i < lines.length; i++) {
    final String? text = _candidate(lines[i]);
    if (text == null) continue;
    for (int f = 0; f < _weakForms.length; f++) {
      final RegExpMatch? m = _weakForms[f].firstMatch(text);
      if (m == null) continue;
      groups[f].add(
        _Hit(
          i,
          text,
          _Kind.chapter,
          number: m.groupCount == 0 ? null : parseChapterNumber(m.group(1)!),
        ),
      );
      break;
    }
  }
  return groups;
}

List<_Hit> _largest(List<List<_Hit>> groups) {
  List<_Hit> best = const <_Hit>[];
  for (final List<_Hit> group in groups) {
    if (group.length > best.length) best = group;
  }
  return best;
}

/// 楔子 / 后记 与编号章一起出现时照样是章；没有编号章时它们自己不成目录。
List<TextHeading> _withNamed(List<_Hit> numbered, List<String> lines) {
  if (numbered.isEmpty) return const <TextHeading>[];
  final Set<int> taken = <int>{for (final _Hit h in numbered) h.line};
  final List<_Hit> all = <_Hit>[
    ...numbered,
    for (final _Hit h in _strongHits(lines))
      if (h.kind == _Kind.named && !taken.contains(h.line)) h,
  ]..sort((_Hit a, _Hit b) => a.line.compareTo(b.line));
  return <TextHeading>[
    for (final _Hit h in _dropStrayNamed(all, lines)) h.heading,
  ];
}

/// [hits] 像不像一本书的章：够多、有编号的编号基本逐一递增、之间隔着成章的正文。
bool _isChapterSequence(List<_Hit> hits, List<String> lines) {
  if (hits.length < _kWeakMinHits) return false;
  if (hits.first.number != null) {
    int steps = 0;
    for (int i = 1; i < hits.length; i++) {
      final int? prev = hits[i - 1].number;
      final int? cur = hits[i].number;
      if (prev != null && cur != null && cur == prev + 1) steps++;
    }
    if (steps < (hits.length - 1) * 0.8) return false;
  }
  final List<int> bodies = <int>[
    for (int i = 0; i < hits.length; i++)
      _bodyLength(
        lines,
        hits[i].line,
        i + 1 < hits.length ? hits[i + 1].line : lines.length,
      ),
  ]..sort();
  return bodies[bodies.length ~/ 2] >= _kWeakMinMedianBody;
}

int _bodyLength(List<String> lines, int from, int to) {
  int length = 0;
  for (int i = from + 1; i < to; i++) {
    length += lines[i].trim().length;
  }
  return length;
}

// ── 编号 ─────────────────────────────────────────────────────────────────────

const Map<String, int> _digits = <String, int>{
  '〇': 0, '零': 0, '○': 0, '一': 1, '壹': 1, '二': 2, '两': 2, '兩': 2, //
  '贰': 2, '貳': 2, '三': 3, '叁': 3, '參': 3, '四': 4, '肆': 4, '五': 5, //
  '伍': 5, '六': 6, '陆': 6, '陸': 6, '七': 7, '柒': 7, '八': 8, '捌': 8, //
  '九': 9, '玖': 9,
};
const Map<String, int> _tens = <String, int>{
  '十': 10, '拾': 10, '百': 100, '佰': 100, '千': 1000, '仟': 1000, //
};

/// 章号：阿拉伯数字（含全角）、`一百二十三`、逐位写的 `一二三`、`廿三`。认不出返回 null。
int? parseChapterNumber(String text) {
  final String ascii = String.fromCharCodes(
    text.runes.map(fullwidthAsciiToHalfwidth),
  );
  final int? plain = int.tryParse(ascii);
  if (plain != null) return plain;

  int total = 0;
  int section = 0;
  int digit = 0;
  bool positional = true;
  final StringBuffer digits = StringBuffer();
  for (final String c in ascii.split('')) {
    final int? value = _digits[c];
    if (value != null) {
      digit = value;
      digits.write(value);
    } else if (_tens[c] case final int unit) {
      positional = false;
      section += (digit == 0 ? 1 : digit) * unit;
      digit = 0;
    } else if (c == '廿' || c == '卅') {
      positional = false;
      section += c == '廿' ? 20 : 30;
      digit = 0;
    } else if (c == '万' || c == '萬') {
      positional = false;
      total += (section + digit) * 10000;
      section = 0;
      digit = 0;
    } else {
      return null;
    }
  }
  return positional ? int.tryParse(digits.toString()) : total + section + digit;
}

const Map<String, int> _englishNumbers = <String, int>{
  'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, //
  'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10, 'eleven': 11, 'twelve': 12, //
};
const Map<String, int> _romanDigits = <String, int>{
  'i': 1, 'v': 5, 'x': 10, 'l': 50, 'c': 100, //
};

/// `Chapter` 后面的编号：阿拉伯数字、英文数词、罗马数字。
int _englishNumber(String text) {
  final String lower = text.toLowerCase();
  final int? plain = int.tryParse(lower) ?? _englishNumbers[lower];
  if (plain != null) return plain;
  int total = 0;
  int previous = 0;
  for (final String c in lower.split('').reversed) {
    final int value = _romanDigits[c]!;
    total += value < previous ? -value : value;
    previous = value;
  }
  return total;
}
