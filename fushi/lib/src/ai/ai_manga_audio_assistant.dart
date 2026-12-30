/// 漫画演出标注（[AiFeature.mangaAudio]，设计 §4）的应用层：解析提供商、读卷（本地
/// `manga.json` + 页图）、缩图、落盘，流程本身在引擎层 `MangaAnnotateRunner`。
///
/// - 未解析到可用提供商不发任何请求（[MangaAudioAnnotateError] `no_ai_provider`）。
/// - 请求走 [AiChatClient.complete]：共享限频器、临时性失败指数退避、错误脱敏成短码。
/// - 回复落地前过引擎层本地校验；不合格的行丢弃并记进失败账本供复核界面列出。
/// - 页图上传前的同意与预估请求数在界面层（`manga_audio_annotate_flow.dart`）。
/// - 按系列：角色表从系列档案起步，每卷标完学回系列（[SeriesCastProfile.learnRoster]），
///   下一卷带着上一卷认出的人继续；按系列跑（`TtsSeriesRun`）按系列成员顺序逐卷跑。
/// - 会话只管一卷一次的读写；后台跑、取消、观察进度在进程级任务表
///   `MangaAnnotateTasks`（`manga_audio_annotate_tasks.dart`），页面只是观察者。
///
/// 只支持本地卷（整卷一个目录、一份 `manga.json`）；在线作品按章下载、每章一份
/// OCR，没有「一卷」的页序，本期不做（[MangaAudioAnnotateError] `online_unsupported`）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/web_search.dart';
import 'package:fushi_engine/foundation/private_fingerprint.dart';
import 'package:fushi_engine/media/image_kernels.dart'
    show FittedJpeg, fitImageLongEdgeAsJpeg;
import 'package:fushi_engine/media/manga/manga_json_document.dart'
    show mangaPageRevision;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_exchange.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_ledger.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_runner.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_retired.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_unscripted.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_validate.dart';
import 'package:fushi_engine/tts/manga_audio/manga_name_readings.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:crypto/crypto.dart' show sha1;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/manga/audio/manga_audio_write_gate.dart';
import 'package:fushi/src/media/audiobook/tts/cast/series_cast_resolver.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_stores.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_substitution_image.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';

/// 单页回复的输出上限：一页几十句全是台词约 2k token，给推理模型的思考留余量。
const int _kAnnotateMaxTokens = 8192;

/// 页图 JPEG 质量（缩到 [kMangaAnnotateImageMaxSide] 之后）。
const int _kAnnotateJpegQuality = 85;

/// 标注没法开始（[code]：`no_ai_provider` / `not_found` / `online_unsupported` /
/// `no_ocr` / `unreadable` / [kMangaAudioPagesUpdating]）。
class MangaAudioAnnotateError implements Exception {
  const MangaAudioAnnotateError(this.code);
  final String code;

  @override
  String toString() => 'MangaAudioAnnotateError($code)';
}

/// 用户能选的提供商（配全且启用），按设置里的顺序——「切配置重试」从这里挑。
List<AiProviderConfig> mangaAudioUsableProviders(
  AudioProductionHost appModel,
) => <AiProviderConfig>[
  for (final AiProviderConfig c in appModel.prefsRepo.aiProviders)
    if (c.isUsable) c,
];

/// 本次用哪家：[providerId] 指定（切配置重试）就用它（必须可用）；否则按功能指派。
AiProviderConfig? resolveMangaAudioProvider(
  AudioProductionHost appModel, {
  String? providerId,
}) {
  if (providerId != null) {
    for (final AiProviderConfig c in mangaAudioUsableProviders(appModel)) {
      if (c.id == providerId) return c;
    }
    return null;
  }
  return appModel.prefsRepo.aiFeatureAssignments.resolve(
    AiFeature.mangaAudio,
    appModel.prefsRepo.aiProviders,
  );
}

/// 一卷本地漫画：书架行、OCR 结果与页图文件（`relativeUrl` → 文件）。
class MangaAnnotateVolume {
  const MangaAnnotateVolume({
    required this.row,
    required this.payload,
    required this.pageFiles,
  });

  final EpubBookRow row;
  final MokuroPayload payload;
  final Map<String, File> pageFiles;

  String get bookKey => row.bookKey;

  /// 本卷 OCR 签名（引擎签名优先，没有时按块内容算：mokuro 导入的卷也能判过期）。
  String get ocrSignature => mangaPayloadOcrSignature(payload);
  bool get hasText =>
      payload.images.any((MokuroImage image) => image.blocks.isNotEmpty);
}

/// 读一卷；不是本地漫画卷 / 没识别过 / 读不出时抛 [MangaAudioAnnotateError]。
Future<MangaAnnotateVolume> loadMangaAnnotateVolume(
  AudioProductionHost appModel,
  String bookKey,
) async {
  final EpubBookRow? row = await appModel.database.getEpubBook(bookKey);
  if (row == null || BookFormat.tryParse(row.format) != BookFormat.manga) {
    throw const MangaAudioAnnotateError('not_found');
  }
  if (OnlineMangaLibraryEntry.tryParse(row.sourceMetadata) != null) {
    throw const MangaAudioAnnotateError('online_unsupported');
  }
  final String jsonPath = p.join(
    rootRegistry.localPathOrEmpty(row.extractDir),
    row.epubPath,
  );
  final String dir = rootRegistry.localPathOrEmpty(row.extractDir);
  final ({MokuroPayload payload, Map<String, String> files})? read =
      await runIsolateWithRoots(() => _readVolume(jsonPath, dir));
  if (read == null) throw const MangaAudioAnnotateError('unreadable');
  final MangaAnnotateVolume volume = MangaAnnotateVolume(
    row: row,
    payload: read.payload,
    pageFiles: <String, File>{
      for (final MapEntry<String, String> e in read.files.entries)
        e.key: File(e.value),
    },
  );
  if (!volume.hasText) throw const MangaAudioAnnotateError('no_ocr');
  return volume;
}

Future<({MokuroPayload payload, Map<String, String> files})?> _readVolume(
  String jsonPath,
  String dir,
) async {
  final File json = File(jsonPath);
  if (!json.existsSync()) return null;
  try {
    final MokuroPayload payload = parseMangaJson(await json.readAsString());
    return (
      payload: payload,
      files: <String, String>{
        for (final MangaOcrPageFile f in enumerateMangaPages(Directory(dir)))
          f.relativeUrl: f.file.path,
      },
    );
  } on FormatException {
    return null;
  }
}

/// 读第 [page] 页并缩到长边 [kMangaAnnotateImageMaxSide] 的 JPEG；本来就不大于它的
/// JPEG / PNG / WebP 原样发，其它格式转 JPEG。命中替换表的页先重绘文字块再发；
/// 读不出或替换失败返回 null（记 `image` 失败），不退回含原词的页图。
Future<AiChatImage?> loadMangaAnnotatePageImage(
  MangaAnnotateVolume volume,
  int page, {
  List<CastTextSubstitution> substitutions = const <CastTextSubstitution>[],
}) async {
  if (page < 0 || page >= volume.payload.images.length) return null;
  final MokuroImage image = volume.payload.images[page];
  final File? file = volume.pageFiles[image.url];
  if (file == null) return null;
  final String path = file.path;
  final ({int width, int height})? target = mangaAnnotateImageTarget(
    image.size.width,
    image.size.height,
  );
  try {
    if (mangaPageHasSubstitutions(image, substitutions)) {
      final Uint8List bytes = await file.readAsBytes();
      final Uint8List? replaced = await prepareMangaSubstitutionImage(
        bytes: bytes,
        page: image,
        substitutions: substitutions,
        quality: _kAnnotateJpegQuality,
      );
      return replaced == null
          ? null
          : AiChatImage(bytes: replaced, mimeType: 'image/jpeg');
    }
    final ({Uint8List bytes, String mime})? out = await runIsolateWithRoots(
      () => _preparePageImage(path, shrink: target != null),
    );
    return out == null
        ? null
        : AiChatImage(bytes: out.bytes, mimeType: out.mime);
  } on FileSystemException {
    return null;
  }
}

/// [path] 能原样发给 AI 的格式；null = 要转 JPEG。
String? _sendableMime(String path) => switch (p.extension(path).toLowerCase()) {
  '.jpg' || '.jpeg' => 'image/jpeg',
  '.png' => 'image/png',
  '.webp' => 'image/webp',
  _ => null,
};

/// 第 [page] 页交给外部 AI 看的图（本机文件）：内容与 [loadMangaAnnotatePageImage] 发给
/// 服务商的逐字节相同——原样发的那些直接给原文件的路径，缩过 / 重绘过的写进 [cache]
/// （文件名是内容摘要，同一内容只有一份）。读不出或替换失败返回 null。
Future<String?> materializeMangaAnnotatePageImage(
  MangaAnnotateVolume volume,
  int page, {
  required Directory cache,
  List<CastTextSubstitution> substitutions = const <CastTextSubstitution>[],
}) async {
  if (page < 0 || page >= volume.payload.images.length) return null;
  final MokuroImage image = volume.payload.images[page];
  final File? file = volume.pageFiles[image.url];
  if (file == null || !await file.exists()) return null;
  if (_sendableMime(file.path) != null &&
      mangaAnnotateImageTarget(image.size.width, image.size.height) == null &&
      !mangaPageHasSubstitutions(image, substitutions)) {
    return p.normalize(p.absolute(file.path));
  }
  final AiChatImage? prepared = await loadMangaAnnotatePageImage(
    volume,
    page,
    substitutions: substitutions,
  );
  if (prepared == null) return null;
  final String extension = switch (prepared.mimeType) {
    'image/png' => 'png',
    'image/webp' => 'webp',
    _ => 'jpg',
  };
  final File out = File(
    p.join(cache.path, '${sha1.convert(prepared.bytes)}.$extension'),
  );
  if (!await out.exists()) {
    await cache.create(recursive: true);
    final File temporary = File('${out.path}.tmp');
    await temporary.writeAsBytes(prepared.bytes, flush: true);
    await temporary.rename(out.path);
  }
  return p.normalize(p.absolute(out.path));
}

({Uint8List bytes, String mime})? _preparePageImage(
  String path, {
  required bool shrink,
}) {
  final Uint8List bytes = File(path).readAsBytesSync();
  final String? mime = _sendableMime(path);
  if (!shrink && mime != null) return (bytes: bytes, mime: mime);
  // 太大，或格式不在三家共同支持的集合里：缩到长边上限的 JPEG。
  final FittedJpeg? fitted = fitImageLongEdgeAsJpeg(
    bytes,
    maxLongEdge: kMangaAnnotateImageMaxSide,
    qualities: const <int>[_kAnnotateJpegQuality],
  );
  return fitted == null ? null : (bytes: fitted.bytes, mime: 'image/jpeg');
}

/// 一卷的标注会话：演出稿、失败账本与系列档案一起读、一起存。
class MangaAudioAnnotateSession {
  MangaAudioAnnotateSession._({
    required this.appModel,
    required this.volume,
    required this.script,
    required this.ledger,
    required this.retired,
    required this.seriesKey,
    required this.series,
  });

  final AudioProductionHost appModel;
  final MangaAnnotateVolume volume;
  final MangaAudioScript script;
  final MangaAnnotationLedger ledger;

  /// 卷就地更新时退下来的旧台词与声音（只读；丢弃走 `discardMangaRetiredPage`）。
  final MangaRetiredContent retired;

  /// 图换过、还没重新标注的页。
  List<int> get pagesAwaitingReannotation =>
      retired.pagesAwaiting(script.annotatedPages);

  /// 所属系列；null = 不属于任何系列（角色表只存在本卷）。
  final String? seriesKey;

  /// 本会话手里的系列档案拷贝（界面与标注用）；每次存盘后换成最新档案。
  SeriesCastProfile? series;

  /// 自上次存盘以来对系列档案的改动：存盘时在最新档案上依次重做
  /// （[SeriesCastStore.update]），不拿整份旧拷贝覆盖别处的写入。
  final List<void Function(SeriesCastProfile)> _seriesEdits =
      <void Function(SeriesCastProfile)>[];

  void _editSeries(void Function(SeriesCastProfile) edit) {
    final SeriesCastProfile? s = series;
    if (s == null) return;
    edit(s);
    _seriesEdits.add(edit);
  }

  String get bookKey => volume.bookKey;

  /// [ownsVolume] = 调用方已经占着这一卷的读写闸：补换页要再拿同一把锁，只能由它在拿锁
  /// 之前做（[MangaAudioPageUpdates.settle]），这里只核对。
  static Future<MangaAudioAnnotateSession> open(
    AudioProductionHost appModel,
    String bookKey, {
    bool ownsVolume = false,
  }) async {
    // 上次卷更新没把页号对完的先补完：拿旧页号的演出稿来看、来改都会错位。
    if (ownsVolume
        ? MangaAudioPageUpdates.isBlocked(bookKey)
        : !await MangaAudioPageUpdates.settle(appModel.database, bookKey)) {
      throw const MangaAudioAnnotateError(kMangaAudioPagesUpdating);
    }
    final MangaAnnotateVolume volume = await loadMangaAnnotateVolume(
      appModel,
      bookKey,
    );
    final String? seriesKey = await resolveSeriesKey(appModel, bookKey);
    final SeriesCastProfile? series = seriesKey == null
        ? null
        : await seriesCastStoreFor(appModel).load(seriesKey);
    final MangaAudioScript script = await mangaAudioScriptStoreFor(
      appModel,
    ).load(bookKey);
    script.series = series?.voices;
    return MangaAudioAnnotateSession._(
      appModel: appModel,
      volume: volume,
      script: script,
      ledger: await mangaAnnotationLedgerStoreFor(appModel).load(bookKey),
      retired: await mangaRetiredStoreFor(appModel).load(bookKey),
      seriesKey: seriesKey,
      series: series,
    );
  }

  int get pageCount => volume.payload.images.length;

  /// OCR 重跑过：块下标不可信，要整卷重新标注。
  bool get isStale =>
      script.freshness(volume.ocrSignature) ==
      MangaScriptFreshness.needsReannotation;

  /// 复核界面里说话人的候选：系列角色表 + 本卷角色表。
  Map<String, TtsCastCharacter> get roster => mergedMangaRoster(
    series: series?.roster ?? const <String, TtsCastCharacter>{},
    volume: script.roster,
  );

  /// 一句的台词文本（OCR 块拼接，手填优先）。
  String textOf(MangaScriptLine line) => line.page >= 0 && line.page < pageCount
      ? resolveMangaLineText(line, volume.payload.images[line.page].blocks)
      : '';

  /// 演出稿与失败账本一次提交。
  Future<void> save() =>
      mangaAudioScriptStoreFor(appModel).save(bookKey, script, ledger: ledger);

  Future<void> _saveSeries() async {
    final SeriesCastProfile? s = series;
    final String? key = seriesKey;
    if (s == null || key == null || _seriesEdits.isEmpty) return;
    final List<void Function(SeriesCastProfile)> edits =
        List<void Function(SeriesCastProfile)>.of(_seriesEdits);
    _seriesEdits.clear();
    final SeriesCastProfile fresh = await seriesCastStoreFor(appModel).update(
      key,
      (SeriesCastProfile p) {
        for (final void Function(SeriesCastProfile) edit in edits) {
          edit(p);
        }
      },
    );
    if (fresh.title.isEmpty) fresh.title = s.title;
    series = fresh;
    script.series = fresh.voices;
  }

  /// 本次要标的页（[only] 非空 = 只标这些；否则全卷，[skipAnnotated] 跳过已标的）。
  List<int> pagesToAnnotate({
    Set<int> only = const <int>{},
    bool skipAnnotated = true,
  }) => mangaPagesToAnnotate(
    script,
    pageCount,
    only: only,
    skipAnnotated: skipAnnotated && !isStale,
  );

  MangaAnnotationEstimate estimate(List<int> pages, {bool withRoster = true}) =>
      estimateMangaAnnotation(<int>[
        for (final int p in pages) volume.payload.images[p].blocks.length,
      ], withRoster: withRoster);

  /// 这一卷此刻「问什么、怎么收回复」（[MangaAnnotateExchange]）：app 请求服务商、
  /// 外部 AI 经操作取材 / 提交都用它。同一次运行的文字与页图必须使用同一份替换表，不能因
  /// checkpoint 后系列快照刷新而漂移，所以这里拷一份。
  MangaAnnotateExchange exchange(SettingMap settings) => MangaAnnotateExchange(
    payload: volume.payload,
    script: script,
    ledger: ledger,
    seriesRoster: series?.roster ?? const <String, TtsCastCharacter>{},
    settings: settings,
    substitutions: List<CastTextSubstitution>.unmodifiable(
      series?.substitutions ?? const <CastTextSubstitution>[],
    ),
  );

  MangaAnnotateRunner _runner(
    AiProviderConfig provider,
    AiChatClient client, {
    required SettingMap settings,
    required Future<void> cancelled,
    void Function(MangaAnnotatePhase phase, int done, int total)? onProgress,
  }) {
    final MangaAnnotateExchange exchange = this.exchange(settings);
    return MangaAnnotateRunner.of(
      exchange,
      ask: (List<AiChatMessage> messages) => client.complete(
        provider: provider,
        messages: messages,
        maxTokens: _kAnnotateMaxTokens,
      ),
      imageFor: (int page) => loadMangaAnnotatePageImage(
        volume,
        page,
        substitutions: exchange.substitutions,
      ),
      providerId: provider.id,
      model: provider.model,
      checkpoint: save,
      cancelled: cancelled,
      onProgress: onProgress,
    );
  }

  /// 跑一次标注。OCR 重跑过时先整卷清掉旧锚点（角色表与声音指派保留）。标完把认出
  /// 的人学回系列档案。整次中止（鉴权失败 / 取消）抛 [MangaAnnotateAbort]，已标的页
  /// 与失败账本都已落盘。[cancelled] 完成 = 取消：在途的请求立刻放弃（不记成这一页
  /// 失败），不再发下一页。
  Future<MangaAnnotateRunSummary> annotate({
    required AiProviderConfig provider,
    required List<int> pages,
    bool withRoster = true,
    bool withReview = true,
    required Future<void> cancelled,
    void Function(MangaAnnotatePhase phase, int done, int total)? onProgress,
  }) => _withRunner(
    provider,
    cancelled: cancelled,
    onProgress: onProgress,
    body: (MangaAnnotateRunner runner) {
      // 旧锚点清掉后「只标这些页」已无意义：整卷重标。
      final bool reset = resetStaleMangaScript(
        script,
        ledger,
        volume.ocrSignature,
      );
      return runner.run(
        pages: reset ? pagesToAnnotate() : pages,
        withRoster: withRoster,
        withReview: withReview,
      );
    },
  );

  /// 按账本重试一处失败；[provider] 换成别家即「切配置重试」。
  Future<MangaAnnotateRunSummary> retry(
    MangaAnnotateFailure failure, {
    required AiProviderConfig provider,
    required Future<void> cancelled,
    void Function(MangaAnnotatePhase phase, int done, int total)? onProgress,
  }) => _withRunner(
    provider,
    cancelled: cancelled,
    onProgress: onProgress,
    body: (MangaAnnotateRunner runner) => runner.retry(failure),
  );

  Future<MangaAnnotateRunSummary> _withRunner(
    AiProviderConfig provider, {
    required Future<void> cancelled,
    void Function(MangaAnnotatePhase phase, int done, int total)? onProgress,
    required Future<MangaAnnotateRunSummary> Function(MangaAnnotateRunner) body,
  }) async {
    // 取消即关客户端：在途的那页请求立刻放弃，不等模型写完（时限按输出上限算，
    // 8192 token 约十五分钟）。
    final SettingMap settings = await SettingMap.load();
    final AiChatClient client = AiChatClient(
      feature: AiFeature.mangaAudio,
      cancelled: cancelled,
    );
    final MangaAnnotateRunner runner = _runner(
      provider,
      client,
      settings: settings,
      cancelled: cancelled,
      onProgress: onProgress,
    );
    try {
      return await body(runner);
    } finally {
      client.close();
      await _learnAndSave(runner.exchange);
    }
  }

  /// OCR 在上次标注之后变过就把旧锚点、旧时间表与旧失败整卷清掉（只改内存里这一份）；
  /// 返回清没清掉东西。
  bool resetStale() {
    final bool annotated =
        script.lines.isNotEmpty || script.annotatedPages.isNotEmpty;
    return resetStaleMangaScript(script, ledger, volume.ocrSignature) &&
        annotated;
  }

  /// [page]（0 起）交给外部 AI 时的指纹：识别内容，加上它看到的那一页标注（台词、停留、标没
  /// 标过）。提交会整页换掉 AI 标的行，读取之后被删掉、改过的都要认得出来。OCR 变过的旧标注
  /// 已不算数（[resetStale]），清没清过算出来都一样。
  /// 给出去的文字过了换词表，指纹认的却是原文，所以用本机密钥算。
  String pageRevision(int page, PrivateFingerprint fingerprint) {
    final MangaAudioScript seen = isStale ? MangaAudioScript() : script;
    return fingerprint.of(
      jsonEncode(<Object?>[
        mangaPageRevision(volume.payload.images[page]),
        for (final MangaScriptLine line in seen.linesOnPage(page))
          line.toJson(),
        seen.pages[page]?.toJson(),
        seen.annotatedPages.contains(page),
      ]),
    );
  }

  /// 外部 AI 交回来的一批标注：与 [annotate] 同一套落地（OCR 变过先整卷清掉旧锚点、校验、
  /// 账本、把认出的人学回系列），只是回复不由 app 去请求。[pages] 是页（0 起）→ 那一页的
  /// 回复。[dryRun] 走完同一条路但不存盘；一项都没落地时也不存盘。用完这份会话作废。
  Future<({MangaAnnotateSubmission result, bool reset, bool saved})> submit({
    String? roster,
    Map<int, String> pages = const <int, String>{},
    required SettingMap settings,
    bool dryRun = false,
  }) async {
    final bool reset = resetStale();
    final MangaAnnotateExchange exchange = this.exchange(settings);
    final MangaAnnotateSubmission result = exchange.submit(
      roster: roster,
      pages: pages,
    );
    final bool save = !dryRun && result.anyLanded;
    if (save) await _learnAndSave(exchange);
    return (result: result, reset: reset, saved: save);
  }

  /// 标完一次：认出的人学回系列，演出稿、账本与系列档案一起存。
  Future<void> _learnAndSave(MangaAnnotateExchange exchange) async {
    final List<TtsCastCharacter> found = exchange.workingRoster.values.toList();
    _editSeries((SeriesCastProfile p) => p.learnRoster(found));
    _collectNameRuby(found);
    await save();
    await _saveSeries();
  }

  /// 角色表认出之后的「人名读法」一步（拍板 TW9ete_FHX）：本卷页面上注音恰好注在
  /// 角色名 / 别名上的，记成系列用词替换表里人名条目的出处（没有条目的补成待复核
  /// 条目）。只给建议读法、读法仍留空不生效，用户在用词替换页采用后才进合成。
  void _collectNameRuby(List<TtsCastCharacter> roster) {
    final Map<String, List<CastNameEvidence>> ruby =
        collectMangaNameRubyEvidence(
          volumes: <MangaNameReadingVolume>[
            (
              label: mangaNameReadingVolumeLabel(volume.row),
              pages: <List<MokuroBlock>>[
                for (final MokuroImage image in volume.payload.images)
                  image.blocks,
              ],
            ),
          ],
          written: <String>[
            for (final TtsCastCharacter c in roster) ...<String>[
              c.name,
              ...c.aliases,
            ],
          ],
        );
    if (ruby.isEmpty) return;
    _editSeries((SeriesCastProfile p) {
      final List<CastTextSubstitution> next = mergeCastNameEvidence(
        table: p.substitutions,
        found: ruby,
        addFrom: roster,
      ).table;
      p.substitutions
        ..clear()
        ..addAll(next);
    });
  }

  /// 有字却没进演出稿的页（生成时静音，[mangaUnscriptedPages]）；演出稿过期（OCR 重跑过）
  /// 时块下标不可信、整卷要重新标注，不另报。
  List<int> get unscriptedPages =>
      isStale ? const <int>[] : mangaUnscriptedPages(script, _pageBlocks);

  List<List<MokuroBlock>> get _pageBlocks => <List<MokuroBlock>>[
    for (final MokuroImage image in volume.payload.images) image.blocks,
  ];

  /// 用户手工标这些页（AI 标不出来、或想先用默认声音念出来时）：补法只有一份
  /// （[fillMangaPagesByHand]：每个还没归属的块一句，说话人不明，来源记为用户，之后在
  /// 复核界面逐句改）；这些页的失败与丢弃记录清掉。改的是会话里的演出稿，调用方经
  /// [saveEdits] 存盘。
  MangaHandFill handFillPages(Iterable<int> pages) {
    final MangaHandFill fill = fillMangaPagesByHand(
      script,
      _pageBlocks,
      pages,
      engineSignature: volume.ocrSignature,
    );
    for (final int page in fill.pages) {
      ledger.clearPage(page);
    }
    return fill;
  }

  /// 角色改名 / 合并：本卷（行、角色表、声音指派，[MangaAudioScript.renameCharacter]）
  /// 与系列档案一起改。
  void renameCharacter(String from, String to) {
    script.renameCharacter(from, to, known: roster[from]);
    _editSeries((SeriesCastProfile p) => p.renameCharacter(from, to));
  }

  /// 给角色表加一个人（复核界面「新角色」）；同时记进系列。
  void addCharacter(String name) {
    final TtsCastCharacter c = TtsCastCharacter(name: name);
    mergeCastRoster(script.roster, <TtsCastCharacter>[c]);
    _editSeries((SeriesCastProfile p) => p.learnRoster(<TtsCastCharacter>[c]));
  }

  /// 制作台的存盘（演出稿 + 账本 + 系列档案）。演出稿按读盘修订写
  /// （[MangaAudioScriptStore.saveIfCurrent]）：本会话读盘后这卷被别处存过（标注任务、
  /// 生成回填、ctl）就什么都不写、返回 false，调用方应重开会话——账本与演出稿总是
  /// 一起由标注写入方落盘，演出稿没被动过即说明这份账本也还是最新的。
  Future<bool> saveEdits() => mangaAudioWriteGate.run(bookKey, () async {
    final bool written = await mangaAudioScriptStoreFor(
      appModel,
    ).saveIfCurrent(bookKey, script, ledger: ledger);
    if (!written) return false;
    await _saveSeries();
    return true;
  });

  /// 逐句复核的存盘：只写复核会改的演出稿与系列档案改动，账本不动（复核不改账本，
  /// 写回会拿本会话的旧账本盖掉标注任务刚记下的失败）。演出稿按读盘修订写
  /// （[MangaAudioScriptStore.saveIfCurrent]）：本会话读盘后这卷被别处存过就不写、
  /// 返回 false，调用方应重开会话，不能拿整份旧稿盖掉新结果。
  Future<bool> saveReviewEdits() => mangaAudioWriteGate.run(bookKey, () async {
    final bool written = await mangaAudioScriptStoreFor(
      appModel,
    ).saveIfCurrent(bookKey, script);
    if (!written) return false;
    await _saveSeries();
    return true;
  });
}

/// 系列的成员卷（按标注顺序 = [seriesMemberBooks] 的系列顺序，与生成、小说按系列跑
/// 同一份）。只收漫画格式的书；在线卷由标注会话自己报「暂不支持」。
Future<List<EpubBookRow>> mangaSeriesVolumes(
  AudioProductionHost appModel,
  String seriesKey,
) async => <EpubBookRow>[
  for (final String key in await seriesMemberBooks(appModel, seriesKey))
    if (await appModel.database.getEpubBook(key) case final EpubBookRow row
        when BookFormat.tryParse(row.format) == BookFormat.manga)
      row,
];

/// 出处里显示的卷名（书名，没有时用书键）。
String mangaNameReadingVolumeLabel(EpubBookRow row) =>
    row.title.isEmpty ? row.bookKey : row.title;

/// 用词替换页「查人名读法」（拍板 TW9ete_FHX 第三期）：给 [names] 里待复核的人名条目
/// 找有出处的读法。页面注音扫系列各卷（[seriesKey] 为空只扫本卷）；AI 看本卷
/// [bookKey] 名字首次出现的页图，配了联网搜索且同意过时另带搜索结果摘要。没配 AI 只
/// 做页面注音。结果只是出处 / 建议，由调用方并进表（[mergeCastNameEvidence]）。
Future<MangaNameReadingResult> findMangaNameReadings(
  AudioProductionHost appModel, {
  required String bookKey,
  required String? seriesKey,
  required String workTitle,
  required List<CastTextSubstitution> names,
  List<CastTextSubstitution> substitutions = const <CastTextSubstitution>[],
}) async {
  final List<MangaNameToRead> toRead = pendingMangaNamesToRead(names);
  if (toRead.isEmpty) {
    return const MangaNameReadingResult(
      evidence: <String, List<CastNameEvidence>>{},
    );
  }
  final List<String> keys = <String>[
    bookKey,
    if (seriesKey != null)
      for (final EpubBookRow row in await mangaSeriesVolumes(
        appModel,
        seriesKey,
      ))
        if (row.bookKey != bookKey) row.bookKey,
  ];
  final List<MangaAnnotateVolume> loaded = <MangaAnnotateVolume>[];
  for (final String key in keys) {
    try {
      loaded.add(await loadMangaAnnotateVolume(appModel, key));
    } on MangaAudioAnnotateError {
      // 在线卷 / 没识别过的卷没有页面可扫，跳过。
    }
  }
  final int current = loaded.indexWhere(
    (MangaAnnotateVolume v) => v.bookKey == bookKey,
  );
  final AiProviderConfig? provider = resolveMangaAudioProvider(appModel);
  final SettingMap settings = await SettingMap.load();
  final List<CastTextSubstitution> table = settings.maskingTable(substitutions);
  final WebSearchConfig? searchConfig = appModel.prefsRepo.aiWebSearch;
  final AiChatClient? client = provider == null
      ? null
      : AiChatClient(feature: AiFeature.mangaAudio);
  final WebSearchClient? searcher = provider == null || searchConfig == null
      ? null
      : WebSearchClient(config: searchConfig);
  try {
    return await MangaNameReadingFinder(
      workTitle: workTitle,
      names: toRead,
      settings: settings,
      volumes: <MangaNameReadingVolume>[
        for (final MangaAnnotateVolume v in loaded)
          (
            label: mangaNameReadingVolumeLabel(v.row),
            pages: <List<MokuroBlock>>[
              for (final MokuroImage image in v.payload.images) image.blocks,
            ],
          ),
      ],
      currentVolume: current,
      substitutions: substitutions,
      ask: client == null || provider == null
          ? null
          : (List<AiChatMessage> messages) => client.complete(
              provider: provider,
              messages: messages,
              maxTokens: _kAnnotateMaxTokens,
            ),
      imageFor: current < 0
          ? null
          : (int page) => loadMangaAnnotatePageImage(
              loaded[current],
              page,
              substitutions: table,
            ),
      search: searcher == null
          ? null
          : (String query) =>
                searcher.search(query, limit: kMangaNameReadingHitsPerName),
    ).run();
  } finally {
    client?.close();
    searcher?.close();
  }
}
