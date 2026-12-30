/// 有声书制作台的应用级装配：任务队列单例 + 制作台与制作流程共用的计划构建。
///
/// 计划必须两边同一口径（同一份 maxLength、同一份发音词典）：校对结果里的句序、
/// 单句重新生成都按计划下标指认句子，口径漂开就指到别的句子上。
library;

import 'dart:io';

import 'package:fushi_audio/fushi_audio.dart' show AudiobookStorage;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_pronunciation.dart';

import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_ai_editing.dart'
    show kTtsCastEditingCode, ttsCastAiEditing;
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart'
    show ttsReplacedAudiobook;
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_runner.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_volume_busy.dart'
    show mangaVolumePackageAdmissionCode;
import 'package:fushi/src/storage/app_storage_areas.dart';

TtsRenderQueue? _queue;

/// 制作队列的准入判据（排新任务与重试都过）：正在导入或导出包的不收，避免和导入落库抢写、
/// 或导出期间改动成品；AI 正在改选角表的不收，制作会照标了一半的分配念
/// （[kTtsCastEditingCode]）。
String? ttsRenderAdmissionCode(String bookKey) =>
    mangaVolumePackageAdmissionCode(bookKey) ??
    (ttsCastAiEditing(bookKey) ? kTtsCastEditingCode : null);

/// 制作任务从「运行中」结束（完成 / 失败 / 取消）时调用一次。根组件启动时由界面层挂上
/// （`registerTtsRenderJobNotices`：失败、或完成但成品里有静音占位时弹提示），本文件
/// 不碰界面；没挂上时什么都不做（测试、无头宿主）。
void Function(AudioProductionHost appModel, TtsRenderJob job)?
ttsRenderJobFinishedHook;

/// 全应用唯一的制作队列（首次取用时从清单恢复并开始处理）。
TtsRenderQueue ttsRenderQueueFor(AudioProductionHost appModel) {
  final TtsRenderQueue? existing = _queue;
  if (existing != null) return existing;
  final TtsRenderQueue queue = TtsRenderQueue(
    store: File(
      AppStorageArea.ttsRenderJobs.pathUnder(appModel.databaseDirectory.path),
    ),
    workRoot: ttsRenderWorkRoot(appModel),
    runner: AppTtsRenderRunner(appModel: appModel),
    admission: ttsRenderAdmissionCode,
    replacedAudiobook: (String bookKey) async => ttsReplacedAudiobook(
      db: appModel.database,
      bookKey: bookKey,
      persistDir: await AudiobookStorage.persistDirOf(bookKey),
    ),
  );
  _queue = queue;
  queue.addListener(_finishedWatcher(appModel, queue));
  queue.load();
  return queue;
}

/// 盯着队列里任务的状态，把「运行中 → 结束」交给 [ttsRenderJobFinishedHook]。从清单
/// 恢复的旧任务（没在本进程里跑过）不算。
void Function() _finishedWatcher(
  AudioProductionHost appModel,
  TtsRenderQueue queue,
) {
  Map<String, TtsRenderJobStatus> last = <String, TtsRenderJobStatus>{};
  return () {
    final Map<String, TtsRenderJobStatus> now = <String, TtsRenderJobStatus>{
      for (final TtsRenderJob job in queue.jobs) job.id: job.status,
    };
    for (final TtsRenderJob job in queue.jobs) {
      if (last[job.id] == TtsRenderJobStatus.running && job.isTerminal) {
        ttsRenderJobFinishedHook?.call(appModel, job);
      }
    }
    last = now;
  };
}

/// 制作任务的工作目录根（每个任务一个子目录，放按章编码的成品与校对产物）。
Directory ttsRenderWorkRoot(AudioProductionHost appModel) => Directory(
  AppStorageArea.ttsRender.pathUnder(appModel.databaseDirectory.path),
);

/// 每本书的选角表（多声优配音）：`<db>/tts_cast/`。
TtsCastStore ttsCastStoreFor(AudioProductionHost appModel) => TtsCastStore(
  Directory(
    EngineStorageArea.ttsCast.pathUnder(appModel.databaseDirectory.path),
  ),
);

/// 书架行 → EPUB（只认 epub 格式且解包目录还在）。
Future<({EpubBookRow row, EpubBook book})?> loadEpubForStudio(
  FushiDatabase db,
  String bookKey,
) async {
  final EpubBookRow? row = await db.getEpubBook(bookKey);
  if (row == null ||
      !BookFormat.parseOrEpub(row.format).supportsAudiobookStudio) {
    return null;
  }
  final String extractDir = rootRegistry.localPathOrEmpty(row.extractDir);
  if (extractDir.isEmpty || !Directory(extractDir).existsSync()) return null;
  final EpubBook book = EpubParser.parseFromExtracted(extractDir);
  return (row: row, book: book);
}

/// 制作用的单句长度上限：固定值，不随声音变。多声优配音时一本书里混用好几种引擎，
/// 分句口径必须与声音无关，选角表与校对结果的句子才指得准；取各引擎上限里最小的
/// 那一档（GPT-SoVITS 120）。
const int kStudioSentenceMaxLength = 120;

/// 制作台与制作流程共用的整书计划。
Future<TtsBookPlan> buildStudioPlan(EpubBook book, TtsServices tts) =>
    buildTtsBookPlan(
      book,
      maxLength: kStudioSentenceMaxLength,
      pronunciation: tts.textRules.load(TtsTextRuleKind.pronunciation),
      preSynthesis: tts.textRules.load(TtsTextRuleKind.preSynthesis),
    );
