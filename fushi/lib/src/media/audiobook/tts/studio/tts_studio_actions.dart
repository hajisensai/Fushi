/// 有声书制作台（小说）的非界面动作：章节清单、默认声音、声音可用性、制作参数的
/// 沿用规则、发起制作。制作台页面与操作目录（`tts.studio.*`，
/// `fushi/lib/src/ops/ctl_tts_studio_routes.dart`）共用这一份——判据只写在这里，
/// 两边不各写一套。
///
/// 与设计系统无关：这里没有任何组件，只有数据与校验。
library;

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_pause.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart'
    show TtsChapterManifest;
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_voices.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 计划里的一章（只列有句子的章）。
class TtsStudioChapter {
  const TtsStudioChapter({
    required this.section,
    required this.label,
    required this.sentences,
    required this.chars,
  });

  /// EPUB spine 下标（制作任务的 `sections` 用它）。
  final int section;

  /// 目录里的章名；目录没有这一章时是「第 N 章」。
  final String label;

  /// 句数 / 字数（计划里的句子，与制作的分句同一口径）。
  final int sentences;
  final int chars;
}

/// 计划 → 章节清单（按 spine 顺序；目录里的章名优先）。
List<TtsStudioChapter> ttsStudioChapters(EpubBook book, TtsBookPlan plan) {
  final Map<int, String> tocLabels = <int, String>{};
  void walk(List<EpubTocItem> items) {
    for (final EpubTocItem item in items) {
      final int index = book.chapterIndexForHref(item.href);
      final String label = item.label.trim();
      if (index >= 0 && label.isNotEmpty) {
        tocLabels.putIfAbsent(index, () => label);
      }
      walk(item.children);
    }
  }

  walk(book.toc);
  final Map<int, ({String label, int sentences, int chars})> bySection =
      <int, ({String label, int sentences, int chars})>{};
  for (final TtsPlanSentence s in plan.sentences) {
    final ({String label, int sentences, int chars}) current =
        bySection[s.section] ??
        (
          label:
              tocLabels[s.section] ?? t.auto_chapter(n: bySection.length + 1),
          sentences: 0,
          chars: 0,
        );
    bySection[s.section] = (
      label: current.label,
      sentences: current.sentences + 1,
      chars: current.chars + s.text.length,
    );
  }
  return <TtsStudioChapter>[
    for (final MapEntry<int, ({String label, int sentences, int chars})> e
        in bySection.entries)
      TtsStudioChapter(
        section: e.key,
        label: e.value.label,
        sentences: e.value.sentences,
        chars: e.value.chars,
      ),
  ]..sort(
    (TtsStudioChapter a, TtsStudioChapter b) => a.section.compareTo(b.section),
  );
}

/// 制作任务与界面显示的书名：书架上的书名，没有就用 EPUB 里的。
String ttsStudioBookTitle(EpubBookRow row, EpubBook book) =>
    row.title.isEmpty ? book.title : row.title;

/// 一本书在制作台里的样子：书架行、解析出的 EPUB、制作计划与章节清单。
class TtsStudioBook {
  const TtsStudioBook({
    required this.row,
    required this.book,
    required this.plan,
    required this.chapters,
  });

  final EpubBookRow row;
  final EpubBook book;
  final TtsBookPlan plan;
  final List<TtsStudioChapter> chapters;

  String get title => ttsStudioBookTitle(row, book);
}

/// 读一本书并建制作计划（与制作台、制作流程同一个 [buildStudioPlan]）。不是 EPUB
/// 或解包目录不在时为 null（与 [loadEpubForStudio] 同一判据）。
Future<TtsStudioBook?> loadTtsStudioBook(
  AudioProductionHost host,
  TtsServices tts,
  String bookKey,
) async {
  final ({EpubBookRow row, EpubBook book})? loaded = await loadEpubForStudio(
    host.database,
    bookKey,
  );
  if (loaded == null) return null;
  final TtsBookPlan plan = await buildStudioPlan(loaded.book, tts);
  return TtsStudioBook(
    row: loaded.row,
    book: loaded.book,
    plan: plan,
    chapters: ttsStudioChapters(loaded.book, plan),
  );
}

/// 这本书现有的有声书（制作台页面与 `tts.studio.*` 操作同一个判据）：没有 / 制作
/// 出来的（按章认，这次制作只换选中的章，其余保留）/ 导入的（这次制作整组替换它，
/// 要用户确认）。身份按 I1 单一登记 [AudiobookRepository.registrationForBook]（见
/// [readTtsExistingAudiobook]）。
///
/// 持久目录只取路径不建（[AudiobookStorage.persistDirOf]）：空目录会被对账当成未登记
/// 的孤儿（BUG-5825）。读不出来时按「导入的」处理：制作会整组替换，界面与操作照实
/// 提示替换，不让用户以为别的章会保留。
Future<TtsExistingAudiobook> readTtsStudioExistingAudiobook(
  FushiDatabase db,
  String bookKey,
) async {
  try {
    return await readTtsExistingAudiobook(
      db: db,
      bookKey: bookKey,
      persistDir: await AudiobookStorage.persistDirOf(bookKey),
    );
  } catch (e, stack) {
    ErrorLogService.instance.log('TtsStudio.readExisting', e, stack);
    return const TtsExistingAudiobook.imported();
  }
}

/// 这本书上一次制作用的默认声音：先看任务记录 [job]，没有（任务已清掉、成品是从别的设备
/// 装来的）就看现有成品 [existing] 里最后一章的清单；都没有为 null。
String? ttsStudioLastPresetId(
  TtsRenderJob? job,
  TtsExistingAudiobook existing,
) =>
    job?.presetId ??
    existing.chapters
        .map((TtsStoredChapter c) => c.manifest.presetId)
        .nonNulls
        .lastOrNull;

/// 制作台选中的声音：[preferredPresetId]（打开制作台时 = 这本书上一次任务的声音；
/// 之后 = 当前选中的）→ 当前朗读声音 → 清单里第一个；不在 [presets] 里的跳过。
/// 清单为空时为 null。
String? ttsStudioDefaultPresetId({
  required List<TtsVoicePreset> presets,
  String? preferredPresetId,
  String? activePresetId,
}) {
  bool listed(String? id) =>
      id != null && presets.any((TtsVoicePreset p) => p.id == id);
  if (listed(preferredPresetId)) return preferredPresetId;
  if (listed(activePresetId)) return activePresetId;
  return presets.isEmpty ? null : presets.first.id;
}

/// 制作页（有声书制作台 / 漫画有声）开着期间选中的默认声音。声音清单会在别处变（删除、
/// 撤销、CLI）：选中的被删时先用回落的那个，原来的放回来就换回去；期间用户另选过
/// （[pick]）就以新选的为准。
class TtsStudioVoiceSelection {
  TtsStudioVoiceSelection({
    required List<TtsVoicePreset> presets,
    required String? preferredPresetId,
    required String? activePresetId,
  }) : _id = ttsStudioDefaultPresetId(
         presets: presets,
         preferredPresetId: preferredPresetId,
         activePresetId: activePresetId,
       ) {
    _wanted = _id;
  }

  String? _id;
  String? _wanted;

  /// 现在用的声音；null = 一个声音都没有。
  String? get id => _id;

  /// 用户选了 [id]。
  void pick(String id) => _id = _wanted = id;

  /// 清单变成 [presets] 之后重新落定，返回 [id] 变没变。
  bool resolve({
    required List<TtsVoicePreset> presets,
    required String? activePresetId,
  }) {
    final String? before = _id;
    _id = ttsStudioDefaultPresetId(
      presets: presets,
      preferredPresetId: presets.any((TtsVoicePreset p) => p.id == _wanted)
          ? _wanted
          : before,
      activePresetId: activePresetId,
    );
    _wanted ??= _id;
    return _id != before;
  }
}

/// 一次制作会用到的声音 id：默认声音 + 选角表（角色、单句）+ 系列声音指派。
Set<String> ttsStudioRenderVoiceIds({
  required String? defaultPresetId,
  required TtsCast cast,
  required SeriesCastProfile? series,
}) => <String>{
  ?defaultPresetId,
  ...cast.voices.values,
  for (final TtsCastLine line in cast.lines.values) ?line.voice,
  ...?series?.voices.byCharacter.values,
  ?series?.voices.narrationVoice,
  ?series?.voices.defaultVoice,
};

/// [ids] 里走在线服务的声音（按 [presets] 顺序；不在清单里的 id 不算）。
/// [check] 是声音判据（生产里 = [ttsVoiceCheck]）。
List<TtsVoicePreset> ttsStudioOnlineVoices({
  required Set<String> ids,
  required List<TtsVoicePreset> presets,
  required TtsVoiceCheck Function(TtsVoicePreset preset) check,
}) => <TtsVoicePreset>[
  for (final TtsVoicePreset p in presets)
    if (ids.contains(p.id) && check(p).online) p,
];

/// 本机 / 自建声音：不走在线服务的预设（「改用本机声音」的候选）。
List<TtsVoicePreset> ttsStudioLocalVoices({
  required List<TtsVoicePreset> presets,
  required TtsVoiceCheck Function(TtsVoicePreset preset) check,
}) => <TtsVoicePreset>[
  for (final TtsVoicePreset p in presets)
    if (!check(p).online) p,
];

/// 成品选项与在线限流参数。新开制作台沿用这本书上一次任务的选择（[fromLastJob]）。
class TtsStudioRenderOptions {
  const TtsStudioRenderOptions({
    this.pause = TtsPausePreset.standard,
    this.normalizeLoudness = true,
    this.opus = false,
    this.onlineConcurrency,
    this.sentenceGapMs = 0,
    this.rateLimitAction = TtsRateLimitAction.waitRetry,
  });

  /// 上一次任务的选择；没有任务时是默认值。
  factory TtsStudioRenderOptions.fromLastJob(TtsRenderJob? job) => job == null
      ? const TtsStudioRenderOptions()
      : TtsStudioRenderOptions(
          pause: TtsPausePreset.parse(job.pausePreset),
          opus: job.opus,
          normalizeLoudness: job.normalizeLoudness,
          onlineConcurrency: job.onlineConcurrency,
          sentenceGapMs: job.sentenceGapMs,
          rateLimitAction: job.rateLimitAction,
        );

  /// 这本书沿用的选择：有任务记录 [job] 用它；没有就从现有成品 [existing] 的章清单里读
  /// （停顿、响度、编码），这样从别的设备装来的有声书接着改时，没动的章仍是最新的。
  factory TtsStudioRenderOptions.forBook(
    TtsRenderJob? job,
    TtsExistingAudiobook existing,
  ) {
    final TtsChapterManifest? chapter = existing.chapters.lastOrNull?.manifest;
    return job != null || chapter == null
        ? TtsStudioRenderOptions.fromLastJob(job)
        : TtsStudioRenderOptions(
            pause: TtsPausePreset.parse(chapter.pausePreset),
            normalizeLoudness: chapter.loudnorm,
            opus: chapter.opus,
          );
  }

  final TtsPausePreset pause;
  final bool normalizeLoudness;
  final bool opus;

  /// 在线声音同时请求数（[kTtsRenderOnlineConcurrencyChoices] 之一）；null = 声音
  /// 预设自己的并发。
  final int? onlineConcurrency;

  /// 在线声音每句间隔（毫秒，0..[kTtsRenderMaxSentenceGapMs]）。
  final int sentenceGapMs;
  final TtsRateLimitAction rateLimitAction;
}

/// 发起制作被拒（校验没过）。[code] 是稳定码，[detail] 给人看的补充（可空）。
class TtsStudioStartRejected implements Exception {
  const TtsStudioStartRejected(this.code, [this.detail]);

  /// - `busy`：这本书已有排队 / 在跑的任务；
  /// - `empty_book`：计划里没有句子；
  /// - `no_chapters`：一章都没选；
  /// - `unknown_chapters`：选了计划里没有的章（[detail] 列出来）；
  /// - `voice_unavailable` / `voice_incomplete`：声音不能用（判据 [TtsVoiceCheck]，
  ///   与制作流程同一套失败码）；
  /// - `bad_options`：限流参数越界；
  /// - `rejected`：队列的准入判据拒收（[TtsRenderRejected]）。
  final String code;
  final String? detail;

  @override
  String toString() =>
      'TtsStudioStartRejected($code${detail == null ? '' : ': $detail'})';
}

/// 发起制作：制作台的「开始」与操作 `tts.studio.render` 共用的唯一入口。
///
/// [chapters] 是这本书计划里的章（[ttsStudioChapters]），[selected] 是要做的章
/// （spine 下标）；全选时任务记成「全书」（`sections` 为空）。[verify] 只在本机能跑
/// 语音识别（[verifySupported]）时生效。已有有声书时的确认由调用方在调用前完成
/// （界面弹框；操作是不可逆操作，先出确认）。
Future<TtsRenderJob> enqueueTtsStudioRender({
  required TtsRenderQueue queue,
  required String bookKey,
  required String title,
  required TtsVoiceCheck voice,
  required List<TtsStudioChapter> chapters,
  required Set<int> selected,
  required bool verify,
  required bool verifySupported,
  required TtsStudioRenderOptions options,
}) async {
  await queue.load();
  final TtsRenderJob? last = queue.latestFor(bookKey);
  if (last != null && !last.isTerminal) {
    throw TtsStudioStartRejected('busy', last.id);
  }
  if (chapters.isEmpty) throw const TtsStudioStartRejected('empty_book');
  if (selected.isEmpty) throw const TtsStudioStartRejected('no_chapters');
  final Set<int> known = <int>{
    for (final TtsStudioChapter c in chapters) c.section,
  };
  final List<int> unknown = selected.difference(known).toList()..sort();
  if (unknown.isNotEmpty) {
    throw TtsStudioStartRejected('unknown_chapters', unknown.join(','));
  }
  if (voice.failureCode case final String code) {
    throw TtsStudioStartRejected(
      code,
      code == 'voice_incomplete'
          ? voice.problems.join(', ')
          : voice.preset.providerId,
    );
  }
  final int? concurrency = options.onlineConcurrency;
  if (concurrency != null &&
      !kTtsRenderOnlineConcurrencyChoices.contains(concurrency)) {
    throw TtsStudioStartRejected(
      'bad_options',
      'onlineConcurrency must be one of '
          '${kTtsRenderOnlineConcurrencyChoices.join('/')}',
    );
  }
  if (options.sentenceGapMs < 0 ||
      options.sentenceGapMs > kTtsRenderMaxSentenceGapMs) {
    throw const TtsStudioStartRejected(
      'bad_options',
      'sentenceGapMs must be 0..$kTtsRenderMaxSentenceGapMs',
    );
  }
  final bool all = selected.length == known.length;
  try {
    return await queue.enqueue(
      bookKey: bookKey,
      title: title,
      presetId: voice.preset.id,
      sections: all ? const <int>[] : (selected.toList()..sort()),
      verify: verify && verifySupported,
      pausePreset: options.pause.name,
      opus: options.opus,
      normalizeLoudness: options.normalizeLoudness,
      onlineConcurrency: options.onlineConcurrency,
      sentenceGapMs: options.sentenceGapMs,
      rateLimitAction: options.rateLimitAction,
    );
  } on TtsRenderRejected catch (e) {
    throw TtsStudioStartRejected('rejected', e.reason);
  }
}
