/// 多声优配音的「选角表」：每句台词归哪个角色、每个角色用哪份声音预设。
///
/// - 句子按 `(章, 句首匹配偏移)` 指认（[ttsLineKey]），不按计划下标：计划随发音词典 /
///   分句规则变化会整体平移，坐标锚在正文上才稳定。
/// - 角色标注可以来自 LLM（[TtsCastSource.llm]）或用户手改（[TtsCastSource.user]，
///   重新标注时保留，不被 LLM 覆盖）。
/// - 没有归属的句子、归给「旁白」的句子、角色没配声音的句子，一律用任务的默认声音
///   （旁白声音）。
/// - 每句的演出字段（类型 / 一拍 / 情绪 + 强度 / 种子，见 `cast_line_direction.dart`）
///   与漫画演出稿同名同口径；句间停顿见 `tts_cast_timing.dart`。
/// - 有声书里没对上正文的字幕（报幕、加词、漏配的对白）没有正文坐标，按字幕自己认
///   （[TtsCast.cueLines]），只管播放时显示谁在说，不参与合成。
/// - 第一人称的书：每章由谁叙述记在 [TtsCast.pov]（章 → 叙述者），自称「我 / 僕 / I」
///   跟着这个指针按章解析，不进角色的别名（见 `cast_first_person.dart`）。
/// - 每本书一个 JSON 文件，原子写。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fushi_core/entity_write_gate.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/tts/cast/cast_first_person.dart';
import 'package:fushi_engine/tts/cast/cast_line_direction.dart';
import 'package:fushi_engine/tts/cast/cast_line_kind.dart';
import 'package:fushi_engine/tts/cast/cast_name_referents.dart';
import 'package:fushi_engine/tts/cast/cast_voice_assignment.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';

/// 旁白（叙述）的固定角色名。
const String kTtsNarrator = '__narrator__';

/// 是台词、但判断不出是谁说的（与旁白分开：用户可以一次性把它们指给某个角色，
/// 或给「不明」单独配一个声音）。
const String kTtsUnknown = '__unknown__';

String ttsLineKey(int section, int matchStart) => '$section:$matchStart';

/// [ttsLineKey] 的逆；不是这个形状的返回 null。
({int section, int matchStart})? ttsLinePosition(String key) {
  final List<String> parts = key.split(':');
  if (parts.length != 2) return null;
  final int? section = int.tryParse(parts[0]);
  final int? matchStart = int.tryParse(parts[1]);
  return section == null || matchStart == null
      ? null
      : (section: section, matchStart: matchStart);
}

/// 没对上正文的一条字幕（[TtsCast.cueLines]）：第几个音频文件、从哪里开始、什么文字。不用字幕的行号：重新匹配会重排
/// 行号，这三样不变；换了一份字幕、文字或时间对不上时就认不出，不会把旧的说话人安到别的字幕上。
String ttsCueKey(int audioFileIndex, int startMs, String text) =>
    '$audioFileIndex:$startMs:${text.replaceAll(_blanks, ' ').trim()}';

final RegExp _blanks = RegExp(r'\s+');

enum TtsCastSource { llm, user }

/// 归属依据（小说说话人识别的三类：有「X 说」明确提示 / 靠代词或称谓回指 / 无任何
/// 提示、靠对话轮次推断）。复核界面优先列后两类。
enum TtsCastEvidence { explicit, anaphoric, implicit }

class TtsCastLine {
  const TtsCastLine({
    required this.speaker,
    required this.source,
    this.kind,
    this.beatMs = 0,
    this.emotion,
    this.intensity,
    this.rateOffset,
    this.pitchOffset,
    this.volumeOffset,
    this.seed,
    this.tone,
    this.confidence,
    this.evidence,
    this.voice,
    this.say,
    this.nameRefs = const <String, String>{},
  });

  /// 角色名；[kTtsNarrator] = 旁白，[kTtsUnknown] = 说话人不明。
  final String speaker;
  final TtsCastSource source;

  /// 类型（与漫画演出稿同一词表）；null = 没标，按说话人推断（见 [effectiveKind]）。
  final CastLineKind? kind;

  /// 句后额外停顿（毫秒），叠加在转场基础值之上（[CastLineLimits.maxBeatMs] 封顶）。
  final int beatMs;

  /// 情绪（封闭词表）+ 强度 0..100：合成时经 `TtsDirection` 交给引擎（原生表达或折成
  /// 语速 / 音高 / 音量）。
  final CastEmotion? emotion;
  final int? intensity;

  /// 语速 / 音高 / 音量偏移（可选；引擎不支持的字段忽略）。
  final double? rateOffset;
  final double? pitchOffset;
  final double? volumeOffset;

  /// 种子；null = 用作品默认种子（[TtsCast.defaultSeed]）。单句重生成时写入。
  final int? seed;

  /// 自由文本语气说明（如「おずおずと、申し訳なさそうに」）；能收自然语言的引擎拿它
  /// 当演技指令。旧版选角表的 `e` 自由文本也落在这里。
  final String? tone;

  /// LLM 自报的把握（0..1）；用户手改的行为 null（视为确定）。
  final double? confidence;
  final TtsCastEvidence? evidence;

  /// 这一句单独指定的声音（「切配置重试」成功后写入，或用户手动指定）；null = 按角色。
  final String? voice;

  /// 手动填写的要念的文字（替换计划里的念法；小说的「文本修正」就是它）；null = 照
  /// 原文。与漫画演出稿同名字段。
  final String? say;

  /// 这一句里各人名写法指的是谁（见 `cast_name_referents.dart`；与漫画演出稿同名字段）。
  final CastNameReferents nameRefs;

  /// 实际类型：标了用标的；没标时旁白 = 叙述、其余 = 说出口。
  CastLineKind get effectiveKind =>
      kind ??
      (speaker == kTtsNarrator ? CastLineKind.narration : CastLineKind.spoken);

  /// 这句的演出字段（与漫画 `MangaScriptLine.direction` 同一个类型）。
  CastLineDirection get direction => CastLineDirection(
    beatMs: beatMs,
    emotion: emotion,
    intensity: intensity,
    rateOffset: rateOffset,
    pitchOffset: pitchOffset,
    volumeOffset: volumeOffset,
    seed: seed,
    tone: tone,
  );

  /// 这行上有重新标注也要留下来的事实：用户的补回设置（单句声音 / 念法 / 重生成写下
  /// 的种子）与判定出的人名指代（这句文字的事实，与说话人怎么标无关；丢了念的文字
  /// 会退回去，还要再花一次 AI 请求重判）。行上再加这类字段时只改这里与
  /// [withKeptFactsFrom]——[TtsCast.mergeLlm] 的保留与搬运都只认这一对。
  bool get hasKeptFacts =>
      voice != null || say != null || seed != null || nameRefs.isNotEmpty;

  TtsCastLine copyWith({
    String? speaker,
    TtsCastSource? source,
    CastLineKind? kind,
    int? beatMs,
    int? seed,
    String? voice,
    String? say,
    CastNameReferents? nameRefs,
    bool clearKind = false,
    bool clearSeed = false,
    bool clearVoice = false,
    bool clearSay = false,
    bool clearAiFields = false,
  }) => TtsCastLine(
    speaker: speaker ?? this.speaker,
    source: source ?? this.source,
    kind: clearKind ? null : kind ?? this.kind,
    beatMs: beatMs ?? this.beatMs,
    emotion: emotion,
    intensity: intensity,
    rateOffset: rateOffset,
    pitchOffset: pitchOffset,
    volumeOffset: volumeOffset,
    seed: clearSeed ? null : seed ?? this.seed,
    tone: tone,
    confidence: clearAiFields ? null : confidence,
    evidence: clearAiFields ? null : evidence,
    voice: clearVoice ? null : voice ?? this.voice,
    say: clearSay ? null : say ?? this.say,
    nameRefs: nameRefs ?? this.nameRefs,
  );

  /// 换上 [emotion]（null = 不标情绪），其余照旧。强度说的是原来那个情绪，换了情绪就不留。
  TtsCastLine withEmotion(CastEmotion? emotion) => emotion == this.emotion
      ? this
      : TtsCastLine(
          speaker: speaker,
          source: source,
          kind: kind,
          beatMs: beatMs,
          emotion: emotion,
          rateOffset: rateOffset,
          pitchOffset: pitchOffset,
          volumeOffset: volumeOffset,
          seed: seed,
          tone: tone,
          confidence: confidence,
          evidence: evidence,
          voice: voice,
          say: say,
          nameRefs: nameRefs,
        );

  /// 换上 [voice] / [say]（null 清掉），其余照旧。
  TtsCastLine withOverrides({String? voice, String? say}) => copyWith(
    voice: voice,
    say: say,
    clearVoice: voice == null,
    clearSay: say == null,
  );

  /// 把 [kept] 上重新标注也要留下来的事实（[hasKeptFacts]：声音 / 念法 / 种子 /
  /// 人名指代）挂到这行（新的 AI 标注）上。
  TtsCastLine withKeptFactsFrom(TtsCastLine kept) => copyWith(
    voice: kept.voice,
    say: kept.say,
    seed: kept.seed,
    nameRefs: kept.nameRefs,
    clearVoice: kept.voice == null,
    clearSay: kept.say == null,
    clearSeed: kept.seed == null,
  );

  /// 需要人看一眼：不明、把握低于 0.7、或无提示推断的台词。
  bool get needsReview =>
      source == TtsCastSource.llm &&
      speaker != kTtsNarrator &&
      (speaker == kTtsUnknown ||
          (confidence ?? 1) < 0.7 ||
          evidence == TtsCastEvidence.implicit);

  Map<String, Object?> toJson() => <String, Object?>{
    's': speaker,
    'src': source.name,
    if (kind != null) 'k': kind!.wire,
    ...direction.toJson(),
    if (confidence != null) 'c': confidence,
    if (evidence != null) 'ev': evidence!.name,
    if (voice != null) 'voice': voice,
    if (say != null) 'say': say,
    if (nameRefs.isNotEmpty) 'refs': nameRefs,
  };

  /// 宽松解析（旧文件照读）：演出字段按 [CastLineDirection.fromJson] 夹到范围；
  /// 不认识的类型当作没标。旧版 `e` 存的是自由文本语气提示——不在情绪词表里的
  /// 原样转进 [tone]，不丢。
  static TtsCastLine? fromJson(Object? raw) {
    if (raw is! Map || raw['s'] is! String) return null;
    TtsCastEvidence? evidence;
    for (final TtsCastEvidence e in TtsCastEvidence.values) {
      if (e.name == raw['ev']) evidence = e;
    }
    final CastLineDirection d = CastLineDirection.fromJson(raw);
    final Object? legacyTone = raw['e'];
    final Object? tone = raw['tone'] ?? (d.emotion == null ? legacyTone : null);
    return TtsCastLine(
      speaker: raw['s'] as String,
      source: raw['src'] == TtsCastSource.user.name
          ? TtsCastSource.user
          : TtsCastSource.llm,
      kind: CastLineKind.parse(raw['k']),
      beatMs: d.beatMs,
      emotion: d.emotion,
      intensity: d.intensity,
      rateOffset: d.rateOffset,
      pitchOffset: d.pitchOffset,
      volumeOffset: d.volumeOffset,
      seed: d.seed,
      tone: castToneOf(tone),
      confidence: castDoubleIn(raw['c'], 0, 1),
      evidence: evidence,
      voice: raw['voice'] is String ? raw['voice'] as String : null,
      say: raw['say'] is String && (raw['say'] as String).trim().isNotEmpty
          ? raw['say'] as String
          : null,
      nameRefs: castNameReferentsFromJson(raw['refs']),
    );
  }
}

/// 角色表里的一个人：规范名 + 别名 + 选角用的特征（LLM 第一遍抽取，用户可改）。
class TtsCastCharacter {
  const TtsCastCharacter({
    required this.name,
    this.aliases = const <String>[],
    this.gender,
    this.age,
    this.description,
  });

  final String name;
  final List<String> aliases;

  /// `female` / `male` / null（不明）。
  final String? gender;

  /// `child` / `teen` / `adult` / `elderly` / null。
  final String? age;

  /// 一句人设（口吻、身份），选声音时参考。
  final String? description;

  Map<String, Object?> toJson() => <String, Object?>{
    'n': name,
    if (aliases.isNotEmpty) 'a': aliases,
    if (gender != null) 'g': gender,
    if (age != null) 'age': age,
    if (description != null) 'd': description,
  };

  static TtsCastCharacter? fromJson(Object? raw) {
    if (raw is! Map || raw['n'] is! String) return null;
    final Object? a = raw['a'];
    return TtsCastCharacter(
      name: raw['n'] as String,
      aliases: <String>[
        if (a is List)
          for (final Object? v in a)
            if (v is String && v.isNotEmpty) v,
      ],
      gender: raw['g'] is String ? raw['g'] as String : null,
      age: raw['age'] is String ? raw['age'] as String : null,
      description: raw['d'] is String ? raw['d'] as String : null,
    );
  }
}

class TtsCast {
  TtsCast({
    Map<String, TtsCastLine>? lines,
    Map<String, TtsCastLine>? cueLines,
    Map<String, String>? voices,
    Map<String, TtsCastCharacter>? roster,
    List<String>? retryVoices,
    Map<int, List<TtsCastPov>>? pov,
    Map<int, List<String>>? leads,
    CastAvatars? avatars,
    this.annotatedSections = const <int>{},
    this.defaultSeed = 0,
  }) : lines = lines ?? <String, TtsCastLine>{},
       cueLines = cueLines ?? <String, TtsCastLine>{},
       voices = voices ?? <String, String>{},
       roster = roster ?? <String, TtsCastCharacter>{},
       pov = pov ?? <int, List<TtsCastPov>>{},
       leads = leads ?? <int, List<String>>{},
       avatars = avatars ?? <String, List<CastAvatar>>{},
       retryVoices = retryVoices ?? <String>[];

  /// 行键（[ttsLineKey]）→ 角色。
  final Map<String, TtsCastLine> lines;

  /// [ttsCueKey] → 没对上正文的字幕是谁说的（只用说话人与情绪）。重新标注一章不动它；改名 / 合并时跟着改。台词数
  /// （[speakers]）与待复核（[reviewCount]）只数正文，不含它。
  final Map<String, TtsCastLine> cueLines;

  /// 角色 → 声音预设 id。旁白也可以单独配（否则用任务默认声音）。
  final Map<String, String> voices;

  /// 角色表：规范名 → 角色（别名 / 性别 / 年龄 / 人设）。LLM 第一遍按章增量抽取，
  /// 第二遍逐句归属只能从这里选（或 [kTtsUnknown]）。
  final Map<String, TtsCastCharacter> roster;

  /// 章 → 这一章的第一人称叙述者（按出现顺序；一般只有一位，章内换视角时多位）。
  /// LLM 第一遍按章登记，第二遍据此把叙述者的台词归到他名下。没有条目 = 这章不是
  /// 第一人称叙述，或叙述者还没认出来。只经 [addNarrator] / [clearNarrators] /
  /// [renameSpeaker] 改。
  final Map<int, List<TtsCastPov>> pov;

  /// 章 → 用户在制作页指定的主角（播放页聊天气泡里在右侧的人，可多位）。没有条目 = 自动，
  /// 见 [leadsOf]。重新标注不动它；改名 / 合并时跟着改。
  final Map<int, List<String>> leads;

  /// 角色（含旁白 / 不明说话人）→ 只在本书用的头像；读一律走 [avatarsOf] / [avatarAt]。
  final CastAvatars avatars;

  /// 本书自己的「切配置重试」候选声音（按顺序试，排在系列的候选前面）。书不属于
  /// 任何系列时只有这一份。
  final List<String> retryVoices;

  /// 已经跑过 LLM 标注的章（UI 显示进度、重新标注跳过已完成的章）。
  Set<int> annotatedSections;

  /// 整部作品一个默认种子（设计 §6）；单句重生成写进该行的 [TtsCastLine.seed]。
  int defaultSeed;

  /// 这本书所属系列的声音指派（[SeriesCastProfile.voices]，不随本文件落盘）：本书
  /// 没给角色配声音时回落到系列里记住的声音。
  CastVoiceAssignment? series;

  /// 本书自己的指派表视图（旁白一行 = 叙述类）。
  CastVoiceAssignment get ownAssignment => CastVoiceAssignment(
    narrationVoice: voices[kTtsNarrator],
    byCharacter: <String, String>{
      for (final MapEntry<String, String> e in voices.entries)
        if (e.key != kTtsNarrator) e.key: e.value,
    },
    retryVoices: retryVoices,
  );

  /// 某个角色用的声音：本书 → 系列；合声没单独配的用里面第一个配了声音的人；null = 任务默认声音。
  String? voiceOf(String speaker) => _locateVoice(speaker)?.voice;

  /// [voiceOf] 给出的这份声音是不是从系列继承来的。
  bool voiceInherited(String speaker) =>
      _locateVoice(speaker)?.fromBase ?? false;

  ({String voice, bool fromBase})? _locateVoice(String speaker) =>
      ownAssignment.locateOver(
        speaker,
        speaker == kTtsNarrator ? CastLineKind.narration : CastLineKind.spoken,
        series,
        members: castJointMembers(speaker, roster),
      );

  /// 某个角色的全部头像：系列的在前、只用于本书的在后。
  List<CastAvatar> avatarsOf(String speaker) => <CastAvatar>[
    ...?series?.avatars[speaker],
    ...?avatars[speaker],
  ];

  /// 播到 [book] 的 [section] 时这个角色用哪张头像（[castAvatarAt]；同一起点本书的优先）；
  /// null = 没设。
  CastAvatar? avatarAt(
    String speaker, {
    required String book,
    required int section,
    required List<String> volumes,
  }) => castAvatarAt(
    avatarsOf(speaker),
    book: book,
    section: section,
    volumes: volumes,
  );

  bool get isEmpty =>
      lines.isEmpty && cueLines.isEmpty && voices.isEmpty && avatars.isEmpty;

  String speakerOf(int section, int matchStart) =>
      lines[ttsLineKey(section, matchStart)]?.speaker ?? kTtsNarrator;

  /// 这一句用哪份声音预设：句子单独指定 → 角色（本书 → 系列）；null = 任务默认声音。
  String? presetFor(int section, int matchStart) {
    final TtsCastLine? line = lines[ttsLineKey(section, matchStart)];
    return line?.voice ?? voiceOf(line?.speaker ?? kTtsNarrator);
  }

  /// 这一句实际用的种子：单句写下的 → 作品默认。
  int seedFor(int section, int matchStart) =>
      lines[ttsLineKey(section, matchStart)]?.seed ?? defaultSeed;

  /// 这章的句间停顿按演出稿算（跑过选角标注；见 `tts_cast_timing.dart`）。没标过的章
  /// 照旧只看段落 / 场景边界。
  bool directsSection(int section) => annotatedSections.contains(section);

  /// 单句重生成：给这一句写下新种子（null 清掉、回到作品默认）。没有标注行的句子按
  /// 旁白建一行（来源仍是 AI，之后的标注照常给它定说话人，种子留着）。
  void setLineSeed(int section, int matchStart, int? seed) {
    final String key = ttsLineKey(section, matchStart);
    final TtsCastLine base =
        lines[key] ??
        const TtsCastLine(speaker: kTtsNarrator, source: TtsCastSource.llm);
    lines[key] = base.copyWith(
      seed: seed?.clamp(0, CastLineLimits.maxSeed),
      clearSeed: seed == null,
    );
  }

  /// 这一句手动填写的念法；null = 照原文。
  String? sayFor(int section, int matchStart) =>
      lines[ttsLineKey(section, matchStart)]?.say;

  /// 这一句里各人名写法指的是谁（没判定过为空）。
  CastNameReferents nameRefsFor(int section, int matchStart) =>
      lines[ttsLineKey(section, matchStart)]?.nameRefs ??
      const <String, String>{};

  /// 记下这一句里人名写法指的是谁（并进已有的）。没有标注行的句子按旁白建一行
  /// （来源仍是 AI，之后的标注照常给它定说话人）。
  void addLineNameRefs(int section, int matchStart, CastNameReferents refs) {
    if (refs.isEmpty) return;
    final String key = ttsLineKey(section, matchStart);
    final TtsCastLine base =
        lines[key] ??
        const TtsCastLine(speaker: kTtsNarrator, source: TtsCastSource.llm);
    lines[key] = base.copyWith(
      nameRefs: Map<String, String>.unmodifiable(<String, String>{
        ...base.nameRefs,
        ...refs,
      }),
    );
  }

  /// 给一句单独指定声音 / 念法（null 清掉）；没有标注行的句子按旁白建一行。
  void setLineOverrides(
    int section,
    int matchStart, {
    required String? voice,
    required String? say,
  }) {
    final String key = ttsLineKey(section, matchStart);
    final TtsCastLine base =
        lines[key] ??
        // 只为挂覆盖而建的行不算用户标注：之后的 AI 标注照常给它定说话人。
        const TtsCastLine(speaker: kTtsNarrator, source: TtsCastSource.llm);
    final String? cleanSay = say == null || say.trim().isEmpty ? null : say;
    lines[key] = base.withOverrides(voice: voice, say: cleanSay);
  }

  /// 出现过的角色（不含旁白）及台词数，按台词数降序。
  List<({String speaker, int count})> speakers() {
    final Map<String, int> counts = <String, int>{};
    for (final TtsCastLine line in lines.values) {
      if (line.speaker == kTtsNarrator) continue;
      counts[line.speaker] = (counts[line.speaker] ?? 0) + 1;
    }
    final List<({String speaker, int count})> out =
        <({String speaker, int count})>[
          for (final MapEntry<String, int> e in counts.entries)
            (speaker: e.key, count: e.value),
        ]..sort((a, b) => b.count.compareTo(a.count));
    return out;
  }

  /// 并入 LLM 的一章标注：用户手改过的行保留。
  void mergeLlm(int section, Map<String, TtsCastLine> annotated) {
    // 单句声音 / 念法 / 重生成写下的种子、判定出的人名指代挂在 AI 行上也要跨重新
    // 标注保留（[TtsCastLine.hasKeptFacts]）。
    final Map<String, TtsCastLine> keptLines = <String, TtsCastLine>{};
    lines.removeWhere((String key, TtsCastLine line) {
      if (!key.startsWith('$section:') || line.source != TtsCastSource.llm) {
        return false;
      }
      if (line.hasKeptFacts) keptLines[key] = line;
      return true;
    });
    annotated.forEach((String key, TtsCastLine line) {
      final TtsCastLine? existing = lines[key];
      if (existing != null && existing.source == TtsCastSource.user) return;
      final TtsCastLine? kept = keptLines.remove(key);
      lines[key] = kept == null ? line : line.withKeptFactsFrom(kept);
    });
    // 这次没标到的句子：这些事实照样留着（说话人回到它原来的值）。
    lines.addAll(keptLines);
    annotatedSections = <int>{...annotatedSections, section};
  }

  /// 并入第一遍抽到的角色：同名合并别名、空特征用新值补上（不覆盖已有值）。
  void mergeRoster(Iterable<TtsCastCharacter> found) =>
      mergeCastRoster(roster, found);

  /// [section] 这一章的第一人称叙述者（没有返回空表）。
  List<TtsCastPov> narratorsOf(int section) =>
      pov[section] ?? const <TtsCastPov>[];

  /// 登记 [section] 的一位第一人称叙述者：[name] 必须是角色表里的规范名（不是的
  /// 不登记，返回 false）。同一位再登记只补自称。
  bool addNarrator(
    int section,
    String name, {
    List<String> words = const <String>[],
  }) {
    if (!roster.containsKey(name)) return false;
    final List<TtsCastPov> list = pov[section] ??= <TtsCastPov>[];
    final int at = list.indexWhere((TtsCastPov p) => p.name == name);
    if (at < 0) {
      list.add(TtsCastPov(name: name, words: _distinctWords(words)));
    } else {
      list[at] = TtsCastPov(
        name: name,
        words: _distinctWords(<String>[...list[at].words, ...words]),
      );
    }
    return true;
  }

  /// 清掉 [section] 的叙述者（这一章要重新跑第一遍时）。
  void clearNarrators(int section) => pov.remove(section);

  /// [speaker] 是合声时里面的每个人（[castJointMembers]），否则就是他自己。
  List<String> membersOf(String speaker) {
    final List<String> members = castJointMembers(speaker, roster);
    return members.isEmpty ? <String>[speaker] : members;
  }

  /// [section] 这一章的主角（合声算到里面每个人头上）：用户指定的 → 本章开过口的第一人称叙述者 → 本章台词最多的
  /// 角色（同数按名字）。一个有名字的角色都没有时为空。
  List<String> leadsOf(int section) {
    final List<String>? picked = leads[section];
    if (picked != null) {
      return <String>{for (final String p in picked) ...membersOf(p)}.toList();
    }
    final Map<String, int> counts = <String, int>{};
    lines.forEach((String key, TtsCastLine line) {
      if (!key.startsWith('$section:') ||
          line.speaker == kTtsNarrator ||
          line.speaker == kTtsUnknown) {
        return;
      }
      for (final String who in membersOf(line.speaker)) {
        counts[who] = (counts[who] ?? 0) + 1;
      }
    });
    final List<String> narrators = <String>[
      for (final TtsCastPov p in narratorsOf(section))
        if (counts.containsKey(p.name)) p.name,
    ];
    if (narrators.isNotEmpty || counts.isEmpty) return narrators;
    return <String>[
      counts.keys.reduce((String a, String b) {
        final int byCount = counts[a]!.compareTo(counts[b]!);
        return byCount > 0 || (byCount == 0 && a.compareTo(b) < 0) ? a : b;
      }),
    ];
  }

  /// 指定 [section] 的主角；空 = 恢复自动。
  void setLeads(int section, Iterable<String> names) {
    final List<String> next = names.toSet().toList();
    if (next.isEmpty) {
      leads.remove(section);
    } else {
      leads[section] = next;
    }
  }

  /// 指定的主角跟着角色改名 / 合并；并进旁白 / 不明的去掉。
  void _renameLead(String from, String to) {
    final bool gone = to == kTtsUnknown || to == kTtsNarrator;
    for (final int section in leads.keys.toList()) {
      if (!leads[section]!.contains(from)) continue;
      setLeads(section, <String>[
        for (final String name in leads[section]!)
          if (name != from) name else if (!gone) to,
      ]);
    }
  }

  static List<String> _distinctWords(Iterable<String> words) {
    final Set<String> seen = <String>{};
    return <String>[
      for (final String w in words)
        if (w.trim().isNotEmpty && seen.add(w.trim().toLowerCase())) w.trim(),
    ];
  }

  /// 叙述者指针跟着角色改名 / 合并：[from] 的指针改指 [to]（[to] 已是这章的叙述者
  /// 就并成一条）；并进旁白 / 不明 = 这个人不再是角色，指针去掉。
  void _renameNarrator(String from, String to) {
    final bool gone = to == kTtsUnknown || to == kTtsNarrator;
    for (final int section in pov.keys.toList()) {
      final List<TtsCastPov> old = pov[section]!;
      if (!old.any((TtsCastPov p) => p.name == from)) continue;
      final List<TtsCastPov> next = <TtsCastPov>[];
      for (final TtsCastPov p in old) {
        final String name = p.name == from ? to : p.name;
        if (p.name == from && gone) continue;
        final int at = next.indexWhere((TtsCastPov q) => q.name == name);
        if (at < 0) {
          next.add(TtsCastPov(name: name, words: p.words));
        } else {
          next[at] = TtsCastPov(
            name: name,
            words: _distinctWords(<String>[...next[at].words, ...p.words]),
          );
        }
      }
      if (next.isEmpty) {
        pov.remove(section);
      } else {
        pov[section] = next;
      }
    }
  }

  /// 需要人工复核的行数（不明 / 低把握 / 无提示推断）。
  int get reviewCount =>
      lines.values.where((TtsCastLine l) => l.needsReview).length;

  /// 用户手动改一句的角色。演出字段（一拍 / 情绪 / 种子）与补回设置留着；类型与
  /// 新说话人对不上时（改成旁白、或从旁白改成角色）丢掉，按说话人重新推断。
  void setUserSpeaker(int section, int matchStart, String speaker) {
    final String key = ttsLineKey(section, matchStart);
    final TtsCastLine old =
        lines[key] ??
        const TtsCastLine(speaker: kTtsNarrator, source: TtsCastSource.llm);
    final bool narrator = speaker == kTtsNarrator;
    final bool kindFits =
        old.kind == null || (old.kind == CastLineKind.narration) == narrator;
    lines[key] = old.copyWith(
      speaker: speaker,
      source: TtsCastSource.user,
      clearKind: !kindFits,
      clearAiFields: true,
    );
  }

  /// 用户给一句标注情绪（null = 不标）；这句必须已经有行（先 [setUserSpeaker]）。
  void setUserEmotion(int section, int matchStart, CastEmotion? emotion) =>
      lines.update(
        ttsLineKey(section, matchStart),
        (TtsCastLine line) => line.withEmotion(emotion),
      );

  /// 用户给一条没对上正文的字幕（[ttsCueKey]）定说话人；null = 清掉。[emotion] 为 null 时不标情绪。
  void setCueSpeaker(String cueKey, String? speaker, {CastEmotion? emotion}) {
    if (speaker == null) {
      cueLines.remove(cueKey);
    } else {
      cueLines[cueKey] = TtsCastLine(
        speaker: speaker,
        source: TtsCastSource.user,
        emotion: emotion,
      );
    }
  }

  /// 把一个角色改名 / 合并进另一个角色（LLM 常把同一人标成两个名字）。
  void renameSpeaker(String from, String to) {
    if (from == to) return;
    // 行上的人名指代记的是系列角色名，不跟着本书的改名改（见
    // `cast_name_referents.dart`）。
    for (final Map<String, TtsCastLine> table in <Map<String, TtsCastLine>>[
      lines,
      cueLines,
    ]) {
      table.updateAll(
        (String _, TtsCastLine line) =>
            line.speaker == from ? line.copyWith(speaker: to) : line,
      );
    }
    final String? voice = voices.remove(from);
    if (voice != null) voices.putIfAbsent(to, () => voice);
    renameCastAvatars(avatars, from, to);
    _renameNarrator(from, to);
    _renameLead(from, to);
    // 角色表：旧名成为新名的别名（下次标注时 LLM 会把它认作同一人）。
    final TtsCastCharacter? gone = roster.remove(from);
    if (gone != null && to != kTtsUnknown && to != kTtsNarrator) {
      mergeRoster(<TtsCastCharacter>[
        TtsCastCharacter(
          name: to,
          aliases: <String>[from, ...gone.aliases],
          gender: gone.gender,
          age: gone.age,
          description: gone.description,
        ),
      ]);
    }
  }

  /// 除挂上的系列声音（[series]）外整份换成 [source] 的内容（撤销时放回原样）。
  void assignFrom(TtsCast source) {
    lines
      ..clear()
      ..addAll(source.lines);
    cueLines
      ..clear()
      ..addAll(source.cueLines);
    voices
      ..clear()
      ..addAll(source.voices);
    roster
      ..clear()
      ..addAll(source.roster);
    pov
      ..clear()
      ..addAll(source.pov);
    leads
      ..clear()
      ..addAll(source.leads);
    avatars
      ..clear()
      ..addAll(source.avatars);
    retryVoices
      ..clear()
      ..addAll(source.retryVoices);
    annotatedSections = source.annotatedSections;
    defaultSeed = source.defaultSeed;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'v': 1,
    'lines': <String, Object?>{
      for (final MapEntry<String, TtsCastLine> e in lines.entries)
        e.key: e.value.toJson(),
    },
    if (cueLines.isNotEmpty)
      'cues': <String, Object?>{
        for (final MapEntry<String, TtsCastLine> e in cueLines.entries)
          e.key: e.value.toJson(),
      },
    'voices': voices,
    'roster': <Object?>[
      for (final TtsCastCharacter c in roster.values) c.toJson(),
    ],
    'annotated': annotatedSections.toList()..sort(),
    if (pov.isNotEmpty)
      'pov': <String, Object?>{
        for (final MapEntry<int, List<TtsCastPov>> e in pov.entries)
          '${e.key}': <Object?>[for (final TtsCastPov p in e.value) p.toJson()],
      },
    if (leads.isNotEmpty)
      'leads': <String, Object?>{
        for (final MapEntry<int, List<String>> e in leads.entries)
          '${e.key}': e.value,
      },
    if (avatars.isNotEmpty) 'avatars': castAvatarsToJson(avatars),
    if (retryVoices.isNotEmpty) 'retry': retryVoices,
    if (defaultSeed != 0) 'seed': defaultSeed,
  };

  static Map<String, TtsCastLine> _linesFromJson(Object? raw) =>
      <String, TtsCastLine>{
        if (raw is Map)
          for (final MapEntry<Object?, Object?> e in raw.entries)
            if (e.key is String)
              if (TtsCastLine.fromJson(e.value) case final TtsCastLine line)
                e.key! as String: line,
      };

  static TtsCast fromJson(Object? raw) {
    if (raw is! Map) return TtsCast();
    final Object? voices = raw['voices'];
    final Object? annotated = raw['annotated'];
    final Object? roster = raw['roster'];
    final Object? retry = raw['retry'];
    final Object? seed = raw['seed'];
    final Object? pov = raw['pov'];
    final Object? leads = raw['leads'];
    return TtsCast(
      avatars: castAvatarsFromJson(raw['avatars']),
      leads: <int, List<String>>{
        if (leads is Map)
          for (final MapEntry<Object?, Object?> e in leads.entries)
            if (e.key is String && e.value is List)
              if (int.tryParse(e.key! as String) case final int section)
                if (<String>[
                      for (final Object? v in e.value! as List<Object?>)
                        if (v is String && v.isNotEmpty) v,
                    ]
                    case final List<String> list when list.isNotEmpty)
                  section: list,
      },
      pov: <int, List<TtsCastPov>>{
        if (pov is Map)
          for (final MapEntry<Object?, Object?> e in pov.entries)
            if (e.key is String && e.value is List)
              if (int.tryParse(e.key! as String) case final int section)
                if (<TtsCastPov>[
                      for (final Object? v in e.value! as List<Object?>)
                        if (TtsCastPov.fromJson(v) case final TtsCastPov p) p,
                    ]
                    case final List<TtsCastPov> list when list.isNotEmpty)
                  section: list,
      },
      defaultSeed: seed is int ? seed.clamp(0, CastLineLimits.maxSeed) : 0,
      retryVoices: <String>[
        if (retry is List)
          for (final Object? v in retry)
            if (v is String && v.isNotEmpty) v,
      ],
      roster: <String, TtsCastCharacter>{
        if (roster is List)
          for (final Object? r in roster)
            if (TtsCastCharacter.fromJson(r) case final TtsCastCharacter c)
              c.name: c,
      },
      lines: _linesFromJson(raw['lines']),
      cueLines: _linesFromJson(raw['cues']),
      voices: <String, String>{
        if (voices is Map)
          for (final MapEntry<Object?, Object?> e in voices.entries)
            if (e.key is String && e.value is String)
              e.key! as String: e.value! as String,
      },
      annotatedSections: <int>{
        if (annotated is List)
          for (final Object? v in annotated)
            if (v is int) v,
      },
    );
  }
}

/// 每本书一份选角表：`<root>/<sha1(bookKey)>.json`。
class TtsCastStore {
  TtsCastStore(this.root);

  final Directory root;

  File _file(String bookKey) =>
      File(p.join(root.path, '${sha1.convert(utf8.encode(bookKey))}.json'));

  /// 每份文件一把写锁，按路径跨实例共用：调用方各自 new 本类，锁不能跟着实例走。
  static final EntityWriteGate<String> _writes = EntityWriteGate<String>();

  Future<T> _serialized<T>(String bookKey, Future<T> Function() body) =>
      _writes.run(p.normalize(_file(bookKey).absolute.path), body);

  Future<TtsCast> load(String bookKey) async {
    final File f = _file(bookKey);
    if (!await f.exists()) return TtsCast();
    try {
      return TtsCast.fromJson(jsonDecode(await f.readAsString()));
    } on FormatException {
      await f.rename('${f.path}.corrupt');
      return TtsCast();
    }
  }

  /// 串行读-改-写：读最新的选角表 → [mutate] 原地改 → 原子落盘，返回落盘后的选角表。
  /// 后台补回、AI 标注与制作台同时写入同一本书时不会拿旧快照互相覆盖（BUG-6321）。
  /// [mutate] 抛异常时不存盘、异常原样传给调用方。
  Future<TtsCast> update(
    String bookKey,
    FutureOr<void> Function(TtsCast cast) mutate,
  ) => _serialized(bookKey, () async {
    final TtsCast cast = await load(bookKey);
    await mutate(cast);
    await _write(bookKey, cast);
    return cast;
  });

  /// 整份落盘（走同一条每路径串行队列，避免与 [update] 撞 `.tmp` 或交错写盘）。
  Future<void> save(String bookKey, TtsCast cast) =>
      _serialized(bookKey, () => _write(bookKey, cast));

  /// 这本书有没有选角表。
  Future<bool> exists(String bookKey) => _file(bookKey).exists();

  /// 删掉整份选角表（撤销导入：导入之前没有）。
  Future<void> delete(String bookKey) => _serialized(bookKey, () async {
    final File f = _file(bookKey);
    if (await f.exists()) await f.delete();
  });

  Future<void> _write(String bookKey, TtsCast cast) async {
    final File f = _file(bookKey);
    await f.parent.create(recursive: true);
    final File tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(cast.toJson()), flush: true);
    await tmp.rename(f.path);
  }
}
