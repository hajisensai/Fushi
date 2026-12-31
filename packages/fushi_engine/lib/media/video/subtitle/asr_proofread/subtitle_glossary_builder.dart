/// S0：作品专名表的生成与校验（spec `2026-10-19-video-asr-llm-subtitle-pipeline`
/// 第 3 节，移植自基准 `C:\asr_bench\scripts\series_glossary.py`）。
///
/// 数据源优先级：刮削数据（日文原名 / AniDB 汉字标题 / 角色日文名，**权威**）→
/// 百科页正文（[WebKnowledgeClient] 按日文原名抓；不依赖提供商的联网工具）→ AI
/// 整理成 `[{ja, reading, kind, misrecognitions}]`。提示词要求写法只取资料、不取
/// ASR：ASR 抽样只用来确认「是哪部作品」（同名作品会撞，「sin 七つの大罪」被查成
/// 铃木央的《七つの大罪》）。
///
/// 两道程序校验，不过就带反馈重做，仍不过抛 [SubtitleGlossaryValidationFailure]
/// （UI 要让用户处理）：
/// - 身份校验（[subtitleGlossaryCoverage]）：表中人名有多少真的出现在 ASR 文本里。
///   实测查错作品的表 2/40，对的 14/21，阈值 [kSubtitleGlossaryCoverageThreshold]。
/// - 矛盾校验（[subtitleGlossaryConflicts]）：某条的正式写法出现在另一条的误写里，
///   或类别带「要確認」之类注记。
///
/// 合并已有表：`userEdited` 条目原样保留、不被覆盖；资料指纹（[subtitleGlossaryFingerprint]）
/// 没变且已有表时不重新生成。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/ai/web_knowledge.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/ai_text_completer.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_draft.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_prompts_zh.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_pipeline_cancel.dart';
import 'package:path/path.dart' as p;

/// 身份校验阈值：表中人名在 ASR 文本里出现的比例下限（同基准 `0.35`）。
const double kSubtitleGlossaryCoverageThreshold = 0.35;

/// 人名条目少于这个数时不做身份校验（样本太小，判不出来；同基准 `< 4`）。
const int kSubtitleGlossaryCoverageMinNames = 4;

/// 提示词 / 校验规则的版本：改了提示词要 +1，让已有表的指纹失效、重新生成。只改
/// 输出格式、不改表内容的改动不 +1（JSON → 行协议时 v1 的表照用，不白花钱重生成）。
const int kSubtitleGlossaryPromptVersion = 1;

/// 专名表的行格式（生成 / 重做 / 续写共用，也是重做时把现有表交回模型的写法）：
/// `正式表記<TAB>読み<TAB>種類<TAB>誤表記、誤表記`，最后一行 [kAiLineReplyEnd]。
/// 一行一条：输出截断时只丢最后半行，续写接着要剩下的（[kSubtitleGlossaryContinue]）。
const String kSubtitleGlossaryLineFormat =
    '出力は 1 行 1 項目(説明文・JSON・コードブロックなし): '
    '正しい表記<TAB>読み(ひらがな)<TAB>種類<TAB>誤表記の例(「、」区切り、無ければ空)。'
    '最後の行に END とだけ書く。例:\n'
    '唯\tゆい\t人名(平沢唯の名)\t結衣、悠依\n'
    'END';

/// 生成提示词（`series_glossary.py` 的 `PROMPT`）。
///
/// 与基准的唯一差别：基准让 Claude CLI 自己 WebSearch，这里不依赖提供商的联网
/// 工具，改成把刮削数据与百科页正文放进 `{sources}` 交给模型——「必要ならWeb検索で…
/// 確認してください」一句相应改成按资料确认。其余规则逐字照搬。
const String kSubtitleGlossaryPrompt =
    '''日本のアニメ「{title}」(全シーズン・劇場版を含む)の日本語字幕を音声認識で作ります。誤認識されやすい固有名詞の表を作ってください。
正しい表記は下の資料(公式データ・百科事典の抜粋)で確認してください。資料に無い項目は、作品の公式表記を確かに知っている場合だけ含めてください。
含めるもの: 主要・準主要キャラクターのフルネーム、作中での呼ばれ方(愛称・あだ名・敬称付きの呼び方、例: りっちゃん、ムギちゃん、あずにゃん)、
楽器やペットなど名前の付いた物、部活・バンド名・学校名・曲名、作品特有の用語。
各項目に正しい表記・読み(ひらがな)・音声認識で出やすい誤表記の例(あれば)を付ける。
{sources}
{identity}
$kSubtitleGlossaryLineFormat''';

/// 身份确认用的 ASR 抽样（`IDENTITY`；「Web で確認」改为按资料确认）。
const String kSubtitleGlossaryIdentity =
    '''作品の特定用の資料(表記の根拠にはしない): 下は実際の音声を音声認識した抜粋(誤りを含む)。
同名・類似タイトルの別作品(原作違い・リメイク・スピンオフ等)と取り違えないよう、抜粋に出てくる登場人物・用語と一致する作品であることを
資料で確認してから表を作ること。正しい表記は抜粋ではなく公式データ・百科事典等の資料から取ること。
抜粋:
{lines}
''';

/// 身份校验不过时追加的反馈（`WRONG_WORK`，逐字照搬）。
const String kSubtitleGlossaryWrongWork = '''
前回作った表の人名はほとんど音声に出てこなかった(別作品の表だった可能性が高い): {miss}
音声に実際に多く出てくるカタカナ語: {heard}
これらの名前が登場する作品を特定し直して、その作品の表を作ること。
''';

/// 矛盾校验不过时的重做提示（`RECHECK`；「WebSearch / WebFetch で」改为按资料）。
const String kSubtitleGlossaryRecheck =
    '''アニメ「{title}」の固有名詞表に矛盾があります。下の資料で公式サイト・Wikipedia 等の正式表記を確認し、修正した表全体を出力してください。
- 同じ人物・用語の別表記は1項目にまとめ、正式表記を ja に、それ以外は misrecognitions に入れる。
- 音声認識の出力をそのまま正式表記にしない。確認できない項目は削除する。「要確認」などの注記を残さない。
- 現在の表は 正式表記<TAB>読み<TAB>種類<TAB>誤表記 の形式。
{sources}
矛盾:
{issues}
現在の表:
{table}
$kSubtitleGlossaryLineFormat''';

/// 专名表一次 [SubtitleGlossaryBuilder] 请求（首轮 + 续写）最多问几轮。
///
/// 表的条目集合是开放的（模型可以一直编新条目），不像 S3 / S4 按 id 问必然收敛，所以
/// 必须封顶。续写只在上一轮撞上输出上限时才发生；每轮上限
/// [kSubtitleAiMaxOutputTokens]（实测 60 条 ~5k token，一轮 ~100 条），5 轮 ≈ 500 条，
/// 远超单部作品（含全季、剧场版）的真实表；这张表还要整张放进 S3 / S4 每一批的稳定
/// 前缀，比这更长也没法用。封顶同时限住了续写提示里 `{done}` 清单的长度。
const int kSubtitleGlossaryMaxRounds = 5;

/// 回复撞上输出上限被截断后的续写要求（追加在本次内容之后；`{done}` = 已收到的
/// 条目的 `ja`）。
const String kSubtitleGlossaryContinue =
    '前回の出力は長さの上限で途中で切れました。出力済みの項目(ja): {done}\n'
    'これらは繰り返さず、残りの項目だけを同じ形式で出力し、最後の行に END と'
    '書いてください。残りが無ければ END だけを出力してください。';

final RegExp _kKatakanaRun = RegExp('[ァ-ヺー]{2,}');
final RegExp _kReadingNoise = RegExp(r'[\s・]');

/// 「这条没核实」的注记（矛盾校验）。基准原样是 `要確認|不明|ASR`，但裸「不明」会把
/// 描述事实的类别也打成矛盾：2026-10-19 基准验收《高木さん》的表写
/// 「人名(ヒロイン。フルネーム不明)」——姓名本来就没公开，这不是待核实，两次重做
/// 后仍判矛盾、整集停下。只认「表记 / 读音 / 详情不明」与独立的「(不明)」。
final RegExp _kUnverifiedKind = RegExp(
  '要確認|未確認|ASR|(?:表記|読み|正式表記|漢字|詳細)不明|^不明|[(（]不明[)）]',
);

/// 「汉字姓 + 假名名」形的全名（`緒山まひろ`）拆成两段。
final RegExp _kKanjiFamilyKanaGiven = RegExp(
  r'^([\p{Script=Han}々]{2,})([\p{Script=Hiragana}\p{Script=Katakana}ー]{2,})$',
  unicode: true,
);

/// 3~4 个汉字的中文全名（`林晓明`、`欧阳娜娜`）：台词里多叫名不叫姓，拆出最后两个字。
final RegExp _kHanFullName = RegExp(r'^\p{Script=Han}{3,4}$', unicode: true);

/// 外文名的分隔：`ロイド・フォージャー`、`Loid Forger`。
final RegExp _kNameSeparators = RegExp(r'[・･\s　=＝]+');

final RegExp _kAllHiragana = RegExp(
  r'^[\p{Script=Hiragana}ー]+$',
  unicode: true,
);

/// 全名拆出来的一段能不能单独当「听到」的证据：至少 2 个字；全是平假名的要 ≥3 个
/// ——两个平假名的名字（`みよ` `まい`）在普通台词里到处都是，会让错作品的表也「听到」。
bool _usableNamePart(String part) {
  final int n = part.runes.length;
  return n >= 2 &&
      (n >= 3 || !_kAllHiragana.hasMatch(part)) &&
      !_kHonorificParts.contains(part);
}

/// 「汉字 + 假名」交界拆出来的假名段若是敬称就不是名字：`真野ちゃん` 会拆出
/// `ちゃん`，在任何作品的台词里都出现几百次（跨作品矩阵实测：高木さん的表配 K-ON
/// 的稿，`ちゃん` 计了 207 次）。
const Set<String> _kHonorificParts = <String>{
  'ちゃん', 'チャン', 'くん', 'さん', 'さま', 'たん', 'ちん', 'せんせい', 'せんぱい', //
  '先生', '先輩', '様', '君', '殿', '氏', '姉', '兄', 'たち', '達',
};

/// 一个人名条目在 ASR 文本里可能出现的写法：正式写法、读音（平 / 片假名）、已知
/// 误写，以及全名拆出来的姓与名（同基准 `coverage` 之外的补充）。
///
/// 为什么拆：台词里叫的是名字不是全名。2026-10-19 基准验收，作品都是对的、表只列
/// 全名时：《お兄ちゃんはおしまい！》（`緒山みはり` `穂月かえで` …）22 个人名只
/// 「听到」2 个；《SPY×FAMILY》（`ヨル・フォージャー` …）21 个听到 3 个，都被判成
/// 别的作品。拆两种：外文名按 `・` / 空白分段；「汉字姓 + 假名名」按文字种类的交界分。
///
/// 普通话（[language]）另拆中文全名的名（[_kHanFullName]，取最后两个字）。
List<String> _personNameForms(
  SubtitleGlossaryEntry e, {
  VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
}) {
  final String rd = e.reading.replaceAll(_kReadingNoise, '');
  final List<String> parts = <String>[];
  final List<String> segments = e.ja
      .split(_kNameSeparators)
      .where((String x) => x.isNotEmpty)
      .toList();
  if (segments.length > 1) parts.addAll(segments);
  final RegExpMatch? split = _kKanjiFamilyKanaGiven.firstMatch(e.ja);
  if (split != null) parts.addAll(<String>[split.group(1)!, split.group(2)!]);
  if (language == VideoSubtitleLanguage.mandarin &&
      _kHanFullName.hasMatch(e.ja)) {
    final List<int> runes = e.ja.runes.toList();
    parts.add(String.fromCharCodes(runes.sublist(runes.length - 2)));
  }
  return <String>[
    e.ja,
    rd,
    _kata(rd),
    ...e.misrecognitions,
    for (final String part in parts)
      if (_usableNamePart(part)) ...<String>[part, _kata(part)],
  ];
}

String _kata(String s) => String.fromCharCodes(<int>[
  for (final int ch in s.runes)
    if (ch >= 0x3041 && ch <= 0x3096) ch + 0x60 else ch,
]);

/// 身份校验：人名条目里，有哪些（按正式写法 / 读音 / 已知误写）出现在 [spoken] 里。
/// 同 `series_glossary.py` 的 `coverage`。
({List<String> hit, List<String> miss}) subtitleGlossaryCoverage(
  List<SubtitleGlossaryEntry> entries,
  String spoken, {
  VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
}) {
  final List<String> hit = <String>[];
  final List<String> miss = <String>[];
  for (final SubtitleGlossaryEntry e in entries) {
    if (!e.isPersonName) continue;
    final List<String> forms = _personNameForms(e, language: language);
    final bool heard = forms.any(
      (String f) => f.runes.length >= 2 && spoken.contains(f),
    );
    (heard ? hit : miss).add(e.ja);
  }
  return (hit: hit, miss: miss);
}

/// 第二证据的「高频」：一个片假名词在识别稿里至少出现这么多次。
const int kSubtitleGlossaryKatakanaMinCount = 3;

/// 第二证据的门槛：高频片假名词里至少这么多个能在表里对上（正式写法 / 读音 / 误写 /
/// 全名拆段，见 [subtitleGlossaryFrequentKatakanaMatches]）。
///
/// 标定（2026-10-19 基准，8 部作品各一张 Fushi 自己生成的表 × 8 份识别稿，MOSS 与
/// 滑窗两种稿各一遍，`fushi/test/.../subtitle_glossary_builder_test.dart` 有同构样本）：
/// 对的作品配对能对上 0~6 个（K-ON 6/3、魔女の旅々 4/3、転生王女 3、小林さん 3/4、
/// SPY×FAMILY 2；高木さん / 薬屋 / おにまい 0——这几集高频片假名词本来就少）；错作品
/// 配对最多对上 1 个（K-ON 的表配 SPY×FAMILY 的稿：0）。取 2：错作品不会过，有片假名
/// 人名 / 用语的作品多一条路过关；一个都对不上的仍只能靠人名覆盖率。
const int kSubtitleGlossaryKatakanaMinMatches = 2;

/// 识别稿里出现 ≥[kSubtitleGlossaryKatakanaMinCount] 次、且能在表里对上的片假名词：
/// 与某个写法相等，或包含一个写法（`ムギちゃん` ⊃ `ムギ`），或（≥3 字时）被某个写法
/// 包含（`フォージャー` ⊂ `ロイド・フォージャー`）。表的全部条目都参与（人名之外的作品
/// 用语也是作品身份的证据）。
List<String> subtitleGlossaryFrequentKatakanaMatches(
  List<SubtitleGlossaryEntry> entries,
  String spoken,
) {
  final Set<String> forms = <String>{
    for (final SubtitleGlossaryEntry e in entries)
      for (final String f in _personNameForms(e))
        if (f.runes.length >= 2) f,
  };
  final Map<String, int> counts = <String, int>{};
  for (final RegExpMatch m in _kKatakanaRun.allMatches(spoken)) {
    counts.update(m.group(0)!, (int v) => v + 1, ifAbsent: () => 1);
  }
  return <String>[
    for (final MapEntry<String, int> w in counts.entries)
      if (w.value >= kSubtitleGlossaryKatakanaMinCount &&
          forms.any(
            (String f) =>
                f == w.key ||
                w.key.contains(f) ||
                (w.key.runes.length >= 3 && f.contains(w.key)),
          ))
        w.key,
  ];
}

/// 身份校验（无刮削路径的硬判据，有刮削时只用来出警告）：人名覆盖率
/// （[subtitleGlossaryCoveragePasses]，同基准）或高频片假名词交集
/// （[subtitleGlossaryFrequentKatakanaMatches] ≥ [kSubtitleGlossaryKatakanaMinMatches]）
/// 任一成立即通过。普通话没有片假名，第二条路自然对不上，只看人名覆盖率。
///
/// 曾试过「听到 ≥3 个人名且合计被叫到 ≥10 次」作第二条路，跨作品矩阵里被证伪：
/// 拿 5 集 K-ON 的识别稿去校验别的作品的表，高木さん / 魔女の旅々 / おにまい / 薬屋
/// 的表都会「通过」——表里难免有 `みよ` `ミナ` `試練` 这类与普通台词同形的写法，
/// 稿子一长就累计出几十次。所以第二证据改看片假名高频词。
bool subtitleGlossaryIdentityPasses(
  List<SubtitleGlossaryEntry> entries,
  String spoken, {
  VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
}) =>
    subtitleGlossaryCoveragePasses(
      subtitleGlossaryCoverage(entries, spoken, language: language),
    ) ||
    subtitleGlossaryFrequentKatakanaMatches(entries, spoken).length >=
        kSubtitleGlossaryKatakanaMinMatches;

/// 人名覆盖率是否达标：人名太少时不判（视为通过）；否则听到的占比达到
/// [kSubtitleGlossaryCoverageThreshold]（同基准）。
bool subtitleGlossaryCoveragePasses(({List<String> hit, List<String> miss}) c) {
  final int total = c.hit.length + c.miss.length;
  return total < kSubtitleGlossaryCoverageMinNames ||
      c.hit.length >= kSubtitleGlossaryCoverageThreshold * total;
}

/// 矛盾校验：同 `series_glossary.py` 的 `conflicts`（问题描述是给模型看的日文；
/// 普通话是中文，注记按 [kSubtitleGlossaryUnverifiedKindZh]）。
List<String> subtitleGlossaryConflicts(
  List<SubtitleGlossaryEntry> entries, {
  VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
}) {
  final bool zh = language == VideoSubtitleLanguage.mandarin;
  final RegExp unverified = zh
      ? kSubtitleGlossaryUnverifiedKindZh
      : _kUnverifiedKind;
  final Set<String> canon = <String>{
    for (final SubtitleGlossaryEntry e in entries) e.ja,
  };
  final List<String> out = <String>[];
  for (final SubtitleGlossaryEntry e in entries) {
    for (final String m in e.misrecognitions) {
      if (canon.contains(m) && m != e.ja) {
        out.add(
          zh
              ? '「$m」${SubtitleGlossarySourceLabelsZh.conflictBoth}「${e.ja}」'
              : '「$m」は正式表記の項目でもあるが、「${e.ja}」の誤表記にも入っている',
        );
      }
    }
    if (unverified.hasMatch(e.kind)) {
      out.add('「${e.ja}」: ${e.kind}');
    }
  }
  return out;
}

/// ASR 文本里出现最多的片假名词（`Counter(KATA.findall(spoken)).most_common(n)`；
/// 同频按首次出现先后）。
List<String> mostCommonKatakana(String spoken, int n) {
  final Map<String, int> count = <String, int>{};
  for (final RegExpMatch m in _kKatakanaRun.allMatches(spoken)) {
    count.update(m.group(0)!, (int v) => v + 1, ifAbsent: () => 1);
  }
  final List<MapEntry<String, int>> ordered = count.entries.toList();
  final Map<String, int> firstSeen = <String, int>{
    for (int i = 0; i < ordered.length; i++) ordered[i].key: i,
  };
  ordered.sort((MapEntry<String, int> a, MapEntry<String, int> b) {
    final int byCount = b.value.compareTo(a.value);
    return byCount != 0
        ? byCount
        : firstSeen[a.key]!.compareTo(firstSeen[b.key]!);
  });
  return <String>[for (final MapEntry<String, int> e in ordered.take(n)) e.key];
}

/// 身份确认用的抽样：前 3 集，每集均匀取 ≤25 行（同基准
/// `texts[e][::max(1, len // 25)][:25]`）。
List<String> subtitleGlossaryIdentitySample(List<List<String>> episodes) {
  final List<String> out = <String>[];
  for (final List<String> texts in episodes.take(3)) {
    final int step = texts.length ~/ 25 < 1 ? 1 : texts.length ~/ 25;
    final List<String> picked = <String>[
      for (int i = 0; i < texts.length; i += step) texts[i],
    ];
    out.addAll(picked.take(25));
  }
  return out;
}

/// 资料指纹：刮削身份 + 角色表 + 启用的百科站点 + 提示词版本。资料没变就不重新
/// 生成。百科页正文不进指纹（条目改一个字就让整表重生成、白花钱），站点集合进。
String subtitleGlossaryFingerprint(
  SubtitleWorkContext context, {
  List<String> webSiteIds = const <String>[],
}) {
  final String canonical = jsonEncode(<String, Object?>{
    'v': kSubtitleGlossaryPromptVersion,
    'title': context.title,
    'originalTitle': context.originalTitle,
    'kanjiTitle': context.kanjiTitle,
    'characters': <Map<String, Object?>>[
      for (final SubtitleWorkCharacter c in context.characters) c.toJson(),
    ],
    'web': webSiteIds,
  });
  return sha1.convert(utf8.encode(canonical)).toString();
}

/// 资料段（刮削数据 + 百科页），S0 生成与重做共用。
String buildSubtitleGlossarySources(
  SubtitleWorkContext context,
  List<WebKnowledgePage> pages, {
  VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
}) {
  final bool zh = language == VideoSubtitleLanguage.mandarin;
  final List<String> lines = <String>[];
  if (context.hasScrapedData) {
    lines.add(
      zh
          ? SubtitleGlossarySourceLabelsZh.official
          : '作品の公式データ(確定情報。作品の特定と表記の根拠にしてよい):',
    );
    if (context.originalTitle?.isNotEmpty ?? false) {
      lines.add(
        '${zh ? SubtitleGlossarySourceLabelsZh.originalTitle : '- 日本語タイトル'}: '
        '${context.originalTitle}',
      );
    }
    if (context.kanjiTitle?.isNotEmpty ?? false) {
      lines.add(
        '${zh ? SubtitleGlossarySourceLabelsZh.kanjiTitle : '- 漢字タイトル'}: '
        '${context.kanjiTitle}',
      );
    }
    final List<SubtitleWorkCharacter> named = <SubtitleWorkCharacter>[
      for (final SubtitleWorkCharacter c in context.characters)
        if (c.originalName?.trim().isNotEmpty ?? false) c,
    ];
    final List<SubtitleWorkCharacter> romaji = <SubtitleWorkCharacter>[
      for (final SubtitleWorkCharacter c in context.characters)
        if (!(c.originalName?.trim().isNotEmpty ?? false)) c,
    ];
    String cv(SubtitleWorkCharacter c) =>
        c.voiceActor == null ? '' : ' / CV: ${c.voiceActor}';
    if (named.isNotEmpty) {
      lines.add(
        zh
            ? SubtitleGlossarySourceLabelsZh.namedCharacters
            : '- 登場人物(公式の日本語表記。表の人名はこの表記に合わせること):',
      );
      for (final SubtitleWorkCharacter c in named) {
        lines.add('  ${c.originalName!.trim()} (${c.name}${cv(c)})');
      }
    }
    if (romaji.isNotEmpty) {
      lines.add(
        zh
            ? SubtitleGlossarySourceLabelsZh.romajiCharacters
            : '- 登場人物(ローマ字表記のみ。日本語表記は資料で確認すること):',
      );
      for (final SubtitleWorkCharacter c in romaji) {
        lines.add('  ${c.name}${cv(c)}');
      }
    }
  }
  if (pages.isNotEmpty) {
    lines.add(
      zh ? SubtitleGlossarySourceLabelsZh.references : '参考資料(百科事典等の抜粋):',
    );
    for (final WebKnowledgePage page in pages) {
      lines
        ..add('【${page.site.label}: ${page.title}】')
        ..add(page.text);
    }
  }
  if (lines.isEmpty) {
    lines.add(
      zh
          ? SubtitleGlossarySourceLabelsZh.none
          : '(公式データ・参考資料なし。作品の公式表記を確かに知っている項目だけ含めること)',
    );
  }
  return lines.join('\n');
}

/// 外部 AI 自己做 S0 时要的资料与本机校验结论（[reviewSubtitleGlossary]）。
class SubtitleGlossaryReview {
  const SubtitleGlossaryReview({
    required this.sources,
    required this.identitySample,
    required this.frequentKatakana,
    required this.conflicts,
    required this.heardNames,
    required this.missingNames,
    required this.identityPassed,
  });

  /// 资料段（[buildSubtitleGlossarySources]；不含联网查的百科页，外部 AI 自己查）。
  final String sources;

  /// 识别稿抽样（[subtitleGlossaryIdentitySample]），认作品用、不当写法依据。
  final List<String> identitySample;

  /// 识别稿里最常听到的片假名词（[mostCommonKatakana]）。
  final List<String> frequentKatakana;

  /// 矛盾清单（[subtitleGlossaryConflicts]），非空 = 内置 S0 会带着它重做。
  final List<String> conflicts;
  final List<String> heardNames;
  final List<String> missingNames;

  /// 身份校验（[subtitleGlossaryIdentityPasses]）；没有识别稿可比、表是空的时为 null。
  final bool? identityPassed;
}

/// 对 [entries] 跑内置 S0 的本机部分，不发任何请求。
SubtitleGlossaryReview reviewSubtitleGlossary({
  required SubtitleWorkContext context,
  required List<SubtitleGlossaryEntry> entries,
  required List<List<String>> episodeTexts,
  VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
}) {
  final String spoken = <String>[
    for (final List<String> ep in episodeTexts) ...ep,
  ].join('\n');
  final ({List<String> hit, List<String> miss}) coverage = spoken.isEmpty
      ? (hit: const <String>[], miss: const <String>[])
      : subtitleGlossaryCoverage(entries, spoken, language: language);
  return SubtitleGlossaryReview(
    sources: buildSubtitleGlossarySources(
      context,
      const <WebKnowledgePage>[],
      language: language,
    ),
    identitySample: subtitleGlossaryIdentitySample(episodeTexts),
    frequentKatakana: mostCommonKatakana(spoken, 40),
    conflicts: subtitleGlossaryConflicts(entries, language: language),
    heardNames: coverage.hit,
    missingNames: coverage.miss,
    identityPassed: spoken.isEmpty || entries.isEmpty
        ? null
        : subtitleGlossaryIdentityPasses(entries, spoken, language: language),
  );
}

/// 校验没过、带反馈重做后仍没过。
enum SubtitleGlossaryProblem {
  /// 身份校验：表里的人名几乎都没出现在音频里（多半查成了同名的别的作品）。
  wrongWork,

  /// 矛盾校验：正式写法与误写互相打架 / 带「要確認」注记。
  conflicts,
}

/// 专名表校验失败：UI 要让用户处理（改作品身份 / 先刮削 / 手动编辑后重跑）。
class SubtitleGlossaryValidationFailure implements Exception {
  const SubtitleGlossaryValidationFailure({
    required this.problem,
    required this.candidate,
    this.heardNames = const <String>[],
    this.missingNames = const <String>[],
    this.conflicts = const <String>[],
    this.usage,
    this.glossaryKey,
  });

  final SubtitleGlossaryProblem problem;

  /// 判失败之前这次运行已花掉的 AI 用量（生成 + 重做的每一次都计费）；管线抛出前
  /// 补上，null = 抛出点不知道。
  final SubtitleAiUsageTally? usage;

  /// 没通过的是哪张表（不含语言后缀）；管线抛出前补上。整季里各集可以用不同的表，
  /// 候选表要存回它自己那张。
  final String? glossaryKey;

  /// 带上 [glossaryKey] 的副本。
  SubtitleGlossaryValidationFailure withGlossaryKey(String glossaryKey) =>
      SubtitleGlossaryValidationFailure(
        problem: problem,
        candidate: candidate,
        heardNames: heardNames,
        missingNames: missingNames,
        conflicts: conflicts,
        usage: usage,
        glossaryKey: glossaryKey,
      );

  /// 带上 [usage] 的副本。
  SubtitleGlossaryValidationFailure withUsage(SubtitleAiUsageTally usage) =>
      SubtitleGlossaryValidationFailure(
        problem: problem,
        candidate: candidate,
        heardNames: heardNames,
        missingNames: missingNames,
        conflicts: conflicts,
        usage: usage,
        glossaryKey: glossaryKey,
      );

  /// 最后一次生成的表（未保存）：UI 可以拿它给用户改。
  final List<SubtitleGlossaryEntry> candidate;

  /// 身份校验：在 ASR 里出现 / 没出现的人名。
  final List<String> heardNames;
  final List<String> missingNames;

  /// 矛盾校验的问题描述（日文，给模型看的原文）。
  final List<String> conflicts;

  @override
  String toString() => switch (problem) {
    SubtitleGlossaryProblem.wrongWork =>
      'SubtitleGlossaryValidationFailure(wrongWork: '
          '${heardNames.length}/${heardNames.length + missingNames.length} '
          'names heard)',
    SubtitleGlossaryProblem.conflicts =>
      'SubtitleGlossaryValidationFailure(conflicts: ${conflicts.length})',
  };
}

/// 一次 S0 的结果。
class SubtitleGlossaryBuildResult {
  const SubtitleGlossaryBuildResult({
    required this.glossary,
    required this.regenerated,
    required this.usage,
    this.heardNames = const <String>[],
    this.missingNames = const <String>[],
    this.identityUnverified = false,
  });

  /// 合并后的表（已含保留的 userEdited 条目）。[regenerated] 为 false 时就是已有表。
  final SubtitleGlossary glossary;

  /// 这次是否真的调了 AI 重新生成（调用方据此决定要不要存回）。
  final bool regenerated;
  final SubtitleAiUsageTally usage;

  /// 最终那张生成表的身份校验明细（没生成 / 没 ASR 文本时为空）。
  final List<String> heardNames;
  final List<String> missingNames;

  /// 身份校验没过、但作品身份来自刮削（[SubtitleWorkContext.hasScrapedData]）：表照常
  /// 用，只是这几集里表上的人大多没被叫到——UI / CLI 拿 [heardNames] /
  /// [missingNames] 给用户看，不拦。无刮削路径校验不过直接抛错，不会走到这里。
  final bool identityUnverified;
}

/// S0 专名表生成器。
class SubtitleGlossaryBuilder {
  SubtitleGlossaryBuilder({
    required this.completer,
    this.settings = SettingMap.empty,
    this.webKnowledge,
    this.maxParseAttempts = 3,
    this.language = VideoSubtitleLanguage.japanese,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final AiTextCompleter completer;
  final SettingMap settings;

  /// 选提示词、作品名（[VideoSubtitleLanguage.workTitle]）与校验规则。
  final VideoSubtitleLanguage language;

  bool get _zh => language == VideoSubtitleLanguage.mandarin;

  /// 百科页来源；null / 没启用站点 = 只用刮削数据。
  final WebKnowledgeClient? webKnowledge;
  final int maxParseAttempts;
  final DateTime Function() _clock;

  /// 生成（或复用）[context] 的专名表。
  ///
  /// [episodeTexts]：全部集的 ASR 文本（按集、按行），只用于身份确认与校验，不当
  /// 写法依据。[existing]：存储里已有的表（null = 没有）。[force]：资料没变也重新
  /// 生成（用户点「重新生成」）。[reuseExisting]：已有的非空表不看资料指纹直接用
  /// （用户选来共用的、别的作品的表，见 [SubtitleWorkContext.ownsGlossary]）。
  Future<SubtitleGlossaryBuildResult> build({
    required SubtitleWorkContext context,
    required List<List<String>> episodeTexts,
    SubtitleGlossary? existing,
    bool force = false,
    bool reuseExisting = false,
    SubtitleCancelToken cancel = const SubtitleNeverCancel(),
  }) async {
    final SubtitleAiUsageTally usage = SubtitleAiUsageTally();
    final WebKnowledgeClient? web = webKnowledge;
    final List<String> siteIds = web == null || !web.isEnabled
        ? const <String>[]
        : <String>[for (final WebKnowledgeSite s in web.sites) s.id];
    final String fingerprint = subtitleGlossaryFingerprint(
      context,
      webSiteIds: siteIds,
    );
    if (!force &&
        existing != null &&
        !existing.isEmpty &&
        (reuseExisting || existing.sourceFingerprint == fingerprint)) {
      return SubtitleGlossaryBuildResult(
        glossary: existing,
        regenerated: false,
        usage: usage,
      );
    }

    throwIfSubtitleCancelled(cancel);
    final String title = language.workTitle(context);
    final List<WebKnowledgePage> pages = web == null || !web.isEnabled
        ? const <WebKnowledgePage>[]
        : await web.search(settings.mask(title));
    final String sources = buildSubtitleGlossarySources(
      context,
      pages,
      language: language,
    );
    final String promptTemplate = _zh
        ? kSubtitleGlossaryPromptZh
        : kSubtitleGlossaryPrompt;
    final String recheckTemplate = _zh
        ? kSubtitleGlossaryRecheckZh
        : kSubtitleGlossaryRecheck;
    final String spoken = <String>[
      for (final List<String> ep in episodeTexts) ...ep,
    ].join('\n');
    final String identity = spoken.isEmpty
        ? ''
        : (_zh ? kSubtitleGlossaryIdentityZh : kSubtitleGlossaryIdentity)
              .replaceAll(
                '{lines}',
                subtitleGlossaryIdentitySample(
                  episodeTexts,
                ).map(settings.mask).join('\n'),
              );
    // 生成 / 身份重做共用同一个前缀（规则 + 资料），只换本批的身份段。
    final String generatePrefix = _templateHead(promptTemplate, '\n{identity}')
        .replaceAll('{title}', settings.mask(title))
        .replaceAll('{sources}', settings.mask(sources));
    final String generateTail = _templateTail(promptTemplate, '\n{identity}');
    _Prompt prompt(String extraIdentity) => (
      prefix: generatePrefix,
      body: generateTail.replaceAll('{identity}', identity + extraIdentity),
    );

    List<SubtitleGlossaryEntry> items = await _ask(prompt(''), usage, cancel);

    // 身份校验：不过就带「哪些名字没听到 + 实际听到的片假名词」重做，最多两次；
    // 两次重做后仍不过即失败（同基准的 for…else）。
    ({List<String> hit, List<String> miss}) coverage = (
      hit: const <String>[],
      miss: const <String>[],
    );
    // 身份校验存在的理由是「只给标题时 AI 可能查成同名的别的作品」。作品身份来自
    // 刮削（日文原名 / AniDB 汉字标题 / 刮削角色）时那件事已经排除了：覆盖率低只说明
    // 这几集里这些人没被叫到，降为警告（[SubtitleGlossaryBuildResult.identityUnverified]），
    // 不重做、不抛错——拿「是别的作品」的反馈去重做，只会把对的表改坏。
    bool identityUnverified = false;
    ({List<String> hit, List<String> miss}) cover() =>
        subtitleGlossaryCoverage(items, spoken, language: language);
    bool identityPasses() =>
        subtitleGlossaryIdentityPasses(items, spoken, language: language);
    if (spoken.isNotEmpty && context.hasScrapedData) {
      coverage = cover();
      identityUnverified = !identityPasses();
    } else if (spoken.isNotEmpty) {
      bool passed = false;
      for (int round = 0; round < 2; round++) {
        coverage = cover();
        if (identityPasses()) {
          passed = true;
          break;
        }
        final String feedback = _zh
            ? kSubtitleGlossaryWrongWorkZh.replaceAll(
                '{miss}',
                coverage.miss.take(20).map(settings.mask).join('、'),
              )
            : kSubtitleGlossaryWrongWork
                  .replaceAll(
                    '{miss}',
                    coverage.miss.take(20).map(settings.mask).join('、'),
                  )
                  .replaceAll(
                    '{heard}',
                    mostCommonKatakana(spoken, 40).map(settings.mask).join('、'),
                  );
        items = await _ask(prompt(feedback), usage, cancel);
      }
      if (!passed) {
        coverage = cover();
        if (!identityPasses()) {
          throw SubtitleGlossaryValidationFailure(
            problem: SubtitleGlossaryProblem.wrongWork,
            candidate: items,
            heardNames: coverage.hit,
            missingNames: coverage.miss,
            usage: usage,
          );
        }
      }
    }

    // 矛盾校验：不过就带问题清单重做，最多两次；仍有矛盾即失败。
    for (int round = 0; round < 2; round++) {
      final List<String> bad = subtitleGlossaryConflicts(
        items,
        language: language,
      );
      if (bad.isEmpty) break;
      items = await _ask(
        (
          prefix: _templateHead(recheckTemplate, '\n矛盾:')
              .replaceAll('{title}', settings.mask(title))
              .replaceAll('{sources}', settings.mask(sources)),
          body: _templateTail(recheckTemplate, '\n矛盾:')
              .replaceAll('{issues}', bad.map(settings.mask).join('\n'))
              .replaceAll(
                '{table}',
                settings.mask(formatSubtitleGlossaryLines(items)),
              ),
        ),
        usage,
        cancel,
      );
    }
    final List<String> left = subtitleGlossaryConflicts(
      items,
      language: language,
    );
    if (left.isNotEmpty) {
      throw SubtitleGlossaryValidationFailure(
        problem: SubtitleGlossaryProblem.conflicts,
        candidate: items,
        conflicts: left,
        usage: usage,
      );
    }
    if (spoken.isNotEmpty) coverage = cover();

    return SubtitleGlossaryBuildResult(
      glossary: mergeSubtitleGlossary(
        existing: existing,
        generated: items,
        sourceFingerprint: fingerprint,
        generatedAt: _clock().millisecondsSinceEpoch,
      ),
      regenerated: true,
      usage: usage,
      heardNames: coverage.hit,
      missingNames: coverage.miss,
      identityUnverified: identityUnverified,
    );
  }

  /// 问一张表、解析成条目。
  ///
  /// 表长（整季、多季的作品动辄上百条）会让输出撞上 `max_tokens` 被截断：行协议下
  /// 写完的行照收，接着发「续写」请求只要剩下的（[kSubtitleGlossaryContinue]），直到
  /// 某次回复写完（首轮要有条目；续写轮只回结束标记 = 没有剩下的了）。连续
  /// [maxParseAttempts] 轮一条新条目都没拿到、或问满 [kSubtitleGlossaryMaxRounds] 轮
  /// 仍没写完，抛 [kSubtitleAiReplyIncomplete]。
  Future<List<SubtitleGlossaryEntry>> _ask(
    _Prompt prompt,
    SubtitleAiUsageTally usage,
    SubtitleCancelToken cancel,
  ) async {
    final List<SubtitleGlossaryEntry> all = <SubtitleGlossaryEntry>[];
    final Set<String> seen = <String>{};
    await runAiLineExchange(
      completer: completer,
      stablePrefix: settings.isEmpty
          ? prompt.prefix
          : '${prompt.prefix}\n${settings.instruction}',
      body: () => all.isEmpty
          ? prompt.body
          : '${prompt.body}\n\n'
                '${(_zh ? kSubtitleGlossaryContinueZh : kSubtitleGlossaryContinue).replaceAll('{done}', all.map((SubtitleGlossaryEntry e) => settings.mask(e.ja)).join('、'))}',
      absorb: (List<String> lines) {
        int added = 0;
        for (final String line in lines) {
          final SubtitleGlossaryEntry? e = parseSubtitleGlossaryLine(
            settings.restore(line, original: true),
          );
          if (e != null && seen.add(e.ja)) {
            all.add(e);
            added++;
          }
        }
        return added;
      },
      done: (AiLineReply reply) => reply.complete && all.isNotEmpty,
      failureDetail: () =>
          'glossary: no complete reply (${all.length} entries so far)',
      usage: usage,
      cancel: cancel,
      maxAttempts: maxParseAttempts,
      maxRounds: kSubtitleGlossaryMaxRounds,
    );
    return all;
  }
}

/// 一次 S0 请求：稳定前缀（规则 + 资料，同一作品的各次重做逐字相同）+ 本次内容。
typedef _Prompt = ({String prefix, String body});

/// 模板在 [marker] 之前的部分（[marker] 以换行开头：拆在那个换行上，
/// `joinAiTextPrompt(head, tail)` 与原模板逐字相同）。
String _templateHead(String template, String marker) =>
    template.substring(0, template.indexOf(marker));

/// 模板在 [marker] 开头那个换行之后的部分。
String _templateTail(String template, String marker) =>
    template.substring(template.indexOf(marker) + 1);

final RegExp _kGlossaryAltSplit = RegExp('[、,，]');

/// [kSubtitleGlossaryLineFormat] 的一行 → 条目。至少要有「表記 + 一个分隔」（模型把
/// TAB 写成 `|` 也接受）——没有分隔的行是说明文，返回 null；`ja` 为空也返回 null。
SubtitleGlossaryEntry? parseSubtitleGlossaryLine(String line) {
  List<String> f = line.split('\t');
  if (f.length < 2) f = line.split('|');
  if (f.length < 2) return null;
  String at(int i) => i < f.length ? f[i].trim() : '';
  final String ja = at(0);
  if (ja.isEmpty) return null;
  return SubtitleGlossaryEntry(
    ja: ja,
    reading: at(1),
    kind: at(2),
    misrecognitions: <String>[
      for (final String m in at(3).split(_kGlossaryAltSplit))
        if (m.trim().isNotEmpty && m.trim() != ja) m.trim(),
    ],
  );
}

/// 条目 → [kSubtitleGlossaryLineFormat] 的行（重做时把现有表交回模型）。
String formatSubtitleGlossaryLines(List<SubtitleGlossaryEntry> entries) {
  String clean(String s) => s.replaceAll(RegExp(r'[\t\r\n]+'), ' ').trim();
  return <String>[
    for (final SubtitleGlossaryEntry e in entries)
      <String>[
        clean(e.ja),
        clean(e.reading),
        clean(e.kind),
        e.misrecognitions.map(clean).join('、'),
      ].join('\t'),
  ].join('\n');
}

/// 新生成的表与已有表合并：已有表里 `userEdited` 的条目原样保留（排在前面），生成
/// 的条目中与它们同 `ja` 的丢弃；已有表里没被用户动过的条目整体被新表替换。
SubtitleGlossary mergeSubtitleGlossary({
  required SubtitleGlossary? existing,
  required List<SubtitleGlossaryEntry> generated,
  required String sourceFingerprint,
  required int generatedAt,
}) {
  final List<SubtitleGlossaryEntry> kept = <SubtitleGlossaryEntry>[
    for (final SubtitleGlossaryEntry e
        in existing?.entries ?? const <SubtitleGlossaryEntry>[])
      if (e.userEdited) e,
  ];
  final Set<String> keptJa = <String>{
    for (final SubtitleGlossaryEntry e in kept) e.ja,
  };
  return SubtitleGlossary(
    entries: <SubtitleGlossaryEntry>[
      ...kept,
      for (final SubtitleGlossaryEntry e in generated)
        if (!keptJa.contains(e.ja)) e,
    ],
    sourceFingerprint: sourceFingerprint,
    generatedAt: generatedAt,
    userEditedAt: existing?.userEditedAt,
  );
}

/// 不入库的实现：每个作品一个 JSON 文件（`<dir>/<sha1(workKey)>.json`），给独立
/// CLI 与测试用。app / 服务端走 Drift 表实现。
class SubtitleGlossaryFileStore implements SubtitleGlossaryStore {
  SubtitleGlossaryFileStore(this.directory);

  final Directory directory;

  File _fileFor(String workKey) => File(
    p.join(
      directory.path,
      '${sha1.convert(utf8.encode(workKey)).toString()}.json',
    ),
  );

  @override
  Future<SubtitleGlossary?> load(String workKey) async {
    final File f = _fileFor(workKey);
    if (!f.existsSync()) return null;
    try {
      return SubtitleGlossary.decode(await f.readAsString());
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> save(String workKey, SubtitleGlossary glossary) =>
      writeSubtitleJobFileAtomic(_fileFor(workKey), glossary.encode());
}
