/// 有声书「下载后自动转录入库」的 app 侧装配：
///
/// - [AppAudiobookTranscriber]：引擎队列的转录端口，接设备端 ASR（与转录弹层
///   同一个服务工厂 `createAsrTranscriptionService`）。缺模型时自动下载——用户
///   已经在下一本几百 MB 的有声书，模型是同一次自动化的必要部分。
/// - [routeTranscribeAudiobookPlan]：导入执行器的 `transcribeAudiobook` 端口。
///   先查有声书素材库（有现成字幕就直接入库，不白跑几个小时转录），配不到
///   再排进转录队列。两条用户开关：总开关「下载后自动转录」（默认开）关掉 =
///   一律不自动转录（不下模型、不跑推理）；总开关开时有正文（包里自带或素材库
///   身份键命中）就转录后对齐，没有正文只能生成独立字幕书、质量差，还要子开关
///   「没有正文也转录」（默认关）打开才排。本机没有 ASR、总开关关、或没有正文
///   且子开关关时以 `audiobookMissingSubtitle` 挡下。
library;

import 'dart:async';

import 'package:fushi/src/media/audiobook/live_transcript.dart';
import 'package:fushi_asr_core/asr_core.dart';
import 'package:fushi_engine/epub/epub_container.dart';
import 'package:fushi_engine/asr/asr_transcript_proofreader.dart'
    show settleAsrTranscript;
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart';
import 'package:fushi_engine/media/audiobook/book_audiobook_pairing.dart'
    show BookAudiobookTranscribeResult;
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart'
    show DiscoveryImportOutcome;
import 'package:fushi_engine/media/discovery/import/discovery_engine_importers.dart'
    show audiobookTitleForAudioPaths, discoveryImportFileName;
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:fushi/src/asr_host/asr_memory_gate.dart'
    show MemoryGatedAsrTranscriptionService;
import 'package:fushi/src/asr_host/asr_model_assets.dart' show AsrPackAsset;
import 'package:fushi/src/model_assets/app_model_assets.dart';
import 'package:fushi/src/media/audiobook/audiobook_material_library.dart';
import 'package:fushi/src/media/audiobook/audiobook_material_service.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// 转录语言：书有正文（EPUB `dc:language`）跟书走；否则用「上次转录语言」偏好；
/// 都认不出时日语（与转录弹层同一条回退链）。
Future<AsrLanguage> resolveAutoTranscribeLanguage({
  required String? contentPath,
  required String preferredTag,
}) async {
  if (contentPath != null && isEpubContainerPath(contentPath)) {
    try {
      final String? language = await runIsolateWithRoots(
        () => EpubParser.readLanguageSync(contentPath),
      );
      final AsrLanguage? fromBook = AsrLanguage.fromBookLanguage(language);
      if (fromBook != null) return fromBook;
    } on Exception catch (e, stack) {
      // 读不到书的语言只是少一个提示，不该挡住转录：按偏好继续，但留日志。
      engineLog.log('resolveAutoTranscribeLanguage', e, stack);
    }
  }
  return AsrLanguage.fromTag(preferredTag) ?? AsrLanguage.japanese;
}

class AppAudiobookTranscriber implements AudiobookTranscriber {
  AppAudiobookTranscriber({
    required AsrTranscriptionService Function() serviceFactory,
    required String Function() preferredLanguageTag,
    AsrAccelerationPreference preference = AsrAccelerationPreference.auto,
    ModelAssetManager? assets,
  }) : _serviceFactory = serviceFactory,
       _preferredLanguageTag = preferredLanguageTag,
       _preference = preference,
       _assets = assets ?? modelAssets;

  final AsrTranscriptionService Function() _serviceFactory;
  final String Function() _preferredLanguageTag;
  final AsrAccelerationPreference _preference;

  /// 模型安装调度（缺省全应用的 `modelAssets`）。
  final ModelAssetManager _assets;

  @override
  Future<String> transcribe(
    AudiobookTranscribeJob job, {
    required void Function(AudiobookTranscribeJobPhase phase, double? progress)
    onProgress,
    required AudiobookTranscribeCancelToken cancel,
  }) async {
    final AsrLanguage language = await resolveAutoTranscribeLanguage(
      contentPath: job.contentPath,
      preferredTag: _preferredLanguageTag(),
    );
    final AsrTranscriptionService service = _serviceFactory();
    // 同一组音频 + 语言之前已经转完（上次入库失败后重试）：直接用。
    final String? finished = await service.finishedSrtPath(
      job.audioPaths,
      language,
    );
    if (finished != null) {
      // 上次改字断在中间的先做完，导入时稿子与逐字时间才对得上。
      await settleAsrTranscript(finished);
      return finished;
    }

    AsrTranscribePlan plan = await service.plan(
      language: language,
      preference: _preference,
    );
    if (!plan.modelReady) {
      // 内存门槛先于下载判（BUG-4372）：这台机器跑不动这个模型时，自动转录
      // 不该先白下几百 MB 再在 start 被拦——直接以同一句说明失败。
      if (service is MemoryGatedAsrTranscriptionService) {
        service.ensureMemoryFor(language, plan.variant);
      }
      await _downloadModel(service, plan, onProgress, cancel);
      if (cancel.isCancelled) throw const AudiobookTranscribeCancelled();
      // 装完重新 plan（同转录弹层 onDone → _refreshPlan）：同一个包可能是设置页
      // 按别的变体在装、本任务挂上去的，start 用的变体以盘上此刻可用的为准，
      // 不沿用下载前那份 plan。
      plan = await service.plan(language: language, preference: _preference);
      if (!plan.modelReady) {
        throw StateError(
          'ASR model for ${language.tag} is still incomplete after download',
        );
      }
    }
    if (cancel.isCancelled) throw const AudiobookTranscribeCancelled();

    // 装模型（建推理会话）单独成一步：大模型在 CPU 上要十几秒，此前算在
    // 「转录中 0%」里看着像卡住。
    onProgress(AudiobookTranscribeJobPhase.loadingModel, null);
    final AsrRunningTranscription running = await service.start(
      audioPaths: job.audioPaths,
      language: language,
      variant: plan.variant,
      preference: _preference,
    );
    final LiveTranscript live = LiveTranscript.local(
      job.audioPaths,
      service,
      language,
    );
    LiveTranscript.jobs[job] = live;
    onProgress(AudiobookTranscribeJobPhase.transcribing, 0);
    cancel.onCancel(running.requestPause);
    AsrTranscribeResult? result;
    try {
      await for (final AsrTranscribeEvent event in running.run()) {
        switch (event) {
          case AsrTranscribeProgressEvent(
            progress: final AsrTranscribeProgress progress,
          ):
            live.update(progress.segmentsDone);
            onProgress(
              AudiobookTranscribeJobPhase.transcribing,
              progress.fraction,
            );
          case AsrTranscribePausedEvent():
            // 只有取消会请求暂停；进度已落在转录服务自己的任务目录里，重试
            // 会从断点接着跑。
            throw const AudiobookTranscribeCancelled();
          case AsrTranscribeFinishedEvent(
            result: final AsrTranscribeResult done,
          ):
            live.finish(done);
            result = done;
        }
      }
    } finally {
      LiveTranscript.jobs[job] = null;
      live.stop();
      await running.dispose();
    }
    final AsrTranscribeResult done =
        result ??
        (throw StateError('ASR transcription ended without a result'));
    if (done.cueCount == 0) {
      // 一句都没识别出来（静音 / 语言选错 / 非人声）：落一本空书只会让用户
      // 以为导入成功了。如实失败。
      throw StateError('ASR recognized no speech (language ${language.tag})');
    }
    return done.srtPath;
  }

  /// 装 [plan] 的模型：经全应用 `modelAssets` 单飞（kZZmXQBv7E）——与设置页 /
  /// 转录弹层下同一个包时挂上去，不另起写者；装完由管理器复核就绪。取消本任务
  /// 只摘监听，已在下的模型照常下完（下次直接可用）。
  Future<void> _downloadModel(
    AsrTranscriptionService service,
    AsrTranscribePlan plan,
    void Function(AudiobookTranscribeJobPhase, double?) onProgress,
    AudiobookTranscribeCancelToken cancel,
  ) async {
    onProgress(AudiobookTranscribeJobPhase.downloadingModel, null);
    final Completer<void> done = Completer<void>();
    final StreamSubscription<ModelAssetProgress> sub = _assets
        .ensure(
          AsrPackAsset.forService(
            service,
            language: plan.language,
            variant: plan.variant,
            preference: _preference,
          ),
        )
        .listen(
          (ModelAssetProgress p) => onProgress(
            AudiobookTranscribeJobPhase.downloadingModel,
            p.fraction,
          ),
          onError: (Object e, StackTrace stack) {
            if (!done.isCompleted) done.completeError(e, stack);
          },
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
          cancelOnError: true,
        );
    cancel.onCancel(() {
      unawaited(sub.cancel());
      if (!done.isCompleted) {
        done.completeError(const AudiobookTranscribeCancelled());
      }
    });
    await done.future;
  }
}

/// 导入执行器 `transcribeAudiobook` 端口的实现（依赖经参数注入，可单测）。
///
/// - [asrSupported]：本机支持设备端 ASR。不支持时一律不排转录。
/// - [autoTranscribe]：总开关 `audiobook_auto_transcribe`（默认开）。关 = 用户
///   拒绝一切自动转录（模型下载、长时间推理），带不带正文都不排。
/// - [transcribeWithoutContent]：子开关 `audiobook_auto_transcribe_without_text`
///   （默认关），只在总开关开时生效，只管「没有正文」这一支——没有 EPUB / 文本
///   时转录只能落成独立字幕书，质量差；带正文的下载转完对齐不受它影响。
/// - [contentAlreadyInLibrary]：正文会不会撞上库里的同名书。撞上就以
///   `audiobookBookAlreadyInLibrary` 挡下（同齐料包的既有口径，UI 告诉用户去
///   那本书里手动导入有声书），而不是先跑几个小时转录再在入库那一步失败。
/// - [matchMaterials]：按音频 + 书名查素材库。
/// - [importNow]：素材库配齐时立刻入库（对齐或独立字幕书）。
/// - [enqueue]：排进转录后入库队列。
Future<DiscoveryImportOutcome> routeTranscribeAudiobookPlan(
  TranscribeAudiobookPlan plan, {
  required bool asrSupported,
  required bool autoTranscribe,
  required bool transcribeWithoutContent,
  required Future<bool> Function(String contentPath) contentAlreadyInLibrary,
  required Future<AudiobookMaterialMatch> Function(
    List<String> audioPaths,
    String title,
  )
  matchMaterials,
  required Future<String?> Function(DiscoveryImportPlan plan) importNow,
  required Future<AudiobookTranscribeJob> Function({
    required List<String> audioPaths,
    String? contentPath,
    required String title,
  })
  enqueue,
}) async {
  final String title = audiobookTitleForAudioPaths(plan.audioPaths);
  final AudiobookMaterialMatch match = await matchMaterials(
    plan.audioPaths,
    title,
  );
  // 正文只认身份键精确命中的：标题猜出来的弱匹配要让用户确认，后台自动链路
  // 没有地方提示「这是猜的」（同 planAudiobookFromMaterials 的纪律）。
  final String? content =
      plan.contentPath ?? (match.contentIsWeakMatch ? null : match.contentPath);
  if (content != null && await contentAlreadyInLibrary(content)) {
    throw DiscoveryImportBlockedException(
      DiscoveryImportBlocker.audiobookBookAlreadyInLibrary,
      discoveryImportFileName(content),
    );
  }
  final String? subtitle = match.subtitleIsWeakMatch
      ? null
      : match.subtitlePath;
  if (subtitle != null) {
    final String? key = await importNow(
      content != null
          ? AlignAudiobookPlan(
              contentPath: content,
              subtitlePath: subtitle,
              audioPaths: plan.audioPaths,
            )
          : SubtitleAudiobookPlan(
              subtitlePath: subtitle,
              audioPaths: plan.audioPaths,
            ),
    );
    return DiscoveryImportOutcome(
      importedCount: key == null ? 0 : 1,
      summary: key,
    );
  }
  // 总开关关 → 一律不转；有正文 → 转完对齐（正常流程）；没有正文 → 只有用户
  // 明确要独立字幕书才转。素材库配齐字幕的立刻入库不跑转录，不受开关影响。
  if (!asrSupported ||
      !autoTranscribe ||
      (content == null && !transcribeWithoutContent)) {
    throw const DiscoveryImportBlockedException(
      DiscoveryImportBlocker.audiobookMissingSubtitle,
    );
  }
  final AudiobookTranscribeJob job = await enqueue(
    audioPaths: plan.audioPaths,
    contentPath: content,
    title: title,
  );
  return DiscoveryImportOutcome(summary: job.title, deferred: true);
}

/// 按音频文件给素材库配字幕/正文（下载任务的 externalId 拿不到时，身份键取
/// 音频文件名里的键，同浏览页「配对」入口的兜底）。素材库没配时返回空匹配。
Future<AudiobookMaterialMatch> matchAudiobookMaterialsForAudio(
  AudiobookMaterialService service,
  List<String> audioPaths,
  String title,
) async {
  final AudiobookMaterialScan scan = await service.scan();
  if (scan.index.isEmpty) return const AudiobookMaterialMatch();
  String? key;
  for (final String path in audioPaths) {
    key = audiobookKeyFromAudioPath(path);
    if (key != null) break;
  }
  return matchAudiobookMaterial(scan.index, key: key, title: title);
}

/// 书架文件夹导入的转录端口实现：把 [audioPaths] 排进转录队列，转完挂到已导入的
/// [bookKey] 上（`targetBookKey`，对齐书的正文）。
///
/// 这组音频已有任务（含已结束的失败 / 取消任务）时不再排：重扫不该把用户取消掉的
/// 几小时转录又排回去，失败的由用户在下载中心重试。
Future<BookAudiobookTranscribeResult> enqueueFolderImportTranscription({
  required AudiobookTranscribeImportQueue queue,
  required String bookKey,
  required List<String> audioPaths,
  required String title,
}) async {
  await queue.load();
  if (queue.findJobForAudio(audioPaths) != null) {
    return BookAudiobookTranscribeResult.alreadyTracked;
  }
  await queue.enqueue(
    audioPaths: audioPaths,
    targetBookKey: bookKey,
    title: title,
  );
  return BookAudiobookTranscribeResult.queued;
}
