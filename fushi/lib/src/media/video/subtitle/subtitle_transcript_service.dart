import 'dart:io';

import 'package:fushi_asr_core/asr_core.dart' show AsrCue;
import 'package:fushi_core/fushi_core.dart' show localSubtitleFileOf;
import 'package:fushi_engine/asr/asr_transcript_edit.dart';
import 'package:fushi_engine/asr/asr_transcript_proofreader.dart'
    show
        AsrTranscriptContent,
        readAsrTranscript,
        asrTranscriptHasProofreadBackup;
import 'package:fushi_engine/asr/asr_transcript_write_lock.dart';
import 'package:fushi_engine/asr/transcript_line_edit.dart';
import 'package:fushi_engine/foundation/private_fingerprint.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_ass_style_reference_loader.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_consistency_pass.dart'
    show flagSubtitleConsistencyLines;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_draft.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_transcript_edit.dart';
import 'package:fushi_engine/media/video/subtitle/image_subtitle_transcript.dart';
import 'package:fushi_engine/media/video/subtitle/srt_writer.dart'
    show SrtBlock;
import 'package:fushi_engine/text/setting_map.dart';

import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart';
import 'package:fushi/src/storage/app_paths.dart';

/// 要读写哪一份稿：三选一。
class SubtitleTranscriptSelector {
  const SubtitleTranscriptSelector({
    this.bookUid,
    this.episode,
    this.language = VideoSubtitleLanguage.japanese,
    this.audiobookJobId,
    this.transcriptId,
  });

  /// 视频库条目：生成字幕的稿；没有就是它现在选着的那份语音转录字幕或图形字幕识别结果。
  final String? bookUid;

  /// 条目是多集播放列表时第几集（从 1 起）。
  final int? episode;
  final VideoSubtitleLanguage language;

  /// 有声书转录任务。
  final String? audiobookJobId;

  /// 语音转录稿 / 图形字幕识别稿的 id（读取结果与识别任务结果里的 `transcriptId`）。
  final String? transcriptId;
}

enum SubtitleTranscriptProblem {
  /// 条目 / 任务 / 稿子不存在。
  notFound,

  /// 参数给得不对（多集没说第几集等）。
  badSelector,

  /// 与现状冲突：生成任务在跑、行号过期、文件被用户改过。
  conflict,

  /// 换词表缺回填词等，写不下去。
  rejected,
}

class SubtitleTranscriptRefused implements Exception {
  const SubtitleTranscriptRefused(this.problem, this.message);

  final SubtitleTranscriptProblem problem;
  final String message;

  @override
  String toString() => 'SubtitleTranscriptRefused(${problem.name}): $message';
}

/// 一次写回：给调用方的 [result]，与只留在本机的撤销凭据 [undo]（没有真的写时为 null）。
typedef SubtitleTranscriptWrite = ({
  Map<String, Object?> result,
  Map<String, Object?>? undo,
});

/// 字幕稿、语音转录稿与图形字幕识别稿的读写，给外部 AI 用（`AiFeature.subtitleProofread` 的
/// 另一条路径；识别稿对应 `AiFeature.mangaOcr` 在图形字幕上的那部分）。
///
/// 读出来的与内置校对发给提供商的同源：文字、候选、同时段的已有字幕、专名表，都先过用户的
/// 换词表（占位标记 `[[SETTING_…]]`），写回时再回填。判定、写文件、归属判据全在引擎
/// （`subtitle_transcript_edit.dart` / `asr_transcript_edit.dart` /
/// `image_subtitle_transcript.dart`），前两份与内置校对共用。
class SubtitleTranscriptService {
  SubtitleTranscriptService({
    required this.videos,
    required this.audiobookJobAudio,
    required this.isHidden,
    Future<Directory> Function()? asrJobsRoot,
    Future<Directory> Function()? imageSubtitlesDirectory,
    this.loadStyleReference = loadSubtitleStyleReference,
  }) : _asrJobsRoot = asrJobsRoot ?? _defaultAsrJobsRoot,
       _imageSubtitlesDirectory =
           imageSubtitlesDirectory ?? AppPaths.videoSubtitlesDirectory;

  final AppVideoSubtitleService videos;

  /// 有声书转录任务的音频文件；没有这个任务返回 null。
  final Future<List<String>?> Function(String jobId) audiobookJobAudio;

  /// 这份稿是不是属于一部看不见的作品（库里的视频 [bookUid]，或 [files] 里任一媒体文件所在的
  /// 作品上了锁）：是就与稿子不存在同一句回答。撤销（[revert]）不问。
  final Future<bool> Function({String? bookUid, List<String> files}) isHidden;
  final Future<Directory> Function() _asrJobsRoot;

  /// 图形字幕识别稿所在的目录。
  final Future<Directory> Function() _imageSubtitlesDirectory;
  final SubtitleStyleReferenceLoader loadStyleReference;

  static Future<Directory> _defaultAsrJobsRoot() async => Directory(
    EngineStorageArea.asrJobs.pathUnder(
      (await AppPaths.supportRootDirectory()).path,
    ),
  );

  Future<_Transcript> _resolve(SubtitleTranscriptSelector selector) async {
    final Directory root = await _asrJobsRoot();
    if (selector.transcriptId case final String id
        when ImageSubtitleTranscript.isId(id)) {
      final ImageSubtitleTranscript? found =
          await ImageSubtitleTranscript.openById(
            await _imageSubtitlesDirectory(),
            id,
          );
      if (found == null ||
          await isHidden(
            bookUid: found.bookUid,
            files: <String>[?found.videoPath],
          )) {
        throw SubtitleTranscriptRefused(
          SubtitleTranscriptProblem.notFound,
          '没有图形字幕识别稿 $id',
        );
      }
      return _ImageTranscript(found);
    }
    if (selector.transcriptId case final String id) {
      final AsrTranscriptJob? found = await asrTranscriptJobById(root, id);
      if (found == null || await isHidden(files: found.state.audioPaths)) {
        throw SubtitleTranscriptRefused(
          SubtitleTranscriptProblem.notFound,
          '没有已完成的语音转录稿 $id',
        );
      }
      return _AsrTranscript(found);
    }
    if (selector.audiobookJobId case final String id) {
      final List<String>? audio = await audiobookJobAudio(id);
      if (audio == null || await isHidden(files: audio)) {
        throw SubtitleTranscriptRefused(
          SubtitleTranscriptProblem.notFound,
          '没有这个转录任务：$id',
        );
      }
      return _AsrTranscript(
        await asrTranscriptJobForAudio(root, audio) ??
            (throw SubtitleTranscriptRefused(
              SubtitleTranscriptProblem.notFound,
              '转录任务 $id 还没有完成的转录稿',
            )),
      );
    }
    final AppVideoSubtitleTarget target;
    try {
      if (await isHidden(bookUid: selector.bookUid)) {
        throw AppVideoSubtitleTargetNotFound('book ${selector.bookUid}');
      }
      target = await videos.resolveBook(selector.bookUid!);
    } on AppVideoSubtitleTargetNotFound catch (e) {
      throw SubtitleTranscriptRefused(
        SubtitleTranscriptProblem.notFound,
        '没有${e.what}（library ls 查 id）',
      );
    }
    final AppVideoSubtitleEpisode episode = _episode(target, selector.episode);
    // 生成任务一开始就换掉旧稿：跑着的时候读到的是半份或没有，读写都等它结束。
    _requireNotGenerating(episode.videoPath, selector.language);
    final VideoSubtitleTranscript? transcript = await videos.openTranscript(
      episode.videoPath,
      selector.language,
    );
    if (transcript != null) {
      return _VideoTranscript(target, episode, transcript);
    }
    // 没生成过字幕：条目选着的若是「语音转录」拷过来的那份，就是它的转录稿；若是图形字幕
    // 识别出来的，就是那份识别稿。
    final String? selected = localSubtitleFileOf(
      (await videos.database.getVideoBookByBookUid(
        selector.bookUid!,
      ))?.subtitleSource,
    );
    final AsrTranscriptJob? copied = selected == null
        ? null
        : await asrTranscriptJobMatchingCopy(root, selected);
    if (copied != null) {
      return _AsrTranscript(
        copied,
        copyPath: selected,
        bookUid: selector.bookUid,
      );
    }
    final ImageSubtitleTranscript? recognized = selected == null
        ? null
        : await ImageSubtitleTranscript.openSelected(
            await _imageSubtitlesDirectory(),
            selected,
          );
    if (recognized != null) return _ImageTranscript(recognized);
    throw SubtitleTranscriptRefused(
      SubtitleTranscriptProblem.notFound,
      '「${episode.title}」还没有 ${selector.language.tag} 字幕稿：'
      '先运行 video subtitle-gen --no-ai --wait 生成。用户自带的字幕不能在这里改',
    );
  }

  static AppVideoSubtitleEpisode _episode(
    AppVideoSubtitleTarget target,
    int? number,
  ) {
    final List<AppVideoSubtitleEpisode> episodes = target.episodes;
    if (episodes.isEmpty) {
      throw SubtitleTranscriptRefused(
        SubtitleTranscriptProblem.notFound,
        '「${target.title}」没有本机可处理的视频文件',
      );
    }
    if (number == null) {
      if (episodes.length == 1) return episodes.single;
      throw SubtitleTranscriptRefused(
        SubtitleTranscriptProblem.badSelector,
        '「${target.title}」有 ${episodes.length} 集，用 episode 指定第几集（从 1 起）',
      );
    }
    if (number > episodes.length) {
      throw SubtitleTranscriptRefused(
        SubtitleTranscriptProblem.notFound,
        '「${target.title}」只有 ${episodes.length} 集',
      );
    }
    return episodes[number - 1];
  }

  /// 读一页：从 [offset] 起最多 [limit] 行。
  Future<Map<String, Object?>> read(
    SubtitleTranscriptSelector selector, {
    int offset = 0,
    required int limit,
  }) async {
    final SettingMap settings = await SettingMap.load();
    final PrivateFingerprint fingerprint = await PrivateFingerprint.load();
    try {
      final _Transcript transcript = await _resolve(selector);
      return switch (transcript) {
        _VideoTranscript() => await _readVideo(
          transcript,
          settings,
          fingerprint,
          offset,
          limit,
        ),
        _AsrTranscript() => await _readAsr(
          transcript,
          settings,
          fingerprint,
          offset,
          limit,
        ),
        _ImageTranscript() => await _readImage(
          transcript.transcript,
          settings,
          fingerprint,
          offset,
          limit,
        ),
      };
    } on FormatException catch (e) {
      throw SubtitleTranscriptRefused(
        SubtitleTranscriptProblem.rejected,
        '读不了这份稿：${e.message}',
      );
    }
  }

  static Map<String, Object?> _page(int offset, int limit, int total) =>
      <String, Object?>{
        'total': total,
        'offset': offset,
        'limit': limit,
        if (offset + limit < total) 'nextOffset': offset + limit,
      };

  Future<Map<String, Object?>> _readVideo(
    _VideoTranscript t,
    SettingMap settings,
    PrivateFingerprint fingerprint,
    int offset,
    int limit,
  ) async {
    final VideoSubtitleTranscript file = t.transcript;
    final VideoSubtitleTranscriptProblem? problem = file.problem;
    final SubtitleGlossary glossary =
        await videos.loadGlossary(t.target.work, language: file.language) ??
        const SubtitleGlossary(entries: <SubtitleGlossaryEntry>[]);
    final Map<int, List<String>> suspects = flagSubtitleConsistencyLines(
      file.cues,
      glossary,
      language: file.language,
    );
    final SubtitleEvidenceIndex evidence = await file.loadEvidence();
    final int end = offset + limit < file.cues.length
        ? offset + limit
        : file.cues.length;
    return <String, Object?>{
      'kind': 'videoSubtitle',
      'title': settings.mask(t.episode.title),
      'workTitle': settings.mask(file.language.workTitle(t.target.work)),
      'language': file.language.tag,
      'subtitle': file.subtitlePath,
      'revision': file.revision,
      'writable': problem == null,
      if (problem != null) 'notWritable': _videoProblemText(problem),
      if (!settings.isEmpty) 'markers': settings.instruction,
      ..._page(offset, limit, file.cues.length),
      // 专名表只随第一页给：整份稿共用一张。
      if (offset == 0)
        'glossary': _masked(settings, <Object?>[
          for (final SubtitleGlossaryEntry e in glossary.entries) e.toJson(),
        ]),
      'lines': <Object?>[
        for (int i = offset; i < end; i++)
          _videoLine(file, i, settings, fingerprint, evidence, suspects[i]),
      ],
    };
  }

  Map<String, Object?> _videoLine(
    VideoSubtitleTranscript file,
    int i,
    SettingMap settings,
    PrivateFingerprint fingerprint,
    SubtitleEvidenceIndex evidence,
    List<String>? suspects,
  ) {
    final SubtitleDraftCue c = file.cues[i];
    final List<SubtitleEvidenceMatch> matches = evidence.matchesFor(
      c.startMs,
      c.endMs,
    );
    return <String, Object?>{
      'id': i,
      'startMs': c.startMs,
      'endMs': c.endMs,
      'text': settings.mask(c.text),
      'rev': VideoSubtitleTranscript.lineRev(c.text, settings, fingerprint),
      if (c.speaker case final String speaker)
        'speaker': settings.mask(speaker),
      if (file.originals[i] case final String original)
        'original': settings.mask(original),
      if (c.alternatives.any((String a) => a.trim().isNotEmpty))
        'alternatives': <String>[
          for (final String a in c.alternatives)
            if (a.trim().isNotEmpty) settings.mask(a),
        ],
      if (matches.isNotEmpty)
        'references': <Object?>[
          for (final SubtitleEvidenceMatch m in matches)
            <String, Object?>{
              if (m.track.language != null) 'language': m.track.language,
              'sameLanguage': sameSubtitleLanguage(
                m.track.language,
                file.language.tag,
              ),
              'kind': m.track.kind.name,
              'source': m.track.label,
              'text': settings.mask(m.text),
            },
        ],
      if (suspects != null)
        'suspects': <String>[for (final String s in suspects) settings.mask(s)],
    };
  }

  Future<Map<String, Object?>> _readAsr(
    _AsrTranscript t,
    SettingMap settings,
    PrivateFingerprint fingerprint,
    int offset,
    int limit,
  ) async {
    final String srt = t.job.srtPath;
    // 校对写下的是整份：现在读到的行，等它跑完就过时了。
    if (AsrTranscriptWriteLock.isProofreading(srt)) throw _asrBusy;
    // 占着写锁读：稿子、逐字时间与原稿备份是同一刻的。
    final (
      List<AsrCue> cues,
      List<AsrCue> raw,
    ) = await AsrTranscriptWriteLock.run(srt, () async {
      final List<AsrCue> cues = (await readAsrTranscript(srt)).cues;
      return (
        cues,
        asrTranscriptHasProofreadBackup(srt)
            ? (await readAsrTranscript(srt, original: true)).cues
            : cues,
      );
    });
    final int end = offset + limit < cues.length ? offset + limit : cues.length;
    return <String, Object?>{
      'kind': 'speechTranscript',
      'transcriptId': t.job.id,
      'subtitle': t.copyPath ?? srt,
      'transcript': srt,
      'audio': t.job.state.audioPaths,
      'revision': asrTranscriptRevision(cues),
      'writable': true,
      if (!settings.isEmpty) 'markers': settings.instruction,
      ..._page(offset, limit, cues.length),
      'lines': <Object?>[
        for (int i = offset; i < end; i++)
          <String, Object?>{
            'id': i,
            'startMs': cues[i].startMs,
            'endMs': cues[i].endMs,
            'text': settings.mask(cues[i].text),
            'rev': asrTranscriptLineRev(cues[i].text, settings, fingerprint),
            if (raw.length == cues.length && raw[i].text != cues[i].text)
              'original': settings.mask(raw[i].text),
          },
      ],
    };
  }

  static const SubtitleTranscriptRefused _asrBusy = SubtitleTranscriptRefused(
    SubtitleTranscriptProblem.conflict,
    '这份转录稿正在 app 里做 AI 校对，等它结束再读写',
  );

  Future<Map<String, Object?>> _readImage(
    ImageSubtitleTranscript t,
    SettingMap settings,
    PrivateFingerprint fingerprint,
    int offset,
    int limit,
  ) async {
    final List<SrtBlock> cues = t.cues;
    final bool owned = await t.isOwned();
    final int end = offset + limit < cues.length ? offset + limit : cues.length;
    return <String, Object?>{
      'kind': 'imageSubtitle',
      'transcriptId': t.id,
      'subtitle': t.subtitlePath,
      // 想对着原图看：这个文件的这条图形轨，行的时间就是画面的时间。
      if (t.videoPath != null) 'video': t.videoPath,
      if (t.streamIndex != null) 'streamIndex': t.streamIndex,
      'revision': t.revision,
      'writable': owned,
      if (!owned) 'notWritable': _imageChangedText,
      if (!settings.isEmpty) 'markers': settings.instruction,
      ..._page(offset, limit, cues.length),
      'lines': <Object?>[
        for (int i = offset; i < end; i++)
          <String, Object?>{
            'id': i,
            'startMs': cues[i].startMs,
            'endMs': cues[i].endMs,
            'text': settings.mask(cues[i].text),
            'rev': ImageSubtitleTranscript.lineRev(
              cues[i].text,
              settings,
              fingerprint,
            ),
            if (t.originals[i] case final String original)
              'original': settings.mask(original),
          },
      ],
    };
  }

  static const String _imageChangedText = '识别出来的字幕文件之后被改过或换掉了，不覆盖它';

  /// 按行号写回 [lines]。[revision] 是读取时给的那个：对不上说明稿子重新生成过、行号已经
  /// 指向别的句子。每一行另带读到时的指纹，在这里的锁内对着现稿逐行核对
  /// （[planTranscriptEdits]）：读取之后被改过的行单独退回，其余照写。[dryRun] 只判定、不写。
  Future<SubtitleTranscriptWrite> write(
    SubtitleTranscriptSelector selector, {
    required String revision,
    required List<TranscriptLineEdit> lines,
    bool dryRun = false,
  }) => videos.exclusiveTranscript(() async {
    final SettingMap settings = await SettingMap.load();
    final PrivateFingerprint fingerprint = await PrivateFingerprint.load();
    try {
      final _Transcript transcript = await _resolve(selector);
      return switch (transcript) {
        _VideoTranscript() => await _writeVideo(
          transcript,
          settings,
          fingerprint,
          revision,
          lines,
          dryRun,
        ),
        _AsrTranscript() => await _writeAsr(
          transcript,
          settings,
          fingerprint,
          revision,
          lines,
          dryRun,
        ),
        _ImageTranscript() => await _writeImage(
          transcript.transcript,
          settings,
          fingerprint,
          revision,
          lines,
          dryRun,
        ),
      };
    } on FormatException catch (e) {
      // 稿子坏了，或换词表的条目没填回填词；信息里不含原文。
      throw SubtitleTranscriptRefused(
        SubtitleTranscriptProblem.rejected,
        '写不了：${e.message}',
      );
    }
  });

  static void _requireRevision(String current, String given) {
    if (current != given) {
      throw const SubtitleTranscriptRefused(
        SubtitleTranscriptProblem.conflict,
        '这份稿在读取之后重新生成过，行号已经对不上；重新读取再提交',
      );
    }
  }

  static Map<String, Object?> _planJson(
    TranscriptEditPlan plan,
    SettingMap settings, {
    required bool dryRun,
    required String revision,
    required String Function(String text) lineRev,
  }) => <String, Object?>{
    'dryRun': dryRun,
    'revision': revision,
    'changed': plan.changes.length,
    'unchanged': plan.unchanged,
    'changes': <Object?>[
      for (final TranscriptLineChange c in plan.changes)
        <String, Object?>{
          'id': c.id,
          'before': settings.mask(c.before),
          'after': settings.mask(c.after),
          // 写下之后这一行的指纹：接着改它不用重读。
          'rev': lineRev(c.after),
        },
    ],
    'rejected': <Object?>[
      for (final TranscriptLineRejection r in plan.rejected)
        <String, Object?>{
          'id': r.id,
          'reason': r.reason,
          if (r.current case final String current) ...<String, Object?>{
            'text': settings.mask(current),
            'rev': lineRev(current),
          },
        },
    ],
  };

  Future<SubtitleTranscriptWrite> _writeVideo(
    _VideoTranscript t,
    SettingMap settings,
    PrivateFingerprint fingerprint,
    String revision,
    List<TranscriptLineEdit> lines,
    bool dryRun,
  ) async {
    final VideoSubtitleTranscript file = t.transcript;
    _requireRevision(file.revision, revision);
    final VideoSubtitleTranscriptProblem? problem = file.problem;
    if (problem != null) {
      throw SubtitleTranscriptRefused(
        SubtitleTranscriptProblem.conflict,
        _videoProblemText(problem),
      );
    }
    final TranscriptEditPlan plan = file.plan(
      lines,
      settings: settings,
      fingerprint: fingerprint,
    );
    final Map<String, Object?> json = <String, Object?>{
      'subtitle': file.subtitlePath,
      ..._planJson(
        plan,
        settings,
        dryRun: dryRun,
        revision: revision,
        lineRev: (String text) =>
            VideoSubtitleTranscript.lineRev(text, settings, fingerprint),
      ),
    };
    if (dryRun || plan.changes.isEmpty) return (result: json, undo: null);
    final List<String> written;
    final String? bookUid = t.episode.bookUid;
    try {
      written = await _replacing(
        bookUid,
        file.state.exports.keys.toList(),
        () => file.write(<int, String>{
          for (final TranscriptLineChange c in plan.changes) c.id: c.after,
        }, loadStyleReference: loadStyleReference),
      );
    } on VideoSubtitleTranscriptRefused catch (e) {
      throw SubtitleTranscriptRefused(
        SubtitleTranscriptProblem.conflict,
        _videoProblemText(e.problem),
      );
    }
    return (
      result: <String, Object?>{...json, 'written': written},
      undo: <String, Object?>{
        'kind': 'videoSubtitle',
        'videoPath': t.episode.videoPath,
        'language': file.language.tag,
        if (bookUid != null) 'bookUid': bookUid,
        'revision': revision,
        'lines': <Object?>[
          for (final TranscriptLineChange c in plan.changes)
            <String, Object?>{'id': c.id, 'before': c.before, 'after': c.after},
        ],
      },
    );
  }

  Future<SubtitleTranscriptWrite> _writeAsr(
    _AsrTranscript t,
    SettingMap settings,
    PrivateFingerprint fingerprint,
    String revision,
    List<TranscriptLineEdit> lines,
    bool dryRun,
  ) async {
    final String srt = t.job.srtPath;
    final ({TranscriptEditPlan plan, List<AsrTranscriptUndoLine> undo}) edit;
    try {
      edit = await _replacing(
        dryRun ? null : t.bookUid,
        <String>[?t.copyPath],
        () => editAsrTranscript(
          srt,
          copyPath: t.copyPath,
          dryRun: dryRun,
          plan: (AsrTranscriptContent content) {
            _requireRevision(asrTranscriptRevision(content.cues), revision);
            return planAsrTranscriptEdits(
              content.cues,
              lines,
              settings: settings,
              fingerprint: fingerprint,
            );
          },
        ),
      );
    } on AsrTranscriptBusy {
      throw _asrBusy;
    } on AsrTranscriptCopyChanged {
      throw const SubtitleTranscriptRefused(
        SubtitleTranscriptProblem.conflict,
        '视频选着的字幕与转录稿已经不是同一份内容；重新读取再提交',
      );
    }
    final Map<String, Object?> json = <String, Object?>{
      'transcriptId': t.job.id,
      'subtitle': t.copyPath ?? srt,
      ..._planJson(
        edit.plan,
        settings,
        dryRun: dryRun,
        revision: revision,
        lineRev: (String text) =>
            asrTranscriptLineRev(text, settings, fingerprint),
      ),
    };
    if (edit.undo.isEmpty) return (result: json, undo: null);
    return (
      result: <String, Object?>{
        ...json,
        'written': <String>[srt, if (t.copyPath != null) t.copyPath!],
      },
      undo: <String, Object?>{
        'kind': 'speechTranscript',
        'transcriptId': t.job.id,
        if (t.copyPath != null) 'copyPath': t.copyPath,
        if (t.bookUid != null) 'bookUid': t.bookUid,
        'revision': revision,
        'lines': <Object?>[
          for (final AsrTranscriptUndoLine l in edit.undo) l.toJson(),
        ],
      },
    );
  }

  Future<SubtitleTranscriptWrite> _writeImage(
    ImageSubtitleTranscript t,
    SettingMap settings,
    PrivateFingerprint fingerprint,
    String revision,
    List<TranscriptLineEdit> lines,
    bool dryRun,
  ) async {
    _requireRevision(t.revision, revision);
    const SubtitleTranscriptRefused changed = SubtitleTranscriptRefused(
      SubtitleTranscriptProblem.conflict,
      _imageChangedText,
    );
    if (!await t.isOwned()) throw changed;
    final TranscriptEditPlan plan = t.plan(
      lines,
      settings: settings,
      fingerprint: fingerprint,
    );
    final Map<String, Object?> json = <String, Object?>{
      'transcriptId': t.id,
      'subtitle': t.subtitlePath,
      ..._planJson(
        plan,
        settings,
        dryRun: dryRun,
        revision: revision,
        lineRev: (String text) =>
            ImageSubtitleTranscript.lineRev(text, settings, fingerprint),
      ),
    };
    if (dryRun || plan.changes.isEmpty) return (result: json, undo: null);
    final List<String> written = <String>[t.subtitlePath];
    if (!await _replacing(
      t.bookUid,
      written,
      () => t.write(<int, String>{
        for (final TranscriptLineChange c in plan.changes) c.id: c.after,
      }),
    )) {
      throw changed;
    }
    return (
      result: <String, Object?>{...json, 'written': written},
      undo: <String, Object?>{
        'kind': 'imageSubtitle',
        'transcriptId': t.id,
        if (t.bookUid != null) 'bookUid': t.bookUid,
        'revision': revision,
        'lines': <Object?>[
          for (final TranscriptLineChange c in plan.changes)
            <String, Object?>{'id': c.id, 'before': c.before, 'after': c.after},
        ],
      },
    );
  }

  /// 撤销一次写回：[undo] 是 [write] 给的凭据。这些行仍是那次写下的字、文件仍归 Fushi 才
  /// 放回，否则返回 false、什么都不写。
  Future<bool> revert(Map<String, Object?> undo) =>
      videos.exclusiveTranscript(() async {
        final String revision = undo['revision']! as String;
        final List<Map<String, Object?>> lines = <Map<String, Object?>>[
          for (final Object? l in undo['lines']! as List<Object?>)
            (l! as Map<Object?, Object?>).cast<String, Object?>(),
        ];
        return switch (undo['kind']) {
          'speechTranscript' => _revertAsr(undo, revision, lines),
          'imageSubtitle' => _revertImage(undo, revision, lines),
          _ => _revertVideo(undo, revision, lines),
        };
      });

  /// 换掉 [paths] 里的字幕：库里 [bookUid] 选着它们之一时，前后各清一次它缓存的句子。先清的
  /// 那次保证换到一半断电也不会留下旧句子（重进播放页从文件重新解析）；后清的那次收掉中途
  /// 被播放页重新存进去的旧句子。
  Future<T> _replacing<T>(
    String? bookUid,
    List<String> paths,
    Future<T> Function() write,
  ) async {
    if (bookUid == null) return write();
    await videos.forgetCachedSubtitleCues(bookUid, paths);
    final T result = await write();
    await videos.forgetCachedSubtitleCues(bookUid, paths);
    return result;
  }

  Future<bool> _revertAsr(
    Map<String, Object?> undo,
    String revision,
    List<Map<String, Object?>> lines,
  ) async {
    final AsrTranscriptJob? job = await asrTranscriptJobById(
      await _asrJobsRoot(),
      undo['transcriptId']! as String,
    );
    if (job == null) return false;
    final String? copyPath = undo['copyPath'] as String?;
    try {
      return await _replacing(
        undo['bookUid'] as String?,
        <String>[?copyPath],
        () => restoreAsrTranscriptChanges(
          job.srtPath,
          revision: revision,
          lines: <AsrTranscriptUndoLine>[
            for (final Map<String, Object?> l in lines)
              AsrTranscriptUndoLine.fromJson(l),
          ],
          copyPath: copyPath,
        ),
      );
    } on AsrTranscriptBusy {
      // 不是「放不回去了」，是现在不能写：撤销记录留着，校对结束再撤。
      throw _asrBusy;
    }
  }

  Future<bool> _revertImage(
    Map<String, Object?> undo,
    String revision,
    List<Map<String, Object?>> lines,
  ) async {
    final ImageSubtitleTranscript? file =
        await ImageSubtitleTranscript.openById(
          await _imageSubtitlesDirectory(),
          undo['transcriptId']! as String,
        );
    if (file == null) return false;
    return _replacing(undo['bookUid'] as String?, <String>[
      file.subtitlePath,
    ], () => file.restore(_changesOf(lines), revision: revision));
  }

  static List<TranscriptLineChange> _changesOf(
    List<Map<String, Object?>> lines,
  ) => <TranscriptLineChange>[
    for (final Map<String, Object?> l in lines)
      TranscriptLineChange(
        id: (l['id']! as num).toInt(),
        before: l['before']! as String,
        after: l['after']! as String,
      ),
  ];

  Future<bool> _revertVideo(
    Map<String, Object?> undo,
    String revision,
    List<Map<String, Object?>> lines,
  ) async {
    final String videoPath = undo['videoPath']! as String;
    final VideoSubtitleLanguage? language = VideoSubtitleLanguage.fromTag(
      undo['language'] as String?,
    );
    if (language == null ||
        videos.isGeneratingTranscript(videoPath, language)) {
      return false;
    }
    final VideoSubtitleTranscript? file = await videos.openTranscript(
      videoPath,
      language,
    );
    if (file == null) return false;
    try {
      return await _replacing(
        undo['bookUid'] as String?,
        file.state.exports.keys.toList(),
        () async =>
            await file.restore(
              _changesOf(lines),
              revision: revision,
              loadStyleReference: loadStyleReference,
            ) !=
            null,
      );
    } on VideoSubtitleTranscriptRefused {
      return false;
    }
  }

  void _requireNotGenerating(String videoPath, VideoSubtitleLanguage language) {
    if (videos.isGeneratingTranscript(videoPath, language)) {
      throw SubtitleTranscriptRefused(
        SubtitleTranscriptProblem.conflict,
        '这一集正在生成字幕（任务 ${videos.activeJob?.mirror.id}），等它结束再读写',
      );
    }
  }

  static String _videoProblemText(VideoSubtitleTranscriptProblem problem) =>
      switch (problem) {
        VideoSubtitleTranscriptProblem.missing =>
          '导出的字幕文件不在了；重新运行 video subtitle-gen --no-ai 会照这份稿再导出',
        VideoSubtitleTranscriptProblem.changedOutside =>
          '字幕文件在导出之后被改过或换掉了，不覆盖它',
        VideoSubtitleTranscriptProblem.styleReferenceUnavailable =>
          '带样式的 ASS 找不到参考样式，只改 SRT 会让两份字幕不一致；'
              '重新运行 video subtitle-gen --no-ai 后再写',
      };

  static Object? _masked(SettingMap settings, Object? value) => switch (value) {
    final String text => settings.mask(text),
    final List<Object?> list => <Object?>[
      for (final Object? v in list) _masked(settings, v),
    ],
    final Map<Object?, Object?> map => <String, Object?>{
      for (final MapEntry<Object?, Object?> e in map.entries)
        '${e.key}': _masked(settings, e.value),
    },
    _ => value,
  };
}

sealed class _Transcript {
  const _Transcript();
}

class _VideoTranscript extends _Transcript {
  const _VideoTranscript(this.target, this.episode, this.transcript);

  final AppVideoSubtitleTarget target;
  final AppVideoSubtitleEpisode episode;
  final VideoSubtitleTranscript transcript;
}

class _AsrTranscript extends _Transcript {
  const _AsrTranscript(this.job, {this.copyPath, this.bookUid});

  final AsrTranscriptJob job;

  /// 视频选着的那份逐字节相同的拷贝（经 [bookUid] 找到时才有）。
  final String? copyPath;
  final String? bookUid;
}

class _ImageTranscript extends _Transcript {
  const _ImageTranscript(this.transcript);

  final ImageSubtitleTranscript transcript;
}
