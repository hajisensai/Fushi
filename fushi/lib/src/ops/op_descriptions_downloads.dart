import 'package:fushi/src/media/online/host/online_write_gate.dart';
import 'package:fushi_cli/fushi_cli.dart';

import 'package:fushi/src/ops/op_describe_kit.dart';

/// 下载类操作描述（spec `docs/specs/2026-10-26-ai-operations-agent-design.md` §4、§5.2）：
///
/// - 在线源的两个下载队列（`ctl_online_routes.dart`）：漫画章节队列
///   （`MangaDownloadService`）、视频源剧集（app 级互联下载管理器），以及 CLI 发起
///   的小说整本下载任务；
/// - 「AI 下载」会话（`ctl_ai_download_routes.dart`）。
///
/// 下载中心本体（磁链 / 直链任务表，`/api/admin/downloads`）归 data 域描述。
List<OpDescription> describeDownloadOps(OpDescribeKit kit) {
  return <OpDescription>[
    // ── CLI 发起的小说整本下载任务 ────────────────────────────────────────
    OpDescription(
      id: 'online.task.list',
      method: 'GET',
      pattern: '/api/admin/online/tasks',
      summary:
          'List whole-book novel download tasks started by online.source.download '
          'or an AI download session (status, done / total chapters, resultKey).',
    ),
    OpDescription(
      id: 'online.task.get',
      method: 'GET',
      pattern: '/api/admin/online/tasks/:id',
      summary: 'Progress of one novel download task.',
      params: const <OpParam>[_taskId],
    ),
    OpDescription(
      id: 'online.task.cancel',
      method: 'POST',
      pattern: '/api/admin/online/tasks/:id/cancel',
      summary:
          'Cancel a running novel download task (stops between chapters). A '
          'cancelled download cannot be resumed, so the user confirms.',
      risk: OpRisk.irreversible,
      params: const <OpParam>[_taskId],
    ),
    // ── 漫画章节下载队列 ──────────────────────────────────────────────────
    OpDescription(
      id: 'online.manga-download.list',
      method: 'GET',
      pattern: '/api/admin/online/manga-downloads',
      summary:
          'List manga chapter download jobs (status, pages done / total, error).',
      params: const <OpParam>[
        OpParam.stringList(
          'status',
          description:
              'Only these statuses: queued, running, paused, done, failed, '
              'cancelled.',
        ),
        OpParam.string(
          'book',
          description: 'Only jobs of this bookKey (from online.source.add).',
        ),
      ],
    ),
    OpDescription(
      id: 'online.manga-download.clear',
      method: 'DELETE',
      pattern: '/api/admin/online/manga-downloads',
      summary:
          'Remove all finished (done / failed / cancelled) manga download job rows. '
          'Downloaded chapters stay; the rows cannot be restored, so the user '
          'confirms.',
      risk: OpRisk.irreversible,
      params: const <OpParam>[
        OpParam.boolean(
          'finished',
          description: 'Must be true (only finished jobs can be cleared).',
          required: true,
        ),
        OpParam.userGate('confirm', description: 'Destructive-action consent.'),
      ],
    ),
    OpDescription(
      id: 'online.manga-download.cancel',
      method: 'POST',
      pattern: '/api/admin/online/manga-downloads/:id/cancel',
      summary:
          'Cancel a queued, running or paused manga chapter download (partial '
          'pages are discarded). Undo re-queues it (retry).',
      risk: OpRisk.write,
      params: const <OpParam>[_mangaJobId],
      undo: _inverseUndo(
        kit,
        method: 'POST',
        pattern: '/api/admin/online/manga-downloads/:id/retry',
        describe: 'cancelled',
      ),
    ),
    OpDescription(
      id: 'online.manga-download.retry',
      method: 'POST',
      pattern: '/api/admin/online/manga-downloads/:id/retry',
      summary:
          'Re-queue a failed or cancelled manga chapter download. Undo cancels it '
          'again while it has not finished.',
      risk: OpRisk.write,
      params: const <OpParam>[_mangaJobId],
      undo: _inverseUndo(
        kit,
        method: 'POST',
        pattern: '/api/admin/online/manga-downloads/:id/cancel',
        describe: 'queued',
      ),
    ),
    OpDescription(
      id: 'online.manga-download.pause',
      method: 'POST',
      pattern: '/api/admin/online/manga-downloads/:id/pause',
      summary:
          'Pause a queued or running manga chapter download. Downloaded pages '
          'are kept and the job stays paused across restarts. Undo resumes it.',
      risk: OpRisk.write,
      params: const <OpParam>[_mangaJobId],
      undo: _inverseUndo(
        kit,
        method: 'POST',
        pattern: '/api/admin/online/manga-downloads/:id/resume',
        describe: 'paused',
      ),
    ),
    OpDescription(
      id: 'online.manga-download.resume',
      method: 'POST',
      pattern: '/api/admin/online/manga-downloads/:id/resume',
      summary:
          'Resume a paused manga chapter download; it continues from the pages '
          'already on disk. Undo pauses it again.',
      risk: OpRisk.write,
      params: const <OpParam>[_mangaJobId],
      undo: _inverseUndo(
        kit,
        method: 'POST',
        pattern: '/api/admin/online/manga-downloads/:id/pause',
        describe: 'resumed',
      ),
    ),
    OpDescription(
      id: 'online.manga-download.remove',
      method: 'DELETE',
      pattern: '/api/admin/online/manga-downloads/:id',
      summary:
          'Delete one manga download job row (a running one is cancelled first; '
          'downloaded chapter content stays). Cannot be restored, so the user '
          'confirms.',
      risk: OpRisk.irreversible,
      params: const <OpParam>[
        _mangaJobId,
        OpParam.userGate('confirm', description: 'Destructive-action consent.'),
      ],
    ),
    // ── 视频源剧集下载 ────────────────────────────────────────────────────
    OpDescription(
      id: 'online.episode-download.list',
      method: 'GET',
      pattern: '/api/admin/online/episode-downloads',
      summary:
          'List video-extension episode downloads (status, progress, canPause, '
          'canResume); all=true also lists peer / media-server pulls.',
      params: const <OpParam>[
        OpParam.boolean(
          'all',
          description: 'Include downloads from paired devices / media servers.',
        ),
      ],
    ),
    OpDescription(
      id: 'online.episode-download.get',
      method: 'GET',
      pattern: '/api/admin/online/episode-downloads/:id',
      summary: 'One episode download task.',
      params: const <OpParam>[_episodeTaskId],
    ),
    OpDescription(
      id: 'online.episode-download.pause',
      method: 'POST',
      pattern: '/api/admin/online/episode-downloads/:id/pause',
      summary:
          'Pause an episode download (keeps the partial file). Undo resumes it.',
      risk: OpRisk.write,
      params: const <OpParam>[_episodeTaskId],
      undo: _inverseUndo(
        kit,
        method: 'POST',
        pattern: '/api/admin/online/episode-downloads/:id/resume',
        describe: 'paused',
      ),
    ),
    OpDescription(
      id: 'online.episode-download.resume',
      method: 'POST',
      pattern: '/api/admin/online/episode-downloads/:id/resume',
      summary:
          'Resume or retry a paused / failed episode download. Undo pauses it '
          'again while it is still running.',
      risk: OpRisk.write,
      params: const <OpParam>[_episodeTaskId],
      undo: _inverseUndo(
        kit,
        method: 'POST',
        pattern: '/api/admin/online/episode-downloads/:id/pause',
        describe: 'resumed',
      ),
    ),
    OpDescription(
      id: 'online.episode-download.remove',
      method: 'DELETE',
      pattern: '/api/admin/online/episode-downloads/:id',
      summary:
          'Remove an episode download task (pause it first if running). '
          'deleteFiles=true also deletes the partial file, or for a finished '
          'video-extension episode the downloaded file and its library row. '
          'Cannot be undone, so the user confirms.',
      risk: OpRisk.irreversible,
      params: const <OpParam>[
        _episodeTaskId,
        OpParam.boolean(
          'deleteFiles',
          description: 'Also delete the partial / downloaded file.',
        ),
        OpParam.userGate('confirm', description: 'Destructive-action consent.'),
      ],
    ),
    // ── 「AI 下载」会话 ───────────────────────────────────────────────────
    OpDescription(
      id: 'downloads.ai-session.list',
      method: 'GET',
      pattern: '/api/admin/ai-download/sessions',
      summary: 'List open AI download sessions (id, domain, stage).',
    ),
    OpDescription(
      id: 'downloads.ai-session.start',
      method: 'POST',
      pattern: '/api/admin/ai-download/sessions',
      summary:
          'Open an AI download session from one sentence ("download Frieren '
          'episode 3", a novel title…). It parses and searches only; nothing is '
          'downloaded until downloads.ai-session.confirm. Returns the session id.',
      params: const <OpParam>[
        OpParam.string(
          'domain',
          description: 'video (anime / films), novel, manga or game.',
          required: true,
          enumValues: <String>['video', 'novel', 'manga', 'game'],
        ),
        OpParam.string(
          'text',
          description: 'What the user wants, in their words.',
          required: true,
        ),
        _wait,
      ],
    ),
    OpDescription(
      id: 'downloads.ai-session.get',
      method: 'GET',
      pattern: '/api/admin/ai-download/sessions/:id',
      summary:
          'Current view of an AI download session: stage, pending question with '
          'options, candidates, statuses.',
      params: const <OpParam>[_sessionId, _wait],
    ),
    OpDescription(
      id: 'downloads.ai-session.close',
      method: 'DELETE',
      pattern: '/api/admin/ai-download/sessions/:id',
      summary: 'Close an AI download session (started downloads keep running).',
      params: const <OpParam>[_sessionId],
    ),
    OpDescription(
      id: 'downloads.ai-session.say',
      method: 'POST',
      pattern: '/api/admin/ai-download/sessions/:id/say',
      summary:
          'Send a free-text reply to an AI download session. In a video session a '
          'reply that means "yes, go ahead" submits the download / subscription, '
          'so the user confirms each reply.',
      risk: OpRisk.irreversible,
      params: const <OpParam>[
        _sessionId,
        OpParam.string('text', description: 'The reply.', required: true),
        _wait,
      ],
    ),
    OpDescription(
      id: 'downloads.ai-session.choose',
      method: 'POST',
      pattern: '/api/admin/ai-download/sessions/:id/choose',
      summary:
          'Answer the pending question (video: option id / 1-based number / label; '
          'other domains: candidate ids). Picking the confirm option or a specific '
          'release in a video session submits it, so the user confirms.',
      risk: OpRisk.irreversible,
      params: const <OpParam>[
        _sessionId,
        OpParam.stringList(
          'answers',
          description:
              'Video: exactly one answer; novel/manga/game: candidate ids.',
          required: true,
        ),
        _wait,
      ],
    ),
    OpDescription(
      id: 'downloads.ai-session.confirm',
      method: 'POST',
      pattern: '/api/admin/ai-download/sessions/:id/confirm',
      summary:
          'Confirm the session\'s current selection: starts the downloads / '
          'creates the subscription (may show an in-app dialog). Cannot be undone, '
          'so the user confirms.',
      risk: OpRisk.irreversible,
      needsUi: true,
      params: const <OpParam>[_sessionId, _wait],
    ),
    OpDescription(
      id: 'downloads.ai-session.cancel',
      method: 'POST',
      pattern: '/api/admin/ai-download/sessions/:id/cancel',
      summary:
          'Cancel the session\'s current flow; also cancels novel downloads it '
          'started (they cannot be resumed), so the user confirms.',
      risk: OpRisk.irreversible,
      params: const <OpParam>[_sessionId],
    ),
    OpDescription(
      id: 'downloads.ai-session.restart',
      method: 'POST',
      pattern: '/api/admin/ai-download/sessions/:id/restart',
      summary:
          'Reset the session to the start (forgets the current search; started '
          'downloads are not touched).',
      params: const <OpParam>[_sessionId],
    ),
    OpDescription(
      id: 'downloads.ai-session.franchise-toggle',
      method: 'POST',
      pattern: '/api/admin/ai-download/sessions/:id/franchise',
      summary:
          'Video sessions: tick / untick one entry (1-based) of the "whole '
          'franchise" list before confirming.',
      params: const <OpParam>[
        _sessionId,
        OpParam.integer(
          'index',
          description: '1-based entry number in the franchise list.',
          required: true,
        ),
      ],
    ),
  ];
}

// ── 共用参数 ──────────────────────────────────────────────────────────────

const OpParam _taskId = OpParam.string(
  'id',
  description: 'Task id from online.task.list / online.source.download.',
  required: true,
  inPath: true,
);

const OpParam _mangaJobId = OpParam.string(
  'id',
  description: 'Job id from online.manga-download.list.',
  required: true,
  inPath: true,
);

const OpParam _episodeTaskId = OpParam.string(
  'id',
  description:
      'Task id from online.episode-download.list (taskIds of online.source.download).',
  required: true,
  inPath: true,
);

const OpParam _sessionId = OpParam.string(
  'id',
  description: 'Session id from downloads.ai-session.start / list.',
  required: true,
  inPath: true,
);

const OpParam _wait = OpParam.integer(
  'wait',
  description:
      'Seconds to wait until the session is idle before answering (searching '
      'takes seconds to tens of seconds); default 0.',
);

// ── 私有助手（可能值得提进 OpDescribeKit） ───────────────────────────────

/// 撤销 = 对同一个 `:id` 调反向路由。反向路由回 404（对象没了）或 409（状态已变，
/// 如任务已下完、已被手动重试）都算「执行后又被改过」→ superseded，而不是失败。
OpUndo _inverseUndo(
  OpDescribeKit kit, {
  required String method,
  required String pattern,
  required String describe,
}) => OpUndo(
  ownedFields: const <String>{'status'},
  record: (CtlCall call, Map<String, Object?> before, Object? result) =>
      OpUndoRecord(
        payload: <String, Object?>{
          'id': call.params['id'],
          if (result is Map)
            'createdAt': result['createdAt'] ?? result['startedAt'],
        },
        after: '${call.params['id']} $describe',
      ),
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final String id = '${payload['id']}';
    final String queue = pattern.contains('manga-downloads')
        ? 'mangaDownloads'
        : 'episode:$id';
    return onlineWriteGate.runReentrant(queue, () async {
      try {
        await kit.callRoute(
          method,
          pattern,
          params: <String, String>{'id': id},
          body: <String, Object?>{
            'expected': <String, Object?>{
              fields.single: switch (describe) {
                'cancelled' => const <String>['cancelled'],
                'paused' => const <String>['paused'],
                _ => const <String>['queued', 'running'],
              },
              'createdAt': ?payload['createdAt'],
            },
          },
        );
        return const OpUndoOutcome.done();
      } on CtlFailure catch (failure) {
        return failure.status == 404 || failure.status == 409
            ? OpUndoOutcome.superseded(failure.message)
            : OpUndoOutcome.failed(failure.message ?? failure.code);
      }
    });
  }),
);
