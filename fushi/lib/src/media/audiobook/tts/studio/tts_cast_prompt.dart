/// 说话人标注的纯逻辑：分块、两遍的提示词、回复解析、角色表操作。不碰网络 /
/// AppModel，可单测。
///
/// 两遍（参照 prakharsr/audiobook-creator 的做法）：
/// 1. **角色表**：逐章读正文，让模型回「新增 / 更新 / 合并」角色的操作（规范名、
///    别名、性别、年龄、一句人设），并入 [TtsCast.roster]。名字只在这一遍产生。
/// 2. **逐句归属**：每块句子从 1 编号，给出角色表（规范名 + 别名）与上一块已归属
///    的最近几句台词（滚动上下文，保持对话轮次连贯）；模型只能从角色表里选人或回
///    `unknown`。回了别名映射到规范名，角色表外的名字一律 [kTtsUnknown]——第二遍
///    不许造名字。台词行（引号开头或引号未闭合的续行）在提示词里带 `*` 标记，模型
///    必须逐条回：说话人、`unknown`，或括弧里不是人说出口的话（书名、标牌、引用的
///    词）显式回 `narrator`——这一判断只交给模型，本地不猜。没回的普通行是旁白；
///    没回的 `*` 行记 [kTtsUnknown] + 零把握，留给人复核，而不是悄悄算成旁白。
///    同一遍顺带给台词标演出字段（类型 / 一拍 / 情绪 + 强度，与漫画演出稿同一词表与
///    取值范围，见 `cast_line_direction.dart`），本地按词表校验、数值夹到范围。
///
/// 第一人称的书：叙述者也是会说话的角色，但自称（我 / 僕 / I）是叙述视角的属性、
/// 不是名字——多视角的书各章叙述者不同却都自称「我」。所以第一遍用操作上的
/// `pov` / `self` 报「这一段由谁叙述、叙述里怎么自称」，本地记成「章 → 叙述者」
/// 指针（`TtsCast.pov`），自称不许当名字 / 别名；第二遍把本章的叙述者单列给模型，
/// 模型回了自称也按本章的指针解析（[TtsCastSpeakerIndex]）。
library;

import 'dart:convert';

import 'package:fushi_engine/tts/cast/cast_first_person.dart';
import 'package:fushi_engine/tts/cast/cast_line_direction.dart';
import 'package:fushi_engine/tts/cast/cast_line_kind.dart';
import 'package:fushi_engine/tts/cast/cast_prompt_roster.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';

/// 第二遍一块的句数上限。
const int kTtsCastChunkMaxSentences = 100;

/// 第二遍一块的字数上限（显示文本 UTF-16 长度合计）。
const int kTtsCastChunkMaxChars = 6000;

/// 第一遍（角色表）一块的字数上限：不编号、回复短，块可以大一倍。
const int kTtsRosterChunkMaxChars = 12000;

/// 块前 / 块后各带几句参考上下文。
const int kTtsCastContextSentences = 4;

/// 滚动上下文：带上一块最后几句已归属的台词。
const int kTtsCastRecentDialogue = 6;

/// 角色表最多带多少人进提示词（调用方按台词数降序排好）。
const int kTtsCastMaxRosterInPrompt = 150;

/// 人设描述的长度上限。
const int _kMaxDescriptionLength = 120;

/// 第一遍一块回复的操作数上限：一块正文里登场的说话人不可能更多，超了就是模型在
/// 循环复读。
const int _kMaxRosterOpsPerChunk = 80;

/// 引号未闭合时，最多把后面几句当作同一段台词的续行（防止漏掉的闭引号把整章都
/// 染成台词）。
const int _kMaxDialogueContinuation = 8;

// ---------------------------------------------------------------------------
// 分块
// ---------------------------------------------------------------------------

class TtsCastChunk {
  TtsCastChunk({
    required this.sentences,
    required this.before,
    required this.after,
    List<bool>? dialogue,
  }) : dialogue =
           dialogue ??
           <bool>[
             for (final TtsPlanSentence s in sentences)
               ttsCastLooksLikeDialogue(s.text),
           ];

  /// 要标注的句子，提示词里编号为 1..n。
  final List<TtsPlanSentence> sentences;

  /// 只作参考的前文 / 后文（不编号，不标注）。
  final List<TtsPlanSentence> before;
  final List<TtsPlanSentence> after;

  /// 与 [sentences] 等长：这一句是不是台词（引号开头，或上一句引号未闭合的续行）。
  final List<bool> dialogue;

  bool get hasDialogue => dialogue.contains(true);
}

const Set<String> _kOpenQuotes = <String>{'「', '『', '“', '"', '＂', '«', '‘'};
const Map<String, String> _kQuotePairs = <String, String>{
  '「': '」',
  '『': '』',
  '“': '”',
  '«': '»',
};

/// 句子是否以引号开头。句中引号多是强调 / 书名，不算。
bool ttsCastLooksLikeDialogue(String text) {
  final String trimmed = text.trimLeft().replaceFirst(RegExp(r'^\u3000+'), '');
  return trimmed.isNotEmpty && _kOpenQuotes.contains(trimmed[0]);
}

/// 整章逐句的台词标记：引号开头的句子是台词；计划按长度切开的长台词，后面几段
/// 不以引号开头，但开引号还没闭上，也算台词。
List<bool> ttsCastDialogueFlags(List<TtsPlanSentence> sentences) {
  final List<bool> flags = <bool>[];
  final List<String> open = <String>[];
  int continuation = 0;
  for (final TtsPlanSentence s in sentences) {
    final bool starts = ttsCastLooksLikeDialogue(s.text);
    if (starts) {
      open.clear();
      continuation = 0;
    } else if (open.isNotEmpty) {
      continuation++;
      if (continuation > _kMaxDialogueContinuation) open.clear();
    }
    flags.add(starts || open.isNotEmpty);
    for (final String ch in s.text.split('')) {
      if (_kQuotePairs.containsKey(ch)) {
        open.add(_kQuotePairs[ch]!);
      } else if (open.isNotEmpty && open.last == ch) {
        open.removeLast();
      }
    }
    if (open.isEmpty) continuation = 0;
  }
  return flags;
}

/// 一块最多装多少：句数与字数（显示文本 UTF-16 长度合计）两个上限，先到的为准；
/// 至少装一句。
///
/// 主循环按它从章里一块一块往下切（[ttsCastChunkAt]）。模型的输出额度装不下一块的
/// 回复时收窄（[narrowedTo]）并沿用到这次标注结束：同一个模型在后面的块上多半
/// 照样装不下，每块都先整块撞一次上限再缩是白等。
class TtsCastWindow {
  const TtsCastWindow({required this.maxSentences, required this.maxChars});

  /// 第二遍的起始大小。
  static const TtsCastWindow lines = TtsCastWindow(
    maxSentences: kTtsCastChunkMaxSentences,
    maxChars: kTtsCastChunkMaxChars,
  );

  /// 第一遍的起始大小：只按字数（一章有多少句就多少句）。
  static const TtsCastWindow roster = TtsCastWindow(
    maxSentences: 1 << 30,
    maxChars: kTtsRosterChunkMaxChars,
  );

  final int maxSentences;
  final int maxChars;

  /// 按「[chunk] 只留前 [keep] 句」的比例收窄（[keep] 至少算 1）：句数上限取
  /// [keep]，字数上限按同一比例缩（向上取整）；只会缩，不会放大。
  ///
  /// 字数上限不取「前 [keep] 句恰好有多少字」：那是这一块开头几句碰巧的长短，
  /// 不是窗口的大小。前半块碰巧是短句时，后面句子稍长就装不下同样句数——同一段
  /// 拆半会多出一个零头块，后面的块也一路比缩过的块小，开头若是一串短台词，
  /// 之后的块会缩到一两句。
  TtsCastWindow narrowedTo(TtsCastChunk chunk, int keep) {
    final int total = chunk.sentences.length;
    final int n = keep.clamp(1, total);
    final int chars = (maxChars * n + total - 1) ~/ total;
    return TtsCastWindow(
      maxSentences: n < maxSentences ? n : maxSentences,
      maxChars: chars < maxChars ? chars : maxChars,
    );
  }
}

/// 从一章的第 [start] 句起按 [window] 切出一块；[flags] = 整章的台词标记
/// （[ttsCastDialogueFlags]）。块前 / 块后各带 [contextSentences] 句参考上下文。
TtsCastChunk ttsCastChunkAt(
  List<TtsPlanSentence> sentences,
  List<bool> flags,
  int start, {
  required TtsCastWindow window,
  int contextSentences = kTtsCastContextSentences,
}) {
  int end = start;
  int chars = 0;
  while (end < sentences.length && end - start < window.maxSentences) {
    final int len = sentences[end].text.length;
    if (end > start && chars + len > window.maxChars) break;
    chars += len;
    end++;
  }
  return TtsCastChunk(
    sentences: sentences.sublist(start, end),
    before: sentences.sublist(
      (start - contextSentences).clamp(0, start),
      start,
    ),
    after: sentences.sublist(
      end,
      (end + contextSentences).clamp(end, sentences.length),
    ),
    dialogue: flags.sublist(start, end),
  );
}

/// 把一章的句子（计划顺序）按固定大小切块。
List<TtsCastChunk> chunkTtsCastSection(
  List<TtsPlanSentence> sentences, {
  int maxSentences = kTtsCastChunkMaxSentences,
  int maxChars = kTtsCastChunkMaxChars,
  int contextSentences = kTtsCastContextSentences,
}) {
  final List<bool> flags = ttsCastDialogueFlags(sentences);
  final TtsCastWindow window = TtsCastWindow(
    maxSentences: maxSentences,
    maxChars: maxChars,
  );
  final List<TtsCastChunk> chunks = <TtsCastChunk>[];
  for (int start = 0; start < sentences.length;) {
    final TtsCastChunk chunk = ttsCastChunkAt(
      sentences,
      flags,
      start,
      window: window,
      contextSentences: contextSentences,
    );
    chunks.add(chunk);
    start += chunk.sentences.length;
  }
  return chunks;
}

/// 模型一个字的进展都交不出来时块缩到多小为止：不超过这么多句的块不再缩，报
/// `output_limit`（回复被截断，BUG-5469）或 `bad_output`（回复写坏）。100 句一块
/// 最多缩四次（100 → 50 → 25 → 13 → 7）。
const int kTtsCastSplitMinSentences = 8;

// ---------------------------------------------------------------------------
// 说话人名解析
// ---------------------------------------------------------------------------

const Set<String> _kNarratorAliases = <String>{
  kTtsNarrator,
  'narrator',
  'narration',
  '旁白',
  'ナレーター',
  'ナレーション',
  '地の文',
  '語り手',
};

const Set<String> _kUnknownAliases = <String>{
  kTtsUnknown,
  'unknown',
  '不明',
  '未知',
  '?',
  '？',
  '???',
};

String _normName(String name) => name.trim().toLowerCase();

bool _isReservedName(String name) {
  final String n = _normName(name);
  return _kNarratorAliases.contains(n) || _kUnknownAliases.contains(n);
}

/// 名字 → 规范名的索引（规范名优先于别名；别名撞名时先登记的赢）。
///
/// 第一人称自称不是全书范围的名字，按章解析：[narrators] = 这一章的第一人称叙述者
/// （`TtsCast.narratorsOf`；不绑定某一章的用途不传）。
class TtsCastSpeakerIndex {
  TtsCastSpeakerIndex(
    Iterable<TtsCastCharacter> roster, {
    List<TtsCastPov> narrators = const <TtsCastPov>[],
  }) {
    final List<TtsCastCharacter> list = roster.toList();
    for (final TtsCastCharacter c in list) {
      _canonical.putIfAbsent(_normName(c.name), () => c.name);
    }
    _byName.addAll(_canonical);
    for (final TtsCastCharacter c in list) {
      for (final String alias in c.aliases) {
        _byName.putIfAbsent(_normName(alias), () => c.name);
      }
    }
    _narrators = <TtsCastPov>[
      for (final TtsCastPov p in narrators)
        if (_canonical.containsValue(p.name)) p,
    ];
  }

  final Map<String, String> _canonical = <String, String>{};
  final Map<String, String> _byName = <String, String>{};
  late final List<TtsCastPov> _narrators;

  /// 这一章的第一人称叙述者（只留角色表里有的）。
  List<TtsCastPov> get narrators => _narrators;

  /// 角色表里的规范名；认不出返回 null。
  String? canonicalOf(String name) => _byName[_normName(name)];

  /// [name] 是不是某个角色的规范名（不含别名）。
  bool isCanonicalName(String name) => _canonical.containsKey(_normName(name));

  /// [raw] 是第一人称自称时按本章解析：本章只有一位叙述者 → 他的规范名；没有叙述者
  /// 或章内换了视角（多位）→ [kTtsUnknown]，留给人复核，本地不猜。[raw] 不是自称
  /// 返回 null。有角色的规范名恰好就是这个词时（用户自己起的名）它是名字，不算自称。
  String? firstPerson(String raw) {
    if (isCanonicalName(raw)) return null;
    final bool isSelfWord =
        isCastFirstPersonWord(raw) ||
        _narrators.any((TtsCastPov p) => p.says(raw));
    if (!isSelfWord) return null;
    return _narrators.length == 1 ? _narrators.single.name : kTtsUnknown;
  }

  /// 第二遍的说话人：规范名 → 规范名；自称 → 本章的叙述者（[firstPerson]，先于
  /// 别名：旧档案里被当成别名存下的自称不再把全书的「我」都指到同一个人）；别名 →
  /// 规范名；旁白别名 → [kTtsNarrator]；`unknown` 与角色表外的名字 → [kTtsUnknown]。
  String resolve(String raw) {
    final String n = _normName(raw);
    if (_kNarratorAliases.contains(n)) return kTtsNarrator;
    if (_kUnknownAliases.contains(n)) return kTtsUnknown;
    return _canonical[n] ?? firstPerson(raw) ?? _byName[n] ?? kTtsUnknown;
  }
}

// ---------------------------------------------------------------------------
// 第一遍：角色表
// ---------------------------------------------------------------------------

String ttsRosterSystemPrompt(TtsCastScript script) {
  final _TtsCastExamples x = _TtsCastExamples.of(script);
  return '''
You build the cast list of a novel so an audiobook can give each character a different voice.

You get the current cast list and a passage of one chapter. Return ONLY a JSON array of operations that bring the cast list up to date for this passage — no prose, no code fence, and always close the array with "]":
[{"op":"add","name":"${x.heroine}","aliases":["${x.heroineNick}","${x.heroineDescription}"],"gender":"female","age":"teen","desc":"${x.heroineDesc}"},
 {"op":"update","name":"${x.hero}","aliases":["${x.heroFullName}","${x.heroHonorific}"]},
 {"op":"merge","name":"${x.heroAltName}","into":"${x.hero}"}]
- "add": a character who speaks (or clearly will speak) and is not in the list yet.
- "update": add aliases or fill in gender / age / desc of someone already in the list.
- "merge": "name" turned out to be the same person as "into" (an existing canonical name); the two entries become one.
- "gender": "female" | "male" | "unknown". "age": "child" | "teen" | "adult" | "elderly" | "unknown". "desc": one short phrase about persona and way of speaking, written in ${x.languageName}.

Rules:
- Only characters who have spoken lines matter. Ignore people who are merely mentioned.
- Write names exactly as the book writes them, in the book's original script. Never translate or romanize.
- One canonical name per character: the name the book uses most for them (usually the given name or how the narration refers to them). Other forms — full name, nicknames, titles, name + honorific, descriptions the narration uses for them — go into "aliases".
- A name that is already in the list, as a name or as an alias, is that character: use "update" with the canonical name, never "add" it again.
- First-person books: when the narration of this passage says ${x.firstPerson} for its own point of view, the narrator is a character who also speaks. ALWAYS return an entry for them carrying "pov":true and "self" (the first-person word(s) the narration uses), even when nothing else about them changes: {"op":"update","name":"${x.hero}","pov":true,"self":[${x.firstPersonWord}]} when they are in the list, "add" with "pov" and "self" when they are not.
- A first-person word is not a name: never use it as "name" and never put it into "aliases". Until the narrator's name is known, add them under a short descriptive label (e.g. ${x.narratorLabel}, or a description the text gives), like any other unnamed speaker.
- The point of view can change from chapter to chapter. Decide who narrates THIS passage from the passage itself: a different narrator is a different character even though both say ${x.firstPersonWord} — never "update" or "merge" one narrator into another because they share the first-person word.
- If a speaker is never named, add them under a short descriptive label from the text (e.g. ${x.unnamedLabels}) so their lines can be attributed later; when their name is revealed, merge the label into the name.
- Do not repeat what the list already says (the "pov" entry is the one exception). If nothing changes and the passage is not narrated in the first person, return [].
''';
}

/// 角色表提示词里的一行。
String _rosterLine(TtsCastCharacter c, {required bool withDescription}) {
  final List<String> parts = <String>[c.name];
  if (c.aliases.isNotEmpty) parts.add('aliases: ${c.aliases.join('、')}');
  if (c.gender != null) parts.add(c.gender!);
  if (c.age != null) parts.add(c.age!);
  if (withDescription && c.description != null) parts.add(c.description!);
  return '- ${parts.join(' | ')}';
}

/// 第一遍一块的用户消息。[roster] 由调用方按台词数降序排好。
String buildTtsRosterUserPrompt(
  TtsCastChunk chunk, {
  required List<TtsCastCharacter> roster,
  List<CastTextSubstitution> substitutions = const <CastTextSubstitution>[],
  CastPromptRoster? promptRoster,
}) {
  final CastPromptRoster view =
      promptRoster ??
      CastPromptRoster(roster: roster, substitutions: substitutions);
  final StringBuffer b = StringBuffer();
  b.writeln('[current cast list]');
  if (roster.isEmpty) {
    b.writeln('(empty)');
  } else {
    for (final TtsCastCharacter c in view.characters.take(
      kTtsCastMaxRosterInPrompt,
    )) {
      b.writeln(_rosterLine(c, withDescription: true));
    }
  }
  b.writeln();
  b.writeln('[passage]');
  for (final TtsPlanSentence s in chunk.sentences) {
    b.writeln(_oneLine(applyCastSubstitutions(s.text, substitutions)));
  }
  b.writeln();
  b.write('Return the JSON array of operations.');
  return b.toString();
}

enum TtsRosterOpKind { add, update, merge }

/// 一条角色表操作整条没收的原因（[applyTtsRosterOps]）。
enum TtsRosterOpSkip {
  /// 名字是「我」「僕」这类自称，不是名字。
  selfWord,

  /// merge 的 `into` 不在角色表里。
  unknownTarget,
}

/// 第一遍的一条操作。[kind] 为 merge 时只有 [name]（被并掉的）与 [into]。
class TtsRosterOp {
  const TtsRosterOp({
    required this.kind,
    required this.name,
    this.into,
    this.aliases = const <String>[],
    this.gender,
    this.age,
    this.description,
    this.pov = false,
    this.selfWords = const <String>[],
  });

  final TtsRosterOpKind kind;
  final String name;
  final String? into;
  final List<String> aliases;
  final String? gender;
  final String? age;
  final String? description;

  /// 这个角色是这一段正文的第一人称叙述者（add / update 才有）。
  final bool pov;

  /// 叙述里他用来指自己的自称（[pov] 为真时才收）。
  final List<String> selfWords;
}

/// 一条操作里最多收几个自称、每个最长几个字。
const int _kMaxSelfWords = 6;
const int _kMaxSelfWordLength = 12;

/// 回复里那个数组是怎么收尾的。「模型漏了 `]`」「输出撞上限被截断」「某个元素
/// 写坏」是同一类事——数组没有完整写完——主循环据此决定这一块算不算答完
/// （`tts_cast_passes.dart`），不在解析这一层各自特判。
enum TtsCastReplyEnd {
  /// 数组完整闭合。
  closed,

  /// 最后一个元素是完整的，后面再没有内容，只是少了 `]`（BUG-5466：小模型的笔误）。
  unterminated,

  /// 停在一个没写完 / 写坏的元素上：它后面本来还有没有内容，无从知道。
  cut,
}

/// 解析结果：[rawCount] = 数组元素数（含不合格的）；[looping] = 元素数离谱或
/// 大量重复，判定模型在复读；[end] = 数组怎么收尾的。
typedef TtsRosterParseResult = ({
  List<TtsRosterOp> ops,
  int rawCount,
  bool looping,
  TtsCastReplyEnd end,
});

const Set<String> _kGenders = <String>{'female', 'male'};
const Set<String> _kAges = <String>{'child', 'teen', 'adult', 'elderly'};

/// 解析第一遍回复。找不到可解析的 JSON 数组返回 null。
TtsRosterParseResult? parseTtsRosterReply(
  String reply, {
  CastPromptRoster? promptRoster,
  List<Object?> Function(List<Object?> items)? restoreItems,
}) {
  final _ReplyArray? found = _replyJsonArray(_stripFences(reply));
  if (found == null) return null;
  final List<Object?> array = restoreItems?.call(found.items) ?? found.items;
  final List<TtsRosterOp> ops = <TtsRosterOp>[];
  for (final Object? entry in array) {
    if (entry is! Map) continue;
    final String? rawName = _cleanName(entry['name']);
    final String? name = rawName == null
        ? null
        : promptRoster == null
        ? rawName
        : promptRoster.restoreName(rawName);
    if (name == null) continue;
    final TtsRosterOpKind? kind = switch (entry['op']) {
      'add' => TtsRosterOpKind.add,
      'update' => TtsRosterOpKind.update,
      'merge' => TtsRosterOpKind.merge,
      _ => null,
    };
    if (kind == null) continue;
    if (kind == TtsRosterOpKind.merge) {
      final String? rawInto = _cleanName(entry['into']);
      final String? into = rawInto == null
          ? null
          : promptRoster == null
          ? rawInto
          : promptRoster.restoreName(rawInto);
      if (into == null || _normName(into) == _normName(name)) continue;
      ops.add(TtsRosterOp(kind: kind, name: name, into: into));
      continue;
    }
    final Object? rawAliases = entry['aliases'];
    final List<String> aliases = <String>[
      if (rawAliases is List)
        for (final Object? a in rawAliases)
          if (_cleanName(a) case final String alias) alias,
    ];
    final List<String> restoredAliases =
        promptRoster?.restoreAliases(aliases, owner: name) ?? aliases;
    final Set<String> seen = <String>{_normName(name)};
    final bool pov = entry['pov'] == true;
    final Object? rawSelf = entry['self'];
    final Set<String> seenSelf = <String>{};
    ops.add(
      TtsRosterOp(
        kind: kind,
        name: name,
        aliases: <String>[
          for (final String alias in restoredAliases)
            if (seen.add(_normName(alias))) alias,
        ],
        gender: _pick(entry['gender'], _kGenders),
        age: _pick(entry['age'], _kAges),
        description: _cleanText(entry['desc'], _kMaxDescriptionLength),
        pov: pov,
        selfWords: <String>[
          if (pov && rawSelf is List)
            for (final Object? w in rawSelf)
              if (_cleanText(w, _kMaxSelfWordLength) case final String word)
                if (seenSelf.add(_normName(word))) word,
        ].take(_kMaxSelfWords).toList(),
      ),
    );
  }
  return (
    ops: ops,
    rawCount: array.length,
    looping: _looksLooping(array, _kMaxRosterOpsPerChunk),
    end: found.end,
  );
}

/// 第一遍回复的失败原因；null 表示可用。
///
/// 空数组 `[]`（`rawCount == 0`）表示本块没有可登记的新角色 / 别名，是合法回复；
/// 非空数组但一条都没解析出来（`rawCount > 0 && ops.isEmpty`）才是坏输出。
String? ttsRosterReplyFailureReason(TtsRosterParseResult? parsed) {
  if (parsed == null) return 'no JSON array';
  if (parsed.looping) return 'looping output';
  if (parsed.ops.isEmpty && parsed.rawCount > 0) return 'no usable entries';
  return null;
}

/// 把 [section] 这一章第一遍的操作依次并进 [cast]：
/// - add / update 同一口径：名字（或它的别名）已在表里就补别名 / 空特征（不覆盖
///   已有值——那可能是用户改的），否则新增；
/// - 别名若是另一个人的名字或别名就丢掉（那是 merge 的事，不能悄悄把两人并了）；
/// - merge 走 [TtsCast.renameSpeaker]：台词、声音、角色表、叙述者指针一起并，旧名
///   成为别名。`into` 不在表里的 merge 忽略；
/// - 常见的第一人称自称（[isCastFirstPersonWord]）不是名字：当别名交来的丢掉，当
///   名字交来的整条不收（表里已有角色恰好叫这个名字的除外），也不拿它去并人——
///   否则各章的「我」会并成同一个角色；
/// - 这条操作自己报的 `self` 与名字撞了时，先后与 [TtsCastSpeakerIndex.resolve]
///   同一口径「名字 > 自称 > 别名」：`self` 里与这条操作的名字相同的词不算自称
///   （用名字自称的叙述者；`self` 否决不了自己这条操作的名字），其余的 `self` 不
///   当别名收；
/// - 带 `pov` 的 add / update 把这个角色登记成 [section] 的第一人称叙述者
///   （[TtsCast.addNarrator]）。
///
/// 返回整条没收的操作与原因：内置标注照旧略过，外部 AI 交来的要告诉对方。
List<({TtsRosterOp op, TtsRosterOpSkip reason})> applyTtsRosterOps(
  TtsCast cast,
  List<TtsRosterOp> ops, {
  required int section,
}) {
  final List<({TtsRosterOp op, TtsRosterOpSkip reason})> skipped =
      <({TtsRosterOp op, TtsRosterOpSkip reason})>[];
  for (final TtsRosterOp op in ops) {
    final TtsCastSpeakerIndex index = TtsCastSpeakerIndex(cast.roster.values);
    // 名字只由固定表否决：模型报的 self 是「这个角色怎么自称」，拿它反过来否决
    // 同一条操作的名字，用名字自称的叙述者就整条进不了表。
    bool isCommonSelfWord(String name) =>
        !index.isCanonicalName(name) && isCastFirstPersonWord(name);
    if (op.kind == TtsRosterOpKind.merge) {
      if (isCommonSelfWord(op.name) || isCommonSelfWord(op.into!)) {
        skipped.add((op: op, reason: TtsRosterOpSkip.selfWord));
        continue;
      }
      final String? into = index.canonicalOf(op.into!);
      if (into == null) {
        skipped.add((op: op, reason: TtsRosterOpSkip.unknownTarget));
        continue;
      }
      final String? from = index.canonicalOf(op.name);
      if (from == into) continue;
      if (from != null) {
        cast.renameSpeaker(from, into);
      } else {
        // 表里没有这个名字（可能只在旧台词里出现过）：台词照并，名字记成别名。
        cast.renameSpeaker(op.name, into);
        cast.mergeRoster(<TtsCastCharacter>[
          TtsCastCharacter(name: into, aliases: <String>[op.name]),
        ]);
      }
      continue;
    }
    if (isCommonSelfWord(op.name)) {
      skipped.add((op: op, reason: TtsRosterOpSkip.selfWord));
      continue;
    }
    final String name = index.canonicalOf(op.name) ?? op.name;
    final Set<String> ownNames = <String>{_normName(op.name), _normName(name)};
    final List<String> selfWords = <String>[
      for (final String w in op.selfWords)
        if (!ownNames.contains(_normName(w))) w,
    ];
    final Set<String> selfKeys = selfWords.map(_normName).toSet();
    final List<String> aliases = <String>[
      if (name != op.name) op.name,
      for (final String a in op.aliases)
        if (!ownNames.contains(_normName(a)) &&
            !isCommonSelfWord(a) &&
            !selfKeys.contains(_normName(a)) &&
            (index.canonicalOf(a) == null || index.canonicalOf(a) == name))
          a,
    ];
    cast.mergeRoster(<TtsCastCharacter>[
      TtsCastCharacter(
        name: name,
        aliases: aliases,
        gender: op.gender,
        age: op.age,
        description: op.description,
      ),
    ]);
    if (op.pov) cast.addNarrator(section, name, words: selfWords);
  }
  return skipped;
}

// ---------------------------------------------------------------------------
// 第二遍：逐句归属
// ---------------------------------------------------------------------------

/// 第二遍台词可用的类型（叙述是旁白专用；小说没有「不读」）。
const List<CastLineKind> kTtsCastDialogueKinds = <CastLineKind>[
  CastLineKind.spoken,
  CastLineKind.shout,
  CastLineKind.mutter,
  CastLineKind.thought,
  CastLineKind.monologue,
];

String ttsCastLinesSystemPrompt(TtsCastScript script) {
  final _TtsCastExamples x = _TtsCastExamples.of(script);
  return '''
You attribute dialogue in a novel to speakers so an audiobook can give each character a different voice, and give each line a little direction.

You get the cast list, the last few lines already attributed (for turn-taking), and numbered lines from one chapter (lines marked "context" only help you infer speakers; never label them). Return ONLY a JSON array, no prose, no code fence, and always close the array with "]":
[{"i":3,"s":"${x.heroine}","k":"shout","e":"anger","ei":70,"tone":"${x.toneDesperate}","c":0.95,"ev":"explicit"},{"i":5,"s":"${x.hero}","k":"thought","beat":400,"c":0.6,"ev":"implicit"},{"i":8,"s":"unknown","c":0.2,"ev":"implicit"},{"i":11,"s":"narrator"}]
- "i": the line number. Write the entries in ascending line order.
- "s": who speaks the line: EXACTLY one canonical name from the cast list; "unknown" when it is dialogue but you cannot tell who says it; or "narrator" for a starred line that nobody says aloud (see Rules). Never use a name that is not in the cast list; never use an alias.
- "k": optional, one of ${kTtsCastDialogueKinds.map((CastLineKind k) => '"${k.wire}"').join(' | ')}. "spoken" = normal speech (the default); "shout"; "mutter" = quiet talking to oneself; "thought" = inner voice written as a quoted thought, e.g. （…）; "monologue" = a longer first-person inner passage set off like dialogue.
- "beat": optional extra pause after the line in milliseconds (0..${CastLineLimits.maxBeatMs}), only for dramatic timing.
- "e": optional emotion, one of ${CastEmotion.values.map((CastEmotion e) => '"${e.wire}"').join(' | ')}; "ei": its intensity 0..100. Omit both when neutral.
- "tone": optional short acting note in ${x.languageName} (at most 20 characters, e.g. ${x.toneExamples}) saying HOW the line is delivered — the nuance the emotion word cannot carry.
- "c": your confidence from 0 to 1.
- "ev": "explicit" (an attribution like ${x.explicitTag} names the speaker), "anaphoric" (a pronoun, title or description refers to them, e.g. ${x.anaphoricTags}), or "implicit" (no tag; inferred from turn-taking, address terms, speech style).

Rules:
- Include the lines that are spoken (or clearly voiced aloud) by a character: dialogue, usually inside ${x.quotes}. Unstarred narration, descriptions, inner monologue written as narration and titles are the narrator: do NOT include them.
- Lines numbered with a "*" (e.g. "7*: ${x.starredExample}") open or continue a quotation. Give EVERY starred line an entry: its speaker, "unknown", or {"i":N,"s":"narrator"} when the quoted text is not said by anyone — a book, song or work title (${x.workTitle}), a sign or notice (${x.sign}), a quoted word or phrase, a written message read silently. A starred line you leave out goes to a human for review, so decide it yourself; when it could be either, prefer "unknown" over "narrator".
- First-person books: when the message has a "[first-person narrator of this chapter]" section, this chapter is told by the character named there, and the first-person word (${x.firstPerson}) in the narration means them. Their quoted lines get THAT character's canonical name — in a two-person scene they are usually every other line — while the unquoted narration stays the narrator and is not included. Never answer with the first-person word itself. Another chapter may be told by a different character: go only by this message's section. Characters who are only mentioned or remembered in the narration do not speak in the scene.
- A long utterance may be split across several consecutive lines; label every line of it with the same speaker.
- Use the attribution tags, turn-taking (in a two-person exchange speakers usually alternate), how characters address each other, their speech style and gender, and the surrounding narration (including context lines and the already-attributed lines).
- Prefer "unknown" with a low "c" over guessing.
- Direct each line's delivery on its own. When the same speaker says several lines in a row, do NOT copy one direction across all of them: read each line's ${x.deliveryCues} and what the line does (apology, excuse, empathy, promise, plea, emotional appeal, …) and give each line its own "e" / "ei" / "tone", so the delivery changes from line to line the way a real actor's would.
''';
}

/// 提示词示例用哪种文字：小模型会照抄示例的语言（日文示例 → 中文书的 desc /
/// tone 也写成日文、引号与对白标记认得差），所以按书的正文挑示例。
enum TtsCastScript { japanese, chinese, other }

/// 按正文判断文字：假名占汉字 + 假名的六分之一以上是日文（日文小说一般四到六成）；汉字为主、几乎没有假名是中文；
/// 其余（拉丁 / 韩文…）用中性的英文示例。只看前 [_kScriptSampleChars] 个字符。
///
/// 不读书的语言元数据：EPUB 的 `dc:language` 与用户设的语言都可能是错的，
/// 正文本身才是模型要读的东西。
TtsCastScript detectTtsCastScript(Iterable<String> texts) {
  int kana = 0;
  int han = 0;
  int letters = 0;
  int seen = 0;
  for (final String text in texts) {
    for (final int rune in text.runes) {
      if (++seen > _kScriptSampleChars) break;
      if (_isKana(rune)) {
        kana++;
      } else if (_isHan(rune)) {
        han++;
      } else if (_isLetter(rune)) {
        letters++;
      }
    }
    if (seen > _kScriptSampleChars) break;
  }
  final int cjk = kana + han;
  if (cjk == 0 || cjk * 2 < letters) return TtsCastScript.other;
  return kana * 6 >= cjk ? TtsCastScript.japanese : TtsCastScript.chinese;
}

const int _kScriptSampleChars = 20000;

/// 平假名 / 片假名，不含长音符「ー」与中点「・」（中文书里也会出现）。
bool _isKana(int r) =>
    (r >= 0x3041 && r <= 0x309F) ||
    (r >= 0x30A0 && r <= 0x30FA) ||
    (r >= 0x31F0 && r <= 0x31FF);

bool _isHan(int r) =>
    (r >= 0x4E00 && r <= 0x9FFF) ||
    (r >= 0x3400 && r <= 0x4DBF) ||
    (r >= 0xF900 && r <= 0xFAFF);

bool _isLetter(int r) =>
    (r >= 0x41 && r <= 0x5A) ||
    (r >= 0x61 && r <= 0x7A) ||
    (r >= 0xC0 && r <= 0x24F) ||
    (r >= 0x370 && r <= 0x52F) ||
    (r >= 0xAC00 && r <= 0xD7AF);

/// 两遍提示词里随文字变的示例。
class _TtsCastExamples {
  const _TtsCastExamples({
    required this.languageName,
    required this.heroine,
    required this.heroineNick,
    required this.heroineDescription,
    required this.heroineDesc,
    required this.hero,
    required this.heroFullName,
    required this.heroHonorific,
    required this.heroAltName,
    required this.unnamedLabels,
    required this.toneDesperate,
    required this.toneExamples,
    required this.explicitTag,
    required this.anaphoricTags,
    required this.quotes,
    required this.starredExample,
    required this.workTitle,
    required this.sign,
    required this.deliveryCues,
    required this.firstPerson,
    required this.firstPersonWord,
    required this.narratorLabel,
  });

  factory _TtsCastExamples.of(TtsCastScript script) => switch (script) {
    TtsCastScript.japanese => _ja,
    TtsCastScript.chinese => _zh,
    TtsCastScript.other => _other,
  };

  final String languageName;
  final String heroine;
  final String heroineNick;
  final String heroineDescription;
  final String heroineDesc;
  final String hero;
  final String heroFullName;
  final String heroHonorific;
  final String heroAltName;
  final String unnamedLabels;
  final String toneDesperate;
  final String toneExamples;
  final String explicitTag;
  final String anaphoricTags;
  final String quotes;
  final String starredExample;
  final String workTitle;
  final String sign;
  final String deliveryCues;

  /// 第一人称叙述用的自称（第一人称小说里叙述者也是会说话的角色）。
  final String firstPerson;

  /// 操作示例里 `self` 的那一个自称。
  final String firstPersonWord;

  /// 叙述者还没有名字时用的描述性标签示例（不能是自称）。
  final String narratorLabel;

  static const _TtsCastExamples _ja = _TtsCastExamples(
    languageName: 'Japanese',
    heroine: 'エミリア',
    heroineNick: 'エミリアたん',
    heroineDescription: '銀髪の少女',
    heroineDesc: '穏やかなハーフエルフ、丁寧な口調',
    hero: 'スバル',
    heroFullName: '菜月昴',
    heroHonorific: 'スバルくん',
    heroAltName: '昴',
    unnamedLabels: '店主, 少女, 男の声',
    toneDesperate: '必死に食い下がる',
    toneExamples: '"おずおずと", "必死に食い下がる", "声を落として"',
    explicitTag: '「…」とスバルは言った',
    anaphoricTags: 'と彼女は言った, 少女が呟いた',
    quotes: '「」 or 『』',
    starredExample: '『…』',
    workTitle: '『書名』',
    sign: '「立ち入り禁止」',
    deliveryCues: 'sentence-final particles',
    firstPerson: '"私", "僕", "俺"',
    firstPersonWord: '"僕"',
    narratorLabel: '"主人公"',
  );

  static const _TtsCastExamples _zh = _TtsCastExamples(
    languageName:
        'Chinese (the same characters, simplified or traditional, as the book)',
    heroine: '林小雪',
    heroineNick: '小雪',
    heroineDescription: '银发少女',
    heroineDesc: '温柔内向，说话轻声细语',
    hero: '陈默',
    heroFullName: '陈默然',
    heroHonorific: '陈同学',
    heroAltName: '阿默',
    unnamedLabels: '店主, 少女, 男人的声音',
    toneDesperate: '拼命争辩',
    toneExamples: '"怯生生地", "拼命争辩", "压低声音"',
    explicitTag: '“……”陈默说道 / 「……」陈默说',
    anaphoricTags: '她低声说, 少女喃喃道',
    quotes: '“” or 「」 / 『』',
    starredExample: '“……”',
    workTitle: '《书名》',
    sign: '“禁止入内”',
    deliveryCues: 'sentence-final particles (吧、呢、啊、嘛…)',
    firstPerson: '"我" (or "本小姐", "在下"…)',
    firstPersonWord: '"我"',
    narratorLabel: '"主人公"',
  );

  static const _TtsCastExamples _other = _TtsCastExamples(
    languageName: "the book's language",
    heroine: 'Emily',
    heroineNick: 'Em',
    heroineDescription: 'the silver-haired girl',
    heroineDesc: 'gentle, soft-spoken, polite',
    hero: 'Sam',
    heroFullName: 'Samuel Carter',
    heroHonorific: 'Mr. Carter',
    heroAltName: 'Sammy',
    unnamedLabels: 'shopkeeper, girl, man\'s voice',
    toneDesperate: 'pleading desperately',
    toneExamples: '"timidly", "pleading desperately", "lowering her voice"',
    explicitTag: '"…," Sam said',
    anaphoricTags: 'she said, the girl whispered',
    quotes: '“” or ""',
    starredExample: '"…"',
    workTitle: 'a book title in quotes',
    sign: '"No Entry"',
    deliveryCues: 'wording and punctuation',
    firstPerson: '"I"',
    firstPersonWord: '"I"',
    narratorLabel: '"the protagonist"',
  );
}

/// 滚动上下文里的一句已归属台词。
typedef TtsCastRecentLine = ({String speaker, String text});

/// 第二遍一块的用户消息。[roster] 由调用方按台词数降序排好；[recent] = 上一块
/// 最后几句已归属的台词（本章第一块为空）；[narrators] = 这一章的第一人称叙述者
/// （[TtsCastSpeakerIndex.narrators]，没有就不出现那一节）。
String buildTtsCastLinesUserPrompt(
  TtsCastChunk chunk, {
  required List<TtsCastCharacter> roster,
  List<CastTextSubstitution> substitutions = const <CastTextSubstitution>[],
  CastPromptRoster? promptRoster,
  required List<TtsCastRecentLine> recent,
  List<TtsCastPov> narrators = const <TtsCastPov>[],
}) {
  final CastPromptRoster view =
      promptRoster ??
      CastPromptRoster(roster: roster, substitutions: substitutions);
  final StringBuffer b = StringBuffer();
  b.writeln('[cast list]');
  if (roster.isEmpty) {
    b.writeln(
      '(empty: use "unknown" for every spoken line, "narrator" for starred lines nobody says aloud)',
    );
  } else {
    for (final TtsCastCharacter c in view.characters.take(
      kTtsCastMaxRosterInPrompt,
    )) {
      b.writeln(_rosterLine(c, withDescription: false));
    }
  }
  b.writeln();
  if (narrators.isNotEmpty) {
    b.writeln('[first-person narrator of this chapter]');
    if (narrators.length > 1) {
      b.writeln(
        '(the point of view changes within the chapter; narrators in order of appearance — tell from the narration around each line who is narrating)',
      );
    }
    for (final TtsCastPov p in narrators) {
      final String words = p.words
          .map((String w) => applyCastSubstitutions(w, substitutions))
          .join('、');
      b.writeln(
        '- ${view.speakerFor(p.name)}${words.isEmpty ? '' : ' (the narration calls them: $words)'}',
      );
    }
    b.writeln();
  }
  if (recent.isNotEmpty) {
    b.writeln('[already attributed, just before]');
    for (final TtsCastRecentLine r in recent) {
      final String speaker = view.speakerFor(r.speaker);
      final String who = speaker == kTtsUnknown ? 'unknown' : speaker;
      b.writeln(
        '$who: ${_oneLine(applyCastSubstitutions(r.text, substitutions))}',
      );
    }
    b.writeln();
  }
  if (chunk.before.isNotEmpty) {
    b.writeln('[context before]');
    for (final TtsPlanSentence s in chunk.before) {
      b.writeln(
        'context: ${_oneLine(applyCastSubstitutions(s.text, substitutions))}',
      );
    }
    b.writeln();
  }
  b.writeln('[lines to label]');
  for (int i = 0; i < chunk.sentences.length; i++) {
    b.writeln(
      '${i + 1}${chunk.dialogue[i] ? '*' : ''}: ${_oneLine(applyCastSubstitutions(chunk.sentences[i].text, substitutions))}',
    );
  }
  if (chunk.after.isNotEmpty) {
    b.writeln();
    b.writeln('[context after]');
    for (final TtsPlanSentence s in chunk.after) {
      b.writeln(
        'context: ${_oneLine(applyCastSubstitutions(s.text, substitutions))}',
      );
    }
  }
  b.writeln();
  b.write('Return the JSON array for lines 1-${chunk.sentences.length} only.');
  return b.toString();
}

/// 模型给的一行归属；[index] 是块内编号（1 起），[speaker] 已解析成规范名 /
/// [kTtsUnknown] / [kTtsNarrator]。
class TtsCastLabel {
  const TtsCastLabel({
    required this.index,
    required this.speaker,
    this.kind,
    this.direction = const CastLineDirection(),
    this.confidence,
    this.evidence,
  });

  final int index;
  final String speaker;

  /// 台词类型（只收 [kTtsCastDialogueKinds]）；null = 没标（按说话人推断）。
  final CastLineKind? kind;

  /// 一拍 / 情绪 + 强度（已夹到范围；种子与语速等不收 AI 的）。
  final CastLineDirection direction;
  final double? confidence;
  final TtsCastEvidence? evidence;
}

/// 解析结果：[rawCount] = 数组元素数（含不合格的），用来区分「模型说没有台词」与
/// 「模型回了一堆认不出的东西」；[looping] 见 [parseTtsRosterReply]；[end] = 数组
/// 怎么收尾的；[covered] = 模型按顺序答到了第几行——回复里编号一路递增的那一段的
/// 最后一个编号（一个合格编号都没有为 0）。数组没写完时，1..[covered] 行是模型
/// 已经过完的（给了归属，或按规则略过），[covered] 之后的行它还没看到，要接着问；
/// 乱序跳着答的回复只认到第一次回头之前，后面的不算过完。
typedef TtsCastParseResult = ({
  List<TtsCastLabel> labels,
  int rawCount,
  bool looping,
  TtsCastReplyEnd end,
  int covered,
});

/// 归属给 [speaker] 的一行，[entry] 是模型那条回复（字段名见
/// [ttsCastLinesSystemPrompt]）：旁白不带演出字段与把握。外部 AI 交来的标注换成同一组
/// 字段名后也走这里。
TtsCastLabel ttsCastLabelOf(
  int index,
  String speaker,
  Map<Object?, Object?> entry,
) {
  final bool narrator = speaker == kTtsNarrator;
  return TtsCastLabel(
    index: index,
    speaker: speaker,
    kind: narrator ? null : ttsCastDialogueKind(entry['k']),
    direction: narrator ? const CastLineDirection() : ttsCastAiDirection(entry),
    confidence: narrator ? null : _asConfidence(entry['c']),
    evidence: narrator
        ? null
        : switch (entry['ev']) {
            'explicit' => TtsCastEvidence.explicit,
            'anaphoric' => TtsCastEvidence.anaphoric,
            'implicit' => TtsCastEvidence.implicit,
            _ => null,
          },
  );
}

/// 一条归属 → 选角表里的行（llm 来源：重新标注会换掉，把握低的进复核）。
TtsCastLine ttsCastLineOfLabel(TtsCastLabel l) => TtsCastLine(
  speaker: l.speaker,
  source: TtsCastSource.llm,
  kind: l.kind,
  beatMs: l.direction.beatMs,
  emotion: l.direction.emotion,
  intensity: l.direction.intensity,
  tone: l.direction.tone,
  confidence: l.confidence,
  evidence: l.evidence,
);

/// 解析第二遍回复。找不到可解析的 JSON 数组返回 null。编号越界 / 重复（取第一个）
/// / 缺说话人的元素丢弃；说话人按 [speakers] 解析（别名 → 规范名，表外 → 不明；
/// 模型回了第一人称自称时按这一章的叙述者解析，见
/// [TtsCastSpeakerIndex.firstPerson]）。
TtsCastParseResult? parseTtsCastReply(
  String reply,
  int lineCount, {
  required TtsCastSpeakerIndex speakers,
  CastPromptRoster? promptRoster,
  List<Object?> Function(List<Object?> items)? restoreItems,
}) {
  final _ReplyArray? found = _replyJsonArray(_stripFences(reply));
  if (found == null) return null;
  final List<Object?> array = restoreItems?.call(found.items) ?? found.items;
  final Map<int, TtsCastLabel> byIndex = <int, TtsCastLabel>{};
  int covered = 0;
  bool ascending = true;
  for (final Object? entry in array) {
    if (entry is! Map) continue;
    final int? index = _asIndex(entry['i']);
    if (index == null || index < 1 || index > lineCount) continue;
    if (ascending && index > covered) {
      covered = index;
    } else {
      ascending = false;
    }
    if (byIndex.containsKey(index)) continue;
    final String? raw = _cleanName(entry['s'], allowReserved: true);
    if (raw == null) continue;
    final String speaker =
        speakers.firstPerson(raw) ??
        promptRoster?.canonicalName(raw) ??
        speakers.resolve(promptRoster?.restoreSpeaker(raw) ?? raw);
    byIndex[index] = ttsCastLabelOf(index, speaker, entry);
  }
  final List<TtsCastLabel> labels = byIndex.values.toList()
    ..sort((TtsCastLabel a, TtsCastLabel b) => a.index.compareTo(b.index));
  return (
    labels: labels,
    rawCount: array.length,
    looping: _looksLooping(array, lineCount * 2 + 10),
    end: found.end,
    covered: covered,
  );
}

/// 第二遍回复的失败原因；null 表示可用。
///
/// 空数组 `[]`（`rawCount == 0`）表示模型按提示词判断本块没有角色说出口的台词
/// （如著者简介、后记、既刊案内、引言或纯旁白里的书名 / 标牌），属于合法回复；
/// 只有缺少 JSON 数组、复读或非空数组全不合格（`rawCount > 0 && labels.isEmpty`）
/// 才判为坏输出。
String? ttsCastReplyFailureReason(TtsCastParseResult? parsed) {
  if (parsed == null) return 'no JSON array';
  if (parsed.looping) return 'looping output';
  if (parsed.labels.isEmpty && parsed.rawCount > 0) return 'no usable entries';
  return null;
}

/// 本地校验 AI 给的台词类型：不在词表、或是旁白专用的「叙述」/ 小说没有的「不读」，
/// 一律当作没标。
CastLineKind? ttsCastDialogueKind(Object? raw) {
  final CastLineKind? kind = CastLineKind.parse(raw);
  return kTtsCastDialogueKinds.contains(kind) ? kind : null;
}

/// AI 给的演出字段：只收一拍、情绪 + 强度与语气说明（夹取规则与漫画共用
/// [CastLineDirection.fromJson]）；种子 / 语速 / 音高 / 音量不归 AI 定。
CastLineDirection ttsCastAiDirection(Map<Object?, Object?> entry) {
  return CastLineDirection.fromJson(<Object?, Object?>{
    'beat': entry['beat'],
    'e': entry['e'],
    'ei': entry['ei'],
    'tone': entry['tone'],
  });
}

/// 一块的整套行标注：模型回了的行按回复（含模型对 `*` 行显式回的旁白，不进复核）；
/// 没回的台词行记 [kTtsUnknown] + 零把握（进复核），其余没回的行记旁白。全部是
/// llm 来源，重新标注时口径一致。
Map<String, TtsCastLine> ttsCastLinesForChunk(
  TtsCastChunk chunk,
  List<TtsCastLabel> labels,
) {
  final Map<int, TtsCastLabel> byIndex = <int, TtsCastLabel>{
    for (final TtsCastLabel l in labels) l.index: l,
  };
  return <String, TtsCastLine>{
    for (int i = 0; i < chunk.sentences.length; i++)
      ttsLineKey(
        chunk.sentences[i].section,
        chunk.sentences[i].matchStart,
      ): switch (byIndex[i + 1]) {
        final TtsCastLabel l => ttsCastLineOfLabel(l),
        null when chunk.dialogue[i] => const TtsCastLine(
          speaker: kTtsUnknown,
          source: TtsCastSource.llm,
          confidence: 0,
        ),
        null => const TtsCastLine(
          speaker: kTtsNarrator,
          source: TtsCastSource.llm,
        ),
      },
  };
}

/// 一块标完后的滚动上下文：这块最后 [kTtsCastRecentDialogue] 句非旁白行。
List<TtsCastRecentLine> ttsCastRecentDialogue(
  TtsCastChunk chunk,
  Map<String, TtsCastLine> lines,
) {
  final List<TtsCastRecentLine> out = <TtsCastRecentLine>[];
  for (int i = chunk.sentences.length - 1; i >= 0; i--) {
    final TtsPlanSentence s = chunk.sentences[i];
    final TtsCastLine? line = lines[ttsLineKey(s.section, s.matchStart)];
    if (line == null || line.speaker == kTtsNarrator) continue;
    out.add((speaker: line.speaker, text: s.text));
    if (out.length == kTtsCastRecentDialogue) break;
  }
  return out.reversed.toList();
}

// ---------------------------------------------------------------------------
// 共用
// ---------------------------------------------------------------------------

String _oneLine(String text) => text.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();

String? _cleanName(Object? raw, {bool allowReserved = false}) {
  if (raw is! String) return null;
  final String name = raw.trim();
  if (name.isEmpty || name.length > 40) return null;
  if (!allowReserved && _isReservedName(name)) return null;
  return name;
}

String? _cleanText(Object? raw, int maxLength) {
  if (raw is! String) return null;
  final String text = raw.trim();
  return text.isEmpty || text.length > maxLength ? null : text;
}

String? _pick(Object? raw, Set<String> allowed) {
  if (raw is! String) return null;
  final String v = raw.trim().toLowerCase();
  return allowed.contains(v) ? v : null;
}

int? _asIndex(Object? raw) => switch (raw) {
  final int v => v,
  final double v when v == v.roundToDouble() => v.toInt(),
  final String v => int.tryParse(v.trim()),
  _ => null,
};

double? _asConfidence(Object? raw) {
  final double? v = switch (raw) {
    final num n => n.toDouble(),
    final String s => double.tryParse(s.trim()),
    _ => null,
  };
  if (v == null || v.isNaN) return null;
  return v.clamp(0.0, 1.0);
}

/// 复读判定：元素数超过 [maxEntries]，或二十个以上元素里一半以上是逐字重复。
bool _looksLooping(List<Object?> array, int maxEntries) {
  if (array.length > maxEntries) return true;
  if (array.length < 20) return false;
  final Set<String> distinct = <String>{
    for (final Object? e in array) jsonEncode(e),
  };
  return distinct.length * 2 < array.length;
}

/// 去掉代码围栏与推理模型夹在正文里的 `<think>…</think>`（思考里常复述示例数组）。
/// 没闭合的 `<think>` 一直删到结尾：输出在思考途中被截断时后面全是思考，里面
/// 复述的示例数组不是回复。
String _stripFences(String reply) => reply
    .replaceAll(RegExp(r'<think>[\s\S]*?(?:</think>|$)'), '')
    .replaceAll(RegExp(r'```[a-zA-Z]*'), '');

/// 回复里那个数组读出来的元素，以及它怎么收尾的。
typedef _ReplyArray = ({List<Object?> items, TtsCastReplyEnd end});

/// 回复里的那个 JSON 数组：第一个「`[` 后紧跟 `{` 或 `]`」的数组，即对象数组或
/// 空数组。说明文字里的 `[passage]`、元素里的别名表 `["…"]` 都不是回复，跳过。
///
/// 数组没有完整写完（小模型漏掉末尾的 `]`、最后一个元素写坏、输出被截断）时收下
/// 已经完整的 `{…}` 元素并如实报告收尾方式（[TtsCastReplyEnd]），不退到嵌套的别名
/// 表——BUG-5466 的旧实现正是退到了 `["黑儀","戰原"]`，把整块判成「没有可用条目」。
/// 一个完整元素都没有的不算找到。
_ReplyArray? _replyJsonArray(String text) {
  for (
    int start = text.indexOf('[');
    start >= 0;
    start = text.indexOf('[', start + 1)
  ) {
    final String? first = _nextNonSpace(text, start + 1);
    if (first != '{' && first != ']') continue;
    final _ReplyArray? array = _decodeArrayAt(text, start);
    if (array != null) return array;
  }
  return null;
}

/// 从 [start]（一个 `[`）起解出数组：括号能配上且整体合法就整个解码；否则逐个
/// 收下完整的 `{…}` 元素，遇到坏元素 / 没闭合的结尾就停。一个都收不到返回 null。
_ReplyArray? _decodeArrayAt(String text, int start) {
  final int? end = _matchingClose(text, start);
  if (end != null && text[end] == ']') {
    try {
      final Object? decoded = jsonDecode(text.substring(start, end + 1));
      if (decoded is List) {
        return (items: decoded, end: TtsCastReplyEnd.closed);
      }
    } on FormatException {
      // 落到下面逐个收元素。
    }
  }
  final List<Object?> items = <Object?>[];
  int i = start + 1;
  while (true) {
    while (i < text.length && (text[i] == ',' || text[i].trim().isEmpty)) {
      i++;
    }
    if (i >= text.length || text[i] != '{') break;
    final int? close = _matchingClose(text, i);
    if (close == null || text[close] != '}') break;
    final Object? item;
    try {
      item = jsonDecode(text.substring(i, close + 1));
    } on FormatException {
      break;
    }
    items.add(item);
    i = close + 1;
  }
  if (items.isEmpty) return null;
  // 停下的地方后面什么都没有（i 已越过空白与逗号）= 只是少了 `]`；还有内容 =
  // 停在一个没写完 / 写坏的元素上。
  return (
    items: items,
    end: i >= text.length ? TtsCastReplyEnd.unterminated : TtsCastReplyEnd.cut,
  );
}

String? _nextNonSpace(String text, int from) {
  for (int i = from; i < text.length; i++) {
    if (text[i].trim().isNotEmpty) return text[i];
  }
  return null;
}

/// [start] 处的 `[` / `{` 配对的闭括号下标（跳过字符串字面量）；没闭合返回 null。
/// 闭括号类型由调用方核对。
int? _matchingClose(String text, int start) {
  int depth = 0;
  bool inString = false;
  for (int i = start; i < text.length; i++) {
    final String c = text[i];
    if (inString) {
      if (c == r'\') {
        i++;
      } else if (c == '"') {
        inString = false;
      }
      continue;
    }
    switch (c) {
      case '"':
        inString = true;
      case '[' || '{':
        depth++;
      case ']' || '}':
        depth--;
        if (depth == 0) return i;
        if (depth < 0) return null;
    }
  }
  return null;
}
