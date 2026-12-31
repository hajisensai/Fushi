/// video 域：字幕稿 / 语音转录稿 / 图形字幕识别稿的读写（声明在
/// `packages/fushi_cli/lib/src/ops/specs/video_subtitle_transcript_ops.dart`），「字幕校对」
/// 交给外部 AI 做时用。业务全在 [SubtitleTranscriptService]，这里只解析参数、翻译拒绝原因、
/// 接撤销凭据。
library;

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_engine/asr/transcript_line_edit.dart';
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';

import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service_entry.dart'
    show appVideoSubtitleService;
import 'package:fushi/src/media/video/subtitle/subtitle_transcript_service.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/ctl_library_lookup.dart';
import 'package:fushi/src/ops/op_context.dart';

List<FushiOp> buildVideoSubtitleTranscriptOps(OpContext context) =>
    buildVideoSubtitleTranscriptOpsFor(
      service: () => SubtitleTranscriptService(
        videos: appVideoSubtitleService(context.appModel),
        audiobookJobAudio: (String jobId) async {
          if (!isAsrSupported) return null;
          final AudiobookTranscribeImportQueue queue =
              context.appModel.audiobookTranscribeImportQueue;
          await queue.load();
          for (final AudiobookTranscribeJob job in queue.jobs) {
            if (job.id != jobId) continue;
            return await CtlLibraryLookup(
                  context.appModel.database,
                ).hidesTranscribeJob(job)
                ? null
                : job.audioPaths;
          }
          return null;
        },
        isHidden: ctlTranscriptHidden(() => context.appModel.database),
      ),
      gates: context.gates,
    );

/// [SubtitleTranscriptService.isHidden] 的控制通道口径：上锁（未解锁）的作品。
Future<bool> Function({String? bookUid, List<String> files})
ctlTranscriptHidden(
  FushiDatabase Function() database,
) => ({String? bookUid, List<String> files = const <String>[]}) async {
  final CtlLibraryLookup lookup = await CtlLibraryLookup(database()).pinned();
  return bookUid != null &&
          await lookup.hides(LibraryCtlKey(LibraryCtlStore.video, bookUid)) ||
      await lookup.hidesFiles(files);
};

const String _undoField = 'transcriptLines';
const String _moduleOffMessage = '「视频」与「书架」模块都已关闭（设置 › 功能模块）';

/// 操作本体：依赖按回调注入（测试给真服务、不起 app）。
List<FushiOp> buildVideoSubtitleTranscriptOpsFor({
  required SubtitleTranscriptService Function() service,
  required OpGates gates,
}) {
  // 视频的稿归「视频」、有声书任务的归「书架」；只给稿 id 时两边都可能，任一开着即可。
  List<ModuleId> modulesOf(CtlCall call) =>
      call.optString(VideoSubtitleTranscriptOps.bookUid.name) != null
      ? const <ModuleId>[ModuleId.video]
      : call.optString(VideoSubtitleTranscriptOps.audiobookJobId.name) != null
      ? const <ModuleId>[ModuleId.books]
      : const <ModuleId>[ModuleId.video, ModuleId.books];
  final OpGate anyModule = gates.anyModule(const <ModuleId>[
    ModuleId.video,
    ModuleId.books,
  ], _moduleOffMessage);
  final CtlCallAvailability moduleOfCall = gates.anyModuleOf(
    modulesOf,
    (CtlCall call) => switch (modulesOf(call)) {
      const <ModuleId>[ModuleId.video] => kVideoModuleOffMessage,
      const <ModuleId>[ModuleId.books] => '「书架」模块已关闭（设置 › 功能模块）',
      _ => _moduleOffMessage,
    },
  );
  return <FushiOp>[
    VideoSubtitleTranscriptOps.read.bind(
      handler: (OpArgs args) => _guarded(
        () => service().read(
          _selector(args),
          offset: args.integer(VideoSubtitleTranscriptOps.offset) ?? 0,
          limit: _limit(args),
        ),
      ),
      availability: anyModule,
      availabilityFor: moduleOfCall,
    ),
    VideoSubtitleTranscriptOps.write.bind(
      handler: (OpArgs args) => _guarded(() async {
        final SubtitleTranscriptWrite write = await service().write(
          _selector(args),
          revision: args.requiredText(VideoSubtitleTranscriptOps.revision),
          lines: _lines(args),
          dryRun: args.boolean(VideoSubtitleTranscriptOps.dryRun) ?? false,
        );
        // 凭据里是没换过词的原文，只进撤销回执，不进回包。
        if (write.undo case final Map<String, Object?> undo) {
          args.undoReceipt?.data.addAll(undo);
        }
        return write.result;
      }),
      availability: anyModule,
      availabilityFor: allCallGates(<CtlCallAvailability>[
        moduleOfCall,
        gates.writesUnless(isDryRunCall),
      ]),
      undo: OpUndo(
        record: (OpArgs args, Map<String, Object?> before, Object? result) {
          final Map<String, Object?> data = <String, Object?>{
            ...?args.undoReceipt?.data,
          };
          final Object? lines = data['lines'];
          return OpUndoRecord(
            payload: data,
            after: lines is List ? '${lines.length} lines' : null,
          );
        },
        ownedFields: const <String>{_undoField},
        // 试运行、没有一行真的改了：没有凭据，撤销无事可做。
        affectedFields: opUndoFieldsWhen(
          (Map<String, Object?> payload) => payload['lines'] is List,
          const <String>{_undoField},
        ),
        restore: ConditionalRestore((
          Map<String, Object?> payload,
          Set<String> _,
        ) async {
          return await _guarded(() => service().revert(payload))
              ? const OpUndoOutcome.done()
              : const OpUndoOutcome.superseded('字幕稿之后又改过或重新生成过，没有放回');
        }),
      ),
    ),
  ];
}

SubtitleTranscriptSelector _selector(OpArgs args) {
  final String? bookUid = args.text(VideoSubtitleTranscriptOps.bookUid);
  final String? jobId = args.text(VideoSubtitleTranscriptOps.audiobookJobId);
  final String? transcriptId = args.text(
    VideoSubtitleTranscriptOps.transcriptId,
  );
  if (<String?>[bookUid, jobId, transcriptId].nonNulls.length != 1) {
    throw const CtlFailure.badRequest(
      'bookUid、audiobookJobId、transcriptId 必须且只能给一个',
    );
  }
  return SubtitleTranscriptSelector(
    bookUid: bookUid,
    audiobookJobId: jobId,
    transcriptId: transcriptId,
    episode: args.integer(VideoSubtitleTranscriptOps.episode),
    language:
        VideoSubtitleLanguage.fromTag(
          args.text(VideoSubtitleTranscriptOps.language),
        ) ??
        VideoSubtitleLanguage.japanese,
  );
}

int _limit(OpArgs args) {
  final int limit =
      args.integer(VideoSubtitleTranscriptOps.limit) ??
      VideoSubtitleTranscriptOps.defaultLimit;
  if (limit > VideoSubtitleTranscriptOps.maxLimit) {
    throw const CtlFailure.badRequest(
      'limit 最多 ${VideoSubtitleTranscriptOps.maxLimit}',
    );
  }
  return limit;
}

List<TranscriptLineEdit> _lines(OpArgs args) {
  final List<Map<String, Object?>> raw =
      args.objects(VideoSubtitleTranscriptOps.lines) ??
      const <Map<String, Object?>>[];
  if (raw.isEmpty) throw const CtlFailure.badRequest('lines 是空的');
  return <TranscriptLineEdit>[
    for (final Map<String, Object?> line in raw)
      switch ((line['id'], line['text'], line['rev'])) {
        (final int id, final String text, final String rev)
            when rev.isNotEmpty =>
          (id: id, text: text, rev: rev),
        _ => throw const CtlFailure.badRequest(
          'lines 的每一项要有整数 id、字符串 text 和读取时给的 rev',
        ),
      },
  ];
}

Future<T> _guarded<T>(Future<T> Function() run) async {
  try {
    return await run();
  } on SubtitleTranscriptRefused catch (e) {
    throw switch (e.problem) {
      SubtitleTranscriptProblem.notFound => CtlFailure.notFound(e.message),
      SubtitleTranscriptProblem.badSelector => CtlFailure.badRequest(e.message),
      SubtitleTranscriptProblem.conflict => CtlFailure.conflict(e.message),
      SubtitleTranscriptProblem.rejected => CtlFailure.rejected(e.message),
    };
  }
}
