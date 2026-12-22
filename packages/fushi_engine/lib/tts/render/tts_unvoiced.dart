/// 制作（小说整本 / 漫画整卷 / 漫画补回）里「没配上音」的句子的**唯一**判据：哪些失败
/// 能占位、什么时候判定某个声音整体不可用而停下整个任务、怎么把失败汇总成「哪个声音、
/// 什么原因、几句」。小说制作（`tts_render_runner.dart`）与漫画生成
/// （`manga_audio_renderer.dart`）都只用这一份，不各自另立阈值。
///
/// - **占位**：只有影响范围是 [TtsFailureScope.line] 的引擎失败（与声音解析失败这类
///   一句级的制作失败）才写静音占位、记账、接着做别的句子（[ttsFailureIsPerLine]）；
///   凭据 / 额度 / 套餐 / 参数配置 / 限流这类任务级失败立刻停下。
/// - **熔断**（[TtsVoiceBreaker]）：同一个声音连续 [kTtsUnvoicedAbortStreak] 句失败、
///   中间这个声音一句都没成功 → 判定它的引擎不可用，停下整个任务。按声音分别计数：
///   一卷里混用好几个引擎时，能用的声音一直成功不会把挂掉的那个的连败清零（真实事故：
///   本机 Irodori 起不来，同卷其它在线声音照常成功，整卷 1300 句里 730 句成了静音，
///   任务却显示完成）。
/// - **汇总**（[ttsUnvoicedCauses]）：按（声音, 失败码）分组计句数，任务结果、制作台、
///   `tts status` 与提示都显示这一份。
library;

import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_types.dart';

/// 同一个声音连续这么多句失败、中间它一句都没成功：判定这个声音的引擎不可用，整个
/// 任务停下（与小说制作原有的熔断线同值）。
const int kTtsUnvoicedAbortStreak = 12;

/// 任务失败码：某个声音连续失败到熔断线（[TtsVoiceBreaker]），任务停下、旧成品照旧。
/// 任务的 `errorDetail` 是这个声音的 id。
const String kTtsVoiceFailingCode = 'voice_failing';

/// 任务失败码：这次要出的句子一句都没配上（[ttsNothingVoiced]，不论几句），或没配上的
/// 比配上的多（[ttsMostlyUnvoiced]）；任务停下、旧成品照旧——没有哪一个声音连败到
/// 熔断线，但换上去的只会是静音。
const String kTtsMostlyUnvoicedCode = 'mostly_unvoiced';

/// 这次要出的句子一句都没配上：[failed] 句没配上、[voiced] 句新配上（沿用旧成品的与
/// 纯标点的停顿都不算配上：前者没经过这次的引擎，后者没有要念的内容）。这时不论几句都
/// 不提交——提交只会拿静音换掉旧音频，一句新的声音都带不来。漫画整卷与小说制作共用。
bool ttsNothingVoiced({required int failed, required int voiced}) =>
    failed > 0 && voiced == 0;

/// 漫画整卷：这次出的句子会不会让「成品大半是静音」（口径同 [ttsNothingVoiced]）——一句
/// 都没配上，或至少 [kTtsUnvoicedAbortStreak] 句没配上且比新配上的多。
bool ttsMostlyUnvoiced({required int failed, required int voiced}) =>
    ttsNothingVoiced(failed: failed, voiced: voiced) ||
    (failed >= kTtsUnvoicedAbortStreak && failed > voiced);

/// 一句合成失败能不能占位（而不是让任务失败）：只认引擎报的、影响范围是
/// [TtsFailureScope.line] 的失败。范围由 [TtsFailureCode.scope] 在每个失败码声明处
/// 逐一决定（取消 / 限流 / 凭据 / 额度 / 套餐 / 参数配置错都是任务级，占位只会把后面
/// 一串句子都变成静音）；其它异常（文件系统、程序错误）也不算。
bool ttsFailureIsPerLine(Object error) =>
    error is TtsFailure && error.code.scope == TtsFailureScope.line;

/// 按声音分别计的熔断：每个声音各自的连败数，这个声音任一句成功就清零它自己的。
class TtsVoiceBreaker {
  TtsVoiceBreaker({this.threshold = kTtsUnvoicedAbortStreak})
    : assert(threshold > 0);

  final int threshold;
  final Map<String, int> _streaks = <String, int>{};

  /// [voice] 当前的连败数。
  int streakOf(String voice) => _streaks[voice] ?? 0;

  void recordSuccess(String voice) => _streaks.remove(voice);

  /// 记 [voice] 失败一句；返回它是不是到了熔断线。
  bool recordFailure(String voice) =>
      (_streaks[voice] = streakOf(voice) + 1) >= threshold;
}

/// 把这次没配上的句子按（声音, 失败码）汇总：句数多的在前，同数按声音、失败码排，
/// 结果稳定可比。[voice] 为 null 的是没有合成声音的句子（有声书片段 / 本地音频）。
List<TtsUnvoicedCause> ttsUnvoicedCauses(
  Iterable<({String? voice, String code})> failures,
) {
  final Map<(String?, String), int> counts = <(String?, String), int>{};
  for (final ({String? voice, String code}) f in failures) {
    final (String?, String) key = (f.voice, f.code);
    counts[key] = (counts[key] ?? 0) + 1;
  }
  final List<TtsUnvoicedCause> out = <TtsUnvoicedCause>[
    for (final MapEntry<(String?, String), int> e in counts.entries)
      TtsUnvoicedCause(voice: e.key.$1, code: e.key.$2, lines: e.value),
  ];
  out.sort((TtsUnvoicedCause a, TtsUnvoicedCause b) {
    final int byLines = b.lines.compareTo(a.lines);
    if (byLines != 0) return byLines;
    final int byVoice = (a.voice ?? '').compareTo(b.voice ?? '');
    return byVoice != 0 ? byVoice : a.code.compareTo(b.code);
  });
  return out;
}

/// 账本里 [lineIds] 这些句子最近一次失败的汇总（[ttsUnvoicedCauses]）：账本里没有记录
/// 的句子记成 `internal`（不该出现，出现了也要让人看见有句子没配上）。
List<TtsUnvoicedCause> ttsLedgerUnvoicedCauses(
  CastVoicingLedger ledger,
  Iterable<String> lineIds,
) => ttsUnvoicedCauses(<({String? voice, String code})>[
  for (final String id in lineIds)
    if (ledger.entries[id]?.lastAttempt case final CastVoicingAttempt a?)
      (voice: a.voice, code: a.code)
    else
      (voice: null, code: 'internal'),
]);
