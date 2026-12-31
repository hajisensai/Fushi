import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:fushi_asr_core/asr_core.dart'
    show AsrLanguage, AsrTranscriptionService;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        EpubBookRow,
        FushiDatabase,
        copyFileToDisk,
        createScratchTemp,
        rootRegistry;
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart'
    show
        AudiobookAlignmentCancelled,
        preferredTranscriptExportPath,
        serializeAudioCuesToSrt;
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart';
import 'package:fushi_engine/media/manga/manga_json_background.dart'
    show readMangaJsonInBackground;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/models/content_language.dart'
    show resolveContentLanguage;
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart'
    show MangaRenderedLine;
import 'package:fushi_engine/tts/render/tts_render_queue.dart'
    show TtsRenderCancelToken, TtsRenderCancelled;
import 'package:path/path.dart' as p;

import 'package:fushi/src/asr_host/apple_speech_transcription_service.dart';
import 'package:fushi/src/asr_host/asr_ai_hosts.dart';
import 'package:fushi/src/asr_host/asr_host.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_pipeline.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_webview_render.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/finished_transcript_lookup.dart';
import 'package:fushi/src/media/audiobook/lyrics_cue_text.dart';
import 'package:fushi/src/media/audiobook/mining_audio_clip.dart';
import 'package:fushi/src/media/audiobook/remote/audiobook_remote_playback.dart'
    show AudiobookTrackInput;
import 'package:fushi/src/media/audiobook/tts/studio/audiobook_export_audio_plan.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audiobook_m4b_export_flow.dart'
    show audiobookReencodeMessage;
import 'package:fushi/src/media/audiobook/tts/studio/tts_audiobook_export.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart'
    show loadEpubForStudio;
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_text.dart'
    show ttsAudiobookExportFailureText;
import 'package:fushi/src/media/manga/audio/manga_audio_clip_export.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_library.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_playback_driver.dart';
import 'package:fushi/src/media/manga/reader/manga_page_provider.dart';
import 'package:fushi/src/media/manga/reader/manga_resource_url.dart'
    show mangaImageRelativePath;
import 'package:fushi/src/media/manga/reader/page/manga_page_scratch_io.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_export_target.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/ctl_library_tasks.dart';
import 'package:fushi/src/ops/ctl_tts_support.dart' show ttsMangaBookRow;
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/ops/op_task_status.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show readerThemeColorsOf;
import 'package:fushi/src/storage/storage_entity_identity.dart';

/// 有声书导出的操作实现（声明见 [AudiobookExportOps]）：整本 M4B、整本 SRT、转录结果、句子列表、
/// 片段视频，以及漫画有声书一句的片段视频。
///
/// 每条都走界面背后的同一个函数：M4B = [exportTtsAudiobookM4b]，SRT =
/// [buildAudiobookSubtitleTimeline]（播放页「导出当前字幕」），转录结果 =
/// [preferredTranscriptExportPath]（转录弹层「导出 SRT」），片段 =
/// [buildAudiobookClipPlan] + [synthAudiobookClip]（阅读器「导出片段视频」），漫画片段 =
/// [exportMangaLineClipVideo]（漫画播放条）。这里只多三件事：参数里认书认句、写到调用方
/// 给的路径（[CtlExportTarget]）、长任务记进有声书任务表。
///
/// 撤销：都只写调用方给的文件，不动书库，声明为 irreversible、先确认。
List<FushiOp> buildAudiobookExportOps(OpDescribeKit kit) =>
    buildAudiobookExportOpsFor(
      AudiobookExportCtlDeps.of(kit.context),
      taskStatus: (String id) => opAudiobookTaskStatus(kit, id),
    );

/// 整本 M4B 的导出函数（[exportTtsAudiobookM4b] 的形状）。
typedef AudiobookM4bExporter =
    Future<String?> Function({
      required FushiDatabase database,
      required String bookKey,
      required String outputPath,
      required void Function(AudiobookExportProgress progress) onProgress,
      required Future<bool> Function(AudiobookExportReencode plan)
      confirmReencode,
      bool aacCompatibility,
      TtsRenderCancelToken? cancel,
    });

/// 小说片段的合成函数（[synthAudiobookClip] 的形状）。
typedef AudiobookClipSynth =
    Future<AudiobookClipPipelineResult> Function({
      required String text,
      required AudiobookTrackInput? input,
      required int startMs,
      required int endMs,
      required AudiobookClipPlan? plan,
      required AudiobookClipStyle style,
      required String basePath,
    });

/// 漫画片段的合成函数（[exportMangaLineClipVideo] 的形状）。
typedef MangaClipSynth =
    Future<({MangaAudioClipExportResult result, String? text})> Function({
      required MangaAudioRegistration? registration,
      required int lineIndex,
      required String lineId,
      required int headPadMs,
      required int tailPadMs,
      required Future<Uint8List?> Function(int page) pageBytes,
      required Directory workDir,
    });

/// 实现用到的依赖（测试换成假件，不必起 ffmpeg / WebView）。
class AudiobookExportCtlDeps {
  const AudiobookExportCtlDeps({
    required this.gates,
    required this.database,
    required this.tasks,
    required this.playing,
    required this.style,
    required this.playingMangaLine,
    required this.mangaPadsMs,
    required this.transcribeJobs,
    required this.finishedTranscript,
    this.exportM4b = exportTtsAudiobookM4b,
    this.synthClip = synthAudiobookClip,
    this.synthMangaClip = exportMangaLineClipVideo,
    this.missingRuntime = probeAudiobookClipMissingRuntime,
    this.probeDurations,
  });

  factory AudiobookExportCtlDeps.of(OpContext context) {
    AppModel app() => context.appModel;
    AudiobookSession session() =>
        context.ref.read(audiobookHostProvider).audiobookSession;
    return AudiobookExportCtlDeps(
      gates: context.gates,
      database: () => app().database,
      tasks: () => LibraryCtlTaskRegistry.instance,
      playing: () {
        final String? key = session().book?.bookKey;
        final AudioCue? cue = session().controller?.currentCue;
        return key == null || cue == null ? null : (stateKey: key, cue: cue);
      },
      style: (String? language) => audiobookClipStyleFor(
        colors: readerThemeColorsOf(context.ref.read(themeProvider)),
        settings: ReaderFushiSource.resolveEffectiveReaderSettings(app()),
        contentLanguage: resolveContentLanguage(
          explicit: language,
          globalDefault: app().defaultContentLanguage,
        ),
      ),
      playingMangaLine: (String bookKey) {
        final AudiobookSessionCompanion? driver = session().companion;
        return driver is MangaAudioPlaybackDriver && driver.bookKey == bookKey
            ? driver.displayedLineIndex
            : null;
      },
      mangaPadsMs: () => (
        head: context.preferences.miningAudioHeadPadMs,
        tail: context.preferences.miningAudioTailPadMs,
      ),
      transcribeJobs: () async {
        // 没有设备端转录的平台不建队列。
        if (!isAsrSupported) return const <AudiobookTranscribeJob>[];
        final AudiobookTranscribeImportQueue queue =
            app().audiobookTranscribeImportQueue;
        await queue.load();
        return queue.jobs;
      },
      finishedTranscript: (List<String> audio, AsrLanguage? language) =>
          findFinishedTranscript(
            audioPaths: audio,
            language: language,
            services: <AsrTranscriptionService>[
              createAsrTranscriptionService(),
              AppleSpeechTranscriptionService(),
              createAppCloudTranscriptionService(context.preferences),
            ],
          ),
    );
  }

  final OpGates gates;
  final FushiDatabase Function() database;
  final LibraryCtlTaskRegistry Function() tasks;

  /// 正在放（或停在）的有声书与那一句；没有会话 / 停在句间为 null。
  final ({String stateKey, AudioCue cue})? Function() playing;

  /// 片段画面的样式；参数是书自带的内容语言。
  final AudiobookClipStyle Function(String? language) style;

  /// 这一卷漫画正在放的句子（清单行下标）；没在放为 null。
  final int? Function(String bookKey) playingMangaLine;

  /// 漫画句子音频的前后留白（制卡设置里的那一对）。
  final ({int head, int tail}) Function() mangaPadsMs;

  /// 转录队列里的任务。
  final Future<List<AudiobookTranscribeJob>> Function() transcribeJobs;

  /// 这组音频转完的字幕（各引擎里找）；语言为 null = 最近转完的那份。
  final Future<FinishedTranscript?> Function(
    List<String> audio,
    AsrLanguage? language,
  )
  finishedTranscript;

  final AudiobookM4bExporter exportM4b;
  final AudiobookClipSynth synthClip;
  final MangaClipSynth synthMangaClip;

  /// 渲画面缺哪个 WebView 运行时；null = 都有。
  final Future<AudiobookClipMissingRuntime?> Function() missingRuntime;

  /// 探测各音频文件时长（null = 真的 ffmpeg 探测）。
  final Future<List<int>> Function(List<String> files)? probeDurations;
}

/// `audiobook.cues` 一次最多给这么多句。
const int kAudiobookCuesMaxLimit = 1000;
const int _kCuesDefaultLimit = 100;

@visibleForTesting
List<FushiOp> buildAudiobookExportOpsFor(
  AudiobookExportCtlDeps deps, {
  required Future<OpTaskStatus> Function(String id) taskStatus,
}) {
  final _AudiobookExportCtl ctl = _AudiobookExportCtl(deps);
  final OpGate books = deps.gates.module(
    LibraryCtlKind.audiobook.module,
    '书架模块已在设置里关闭',
  );
  return <FushiOp>[
    AudiobookExportOps.m4b.bind(
      availability: books,
      handler: ctl.m4b,
      taskStatus: taskStatus,
      taskIdOf: opTaskIdFromId,
    ),
    AudiobookExportOps.srt.bind(availability: books, handler: ctl.srt),
    AudiobookExportOps.transcript.bind(
      availability: books,
      handler: ctl.transcript,
    ),
    AudiobookExportOps.cues.bind(availability: books, handler: ctl.cues),
    AudiobookExportOps.clip.bind(
      availability: books,
      handler: ctl.clip,
      taskStatus: taskStatus,
      taskIdOf: opTaskIdFromId,
    ),
    AudiobookExportOps.mangaClip.bind(
      availability: deps.gates.module(ModuleId.manga, '漫画模块已在设置里关闭'),
      handler: ctl.mangaClip,
      taskStatus: taskStatus,
      taskIdOf: opTaskIdFromId,
    ),
  ];
}

/// 导出任务的失败原因 → 文案。
String _describe(Object error) => switch (error) {
  CtlFailure(:final String? message, :final String code) => message ?? code,
  AudiobookExportFailure(:final String code, :final String message) =>
    ttsAudiobookExportFailureText(code, message),
  _ => '$error',
};

class _AudiobookExportCtl {
  const _AudiobookExportCtl(this.deps);

  final AudiobookExportCtlDeps deps;

  FushiDatabase get _db => deps.database();
  AudiobookRepository get _repo => AudiobookRepository(_db);

  // ── 认书、认输出路径 ─────────────────────────────────────────────────

  /// 条目键 → 有声书。独立字幕书的生成正文（`book:`）换算成那本字幕书，与挂载 / 转录
  /// 入口同一条口径。
  Future<AudiobookSessionRecord> _record(OpArgs args) async {
    final String raw = args.requiredText(AudiobookExportOps.key);
    final LibraryCtlKey? key = LibraryCtlKey.tryParse(raw);
    if (key == null) {
      throw CtlFailure.badRequest('条目键「$raw」格式不对（见 library ls）');
    }
    final bool exists;
    final AudiobookSessionRecord? record;
    switch (key.store) {
      case LibraryCtlStore.book:
        exists = await _db.getEpubBook(key.id) != null;
        record = exists ? await _repo.resolveReaderBook(key.id) : null;
      case LibraryCtlStore.srt:
        record = await _repo.resolveSrtBook(key.id);
        exists = record != null;
      default:
        throw const CtlFailure.rejected('有声书只挂在书（book:）或字幕书（srt:）上');
    }
    // 上锁（未解锁）的作品与「没有」回同一句话（[MediaVisibility]，与列库同一个口径），且先于
    // 「没有有声书」判：否则那句话就说出了它在库里。正文书与它配对的字幕书任一上锁都算，换
    // 一种键的写法绕不过去。
    final MediaVisibility visibility = await MediaVisibility.load(_db);
    final String? bookKey = record?.identity.bookKey;
    final String? srtUid = record?.srtBook?.uid;
    if (!exists ||
        (key.store == LibraryCtlStore.book && visibility.hidesBook(key.id)) ||
        (key.store == LibraryCtlStore.srt && visibility.hidesSrtBook(key.id)) ||
        (bookKey != null && visibility.hidesBook(bookKey)) ||
        (srtUid != null && visibility.hidesSrtBook(srtUid))) {
      throw CtlFailure.notFound('书架里没有 ${key.wire}');
    }
    if (record?.playbackAudiobook == null) {
      throw CtlFailure.notFound('${key.wire} 没有有声书');
    }
    return record!;
  }

  /// 这本有声书自己的文件：导出一律不许写到它们上面。
  List<String> _ownFiles(AudiobookSessionRecord record) => <String>[
    ...?record.playbackAudiobook?.audioPaths,
    ?record.playbackAudiobook?.alignmentPath,
    ?record.srtBook?.srtPath,
  ];

  /// 这本有声书在任务表里的键：同一本书的两种写法得到同一个键，导出与挂载 / 重新匹配
  /// 不会同时跑。
  String _wire(AudiobookSessionRecord record) =>
      switch (record.identity.binding) {
        BookTextBinding(:final String bookKey) => LibraryCtlKey(
          LibraryCtlStore.book,
          bookKey,
        ).wire,
        StandaloneSrtTextBinding() => LibraryCtlKey(
          LibraryCtlStore.srt,
          record.stateKey,
        ).wire,
      };

  /// 输出路径（规则见 [CtlExportTarget.resolve]）。[sources] = 这次导出自己的原件。
  Future<CtlExportTarget> _out(
    OpArgs args,
    OpParam param,
    String extension, {
    required Iterable<String> sources,
  }) => CtlExportTarget.resolve(
    raw: args.requiredText(param),
    paramName: param.name,
    extension: extension,
    overwrite: args.boolean(AudiobookExportOps.overwrite) ?? false,
    sources: sources,
    libraryFiles: () => ctlRegisteredLibraryFiles(_db),
  );

  /// 写出之前的最后一刻：已经请求取消就停，否则此后不再接受取消。
  void _commit(LibraryCtlTask task) {
    if (task.cancelRequested) throw const AudiobookAlignmentCancelled();
    task.markCommitting();
  }

  /// 起一个导出任务；`wait` 时等它结束再返回。同一本书上已有未结束任务时 409。
  Future<Object?> _start(
    OpArgs args, {
    required String kind,
    required String key,
    required Future<Map<String, Object?>> Function(LibraryCtlTask task) run,
  }) async {
    final LibraryCtlTaskRegistry registry = deps.tasks();
    final LibraryCtlTask? busy = registry.activeFor(key);
    if (busy != null) {
      throw CtlFailure.conflict('$key 上已有未结束的任务 ${busy.id}');
    }
    final LibraryCtlTask task = registry.start(
      kind: kind,
      key: key,
      run: run,
      describe: _describe,
    );
    if (args.boolean(AudiobookExportOps.wait) ?? false) await task.whenDone;
    return task.toJson();
  }

  // ── M4B ──────────────────────────────────────────────────────────────

  Future<Object?> m4b(OpArgs args) async {
    final AudiobookSessionRecord record = await _record(args);
    final String? bookKey = record.identity.bookKey;
    if (bookKey == null) {
      throw const CtlFailure.rejected(
        '只有字幕、没有正文的书导不出 M4B（章节与封面来自正文书）；字幕用 audiobook export-srt',
      );
    }
    final CtlExportTarget out = await _out(
      args,
      AudiobookExportOps.m4bOut,
      '.m4b',
      sources: _ownFiles(record),
    );
    final bool reencode = args.boolean(AudiobookExportOps.reencode) ?? false;
    final bool aac = args.boolean(AudiobookExportOps.aacCompatibility) ?? false;
    if (aac && !reencode) {
      throw const CtlFailure.badRequest(
        'aacCompatibility 要重新编码，连同 reencode=true',
      );
    }
    final FushiDatabase db = _db;
    return _start(
      args,
      kind: 'export_m4b',
      key: _wire(record),
      run: (LibraryCtlTask task) async {
        final TtsRenderCancelToken cancel = TtsRenderCancelToken();
        task.onCancel(cancel.cancel);
        final int bytes = await out.publish((File draft) async {
          String? refused;
          final String? written;
          try {
            written = await deps.exportM4b(
              database: db,
              bookKey: bookKey,
              outputPath: draft.path,
              aacCompatibility: aac,
              onProgress: (AudiobookExportProgress progress) => task.report(
                phase: progress.phase.name,
                progress: progress.fraction,
              ),
              confirmReencode: (AudiobookExportReencode plan) async {
                if (reencode) return true;
                refused = audiobookReencodeMessage(plan);
                return false;
              },
              cancel: cancel,
            );
          } on TtsRenderCancelled {
            throw const AudiobookAlignmentCancelled();
          }
          if (written == null) {
            throw CtlFailure(
              422,
              'audiobook_needs_reencode',
              '${refused ?? ''}\n同意重新编码就带 reencode=true 再导出'.trim(),
            );
          }
        }, beforeCommit: () => _commit(task));
        return <String, Object?>{
          'key': _wire(record),
          'path': out.path,
          'bytes': bytes,
        };
      },
    );
  }

  // ── SRT 与句子列表 ───────────────────────────────────────────────────

  /// 有声书的句子，按音频文件再按开始时间排（`index` 就是这个顺序里的下标）。
  Future<List<AudioCue>> _sortedCues(AudiobookSessionRecord record) async {
    final List<AudioCue> cues = List<AudioCue>.of(await _repo.cuesOf(record))
      ..sort((AudioCue a, AudioCue b) {
        final int byFile = a.audioFileIndex.compareTo(b.audioFileIndex);
        return byFile != 0 ? byFile : a.startMs.compareTo(b.startMs);
      });
    if (cues.isEmpty) {
      throw CtlFailure.rejected('${_wire(record)} 还没有字幕（先挂字幕或转录）');
    }
    return cues;
  }

  Future<Object?> srt(OpArgs args) async {
    final AudiobookSessionRecord record = await _record(args);
    final List<String> audio =
        record.playbackAudiobook?.audioPaths ?? const <String>[];
    final CtlExportTarget out = await _out(
      args,
      AudiobookExportOps.srtOut,
      '.srt',
      sources: _ownFiles(record),
    );
    final List<AudioCue> timeline;
    try {
      timeline = await buildAudiobookSubtitleTimeline(
        cues: await _sortedCues(record),
        audioPaths: audio,
        probeDurations: deps.probeDurations,
      );
    } on AudiobookExportFailure catch (e) {
      throw CtlFailure(422, 'audiobook_export_failed', _describe(e));
    }
    final int bytes = await out.publish(
      (File draft) =>
          draft.writeAsString(serializeAudioCuesToSrt(timeline), flush: true),
    );
    return <String, Object?>{
      'key': _wire(record),
      'path': out.path,
      'bytes': bytes,
      'cues': timeline.length,
    };
  }

  // ── 还没挂到书上的转录结果 ───────────────────────────────────────────

  Future<Object?> transcript(OpArgs args) async {
    final String? jobId = args.text(AudiobookExportOps.job);
    final List<String> given = args.strings(AudiobookExportOps.audio);
    if ((jobId == null) == given.isEmpty) {
      throw const CtlFailure.badRequest('job / audio 恰给一个');
    }
    final String? tag = args.text(AudiobookExportOps.language);
    final AsrLanguage? language = AsrLanguage.fromBookLanguage(tag);
    if (tag != null && language == null) {
      throw CtlFailure.badRequest('没有「$tag」的语音模型（用 ja / en / zh 这样的标签）');
    }
    final MediaVisibility visibility = await MediaVisibility.load(_db);
    final List<String> audio;
    final CtlFailure missing;
    if (jobId == null) {
      for (final String path in given) {
        if (!p.isAbsolute(path)) {
          throw CtlFailure.badRequest('audio 应为绝对路径，收到「$path」');
        }
      }
      audio = given.map(p.normalize).toList();
      missing = const CtlFailure.notFound('这组音频没有转完的字幕（文件要在原处、顺序与转录时一致）');
    } else {
      final AudiobookTranscribeJob? job = (await deps.transcribeJobs())
          .where((AudiobookTranscribeJob j) => j.id == jobId)
          .firstOrNull;
      if (job == null ||
          <String?>[job.targetBookKey, job.resultKey].nonNulls.any(
            (String k) => visibility.hidesBook(k) || visibility.hidesSrtBook(k),
          )) {
        throw CtlFailure.notFound('没有这个转录任务：$jobId');
      }
      audio = job.audioPaths;
      missing = CtlFailure.notFound('转录任务 $jobId 没有转完的字幕（音频文件要还在原处）');
    }
    // 上锁的有声书的音频与「没转过」回同一句话。
    if (await _belongsToLockedBook(audio, visibility)) {
      throw jobId == null ? missing : CtlFailure.notFound('没有这个转录任务：$jobId');
    }
    for (final String path in audio) {
      if (!await File(path).exists()) throw missing;
    }
    final FinishedTranscript? found = await deps.finishedTranscript(
      audio,
      language,
    );
    if (found == null) throw missing;
    final String source = preferredTranscriptExportPath(found.srtPath);
    final CtlExportTarget out = await _out(
      args,
      AudiobookExportOps.srtOut,
      '.srt',
      sources: <String>{...audio, found.srtPath, source},
    );
    final int bytes = await out.publish(
      (File draft) async =>
          draft.writeAsBytes(await File(source).readAsBytes(), flush: true),
    );
    return <String, Object?>{
      'path': out.path,
      'bytes': bytes,
      'language': found.language.tag,
      'aligned': source != found.srtPath,
    };
  }

  /// [audio] 里有没有哪个文件属于一本上锁（未解锁）的有声书 / 字幕书。
  Future<bool> _belongsToLockedBook(
    List<String> audio,
    MediaVisibility visibility,
  ) async {
    if (!visibility.hidesAnything) return false;
    final Set<String> locked = <String>{
      for (final MapEntry<String, Audiobook> e
          in (await _repo.buildBookKeyMap()).entries)
        if (visibility.hidesBook(e.key)) ...?e.value.audioPaths,
      for (final SrtBook s in await SrtBookRepository(_db).listAll())
        if (visibility.hidesSrtBook(s.uid) ||
            (s.textBookKey != null && visibility.hidesBook(s.textBookKey!)))
          ...?s.audioPaths,
    };
    for (final String path in audio) {
      for (final String other in locked) {
        if (p.equals(other, path) || await isSameExistingEntity(other, path)) {
          return true;
        }
      }
    }
    return false;
  }

  /// 正在放的那句在 [cues] 里的下标；放的不是这本书、或停在句间为 null。
  int? _playingIndex(AudiobookSessionRecord record, List<AudioCue> cues) {
    final ({String stateKey, AudioCue cue})? playing = deps.playing();
    if (playing == null || playing.stateKey != record.stateKey) return null;
    final AudioCue cue = playing.cue;
    final int index = cues.indexWhere(
      (AudioCue c) =>
          c.audioFileIndex == cue.audioFileIndex &&
          c.startMs == cue.startMs &&
          c.endMs == cue.endMs &&
          c.text == cue.text,
    );
    return index < 0 ? null : index;
  }

  Future<Object?> cues(OpArgs args) async {
    final AudiobookSessionRecord record = await _record(args);
    final List<AudioCue> all = await _sortedCues(record);
    final String? query = args.text(AudiobookExportOps.query)?.toLowerCase();
    final List<int> hits = <int>[
      for (int i = 0; i < all.length; i++)
        if (query == null || all[i].text.toLowerCase().contains(query)) i,
    ];
    final int offset = args.integer(AudiobookExportOps.offset) ?? 0;
    final int limit =
        (args.integer(AudiobookExportOps.limit) ?? _kCuesDefaultLimit).clamp(
          1,
          kAudiobookCuesMaxLimit,
        );
    return <String, Object?>{
      'key': _wire(record),
      'total': hits.length,
      'current': _playingIndex(record, all),
      'cues': <Map<String, Object?>>[
        for (final int i in hits.skip(offset).take(limit))
          <String, Object?>{
            'index': i,
            'file': all[i].audioFileIndex,
            'startMs': all[i].startMs,
            'endMs': all[i].endMs,
            'text': all[i].text,
          },
      ],
    };
  }

  // ── 片段视频 ─────────────────────────────────────────────────────────

  Future<void> _requireRuntime() async {
    switch (await deps.missingRuntime()) {
      case null:
        return;
      case AudiobookClipMissingRuntime.linuxWpe:
        throw const CtlFailure.unsupported('渲片段画面要 WPE WebKit 运行时，本机没有');
      case AudiobookClipMissingRuntime.windowsWebView2:
        throw const CtlFailure.unsupported('渲片段画面要 WebView2 运行时，本机没有');
    }
  }

  Future<Object?> clip(OpArgs args) async {
    final AudiobookSessionRecord record = await _record(args);
    final List<AudioCue> all = await _sortedCues(record);
    final int? given = args.integer(AudiobookExportOps.from);
    final int? givenTo = args.integer(AudiobookExportOps.to);
    if (given == null && givenTo != null) {
      throw const CtlFailure.badRequest('to 要和 from 一起给');
    }
    final int? from = given ?? _playingIndex(record, all);
    if (from == null) {
      throw const CtlFailure.conflict(
        '这本有声书现在没在放哪一句；用 from 指定（序号见 audiobook.cues）',
      );
    }
    final int to = givenTo ?? from;
    if (to < from) throw const CtlFailure.badRequest('to 不能小于 from');
    if (to >= all.length) {
      throw CtlFailure.badRequest('只有 ${all.length} 句，序号到 ${all.length - 1}');
    }
    final List<AudioCue> span = singleFileCueSpan(all.sublist(from, to + 1));
    if (span.isEmpty) {
      throw const CtlFailure.rejected('选的句子跨了音频文件，分开导出');
    }

    final AudiobookPlaybackFiles files = await resolveAudiobookPlaybackFiles(
      audioPaths: record.playbackAudiobook?.audioPaths,
    );
    final String? bookKey = record.identity.bookKey;
    final ({EpubBookRow row, EpubBook book})? loaded = bookKey == null
        ? null
        : await loadEpubForStudio(_db, bookKey);
    // 画面取 EPUB 正文（带振假名）；对不上正文的句子退回字幕文本（与阅读器同一规则）。
    final List<LyricsCueText>? bookTexts = loaded == null
        ? null
        : LyricsCueTextResolver(loaded.book).resolveClipSegments(cues: span);
    final String text = bookTexts == null
        ? span.map((AudioCue c) => c.text).join()
        : bookTexts.map((LyricsCueText s) => s.text).join();
    final (
      :AudiobookClipPlan? plan,
      :AudioPlaybackRange? range,
    ) = buildAudiobookClipPlan(
      span: span,
      allCues: all,
      delayMs: await _repo.readDelayMs(record.stateKey),
      audioFileCount: files.length,
      selectedText: text,
      bookTexts: bookTexts,
    );
    if (plan == null) {
      throw range == null
          ? const CtlFailure.rejected('这几句没有可导出的文字或音频区间')
          : CtlFailure(
              422,
              'audiobook_clip_too_long',
              '片段 ${(range.endMs - range.startMs) ~/ 1000} 秒，最长 5 分钟',
            );
    }
    final File? audio = files.fileAt(plan.audioFileIndex);
    if (audio == null) {
      throw const CtlFailure.rejected('这几句的音频文件不在本机');
    }
    final CtlExportTarget out = await _out(
      args,
      AudiobookExportOps.clipOut,
      '.mp4',
      sources: _ownFiles(record),
    );
    await _requireRuntime();
    final AudiobookClipStyle style = deps.style(loaded?.row.language);
    return _start(
      args,
      kind: 'export_clip',
      key: _wire(record),
      run: (LibraryCtlTask task) => _clipToFile(
        task,
        out: out,
        synth: (Directory workDir) async {
          final AudiobookClipPipelineResult result = await deps.synthClip(
            text: text,
            input: AudiobookTrackInput(input: audio.path),
            startMs: plan.globalStartMs,
            endMs: plan.globalEndMs,
            plan: plan,
            style: style,
            basePath: p.join(workDir.path, 'clip'),
          );
          return (path: result.videoPath, failure: result.failure?.name);
        },
        result: <String, Object?>{
          'key': _wire(record),
          'from': from,
          'to': to,
          'durationMs': plan.globalEndMs - plan.globalStartMs,
          'text': text,
        },
      ),
    );
  }

  /// 在临时目录里合成，再放到 [out]。取消在合成之后、写出之前生效（合成最长几分钟，
  /// 中途停不下来）。
  Future<Map<String, Object?>> _clipToFile(
    LibraryCtlTask task, {
    required CtlExportTarget out,
    required Future<({String? path, String? failure})> Function(
      Directory workDir,
    )
    synth,
    required Map<String, Object?> result,
  }) async {
    task.report(phase: 'rendering');
    final Directory workDir = await createScratchTemp('fushi_ctl_clip_');
    try {
      final ({String? path, String? failure}) made = await synth(workDir);
      final String? path = made.path;
      if (path == null) {
        throw CtlFailure(
          422,
          'audiobook_clip_failed',
          '片段合成失败（${made.failure}），详情见错误日志',
        );
      }
      final int bytes = await out.publish(
        // 合成用的临时目录随后整个删掉，副本先落盘。
        (File draft) => copyFileToDisk(File(path), draft.path),
        beforeCommit: () => _commit(task),
      );
      return <String, Object?>{...result, 'path': out.path, 'bytes': bytes};
    } finally {
      await deleteMangaScratchDir(workDir);
    }
  }

  Future<Object?> mangaClip(OpArgs args) async {
    final EpubBookRow row = await ttsMangaBookRow(
      _db,
      args.requiredText(AudiobookExportOps.mangaKey),
    );
    final String key = LibraryCtlKey(LibraryCtlStore.book, row.bookKey).wire;
    final MangaAudioRegistration? registration = await loadMangaAudio(
      _db,
      row.bookKey,
    );
    if (registration == null) throw CtlFailure.notFound('$key 没有漫画有声书');
    final List<MangaRenderedLine> lines = registration.manifest.lines;
    final String? lineId = args.text(AudiobookExportOps.lineId);
    final int? index;
    if (lineId == null) {
      index = deps.playingMangaLine(row.bookKey);
      if (index == null || index >= lines.length) {
        throw const CtlFailure.conflict('这一卷现在没在放哪一句；用 lineId 指定（见 tts page）');
      }
    } else {
      index = lines.indexWhere((MangaRenderedLine l) => l.lineId == lineId);
      if (index < 0) throw CtlFailure.notFound('成品里没有台词 $lineId');
    }
    final MangaRenderedLine line = lines[index];
    if (line.placeholder) {
      throw CtlFailure.rejected('台词 ${line.lineId} 还没配上音');
    }
    final File json = File(
      p.join(rootRegistry.localPathOrEmpty(row.extractDir), row.epubPath),
    );
    if (!await json.exists()) {
      throw CtlFailure.rejected('$key 的页图不在本机');
    }
    final MokuroPayload payload = await readMangaJsonInBackground(json.path);
    if (mangaManifestVolumeMismatch(registration.manifest, payload) != null) {
      throw CtlFailure.rejected('$key 的有声成品与现在的页对不上（重新识别过文字），先重新生成');
    }
    final CtlExportTarget out = await _out(
      args,
      AudiobookExportOps.clipOut,
      '.mp4',
      sources: <String>[
        json.path,
        ...?(await _repo.registrationForBook(row.bookKey))?.audioPaths,
      ],
    );
    final ({int head, int tail}) pads = deps.mangaPadsMs();
    return _start(
      args,
      kind: 'export_clip',
      key: key,
      run: (LibraryCtlTask task) => _clipToFile(
        task,
        out: out,
        synth: (Directory workDir) async {
          final MangaReaderSession pages = await LocalMangaPageProvider(
            imagesRoot: Directory(p.join(json.parent.path, 'images')),
            relativePaths: <String>[
              for (final MokuroImage image in payload.images)
                mangaImageRelativePath(image.url),
            ],
          ).open();
          try {
            final MangaAudioClipExportResult made = (await deps.synthMangaClip(
              registration: registration,
              lineIndex: index!,
              lineId: line.lineId,
              headPadMs: pads.head,
              tailPadMs: pads.tail,
              pageBytes: (int page) => loadMangaMiningPageBytes(pages, page),
              workDir: workDir,
            )).result;
            return (path: made.videoPath, failure: made.failure?.name);
          } finally {
            await pages.close();
          }
        },
        result: <String, Object?>{
          'key': key,
          'lineId': line.lineId,
          'page': line.page + 1,
          'text': line.text,
        },
      ),
    );
  }
}
