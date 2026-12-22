/// 「判定名字指的是谁」（BUG-5271 缺口 2，拍板 gUtVHub80s）：系列用词替换表里同一
/// 写法有几条人名条目（各属不同角色、读法不同）时，逐句判定这个写法在这句里指的是
/// 哪个角色，结果记在行上（[CastNameReferents]），合成时按它挑读法。
///
/// 判据是「这句指的是谁」，不是说话人：旁白与第三者提到谁都有可能，说话人只是线索
/// 之一。所以交给模型看前后文（说话人 + 台词）与角色表来定，纯函数部分（挑要问的行、
/// 拼提示词、校验回复）在这里，小说与漫画共用；调用模型、读写选角表 / 演出稿由应用层
/// 注入。
///
/// 只问有歧义的行（[CastNameAmbiguity.pendingIn]）；回复里的行号必须是问过的行、写法
/// 必须是那一行要判的、角色必须是该写法的候选，否则那一条丢弃。模型拿不准的可以不
/// 答——那一句照旧用不限角色的条目（没有就不替换），不替用户挑一个。
library;

import 'dart:convert';

import 'package:fushi_engine/ai/ai_reply_json.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_name_referents.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

/// 一次请求最多判几行。
const int kCastNameReferentLinesPerRequest = 30;

/// 每个要判的行前后各带几行上下文。
const int kCastNameReferentContextLines = 4;

/// 提示词里一行台词最多留多少字符（长段叙述截断，名字附近的内容优先靠上下文行）。
const int kCastNameReferentMaxLineChars = 400;

/// 一行台词：说话人（[kTtsNarrator] / [kTtsUnknown] / 角色规范名）与文字。
typedef CastNameReferentLine = ({String speaker, String text});

/// 问一次模型，回原文；失败由实现方抛（调用方各自的失败类型，这里不接）。
typedef CastNameReferentAsk =
    Future<String> Function(String system, String user);

/// 回复不是约定的 JSON。
const String kCastNameReferentBadOutput = 'bad_output';

/// 一次判定的结果：[asked] 问了几行、[resolved] 其中几行全部判出来了；[failure] 是
/// 中途停下的脱敏短码（已判出的行照样经 `onResolved` 交出去了）。
typedef CastNameReferentSummary = ({int asked, int resolved, String? failure});

const String kCastNameReferentSystemPrompt = '''
You decide which character a name refers to in lines of a Japanese story (a novel or a manga), for an audiobook's text-to-speech. Several characters share the same written name or nickname but it is read differently for each of them.

You get: the candidate characters of each shared name, a numbered transcript (speaker: text, in story order; "…" marks skipped lines), and the lines to resolve.

Return ONLY one JSON object — no prose, no code fence:
{"refs":[{"line":12,"name":"翼","character":"佐藤翼"}]}

- "line": a line number from [resolve]. "name": the shared name listed for that line, copied exactly. "character": one of that name's candidates, copied exactly.
- Decide who the name refers to in that line from the context: who is speaking, who is spoken to or about, who is present in the scene. The speaker is only a clue: a narrator or a third person can mention anyone, and a speaker who adds an honorific to the name is normally not naming themself.
- If the name refers to none of the candidates, or the context does not settle it, leave that entry out. Never guess.
- Return {"refs":[]} when nothing can be decided.
''';

/// 说话人在提示词里的写法。
String _speakerLabel(String speaker) => switch (speaker) {
  kTtsNarrator => 'narrator',
  kTtsUnknown => 'unknown',
  _ => speaker,
};

/// 把 [targets]（行下标 → 要判的写法）按行序切成一次请求一批。
List<Map<int, Set<String>>> chunkCastNameReferentTargets(
  Map<int, Set<String>> targets,
) {
  final List<int> order = targets.keys.toList()..sort();
  final List<Map<int, Set<String>>> out = <Map<int, Set<String>>>[];
  for (int i = 0; i < order.length; i += kCastNameReferentLinesPerRequest) {
    out.add(<int, Set<String>>{
      for (final int line
          in order.skip(i).take(kCastNameReferentLinesPerRequest))
        line: targets[line]!,
    });
  }
  return out;
}

/// 一批的用户消息。行号 = [lines] 下标 + 1。
String buildCastNameReferentUserPrompt({
  required List<CastNameReferentLine> lines,
  required Map<int, Set<String>> targets,
  required Map<String, List<String>> candidates,
  required Iterable<TtsCastCharacter> roster,
  SettingMap settings = SettingMap.empty,
}) {
  String quoted(String value) => jsonEncode(settings.mask(value));
  final Map<String, TtsCastCharacter> byName = <String, TtsCastCharacter>{
    for (final TtsCastCharacter c in roster) c.name: c,
  };
  final Set<String> names = <String>{
    for (final Set<String> wanted in targets.values) ...wanted,
  };
  final StringBuffer b = StringBuffer();
  b.writeln('[shared names]');
  for (final String name in names) {
    b.writeln('${quoted(name)} may be:');
    for (final String who in candidates[name] ?? const <String>[]) {
      final TtsCastCharacter? c = byName[who];
      final List<String> notes = <String>[
        if (c?.gender case final String g) g,
        if (c?.age case final String a) a,
        if (c != null && c.aliases.isNotEmpty)
          'also called ${c.aliases.map(quoted).join(', ')}',
        if (c?.description case final String d) settings.mask(d),
      ];
      b.writeln(
        '- ${quoted(who)}${notes.isEmpty ? '' : ' (${notes.join('; ')})'}',
      );
    }
  }
  final Set<int> shown = <int>{};
  for (final int line in targets.keys) {
    for (
      int i = line - kCastNameReferentContextLines;
      i <= line + kCastNameReferentContextLines;
      i++
    ) {
      if (i >= 0 && i < lines.length) shown.add(i);
    }
  }
  b.writeln();
  b.writeln('[transcript]');
  int? previous;
  for (final int i in shown.toList()..sort()) {
    if (previous != null && i != previous + 1) b.writeln('…');
    final String text = lines[i].text.replaceAll(RegExp(r'\s+'), ' ').trim();
    b.writeln(
      '${i + 1} ${_speakerLabel(settings.mask(lines[i].speaker))}: '
      '${quoted(text.length > kCastNameReferentMaxLineChars ? '${text.substring(0, kCastNameReferentMaxLineChars)}…' : text)}',
    );
    previous = i;
  }
  b.writeln();
  b.writeln('[resolve]');
  for (final int line in targets.keys.toList()..sort()) {
    b.writeln('${line + 1}: ${targets[line]!.map(quoted).join(', ')}');
  }
  return b.toString();
}

/// 解析回复：不是 `{"refs":[…]}` 返回 null。只收问过的行（行号 1 起）、该行要判的
/// 写法、该写法的候选角色；同一行同一写法答了两次的以第一次为准。返回 行下标 → 指代。
Map<int, CastNameReferents>? parseCastNameReferentReply(
  String reply, {
  required Map<int, Set<String>> targets,
  required Map<String, List<String>> candidates,
  SettingMap settings = SettingMap.empty,
  String maskedSource = '',
}) {
  final Map<String, Object?>? json = decodeAiJsonObject(reply);
  final Object? list;
  try {
    list = settings.restoreJson(
      json?['refs'],
      maskedSource: maskedSource,
      original: true,
    );
  } on FormatException {
    return null;
  }
  if (list is! List) return null;
  final Map<int, Map<String, String>> out = <int, Map<String, String>>{};
  for (final Object? raw in list) {
    if (raw is! Map) continue;
    final Object? number = raw['line'];
    final int? line = switch (number) {
      final int n => n - 1,
      final String s when int.tryParse(s.trim()) != null =>
        int.parse(s.trim()) - 1,
      _ => null,
    };
    final Object? name = raw['name'];
    final Object? who = raw['character'];
    if (line == null || name is! String || who is! String) continue;
    if (!(targets[line]?.contains(name) ?? false)) continue;
    if (!(candidates[name]?.contains(who) ?? false)) continue;
    (out[line] ??= <String, String>{}).putIfAbsent(name, () => who);
  }
  return out;
}

/// 对 [targets] 里的行逐批问模型，每判出一行调一次 [onResolved]（行下标、这次判出的
/// 指代）。[ask] 抛的失败原样往外抛（之前各批的结果已经交出去）；回复不是约定的 JSON
/// 时停下，[CastNameReferentSummary.failure] = [kCastNameReferentBadOutput]。
Future<CastNameReferentSummary> resolveCastNameReferents({
  required List<CastNameReferentLine> lines,
  required Map<int, Set<String>> targets,
  required Map<String, List<String>> candidates,
  required Iterable<TtsCastCharacter> roster,
  required CastNameReferentAsk ask,
  required void Function(int line, CastNameReferents refs) onResolved,
  bool Function()? isCancelled,
  SettingMap settings = SettingMap.empty,
}) async {
  int resolved = 0;
  for (final Map<int, Set<String>> chunk in chunkCastNameReferentTargets(
    targets,
  )) {
    if (isCancelled?.call() ?? false) {
      return (asked: targets.length, resolved: resolved, failure: 'cancelled');
    }
    final String user = buildCastNameReferentUserPrompt(
      settings: settings,
      lines: lines,
      targets: chunk,
      candidates: candidates,
      roster: roster,
    );
    final String reply = await ask(
      settings.isEmpty
          ? kCastNameReferentSystemPrompt
          : '$kCastNameReferentSystemPrompt\n${settings.instruction}',
      user,
    );
    final Map<int, CastNameReferents>? parsed = parseCastNameReferentReply(
      reply,
      settings: settings,
      maskedSource: user,
      targets: chunk,
      candidates: candidates,
    );
    if (parsed == null) {
      return (
        asked: targets.length,
        resolved: resolved,
        failure: kCastNameReferentBadOutput,
      );
    }
    for (final MapEntry<int, CastNameReferents> e in parsed.entries) {
      onResolved(e.key, e.value);
      if (e.value.length == chunk[e.key]!.length) resolved++;
    }
  }
  return (asked: targets.length, resolved: resolved, failure: null);
}
