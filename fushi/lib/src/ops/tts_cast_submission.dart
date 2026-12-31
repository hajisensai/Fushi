import 'dart:convert';

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/foundation/private_fingerprint.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_first_person.dart';
import 'package:fushi_engine/tts/cast/cast_line_direction.dart'
    show kCastReplyMaxChars;
import 'package:fushi_engine/tts/cast/cast_line_kind.dart';
import 'package:fushi_engine/tts/cast/cast_prompt_roster.dart';
import 'package:fushi_engine/tts/cast/cast_setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_annotator.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_prompt.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/media/audiobook/visualizer/audiobook_lyric_timeline.dart'
    show AudiobookSpeakerIndex;
import 'package:fushi/src/ops/ctl_tts_support.dart'
    show ttsSpeakerFromWire, ttsSpeakerWire;

/// 选角表给外部（命令行、MCP、外部 AI）看的样子，以及外部交回来的标注怎么写进去。
///
/// 外部 AI 能替代内置标注（`tts_cast_annotator.dart`）的前提是两边看到、写下的是同一回事：
/// 正文与名字过同一张换词表（用户的隐私词换成占位标记、系列用词替换），角色表操作与逐句标注
/// 过同一套解析（`tts_cast_prompt.dart`），写下的行同样是 llm 来源、进同一个复核队列。
///
/// 还原出来的原词不能再露给对方：只有自由文字（名字、别名、说明、自称、语气）才还原，词表与
/// 数字字段照交来的原样校验；报错只回交来的原样；还原后的值只经 [TtsCastView.text] /
/// [TtsCastView.name] 出去，也不会被截成认不出的半个词。

/// 选角表 + 换词表：名字与正文给出去前换词，收回来的名字还原。
class TtsCastView {
  TtsCastView(this.bundle, this.settings, this.fingerprint)
    : _table = settings.maskingTable(
        bundle.series?.substitutions ?? const <CastTextSubstitution>[],
      ) {
    // 与标注前的并表同口径：本书角色表叠上系列的，再加只在台词 / 声音上出现过的名字。
    final Map<String, TtsCastCharacter> known = <String, TtsCastCharacter>{
      ...bundle.cast.roster,
    };
    mergeCastRoster(
      known,
      bundle.series?.roster.values ?? const <TtsCastCharacter>[],
    );
    for (final String name in <String>[
      for (final TtsCastLine l in bundle.cast.lines.values) l.speaker,
      for (final TtsCastLine l in bundle.cast.cueLines.values) l.speaker,
      ...bundle.cast.voices.keys,
      ...bundle.cast.avatars.keys,
    ]) {
      if (name == kTtsNarrator || name == kTtsUnknown) continue;
      known.putIfAbsent(name, () => TtsCastCharacter(name: name));
    }
    roster = known;
    prompt = CastPromptRoster(
      roster: known.values,
      settings: settings,
      substitutions: _table,
    );
  }

  final TtsCastBundle bundle;
  final SettingMap settings;
  final PrivateFingerprint fingerprint;
  final List<CastTextSubstitution> _table;

  /// 认得的全部角色（含系列里记住、本书还没出场的）。
  late final Map<String, TtsCastCharacter> roster;
  late final CastPromptRoster prompt;

  TtsCast get cast => bundle.cast;

  late final AudiobookSpeakerIndex _spoken = AudiobookSpeakerIndex.of(cast);

  /// 同一本书换一份选角表（锁内的最新态）来看。
  TtsCastView of(TtsCast cast) =>
      TtsCastView((cast: cast, series: bundle.series), settings, fingerprint);

  String text(String original) => applyCastSubstitutions(original, _table);

  /// 角色名的线上写法。
  String name(String speaker) => ttsSpeakerWire(prompt.speakerFor(speaker));

  /// 线上的说话人名 → 选角表里的规范名：旁白 / 不明、角色表里的名字或别名、只在台词上
  /// 出现过的名字、系列里记住的人；换过词的写法与原来的写法都认。都不是 = null。
  String? resolve(String wire) {
    final String given = ttsSpeakerFromWire(restore(wire.trim())! as String);
    if (given == kTtsNarrator || given == kTtsUnknown) return given;
    return prompt.canonicalName(given) ?? canonicalCastName(roster, given);
  }

  /// 自由文字里的占位标记换回原词；标记不对、或还原后与旁边的字连成别的受保护的词 400。
  Object? restore(Object? value) {
    if (settings.isEmpty) return value;
    try {
      if (!settings.restoresCleanly(value)) {
        throw const FormatException('Marker merges with the text around it');
      }
      return settings.restoreJson(
        value,
        maskedSource: settings.tokens.values.join(' '),
        original: true,
        maxChars: kCastReplyMaxChars,
      );
    } on FormatException catch (e) {
      throw CtlFailure.badRequest('占位标记 [[SETTING_...]] 不对：${e.message}');
    }
  }

  /// 这一句现在的指纹：正文与标注变了就不同。单句声音 / 念法 / 种子不算——写回本来就
  /// 保留它们。
  String rev(TtsPlanSentence s) {
    final TtsCastLine? l = cast.lines[ttsLineKey(s.section, s.matchStart)];
    return fingerprint.of(
      jsonEncode(<Object?>[
        s.text,
        l?.speaker,
        l?.source.name,
        l?.kind?.wire,
        l?.beatMs,
        l?.emotion?.wire,
        l?.intensity,
        l?.tone,
        l?.confidence,
        l?.evidence?.name,
      ]),
      length: 12,
    );
  }

  /// 一条字幕现在的指纹（[TtsCueRow]）：文字、对没对上正文、是谁说的变了就不同。
  String cueRev(TtsCueRow row) {
    final TtsCastLine? l = lineOfCue(row);
    return fingerprint.of(
      jsonEncode(<Object?>[
        row.key,
        row.at == null,
        l?.speaker,
        l?.emotion?.wire,
      ]),
      length: 12,
    );
  }

  /// 这条字幕按字幕自己记下的说话人；没记过为 null。
  TtsCastLine? lineOfCue(TtsCueRow row) => cast.cueLines[row.key];

  Map<String, Object?> cueJson(TtsCueRow row) {
    final TtsCastLine? line = lineOfCue(row);
    return <String, Object?>{
      'cue': row.id,
      'rev': cueRev(row),
      'startMs': row.cue.startMs,
      'endMs': row.cue.endMs,
      'section': ?row.section,
      'text': text(row.cue.text),
      'aligned': row.at != null,
      'speaker': switch ((row.at, line)) {
        (_, final TtsCastLine line) => name(line.speaker),
        // 对上正文的按正文那一句认（与播放时同一判据），给整理没对上的字幕当上下文用。
        (final SubtitleRematchFragment at, null) => switch (_spoken.speakerFor(
          at.sectionIndex,
          at.normCharStart,
          at.normCharEnd,
        )) {
          final String who => name(who),
          null => null,
        },
        _ => null,
      },
      'emotion': ?line?.emotion?.wire,
    };
  }

  Map<String, Object?> lineJson(TtsPlanSentence s, {required bool dialogue}) {
    final String lineId = ttsLineKey(s.section, s.matchStart);
    final TtsCastLine? line = cast.lines[lineId];
    return <String, Object?>{
      'lineId': lineId,
      'rev': rev(s),
      'text': text(s.text),
      'dialogue': dialogue,
      'speaker': name(line?.speaker ?? kTtsNarrator),
      if (line != null) ...<String, Object?>{
        'source': line.source.name,
        'confidence': ?line.confidence,
        'evidence': ?line.evidence?.name,
        'review': line.needsReview,
        'voice': ?line.voice,
        'kind': ?line.kind?.wire,
        'emotion': ?line.emotion?.wire,
        'intensity': ?line.intensity,
        if (line.beatMs != 0) 'beat': line.beatMs,
        if (line.tone case final String tone) 'tone': text(tone),
      },
    };
  }

  /// 角色表里这个人的说明（名字之外的部分）。
  Map<String, Object?> characterJson(TtsCastCharacter? c) => <String, Object?>{
    if (c != null && c.aliases.isNotEmpty)
      'aliases': <String>[for (final String a in c.aliases) text(a)],
    'gender': ?c?.gender,
    'age': ?c?.age,
    if (c?.description case final String d) 'description': text(d),
  };

  /// 各章的第一人称叙述者。
  List<Map<String, Object?>> narratorsJson() => <Map<String, Object?>>[
    for (final int section in cast.pov.keys.toList()..sort())
      for (final TtsCastPov p in cast.narratorsOf(section))
        <String, Object?>{
          'section': section,
          'name': name(p.name),
          if (p.words.isNotEmpty)
            'self': <String>[for (final String w in p.words) text(w)],
        },
  ];
}

/// 一本书的句子：行 id → 句子，以及它是不是在引号里（按整章算，引语可以跨句）。
class TtsCastSentences {
  TtsCastSentences(TtsBookPlan plan) {
    for (final TtsPlanSentence s in plan.sentences) {
      (bySection[s.section] ??= <TtsPlanSentence>[]).add(s);
    }
    bySection.forEach((int _, List<TtsPlanSentence> sentences) {
      final List<bool> flags = ttsCastDialogueFlags(sentences);
      for (int i = 0; i < sentences.length; i++) {
        final String id = ttsLineKey(
          sentences[i].section,
          sentences[i].matchStart,
        );
        byId[id] = sentences[i];
        if (flags[i]) _dialogue.add(id);
      }
    });
  }

  final Map<int, List<TtsPlanSentence>> bySection =
      <int, List<TtsPlanSentence>>{};
  final Map<String, TtsPlanSentence> byId = <String, TtsPlanSentence>{};
  final Set<String> _dialogue = <String>{};

  bool isDialogue(TtsPlanSentence s) =>
      _dialogue.contains(ttsLineKey(s.section, s.matchStart));
}

/// 交来的一句。[rev] 为 null = 不核对（界面式的单句修改）。
class TtsCastLineEdit {
  const TtsCastLineEdit({
    required this.line,
    required this.speaker,
    this.rev,
    this.fields = const <String, Object?>{},
  });

  final String line;
  final String speaker;
  final String? rev;

  /// 说话人之外给了的字段（线上名）；没给的不在里面。
  final Map<String, Object?> fields;
}

/// 逐句能带的字段 → 内置标注回复里的字段名（[ttsCastLabelOf]）。
const Map<String, String> _annotationFields = <String, String>{
  'kind': 'k',
  'emotion': 'e',
  'intensity': 'ei',
  'beat': 'beat',
  'tone': 'tone',
  'confidence': 'c',
  'evidence': 'ev',
};

/// 每句除了行 id / rev / 说话人还能带的字段。
final Set<String> kTtsCastLineFields = _annotationFields.keys.toSet();

/// 一次提交。
class TtsCastSubmission {
  const TtsCastSubmission({
    this.lines = const <TtsCastLineEdit>[],
    this.newCharacters = const <String>{},
    this.characters = const <Map<String, Object?>>[],
    this.finished = const <int>{},
    this.annotation = false,
    required this.newCharacterHint,
  });

  final List<TtsCastLineEdit> lines;
  final Set<String> newCharacters;

  /// 角色表操作，格式与内置标注第一遍的回复相同，另带 `section`（叙述者要用）。
  final List<Map<String, Object?>> characters;

  /// 整章读完的章。
  final Set<int> finished;

  /// true = 当 AI 标注存；false = 当用户手改存。
  final bool annotation;

  /// 名字认不出时告诉对方在哪里声明新角色。
  final String newCharacterHint;

  /// 没有要写的就不必先并系列角色表。
  bool get _touchesRoster => annotation || characters.isNotEmpty;
}

/// 提交的结果（线上形状）。
class TtsCastSubmissionResult {
  const TtsCastSubmissionResult({
    required this.written,
    required this.rejected,
    required this.characters,
    required this.rejectedCharacters,
    required this.finished,
    required this.unlabelled,
    required this.learn,
    required this.review,
  });

  /// 写下去的句子。
  final List<TtsPlanSentence> written;
  final List<Map<String, Object?>> rejected;

  /// 收下的角色操作条数。
  final int characters;
  final List<Map<String, Object?>> rejectedCharacters;
  final List<int> finished;

  /// 收尾时没人标、记成「不明」等人复核的台词数。
  final int unlabelled;

  /// 角色表有新内容，要学回系列。
  final bool learn;

  /// 写完之后整本还要复核的句数。
  final int review;
}

/// 把 [submission] 写进 [view] 的选角表（锁内的最新态，原地改）。
///
/// 整批拒绝（抛 [CtlFailure]，调用方不存盘）：没有的句子 / 章、认不出的说话人、不在词表里的
/// 类型 / 情绪 / 依据——这些是交来的内容写错了。逐句退回（进 `rejected`，其余照写）：读取
/// 之后被改过的句子、标注时用户手改过的句子——这些是别人先动了。
TtsCastSubmissionResult applyTtsCastSubmission(
  TtsCastView view,
  TtsCastSentences sentences,
  TtsCastSubmission submission,
) {
  final TtsCast cast = view.cast;
  final List<String> missing = <String>[
    for (final TtsCastLineEdit e in submission.lines)
      if (!sentences.byId.containsKey(e.line)) e.line,
  ];
  if (missing.isNotEmpty) {
    throw CtlFailure.notFound(
      '没有这些句子：${ttsCastSome(missing)}（行 id 见 tts-studio cast-lines）',
    );
  }
  for (final int section in submission.finished) {
    _requireSection(sentences, section);
  }

  // 先对着动手之前的样子核对，后面并角色会改行上的说话人。
  final List<Map<String, Object?>> rejected = <Map<String, Object?>>[];
  final Set<int> stale = <int>{};
  final List<TtsCastLineEdit> accepted = <TtsCastLineEdit>[];
  for (final TtsCastLineEdit e in submission.lines) {
    final TtsPlanSentence s = sentences.byId[e.line]!;
    final String? reason = e.rev != null && e.rev != view.rev(s)
        ? 'changed_since_read'
        : submission.annotation &&
              cast.lines[e.line]?.source == TtsCastSource.user
        ? 'edited_by_user'
        : null;
    if (reason == null) {
      accepted.add(e);
      continue;
    }
    if (reason == 'changed_since_read') stale.add(s.section);
    rejected.add(<String, Object?>{
      'line': e.line,
      'reason': reason,
      'current': view.lineJson(s, dialogue: sentences.isDialogue(s)),
    });
  }

  if (submission._touchesRoster) {
    seedTtsRosterFromSeries(cast, view.bundle.series);
    seedTtsRosterFromLines(cast);
  }
  final ({int applied, List<Map<String, Object?>> rejected}) roster =
      _applyCharacters(view.of(cast), sentences, submission.characters);

  final Map<String, String> speakers = _resolveSpeakers(
    view.of(cast),
    sentences,
    accepted,
    submission,
  );
  if (submission.annotation) {
    cast.mergeRoster(<TtsCastCharacter>[
      for (final String name in speakers.values.toSet())
        if (canonicalCastName(cast.roster, name) == null)
          TtsCastCharacter(name: name),
    ]);
  }

  for (final TtsCastLineEdit e in accepted) {
    final TtsPlanSentence s = sentences.byId[e.line]!;
    final String speaker = speakers[e.line]!;
    if (submission.annotation) {
      final TtsCastLine line = ttsCastLineOfLabel(
        ttsCastLabelOf(1, speaker, _checkedFields(view, e)),
      );
      final TtsCastLine? old = cast.lines[e.line];
      cast.lines[e.line] = old == null || !old.hasKeptFacts
          ? line
          : line.withKeptFactsFrom(old);
      continue;
    }
    final Set<String> extra = e.fields.keys.toSet()..remove('emotion');
    if (extra.isNotEmpty) {
      throw CtlFailure.badRequest(
        '${extra.join('、')} 只有 annotation=true（CLI 加 --annotation）时才收：${e.line}',
      );
    }
    cast.setUserSpeaker(s.section, s.matchStart, speaker);
    if (e.fields.containsKey('emotion')) {
      cast.setUserEmotion(
        s.section,
        s.matchStart,
        ttsCastEmotionOf(e.fields['emotion']),
      );
    }
  }

  final List<int> finished = <int>[
    for (final int section in submission.finished.toList()..sort())
      if (!stale.contains(section)) section,
  ];
  int unlabelled = 0;
  for (final int section in finished) {
    unlabelled += _finish(cast, sentences.bySection[section]!);
  }
  return TtsCastSubmissionResult(
    written: <TtsPlanSentence>[
      for (final TtsCastLineEdit e in accepted) sentences.byId[e.line]!,
    ],
    rejected: rejected,
    characters: roster.applied,
    rejectedCharacters: roster.rejected,
    finished: finished,
    unlabelled: unlabelled,
    learn: roster.applied > 0 || (submission.annotation && accepted.isNotEmpty),
    review: cast.reviewCount,
  );
}

void _requireSection(TtsCastSentences sentences, int section) {
  if (sentences.bySection.containsKey(section)) return;
  throw CtlFailure(
    400,
    'unknown_chapters',
    '第 $section 章没有可朗读的正文（章编号见 tts-studio book）',
  );
}

/// 角色表操作里的自由文字；其余字段（op / gender / age……）是词表，不还原。
const Set<String> _characterTextFields = <String>{
  'name',
  'into',
  'aliases',
  'desc',
  'self',
};

/// 角色表操作：逐条过内置标注第一遍的解析与并表。
({int applied, List<Map<String, Object?>> rejected}) _applyCharacters(
  TtsCastView view,
  TtsCastSentences sentences,
  List<Map<String, Object?>> items,
) {
  int applied = 0;
  final List<Map<String, Object?>> rejected = <Map<String, Object?>>[];
  final Set<int> cleared = <int>{};
  for (final Map<String, Object?> item in items) {
    void reject(String reason) => rejected.add(<String, Object?>{
      'name': item['name'],
      'op': item['op'],
      'reason': reason,
    });
    final Object? rawSection = item['section'];
    if (rawSection != null && rawSection is! int) {
      throw CtlFailure.badRequest('characters 的 section 应为章编号，收到「$rawSection」');
    }
    final int? section = rawSection as int?;
    if (section != null) _requireSection(sentences, section);
    if (item['pov'] == true && section == null) {
      throw const CtlFailure.badRequest(
        'characters 里带 pov 的要给 section（哪一章由他叙述）',
      );
    }
    final Map<String, Object?> restored = <String, Object?>{
      for (final MapEntry<String, Object?> e in item.entries)
        e.key: _characterTextFields.contains(e.key)
            ? view.restore(e.value)
            : e.value,
    };
    final List<TtsRosterOp> ops =
        parseTtsRosterReply(
          jsonEncode(<Object?>[restored]),
          promptRoster: view.prompt,
        )?.ops ??
        const <TtsRosterOp>[];
    if (ops.isEmpty) {
      reject('invalid');
      continue;
    }
    final TtsRosterOp op = ops.single;
    // 这一章的叙述者以这次交来的为准，先清掉上一次登记的。
    if (op.pov && cleared.add(section!)) view.cast.clearNarrators(section);
    final List<({TtsRosterOp op, TtsRosterOpSkip reason})> skipped =
        applyTtsRosterOps(view.cast, ops, section: section ?? 0);
    if (skipped.isEmpty) {
      applied++;
    } else {
      reject(switch (skipped.single.reason) {
        TtsRosterOpSkip.selfWord => 'not_a_name',
        TtsRosterOpSkip.unknownTarget => 'unknown_into',
      });
    }
  }
  return (applied: applied, rejected: rejected);
}

/// 每句的说话人 → 规范名。标注时先认自称（本章的叙述者）；认不出又没声明成新角色的整批拒绝。
Map<String, String> _resolveSpeakers(
  TtsCastView view,
  TtsCastSentences sentences,
  List<TtsCastLineEdit> lines,
  TtsCastSubmission submission,
) {
  final Set<String> added = <String>{
    for (final String name in submission.newCharacters)
      view.restore(name.trim())! as String,
  };
  final Map<int, TtsCastSpeakerIndex> indexes = <int, TtsCastSpeakerIndex>{};
  final Map<String, String> out = <String, String>{};
  final Set<String> strangers = <String>{};
  for (final TtsCastLineEdit e in lines) {
    final int section = sentences.byId[e.line]!.section;
    final String given = view.restore(e.speaker.trim())! as String;
    final String? self = submission.annotation
        ? (indexes[section] ??= TtsCastSpeakerIndex(
            view.cast.roster.values,
            narrators: view.cast.narratorsOf(section),
          )).firstPerson(given)
        : null;
    final String? speaker =
        self ??
        view.resolve(e.speaker) ??
        (added.contains(given) ? given : null);
    if (speaker == null) {
      strangers.add(e.speaker);
    } else {
      out[e.line] = speaker;
    }
  }
  if (strangers.isNotEmpty) {
    throw CtlFailure.badRequest(
      '选角表里没有：${ttsCastSome(strangers.toList())}（见 tts-studio cast）；确实是新角色就在 '
      '${submission.newCharacterHint}',
    );
  }
  return out;
}

/// 标注字段换成内置标注回复的字段名；词表字段写错当场拒绝（内置标注会当没标，外部 AI
/// 应该知道自己写错了）。只有 `tone` 是自由文字，占位标记只在那里还原。
Map<String, Object?> _checkedFields(TtsCastView view, TtsCastLineEdit e) {
  CtlFailure unknown(String field, Iterable<String> allowed) =>
      CtlFailure.badRequest(
        '${e.line} 的 $field「${e.fields[field]}」不认识，可用：${allowed.join(' / ')}',
      );
  final Map<String, Object?> out = <String, Object?>{
    for (final MapEntry<String, String> f in _annotationFields.entries)
      if (e.fields[f.key] != null) f.value: e.fields[f.key],
  };
  if (out['tone'] case final Object tone) {
    if (tone is! String) {
      throw CtlFailure.badRequest('${e.line} 的 tone 应为文字');
    }
    out.addAll(
      view.restore(<String, Object?>{'tone': tone})! as Map<String, Object?>,
    );
  }
  if (out.containsKey('k') && ttsCastDialogueKind(out['k']) == null) {
    throw unknown(
      'kind',
      kTtsCastDialogueKinds.map((CastLineKind k) => k.wire),
    );
  }
  if (out.containsKey('e')) {
    final CastEmotion? emotion = ttsCastEmotionOf(out['e']);
    if (emotion == null) {
      out.remove('e');
    } else {
      out['e'] = emotion.wire;
    }
  }
  if (out.containsKey('ev') &&
      !TtsCastEvidence.values.any((TtsCastEvidence v) => v.name == out['ev'])) {
    throw unknown(
      'evidence',
      TtsCastEvidence.values.map((TtsCastEvidence v) => v.name),
    );
  }
  for (final MapEntry<String, String> f in const <String, String>{
    'intensity': 'ei',
    'beat': 'beat',
    'confidence': 'c',
  }.entries) {
    if (out.containsKey(f.value) && out[f.value] is! num) {
      throw CtlFailure.badRequest('${e.line} 的 ${f.key} 应为数字');
    }
  }
  return out;
}

/// 线上的情绪：none / null = 清掉；不在词表里的拒绝。
CastEmotion? ttsCastEmotionOf(Object? raw) {
  final Object? wire = raw is String ? raw.trim() : raw;
  if (wire == null || wire == 'none') return null;
  return CastEmotion.parse(wire) ??
      (throw CtlFailure.badRequest(
        '没有情绪「$wire」，可用：'
        '${CastEmotion.values.map((CastEmotion e) => e.wire).join(' / ')}（none = 清掉）',
      ));
}

/// 一章读完：没有标注行的句子补上内置标注的默认（台词 → 不明、待复核，其余 → 旁白），标记
/// 这一章已标注。返回补成不明的句数。
int _finish(TtsCast cast, List<TtsPlanSentence> sentences) {
  final Map<String, TtsCastLine> defaults = ttsCastLinesForChunk(
    TtsCastChunk(
      sentences: sentences,
      before: const <TtsPlanSentence>[],
      after: const <TtsPlanSentence>[],
      dialogue: ttsCastDialogueFlags(sentences),
    ),
    const <TtsCastLabel>[],
  );
  int unknown = 0;
  defaults.forEach((String id, TtsCastLine line) {
    if (cast.lines.containsKey(id)) return;
    cast.lines[id] = line;
    if (line.speaker == kTtsUnknown) unknown++;
  });
  cast.annotatedSections = <int>{
    ...cast.annotatedSections,
    sentences.first.section,
  };
  return unknown;
}

/// 列举名字 / 行 id 的报错写法。
String ttsCastSome(List<String> items) => items.length <= 10
    ? items.join('、')
    : '${items.take(10).join('、')} 等 ${items.length} 个';

/// 有声书的一条字幕，给「没对上正文的字幕是谁说的」用（`tts.studio.cast.cues`）。
class TtsCueRow {
  TtsCueRow(this.cue, {required this.section})
    : at = SubtitleRematchCodec.tryDecode(cue.textFragmentId),
      key = ttsCueKey(cue.audioFileIndex, cue.startMs, cue.text);

  final AudioCue cue;

  /// 对上的正文区间；null = 没对上。
  final SubtitleRematchFragment? at;

  /// 选角表里的键（带原文，不给外部）。
  final String key;

  /// 在哪一章：没对上的跟着前一条对上的，一条都没有时为 null。
  final int? section;

  /// 给外部的编号：不带文字，换过的词不会从这里露出去。
  String get id => '${cue.audioFileIndex}:${cue.startMs}:${cue.sentenceIndex}';
}

/// [cues] 按播放顺序排好（文件 → 开始时间）。
List<TtsCueRow> ttsCueRows(Iterable<AudioCue> cues) {
  final List<AudioCue> sorted = cues.toList()
    ..sort((AudioCue a, AudioCue b) {
      for (final int c in <int>[
        a.audioFileIndex.compareTo(b.audioFileIndex),
        a.startMs.compareTo(b.startMs),
      ]) {
        if (c != 0) return c;
      }
      return a.sentenceIndex.compareTo(b.sentenceIndex);
    });
  int? section;
  return <TtsCueRow>[
    for (final AudioCue cue in sorted)
      TtsCueRow(
        cue,
        section: section =
            SubtitleRematchCodec.tryDecode(cue.textFragmentId)?.sectionIndex ??
            section,
      ),
  ];
}

/// 一条字幕的新说话人；[speaker] 为 null = 清掉。
class TtsCueSpeakerEdit {
  const TtsCueSpeakerEdit({
    required this.cue,
    required this.rev,
    required this.speaker,
    this.emotion,
    this.keepEmotion = true,
  });

  final String cue;
  final String rev;
  final String? speaker;
  final CastEmotion? emotion;

  /// 没给 emotion：留着原来的。
  final bool keepEmotion;
}

/// 把 [edits] 写进 [view] 的选角表（锁内的最新态，原地改）。没有的字幕、认不出的说话人整批拒绝；读取之后变了的、对上了
/// 正文的（该按正文那一句改）逐条退回，其余照写。返回写了几条与退回的。
({int written, List<Map<String, Object?>> rejected}) applyTtsCueSpeakers(
  TtsCastView view,
  List<TtsCueRow> rows,
  List<TtsCueSpeakerEdit> edits, {
  required Set<String> newCharacters,
  required String newCharacterHint,
}) {
  final Map<String, TtsCueRow> byId = <String, TtsCueRow>{
    for (final TtsCueRow r in rows) r.id: r,
  };
  final List<String> missing = <String>[
    for (final TtsCueSpeakerEdit e in edits)
      if (!byId.containsKey(e.cue)) e.cue,
  ];
  if (missing.isNotEmpty) {
    throw CtlFailure.notFound(
      '没有这些字幕：${ttsCastSome(missing)}（编号见 tts-studio cue-lines）',
    );
  }
  final Set<String> added = <String>{
    for (final String name in newCharacters)
      view.restore(name.trim())! as String,
  };
  final List<String> strangers = <String>[];
  final List<Map<String, Object?>> rejected = <Map<String, Object?>>[];
  final List<(TtsCueRow, String?, CastEmotion?)> accepted =
      <(TtsCueRow, String?, CastEmotion?)>[];
  for (final TtsCueSpeakerEdit e in edits) {
    final TtsCueRow row = byId[e.cue]!;
    final String? given = e.speaker;
    String? speaker;
    if (given != null) {
      final String restored = view.restore(given.trim())! as String;
      speaker =
          view.resolve(given) ?? (added.contains(restored) ? restored : null);
      if (speaker == null) {
        strangers.add(given);
        continue;
      }
    }
    final String? reason = row.at != null
        ? 'aligned'
        : e.rev != view.cueRev(row)
        ? 'changed_since_read'
        : null;
    if (reason != null) {
      rejected.add(<String, Object?>{
        'cue': e.cue,
        'reason': reason,
        'current': view.cueJson(row),
      });
      continue;
    }
    accepted.add((
      row,
      speaker,
      e.keepEmotion ? view.lineOfCue(row)?.emotion : e.emotion,
    ));
  }
  if (strangers.isNotEmpty) {
    throw CtlFailure.badRequest(
      '选角表里没有：${ttsCastSome(strangers)}（见 tts-studio cast）；确实是新角色就在 '
      '$newCharacterHint',
    );
  }
  for (final (TtsCueRow row, String? speaker, CastEmotion? emotion)
      in accepted) {
    view.cast.setCueSpeaker(row.key, speaker, emotion: emotion);
    // 只在字幕上开口的人也要在角色表里，制作台才看得到、能设头像。
    if (speaker != null && added.contains(speaker)) {
      view.cast.mergeRoster(<TtsCastCharacter>[
        TtsCastCharacter(name: speaker),
      ]);
    }
  }
  return (written: accepted.length, rejected: rejected);
}
