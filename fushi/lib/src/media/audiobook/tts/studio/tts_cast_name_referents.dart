/// 小说选角表上的「判定名字指的是谁」（见 `cast_name_referent_pass.dart`，BUG-5271
/// 缺口 2）：系列用词替换表里同一写法有几条人名条目（各属不同角色）时，逐章挑出含这类
/// 写法、还没判定的句子问模型，结果记在选角表的行上（`TtsCastLine.nameRefs`），制作时
/// `ttsPlanWithSubstitutions` 按它挑读法。
///
/// [runTtsCastNameReferents] 是纯逻辑（测试用假的 `ask` 驱动）；[ttsCastNameReferentAsk]
/// 解析 AI 提供商并给出问答回调。
library;

import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_name_referent_pass.dart';
import 'package:fushi_engine/tts/cast/cast_name_referents.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_annotator.dart'
    show resolveTtsCastProvider;
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';

/// 单次回复的输出上限（一批最多 [kCastNameReferentLinesPerRequest] 行，每行一个小对象）。
const int _kReferentMaxTokens = 4096;

/// 一章里还要判定的句子：章内句子下标 → 这句里还没有有效指代的写法。手动填写念法的
/// 句子不过替换表，不算。[sentences] 是替换前的计划（念的文字还是原写法）。
Map<int, Set<String>> pendingTtsNameReferents({
  required TtsCast cast,
  required List<TtsPlanSentence> sentences,
  required CastNameAmbiguity ambiguity,
}) {
  if (ambiguity.isEmpty) return const <int, Set<String>>{};
  final Map<int, Set<String>> out = <int, Set<String>>{};
  for (int i = 0; i < sentences.length; i++) {
    final TtsPlanSentence s = sentences[i];
    if (cast.sayFor(s.section, s.matchStart) != null) continue;
    final Set<String> pending = ambiguity.pendingIn(
      s.spokenText,
      cast.nameRefsFor(s.section, s.matchStart),
    );
    if (pending.isNotEmpty) out[i] = pending;
  }
  return out;
}

/// 整本还没判定的句子数（[plan] 是替换前的计划）。[roster] = 系列角色表（指代里记的
/// 名字在系列里改了名时靠它认出现在的条目，也是提示词里候选角色的资料）。
int ttsPendingNameReferentCount({
  required TtsCast cast,
  required TtsBookPlan plan,
  required List<CastTextSubstitution> table,
  required Map<String, TtsCastCharacter> roster,
}) {
  final CastNameAmbiguity ambiguity = CastNameAmbiguity(table, roster: roster);
  return pendingTtsNameReferents(
    cast: cast,
    sentences: plan.sentences,
    ambiguity: ambiguity,
  ).length;
}

/// 逐章判定 [plan]（替换前的计划）里还没判定的句子，判出的指代记进选角表，每章判完
/// 经 [commit] 应用到最新落盘的选角表上（BUG-6321；返回 null = 没存成，接着用手上这份）。
/// 上下文只取本章的句子。[ask] 抛的失败原样往外抛（已判完的章已存盘）。
Future<CastNameReferentSummary> runTtsCastNameReferents({
  required TtsCast cast,
  required TtsBookPlan plan,
  required List<CastTextSubstitution> table,
  required Map<String, TtsCastCharacter> roster,
  required CastNameReferentAsk ask,
  required Future<TtsCast?> Function(void Function(TtsCast target) apply)
  commit,
  bool Function()? isCancelled,
  SettingMap settings = SettingMap.empty,
}) async {
  TtsCast working = cast;
  final CastNameAmbiguity ambiguity = CastNameAmbiguity(table, roster: roster);
  final Map<int, List<TtsPlanSentence>> bySection =
      <int, List<TtsPlanSentence>>{};
  for (final TtsPlanSentence s in plan.sentences) {
    (bySection[s.section] ??= <TtsPlanSentence>[]).add(s);
  }
  int asked = 0;
  int resolved = 0;
  for (final int section in bySection.keys.toList()..sort()) {
    final List<TtsPlanSentence> sentences = bySection[section]!;
    final Map<int, Set<String>> targets = pendingTtsNameReferents(
      cast: working,
      sentences: sentences,
      ambiguity: ambiguity,
    );
    if (targets.isEmpty) continue;
    final Map<int, CastNameReferents> sectionResolved =
        <int, CastNameReferents>{};
    final CastNameReferentSummary done = await resolveCastNameReferents(
      settings: settings,
      lines: <CastNameReferentLine>[
        for (final TtsPlanSentence s in sentences)
          (
            speaker: working.speakerOf(s.section, s.matchStart),
            text: applyCastSubstitutions(s.text, table),
          ),
      ],
      targets: targets,
      candidates: ambiguity.candidates,
      roster: roster.values,
      ask: ask,
      isCancelled: isCancelled,
      onResolved: (int index, CastNameReferents refs) {
        final int matchStart = sentences[index].matchStart;
        working.addLineNameRefs(section, matchStart, refs);
        final CastNameReferents? prev = sectionResolved[matchStart];
        sectionResolved[matchStart] = prev == null
            ? refs
            : <String, String>{...prev, ...refs};
      },
    );
    asked += done.asked;
    resolved += done.resolved;
    if (done.resolved > 0) {
      final TtsCast? updated = await commit((TtsCast fresh) {
        sectionResolved.forEach(
          (int matchStart, CastNameReferents refs) =>
              fresh.addLineNameRefs(section, matchStart, refs),
        );
      });
      if (updated != null) working = updated;
    }
    if (done.failure != null) {
      return (asked: asked, resolved: resolved, failure: done.failure);
    }
  }
  return (asked: asked, resolved: resolved, failure: null);
}

/// 选角用的 AI 提供商上的问答回调；没配提供商返回 null。用完调 `close`。失败抛
/// [AiChatFailure]。
({CastNameReferentAsk ask, void Function() close})? ttsCastNameReferentAsk(
  AudioProductionHost appModel,
) {
  final AiProviderConfig? provider = resolveTtsCastProvider(appModel);
  if (provider == null) return null;
  return castNameReferentAskOn(provider);
}

/// [provider] 上的问答回调（小说与漫画共用）。
({CastNameReferentAsk ask, void Function() close}) castNameReferentAskOn(
  AiProviderConfig provider,
) {
  final AiChatClient client = AiChatClient(feature: AiFeature.audiobookCast);
  return (
    ask: (String system, String user) => client.complete(
      provider: provider,
      messages: <AiChatMessage>[
        AiChatMessage.system(system, cacheable: true),
        AiChatMessage.user(user),
      ],
      maxTokens: _kReferentMaxTokens,
    ),
    close: client.close,
  );
}
