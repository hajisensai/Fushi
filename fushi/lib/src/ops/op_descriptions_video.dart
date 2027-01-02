import 'dart:io';

import 'package:fushi/src/media/video/video_ocr_cli_consent.dart'
    show videoOcrWantsAi;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart'
    show VideoSourceScrapeConfirmation, VideoSourceScrapeTaskController;
import 'package:fushi_engine/media/video/metadata/video_work_claim_snapshot.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/library_subtitle_fill.dart'
    show subtitleFileStamp, deleteSubtitleIfCurrent;
import 'package:fushi_engine/media/video/video_subtitle_source.dart'
    show SubtitleTrackOff, SubtitleTrackRef;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/video/subtitle/library_subtitle_fill_entry.dart'
    show librarySubtitleFillController;
import 'package:fushi/src/ops/ctl_video_support.dart'
    show CtlVideoWorkId, ctlVideoConfirmationId, ctlVideoScrapeIdentifies;
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service_entry.dart'
    show appVideoSubtitleService;
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/ops/op_descriptions_video_organize.dart';
import 'package:fushi/src/ops/op_task_status.dart';
import 'package:fushi/src/ops/op_descriptions_library.dart' show opUndoDisplay;

/// 视频库、播放器遥控、字幕的操作描述（spec `docs/specs/2026-10-26-ai-operations-agent-design.md` §4）。
///
/// 覆盖 `buildVideoCtlRoutes` 返回的全部路由。撤销形态：
/// - 在线字幕下载（`video.subtitle.fetch` / `video.subtitle.download`）= 删掉这次
///   新写的那份 sidecar（路由不覆盖已有同名字幕；`alreadyHasSubtitle` 什么都没写，撤销
///   不动任何文件；文件早于本次执行或之后被改过都报 superseded）；
/// - 播放器音量 / 音轨 / 主副字幕（都会持久化）= 执行前快照，撤销写回；
/// - 专名表整表替换 = 写回旧表；
/// - 刮削认领（`video.scrape.confirm` 选候选 / 指定身份、`video.work.identify`）=
///   执行前抓作品单元的整块快照（[captureVideoWorkClaimSnapshot]，清单见该文件头），
///   撤销时恢复到认领前，认领前没有身份的作品回到待确认队列；认领后身份 / 资料 /
///   标题 / 封面 / sidecar 被手动改过报 superseded。跳过（skip）什么也不写，撤销即完成。
List<OpDescription> describeVideoOps(OpDescribeKit kit) {
  return <OpDescription>[
    ..._describeScrapeOps(kit),
    ...describeVideoOrganizeOps(kit),
    ..._describePlayerOps(kit),
    ..._describeSubtitleOps(kit),
  ];
}

Map<String, Object?> _map(Object? raw) => raw is Map
    ? <String, Object?>{
        for (final MapEntry<Object?, Object?> e in raw.entries)
          '${e.key}': e.value,
      }
    : const <String, Object?>{};

const String _video = '/api/admin/video';
const String _player = '$_video/player';
const String _jobs = '$_video/jobs';

const OpParam _workIdParam = OpParam.string(
  'id',
  description:
      'Work id (book:<bookUid> or collection:<id>) from video.work.list.',
  required: true,
  inPath: true,
);

const OpParam _waitParam = OpParam.boolean(
  'wait',
  description: 'Wait until it finishes before returning.',
);

// ─────────────────────────────────────────────────────────────────────────
// 刮削
// ─────────────────────────────────────────────────────────────────────────

List<OpDescription> _describeScrapeOps(OpDescribeKit kit) => <OpDescription>[
  OpDescription(
    id: 'video.work.list',
    method: 'GET',
    pattern: '$_video/works',
    summary:
        'List video works of local video sources (plus local videos without a '
        'source, reported with sourceId null) with their scraped identity '
        '(provider:id), or with pending=true the works waiting for confirmation '
        'and why.',
    params: const <OpParam>[
      OpParam.boolean(
        'pending',
        description: 'Only works waiting for manual confirmation.',
      ),
    ],
  ),
  OpDescription(
    id: 'video.work.candidates',
    method: 'GET',
    pattern: '$_video/works/:id/candidates',
    summary:
        'Search metadata candidates (AniDB / MAL / TMDB / Bangumi) for a work, like the '
        '"re-scrape" search box. Read-only.',
    params: const <OpParam>[
      _workIdParam,
      OpParam.string(
        'q',
        description:
            'Search text or explicit id (anidb:123); default: work title.',
      ),
      OpParam.string(
        'provider',
        description: 'Only this provider.',
        enumValues: videoMetadataProviderKeys,
      ),
      OpParam.string(
        'type',
        description: 'Media form: tv or movie.',
        enumValues: <String>['tv', 'movie'],
      ),
    ],
  ),
  OpDescription(
    id: 'video.work.identify',
    method: 'POST',
    pattern: '$_video/works/:id/identify',
    summary:
        'Set a work\'s metadata identity (provider + external id) and re-scrape '
        'it (overwrites title, artwork and episode metadata). Undo restores '
        'the previous identity and metadata (an unidentified work goes back to '
        'the pending list).',
    risk: OpRisk.write,
    params: const <OpParam>[
      _workIdParam,
      OpParam.string(
        'provider',
        description: 'anidb, mal, tmdb or bangumi.',
        required: true,
        enumValues: videoMetadataProviderKeys,
      ),
      OpParam.string(
        'externalId',
        description:
            'Numeric id at that provider (from video.work.candidates).',
        required: true,
      ),
      OpParam.string(
        'type',
        description: 'tv or movie (TMDB).',
        enumValues: <String>['tv', 'movie'],
      ),
      OpParam.boolean(
        'wait',
        description:
            'false = return immediately after queuing (default waits).',
      ),
    ],
    undo: _claimUndo(
      kit,
      unitKeyOf: (CtlCall call) async =>
          CtlVideoWorkId.parse(call.params['id']!).stableKey,
      claimedOf: (Object? result) {
        final Map<String, Object?> identity = _map(_map(result)['identity']);
        return identity['provider'] == null || identity['externalId'] == null
            ? null
            : '${identity['provider']}:${identity['externalId']}';
      },
    ),
  ),
  OpDescription(
    id: 'video.scrape.status',
    method: 'GET',
    pattern: '$_video/scrape',
    summary:
        'Scrape status: running batch progress, pending confirmation, manual '
        'queue and recent scrape runs.',
    params: const <OpParam>[
      OpParam.integer('limit', description: 'Recent runs to list (1-50).'),
    ],
  ),
  OpDescription(
    id: 'video.scrape.start',
    method: 'POST',
    pattern: '$_video/scrape',
    summary:
        'Scrape a whole video source (numeric source id) or re-scrape one work '
        '(work id); overwrites scraped metadata. Progress via video.scrape.status.',
    risk: OpRisk.irreversible,
    aiUses: const <OpAiUse>[OpAiUse.assist('videoIdentify')],
    ai: OpAiRuntime(
      needed: (CtlCall call, String feature) => ctlVideoScrapeIdentifies(
        kit.context.appModel.database,
        call.optString('target'),
      ),
    ),
    params: const <OpParam>[
      OpParam.string(
        'target',
        description:
            'Source id (library.source.list) or work id (video.work.list).',
        required: true,
      ),
      _waitParam,
      OpParam.boolean(
        'interactive',
        description:
            'Source scrape pauses on ambiguous works for video.scrape.confirm.',
      ),
      OpParam.boolean(
        'allowOverwrite',
        description: 'Also overwrite protected external NFO / image files.',
      ),
      OpParam.userGate(
        'confirm',
        description: 'User confirmed overwriting external NFO / images.',
      ),
    ],
  ),
  OpDescription(
    id: 'video.scrape.cancel',
    method: 'POST',
    pattern: '$_video/scrape/cancel',
    summary: 'Cancel the running scrape batch (stops at the next boundary).',
    risk: OpRisk.irreversible,
  ),
  OpDescription(
    id: 'video.relation.refresh',
    method: 'POST',
    pattern: '$_video/relations/refresh',
    summary:
        'Fill in missing series relations (prequel / sequel) for already '
        'scraped works. Only touches series relations, never other work '
        'metadata; the only network use is one TMDB collection request per '
        'collection whose scraped movie snapshots lack the member list (none '
        'once filled). Returns counts: tmdb {missing, refreshed, requests, '
        'failed} (absent without a TMDB key), works, worksWithRelations, rows, '
        'bound.',
    risk: OpRisk.irreversible,
  ),
  OpDescription(
    id: 'video.scrape.confirmation',
    method: 'GET',
    pattern: '$_video/scrape/confirmation',
    summary:
        'The work currently waiting for confirmation in an interactive scrape '
        'and its numbered candidates (AI suggestion included).',
    params: const <OpParam>[
      OpParam.boolean(
        'wait',
        description: 'Wait until a confirmation appears or the batch ends.',
      ),
      OpParam.integer(
        'timeout',
        description: 'Wait timeout in seconds (1-600, default 60).',
      ),
    ],
  ),
  OpDescription(
    id: 'video.scrape.confirm',
    method: 'POST',
    pattern: '$_video/scrape/confirmation',
    summary:
        'Answer the pending scrape confirmation: pick a candidate, give an '
        'explicit identity, or skip (work goes to the pending list). Writes the '
        'chosen identity and metadata; undo restores the work to before the '
        'answer (back to the pending list if it had no identity).',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'action',
        description: 'pick, identity or skip.',
        required: true,
        enumValues: <String>['pick', 'identity', 'skip'],
      ),
      OpParam.integer('index', description: 'pick: 1-based candidate number.'),
      OpParam.string(
        'provider',
        description: 'identity: anidb, mal, tmdb or bangumi.',
        enumValues: videoMetadataProviderKeys,
      ),
      OpParam.string(
        'externalId',
        description: 'identity: numeric id at the provider.',
      ),
      OpParam.string(
        'type',
        description: 'identity: tv or movie.',
        enumValues: <String>['tv', 'movie'],
      ),
      OpParam.string(
        'id',
        description:
            'Confirmation id from video.scrape.confirmation (guards against '
            'answering a different item).',
      ),
    ],
    undo: _claimUndo(
      kit,
      skip: (CtlCall call) =>
          '${call.body['action']}'.trim().toLowerCase() == 'skip',
      unitKeyOf: (CtlCall call) async {
        final VideoSourceScrapeConfirmation? pending = _pendingConfirmation(
          kit,
        );
        // 没有待确认项：路由自己会回 409，这里不抓快照。
        if (pending == null) return null;
        final String? key = pending.workStableKey;
        if (key == null) {
          throw const CtlFailure.conflict('待确认项没有作品键，抓不了撤销快照');
        }
        return key;
      },
      confirmationIdOf: () {
        final VideoSourceScrapeConfirmation? pending = _pendingConfirmation(
          kit,
        );
        return pending == null ? null : ctlVideoConfirmationId(pending).value;
      },
      claimedOf: (Object? result) =>
          _map(_map(result)['picked'])['identity'] as String?,
    ),
  ),
];

VideoSourceScrapeConfirmation? _pendingConfirmation(OpDescribeKit kit) => kit
    .context
    .appModel
    .videoScrapeRuntime
    ?.currentController
    ?.pendingConfirmation;

/// 认领撤销备份目录（`<thumbnails>/undo_backups/video_claim/`，与书封面撤销备份同一
/// 落点，30 天清理）。
Directory _claimBackupDirectory(OpDescribeKit kit) => Directory(
  p.join(
    kit.context.appModel.thumbnailsDirectory.path,
    'undo_backups',
    'video_claim',
  ),
);

/// 认领撤销：执行前抓 [unitKeyOf] 单元的快照（[skip] 为真时不抓——跳过不写库），
/// 撤销时按 [claimedOf] 给出的认领身份判 superseded 后整块恢复。
/// [confirmationIdOf]：抓快照那一刻的待确认项 id；与路由实际回答的那一项（结果里的
/// `id`）不符时快照不是这次回答的作品，撤销报失败、不动库。
OpUndo _claimUndo(
  OpDescribeKit kit, {
  bool Function(CtlCall call)? skip,
  required Future<String?> Function(CtlCall call) unitKeyOf,
  String? Function()? confirmationIdOf,
  required String? Function(Object? result) claimedOf,
}) => opCustomUndo(
  capture: (CtlCall call) async {
    if (skip?.call(call) == true) return <String, Object?>{'skip': true};
    final String? unitKey = await unitKeyOf(call);
    if (unitKey == null) return const <String, Object?>{};
    final String? confirmationId = confirmationIdOf?.call();
    final VideoWorkClaimSnapshot snapshot;
    try {
      snapshot = await captureVideoWorkClaimSnapshot(
        kit.context.appModel.database,
        unitKey,
        backupDirectory: _claimBackupDirectory(kit),
      );
    } on FormatException catch (e) {
      throw CtlFailure.badRequest(e.message);
    }
    return <String, Object?>{
      'snapshot': snapshot.toJson(),
      'confirmationId': ?confirmationId,
    };
  },
  payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) {
    if (before['skip'] == true || before['snapshot'] == null) {
      return <String, Object?>{'skip': true};
    }
    final Object? answeredId = _map(result)['id'];
    return <String, Object?>{
      'snapshot': before['snapshot'],
      'claimed': claimedOf(result),
      if (before['confirmationId'] != null &&
          answeredId != null &&
          before['confirmationId'] != answeredId)
        'mismatch': true,
    };
  },
  describe: (Map<String, Object?> payload) => payload['skip'] == true
      ? null
      : opUndoDisplay(<String, Object?>{
          'work': _map(payload['snapshot'])['unitKey'],
          'identity': payload['claimed'],
        }),
  ownedFields: _videoClaimFields,
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> ownedFields,
  ) async {
    if (!ownedFields.containsAll(_videoClaimFields)) {
      return const OpUndoOutcome.superseded();
    }
    if (payload['skip'] == true) return const OpUndoOutcome.done();
    final VideoWorkClaimSnapshot snapshot;
    try {
      snapshot = VideoWorkClaimSnapshot.fromJson(payload['snapshot']);
    } on FormatException catch (e) {
      return OpUndoOutcome.failed('撤销载荷损坏：${e.message}');
    }
    if (payload['mismatch'] == true) {
      return const OpUndoOutcome.failed('撤销快照与实际回答的不是同一个待确认作品，未改动');
    }
    final VideoSourceScrapeTaskController? controller =
        kit.context.appModel.videoScrapeRuntime?.currentController;
    final VideoWorkClaimRevertResult result = await revertVideoWorkClaim(
      kit.context.appModel.database,
      snapshot,
      claimedIdentity: payload['claimed'] as String?,
      stagingParent: _claimBackupDirectory(kit),
      isScrapeBusy: controller?.isBusy ?? false,
    );
    switch (result.status) {
      case VideoWorkClaimRevertStatus.restored:
        return const OpUndoOutcome.done();
      case VideoWorkClaimRevertStatus.nothingToRevert:
        await discardVideoWorkClaimBackups(snapshot);
        return const OpUndoOutcome.done();
      case VideoWorkClaimRevertStatus.superseded:
        return OpUndoOutcome.superseded(result.message);
      case VideoWorkClaimRevertStatus.failed:
        return OpUndoOutcome.failed(result.message ?? 'failed');
    }
  }),
);

// ─────────────────────────────────────────────────────────────────────────
// 播放页遥控
// ─────────────────────────────────────────────────────────────────────────

const String _needsPlayer = 'Needs a video playing in the app window.';

/// 当前选中的音轨 id（音轨列表里 selected 的那条）。
String? _selectedTrack(Object? response) {
  final Object? tracks = _map(response)['tracks'];
  if (tracks is! List) return null;
  for (final Object? t in tracks) {
    final Map<String, Object?> track = _map(t);
    if (track['selected'] == true) return '${track['id']}';
  }
  return null;
}

/// 只读写本次遥控的字段。换集时页对象可能不变，实体身份必须用 activeBookUid。
/// 同步快照与下发命令之间没有 await，避免枚举字幕文件期间用户改轨又被覆盖。
Object? _playerField(VideoPlaybackSnapshot state, String field) =>
    switch (field) {
      'volume' => state.volume,
      'audioTrackId' => state.audioTrackId,
      'subtitleSource' => state.subtitleSource,
      'secondarySubtitleSource' => state.secondarySubtitleSource,
      _ => throw ArgumentError.value(field),
    };

OpUndo _videoPlayerUndo(
  OpDescribeKit kit,
  String field,
  Object? Function(CtlCall call, Object? result) newValue,
) => opCustomUndo(
  ownedFields: <String>{
    field,
    if (field == 'subtitleSource') 'secondarySubtitleSource',
  },
  capture: (CtlCall call) async {
    final VideoPlaybackRemote? remote = videoPlaybackRemotes.current.value;
    final VideoPlaybackSnapshot? state = remote?.snapshot();
    if (remote is! VideoPlayerRemoteControl || state == null) {
      throw const CtlFailure.conflict('没有就绪的视频播放页');
    }
    final String selected =
        field == 'subtitleSource' && call.body['secondary'] == true
        ? 'secondarySubtitleSource'
        : field;
    return <String, Object?>{
      'bookUid': (remote as VideoPlayerRemoteControl).activeBookUid,
      'field': selected,
      'old': _playerField(state, selected),
    };
  },
  payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
      <String, Object?>{...before, 'new': newValue(call, result)},
  describe: (Map<String, Object?> payload) => opUndoDisplay(payload['new']),
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> ownedFields,
  ) async {
    if (!kit.context.gates.video().isAvailable) {
      return const OpUndoOutcome.failed('视频模块已关闭');
    }
    final String? selected = payload['field'] as String?;
    final VideoPlaybackRemote? remote = videoPlaybackRemotes.current.value;
    final VideoPlaybackSnapshot? state = remote?.snapshot();
    if (selected == null ||
        !ownedFields.contains(selected) ||
        remote is! VideoPlayerRemoteControl ||
        state == null) {
      return const OpUndoOutcome.superseded();
    }
    final VideoPlayerRemoteControl control = remote as VideoPlayerRemoteControl;
    final Object? current = _playerField(state, selected);
    final Object? expected = payload['new'];
    final Object? old = payload['old'];
    if (control.activeBookUid != payload['bookUid'] ||
        !payload.containsKey('new') ||
        !payload.containsKey('old') ||
        current != expected) {
      return const OpUndoOutcome.superseded();
    }
    if (old == expected) return const OpUndoOutcome.done();
    try {
      switch (selected) {
        case 'volume':
          if (old is! num) return const OpUndoOutcome.failed('缺少原音量');
          await control.setVolume(old.toDouble());
        case 'audioTrackId':
          if (old is! String) return const OpUndoOutcome.failed('缺少原音轨');
          await control.selectAudioTrack(old);
        case 'subtitleSource':
        case 'secondarySubtitleSource':
          final bool secondary = selected == 'secondarySubtitleSource';
          final String? source = old as String?;
          if (SubtitleTrackRef.parse(source) case null || SubtitleTrackOff()) {
            await control.subtitleOff(secondary: secondary);
          } else {
            await control.selectSubtitle(source!, secondary: secondary);
          }
      }
    } on VideoRemoteFailure catch (e) {
      return OpUndoOutcome.failed(e.message);
    }
    return const OpUndoOutcome.done();
  }),
);

const OpParam _secondaryParam = OpParam.boolean(
  'secondary',
  description: 'Secondary subtitle instead of primary.',
);

List<OpDescription> _describePlayerOps(OpDescribeKit kit) => <OpDescription>[
  OpDescription(
    id: 'video.player.status',
    method: 'GET',
    pattern: _player,
    summary:
        'State of the open video player: item, position, playing, speed, '
        'volume, audio track, subtitles, current cue. active=false if none.',
  ),
  OpDescription(
    id: 'video.player.volume',
    method: 'POST',
    pattern: '$_player/volume',
    summary:
        'Set player volume 0-100 or toggle mute (persisted). $_needsPlayer',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.number('volume', description: 'Volume 0-100.'),
      OpParam.boolean('mute', description: 'Toggle mute instead.'),
    ],
    undo: _videoPlayerUndo(
      kit,
      'volume',
      (CtlCall call, Object? result) => _map(result)['volume'],
    ),
  ),
  OpDescription(
    id: 'video.player.audio.list',
    method: 'GET',
    pattern: '$_player/audio-tracks',
    summary: 'Audio tracks of the playing video. $_needsPlayer',
  ),
  OpDescription(
    id: 'video.player.audio.select',
    method: 'POST',
    pattern: '$_player/audio-track',
    summary:
        'Switch audio track (persisted per series / episode). $_needsPlayer',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'id',
        description: 'Track id from video.player.audio.list.',
        required: true,
      ),
    ],
    undo: _videoPlayerUndo(
      kit,
      'audioTrackId',
      (CtlCall call, Object? result) =>
          _selectedTrack(result) ?? call.body['id'],
    ),
  ),
  OpDescription(
    id: 'video.player.subtitle.list',
    method: 'GET',
    pattern: '$_player/subtitles',
    summary:
        'Subtitle tracks of the playing video (numbered), current primary / '
        'secondary source, and whether ASR / align / clip are available. '
        '$_needsPlayer',
  ),
  OpDescription(
    id: 'video.player.subtitle.select',
    method: 'POST',
    pattern: '$_player/subtitle',
    summary:
        'Select the primary or secondary subtitle track, or turn it off '
        '(persisted). Give source or off. $_needsPlayer',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'source',
        description:
            'Track number or source value from video.player.subtitle.list.',
      ),
      OpParam.boolean('off', description: 'Turn the subtitle off.'),
      _secondaryParam,
    ],
    undo: _videoPlayerUndo(
      kit,
      'subtitleSource',
      (CtlCall call, Object? result) => _map(
        result,
      )[call.body['secondary'] == true ? 'secondary' : 'primary'],
    ),
  ),
  OpDescription(
    id: 'video.player.subtitle.import',
    method: 'POST',
    pattern: '$_player/subtitle/import',
    summary:
        'Load an external subtitle file into the playing video and select it. '
        'Undo restores the previous selection (the file stays in the track '
        'list). $_needsPlayer',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.readPath(
        'path',
        description: 'Absolute subtitle file path.',
        required: true,
      ),
      _secondaryParam,
    ],
    undo: _videoPlayerUndo(
      kit,
      'subtitleSource',
      (CtlCall call, Object? result) => _map(result)['subtitle'],
    ),
  ),
  OpDescription(
    id: 'video.player.subtitle.ocr',
    method: 'POST',
    pattern: '$_player/subtitle/ocr',
    summary:
        'OCR a whole graphic subtitle track (PGS / VobSub) into text subtitles. '
        'May upload images to Google Lens and send low-confidence lines to the '
        'LLM. Returns a job id. $_needsPlayer',
    risk: OpRisk.irreversible,
    longRunning: true,
    taskIdOf: opTaskIdFromId,
    taskStatus: (String id) => opVideoJobTaskStatus(kit, id),
    aiUses: const <OpAiUse>[OpAiUse.assist('mangaOcr')],
    ai: OpAiRuntime(
      needed: (CtlCall call, String feature) => videoOcrWantsAi(
        kit.context.preferences,
        consent: call.optBool('consentLlm'),
      ),
    ),
    params: const <OpParam>[
      OpParam.string(
        'source',
        description:
            'Graphic track number / source from video.player.subtitle.list.',
        required: true,
      ),
      _waitParam,
      OpParam.userGate(
        'confirm',
        description: 'User confirmed the long OCR run.',
      ),
      OpParam.userGate(
        'consentLlm',
        description: 'User agreed to send low-confidence lines to the LLM.',
      ),
      OpParam.userGate(
        'consentUpload',
        description: 'User agreed to upload subtitle images to Google Lens.',
      ),
    ],
  ),
  OpDescription(
    id: 'video.player.subtitle.transcribe',
    method: 'POST',
    pattern: '$_player/subtitle/transcribe',
    summary:
        'Generate subtitles from the audio with the on-device speech model, or '
        'retime the current subtitle (retime=true). Writes subtitle files. '
        'Generating is refused until an existing subtitle was looked for and '
        'the user chose recognition, same as video.subtitle.generate. '
        'Returns a job id. $_needsPlayer',
    risk: OpRisk.irreversible,
    longRunning: true,
    taskIdOf: opTaskIdFromId,
    taskStatus: (String id) => opVideoJobTaskStatus(kit, id),
    params: const <OpParam>[
      OpParam.string(
        'language',
        description: 'ASR language tag (ja, en…); default: last used.',
      ),
      OpParam.boolean(
        'retime',
        description: 'Retime the current subtitle instead of generating.',
      ),
      _waitParam,
    ],
  ),
  OpDescription(
    id: 'video.player.subtitle.align',
    method: 'POST',
    pattern: '$_player/subtitle/align',
    summary:
        'Align the current external subtitle\'s timing to an embedded text track '
        '(rewrites its timing). Returns a job id. $_needsPlayer',
    risk: OpRisk.irreversible,
    longRunning: true,
    taskIdOf: opTaskIdFromId,
    taskStatus: (String id) => opVideoJobTaskStatus(kit, id),
    params: const <OpParam>[
      _waitParam,
      OpParam.userGate(
        'confirm',
        description: 'User confirmed aligning despite weak evidence.',
      ),
    ],
  ),
  OpDescription(
    id: 'video.player.clip',
    method: 'POST',
    pattern: '$_player/clip',
    summary:
        'Export a clip [startMs, endMs] of the playing video (burns in the '
        'current subtitle) to a file. Returns a job id. $_needsPlayer',
    risk: OpRisk.irreversible,
    longRunning: true,
    taskIdOf: opTaskIdFromId,
    taskStatus: (String id) => opVideoJobTaskStatus(kit, id),
    params: const <OpParam>[
      OpParam.integer(
        'startMs',
        description: 'Clip start in ms.',
        required: true,
      ),
      OpParam.integer('endMs', description: 'Clip end in ms.', required: true),
      OpParam.writePath(
        'output',
        description: 'Absolute output path (default: app video_clips folder).',
      ),
      _waitParam,
    ],
  ),
  OpDescription(
    id: 'video.player.mine',
    method: 'POST',
    pattern: '$_player/mine',
    summary:
        'Create an Anki card for a word in the current subtitle sentence '
        '(screenshot, sentence audio). Writes to Anki. $_needsPlayer',
    risk: OpRisk.irreversible,
    params: const <OpParam>[
      OpParam.string('word', description: 'Headword.', required: true),
      OpParam.string('reading', description: 'Reading (default: dictionary).'),
      OpParam.string(
        'glossary',
        description: 'Definition (default: dictionary).',
      ),
      OpParam.string(
        'sentence',
        description: 'Sentence (default: current cue).',
      ),
      OpParam.object('fields', description: 'Extra card fields {name: value}.'),
      OpParam.boolean(
        'lookup',
        description:
            'Fill reading / definition from dictionaries (default true).',
      ),
      OpParam.boolean(
        'allowDuplicate',
        description: 'Add even if a duplicate card exists.',
      ),
    ],
  ),
  OpDescription(
    id: 'video.job.list',
    method: 'GET',
    pattern: _jobs,
    summary:
        'Recent video jobs (subtitle OCR / transcribe / align / clip / '
        'subtitle generation) of this app run.',
  ),
  OpDescription(
    id: 'video.job.get',
    method: 'GET',
    pattern: '$_jobs/:id',
    summary: 'One video job (wait=true waits until it ends).',
    params: const <OpParam>[
      OpParam.string(
        'id',
        description: 'Job id from video.job.list.',
        required: true,
        inPath: true,
      ),
      _waitParam,
    ],
  ),
  OpDescription(
    id: 'video.job.cancel',
    method: 'POST',
    pattern: '$_jobs/:id/cancel',
    summary: 'Cancel a running video job.',
    risk: OpRisk.irreversible,
    params: const <OpParam>[
      OpParam.string(
        'id',
        description: 'Job id from video.job.list.',
        required: true,
        inPath: true,
      ),
    ],
  ),
  OpDescription(
    id: 'video.mine-queue.list',
    method: 'GET',
    pattern: '$_video/mine-queue',
    summary:
        'Cards queued while watching ("mine later") for a video, pending or failed.',
    params: const <OpParam>[
      OpParam.string(
        'bookUid',
        description: 'Video bookUid (default: the playing video).',
      ),
    ],
  ),
  OpDescription(
    id: 'video.mine-queue.commit',
    method: 'POST',
    pattern: '$_video/mine-queue/commit',
    summary:
        'Write all queued cards of a video to Anki. Cards that could not be '
        'delivered (Anki unreachable) stay pending and are counted in '
        '"undelivered".',
    risk: OpRisk.irreversible,
    params: const <OpParam>[
      OpParam.string(
        'bookUid',
        description: 'Video bookUid (default: the playing video).',
      ),
    ],
  ),
  OpDescription(
    id: 'video.mine-queue.discard',
    method: 'POST',
    pattern: '$_video/mine-queue/:id/discard',
    summary: 'Discard one queued card (row and its media).',
    risk: OpRisk.irreversible,
    params: const <OpParam>[
      OpParam.string(
        'id',
        description: 'Queued card id from video.mine-queue.list.',
        required: true,
        inPath: true,
      ),
      OpParam.string(
        'bookUid',
        description: 'Video bookUid (default: the playing video).',
      ),
      OpParam.userGate(
        'confirm',
        description: 'User confirmed discarding the card.',
      ),
    ],
  ),
];

// ─────────────────────────────────────────────────────────────────────────
// 字幕：生成 / 专名表 / 在线字幕
// ─────────────────────────────────────────────────────────────────────────

const OpParam _bookUidParam = OpParam.string(
  'bookUid',
  description:
      'Video bookUid (library item key without "video:"); or give collectionId.',
);

const OpParam _collectionIdParam = OpParam.integer(
  'collectionId',
  description: 'Collection id (whole season); or give bookUid.',
);

/// 文件系统时间戳粒度的宽限（FAT 2 秒、部分网络盘更粗）。
const int _mtimeSlackMs = 2000;

/// 在线字幕下载的撤销：删掉这次**新写**的那份 sidecar。
///
/// 路由不覆盖已有同名字幕（同名已存在时回 `alreadyHasSubtitle`，什么都没写）。
/// 文件不在 / 修改时刻早于本次执行（不是这次写的）/ 执行后被改过，都报 superseded、
/// 不删。
OpUndo _subtitleFileUndo() => opCustomUndo(
  capture: (CtlCall call) async => <String, Object?>{
    'startedAt': DateTime.now().millisecondsSinceEpoch,
  },
  payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) {
    final Map<String, Object?> r = _map(result);
    final String? path = r['outcome'] == 'installed'
        ? r['installedPath']?.toString()
        : null;
    return <String, Object?>{
      ...before,
      'path': path,
      if (path != null) 'stamp': subtitleFileStamp(path),
    };
  },
  describe: (Map<String, Object?> p) =>
      p['path'] == null ? 'no subtitle written' : opUndoDisplay(p['path']),
  ownedFields: const <String>{'installedPath'},
  affectedFields: opUndoFieldsWhen(
    (Map<String, Object?> p) => p['path'] != null,
    const <String>{'installedPath'},
  ),
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> ownedFields,
  ) async {
    if (!ownedFields.contains('installedPath')) {
      return const OpUndoOutcome.superseded();
    }
    final String? path = payload['path'] as String?;
    if (path == null) return const OpUndoOutcome.failed('撤销记录里没有字幕路径');
    final int startedAt = (payload['startedAt'] as num?)?.toInt() ?? 0;
    final Object? stamp = payload['stamp'];
    if (stamp is! String ||
        !deleteSubtitleIfCurrent(
          path,
          stamp,
          earliestModified: startedAt - _mtimeSlackMs,
        )) {
      return const OpUndoOutcome.superseded(
        'the subtitle file is missing or changed',
      );
    }
    return const OpUndoOutcome.done();
  }),
);

const OpParam _subtitleFormatParam = OpParam.string(
  'format',
  description:
      'Which format to prefer this time (default: the choice the user made '
      'permanent, see video.subtitle.choice.get).',
  enumValues: <String>['any', 'ass', 'srt'],
);

List<OpDescription> _describeSubtitleOps(OpDescribeKit kit) => <OpDescription>[
  OpDescription(
    id: 'video.subtitle.generate',
    method: 'POST',
    pattern: '$_video/subtitle-gen',
    summary:
        'Generate Japanese or Mandarin subtitles for a video or a whole '
        'collection with on-device ASR, optionally proofread by the LLM '
        'assigned to subtitle proofreading (sends ASR text, lines of '
        'subtitles that come with the video and, when the provider accepts '
        'images, still frames of the video; billed by the provider). Writes '
        '.ja.srt or .zh.srt files. Refused for a video that was not searched '
        'online yet in this app run (subtitle_search_required: use '
        'video.subtitle.fill, fetch or search) or whose user has not chosen '
        'recognition (subtitle_choice_required: use '
        'video.subtitle.choice.ask). Returns a job id '
        '(video.job.get).',
    risk: OpRisk.irreversible,
    longRunning: true,
    taskIdOf: opTaskIdFromId,
    taskStatus: (String id) => opVideoJobTaskStatus(kit, id),
    aiUses: const <OpAiUse>[
      OpAiUse.assist('subtitleProofread', when: _generatesWithProofread),
    ],
    params: const <OpParam>[
      _bookUidParam,
      _collectionIdParam,
      OpParam.boolean(
        'proofread',
        description: 'AI proofreading (default true; false = ASR only).',
      ),
      OpParam.string(
        'segmenter',
        description: 'Segmenter: auto, moss or window (default: setting).',
        enumValues: <String>['auto', 'moss', 'window'],
      ),
      OpParam.string(
        'mossBackend',
        description: 'MOSS backend: auto, cuda, vulkan or cpu.',
        enumValues: <String>['auto', 'cuda', 'vulkan', 'cpu'],
      ),
      _subtitleLanguageParam,
      OpParam.boolean(
        'regenerateGlossary',
        description: 'Rebuild the work\'s name glossary first.',
      ),
      OpParam.boolean(
        'frames',
        description:
            'Send still frames of the video with each proofreading batch '
            '(default: the "Reference video frames" setting; only when the '
            'provider accepts images).',
      ),
      OpParam.boolean(
        'otherSubtitles',
        description:
            'Let proofreading compare with subtitles in other languages '
            '(default: the "Other subtitles" setting, on).',
      ),
      OpParam.boolean(
        'glossary',
        description:
            'Let proofreading use the name glossary (default: the glossary '
            'setting, on).',
      ),
      _waitParam,
      OpParam.userGate(
        'consentAi',
        description:
            'User agreed to send ASR text, existing subtitle lines and '
            'video frames to the AI provider.',
      ),
    ],
  ),
  OpDescription(
    id: 'video.subtitle.glossary.get',
    method: 'GET',
    pattern: '$_video/subtitle-glossary',
    summary:
        'Read the name glossary (proper nouns, readings, misrecognitions) used '
        'by subtitle generation for a video / collection. Japanese and '
        'Mandarin each have their own table. Also returns what is needed to '
        'write the table yourself: `sources` (scraped titles and characters), '
        '`identitySample` and `frequentKatakana` (what the recogniser heard; '
        'use them to confirm the work, not for spellings) and `checks`.',
    params: const <OpParam>[
      _bookUidParam,
      _collectionIdParam,
      _subtitleLanguageParam,
    ],
  ),
  OpDescription(
    id: 'video.subtitle.glossary.set',
    method: 'PUT',
    pattern: '$_video/subtitle-glossary',
    summary:
        'Replace the whole name glossary of a video / collection (per '
        'language). `checks` in the result lists contradictions and names '
        'that were never heard; fix those and set the table again. Undo '
        'writes the previous table back.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _bookUidParam,
      _collectionIdParam,
      _subtitleLanguageParam,
      OpParam.object(
        'glossary',
        description:
            'Object {"entries": [{"ja": "...", "reading": "...", "kind": "...", '
            '"misrecognitions": ["..."], "note": "..."}]} (the full new table).',
        required: true,
        spread: true,
      ),
    ],
    undo: opCustomUndo(
      ownedFields: _glossaryFields,
      // 正向读和保存也在一个事务内，防止记错被本次写入覆盖的表。
      aroundRun:
          (Future<Object?> Function() run, Map<String, Object?> before) =>
              kit.context.appModel.database.transaction(run),
      capture: (CtlCall call) async => <String, Object?>{
        // 只留还原要用的表本身，给外部 AI 看的资料段不进操作记录。
        'old': <String, Object?>{
          for (final MapEntry<String, Object?> e in _map(
            await kit.callRoute(
              'GET',
              '$_video/subtitle-glossary',
              body: call.body,
            ),
          ).entries)
            if (_glossaryKeys.contains(e.key)) e.key: e.value,
        },
      },
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          <String, Object?>{'old': before['old'], 'new': _map(result)},
      restore: ConditionalRestore((
        Map<String, Object?> payload,
        Set<String> ownedFields,
      ) async {
        if (!ownedFields.containsAll(_glossaryFields)) {
          return const OpUndoOutcome.superseded();
        }
        final Map<String, Object?> old = _map(payload['old']);
        final Map<String, Object?> written = _map(payload['new']);
        final Object? key = written['workKey'];
        final VideoSubtitleLanguage? language = VideoSubtitleLanguage.fromTag(
          '${written['language']}',
        );
        if (key is! String ||
            language == null ||
            old['workKey'] != key ||
            old['language'] != language.tag) {
          return const OpUndoOutcome.superseded();
        }
        final bool restored =
            await appVideoSubtitleService(
              kit.context.appModel,
            ).restoreGlossaryIfCurrent(
              workKey: key,
              language: language,
              expected: SubtitleGlossary.fromJson(written),
              previous: SubtitleGlossary.fromJson(old),
            );
        return restored
            ? const OpUndoOutcome.done()
            : const OpUndoOutcome.superseded();
      }),
    ),
  ),
  OpDescription(
    id: 'video.subtitle.fetch',
    method: 'POST',
    pattern: '$_video/subtitle-fetch',
    summary:
        'Fetch an online subtitle (Jimaku / OpenSubtitles / SubDL) for a scraped '
        'video, same as the automatic post-scrape fill: search, verify, download '
        'and save next to the video. Never overwrites an existing subtitle. '
        'Undo deletes the downloaded file.',
    risk: OpRisk.write,
    aiUses: const <OpAiUse>[OpAiUse.assist('videoSearch')],
    params: const <OpParam>[
      OpParam.string(
        'bookUid',
        description: 'Video bookUid (library item key without "video:").',
        required: true,
      ),
      OpParam.string(
        'language',
        description:
            'Subtitle language code (default: series / global setting).',
      ),
      _subtitleFormatParam,
    ],
    undo: _subtitleFileUndo(),
  ),
  OpDescription(
    id: 'video.subtitle.fill',
    method: 'POST',
    pattern: '$_video/subtitle-fill',
    summary:
        'Fill missing subtitles in one language across the whole video library '
        '(or one collection / listed videos). Per episode: skip if a subtitle '
        'in that language already exists or subtitles are switched off; else '
        'select a matching embedded text track, download one online (Blu-ray '
        'discs: retimed line by line against an on-device ASR pass, rejected '
        'when the download is another version), OCR a matching embedded '
        'graphic (PGS) track, or generate one with on-device ASR. When an AI '
        'provider is assigned to video search it ranks the online candidates; '
        'OCR and ASR never use it, and only run for videos whose user chose '
        'recognition (video.subtitle.choice.ask); the others are reported as '
        'failed. Returns a job id (video.job.get; '
        'aiPending is in video.subtitle.fill.status); undo deletes the written files and restores the '
        'previous subtitle selections.',
    risk: OpRisk.write,
    longRunning: true,
    taskIdOf: (Object? result) => _map(result)['videoJob']?.toString(),
    taskStatus: (String id) => opVideoJobTaskStatus(kit, id),
    aiUses: const <OpAiUse>[
      OpAiUse.assist('videoSearch', when: _subtitleFillDownloads),
    ],
    params: const <OpParam>[
      OpParam.string(
        'language',
        description: 'Target subtitle language code (ja, zh, en ...).',
        required: true,
      ),
      _collectionIdParam,
      OpParam.stringList(
        'bookUids',
        description: 'Video bookUids to fill (default: whole library).',
      ),
      OpParam.boolean(
        'dryRun',
        description: 'Only report what each episode needs; change nothing.',
      ),
      OpParam.boolean(
        'generate',
        description:
            'Generate with on-device ASR when nothing else works and the '
            'user chose recognition (default true).',
      ),
      OpParam.boolean(
        'ocr',
        description:
            'OCR embedded graphic tracks when the user chose recognition '
            '(default true).',
      ),
      OpParam.boolean(
        'download',
        description:
            'Download online subtitles '
            '(default true).',
      ),
      OpParam.boolean(
        'retime',
        description: 'Retime disc downloads against ASR (default true).',
      ),
      _subtitleFormatParam,
      _waitParam,
    ],
    undo: opCustomUndo(
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          <String, Object?>{'jobId': _map(result)['jobId']?.toString()},
      describe: (Map<String, Object?> p) => 'subtitle fill ${p['jobId']}',
      ownedFields: _subtitleFillFields,
      affectedFields: opUndoFieldsWhen(
        (Map<String, Object?> p) => p['jobId'] != null,
        _subtitleFillFields,
      ),
      restore: ConditionalRestore((
        Map<String, Object?> payload,
        Set<String> ownedFields,
      ) async {
        if (!ownedFields.containsAll(_subtitleFillFields)) {
          return const OpUndoOutcome.superseded();
        }
        final String? jobId = payload['jobId']?.toString();
        if (jobId == null) return const OpUndoOutcome.failed('撤销记录里没有任务 id');
        final int undone = await librarySubtitleFillController(
          kit.context.appModel,
        ).undo(jobId);
        return undone > 0
            ? const OpUndoOutcome.done()
            : const OpUndoOutcome.superseded();
      }),
    ),
  ),
  OpDescription(
    id: 'video.subtitle.fill.status',
    method: 'GET',
    pattern: '$_video/subtitle-fill',
    summary:
        'Progress and per-episode report of the latest library subtitle fill, '
        'with aiPending when the user chose the external AI: the candidates '
        'it should pick from.',
  ),
  OpDescription(
    id: 'video.subtitle.fill.undo',
    method: 'POST',
    pattern: '$_video/subtitle-fill-undo',
    summary:
        'Undo one library subtitle fill by job id: delete the files it wrote '
        'and restore the subtitle selections it changed (episodes whose '
        'selection changed again since are left alone). Irreversible: the '
        'deleted subtitles can only come back by running the fill again.',
    // 删掉的是生成 / 下载来的字幕文件，复原只能重跑整次补齐（可能几个小时）。
    risk: OpRisk.irreversible,
    params: const <OpParam>[
      OpParam.string(
        'jobId',
        description: 'Fill job id (fill-...).',
        required: true,
      ),
    ],
  ),
  OpDescription(
    id: 'video.subtitle.search',
    method: 'POST',
    pattern: '$_video/subtitle-search',
    summary:
        'Search online subtitle candidates for a scraped video without '
        'downloading. Returns opaque candidate ids for '
        'video.subtitle.download, valid during this app run only; '
        'a candidate with "mismatch" is for a different work (e.g. a TV episode '
        'for a movie) and should not be offered.',
    params: const <OpParam>[
      OpParam.string(
        'bookUid',
        description: 'Video bookUid (library item key without "video:").',
        required: true,
      ),
      OpParam.string('language', description: 'Subtitle language code.'),
      OpParam.string('query', description: 'Override the search text.'),
      OpParam.integer('episode', description: 'Episode number.'),
      _subtitleFormatParam,
    ],
  ),
  OpDescription(
    id: 'video.subtitle.download',
    method: 'POST',
    pattern: '$_video/subtitle-get',
    summary:
        'Download one subtitle candidate and save it next to the video (never '
        'overwrites an existing same-name subtitle). Undo deletes the file.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'id',
        description: 'Candidate id from video.subtitle.search.',
        required: true,
      ),
    ],
    undo: _subtitleFileUndo(),
  ),
];

/// 视频字幕的语言（生成任务的识别语言，也选专名表：日语与普通话各一张）。
const OpParam _subtitleLanguageParam = OpParam.string(
  'language',
  description: 'Spoken language: ja (Japanese, default) or zh (Mandarin).',
  enumValues: <String>['ja', 'zh'],
);

/// 以下后端命令必须整组还原，字段授权不足时不能执行其中一部分。
const Set<String> _videoClaimFields = <String>{
  'metadataTree',
  'scrapeMeta',
  'title',
  'coverPath',
  'sidecarArtifacts',
  'scrapedImages',
};
const Set<String> _glossaryFields = <String>{'entries', 'userEditedAt'};
const Set<String> _glossaryKeys = <String>{
  'workKey',
  'language',
  'entries',
  'generatedAt',
  'userEditedAt',
};
const Set<String> _subtitleFillFields = <String>{
  'subtitleSource',
  'subtitleFiles',
};

/// 只有在线下载那一步会让 AI 给候选排序；试跑只判缺，不搜。
bool _subtitleFillDownloads(CtlCall call) =>
    (call.optBool('download') ?? true) && !(call.optBool('dryRun') ?? false);

bool _generatesWithProofread(CtlCall call) =>
    call.optBool('proofread') != false;
