/// LLM 标注说话人（多声优配音的选角）。
///
/// 两遍（主循环见 `tts_cast_passes.dart`，分块 / 提示词 / 解析 / 角色表操作见
/// `tts_cast_prompt.dart`）：
/// 1. `roster`：逐章逐块抽角色表，每章并完即落盘；
/// 2. `lines`：逐章逐块按角色表归属台词，一章标完并入选角表即落盘。
/// 第一遍先把所有待标的章跑完，第二遍才开始——后面章节才揭晓的名字 / 别名也能
/// 用在前面章节的归属上。中途取消或失败，已落盘的角色表与已标完的章不丢；重跑时
/// 未标完的章会重做第一遍（并入是幂等的：同名补别名 / 空特征，不覆盖已有值）。
///
/// 系列：开标注前把系列里记住的角色并进本书角色表（同一个人在各卷用同一个名字），
/// 结束（含取消 / 失败）后把本书角色表学回系列，下一卷接着用。
///
/// 采样温度：[AiChatClient.complete] 不暴露 temperature（各协议默认值不同，推理
/// 模型还拒收这个字段），这里用服务端默认值；稳定性靠严格 JSON 约束 + 本地校验。
library;

import 'dart:async';

import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

import 'package:fushi/src/media/audiobook/tts/cast/series_cast_resolver.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_ai_editing.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_changes.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_passes.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_prompt.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

export 'package:fushi/src/media/audiobook/tts/studio/tts_cast_passes.dart'
    show
        TtsCastAnnotateFailure,
        kTtsCastFailureOutputLimit,
        kTtsCastPhaseLines,
        kTtsCastPhaseRoster;

/// 单块回复的输出上限：100 句全是台词时约 4k token，给推理模型的思考留余量。
/// 不再调大（gpt-4o-mini 等拒收 >16384）：思考把它用光时由主循环缩块接着问
/// （BUG-5469）。请求等多久不按它推：调用层是流式的，模型在吐字就一直等
/// （BUG-5467、拍板 pr4327-ask1），这里不另给时限。
const int _kAnnotateMaxTokens = 8192;

/// 选角（标注说话人 / 判定人名指代）用的 AI 提供商（[AiFeature.audiobookCast]）；没配为
/// null。小说选角标注与人名指代（`ttsCastNameReferentAsk`）只经这一处取。
AiProviderConfig? resolveTtsCastProvider(AudioProductionHost appModel) =>
    appModel.prefsRepo.aiFeatureAssignments.resolve(
      AiFeature.audiobookCast,
      appModel.prefsRepo.aiProviders,
    );

/// 两遍请 LLM 标注 [sections]（空 = 计划里的全部章）里每句的说话人，并入 [bookKey]
/// 的选角表并落盘；用户手改过的行保留。返回更新后的选角表。
///
/// [onProgress] = 两遍都完成的章数 / 待标章数；[onPhase] = 当前阶段
/// （[kTtsCastPhaseRoster] / [kTtsCastPhaseLines]）内完成的章数 / 待标章数。
///
/// [cancelled] 完成 = 用户取消：在途的那次请求立刻放弃（不等模型把这一块写完——
/// 本地模型一块要几分钟），抛 `cancelled`；已落盘的章不丢。
///
/// [onChanges] = 每次落盘改了选角表的哪些条目（撤销用）。别处要起标注一律经
/// `TtsCastAnnotateTasks`，不直接调这里。
Future<TtsCast> annotateTtsCast({
  required AudioProductionHost appModel,
  required String bookKey,
  required TtsBookPlan plan,
  Set<int> sections = const <int>{},
  bool skipAnnotated = true,
  required void Function(int done, int total) onProgress,
  required Future<void> cancelled,
  void Function(String phase, int done, int total)? onPhase,
  void Function(List<TtsCastChange> changes)? onChanges,
}) async {
  try {
    return await runTtsCastAiEdit(
      bookKey,
      () => _annotateTtsCast(
        appModel: appModel,
        bookKey: bookKey,
        plan: plan,
        sections: sections,
        skipAnnotated: skipAnnotated,
        onProgress: onProgress,
        cancelled: cancelled,
        onPhase: onPhase,
        onChanges: onChanges,
      ),
    );
  } on TtsCastEditBlocked catch (e) {
    throw TtsCastAnnotateFailure(e.code);
  }
}

Future<TtsCast> _annotateTtsCast({
  required AudioProductionHost appModel,
  required String bookKey,
  required TtsBookPlan plan,
  required Set<int> sections,
  required bool skipAnnotated,
  required void Function(int done, int total) onProgress,
  required Future<void> cancelled,
  required void Function(String phase, int done, int total)? onPhase,
  required void Function(List<TtsCastChange> changes)? onChanges,
}) async {
  final AiProviderConfig? provider = resolveTtsCastProvider(appModel);
  if (provider == null) throw const TtsCastAnnotateFailure('no_ai_provider');

  final TtsCastStore store = ttsCastStoreFor(appModel);
  TtsCast cast = await store.load(bookKey);
  final SeriesCastProfile? series = await loadTtsSeriesProfile(
    appModel,
    bookKey,
  );
  cast.series = series?.voices;
  seedTtsRosterFromSeries(cast, series);
  _seedRosterFromLines(cast);

  final Map<int, List<TtsPlanSentence>> bySection =
      <int, List<TtsPlanSentence>>{};
  for (final TtsPlanSentence s in plan.sentences) {
    if (sections.isNotEmpty && !sections.contains(s.section)) continue;
    (bySection[s.section] ??= <TtsPlanSentence>[]).add(s);
  }
  final List<int> todo =
      bySection.keys
          .where(
            (int section) =>
                !skipAnnotated || !cast.annotatedSections.contains(section),
          )
          .toList()
        ..sort();

  final AiChatClient client = AiChatClient(cancelled: cancelled);
  bool isCancelled = false;
  unawaited(cancelled.then<void>((void _) => isCancelled = true));
  Future<TtsCastReply> ask(String system, String user) async {
    try {
      final AiChatCompletion done = await client.completeWithUsage(
        provider: provider,
        messages: <AiChatMessage>[
          AiChatMessage.system(system),
          AiChatMessage.user(user),
        ],
        maxTokens: _kAnnotateMaxTokens,
      );
      return (text: done.text, truncated: done.truncated);
    } on AiChatFailure catch (e) {
      // 正文为空的截断（推理模型的思考把额度用光，BUG-5469）交给主循环缩块重问。
      if (e.message == kAiOutputLimitCode) return (text: '', truncated: true);
      if (e.message == kAiCancelledCode) {
        throw const TtsCastAnnotateFailure('cancelled');
      }
      throw TtsCastAnnotateFailure('ai_failed', e.message);
    }
  }

  try {
    cast = await runTtsCastPasses(
      cast: cast,
      bySection: bySection,
      todo: todo,
      settings: await SettingMap.load(),
      substitutions: series?.substitutions ?? const <CastTextSubstitution>[],
      ask: ask,
      commit: (void Function(TtsCast target) apply) async {
        void edit(TtsCast fresh) {
          seedTtsRosterFromSeries(fresh, series);
          _seedRosterFromLines(fresh);
          apply(fresh);
        }

        List<TtsCastChange> changes = const <TtsCastChange>[];
        final TtsCast updated = await store.update(
          bookKey,
          (TtsCast fresh) => onChanges == null
              ? edit(fresh)
              : changes = recordTtsCastChanges(fresh, edit),
        );
        onChanges?.call(changes);
        updated.series = series?.voices;
        cast = updated;
        return updated;
      },
      onProgress: onProgress,
      isCancelled: () => isCancelled,
      onPhase: onPhase,
    );
  } on TtsCastAnnotateFailure catch (e, stack) {
    // 界面只显示一句话；原因、章与模型原始回复记进错误日志（BUG-5466）。
    if (e.code != 'cancelled') {
      ErrorLogService.instance.log('TtsCast.annotate($bookKey)', e, stack);
    }
    rethrow;
  } finally {
    client.close();
    // 取消 / 失败时已抽到的角色也学回系列（角色表只增不减，并入幂等）。
    // 在最新的系列档案上学（串行读-改-写：同时开着的制作台改的声音不会被这份旧拷贝
    // 覆盖）。
    if (series != null && learnTtsRosterIntoSeries(cast, series)) {
      await seriesCastStoreFor(appModel).update(
        series.seriesKey,
        (SeriesCastProfile fresh) => learnTtsRosterIntoSeries(cast, fresh),
      );
    }
  }
  return cast;
}

/// 旧版选角表（只有逐句标注、没有角色表）或用户手填的新名字：先补进角色表，
/// 否则第二遍只能从角色表里选人，这些名字会被打成「不明」。
void _seedRosterFromLines(TtsCast cast) {
  final TtsCastSpeakerIndex index = TtsCastSpeakerIndex(cast.roster.values);
  cast.mergeRoster(<TtsCastCharacter>[
    for (final ({String speaker, int count}) s in cast.speakers())
      if (s.speaker != kTtsUnknown && index.canonicalOf(s.speaker) == null)
        TtsCastCharacter(name: s.speaker),
  ]);
}
