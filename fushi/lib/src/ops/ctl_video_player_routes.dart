import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_anki/fushi_anki.dart' show BaseAnkiRepository;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart' show WebMineQueueRow;
import 'package:fushi_dictionary/fushi_dictionary.dart'
    show DictionarySearchResult;
import 'package:path/path.dart' as p;

import 'package:fushi/src/anki/anki_view_model.dart'
    show ankiRepositoryProvider;
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/mining/video_mine_queue.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_user_choices.dart';
import 'package:fushi/src/ops/ctl_video_subtitle_choice_routes.dart'
    show requireSubtitleRecognizeAllowed;
import 'package:fushi/src/ops/ctl_locked_works.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/ctl_library_lookup.dart';
import 'package:fushi/src/ops/ctl_dictionary_json.dart' show buildCtlMineFields;
import 'package:fushi/src/ops/ctl_video_player_support.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi_engine/sync/lookup_query.dart';

/// 视频播放页控制路由（CLI 侧命令见
/// `packages/fushi_cli/lib/src/commands/video_player_commands.dart`）。
///
/// 全部经视频页登记的遥控面（[videoPlaybackRemotes] 栈顶、实现
/// [VideoPlayerRemoteControl]）转调页内已有执行体：音量 / 音轨 / 主副字幕、字幕导入、
/// 图形轨整轨 OCR、语音转录 / 重定时、按内封轨对轴、对当前句制卡、片段导出。长任务
/// 返回任务 id（`/video/jobs/:id` 查进度、`/cancel` 取消），`wait=true` 时等到结束。
/// 暂存制卡队列（看完再制卡）是库里的数据，不要求视频页开着。
List<CtlRoute> buildVideoPlayerCtlRoutes(OpContext context) {
  final _VideoPlayerCtl ctl = _VideoPlayerCtl(context);
  final OpGate video = context.gates.video;
  return <CtlRoute>[
    CtlRoute.get('/api/admin/video/player', ctl.status, availability: video),
    CtlRoute.post(
      '/api/admin/video/player/volume',
      ctl.volume,
      availability: video,
    ),
    CtlRoute.get(
      '/api/admin/video/player/audio-tracks',
      ctl.audioTracks,
      availability: video,
    ),
    CtlRoute.post(
      '/api/admin/video/player/audio-track',
      ctl.selectAudioTrack,
      availability: video,
    ),
    CtlRoute.get(
      '/api/admin/video/player/subtitles',
      ctl.subtitles,
      availability: video,
    ),
    CtlRoute.post(
      '/api/admin/video/player/subtitle',
      ctl.selectSubtitle,
      availability: video,
    ),
    CtlRoute.post(
      '/api/admin/video/player/subtitle/import',
      ctl.importSubtitle,
      availability: video,
    ),
    CtlRoute.post(
      '/api/admin/video/player/subtitle/ocr',
      ctl.subtitleOcr,
      availability: video,
    ),
    CtlRoute.post(
      '/api/admin/video/player/subtitle/transcribe',
      ctl.transcribe,
      availability: video,
    ),
    CtlRoute.post(
      '/api/admin/video/player/subtitle/align',
      ctl.align,
      availability: video,
    ),
    CtlRoute.post(
      '/api/admin/video/player/clip',
      ctl.clip,
      availability: video,
    ),
    CtlRoute.post(
      '/api/admin/video/player/mine',
      ctl.mine,
      availability: video,
    ),
    CtlRoute.get('/api/admin/video/jobs', ctl.listJobs, availability: video),
    CtlRoute.get('/api/admin/video/jobs/:id', ctl.getJob, availability: video),
    CtlRoute.post(
      '/api/admin/video/jobs/:id/cancel',
      ctl.cancelJob,
      availability: video,
    ),
    CtlRoute.get(
      '/api/admin/video/mine-queue',
      ctl.mineQueue,
      availability: video,
    ),
    CtlRoute.post(
      '/api/admin/video/mine-queue/commit',
      ctl.commitMineQueue,
      availability: video,
    ),
    CtlRoute.post(
      '/api/admin/video/mine-queue/:id/discard',
      ctl.discardMineQueue,
      availability: video,
    ),
  ];
}

/// 图形字幕的大模型重读交给外部 AI 时的那一条：等任务出识别稿，逐条读、改、写回，再让正在
/// 放的视频重新加载这份字幕。
AiPendingItem graphicSubtitleOcrAiPendingItem({
  required String jobId,
  required String bookUid,
  required String source,
}) => AiPendingItem(
  feature: AiFeature.mangaOcr.storageKey,
  question:
      'Wait for this job to finish, then re-read the recognized subtitle '
      'lines and fix misread characters.',
  input: <String, Object?>{
    'subject': <String, Object?>{
      'jobId': jobId,
      'bookUid': bookUid,
      'source': source,
    },
  },
  writeBack: <Map<String, Object?>>[
    <String, Object?>{
      'op': 'video.job.get',
      'args': <String, Object?>{'id': jobId, 'wait': true},
    },
    <String, Object?>{
      'op': VideoSubtitleTranscriptOps.read.id,
      'args': <String, Object?>{
        VideoSubtitleTranscriptOps.transcriptId.name:
            '<result.transcriptId of the job>',
      },
    },
    <String, Object?>{
      'op': VideoSubtitleTranscriptOps.write.id,
      'args': <String, Object?>{
        VideoSubtitleTranscriptOps.transcriptId.name:
            '<result.transcriptId of the job>',
        VideoSubtitleTranscriptOps.revision.name: '<revision as read>',
        VideoSubtitleTranscriptOps.lines.name: '<list of {id, text, rev}>',
      },
    },
    <String, Object?>{
      'op': 'video.player.subtitle.select',
      'args': <String, Object?>{'source': '<result.subtitle of the job>'},
    },
  ],
);

class _VideoPlayerCtl {
  _VideoPlayerCtl(this.context);

  final OpContext context;

  AppModel get appModel => context.appModel;

  /// 栈顶视频页的扩展遥控面；没有视频页 / 还在加载都是 409。
  VideoPlayerRemoteControl _control() {
    final VideoPlaybackRemote? remote = videoPlaybackRemotes.current.value;
    if (remote == null) throw const CtlFailure.conflict('没有打开的视频播放页');
    if (remote is! VideoPlayerRemoteControl) {
      throw const CtlFailure.unsupported('当前播放页不支持这项控制');
    }
    if (remote.snapshot() == null) {
      throw const CtlFailure.conflict('视频还在加载，稍后再试');
    }
    return remote as VideoPlayerRemoteControl;
  }

  Future<CtlLockedWorks> get _locked => CtlLockedWorks.load(appModel.database);

  /// 要读出或改动这部视频内容的操作（音轨、字幕、制卡、截片段）：正在放的上了锁（未解锁）时
  /// 不给；暂停、音量这些不看内容的照常。
  Future<VideoPlayerRemoteControl> _contentControl() async {
    final String bookUid = _control().activeBookUid;
    if (await CtlLibraryLookup(
      appModel.database,
    ).hides(LibraryCtlKey(LibraryCtlStore.video, bookUid))) {
      throw const CtlFailure.conflict('正在播放的视频已上锁，先在 app 里解锁');
    }
    // 判锁期间页面可能换了一部。
    final VideoPlayerRemoteControl now = _control();
    if (now.activeBookUid != bookUid) {
      throw const CtlFailure.conflict('正在播放的视频刚换了，重试一次');
    }
    return now;
  }

  /// 执行一个遥控动作，[VideoRemoteFailure] 映射成控制通道失败。
  Future<T> _run<T>(FutureOr<T> Function() action) async {
    try {
      return await action();
    } on VideoRemoteFailure catch (e) {
      throw ctlVideoRemoteFailure(e);
    }
  }

  void _requireConfirm(CtlCall call, String what) {
    if (call.optBool('confirm') != true) {
      throw CtlFailure.badRequest('$what 需要 confirm=true');
    }
  }

  /// 新任务：`wait=true` 等结束再回（失败按任务结论报错），否则立刻回任务 id。
  Future<Object?> _jobResponse(CtlCall call, VideoRemoteJob job) async {
    if (call.optBool('wait') != true) return _jobJson(job);
    await job.done;
    return _finishedJob(job);
  }

  Future<Map<String, Object?>> _jobJson(VideoRemoteJob job) async =>
      _maskedJob(job, await _locked);

  /// 上锁（未解锁）作品的任务只剩状态；跑好几部的批量任务照给，进度说明说到上锁的那部时略去。
  static Map<String, Object?> _maskedJob(
    VideoRemoteJob job,
    CtlLockedWorks locked,
  ) {
    final Map<String, Object?> json = ctlVideoJobJson(job);
    if (locked.names(job.detailWork)) json.remove('detail');
    return locked.row(json, hidden: locked.names(job.works));
  }

  Future<Object?> _finishedJob(VideoRemoteJob job) async {
    final Map<String, Object?> json = await _jobJson(job);
    if (job.status == VideoRemoteJobStatus.succeeded) return json;
    throw CtlFailure(
      job.status == VideoRemoteJobStatus.cancelled ? 409 : 422,
      job.errorCode ?? job.status.name,
      '${job.id} ${json['error'] ?? job.status.name}',
    );
  }

  // ── 音量 / 音轨 / 字幕 ────────────────────────────────────────────────

  /// `video player`：当前视频页的播放状态（含音量、音轨、主副字幕源）。
  Future<Object?> status(CtlCall call) async {
    final VideoPlaybackRemote? remote = videoPlaybackRemotes.current.value;
    if (remote == null) return <String, Object?>{'active': false};
    final CtlLockedWorks locked = await _locked;
    return locked.row(ctlVideoPlayerStatusJson(remote.snapshot()));
  }

  /// `video volume <0-100> | --mute`。
  Future<Object?> volume(CtlCall call) async {
    final VideoPlayerRemoteControl control = _control();
    final Object? raw = call.body['volume'] ?? call.query['volume'];
    final bool mute = call.optBool('mute') == true;
    if ((raw == null) == !mute) {
      throw const CtlFailure.badRequest('volume 与 mute 二选一');
    }
    final double value = await _run(
      () => mute
          ? control.toggleMute()
          : control.setVolume(parseCtlVideoVolume(raw)),
    );
    return <String, Object?>{'volume': value};
  }

  Future<Object?> audioTracks(CtlCall call) async {
    final VideoPlayerRemoteControl control = await _contentControl();
    return <String, Object?>{
      'tracks': ctlVideoAudioTracksJson(await _run(control.audioTracks)),
    };
  }

  /// `video audio <id>`。
  Future<Object?> selectAudioTrack(CtlCall call) async {
    final VideoPlayerRemoteControl control = await _contentControl();
    final String id = call.requireString('id');
    await _run(() => control.selectAudioTrack(id));
    return <String, Object?>{
      'tracks': ctlVideoAudioTracksJson(await _run(control.audioTracks)),
    };
  }

  Future<Object?> subtitles(CtlCall call) async {
    final VideoPlayerRemoteControl control = await _contentControl();
    return ctlVideoSubtitleStateJson(await _run(control.subtitleState));
  }

  /// `video sub <轨|off>` / `video sub2 <轨|off>`。
  Future<Object?> selectSubtitle(CtlCall call) async {
    final VideoPlayerRemoteControl control = await _contentControl();
    final bool secondary = call.optBool('secondary') ?? false;
    final bool off = call.optBool('off') ?? false;
    final String? source = call.optString('source');
    if ((source == null) == !off) {
      throw const CtlFailure.badRequest('source 与 off 二选一');
    }
    if (off) {
      await _run(() => control.subtitleOff(secondary: secondary));
    } else {
      final VideoRemoteSubtitleState state = await _run(control.subtitleState);
      final String resolved = resolveCtlVideoSubtitleSource(source!, state);
      await _run(() => control.selectSubtitle(resolved, secondary: secondary));
    }
    return ctlVideoSubtitleStateJson(await _run(control.subtitleState));
  }

  /// `video sub-import <文件>`：导入并选为主字幕。
  Future<Object?> importSubtitle(CtlCall call) async {
    final VideoPlayerRemoteControl control = await _contentControl();
    final String path = call.requireString('path');
    if (!p.isAbsolute(path)) {
      throw CtlFailure.badRequest('path 必须是绝对路径：$path');
    }
    final bool secondary = call.optBool('secondary') ?? false;
    final String selected = await _run(
      () => control.importSubtitle(path, secondary: secondary),
    );
    return <String, Object?>{'subtitle': selected, 'secondary': secondary};
  }

  /// `video sub-ocr <图形轨> --yes`：图形字幕整轨 OCR（长任务）。
  Future<Object?> subtitleOcr(CtlCall call) async {
    final VideoPlayerRemoteControl control = await _contentControl();
    final String raw = call.requireString('source');
    _requireConfirm(call, '整轨 OCR（耗时较长，可能调用 OCR 服务 / AI）');
    // 先枚举（与打开字幕分类同一条），再按序号 / 持久化值定位。
    final VideoRemoteSubtitleState state = await _run(control.subtitleState);
    final String source = resolveCtlVideoSubtitleSource(raw, state);
    // 两个一次性同意的无头答案（与 app 同意框写同一份状态）；consentLlm 不给 = 未回答。
    final VideoRemoteJob job = await _run(
      () => control.startSubtitleOcr(
        source,
        consentLlm: call.optBool('consentLlm'),
        consentUpload: call.optBool('consentUpload') ?? false,
      ),
    );
    if (aiFeatureHandedToAgent(AiFeature.mangaOcr)) {
      AiCallContext.current!.handOver(
        graphicSubtitleOcrAiPendingItem(
          jobId: job.id.value,
          bookUid: job.bookUid,
          source: source,
        ),
      );
    }
    return _jobResponse(call, job);
  }

  /// `video sub-asr [--language ja] [--retime]`：语音转录生成 / 重定时字幕（长任务）。
  Future<Object?> transcribe(CtlCall call) async {
    final VideoPlayerRemoteControl control = await _contentControl();
    final bool retime = call.optBool('retime') ?? false;
    final String? language = call.optString('language');
    if (!retime) {
      final String uid = control.activeBookUid;
      // 不在库里的（远端 / 流）搜不了：不要求先搜，但仍要用户来定。
      if (await CtlLibraryLookup(appModel.database).video(uid) == null &&
          subtitleSearchLedger.finding(uid, language) == null) {
        subtitleSearchLedger.recordSearch(
          uid,
          language,
          SubtitleSearchFinding.failed,
        );
      }
      requireSubtitleRecognizeAllowed(
        <String>[uid],
        language: language,
        remembered: SubtitleUserChoices.read(context.preferences).missing,
      );
    }
    final VideoRemoteJob job = await _run(
      () => control.startTranscribe(language: language, retime: retime),
    );
    return _jobResponse(call, job);
  }

  /// `video sub-align [--yes]`：按内封文本轨给当前外挂字幕对轴（长任务）。
  Future<Object?> align(CtlCall call) async {
    final VideoPlayerRemoteControl control = await _contentControl();
    final VideoRemoteJob job = await _run(
      () =>
          control.startSubtitleAlign(confirm: call.optBool('confirm') ?? false),
    );
    return _jobResponse(call, job);
  }

  /// `video clip <起> <止> [--output]`：片段导出（长任务）。
  Future<Object?> clip(CtlCall call) async {
    final VideoPlayerRemoteControl control = await _contentControl();
    final ({int startMs, int endMs}) range = parseCtlVideoClipRange(call);
    final String? output = call.optString('output');
    if (output != null && !p.isAbsolute(output)) {
      throw CtlFailure.badRequest('output 必须是绝对路径：$output');
    }
    final VideoRemoteJob job = await _run(
      () => control.startClipExport(
        startMs: range.startMs,
        endMs: range.endMs,
        outputPath: output,
      ),
    );
    return _jobResponse(call, job);
  }

  // ── 制卡 ──────────────────────────────────────────────────────────────

  /// `video mine <词>`：对当前字幕句制卡。字段与 `anki mine` 同一个
  /// [buildCtlMineFields]（显式给的优先，读音 / 释义缺省从查词结果补），落卡走视频页
  /// 弹窗「+」同一条链路（截图、句子音频、统计、制卡历史）。
  Future<Object?> mine(CtlCall call) async {
    final VideoPlayerRemoteControl control = await _contentControl();
    final String word = call.requireString('word');
    final String? reading = call.optString('reading');
    final String? glossary = call.optString('glossary');
    DictionarySearchResult? found;
    if ((call.optBool('lookup') ?? true) &&
        (reading == null || glossary == null)) {
      // 与查词页同一条查词链（远端优先，BUG-4321）：瘦客户端靠电脑的词典补释义。
      found = await appModel.dictionaryLookup.lookup(
        LookupQuery(rawTerm: word, maxTerms: 10),
      );
    }
    final Map<String, String> fields = buildCtlMineFields(
      word: word,
      reading: reading,
      sentence: call.optString('sentence'),
      glossary: glossary,
      extra: _stringMap(call.body['fields']),
      lookup: found,
      allowDuplicate: call.optBool('allowDuplicate') ?? false,
    );
    final VideoRemoteMineResult result = await _run(
      () => control.mineCurrentCue(fields),
    );
    return <String, Object?>{
      ...ctlVideoMineResultJson(result),
      'expression': fields['expression'],
      'reading': fields['reading'],
      'glossaryFilled': (fields['glossary'] ?? '').isNotEmpty,
    };
  }

  static Map<String, String> _stringMap(Object? raw) {
    if (raw == null) return const <String, String>{};
    if (raw is! Map) throw const CtlFailure.badRequest('fields 必须是对象');
    return <String, String>{
      for (final MapEntry<Object?, Object?> e in raw.entries)
        '${e.key}': e.value == null ? '' : '${e.value}',
    };
  }

  // ── 长任务 ────────────────────────────────────────────────────────────

  Future<Object?> listJobs(CtlCall call) async {
    final CtlLockedWorks locked = await _locked;
    return <String, Object?>{
      'jobs': <Map<String, Object?>>[
        for (final VideoRemoteJob job in videoRemoteJobs.recent)
          _maskedJob(job, locked),
      ],
    };
  }

  VideoRemoteJob _job(CtlCall call) {
    final String id = call.params['id']!;
    return videoRemoteJobs[id] ??
        (throw CtlFailure.notFound('没有任务 $id（只保留本次 app 运行内最近的任务）'));
  }

  /// `video job <id> [--wait]`。
  Future<Object?> getJob(CtlCall call) async {
    final VideoRemoteJob job = _job(call);
    if (call.optBool('wait') == true && job.isRunning) {
      await job.done;
      return _finishedJob(job);
    }
    return _jobJson(job);
  }

  /// `video job-cancel <id>`：转调页内对应任务的取消入口。
  Future<Object?> cancelJob(CtlCall call) async {
    final VideoRemoteJob job = _job(call);
    if (!job.isRunning) {
      throw CtlFailure.conflict('${job.id} 已结束（${job.status.name}）');
    }
    if (!job.cancel()) {
      throw CtlFailure.conflict('${job.id} 当前阶段不能取消');
    }
    return _jobJson(job);
  }

  // ── 暂存制卡队列（看完再制卡） ────────────────────────────────────────

  /// 与视频页角标 / 待制卡列表同一个暂存队列（`<support>/video_mine_queue`）。
  Future<VideoMineQueue> _queue() async {
    final Directory support = await AppPaths.supportRootDirectory();
    return VideoMineQueue(
      db: appModel.database,
      root: Directory(AppStorageArea.videoMineQueue.pathUnder(support.path)),
    );
  }

  /// `bookUid` 缺省取当前视频页正在播的条目。
  ///
  /// 点名一个库里没有、也没有留下暂存卡的视频回 404；上锁（未解锁）的同样回答。
  Future<String> _queueBook(CtlCall call, VideoMineQueue queue) async {
    final String? explicit = call.optString('bookUid');
    final String bookUid;
    if (explicit != null) {
      bookUid = explicit;
      final CtlLibraryLookup lookup = CtlLibraryLookup(appModel.database);
      final LibraryCtlKey key = LibraryCtlKey(LibraryCtlStore.video, explicit);
      if (await lookup.hides(key) ||
          await lookup.video(explicit) == null &&
              isCtlVideoMineQueueBook(explicit) &&
              (await queue.pending(explicit)).isEmpty &&
              (await queue.failed(explicit)).isEmpty) {
        throw CtlLibraryLookup.notFound(key);
      }
    } else {
      final VideoPlaybackRemote? remote = videoPlaybackRemotes.current.value;
      if (remote is! VideoPlayerRemoteControl) {
        throw const CtlFailure.badRequest('没有打开的视频播放页，请用 bookUid 指定视频');
      }
      bookUid = (await _contentControl()).activeBookUid;
    }
    if (!isCtlVideoMineQueueBook(bookUid)) {
      throw CtlFailure.rejected('$bookUid 不是视频页暂存的制卡（网页播放器的队列在网页里处理）');
    }
    return bookUid;
  }

  /// 外部改了队列后让开着的视频页刷新角标计数。
  Future<void> _refreshPage(String bookUid) async {
    final VideoPlaybackRemote? remote = videoPlaybackRemotes.current.value;
    if (remote is VideoPlayerRemoteControl &&
        (remote as VideoPlayerRemoteControl).activeBookUid == bookUid) {
      await (remote as VideoPlayerRemoteControl).refreshMineQueue();
    }
  }

  /// `video mine-queue [--book]`：待写入与写入失败的暂存卡。
  Future<Object?> mineQueue(CtlCall call) async {
    final VideoMineQueue queue = await _queue();
    final String bookUid = await _queueBook(call, queue);
    final List<WebMineQueueRow> rows = <WebMineQueueRow>[
      ...await queue.pending(bookUid),
      ...await queue.failed(bookUid),
    ];
    return <String, Object?>{
      'bookUid': bookUid,
      'items': rows.map(ctlVideoMineQueueRowJson).toList(),
    };
  }

  /// `video mine-send`：全部写入 Anki（待制卡列表「全部写入」同一个 commitAll，
  /// 同一 bookUid 进程内串行）。
  Future<Object?> commitMineQueue(CtlCall call) async {
    final VideoMineQueue queue = await _queue();
    final String bookUid = await _queueBook(call, queue);
    final BaseAnkiRepository repo = context.ref.read(ankiRepositoryProvider);
    final VideoMineCommitSummary summary = await queue.commitAll(
      bookUid: bookUid,
      repo: repo,
      retryFailed: true,
    );
    await _refreshPage(bookUid);
    return ctlBatchOutcome(
      <String, Object?>{
        'bookUid': bookUid,
        'succeeded': summary.succeeded,
        'failed': summary.failed,
        // 后端不可达、仍留作待办的张数（下次写入自动再试）。
        'undelivered': summary.undelivered,
        if (summary.firstError != null) 'firstError': summary.firstError,
        // 写入的卡带回的提示（如「保存到」被主机退回默认，BUG-4287）。
        'notice': ?summary.notice,
      },
      done: summary.succeeded,
      failed: summary.failed + summary.undelivered,
    );
  }

  /// `video mine-discard <id> --yes`：删掉一张暂存卡（行 + 媒体）。
  Future<Object?> discardMineQueue(CtlCall call) async {
    final int? id = int.tryParse(call.params['id']!);
    if (id == null || id <= 0) {
      throw CtlFailure.badRequest('暂存卡 id 必须是正整数：${call.params['id']}');
    }
    _requireConfirm(call, '丢弃暂存卡');
    final VideoMineQueue queue = await _queue();
    final String bookUid = await _queueBook(call, queue);
    final List<WebMineQueueRow> rows = <WebMineQueueRow>[
      ...await queue.pending(bookUid),
      ...await queue.failed(bookUid),
    ];
    if (!rows.any((WebMineQueueRow r) => r.id == id)) {
      throw CtlFailure.notFound('$bookUid 下没有暂存卡 $id（video mine-queue 查看）');
    }
    await queue.discard(id);
    await _refreshPage(bookUid);
    return <String, Object?>{'bookUid': bookUid, 'discarded': id};
  }
}
