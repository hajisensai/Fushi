import 'package:fushi_cli/fushi_cli.dart';

import 'package:fushi/src/ops/op_describe_kit.dart';

/// 下载类操作描述（spec `docs/specs/2026-10-26-ai-operations-agent-design.md` §4、§5.2）：
///
/// 「AI 下载」会话（`ctl_ai_download_routes.dart`）。在线源的下载队列在
/// `op_descriptions_online_downloads.dart`（随在线源路由一起登记）。
///
/// 下载中心本体（磁链 / 直链任务表，`/api/admin/downloads`）归 data 域描述。
List<OpDescription> describeDownloadOps(OpDescribeKit kit) {
  return <OpDescription>[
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
      aiUses: const <OpAiUse>[OpAiUse.primary('videoAcquire')],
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
