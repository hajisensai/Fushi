/// 漫画有声（演出稿 / 标注 / 生成）控制通道路由与 AI 操作目录共用的装配：依赖注入、
/// 条目键校验、线上 JSON、改演出稿前后的快照与撤销恢复。
///
/// 路由（`ctl_tts_routes.dart`）与撤销（`op_descriptions_tts.dart`）都只经这里碰演出稿、
/// 成品清单与任务表，同一份逻辑；业务本体仍是制作台 / 复核页背后的那些函数：
/// - 读卷：[loadMangaAudioVolume]（OCR + 演出稿 + 系列声音）；
/// - 标注：进程级 [MangaAnnotateTasks]（复核页同一张任务表）；
/// - 整卷生成：全应用唯一的制作队列（制作台「生成」同一入口）；
/// - 单句换种子：[regenerateMangaLine] + 引擎 [MangaAudioRenderer.keepCandidate]
///   （制作台「换种子重生成 → 保留」同一对函数）。保留之前把旧音频备份到
///   `<db>/manga_audio/_undo/<sha1(bookKey)>/`，撤销时放回去（AI 听不了候选，撤销就是
///   制作台的「撤回」）。
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' show sha1;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/cast/cast_line_direction.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate.dart'
    show mergedMangaRoster;
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_ledger.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_coverage.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_narrator.dart'
    show MangaNarratorVoice;
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render_plan.dart'
    show MangaRenderItem;
import 'package:fushi_engine/tts/manga_audio/manga_audio_renderer.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_retired.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_validate.dart'
    show resolveMangaLineText;
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/render/tts_unvoiced.dart'
    show ttsLedgerUnvoicedCauses;
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fushi/src/media/manga/audio/manga_audio_write_gate.dart';
import 'package:fushi/src/ai/ai_manga_audio_assistant.dart'
    show resolveMangaAudioProvider;
import 'package:fushi/src/media/audiobook/tts/cast/series_cast_resolver.dart'
    show resolveSeriesKey, seriesCastStoreFor;
import 'package:fushi/src/media/audiobook/tts/irodori_voice_packs.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart'
    show ttsVoicingStoreFor;
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart'
    show ttsRenderQueueFor;
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_annotate_flow.dart'
    show
        hasMangaAudioUploadConsent,
        kMangaAudioUploadConsentKey,
        kMangaAudioUploadConsentVersion,
        mangaLineNeedsReview;
import 'package:fushi/src/media/manga/audio/manga_audio_annotate_tasks.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_library.dart'
    show kMangaAudioExternalOwed, updateMangaAudioLine;
import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_render_service.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_stores.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 路由根：`/api/admin/tts/manga/:key/...`（CLI：`fushi_cli tts ...`）。
const String kTtsMangaCtlRoot = '/api/admin/tts/manga';

/// 可选的声音列表（声音指派、整卷生成的 voice 参数从这里取 id）。
const String kTtsVoicesCtlPath = '/api/admin/tts/voices';

/// 单句重生成撤销用的旧音频备份，每卷最多留这么多份（最旧的先删；删掉的那次撤销
/// 报「旧音频备份已清理」）。
const int kMangaRegenBackupLimit = 50;

/// 单句重生成：换种子合成一个候选（不改清单 / 演出稿）。
typedef MangaLineRegenerator =
    Future<MangaRegenerateCandidate> Function(
      MangaAudioVolume volume, {
      required String lineId,
      required int seed,
      required String voice,
    });

/// 路由的公开返回值原样序列化。仅本地记账方能取到锁内抓取的前态与后态。
final class TtsMutationResult extends MapView<String, Object?> {
  TtsMutationResult(super.map, this.undoPayload);
  final Map<String, Object?> undoPayload;
}

/// 漫画有声撤销凭据里「执行时这一卷的页号是哪一版」的键
/// （[mangaPageEpochOf]；没换过页、以及这个键出现之前的凭据为 null）。
const String kTtsMangaPageEpochKey = 'pageEpoch';

Future<String?> mangaPageEpochOf(TtsCtlDeps deps, String bookKey) async =>
    (await mangaRetiredStoreFor(deps.appModel).load(bookKey)).epoch;

/// 在这一卷的读写闸里撤销。凭据按页号认句子（`p5b0`）、存着整份旧演出稿 / 旧清单，只在页号
/// 没变过时算数：执行之后卷就地更新过，同一个行身份已经是另一句话，照着写会改到别人头上
/// （BUG-6339）。漫画有声的撤销都从这里走，别直接拿 [mangaAudioWriteGate]。
Future<OpUndoOutcome> runMangaUndo(
  TtsCtlDeps deps,
  Map<String, Object?> payload,
  Future<OpUndoOutcome> Function() body,
) {
  final String bookKey = '${payload['bookKey']}';
  return mangaAudioWriteGate.run(bookKey, () async {
    if (MangaAudioPageUpdates.isBlocked(bookKey)) {
      return const OpUndoOutcome.failed('这一卷正在把有声内容对到新页号，稍后再撤销');
    }
    if (payload[kTtsMangaPageEpochKey] !=
        await mangaPageEpochOf(deps, bookKey)) {
      return const OpUndoOutcome.superseded('这一卷之后换过页号，没有覆盖');
    }
    return body();
  });
}

/// 路由与撤销共用的依赖。测试经 [debugOverrideTtsCtlDeps] 换假实现。
class TtsCtlDeps {
  TtsCtlDeps({
    required this.app,
    required this.annotateTasks,
    required this.renderQueue,
    required this.provider,
    required this.hasUploadConsent,
    required this.recordUploadConsent,
    required this.voices,
    required this.activeVoice,
    required this.regenerate,
    required this.stopPlayback,
    required this.localAudioBackend,
    MangaAudioPackageTasks Function()? packageTasks,
    String Function()? appLabel,
    Future<Directory> Function()? annotationImageCache,
    OpGates? gates,
  }) : annotationImageCache =
           annotationImageCache ?? _defaultAnnotationImageCache,
       gates = gates ?? OpGates(app),
       packageTasks = packageTasks ?? (() => MangaAudioPackageTasks.instance),
       appLabel = appLabel ?? (() => 'fushi');

  /// 路由声明门用的判据来源（缺省取自 [app]）。
  final OpGates gates;

  factory TtsCtlDeps.of(OpContext context) => TtsCtlDeps(
    app: () => context.appModel,
    annotateTasks: () => mangaAnnotateTasksFor(context.appModel),
    renderQueue: () => ttsRenderQueueFor(context.appModel),
    provider: () => resolveMangaAudioProvider(context.appModel),
    hasUploadConsent: hasMangaAudioUploadConsent,
    recordUploadConsent: () async => (await SharedPreferences.getInstance())
        .setInt(kMangaAudioUploadConsentKey, kMangaAudioUploadConsentVersion),
    voices: () => ttsProductionPresets(
      TtsServices.of(context.appModel.prefsRepo),
      context.appModel,
    ),
    activeVoice: () =>
        TtsServices.of(context.appModel.prefsRepo).store.activePreset()?.id,
    regenerate:
        (
          MangaAudioVolume volume, {
          required String lineId,
          required int seed,
          required String voice,
        }) => regenerateMangaLine(
          context.appModel,
          volume: volume,
          lineId: lineId,
          seed: seed,
          defaultVoice: voice,
          cancel: TtsRenderCancelToken(),
        ),
    stopPlayback: (List<String> bookKeys) => context
        .appModel
        .audiobookHost
        .audiobookSession
        .stopIfPlayingAny(bookKeys),
    localAudioBackend: mangaLocalAudioBackend,
    appLabel: () => 'fushi ${context.appModel.packageInfo.version}',
  );

  final AppModel Function() app;
  final MangaAnnotateTasks Function() annotateTasks;
  final TtsRenderQueue Function() renderQueue;

  /// 指派给「漫画演出标注」的 AI 提供商；null = 没指派 / 不可用（不发请求）。
  final AiProviderConfig? Function() provider;
  final Future<bool> Function() hasUploadConsent;
  final Future<void> Function() recordUploadConsent;

  /// 能选的声音（声音预设 + 声音包参考音频组，制作台同一份）。
  final List<TtsVoicePreset> Function() voices;

  List<String> voiceIds() => <String>[
    for (final TtsVoicePreset v in voices()) v.id,
  ];

  /// 当前朗读声音（没有任务记录时整卷生成用它）。
  final String? Function() activeVoice;
  final MangaLineRegenerator regenerate;

  /// 停掉这些书的播放（换句文件前；Windows 上被占用的文件换不掉）。
  final Future<void> Function(List<String> bookKeys) stopPlayback;

  /// 「按句替换本地音频」整形用的后端（只整形本地音频；ffmpeg 不可用抛
  /// [TtsRenderFailure]）。
  final Future<MangaRenderBackend> Function() localAudioBackend;

  /// 有声漫画导出包的任务表（工作台同一张，默认进程级那张）。
  final MangaAudioPackageTasks Function() packageTasks;

  /// 交给外部 AI 看的页图（缩过 / 重绘过的那些）放哪。
  final Future<Directory> Function() annotationImageCache;

  static Future<Directory> _defaultAnnotationImageCache() async => Directory(
    AppStorageArea.mangaAnnotationPageCache.pathUnder(
      (await AppPaths.appCacheRootDirectory()).path,
    ),
  );

  /// 导出包里记的导出方（`fushi <版本>`）。
  final String Function() appLabel;

  /// 只在任务持有卷锁时抓取，结束后才通知等待者。重启或任务被替换后
  /// 不再信任这份凭据；任务被释放时也释放稿子。
  final Expando<Map<String, Object?>> annotateResults =
      Expando<Map<String, Object?>>();

  Future<void> captureAnnotation(MangaAnnotateTask task) async {
    annotateResults[task] = await captureMangaAnnotateSnapshot(
      this,
      task.bookKey,
    );
  }

  Future<void> finishAnnotation(MangaAnnotateTask task) async {
    annotateResults[task]!['revision'] = await mangaAnnotationRevision(
      this,
      task.bookKey,
    );
  }

  AppModel get appModel => app();

  /// 一卷生成该用的声音：这卷最近一次任务的声音 → 当前朗读声音（制作台同一顺序），
  /// 不在可选声音里的跳过。
  String? defaultVoiceFor(String bookKey) {
    final Set<String> ids = voiceIds().toSet();
    for (final String? id in <String?>[
      renderQueue().latestFor(bookKey)?.presetId,
      activeVoice(),
    ]) {
      if (id != null && ids.contains(id)) return id;
    }
    return null;
  }
}

final Expando<TtsCtlDeps> _depsByContext = Expando<TtsCtlDeps>('ttsCtlDeps');

/// [context] 上的依赖（路由与 `op_descriptions_tts.dart` 的撤销共用同一份）。
TtsCtlDeps ttsCtlDeps(OpContext context) =>
    _depsByContext[context] ??= TtsCtlDeps.of(context);

/// 测试：给 [context] 换上假依赖。
@visibleForTesting
void debugOverrideTtsCtlDeps(OpContext context, TtsCtlDeps deps) =>
    _depsByContext[context] = deps;

// ─────────────────────────────────────────────────────────────────────────
// 门与键
// ─────────────────────────────────────────────────────────────────────────

/// retry 在第一次 await 前同步把已取消的任务转为 queued。
/// 读取状态与调用 retry 之间不得 await，以免重复排队或认领后来的任务。
Future<OpUndoOutcome> restoreCancelledTtsJob(
  TtsRenderQueue queue,
  Map<String, Object?> payload,
  Set<String> fields,
) async {
  if (!fields.contains('status')) return const OpUndoOutcome.failed('缺任务状态字段');
  await queue.load();
  final TtsRenderJob? job = queue.jobs
      .where((TtsRenderJob j) => j.id == payload['id'])
      .firstOrNull;
  if (job == null ||
      queue.latestFor(job.bookKey)?.id != job.id ||
      (payload['key'] != null &&
          payload['key'] != ttsMangaWireKey(job.bookKey))) {
    return const OpUndoOutcome.superseded('制作任务已被替换');
  }
  if (!job.isTerminal) return const OpUndoOutcome.failed('任务还在运行');
  if (job.status != TtsRenderJobStatus.cancelled) {
    return const OpUndoOutcome.superseded('制作任务已不再是取消状态');
  }
  try {
    await queue.retry(job.id);
  } on TtsRenderRejected catch (e) {
    return OpUndoOutcome.failed('这本书现在不能重新排制作（${e.reason}），稍后再撤销');
  }
  return const OpUndoOutcome.done();
}

/// 漫画模块开着（漫画有声挂在漫画模块下；本地漫画不受 iOS 上架合规门约束）。
OpGate ttsMangaGate(TtsCtlDeps deps) =>
    deps.gates.module(ModuleId.manga, '漫画模块已在设置里关闭');

/// 路径里的条目键 → 本地漫画卷的 bookKey。格式不对 400、没有 / 上锁（未解锁）404、不是本地
/// 漫画卷 422。
Future<String> ttsMangaBookKey(TtsCtlDeps deps, String raw) async =>
    (await ttsMangaBookRow(deps.appModel.database, raw)).bookKey;

/// [ttsMangaBookKey] 的整行版（要页图目录的调用方用）。
Future<EpubBookRow> ttsMangaBookRow(FushiDatabase db, String raw) async {
  final LibraryCtlKey? key = LibraryCtlKey.tryParse(raw);
  if (key == null || key.store != LibraryCtlStore.book) {
    throw CtlFailure.badRequest('漫画条目键应为 book:<bookKey>，收到「$raw」');
  }
  final EpubBookRow? row = await db.getEpubBook(key.id);
  if (row == null || (await MediaVisibility.load(db)).hidesBook(key.id)) {
    throw CtlFailure.notFound('书架里没有 ${key.wire}');
  }
  if (BookFormat.parseOrEpub(row.format) != BookFormat.manga) {
    throw CtlFailure.rejected('${key.wire} 不是漫画');
  }
  if (!isLocalMangaVolume(row)) {
    throw CtlFailure.rejected('${key.wire} 是在线作品，漫画有声只支持本地卷');
  }
  return row;
}

/// 这一卷所属的系列（没有为 null）。
Future<String?> ttsMangaSeriesKey(TtsCtlDeps deps, String bookKey) =>
    resolveSeriesKey(deps.appModel, bookKey);

String ttsMangaWireKey(String bookKey) =>
    LibraryCtlKey(LibraryCtlStore.book, bookKey).wire;

/// 载入一卷；`manga.json` 读不出 422。
Future<MangaAudioVolume> loadTtsMangaVolume(
  TtsCtlDeps deps,
  String bookKey,
) async {
  final MangaAudioVolume? volume = await loadMangaAudioVolume(
    deps.appModel,
    bookKey,
  );
  if (volume == null) {
    throw CtlFailure.rejected('${ttsMangaWireKey(bookKey)} 读不出 OCR 结果（先识别文字）');
  }
  return volume;
}

/// 本卷标注在跑时不许改演出稿 / 生成（标注会整页覆盖，复核页同样锁住编辑）。
void requireNotAnnotating(TtsCtlDeps deps, String bookKey) {
  if (deps.annotateTasks().isRunning(bookKey)) {
    throw const CtlFailure.conflict('这一卷正在标注，等它结束或先取消（tts annotate-cancel）');
  }
}

/// 本卷正在导入或导出有声漫画包（包任务占着它）时不许标注 / 生成 / 改演出稿
/// 或成品：导入会整份替换，导出需要源文件保持一致（BUG-6322）。
void requireNoPackageTask(TtsCtlDeps deps, String bookKey) {
  final MangaAudioPackageTask? task = deps.packageTasks().claimingVolume(
    bookKey,
  );
  if (task == null) return;
  throw CtlFailure.conflict(
    task.kind == MangaAudioPackageTaskKind.export
        ? '这一卷正在导出有声漫画包，等它结束（tts package-task）'
        : '这一卷正在导入有声漫画包，等它结束（tts package-task）',
  );
}

/// 本卷有在排队 / 在跑的生成任务时不许换句文件。
void requireNotRendering(TtsCtlDeps deps, String bookKey) {
  final TtsRenderJob? job = deps.renderQueue().latestFor(bookKey);
  if (job != null && !job.isTerminal) {
    throw const CtlFailure.conflict('这一卷正在生成，等它结束或先取消（tts render-cancel）');
  }
}

/// 改单句 / 换本地音频 / 按角色重生成要改的那份成品清单（[mangaAudioEditTarget]）：
/// 登记的是哪份就改哪份——本机生成的、或 `tts import` 导入的外部清单（原地改写用户
/// 目录里的清单与音频，拍板 isATnQZ_eN-external）；没登记（只生成没入库）改本机那份，
/// 之后按它整份登记。登记的是广播剧 / 动画音轨成品时 409：那些段不是按演出稿逐句出的，
/// 改本机清单再按句写库会把两份清单的句子混进同一份登记。判据与 app 内入口共用
/// [mangaLineEditTarget]。
Future<MangaAudioEditTarget> requireLineEditableAudio(
  TtsCtlDeps deps,
  String bookKey,
) async {
  try {
    return await mangaLineEditTarget(deps.appModel, bookKey);
  } on TtsRenderFailure catch (e) {
    if (e.code == kMangaAudioPagesUpdating) {
      throw CtlFailure(409, e.code, '来源里的页变了，正在把有声内容对到新页号，稍后再试');
    }
    if (e.code == kMangaAudioExternalOwed) {
      throw CtlFailure(
        409,
        e.code,
        '这一卷的页变了，登记的外部清单还没跟上（读不到或写不进）：接回它所在的盘，'
        '或重新导入（tts import）、整卷生成（tts render）',
      );
    }
    if (e.code != kMangaAudioDramaFailure) rethrow;
    throw const CtlFailure(
      409,
      kMangaAudioDramaFailure,
      '这一卷登记的有声成品是广播剧 / 动画音轨（段不是按演出稿逐句出的），不能按句改：'
      '先整卷生成（tts render）换成合成成品',
    );
  }
}

/// 撤销载荷里记下的那份清单（操作当时改的就是它）；旧载荷没记时按当前登记找。
Future<MangaAudioEditTarget> mangaUndoTarget(
  AppModel appModel,
  String bookKey,
  Object? manifestPath,
) async {
  final MangaAudioEditTarget target = await mangaAudioEditTarget(
    appModel,
    bookKey,
  );
  if (target.kind == MangaAudioProductKind.drama ||
      (manifestPath is String &&
          manifestPath.isNotEmpty &&
          !p.equals(
            p.normalize(target.manifestFile.absolute.path),
            p.normalize(File(manifestPath).absolute.path),
          ))) {
    throw const CtlFailure.notFound('这卷已改用其它成品，没有覆盖');
  }
  return target;
}

/// 说话人的线上名：旁白 / 不明用 `narrator` / `unknown`。
String ttsSpeakerWire(String speaker) => switch (speaker) {
  kTtsNarrator => 'narrator',
  kTtsUnknown => 'unknown',
  _ => speaker,
};

/// 线上名 → 演出稿里的说话人。
String ttsSpeakerFromWire(String wire) => switch (wire) {
  'narrator' || kTtsNarrator => kTtsNarrator,
  'unknown' || kTtsUnknown => kTtsUnknown,
  _ => wire,
};

/// 1 起的页码 → 0 起下标；越界 400。
int ttsMangaPageIndex(Object? raw, int pageCount) {
  final int? page = raw is int ? raw : int.tryParse('${raw ?? ''}'.trim());
  if (page == null || page < 1 || page > pageCount) {
    throw CtlFailure.badRequest('页码应为 1..$pageCount，收到「$raw」');
  }
  return page - 1;
}

// ─────────────────────────────────────────────────────────────────────────
// 线上 JSON
// ─────────────────────────────────────────────────────────────────────────

List<MokuroBlock> _blocksOf(MangaAudioVolume volume, int page) =>
    page >= 0 && page < volume.payload.images.length
    ? volume.payload.images[page].blocks
    : const <MokuroBlock>[];

/// 一句的线上 JSON（页码 1 起；`id` 是稳定行身份，改行 / 重生成都按它）。
Map<String, Object?> ttsMangaLineJson(
  MangaAudioVolume volume,
  MangaScriptLine line,
) => <String, Object?>{
  'id': line.lineId,
  'page': line.page + 1,
  'blocks': line.blocks,
  'text': resolveMangaLineText(line, _blocksOf(volume, line.page)),
  'speaker': ttsSpeakerWire(line.speaker),
  'kind': line.kind.wire,
  if (line.beatMs != 0) 'beatMs': line.beatMs,
  if (line.emotion != null) 'emotion': line.emotion!.wire,
  if (line.intensity != null) 'intensity': line.intensity,
  if (line.tone != null) 'tone': line.tone,
  if (line.seed != null) 'seed': line.seed,
  if (line.say != null) 'say': line.say,
  if (line.textFixes.isNotEmpty)
    'fixes': <String, String>{
      for (final MapEntry<int, String> e in line.textFixes.entries)
        '${e.key}': e.value,
    },
  if (line.voice != null) 'voice': line.voice,
  'audio': switch (line.audio) {
    MangaLocalAudio(:final String? name) => <String, Object?>{
      'type': 'file',
      'name': ?name,
    },
    MangaAudiobookClip() => <String, Object?>{'type': 'audiobook'},
    MangaSynthesized() => <String, Object?>{'type': 'synth'},
  },
  'source': line.source.name,
  if (line.confidence != null) 'confidence': line.confidence,
  'needsReview': mangaLineNeedsReview(line),
};

/// 有字却没进演出稿的页（1 起，与 `pages` 参数同一坐标；生成时这些页静音）。
List<int> ttsMangaUnscriptedPagesJson(MangaAudioVolume volume) => <int>[
  for (final int p in volume.unscriptedPages) p + 1,
];

/// 某卷演出稿摘要：角色表、行数、未定说话人数、需不需要重新标注；成品里静音占位的句数
/// 与来由（[manifest] 是这卷登记的成品清单，没生成过为 null；来由取 [ledger]）；已标注
/// 的页上没归进任何一句的 OCR 块（[mangaScriptCoverage]，演出稿过期时不算）。
Map<String, Object?> ttsMangaScriptSummary(
  MangaAudioVolume volume, {
  required MangaRenderManifest? manifest,
  required CastVoicingLedger ledger,
}) {
  final MangaAudioScript script = volume.script;
  final bool stale = volume.freshness == MangaScriptFreshness.needsReannotation;
  final List<String> silent = <String>[
    for (final MangaRenderedLine l
        in manifest?.lines ?? const <MangaRenderedLine>[])
      if (l.placeholder) l.lineId,
  ];
  final Map<String, TtsCastCharacter> roster = mergedMangaRoster(
    series: volume.series?.roster ?? const <String, TtsCastCharacter>{},
    volume: script.roster,
  );
  final Map<String, int> counts = <String, int>{};
  for (final MangaScriptLine l in script.lines) {
    counts[l.speaker] = (counts[l.speaker] ?? 0) + 1;
  }
  return <String, Object?>{
    'key': ttsMangaWireKey(volume.bookKey),
    'title': volume.row.title,
    'pages': volume.payload.images.length,
    'annotatedPages': script.annotatedPages.length,
    'lines': script.lines.length,
    'audibleLines': script.audibleLines.length,
    'unknownSpeakerLines': <MangaScriptLine>[
      for (final MangaScriptLine l in script.lines)
        if (l.kind.isAudible && l.speaker == kTtsUnknown) l,
    ].length,
    'needsReviewLines': script.lines.where(mangaLineNeedsReview).length,
    'needsReannotation': stale,
    'unscriptedPages': ttsMangaUnscriptedPagesJson(volume),
    if (volume.retired.pages.isNotEmpty)
      'retiredPages': <Object?>[
        for (final MangaRetiredPage r in volume.retired.pages)
          <String, Object?>{
            if (r.toPage != null) 'page': r.toPage! + 1,
            'wasPage': r.fromPage + 1,
            'state': MangaRetiredContent.stateOf(r, script.annotatedPages).name,
            'userEditedLines': r.userEditedLines,
            'lines': <Object?>[
              for (final MangaRetiredLine l in r.lines)
                <String, Object?>{
                  'speaker': l.line.speaker,
                  'text': l.text,
                  'edited': l.line.source == TtsCastSource.user,
                },
            ],
          },
      ],
    'defaultSeed': script.defaultSeed,
    'sourcePolicy': script.sourcePolicy.wire,
    if (volume.seriesKey != null) 'series': volume.seriesKey,
    'rendered': manifest != null,
    if (manifest != null) 'silentLines': silent.length,
    if (silent.isNotEmpty)
      'silentBy': <Object?>[
        for (final TtsUnvoicedCause c in ttsLedgerUnvoicedCauses(
          ledger,
          silent,
        ))
          c.toJson(),
      ],
    if (!stale) 'uncovered': ttsMangaCoverageJson(volume),
    'narrationVoice': script.voiceFor(
      MangaScriptLine(
        page: 0,
        blocks: const <int>[0],
        speaker: kTtsNarrator,
        kind: CastLineKind.narration,
      ),
    ),
    'defaultVoice': script.voices.defaultVoice ?? script.series?.defaultVoice,
    'roster': <Map<String, Object?>>[
      for (final TtsCastCharacter c in roster.values)
        <String, Object?>{
          'name': c.name,
          if (c.aliases.isNotEmpty) 'aliases': c.aliases,
          if (c.gender != null) 'gender': c.gender,
          if (c.age != null) 'age': c.age,
          if (c.description != null) 'description': c.description,
          'lines': counts[c.name] ?? 0,
          if (script.voices.byCharacter[c.name] ??
                  script.series?.byCharacter[c.name]
              case final String voice)
            'voice': voice,
          if (_kindVoices(script, c.name) case final Map<String, String> kinds
              when kinds.isNotEmpty)
            'kindVoices': kinds,
        },
    ],
  };
}

/// 已标注的页上没归进任何一句的 OCR 块的摘要：总块数、像台词的块数、有像台词的块的
/// 页（1 起）。
Map<String, Object?> ttsMangaCoverageJson(MangaAudioVolume volume) {
  final MangaScriptCoverage coverage = volume.coverage;
  return <String, Object?>{
    'blocks': coverage.blocks,
    'speechBlocks': coverage.speechBlocks,
    'speechPages': <int>[for (final int p in coverage.speechPages) p + 1],
  };
}

/// 某页没归进任何一句的 OCR 块（`tts page` 用；演出稿过期时为空）。
List<Map<String, Object?>> ttsMangaUncoveredBlocksJson(
  MangaAudioVolume volume,
  int page,
) => <Map<String, Object?>>[
  for (final MangaUncoveredBlock b in volume.coverage.blocksOn(page))
    <String, Object?>{'block': b.block, 'text': b.text, 'kind': b.kind.wire},
];

Map<String, String> _kindVoices(MangaAudioScript script, String name) =>
    <String, String>{
      for (final MapEntry<CastLineKind, String> e in <CastLineKind, String>{
        ...?script.series?.byCharacterKind[name],
        ...?script.voices.byCharacterKind[name],
      }.entries)
        e.key.wire: e.value,
    };

/// 标注任务的线上 JSON。
Map<String, Object?> ttsAnnotateTaskJson(MangaAnnotateTask task) =>
    <String, Object?>{
      'taskId': ttsMangaWireKey(task.bookKey),
      'status': task.status.name,
      if (task.phase != null) 'phase': task.phase!.name,
      'done': task.progressDone,
      'total': task.progressTotal,
      'failures': task.failures.length,
      if (task.cancelRequested) 'cancelRequested': true,
      if (task.errorCode != null) 'error': task.errorCode,
      if (task.summary case final summary?)
        'summary': <String, Object?>{
          'annotatedPages': summary.annotatedPages.length,
          'failedPages': <int>[for (final int p in summary.failedPages) p + 1],
          'rejectedLines': summary.rejectedLines,
          'reviewedLines': summary.reviewedLines,
        },
      'startedAt': task.startedAt.millisecondsSinceEpoch,
      if (task.finishedAt != null)
        'finishedAt': task.finishedAt!.millisecondsSinceEpoch,
    };

/// 生成任务的线上 JSON（`id` 是队列任务 id）。
Map<String, Object?> ttsRenderJobJson(TtsRenderJob job) => <String, Object?>{
  'id': job.id,
  'status': job.status.name,
  if (job.phase != null) 'phase': job.phase!.name,
  'done': job.done,
  'total': job.total,
  'voice': job.presetId,
  if (job.lineRequests.isNotEmpty) 'backfillLines': job.lineRequests.length,
  if (job.unvoiced > 0) 'unvoiced': job.unvoiced,
  if (job.unvoicedCauses.isNotEmpty)
    'unvoicedBy': <Object?>[
      for (final TtsUnvoicedCause c in job.unvoicedCauses) c.toJson(),
    ],
  if (job.error != null) 'error': job.error,
  if (job.errorDetail != null) 'errorDetail': job.errorDetail,
  'createdAt': job.createdAt,
  'updatedAt': job.updatedAt,
};

// ─────────────────────────────────────────────────────────────────────────
// 演出稿快照
// ─────────────────────────────────────────────────────────────────────────

/// 演出稿落盘内容的指纹（撤销前判断之后有没有被改过）。
String ttsScriptFingerprint(MangaAudioScript script) =>
    sha1.convert(utf8.encode(jsonEncode(script.toJson()))).toString();

/// 某页的行（落盘 JSON，保持顺序）。
List<Object?> ttsPageLinesJson(MangaAudioScript script, int page) => <Object?>[
  for (final MangaScriptLine l in script.linesOnPage(page)) l.toJson(),
];

/// 某页的指纹（行的落盘 JSON）。
String ttsPageRevision(MangaAudioScript script, int page) => sha1
    .convert(utf8.encode(jsonEncode(ttsPageLinesJson(script, page))))
    .toString();

/// 用稳定的行 ID 与角色名寻址，页内顺序独立比较。声音表的 JSON 部分字段
/// 会直接引用可变 Map，前态须深拷贝。
Map<String, Object?> mangaEditSnapshot(
  MangaAudioScript script, {
  String? lineId,
}) {
  final MangaScriptLine? line = lineId == null ? null : script.lineById(lineId);
  if (lineId != null && line == null) {
    throw CtlFailure.notFound('演出稿里没有这一句：$lineId');
  }
  return <String, Object?>{
    'lines': <String, Object?>{
      for (final MangaScriptLine l in script.lines)
        if (lineId == null || l.lineId == lineId) l.lineId: l.toJson(),
    },
    if (line != null)
      'order': <String>[
        for (final MangaScriptLine l in script.linesOnPage(line.page)) l.lineId,
      ],
    'roster': <String, Object?>{
      for (final TtsCastCharacter c in script.roster.values) c.name: c.toJson(),
    },
    if (lineId == null) 'voices': script.voices.copy().toJson(),
  };
}

const Set<String> mangaLineFields = <String>{
  'lines.s',
  'lines.k',
  'lines.beat',
  'lines.e',
  'lines.ei',
  'lines.tone',
  'lines.say',
  'lines.fix',
  'lines.src',
  'order',
  'roster',
};

const Set<String> mangaCharacterFields = <String>{
  'lines.s',
  'lines.src',
  'roster',
  'voices',
  'series.voices',
};

bool _same(Object? left, Object? right) =>
    jsonEncode(left) == jsonEncode(right);

/// 只撤销本次变化的键。不存在与空表在声音分组里等价；新增角色则作为
/// 整条记录比较，避免删掉随后被补过资料的角色。
Map<String, Object?> _mergeChanged(
  Map current,
  Map before,
  Map expected, {
  bool nested = false,
  Set<String>? allowed,
}) {
  final Map<String, Object?> result = Map<String, Object?>.from(current);
  for (final String key in <String>{
    ...before.keys.cast<String>(),
    ...expected.keys.cast<String>(),
  }) {
    final Object? old = before[key];
    final Object? after = expected[key];
    if (_same(old, after)) continue;
    if (allowed != null && !allowed.contains('lines.$key')) {
      throw const CtlFailure.notFound('这次操作不能恢复这个字段');
    }
    if (key == 'src' && allowed != null && !_same(current, expected)) {
      // 后续人工编辑仍应受重新标注时的保护。
      continue;
    }
    if (nested && (old is Map || after is Map)) {
      final Map<String, Object?> sub = _mergeChanged(
        (current[key] as Map?) ?? const <String, Object?>{},
        (old as Map?) ?? const <String, Object?>{},
        (after as Map?) ?? const <String, Object?>{},
        nested: true,
      );
      if (sub.isEmpty) {
        result.remove(key);
      } else {
        result[key] = sub;
      }
      continue;
    }
    if (!_same(current[key], after)) {
      throw const CtlFailure.notFound('这个字段后来又被改过，没有覆盖');
    }
    if (before.containsKey(key)) {
      result[key] = old;
    } else {
      result.remove(key);
    }
  }
  return result;
}

void _restoreScriptEdit(
  MangaAudioScript script,
  Map before,
  Map expected,
  Set<String> fields,
) {
  final Map oldLines = before['lines']! as Map;
  final Map afterLines = expected['lines']! as Map;
  for (final String id in oldLines.keys.cast<String>()) {
    final Map old = oldLines[id]! as Map;
    final Map after = afterLines[id]! as Map;
    if (_same(old, after)) continue;
    final MangaScriptLine? current = script.lineById(id);
    if (current == null) throw const CtlFailure.notFound('这句已不在演出稿里');
    final Map<String, Object?> merged = _mergeChanged(
      current.toJson(),
      old,
      after,
      allowed: fields,
    );
    // 强度依附于情绪，不得在还原情绪时连带清空别人刚改过的强度。
    if (merged['e'] == null && merged['ei'] != null) {
      throw const CtlFailure.notFound('情绪强度后来又被改过');
    }
    final MangaScriptLine? restored = MangaScriptLine.fromJson(merged);
    if (restored == null) throw const CtlFailure.notFound('演出稿行无法恢复');
    script.replaceLine(id, (MangaScriptLine _) => restored);
  }
  if (fields.contains('order') && !_same(before['order'], expected['order'])) {
    final List<String> ids = opUndoStrings(before['order']);
    final int page = script.lineById(ids.first)?.page ?? -1;
    final List<MangaScriptLine> lines = script.linesOnPage(page);
    if (!_same(<String>[
      for (final MangaScriptLine l in lines) l.lineId,
    ], expected['order'])) {
      throw const CtlFailure.notFound('这一页的顺序又被改过');
    }
    replaceMangaPageLines(script, page, <MangaScriptLine>[
      for (final String id in ids) script.lineById(id)!,
    ]);
  }
  if (fields.contains('roster')) {
    final Map<String, Object?> roster = _mergeChanged(
      <String, Object?>{
        for (final TtsCastCharacter c in script.roster.values)
          c.name: c.toJson(),
      },
      before['roster']! as Map,
      expected['roster']! as Map,
    );
    script.roster.removeWhere(
      (String name, TtsCastCharacter _) =>
          !roster.containsKey(name) &&
          !script.lines.any((MangaScriptLine l) => l.speaker == name),
    );
    for (final Object? raw in roster.values) {
      final TtsCastCharacter c = TtsCastCharacter.fromJson(raw)!;
      script.roster[c.name] = c;
    }
  }
  if (fields.contains('voices')) {
    _assignInPlace(
      script.voices,
      CastVoiceAssignment.fromJson(
        _mergeChanged(
          script.voices.toJson(),
          before['voices']! as Map,
          expected['voices']! as Map,
          nested: true,
        ),
      ),
    );
  }
}

/// 把第 [page] 页的行整体换成 [lines]（页内顺序即朗读顺序），插在原来那一页的位置。
void replaceMangaPageLines(
  MangaAudioScript script,
  int page,
  List<MangaScriptLine> lines,
) {
  int at = script.lines.indexWhere((MangaScriptLine l) => l.page == page);
  script.lines.removeWhere((MangaScriptLine l) => l.page == page);
  if (at < 0 || at > script.lines.length) {
    at = script.lines.lastIndexWhere((MangaScriptLine l) => l.page < page) + 1;
  }
  script.lines.insertAll(at, lines);
}

List<MangaScriptLine> _linesFromJson(Object? raw) => <MangaScriptLine>[
  if (raw is List)
    for (final Object? l in raw)
      if (MangaScriptLine.fromJson(l) case final MangaScriptLine line) line,
];

/// 改一句的结果（撤销载荷要的前后两份页快照都在里面）。
class TtsLineEdit {
  const TtsLineEdit({
    required this.page,
    required this.line,
    required this.revision,
    this.addedCharacter,
  });

  final int page;
  final MangaScriptLine line;

  /// 改完后这一页的指纹（[ttsPageRevision]）：撤销前比对，之后又被改过就不覆盖。
  final String revision;

  /// 这次顺手加进本卷角色表的新角色（撤销时若没人再用就删掉）。
  final String? addedCharacter;
}

/// 线上「不标语气」的写法（`tts.manga.line.edit` 的 `emotion`）。
const String kTtsEmotionNone = 'none';

/// 改一句：说话人 / 类型 / 一拍 / 语气与强度 / 语气说明 / 页内位置 / 手填文字 / OCR 错字修正。改过的行记为
/// 用户手改（重新标注时保留，复核页同一语义）。参数不对抛 400，行不在 404。
TtsLineEdit editMangaLine(
  MangaAudioVolume volume,
  String lineId,
  Map<String, Object?> body,
) {
  final MangaAudioScript script = volume.script;
  final MangaScriptLine? old = script.lineById(lineId);
  if (old == null) throw CtlFailure.notFound('演出稿里没有这一句：$lineId');
  final int page = old.page;
  MangaScriptLine next = old;
  bool changed = false;
  String? added;

  final Object? speakerRaw = body['speaker'];
  if (speakerRaw != null) {
    final String speaker = ttsSpeakerFromWire('$speakerRaw'.trim());
    if (speaker.isEmpty) throw const CtlFailure.badRequest('speaker 不能为空');
    final Map<String, TtsCastCharacter> roster = mergedMangaRoster(
      series: volume.series?.roster ?? const <String, TtsCastCharacter>{},
      volume: script.roster,
    );
    final bool known =
        speaker == kTtsNarrator ||
        speaker == kTtsUnknown ||
        roster.containsKey(speaker);
    if (!known) {
      if (body['newCharacter'] != true) {
        throw CtlFailure.badRequest(
          '角色表里没有「$speaker」（可选：narrator / unknown / '
          '${roster.keys.join(' / ')}；确实是新角色加 newCharacter=true）',
        );
      }
      mergeCastRoster(script.roster, <TtsCastCharacter>[
        TtsCastCharacter(name: speaker),
      ]);
      added = speaker;
    }
    next = next.copyWith(speaker: speaker);
    changed = true;
  }

  final Object? kindRaw = body['kind'];
  if (kindRaw != null) {
    final CastLineKind? kind = CastLineKind.parse('$kindRaw'.trim());
    if (kind == null) {
      throw CtlFailure.badRequest(
        'kind 可选：${CastLineKind.values.map((CastLineKind k) => k.wire).join(' / ')}',
      );
    }
    next = next.copyWith(kind: kind);
    changed = true;
  }

  final Object? beatRaw = body['beat'];
  if (beatRaw != null) {
    final int? beat = beatRaw is int ? beatRaw : int.tryParse('$beatRaw');
    if (beat == null || beat < 0 || beat > MangaScriptLimits.maxBeatMs) {
      throw CtlFailure.badRequest(
        'beat 应为 0..${MangaScriptLimits.maxBeatMs} 毫秒',
      );
    }
    next = next.copyWith(beatMs: beat);
    changed = true;
  }

  // 语气（情绪）与强度：进合成（2026-11-23 起；能原生表达情绪的引擎直接用，其余折成
  // 语速 / 音高 / 音量）。改了之后整卷生成按清单行的演出指纹重出这句。`none` / 空串
  // 清掉情绪（强度随之清掉）。
  if (body.containsKey('emotion')) {
    final String raw = '${body['emotion'] ?? ''}'.trim();
    if (raw.isEmpty || raw == kTtsEmotionNone) {
      next = next.copyWith(clearEmotion: true);
    } else {
      final CastEmotion? emotion = CastEmotion.parse(raw);
      if (emotion == null) {
        throw CtlFailure.badRequest(
          'emotion 可选：$kTtsEmotionNone / '
          '${CastEmotion.values.map((CastEmotion e) => e.wire).join(' / ')}',
        );
      }
      next = next.copyWith(emotion: emotion);
    }
    changed = true;
  }

  if (body.containsKey('intensity')) {
    final Object? raw = body['intensity'];
    final int? parsed = raw is int ? raw : int.tryParse('${raw ?? ''}'.trim());
    // -1 / null / 空串 = 不标强度（操作目录会丢掉值为 null 的参数，所以另给 -1）。
    if (raw == null || '$raw'.trim().isEmpty || parsed == -1) {
      next = next.copyWith(clearIntensity: true);
    } else {
      final int? intensity = parsed;
      if (intensity == null ||
          intensity < 0 ||
          intensity > CastLineLimits.maxIntensity) {
        throw CtlFailure.badRequest(
          'intensity 应为 0..${CastLineLimits.maxIntensity}（-1 = 不标强度）',
        );
      }
      if (next.emotion == null) {
        throw const CtlFailure.badRequest('这一句没有语气，强度要和 emotion 一起给');
      }
      next = next.copyWith(intensity: intensity);
    }
    changed = true;
  }

  // 语气说明（自由文本演技指令，如「おずおずと」）：空串清掉；超长截断（[castToneOf]）。
  if (body.containsKey('tone')) {
    final Object? toneRaw = body['tone'];
    if (toneRaw != null && toneRaw is! String) {
      throw const CtlFailure.badRequest('tone 应为文字（空串 = 清掉）');
    }
    final String? tone = castToneOf(toneRaw);
    next = tone == null
        ? next.copyWith(clearTone: true)
        : next.copyWith(tone: tone);
    changed = true;
  }

  if (body.containsKey('say')) {
    final String say = '${body['say'] ?? ''}'.trim();
    next = say.isEmpty
        ? next.copyWith(clearSay: true)
        : next.copyWith(say: say);
    changed = true;
  }

  final Object? fixesRaw = body['fixes'];
  if (fixesRaw != null) {
    if (fixesRaw is! Map) {
      throw const CtlFailure.badRequest('fixes 应为 {块下标: 修正后的文字}');
    }
    final Map<int, String> fixes = Map<int, String>.of(next.textFixes);
    for (final MapEntry<Object?, Object?> e in fixesRaw.entries) {
      final int? block = int.tryParse('${e.key}');
      if (block == null || !next.blocks.contains(block)) {
        throw CtlFailure.badRequest(
          'fixes 的键应是这一句的块下标（${next.blocks.join(', ')}），收到「${e.key}」',
        );
      }
      final String text = '${e.value ?? ''}'.trim();
      if (text.isEmpty) {
        fixes.remove(block);
      } else {
        fixes[block] = text;
      }
    }
    next = next.copyWith(textFixes: fixes);
    changed = true;
  }

  final List<MangaScriptLine> onPage = script.linesOnPage(page);
  final int from = onPage.indexWhere((MangaScriptLine l) => l.lineId == lineId);
  int to = from;
  final Object? positionRaw = body['position'];
  if (positionRaw != null) {
    final int? position = positionRaw is int
        ? positionRaw
        : int.tryParse('$positionRaw');
    if (position == null || position < 1 || position > onPage.length) {
      throw CtlFailure.badRequest('position 应为 1..${onPage.length}（页内第几句）');
    }
    to = position - 1;
    changed = true;
  }

  if (!changed) {
    throw const CtlFailure.badRequest(
      '没有要改的字段（speaker / kind / beat / emotion / intensity / tone / say / '
      'fixes / position）',
    );
  }
  next = next.copyWith(source: TtsCastSource.user);
  final List<MangaScriptLine> page2 = List<MangaScriptLine>.of(onPage)
    ..removeAt(from)
    ..insert(to, next);
  replaceMangaPageLines(script, page, page2);
  return TtsLineEdit(
    page: page,
    line: next,
    revision: ttsPageRevision(script, page),
    addedCharacter: added,
  );
}

/// 撤销字段级修改。旧记录只有整页指纹，整页比对通过才恢复。
Future<OpUndoOutcome> revertMangaLineEdit(
  TtsCtlDeps deps,
  Map<String, Object?> payload,
  Set<String> fields,
) async {
  final String bookKey = '${payload['bookKey']}';
  final int page = payload['page'] is int ? payload['page']! as int : -1;
  if (deps.annotateTasks().isRunning(bookKey)) {
    return const OpUndoOutcome.failed('这一卷正在标注，结束后再撤销');
  }
  final MangaAudioScriptStore store = mangaAudioScriptStoreFor(deps.appModel);
  final MangaAudioScript script = await store.load(bookKey);
  if (payload['expected'] case final Map expected) {
    _restoreScriptEdit(script, payload['before']! as Map, expected, fields);
    await store.save(bookKey, script);
    return const OpUndoOutcome.done();
  }
  if (ttsPageRevision(script, page) != payload['revision']) {
    return const OpUndoOutcome.superseded('这一页之后又被改过，没有覆盖');
  }
  replaceMangaPageLines(script, page, _linesFromJson(payload['before']));
  final Object? added = payload['addedCharacter'];
  if (added is String &&
      !script.lines.any((MangaScriptLine l) => l.speaker == added)) {
    script.roster.remove(added);
  }
  await store.save(bookKey, script);
  return const OpUndoOutcome.done();
}

/// 改某角色的结果。
class TtsCharacterEdit {
  const TtsCharacterEdit({
    required this.name,
    required this.renamedLines,
    required this.revision,
    this.seriesKey,
    this.seriesRevision,
    this.seriesBefore,
  });

  /// 改完后的名字（改名时是新名字）。
  final String name;
  final int renamedLines;

  /// 改完后本卷演出稿的指纹。
  final String revision;

  /// 写到系列档案时：系列、改完后系列声音指派的指纹。
  final String? seriesKey;
  final String? seriesRevision;
  final Map<String, Object?>? seriesBefore;
}

/// 改某角色：改名 / 合并（只改本卷：行、本卷角色表、本卷声音指派），以及声音指派
/// （`scope` = volume 只这一卷，series 写系列档案、下一卷沿用）。改完落盘。
Future<TtsCharacterEdit> editMangaCharacter(
  TtsCtlDeps deps,
  MangaAudioVolume volume,
  String rawName,
  Map<String, Object?> body,
) async {
  final MangaAudioScript script = volume.script;
  final String name = ttsSpeakerFromWire(rawName.trim());
  final Map<String, TtsCastCharacter> roster = mergedMangaRoster(
    series: volume.series?.roster ?? const <String, TtsCastCharacter>{},
    volume: script.roster,
  );
  final bool isNarrator = name == kTtsNarrator;
  if (!isNarrator &&
      !roster.containsKey(name) &&
      !script.lines.any((MangaScriptLine l) => l.speaker == name)) {
    throw CtlFailure.notFound('角色表里没有「$rawName」');
  }
  final String? renameRaw = body['rename'] == null
      ? null
      : '${body['rename']}'.trim();
  final bool hasVoice = body.containsKey('voice');
  if (renameRaw == null && !hasVoice) {
    throw const CtlFailure.badRequest('没有要改的字段（rename / voice）');
  }
  String? voice;
  CastLineKind? kind;
  bool seriesScope = false;
  if (hasVoice) {
    final String v = '${body['voice'] ?? ''}'.trim();
    voice = v.isEmpty ? null : v;
    if (voice != null && !deps.voiceIds().contains(voice)) {
      throw CtlFailure.badRequest('没有声音「$voice」（见 tts voices / 制作台的声音列表）');
    }
    final Object? kindRaw = body['kind'];
    if (kindRaw != null && !isNarrator) {
      kind = CastLineKind.parse('$kindRaw'.trim());
      if (kind == null || kind == CastLineKind.skip) {
        throw const CtlFailure.badRequest('kind 应为会发声的台词类型');
      }
    }
    final String scope = '${body['scope'] ?? 'volume'}'.trim();
    if (scope != 'volume' && scope != 'series') {
      throw const CtlFailure.badRequest('scope 只能是 volume 或 series');
    }
    seriesScope = scope == 'series';
    if (seriesScope && volume.seriesKey == null) {
      throw const CtlFailure.rejected('这一卷不属于任何系列，只能 scope=volume');
    }
  }
  if (renameRaw != null) {
    if (isNarrator) throw const CtlFailure.badRequest('旁白不能改名');
    if (renameRaw.isEmpty) throw const CtlFailure.badRequest('rename 不能为空');
  }

  String current = name;
  int renamed = 0;
  if (renameRaw != null) {
    final String to = ttsSpeakerFromWire(renameRaw);
    if (to == name) throw const CtlFailure.badRequest('新名字与原名相同');
    // 只改本卷（与制作台改名的本卷部分是同一个实现）。行上的人名指代记的是系列
    // 角色名，不跟着改——系列档案没动，它们照旧有效。
    renamed += script.renameCharacter(name, to, known: roster[name]);
    current = to;
  }

  void assign(CastVoiceAssignment target) {
    if (isNarrator || current == kTtsNarrator) {
      target.narrationVoice = voice;
    } else if (kind != null) {
      final Map<CastLineKind, String> kinds = target.byCharacterKind
          .putIfAbsent(current, () => <CastLineKind, String>{});
      if (voice == null) {
        kinds.remove(kind);
      } else {
        kinds[kind] = voice;
      }
      if (kinds.isEmpty) target.byCharacterKind.remove(current);
    } else if (voice == null) {
      target.byCharacter.remove(current);
    } else {
      target.byCharacter[current] = voice;
    }
  }

  String? seriesRevision;
  Map<String, Object?>? seriesBefore;
  final String? seriesKey = volume.seriesKey;
  if (hasVoice && !seriesScope) assign(script.voices);
  if (hasVoice && seriesScope && seriesKey != null) {
    final SeriesCastProfile fresh = await seriesCastStoreFor(deps.appModel)
        .update(seriesKey, (SeriesCastProfile profile) {
          seriesBefore = profile.voices.copy().toJson();
          assign(profile.voices);
          seriesRevision = ttsVoicesFingerprint(profile.voices);
        });
    volume.series = fresh;
    script.series = fresh.voices;
  }
  await mangaAudioScriptStoreFor(deps.appModel).save(volume.bookKey, script);
  return TtsCharacterEdit(
    name: current,
    renamedLines: renamed,
    revision: ttsScriptFingerprint(script),
    seriesKey: seriesScope ? seriesKey : null,
    seriesRevision: seriesRevision,
    seriesBefore: seriesBefore,
  );
}

String ttsVoicesFingerprint(CastVoiceAssignment voices) =>
    sha1.convert(utf8.encode(jsonEncode(voices.toJson()))).toString();

void _assignInPlace(CastVoiceAssignment target, CastVoiceAssignment source) {
  target
    ..defaultVoice = source.defaultVoice
    ..narrationVoice = source.narrationVoice;
  target.byCharacter
    ..clear()
    ..addAll(source.byCharacter);
  target.byCharacterKind
    ..clear()
    ..addAll(source.byCharacterKind);
  target.retryVoices
    ..clear()
    ..addAll(source.retryVoices);
}

/// 撤销角色编辑。与其它卷共享的系列声音必须在系列存储的 update 里比较并恢复。
Future<OpUndoOutcome> revertMangaCharacterEdit(
  TtsCtlDeps deps,
  Map<String, Object?> payload,
  Set<String> fields,
) async {
  final String bookKey = '${payload['bookKey']}';
  if (deps.annotateTasks().isRunning(bookKey)) {
    return const OpUndoOutcome.failed('这一卷正在标注，结束后再撤销');
  }
  final MangaAudioScriptStore store = mangaAudioScriptStoreFor(deps.appModel);
  final MangaAudioScript current = await store.load(bookKey);
  if (payload['expected'] case final Map expected) {
    _restoreScriptEdit(current, payload['before']! as Map, expected, fields);
    if (fields.contains('series.voices') && payload['seriesKey'] is String) {
      await seriesCastStoreFor(deps.appModel).update(
        payload['seriesKey']! as String,
        (SeriesCastProfile p) {
          _assignInPlace(
            p.voices,
            CastVoiceAssignment.fromJson(
              _mergeChanged(
                p.voices.toJson(),
                payload['seriesBefore']! as Map,
                payload['seriesExpected']! as Map,
                nested: true,
              ),
            ),
          );
        },
      );
    }
    await store.save(bookKey, current);
    return const OpUndoOutcome.done();
  }
  // 旧记录只有整份指纹。
  if (ttsScriptFingerprint(current) != payload['revision']) {
    return const OpUndoOutcome.superseded('演出稿之后又被改过，没有覆盖');
  }
  final Object? seriesKey = payload['seriesKey'];
  final Object? seriesRevision = payload['seriesRevision'];
  if (seriesKey is String && seriesRevision is String) {
    bool superseded = false;
    await seriesCastStoreFor(deps.appModel).update(seriesKey, (
      SeriesCastProfile profile,
    ) {
      if (ttsVoicesFingerprint(profile.voices) != seriesRevision) {
        superseded = true;
        return;
      }
      _assignInPlace(
        profile.voices,
        CastVoiceAssignment.fromJson(payload['seriesBefore']),
      );
    });
    if (superseded) {
      return const OpUndoOutcome.superseded('系列的声音指派之后又被改过，没有覆盖');
    }
  }
  await store.save(bookKey, MangaAudioScript.fromJson(payload['before']));
  return const OpUndoOutcome.done();
}

// ─────────────────────────────────────────────────────────────────────────
// 标注
// ─────────────────────────────────────────────────────────────────────────

/// 标注前的快照（演出稿 + 失败账本落盘 JSON）。
Future<Map<String, Object?>> captureMangaAnnotateSnapshot(
  TtsCtlDeps deps,
  String bookKey,
) async => <String, Object?>{
  'script': (await mangaAudioScriptStoreFor(
    deps.appModel,
  ).load(bookKey)).toJson(),
  'ledger': (await mangaAnnotationLedgerStoreFor(
    deps.appModel,
  ).load(bookKey)).toJson(),
};

String ttsAnnotateRunId(MangaAnnotateTask task) =>
    '${task.bookKey}@${task.startedAt.millisecondsSinceEpoch}';

/// 演出稿与账本此刻的指纹：撤销标注前据此判断「之后又被改过没有」。
Future<String> mangaAnnotationRevision(TtsCtlDeps deps, String key) async =>
    _annotationRevision(await captureMangaAnnotateSnapshot(deps, key));

String _annotationRevision(Map<String, Object?> snapshot) =>
    sha1.convert(utf8.encode(jsonEncode(snapshot))).toString();

/// 撤销「发起标注」：还在跑就先取消并等它停下；然后（标完之后没被改过时）把演出稿与
/// 失败账本放回标注前的样子。系列档案里学到的角色不撤（只增不改，下一卷照样有用）。
Future<OpUndoOutcome> revertMangaAnnotate(
  TtsCtlDeps deps,
  Map<String, Object?> payload,
  Set<String> fields,
) async {
  final String bookKey = '${payload['bookKey']}';
  final String runId = '${payload['runId']}';
  final MangaAnnotateTasks tasks = deps.annotateTasks();
  final MangaAnnotateTask? running = tasks.runningFor(bookKey);
  if (running != null) {
    if (ttsAnnotateRunId(running) != runId) {
      return const OpUndoOutcome.superseded('这一卷正在跑另一次标注，没有动它');
    }
    tasks.cancel(bookKey);
    await running.finished;
  }
  return runMangaUndo(deps, payload, () async {
    final MangaAnnotateTask? task = tasks.taskFor(bookKey);
    if (task == null || ttsAnnotateRunId(task) != runId) {
      return const OpUndoOutcome.superseded('标注任务已被替换或应用已重启');
    }
    final OpUndoOutcome outcome = await restoreMangaAnnotation(
      deps,
      bookKey,
      deps.annotateResults[task],
      fields,
    );
    if (outcome.status == OpUndoStatus.done) deps.annotateResults[task] = null;
    return outcome;
  });
}

/// 标注撤销拥有的内容。
const Set<String> mangaAnnotationFields = <String>{
  'script',
  'annotationLedger',
};

/// 把演出稿与账本一次放回 [before]（[captureMangaAnnotateSnapshot] 抓的，另带标完那一刻的
/// `revision`）；标完之后又被改过就不覆盖。app 标的与外部 AI 提交的共用。在 [runMangaUndo]
/// 里调。
Future<OpUndoOutcome> restoreMangaAnnotation(
  TtsCtlDeps deps,
  String bookKey,
  Map<Object?, Object?>? before,
  Set<String> fields,
) async {
  if (before == null) {
    return const OpUndoOutcome.superseded('标注之后演出稿或账本又被改过，没有覆盖');
  }
  final MangaAudioScript script = MangaAudioScript.fromJson(before['script']);
  final MangaAnnotationLedger ledger = MangaAnnotationLedger.fromJson(
    before['ledger'],
  );
  final Map<String, Object?> now = await captureMangaAnnotateSnapshot(
    deps,
    bookKey,
  );
  // 上次撤到一半断电、重启后接着做完了：已经是标注前的样子。
  if (jsonEncode(now) ==
      jsonEncode(<String, Object?>{
        'script': script.toJson(),
        'ledger': ledger.toJson(),
      })) {
    return const OpUndoOutcome.done();
  }
  if (before['revision'] != _annotationRevision(now)) {
    return const OpUndoOutcome.superseded('标注之后演出稿或账本又被改过，没有覆盖');
  }
  final bool withLedger = fields.contains('annotationLedger');
  if (fields.contains('script')) {
    await mangaAudioScriptStoreFor(
      deps.appModel,
    ).save(bookKey, script, ledger: withLedger ? ledger : null);
  } else if (withLedger) {
    await mangaAnnotationLedgerStoreFor(deps.appModel).save(bookKey, ledger);
  }
  return const OpUndoOutcome.done();
}

// ─────────────────────────────────────────────────────────────────────────
// 单句换种子重生成
// ─────────────────────────────────────────────────────────────────────────

/// 这一卷撤销用的旧音频备份目录（单句重生成一份一个文件；批量操作一份一个子目录，
/// 见 `ctl_tts_batch.dart`）。
Directory mangaCtlBackupDir(AppModel appModel, String bookKey) => Directory(
  p.join(
    mangaAudioRoot(appModel).path,
    '_undo',
    sha1.convert(utf8.encode(bookKey)).toString(),
  ),
);

/// 重生成前的快照：清单里这一句、演出稿这一行、未配音账本里这一句（占位时才有）。
Future<Map<String, Object?>> captureMangaRegenSnapshot(
  TtsCtlDeps deps,
  String bookKey,
  String lineId,
) async {
  final File manifestFile = (await mangaAudioEditTarget(
    deps.appModel,
    bookKey,
  )).manifestFile;
  final MangaRenderManifest? manifest = await MangaRenderManifest.load(
    manifestFile,
  );
  final MangaScriptLine? scriptLine = (await mangaAudioScriptStoreFor(
    deps.appModel,
  ).load(bookKey)).lineById(lineId);
  final CastVoicingLedger ledger = await ttsVoicingStoreFor(
    deps.appModel,
  ).load(bookKey);
  MangaRenderedLine? rendered;
  for (final MangaRenderedLine l in manifest?.lines ?? <MangaRenderedLine>[]) {
    if (l.lineId == lineId) rendered = l;
  }
  return <String, Object?>{
    'manifest': manifestFile.path,
    'oldLine': rendered?.toJson(),
    'oldScriptLine': scriptLine?.toJson(),
    'ledgerEntry': ledger.entries[lineId]?.toJson(),
  };
}

/// 换种子重生成并直接保留（AI 听不了候选；撤回 = 撤销这次操作）。保留前把旧音频
/// 备份起来供撤销放回。
Future<Map<String, Object?>> regenerateAndKeepMangaLine(
  TtsCtlDeps deps,
  MangaAudioVolume volume, {
  required MangaAudioEditTarget target,
  required String lineId,
  required int? seed,
}) async {
  final AppModel appModel = deps.appModel;
  final String bookKey = volume.bookKey;
  final MangaScriptLine? line = volume.script.lineById(lineId);
  if (line == null) throw CtlFailure.notFound('演出稿里没有这一句：$lineId');
  final File manifestFile = target.manifestFile;
  final MangaRenderManifest? manifest = await MangaRenderManifest.load(
    manifestFile,
  );
  MangaRenderedLine? old;
  for (final MangaRenderedLine l in manifest?.lines ?? <MangaRenderedLine>[]) {
    if (l.lineId == lineId) old = l;
  }
  if (manifest == null || old == null) {
    throw const CtlFailure.rejected('这一句还没生成过，先整卷生成（tts render）');
  }
  final String? voice = deps.defaultVoiceFor(bookKey);
  if (voice == null) {
    throw const CtlFailure.rejected('没有可用的声音（先在朗读设置里选一个声音）');
  }
  if (seed != null && (seed < 0 || seed > MangaScriptLimits.maxSeed)) {
    throw const CtlFailure.badRequest(
      'seed 应为 0..${MangaScriptLimits.maxSeed}',
    );
  }
  final int useSeed = seed ?? math.Random().nextInt(MangaScriptLimits.maxSeed);
  final MangaRegenerateCandidate candidate;
  try {
    candidate = await deps.regenerate(
      volume,
      lineId: lineId,
      seed: useSeed,
      voice: voice,
    );
  } on MangaLineFailure catch (e) {
    throw CtlFailure(422, e.code, '重生成失败：${e.code}');
  } on TtsRenderFailure catch (e) {
    throw CtlFailure(422, e.code, '重生成失败：${e.code}');
  }

  final MangaAudioRenderer renderer = target.renderer(
    const TtsCtlNoSynthesis(),
  );
  // 旧音频备份（保留候选时清单不再引用它，会被清掉）。
  final File oldFile = File(p.join(manifestFile.parent.path, old.file));
  String? backup;
  if (await oldFile.exists()) {
    final Directory dir = mangaCtlBackupDir(appModel, bookKey);
    await dir.create(recursive: true);
    backup = '${DateTime.now().microsecondsSinceEpoch}-${old.file}';
    await oldFile.copy(p.join(dir.path, backup));
    await pruneMangaCtlBackups(dir);
  }
  await deps.stopPlayback(<String>[bookKey]);
  final CastVoicingStore voicing = ttsVoicingStoreFor(appModel);
  final CastVoicingLedger ledger = await voicing.load(bookKey);
  final bool kept = await renderer.keepCandidate(
    script: volume.script,
    manifest: manifest,
    ledger: ledger,
    candidate: candidate,
  );
  if (!kept) {
    if (backup != null) {
      await deleteMangaFileQuietly(
        File(p.join(mangaCtlBackupDir(appModel, bookKey).path, backup)),
      );
    }
    throw CtlFailure.notFound('这一句已不在成品清单里：$lineId');
  }
  await mangaAudioScriptStoreFor(appModel).save(bookKey, volume.script);
  await voicing.save(bookKey, ledger);
  await updateMangaAudioLine(
    appModel.database,
    bookKey: bookKey,
    manifestFile: manifestFile,
    manifest: manifest,
    lineId: lineId,
  );
  return <String, Object?>{
    'key': ttsMangaWireKey(bookKey),
    'lineId': lineId,
    'seed': candidate.seed,
    if (old.seed != null) 'previousSeed': old.seed,
    'durationMs': candidate.durationMs,
    'voice': candidate.voice,
    'text': candidate.text,
    'file': candidate.file,
    if (backup != null) 'backup': backup,
  };
}

/// 清单用落盘键，演出稿用同一套键加 script 前缀。换本地音频不改种子或台词。
const Set<String> mangaReplacementFields = <String>{
  'manifest.f',
  'manifest.ms',
  'manifest.ph',
  'manifest.voice',
  'manifest.seed',
  'manifest.shape',
  'manifest.dir',
  'script.audio',
  'ledger',
};
const Set<String> mangaRegenFields = <String>{
  ...mangaReplacementFields,
  'manifest.t',
  'manifest.sp',
  'script.seed',
};

/// 只覆盖本操作声明的字段。前态没有键时清掉对应新值。
Map<String, Object?> restoreMangaFields(
  Map<String, Object?> current,
  Map<String, Object?> before,
  Set<String> fields,
  String scope,
) {
  for (final String field in fields) {
    if (!field.startsWith('$scope.')) continue;
    final String key = field.substring(scope.length + 1);
    if (before.containsKey(key)) {
      current[key] = before[key];
    } else {
      current.remove(key);
    }
  }
  return current;
}

/// 新凭据核对所有归属字段。旧凭据及异步批量任务另由调用方核对文件及种子。
bool mangaManifestMatches(
  MangaRenderedLine line,
  Object? expected,
  Set<String> fields,
) {
  if (expected is! Map) return true;
  final Map<String, Object?> current = line.toJson();
  for (final String field in fields) {
    if (!field.startsWith('manifest.')) continue;
    final String key = field.substring('manifest.'.length);
    if (!_same(current[key], expected[key])) return false;
  }
  return true;
}

/// 撤销「单句重生成」：清单里这一句还是这次的候选文件时，把备份的旧音频放回去，清单、
/// 演出稿这一行、未配音账本都恢复到重生成之前。
Future<OpUndoOutcome> revertMangaRegen(
  TtsCtlDeps deps,
  Map<String, Object?> payload,
  Set<String> fields,
) async {
  final AppModel appModel = deps.appModel;
  final String bookKey = '${payload['bookKey']}';
  final String lineId = '${payload['lineId']}';
  final MangaRenderedLine? oldLine = MangaRenderedLine.fromJson(
    payload['oldLine'],
  );
  if (oldLine == null) return const OpUndoOutcome.failed('没有旧音频的记录');
  final TtsRenderJob? job = deps.renderQueue().latestFor(bookKey);
  if (job != null && !job.isTerminal) {
    return const OpUndoOutcome.failed('这一卷正在生成，结束后再撤销');
  }
  final MangaAudioEditTarget target = await mangaUndoTarget(
    appModel,
    bookKey,
    payload['manifest'],
  );
  final File manifestFile = target.manifestFile;
  final MangaRenderManifest? manifest = await MangaRenderManifest.load(
    manifestFile,
  );
  MangaRenderedLine? current;
  for (final MangaRenderedLine l in manifest?.lines ?? <MangaRenderedLine>[]) {
    if (l.lineId == lineId) current = l;
  }
  final MangaAudioScriptStore scripts = mangaAudioScriptStoreFor(appModel);
  final MangaAudioScript script = await scripts.load(bookKey);
  final MangaScriptLine? before = MangaScriptLine.fromJson(
    payload['oldScriptLine'],
  );
  final MangaScriptLine? now = script.lineById(lineId);
  final CastVoicingStore voicing = ttsVoicingStoreFor(appModel);
  final CastVoicingLedger ledger = await voicing.load(bookKey);
  if (manifest == null ||
      current == null ||
      current.file != payload['file'] ||
      !mangaManifestMatches(current, payload['expectedLine'], fields) ||
      before == null ||
      now == null ||
      now.seed != payload['seed'] ||
      now.audio is! MangaSynthesized ||
      ledger.entries.containsKey(lineId)) {
    return const OpUndoOutcome.superseded('这一句之后又重新生成过，没有覆盖');
  }
  final Object? backup = payload['backup'];
  final File? backupFile = backup is String
      ? File(p.join(mangaCtlBackupDir(appModel, bookKey).path, backup))
      : null;
  if (backupFile == null || !await backupFile.exists()) {
    return const OpUndoOutcome.failed('旧音频备份已清理，恢复不了');
  }
  await deps.stopPlayback(<String>[bookKey]);
  await backupFile.copy(p.join(manifestFile.parent.path, oldLine.file));
  manifest.replaceLine(
    lineId,
    (MangaRenderedLine row) => MangaRenderedLine.fromJson(
      restoreMangaFields(row.toJson(), oldLine.toJson(), fields, 'manifest'),
    )!,
  );
  await manifest.save(manifestFile);

  script.replaceLine(
    lineId,
    (MangaScriptLine l) => MangaScriptLine.fromJson(
      restoreMangaFields(l.toJson(), before.toJson(), fields, 'script'),
    )!,
  );
  await scripts.save(bookKey, script);
  final CastVoicingEntry? entry = CastVoicingEntry.fromJson(
    payload['ledgerEntry'],
  );
  if (entry != null && fields.contains('ledger')) {
    ledger.entries[lineId] = entry;
    await voicing.save(bookKey, ledger);
  }
  await updateMangaAudioLine(
    appModel.database,
    bookKey: bookKey,
    manifestFile: manifestFile,
    manifest: manifest,
    lineId: lineId,
  );
  await target.renderer(const TtsCtlNoSynthesis()).sweepUnreferenced(manifest);
  await deleteMangaFileQuietly(backupFile);
  return const OpUndoOutcome.done();
}

/// 每卷备份最多留 [kMangaRegenBackupLimit] 份（单句的文件与批量的子目录各算一份，按
/// 名字里的时间戳从新到旧）；更旧的删掉，那几次撤销报「备份已清理」。
Future<void> pruneMangaCtlBackups(Directory dir) async {
  final List<FileSystemEntity> entries =
      <FileSystemEntity>[
        for (final FileSystemEntity e in dir.listSync())
          if (e is File || e is Directory) e,
      ]..sort(
        (FileSystemEntity a, FileSystemEntity b) =>
            p.basename(b.path).compareTo(p.basename(a.path)),
      );
  for (final FileSystemEntity stale in entries.skip(kMangaRegenBackupLimit)) {
    if (stale is File) {
      await deleteMangaFileQuietly(stale);
    } else {
      try {
        await stale.delete(recursive: true);
      } on FileSystemException {
        // 被占用（Windows）：留着，下次修剪再删。
      }
    }
  }
}

Future<void> deleteMangaFileQuietly(File f) async {
  try {
    if (await f.exists()) await f.delete();
  } on FileSystemException {
    // 被占用（Windows）：留着，下次修剪再删。
  }
}

/// 保留候选 / 清理只动文件与清单，不合成。
class TtsCtlNoSynthesis implements MangaRenderBackend {
  const TtsCtlNoSynthesis();

  @override
  int get parallelism => 1;

  @override
  String get shapeVersion => throw UnsupportedError('no synthesis here');

  @override
  Future<int> synthesizeLine({
    required String voice,
    required int seed,
    required List<String> segments,
    required CastLineDirection direction,
    required String outputPath,
    required TtsRenderCancelToken cancel,
  }) => throw UnsupportedError('no synthesis here');

  @override
  Future<String?> directionKey({
    required String voice,
    required CastLineDirection direction,
  }) async => null;

  @override
  Future<int> cutClip({
    required MangaAudiobookClip clip,
    required String outputPath,
    required TtsRenderCancelToken cancel,
  }) => throw UnsupportedError('no synthesis here');

  @override
  Future<int> writeSilence({required int ms, required String outputPath}) =>
      throw UnsupportedError('no synthesis here');

  @override
  Future<int> shapeLocalAudio({
    required String sourcePath,
    required String outputPath,
    required TtsRenderCancelToken cancel,
  }) => throw UnsupportedError('no synthesis here');

  @override
  Future<void> prepare({
    required List<MangaRenderItem> items,
    required TtsRenderCancelToken cancel,
  }) async {}

  @override
  bool get canCloneNarrator => false;

  @override
  Future<bool> prepareNarrator({
    required MangaNarratorVoice narrator,
    required TtsRenderCancelToken cancel,
  }) async => false;
}
