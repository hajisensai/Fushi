/// LLM 选角标注的两遍主循环（纯 Dart，不碰网络 / 存储 / 偏好）。
///
/// [annotateTtsCast]（`tts_cast_annotator.dart`）负责解析 AI 提供商、读写选角表与
/// 系列档案，再把「问模型」和「落盘」作为回调交给 [runTtsCastPasses]；两遍的分块、
/// 回复校验与并表都在这里，测试可以用假的 [TtsCastAsk] 端到端驱动。
library;

import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_line_direction.dart'
    show kCastReplyMaxChars;
import 'package:fushi_engine/tts/cast/cast_prompt_roster.dart';
import 'package:fushi_engine/tts/cast/cast_setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_prompt.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';

/// [runTtsCastPasses] 的 `onPhase` 阶段名：第一遍角色表。
const String kTtsCastPhaseRoster = 'roster';

/// [runTtsCastPasses] 的 `onPhase` 阶段名：第二遍逐句归属。
const String kTtsCastPhaseLines = 'lines';

/// 标注失败（[code]：`no_ai_provider` / `ai_failed` / `bad_output` /
/// [kTtsCastFailureOutputLimit] / `cancelled`）。
///
/// `bad_output` 带上模型的原始回复 [reply]：错误日志里要能看到模型到底回了什么，
/// 否则「回复无法理解」无从查起（BUG-5466）。
class TtsCastAnnotateFailure implements Exception {
  const TtsCastAnnotateFailure(this.code, [this.detail, this.reply]);
  final String code;
  final String? detail;
  final String? reply;

  @override
  String toString() {
    final StringBuffer b = StringBuffer('TtsCastAnnotateFailure($code');
    if (detail != null) b.write(': $detail');
    b.write(')');
    if (reply case final String r) {
      final String shown = r.length > _kFailureReplyMaxChars
          ? '${r.substring(0, _kFailureReplyMaxChars)}…'
          : r;
      b.write('\nreply (${r.length} chars):\n$shown');
    }
    return b.toString();
  }
}

/// 块已经缩到 [kTtsCastSplitMinSentences] 句以内，回复仍被截断得一点进展都没有：
/// 模型（多半是推理模型的思考）把整份输出额度用光，块再小也写不出标注
/// （BUG-5469）。界面提示调低推理强度；[TtsCastAnnotateFailure.detail] 记哪一遍、
/// 哪章、几句。
const String kTtsCastFailureOutputLimit = 'output_limit';

/// 错误日志里原始回复最多留多少字符（台词遍一块的回复约 4k token）。
const int _kFailureReplyMaxChars = 20000;

/// 一次问答的回复：[text] 原始回复文本；[truncated] = 输出撞上上限被截断（[text]
/// 只是前半截，可能为空——推理模型把额度全花在思考上）。
typedef TtsCastReply = ({String text, bool truncated});

/// 问一次模型：[system] 系统提示词、[user] 用户提示词。
/// 调用失败由实现方抛 [TtsCastAnnotateFailure]（`ai_failed`）；输出被截断（含正文
/// 为空的截断）不是失败，返回 `truncated: true`，由 [runTtsCastPasses] 接着问。
typedef TtsCastAsk = Future<TtsCastReply> Function(String system, String user);

/// 对 [todo]（升序章号）跑两遍标注，结果并进 [cast]：
/// 1. `roster`：逐章逐块抽角色表，并登记这一章的第一人称叙述者（`TtsCast.pov`），
///    每章并完调一次 [save]；
/// 2. `lines`：逐章逐块按角色表归属台词，一章标完并入 [cast] 后调一次 [save]。
///
/// **一块的回复没写完**——输出撞上限被截断（[TtsCastReply.truncated]）、模型漏了
/// 数组末尾的 `]`、某个元素写坏——是同一类事，统一按「模型实际答到了哪儿」处理
/// （[TtsCastReplyEnd] / [TtsCastParseResult.covered]），已经写完整的元素一律收下，
/// 只把没答到的部分接着问，不整块作废、也不把没答到的行悄悄记成旁白 / 不明：
/// - 第二遍的元素带行号：收下答到的那一段，从下一行起切新的一块接着问（滚动上下
///   文与前文照常接上）；
/// - 第一遍的操作不带位置：收下已完整的操作（并表幂等），同一段正文缩小一半再问，
///   模型看到的是并过的角色表，只需要补剩下的；
/// - 被截断又没法往下走（正文为空 / 一个完整元素都没有；第一遍缩到头仍截断）：
///   把块缩小一半再问，缩到 [kTtsCastSplitMinSentences] 句仍然如此抛
///   [kTtsCastFailureOutputLimit]（BUG-5469）；
/// - 只是少了 `]`、又没被截断：模型已经把话说完，按答完算（BUG-5466）。
/// 因截断缩小的块大小沿用到这次标注结束（[TtsCastWindow]）：同一个模型后面的块
/// 多半照样装不下，不再每块先整块撞一次上限。
///
/// 回复不可用（没被截断却找不到 JSON 数组 / 复读 / 非空数组全废）抛 `bad_output`；
/// 模型回空数组 `[]` 是合法的「本块没有新角色 / 没有说出口的台词」，不算失败（见
/// [ttsRosterReplyFailureReason] / [ttsCastReplyFailureReason]）。接着问不影响进度
/// 计数（按章算）。
///
/// [onProgress] = 两遍都完成的章数 / 待标章数；[onPhase] = 当前阶段
/// （[kTtsCastPhaseRoster] / [kTtsCastPhaseLines]）内完成的章数 / 待标章数。
///
/// 每章做完经 [commit] 存盘：它把本章的改动（第一遍的角色表操作 / 第二遍的归属）应用到
/// **最新落盘**的选角表上并返回合并结果，后面的章接着用它——标注要跑几十分钟，期间用户和
/// 补回写进去的改动不能被开跑时的快照盖掉（BUG-6321）。返回最终的选角表。
Future<TtsCast> runTtsCastPasses({
  required TtsCast cast,
  required Map<int, List<TtsPlanSentence>> bySection,
  required List<int> todo,
  required List<CastTextSubstitution> substitutions,
  SettingMap settings = SettingMap.empty,
  required TtsCastAsk ask,
  required Future<TtsCast> Function(void Function(TtsCast target) apply) commit,
  required void Function(int done, int total) onProgress,
  required bool Function() isCancelled,
  void Function(String phase, int done, int total)? onPhase,
}) async {
  TtsCast working = cast;
  final List<CastTextSubstitution> promptTable = settings.maskingTable(
    substitutions,
  );
  String instructions(String system) =>
      settings.isEmpty ? system : '$system\n${settings.instruction}';

  // 两遍都只返回操作与归属，不能要求模型复述原文。仅接受本次请求出现过的标记，
  // 还原到原角色名后再执行原有别名消歧、声音关联和本地格式校验。
  List<Object?> restore(List<Object?> items, String user) {
    if (settings.isEmpty) return items;
    try {
      final Object? restored = settings.restoreJson(
        items,
        maskedSource: user,
        original: true,
        maxChars: kCastReplyMaxChars,
      );
      if (restored is List<Object?>) return restored;
      throw const FormatException('Expected annotation list');
    } on FormatException {
      throw const TtsCastAnnotateFailure(
        'bad_output',
        'invalid setting placeholder',
      );
    }
  }

  onProgress(0, todo.length);
  // 示例语言跟着正文走（BUG-5466）；惰性取文本，检测只读前两万字。
  final TtsCastScript script = detectTtsCastScript(
    todo.expand(
      (int section) => bySection[section]!.map((TtsPlanSentence s) => s.text),
    ),
  );
  final String rosterSystem = ttsRosterSystemPrompt(script);
  final String linesSystem = ttsCastLinesSystemPrompt(script);

  /// 回复被截断、这块没法往下走：缩一半；已经到下限抛
  /// [kTtsCastFailureOutputLimit]。
  TtsCastWindow halved(
    TtsCastWindow window,
    TtsCastChunk chunk,
    String where,
    TtsCastReply reply,
  ) {
    final int n = chunk.sentences.length;
    if (n <= kTtsCastSplitMinSentences) {
      throw TtsCastAnnotateFailure(
        kTtsCastFailureOutputLimit,
        '$where: $n sentences',
        reply.text.isEmpty ? null : reply.text,
      );
    }
    return window.narrowedTo(chunk, (n + 1) ~/ 2);
  }

  // 第一遍。
  TtsCastWindow rosterWindow = TtsCastWindow.roster;
  onPhase?.call(kTtsCastPhaseRoster, 0, todo.length);
  for (int done = 0; done < todo.length; done++) {
    final int section = todo[done];
    final List<TtsPlanSentence> sentences = bySection[section]!;
    final List<bool> flags = ttsCastDialogueFlags(sentences);
    final String where = 'roster, section $section';
    // 这一章的叙述者由这一遍重新登记（重标时不留上一次的）。
    working.clearNarrators(section);
    final List<TtsRosterOp> sectionOps = <TtsRosterOp>[];
    // 只对当前这段正文生效的缩小（回复写坏、不是截断）：不带到后面的块。
    TtsCastWindow? retry;
    for (int pos = 0; pos < sentences.length;) {
      if (isCancelled()) throw const TtsCastAnnotateFailure('cancelled');
      final TtsCastWindow window = retry ?? rosterWindow;
      final TtsCastChunk chunk = ttsCastChunkAt(
        sentences,
        flags,
        pos,
        window: window,
        contextSentences: 0,
      );
      // 每次问都用最新角色表（缩小重问时看得到刚登记的人）。
      final List<TtsCastCharacter> roster = _orderedRoster(working);
      final CastPromptRoster promptRoster = CastPromptRoster(
        roster: roster,
        settings: settings,
        substitutions: promptTable,
      );
      final String user = buildTtsRosterUserPrompt(
        chunk,
        roster: roster,
        promptRoster: promptRoster,
        substitutions: promptTable,
      );
      settings.counts(user);
      final TtsCastReply reply = await ask(instructions(rosterSystem), user);
      final TtsRosterParseResult? parsed = parseTtsRosterReply(
        reply.text,
        promptRoster: promptRoster,
        restoreItems: (List<Object?> items) => restore(items, user),
      );
      if (parsed == null) {
        if (!reply.truncated) {
          throw TtsCastAnnotateFailure(
            'bad_output',
            '$where: ${ttsRosterReplyFailureReason(null)}',
            reply.text,
          );
        }
        rosterWindow = halved(window, chunk, where, reply);
        retry = null;
        continue;
      }
      final String? failure = ttsRosterReplyFailureReason(parsed);
      if (failure != null) {
        throw TtsCastAnnotateFailure(
          'bad_output',
          '$where: $failure',
          reply.text,
        );
      }
      applyTtsRosterOps(working, parsed.ops, section: section);
      sectionOps.addAll(parsed.ops);
      if (_replyComplete(parsed.end, reply)) {
        pos += chunk.sentences.length;
        retry = null;
        continue;
      }
      // 没写完：操作不带位置，不知道模型读到了正文哪儿——同一段缩小再问。
      if (reply.truncated) {
        rosterWindow = halved(window, chunk, where, reply);
        retry = null;
      } else if (chunk.sentences.length > kTtsCastSplitMinSentences) {
        retry = window.narrowedTo(chunk, (chunk.sentences.length + 1) ~/ 2);
      } else {
        // 没被截断、只是某个元素写坏，块也缩到头了：完整的操作已经并进表，再问
        // 同样的几句拿不到更多，往下走。
        pos += chunk.sentences.length;
        retry = null;
      }
    }
    working = await commit((TtsCast fresh) {
      fresh.clearNarrators(section);
      applyTtsRosterOps(fresh, sectionOps, section: section);
    });
    onPhase?.call(kTtsCastPhaseRoster, done + 1, todo.length);
  }

  // 第二遍。
  TtsCastWindow linesWindow = TtsCastWindow.lines;
  onPhase?.call(kTtsCastPhaseLines, 0, todo.length);
  for (int done = 0; done < todo.length; done++) {
    final int section = todo[done];
    final List<TtsPlanSentence> sentences = bySection[section]!;
    final List<bool> flags = ttsCastDialogueFlags(sentences);
    final String where = 'lines, section $section';
    final List<TtsCastCharacter> roster = _orderedRoster(working);
    // 自称按章解析：索引带上这一章的第一人称叙述者。
    final TtsCastSpeakerIndex index = TtsCastSpeakerIndex(
      roster,
      narrators: working.narratorsOf(section),
    );
    final CastPromptRoster promptRoster = CastPromptRoster(
      roster: roster,
      settings: settings,
      substitutions: promptTable,
    );
    final Map<String, TtsCastLine> annotated = <String, TtsCastLine>{};
    // 滚动上下文：前面最后几句已归属的台词。接着问时与不中断时模型在同一份编号
    // 列表里看到的一致。
    List<TtsCastRecentLine> recent = const <TtsCastRecentLine>[];
    for (int pos = 0; pos < sentences.length;) {
      if (isCancelled()) throw const TtsCastAnnotateFailure('cancelled');
      final TtsCastChunk chunk = ttsCastChunkAt(
        sentences,
        flags,
        pos,
        window: linesWindow,
      );
      final String user = buildTtsCastLinesUserPrompt(
        chunk,
        roster: roster,
        promptRoster: promptRoster,
        recent: recent,
        narrators: index.narrators,
        substitutions: promptTable,
      );
      settings.counts(user);
      final TtsCastReply reply = await ask(instructions(linesSystem), user);
      final TtsCastParseResult? parsed = parseTtsCastReply(
        reply.text,
        chunk.sentences.length,
        speakers: index,
        promptRoster: promptRoster,
        restoreItems: (List<Object?> items) => restore(items, user),
      );
      if (parsed == null) {
        if (!reply.truncated) {
          throw TtsCastAnnotateFailure(
            'bad_output',
            '$where: ${ttsCastReplyFailureReason(null)}',
            reply.text,
          );
        }
        linesWindow = halved(linesWindow, chunk, where, reply);
        continue;
      }
      final String? failure = ttsCastReplyFailureReason(parsed);
      if (failure != null) {
        throw TtsCastAnnotateFailure(
          'bad_output',
          '$where: $failure',
          reply.text,
        );
      }
      final bool complete = _replyComplete(parsed.end, reply);
      // 没写完时至少答到了一行：一个完整元素都没有的回复解析不出数组（上面按截断
      // 缩块或报 bad_output），有元素却没一个合格编号的报 no usable entries。
      assert(complete || parsed.covered > 0);
      // 答完了整块都算数；没写完只认模型按顺序答到的那一段（块的前 covered
      // 行），其余接着问。
      final TtsCastChunk answered = complete
          ? chunk
          : ttsCastChunkAt(
              sentences,
              flags,
              pos,
              window: TtsCastWindow(
                maxSentences: parsed.covered,
                maxChars: 1 << 30,
              ),
            );
      final int n = answered.sentences.length;
      annotated.addAll(
        ttsCastLinesForChunk(answered, <TtsCastLabel>[
          for (final TtsCastLabel l in parsed.labels)
            if (l.index <= n) l,
        ]),
      );
      recent = _carryRecent(recent, ttsCastRecentDialogue(answered, annotated));
      pos += n;
      if (!complete && reply.truncated) {
        // 输出额度只装得下这么多行的回复：后面的块别再整块去撞上限。答到的行数
        // 可能恰好很少（这一块思考得久），所以不低于半块。
        final int half = (chunk.sentences.length + 1) ~/ 2;
        linesWindow = linesWindow.narrowedTo(chunk, n > half ? n : half);
      }
    }
    working = await commit(
      (TtsCast fresh) => fresh.mergeLlm(section, annotated),
    );
    onPhase?.call(kTtsCastPhaseLines, done + 1, todo.length);
    onProgress(done + 1, todo.length);
  }
  return working;
}

/// 这一块的回复算不算答完：数组闭合了；或只是少了 `]`、输出又没被截断（模型自己
/// 停的笔，话已说完）。被截断的、停在半个元素上的都不算。
bool _replyComplete(TtsCastReplyEnd end, TtsCastReply reply) => switch (end) {
  TtsCastReplyEnd.closed => true,
  TtsCastReplyEnd.unterminated => !reply.truncated,
  TtsCastReplyEnd.cut => false,
};

/// 接续滚动上下文：[before] 后面接上 [fresh]，只留最后 [kTtsCastRecentDialogue] 句。
List<TtsCastRecentLine> _carryRecent(
  List<TtsCastRecentLine> before,
  List<TtsCastRecentLine> fresh,
) {
  final List<TtsCastRecentLine> all = <TtsCastRecentLine>[...before, ...fresh];
  return all.length <= kTtsCastRecentDialogue
      ? all
      : all.sublist(all.length - kTtsCastRecentDialogue);
}

/// 角色表按台词数降序（提示词截断时留下戏份多的），没台词的按原顺序排在后面。
List<TtsCastCharacter> _orderedRoster(TtsCast cast) {
  final Map<String, int> counts = <String, int>{
    for (final ({String speaker, int count}) s in cast.speakers())
      s.speaker: s.count,
  };
  final List<TtsCastCharacter> list = cast.roster.values.toList();
  final Map<String, int> order = <String, int>{
    for (int i = 0; i < list.length; i++) list[i].name: i,
  };
  return list..sort((TtsCastCharacter a, TtsCastCharacter b) {
    final int byCount = (counts[b.name] ?? 0).compareTo(counts[a.name] ?? 0);
    return byCount != 0 ? byCount : order[a.name]!.compareTo(order[b.name]!);
  });
}
