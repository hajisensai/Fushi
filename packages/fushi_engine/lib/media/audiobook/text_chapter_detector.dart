/// 纯文本小说的章节标题识别：输入整本书的行，输出「哪几行是标题、是卷还是章」。
///
/// TXT 没有结构，标题只能从行的写法认。写法分两档：
///
/// - **带计数词的**（`第1章 …`、`第十二回`、`卷五`、`Chapter 3`）：写法本身就说明
///   它是标题，全书有两处以上即采用。计数词后面直接接字的（`第二部风云`）正文里也有
///   （`第二部手机响了`），要编号、位置、排版与句法都像标题才认
///   （[_dropGluedProse]、[_dropGluedVolumes]）；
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
      final List<_Hit> kept = _dropGluedVolumes(
        _dropRepeatedTitles(
          _dropContentsPages(_strongHits(lines), lines),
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

/// 卷名不拿逗号隔开：`第三集，他就死了` 是正文，与直接接字同等对待；
/// 顿号后紧跟另一个带计数词的编号（`第一部、第二部他都买了`）也是正文并列。
final RegExp _volumeSepRe = RegExp(
  '^(?![，,]|、\\s*(?:第\\s*)?[$_num]{1,9}\\s*[卷巻部篇集编編])(?:${_sepRe.pattern})',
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

/// 英文标题编号后若没有冒号 / 破折号 / 句点等分隔符、直接接正文词（小写开头词、
/// `I <小写词>`、或含小写限定动词/助动词），或是小写关键词后还跟着词（折行正文
/// `part one of the...`、`chapter 1 of...`），一律按正文过滤。
final RegExp _englishSepPrefixRe = RegExp(r'^\s*[:：.\-—–|]');
final RegExp _englishProseRestRe = RegExp(
  r'^(?:[a-z]|I\s+[a-z])'
  r'|\b(?:was|were|is|are|am|had|has|have|did|does|will|would|could|should'
  r'|must|might|cannot)\b',
);
final RegExp _asciiLowerStartRe = RegExp(r'^[a-z]');

bool _isEnglishProse(String core, String rest) {
  final String tail = rest.trim();
  if (tail.isEmpty) return false;
  if (_englishSepPrefixRe.hasMatch(rest)) return false;
  if (_asciiLowerStartRe.hasMatch(core)) return true;
  return _englishProseRestRe.hasMatch(tail);
}

/// 粘连标题的后缀最多多少个 UTF-16 码元；无分隔符却拖得很长通常是折行正文。
const int _kMaxGluedRestUnits = 18;

/// 粘连后缀里出现句中标点（逗号、分号、省略号、句中感叹/问号、全角句点）或并列续号
/// （`第一部、第二部…`），说明是正文句子而不是紧跟计数词的卷/章名。
final RegExp _gluedPunctRe = RegExp(
  '([，,；;…！？!?．]|\\.{2,}|^、\\s*(?:第\\s*)?[$_num]{1,9}\\s*[卷巻部篇集编編])',
);

/// 紧跟计数词的汉语/日语虚词开头（不会是紧跟计数词的卷/章名开头）。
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

String _leadingSpace(String line) => _leadingSpaceRe.stringMatch(line) ?? '';

bool _continuesPreviousLine(List<String> lines, int line) {
  if (line <= 0) return false;
  final String prev = lines[line - 1].trimRight();
  return prev.isNotEmpty && _midSentenceEndRe.hasMatch(prev);
}

/// 紧邻 [line] 的非标题正文行里，是否有与 [indent] 完全一致的段落缩进。
bool _nearbyBodyHasIndent(
  List<String> lines,
  Set<int> headingLines,
  int line,
  String indent,
) {
  for (final int step in const <int>[-1, 1]) {
    int i = line + step;
    while (i >= 0 && i < lines.length && !_isBody(lines[i])) {
      i += step;
    }
    if (i >= 0 &&
        i < lines.length &&
        !headingLines.contains(i) &&
        _leadingSpace(lines[i]) == indent) {
      return true;
    }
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
    this.rest = '',
    this.glued = false,
    this.bare = false,
  });

  final int line;
  final String title;
  final _Kind kind;

  /// 计数词。章的（`章` / `回` / `话` / `节` / `幕` / `chapter`）同一本书只认一种；
  /// 卷的（`卷` / `部` / `篇` / `集` / `编` / `part` …）可以并存，各自编号。
  final String unit;
  final int? number;

  /// 计数词之后剩余的原文（去掉行首装饰之后）；粘连命中时用于区分标题与正文句子。
  final String rest;

  /// 计数词后面直接接字、没有空白或标点（`第九章大團圓`，也可能是正文 `第四回中既將…`）；
  /// 卷名只隔逗号或顿号并列续号的也算（[_volumeSepRe]）。
  final bool glued;

  /// 只有编号、没有章名。
  final bool bare;

  _Hit withTitle(String title) => _Hit(
    line,
    title,
    kind,
    unit: unit,
    number: number,
    rest: rest,
    glued: glued,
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
  return _dropGluedProse(<_Hit>[
    for (final _Hit h in hits)
      if (h.kind != _Kind.chapter || h.unit == unit) h,
  ]);
}

/// 折行的正文也会以 `第四回中既將…`、`第二章写得真不错` 开头。书里多数章名在计数词后有
/// 分隔时，没有分隔且编号接不上、后文同编号有隔开的正牌章名、或后缀明显成句的那几行是
/// 正文；只是漏了空格的章编号接得上，照认。
List<_Hit> _dropGluedProse(List<_Hit> hits) {
  final int chapters = hits.where((_Hit h) => h.kind == _Kind.chapter).length;
  final int glued = hits
      .where((_Hit h) => h.kind == _Kind.chapter && h.glued)
      .length;
  if (glued * 2 >= chapters) return hits;
  final List<_Hit> kept = <_Hit>[];
  int? previous;
  for (int i = 0; i < hits.length; i++) {
    final _Hit h = hits[i];
    final int? number = h.number;
    if (h.kind == _Kind.chapter && h.glued) {
      final bool outOfOrder =
          number != null &&
          previous != null &&
          number != 1 &&
          number != previous + 1;
      if (outOfOrder ||
          _separatedLater(hits, i) ||
          _looksLikeGluedProse(h.rest, h.title)) {
        continue;
      }
    }
    kept.add(h);
    if (h.kind == _Kind.chapter) previous = number ?? previous;
  }
  return kept;
}

/// 正文也会以 `第二部手机响了`、`第三集，他就死了` 开头，而一处误认的卷会把后面所有的章
/// 都收到自己名下。计数词后面隔开了的卷名照认；直接接字（或只隔逗号 / 顿号并列续号）的
/// 只有同时满足以下条件才认：
///
/// - 后缀与上下文版式不像正文（不含句法虚词/标点、非折行续句、不带与标题不符的正文
///   缩进、不夹在正文段中而本书标题均空行独立）；
/// - 从 1 起、逐一递增（更大的一级换了之后可以重新从 1 起：`第二部` 下面的 `第一卷`）；
/// - 有章的书里，起点 1 必须位于章边界（首章之前或紧跟上一级大卷且未过章），后续卷与
///   上一卷之间隔着章；
/// - 后面没有同编号、隔开了的卷名——有的话那一处才是真的；
/// - 这种计数词全书不止这一处卷名。
List<_Hit> _dropGluedVolumes(List<_Hit> hits, List<String> lines) {
  final bool hasChapters = hits.any(
    (_Hit h) => h.kind == _Kind.chapter && h.number != 0,
  );
  final List<_Hit> anchors = <_Hit>[
    for (final _Hit h in hits)
      if (!h.glued && (h.kind == _Kind.chapter || h.kind == _Kind.volume)) h,
  ];
  final Set<int> anchorLines = <int>{for (final _Hit h in anchors) h.line};
  final bool anchorsUnindented =
      anchors.length >= 2 &&
      anchors.where((_Hit h) => _leadingSpace(lines[h.line]).isEmpty).length *
              10 >=
          anchors.length * 9;
  final List<_Hit> nonFirstAnchors = <_Hit>[
    for (final _Hit h in anchors)
      if (h.line > 0) h,
  ];
  final bool anchorsHaveBreakBefore =
      anchors.length >= 2 &&
      nonFirstAnchors.isNotEmpty &&
      nonFirstAnchors
                  .where(
                    (_Hit h) =>
                        !_isBody(lines[h.line - 1]) ||
                        anchorLines.contains(h.line - 1),
                  )
                  .length *
              10 >=
          nonFirstAnchors.length * 9;

  bool looksLikeBodyLayout(int line) {
    if (_continuesPreviousLine(lines, line)) return true;
    final bool bodyBefore =
        line > 0 && _isBody(lines[line - 1]) && !anchorLines.contains(line - 1);
    final bool bodyAfter =
        line + 1 < lines.length &&
        _isBody(lines[line + 1]) &&
        !anchorLines.contains(line + 1);
    if (anchorsHaveBreakBefore && bodyBefore && bodyAfter) return true;
    final String indent = _leadingSpace(lines[line]);
    if (indent.isEmpty) return false;
    if (anchorsUnindented &&
        (indent.startsWith('\u3000') ||
            indent.startsWith('\t') ||
            _nearbyBodyHasIndent(lines, anchorLines, line, indent))) {
      return true;
    }
    if (anchors.length < 2 &&
        bodyBefore &&
        bodyAfter &&
        _leadingSpace(lines[line - 1]) == indent &&
        _leadingSpace(lines[line + 1]) == indent) {
      return true;
    }
    return false;
  }

  final Map<String, ({int? number, int volumes, int chapters})> previous =
      <String, ({int? number, int volumes, int chapters})>{};
  final Map<String, int> count = <String, int>{};
  final List<_Hit> kept = <_Hit>[];
  int volumes = 0;
  int chapters = 0;
  int lastVolumeChapters = 0;
  for (int i = 0; i < hits.length; i++) {
    final _Hit h = hits[i];
    if (h.kind == _Kind.chapter && h.number != 0) chapters++;
    if (h.kind == _Kind.volume) {
      final ({int? number, int volumes, int chapters})? last = previous[h.unit];
      if (h.glued) {
        if (_looksLikeGluedProse(h.rest, h.title) ||
            looksLikeBodyLayout(h.line)) {
          continue;
        }
        // 上一卷之后又认了别的计数词的卷：可能换了更大的一级，编号重新起。
        final bool restarted = last == null || volumes > last.volumes;
        final int? number = h.number;
        final bool startsNew = restarted && number == 1;
        final bool continues = last != null && number == (last.number ?? 0) + 1;
        final bool follows = number != null && (startsNew || continues);
        final bool atStartBoundary =
            !hasChapters || chapters == (volumes == 0 ? 0 : lastVolumeChapters);
        final bool apart =
            last == null || !hasChapters || chapters > last.chapters;
        final bool validPosition = startsNew ? atStartBoundary : apart;
        if (!follows || !validPosition || _separatedLater(hits, i)) continue;
      }
      volumes++;
      lastVolumeChapters = chapters;
      count[h.unit] = (count[h.unit] ?? 0) + 1;
      previous[h.unit] = (
        number: h.number ?? last?.number,
        volumes: volumes,
        chapters: chapters,
      );
    }
    kept.add(h);
  }
  final List<_Hit> confirmed = <_Hit>[
    for (final _Hit h in kept)
      if (h.kind != _Kind.volume || !h.glued || count[h.unit]! > 1) h,
  ];
  // 去掉的那一处可能让后面的编号误以为换了更大的一级：没有它再判一遍。
  return confirmed.length == kept.length
      ? confirmed
      : _dropGluedVolumes(confirmed, lines);
}

/// [hits] 的第 [index] 处之后，同一层级、同一计数词的下一个隔开了的标题是不是同一编号。
/// 查章名时遇到卷边界即止（不同卷可以各自重新从第一章编号）。
bool _separatedLater(List<_Hit> hits, int index) {
  final _Hit glued = hits[index];
  for (final _Hit h in hits.skip(index + 1)) {
    if (glued.kind == _Kind.chapter && h.kind == _Kind.volume) return false;
    if (h.kind == glued.kind && h.unit == glued.unit && !h.glued) {
      return h.number == glued.number;
    }
  }
  return false;
}

_Hit? _strongHit(int line, String text) {
  final String core = text.substring(_decoration.matchAsPrefix(text)!.end);
  final RegExpMatch? chapter = _chapterRe.firstMatch(core);
  if (chapter != null) {
    final String rest = core.substring(chapter.end);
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
      rest: rest,
      glued: !_sepRe.hasMatch(rest),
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
      rest: rest,
      glued: !_volumeSepRe.hasMatch(rest),
    );
  }
  if (_namedRe.hasMatch(core)) return _Hit(line, text, _Kind.named);

  final RegExpMatch? english = _englishRe.firstMatch(core);
  if (english == null) return null;
  final String rest = core.substring(english.end);
  if (_isEnglishProse(core, rest)) return null;
  if (english.group(3) != null) {
    return english.end == core.length || english.group(4) == null
        ? _Hit(line, text, _Kind.named)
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
          bare: _emptyTitleRe.hasMatch(rest),
        )
      : _Hit(
          line,
          text,
          _Kind.volume,
          unit: english.group(2)!.toLowerCase(),
          number: _englishNumber(number),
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
  return <TextHeading>[for (final _Hit h in all) h.heading];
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
