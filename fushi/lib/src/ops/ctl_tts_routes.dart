/// 漫画有声（演出稿 / AI 标注 / 生成）控制通道路由（CLI：`fushi_cli tts ...`；AI 助手的
/// 描述与撤销见 `op_descriptions_tts.dart`）。条目键一律 `book:<bookKey>`，只认本地漫画卷。
///
/// - 读：演出稿摘要（角色表、行数、未定说话人、要不要重新标注）、某页的行、标注 /
///   生成任务状态、可选的声音；
/// - 写：发起 / 取消标注（进程级 `MangaAnnotateTasks`，复核页同一张表）、改某句、改某
///   角色、单句换种子重生成（并保留）、按角色批量重生成（排进制作队列）、按句换上本地
///   音频（可只预检）、发起 / 取消整卷生成（全应用唯一的制作队列）、导入外部做好的成品
///   清单（`manifest.json`，与漫画卡「导入漫画有声」同一套校验与登记）。批量两项的本体
///   与撤销在 `ctl_tts_batch.dart`；有声漫画导出包的导出 / 导入在
///   `ctl_tts_package_routes.dart`。
///
/// 本卷标注在跑时改演出稿、重生成、发起生成一律 409（复核页同样锁住编辑）。业务与
/// 快照逻辑在 `ctl_tts_support.dart`，路由只做参数与门。
library;

import 'dart:io';

import 'package:fushi_audio/fushi_audio.dart' show AudiobookRepository;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/manga/audio/manga_audio_write_gate.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_annotate_tasks.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_delete.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_library.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_render_service.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_stores.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_volume_busy.dart'
    show MangaVolumeBusyException;
import 'package:fushi/src/ops/ctl_tts_batch.dart';
import 'package:fushi/src/ops/ctl_tts_package_routes.dart';
import 'package:fushi/src/ops/ctl_tts_support.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

export 'package:fushi/src/ops/ctl_tts_support.dart'
    show kTtsMangaCtlRoot, kTtsVoicesCtlPath;

List<CtlRoute> buildTtsCtlRoutes(OpContext context) =>
    buildTtsCtlRoutesFor(ttsCtlDeps(context));

/// 漫画有声里按 [OpSpec] 声明的操作（[TtsMangaOps]；本域其余路由是迁移前的手写写法）。
List<FushiOp> buildTtsMangaOps(OpDescribeKit kit) =>
    buildTtsMangaOpsFor(ttsCtlDeps(kit.context));

/// 操作本体：依赖按 [deps] 注入（测试换成假任务表）。表态参数 `confirm` 由绑定时的门判，
/// 实现读不到。
List<FushiOp> buildTtsMangaOpsFor(TtsCtlDeps deps) => <FushiOp>[
  TtsMangaOps.deleteAudio.bind(
    availability: ttsMangaGate(deps),
    availabilityFor: deps.gates.writes,
    gates: <OpParam, OpGateRule>{
      TtsMangaOps.confirm: OpGateRule(
        refusal: () => const CtlFailure(
          400,
          'confirm_required',
          '删除有声版本要用户确认：生成的音频文件删掉后收不回（confirm=true，CLI 加 --yes）',
        ),
      ),
    },
    handler: (OpArgs args) => _deleteMangaAudio(deps, args),
  ),
];

/// 删除一卷的有声版本（与工作台「删除有声版本」同一个 [deleteMangaAudioVersion]）。
/// 卷忙 409（说明带解法）。
Future<Object?> _deleteMangaAudio(TtsCtlDeps deps, OpArgs args) async {
  final String bookKey = await ttsMangaBookKey(
    deps,
    args.requiredText(TtsMangaOps.key),
  );
  final MangaAudioDeletion deletion;
  try {
    deletion = await deleteMangaAudioVersion(
      deps.appModel,
      bookKey,
      busy: (String key) => ttsMangaBusy(deps, key),
      stopPlayback: deps.stopPlayback,
    );
  } on MangaVolumeBusyException catch (e) {
    throw CtlFailure.conflict(ttsMangaBusyText(e.busy));
  }
  return <String, Object?>{
    'key': ttsMangaWireKey(bookKey),
    'deleted': deletion.changed,
    'registered': deletion.registered?.name,
    'externalManifest': ?deletion.externalManifest,
    'deletedDirs': deletion.deletedDirs,
    'failedDirs': deletion.failedDirs,
  };
}

/// 路由表：依赖按 [deps] 注入，测试不必起真的任务表 / 队列 / 合成。
List<CtlRoute> buildTtsCtlRoutesFor(TtsCtlDeps deps) {
  final _TtsHandlers h = _TtsHandlers(deps);
  final OpGates gates = deps.gates;
  final OpGate manga = ttsMangaGate(deps);
  const String item = '$kTtsMangaCtlRoot/:key';
  return <CtlRoute>[
    CtlRoute.get(kTtsVoicesCtlPath, h.voices, availability: manga),
    CtlRoute.get(item, h.summary, availability: manga),
    CtlRoute.get('$item/pages/:page', h.page, availability: manga),
    CtlRoute.get('$item/status', h.status, availability: manga),
    CtlRoute.post(
      '$item/annotate',
      h.annotate,
      availability: manga,
      availabilityFor: gates.writes,
    ),
    CtlRoute.post(
      '$item/annotate/cancel',
      h.cancelAnnotate,
      availability: manga,
    ),
    CtlRoute.put(
      '$item/lines/:line',
      h.editLine,
      availability: manga,
      availabilityFor: gates.writes,
    ),
    CtlRoute.post(
      '$item/lines/:line/regenerate',
      h.regenerate,
      availability: manga,
      availabilityFor: gates.writes,
    ),
    CtlRoute.post(
      '$item/lines/replace',
      h.replaceLines,
      availability: manga,
      availabilityFor: gates.writesUnless(isDryRunCall),
    ),
    CtlRoute.put(
      '$item/characters/:name',
      h.editCharacter,
      availability: manga,
      availabilityFor: gates.writes,
    ),
    CtlRoute.post(
      '$item/characters/:name/regenerate',
      h.regenerateCharacter,
      availability: manga,
      availabilityFor: gates.writesUnless(isDryRunCall),
    ),
    CtlRoute.post(
      '$item/render',
      h.render,
      availability: manga,
      availabilityFor: gates.writes,
    ),
    CtlRoute.post('$item/render/cancel', h.cancelRender, availability: manga),
    CtlRoute.post(
      '$item/import',
      h.importManifest,
      availability: manga,
      availabilityFor: gates.writes,
    ),
    ...buildTtsPackageCtlRoutes(deps),
  ];
}

class _TtsHandlers {
  _TtsHandlers(this._deps);

  final TtsCtlDeps _deps;

  Future<String> _bookKey(CtlCall call) {
    return ttsMangaBookKey(_deps, call.params['key'] ?? '');
  }

  /// 写操作的卷：可写、且没有导出包的导入正占着它（所有写入口都经这里，导入落库时
  /// 标注 / 生成 / 改演出稿 / 换成品一律 409）。
  Future<String> _writableBookKey(CtlCall call) async {
    final String bookKey = await _bookKey(call);
    requireNotImportingPackage(_deps, bookKey);
    return bookKey;
  }

  /// 入口先拒绝忙卷，避免等到任务结束才返回。排队期间状态可能变化，
  /// 真正读和写前再过一次准入门。取消不排队，始终能通知持锁的任务。
  Future<Object?> _write(
    CtlCall call,
    Future<Object?> Function(String bookKey) action, {
    bool audio = false,
    bool dryRun = false,
  }) async {
    final String key = await _bookKey(call);
    void check() {
      if (!dryRun) requireNotImportingPackage(_deps, key);
      requireNotAnnotating(_deps, key);
      if (audio) requireNotRendering(_deps, key);
    }

    check();
    return mangaAudioWriteGate.run(key, () {
      check();
      return action(key);
    });
  }

  /// 可选的声音（声音预设 + 声音包参考音频组）与整卷生成的默认声音。
  Future<Object?> voices(CtlCall call) async {
    return <String, Object?>{
      'voices': <Map<String, Object?>>[
        for (final TtsVoicePreset v in _deps.voices())
          <String, Object?>{
            'id': v.id,
            'name': v.name,
            'provider': v.providerId,
          },
      ],
      if (_deps.activeVoice() case final String active) 'active': active,
    };
  }

  Future<Object?> summary(CtlCall call) async {
    final String bookKey = await _bookKey(call);
    final MangaAudioVolume volume = await loadTtsMangaVolume(_deps, bookKey);
    final MangaRenderManifest? manifest = await MangaRenderManifest.load(
      (await mangaAudioEditTarget(_deps.appModel, bookKey)).manifestFile,
    );
    return ttsMangaScriptSummary(volume, rendered: manifest != null);
  }

  Future<Object?> page(CtlCall call) async {
    final String bookKey = await _bookKey(call);
    final MangaAudioVolume volume = await loadTtsMangaVolume(_deps, bookKey);
    final int page = ttsMangaPageIndex(
      call.params['page'],
      volume.payload.images.length,
    );
    final MangaPageDirective? directive = volume.script.pages[page];
    return <String, Object?>{
      'key': ttsMangaWireKey(bookKey),
      'page': page + 1,
      'annotated': volume.script.annotatedPages.contains(page),
      'blocks': volume.payload.images[page].blocks.length,
      if (directive?.holdMs != null) 'holdMs': directive!.holdMs,
      if (directive?.leadMs != null) 'leadMs': directive!.leadMs,
      'lines': <Map<String, Object?>>[
        for (final MangaScriptLine l in volume.script.linesOnPage(page))
          ttsMangaLineJson(volume, l),
      ],
    };
  }

  /// 标注与生成任务（没有就是 null）。`taskId` 即条目键。
  Future<Object?> status(CtlCall call) async {
    final String bookKey = await _bookKey(call);
    final MangaAnnotateTask? task = _deps.annotateTasks().taskFor(bookKey);
    final TtsRenderJob? job = _deps.renderQueue().latestFor(bookKey);
    return <String, Object?>{
      'key': ttsMangaWireKey(bookKey),
      'annotate': task == null ? null : ttsAnnotateTaskJson(task),
      'render': job == null ? null : ttsRenderJobJson(job),
    };
  }

  /// 发起看图标注：`pages`（1 起）只标这些页，不给 = 标还没标过的页（OCR 过期则
  /// 整卷）；`roster` 是否先跑角色表（不给 = 自动）。页图会发给指派给「漫画演出标注」
  /// 的 AI 服务商：本机还没同意过上传时，`consentUpload` = 用户在这里表态同意（写入与
  /// 同意框相同的记录）；没给就 422，绝不在 app 里弹框把调用挂住。
  Future<Object?> annotate(CtlCall call) async {
    final String bookKey = await _writableBookKey(call);
    requireNotAnnotating(_deps, bookKey);
    if (!await _deps.hasUploadConsent()) {
      if (call.optBool('consentUpload') != true) {
        throw const CtlFailure.rejected(
          '标注要把页图发给 AI 服务商，本机还没同意过：用户同意后带 consentUpload=true 再发起',
        );
      }
      await _deps.recordUploadConsent();
    }
    final AiProviderConfig? provider = _deps.provider();
    if (provider == null) {
      throw const CtlFailure.rejected('没有指派「漫画演出标注」的 AI 服务商（设置 › AI 里指派）');
    }
    final MangaAudioVolume volume = await loadTtsMangaVolume(_deps, bookKey);
    final List<int>? pages = _pages(call, volume.payload.images.length);
    final MangaAnnotateTask task;
    try {
      task = _deps.annotateTasks().start(
        MangaAnnotateRequest.annotate(
          bookKey: bookKey,
          provider: provider,
          pages: pages,
          withRoster: call.optBool('roster'),
        ),
        beforeRun: _deps.captureAnnotation,
        afterRun: _deps.finishAnnotation,
      );
    } on MangaAnnotateBusy {
      throw const CtlFailure.conflict('这一卷正在标注');
    } on MangaVolumeBusyException {
      throw const CtlFailure.conflict('这一卷正在导入有声漫画包，等它结束（tts package-task）');
    }
    return <String, Object?>{
      ...ttsAnnotateTaskJson(task),
      'runId': ttsAnnotateRunId(task),
    };
  }

  List<int>? _pages(CtlCall call, int pageCount) {
    final Object? raw = call.body['pages'];
    if (raw == null) return null;
    if (raw is! List || raw.isEmpty) {
      throw const CtlFailure.badRequest('pages 应为非空的页码数组（1 起）');
    }
    return <int>{
      for (final Object? v in raw) ttsMangaPageIndex(v, pageCount),
    }.toList()..sort();
  }

  Future<Object?> cancelAnnotate(CtlCall call) async {
    final String bookKey = await _bookKey(call);
    final MangaAnnotateTasks tasks = _deps.annotateTasks();
    if (!tasks.isRunning(bookKey)) {
      throw const CtlFailure.notFound('这一卷没有正在跑的标注');
    }
    return <String, Object?>{
      'key': ttsMangaWireKey(bookKey),
      'cancelled': tasks.cancel(bookKey),
    };
  }

  /// 改一句：`speaker`（角色名 / narrator / unknown；新角色加 `newCharacter`）、
  /// `kind`、`beat`（毫秒）、`position`（页内第几句，1 起）、`say`（整句手填，空串清掉）、
  /// `fixes`（块下标 → 修正后的文字，空串删掉这处修正）。
  Future<Object?> editLine(CtlCall call) => _write(call, (
    String bookKey,
  ) async {
    final MangaAudioVolume volume = await loadTtsMangaVolume(_deps, bookKey);
    final String lineId = call.params['line'] ?? '';
    final Map<String, Object?> before = mangaEditSnapshot(
      volume.script,
      lineId: lineId,
    );
    final TtsLineEdit edit = editMangaLine(
      volume,
      call.params['line'] ?? '',
      call.body,
    );
    await mangaAudioScriptStoreFor(_deps.appModel).save(bookKey, volume.script);
    return TtsMutationResult(
      <String, Object?>{
        'key': ttsMangaWireKey(bookKey),
        'line': ttsMangaLineJson(volume, edit.line),
        'revision': edit.revision,
        if (edit.addedCharacter != null) 'addedCharacter': edit.addedCharacter,
      },
      <String, Object?>{
        'bookKey': bookKey,
        'page': edit.page,
        'lineId': lineId,
        'before': before,
        'expected': mangaEditSnapshot(volume.script, lineId: lineId),
      },
    );
  });

  /// 改某角色：`rename`（改名 / 合并，只改本卷）、`voice`（声音 id，空 = 清掉这一级
  /// 指派）+ 可选 `kind`（只指派这一类台词）+ `scope`（volume 只这一卷 / series 写系列）。
  /// 名字 `narrator` = 叙述类的声音。
  Future<Object?> editCharacter(CtlCall call) => _write(call, (
    String bookKey,
  ) async {
    final MangaAudioVolume volume = await loadTtsMangaVolume(_deps, bookKey);
    final Map<String, Object?> before = mangaEditSnapshot(volume.script);
    final TtsCharacterEdit edit = await editMangaCharacter(
      _deps,
      volume,
      call.params['name'] ?? '',
      call.body,
    );
    return TtsMutationResult(
      <String, Object?>{
        'key': ttsMangaWireKey(bookKey),
        'name': ttsSpeakerWire(edit.name),
        if (edit.renamedLines > 0) 'renamedLines': edit.renamedLines,
        'revision': edit.revision,
        if (edit.seriesKey != null) 'series': edit.seriesKey,
        if (edit.seriesRevision != null) 'seriesRevision': edit.seriesRevision,
      },
      <String, Object?>{
        'bookKey': bookKey,
        'before': before,
        'expected': mangaEditSnapshot(volume.script),
        if (edit.seriesKey != null) ...<String, Object?>{
          'seriesKey': edit.seriesKey,
          'seriesBefore': edit.seriesBefore,
          'seriesExpected': volume.series!.voices.toJson(),
        },
      },
    );
  });

  /// 单句换种子重生成并保留（`seed` 不给 = 随机）。这一句要已经生成过；登记的是外部
  /// 导入的清单时原地改写它。
  Future<Object?> regenerate(CtlCall call) => _write(call, (
    String bookKey,
  ) async {
    final MangaAudioEditTarget target = await requireLineEditableAudio(
      _deps,
      bookKey,
    );
    final MangaAudioVolume volume = await loadTtsMangaVolume(_deps, bookKey);
    final String? blocker = mangaRenderBlocker(volume);
    if (blocker == 'manga_script_stale') {
      throw const CtlFailure.rejected('OCR 重跑过，演出稿要先重新标注');
    }
    final String id = call.params['line'] ?? '';
    final Map<String, Object?> before = await captureMangaRegenSnapshot(
      _deps,
      bookKey,
      id,
    );
    final Map<String, Object?> result = await regenerateAndKeepMangaLine(
      _deps,
      volume,
      target: target,
      lineId: call.params['line'] ?? '',
      seed: call.optInt('seed'),
    );
    return TtsMutationResult(result, <String, Object?>{
      'bookKey': bookKey,
      'lineId': id,
      ...before,
      'file': result['file'],
      'seed': result['seed'],
      'backup': result['backup'],
      'expectedLine': (await MangaRenderManifest.load(
        target.manifestFile,
      ))!.lines.singleWhere((MangaRenderedLine l) => l.lineId == id).toJson(),
    });
  }, audio: true);

  /// 按句换上本地音频：`files`（行 ID → 音频绝对路径）或 `mapping`（这样一个 JSON 文件的
  /// 绝对路径），`dryRun` 只预检、返回逐句结果。登记的是外部导入的清单时原地改写它。
  Future<Object?> replaceLines(CtlCall call) => _write(
    call,
    (String bookKey) async {
      final bool dryRun = call.optBool('dryRun') ?? false;
      final MangaAudioEditTarget target = await requireLineEditableAudio(
        _deps,
        bookKey,
      );
      final Map<String, String> files = await mangaReplaceFilesOf(call.body);
      final MangaAudioVolume volume = await loadTtsMangaVolume(_deps, bookKey);
      if (mangaRenderBlocker(volume) == 'manga_script_stale') {
        throw const CtlFailure.rejected('OCR 重跑过，演出稿要先重新标注');
      }
      return replaceMangaLinesWithLocalAudio(
        _deps,
        volume,
        target: target,
        files: files,
        dryRun: dryRun,
      );
    },
    audio: true,
    dryRun: call.optBool('dryRun') ?? false,
  );

  /// 按角色批量重生成：这个角色（`kind` 只要这一类台词）已生成的合成句各换一个新种子，
  /// 排进制作队列；`dryRun` 只列出会重生成 / 跳过的句子。
  Future<Object?> regenerateCharacter(CtlCall call) => _write(
    call,
    (String bookKey) async {
      final bool dryRun = call.optBool('dryRun') ?? false;
      final MangaAudioEditTarget target = await requireLineEditableAudio(
        _deps,
        bookKey,
      );
      final String? kindRaw = call.optString('kind');
      final CastLineKind? kind = kindRaw == null
          ? null
          : CastLineKind.parse(kindRaw.trim());
      if (kindRaw != null && kind == null) {
        throw CtlFailure.badRequest('不认得的台词类型「$kindRaw」');
      }
      final MangaAudioVolume volume = await loadTtsMangaVolume(_deps, bookKey);
      if (mangaRenderBlocker(volume) == 'manga_script_stale') {
        throw const CtlFailure.rejected('OCR 重跑过，演出稿要先重新标注');
      }
      final String name = (call.params['name'] ?? '').trim();
      if (name.isEmpty) throw const CtlFailure.badRequest('缺角色名');
      return regenerateMangaCharacterLines(
        _deps,
        volume,
        target: target,
        name: name,
        kind: kind,
        dryRun: dryRun,
      );
    },
    audio: true,
    dryRun: call.optBool('dryRun') ?? false,
  );

  /// 发起整卷生成（排进制作队列；同一卷已有未结束的任务时返回那个任务）。`voice` =
  /// 没有更细指派时用的声音，不给 = 这卷上次的声音 / 当前朗读声音。
  Future<Object?> render(CtlCall call) async {
    final String bookKey = await _writableBookKey(call);
    requireNotAnnotating(_deps, bookKey);
    final MangaAudioVolume volume = await loadTtsMangaVolume(_deps, bookKey);
    final String? blocker = mangaRenderBlocker(volume);
    if (blocker != null) {
      throw CtlFailure(422, blocker, switch (blocker) {
        'manga_no_pages' => '这一卷没有页',
        'manga_script_empty' => '演出稿里没有要读的句子（先标注：tts annotate）',
        'manga_script_stale' => 'OCR 重跑过，演出稿要先重新标注',
        _ => blocker,
      });
    }
    final String? voiceRaw = call.optString('voice');
    if (voiceRaw != null && !_deps.voiceIds().contains(voiceRaw)) {
      throw CtlFailure.badRequest('没有声音「$voiceRaw」（见 tts voices）');
    }
    final String? voice = voiceRaw ?? _deps.defaultVoiceFor(bookKey);
    if (voice == null) {
      throw const CtlFailure.rejected('没有可用的声音（先在朗读设置里选一个，或给 voice）');
    }
    final TtsRenderQueue queue = _deps.renderQueue();
    final TtsRenderJob? before = queue.latestFor(bookKey);
    final bool pending = before != null && !before.isTerminal;
    final TtsRenderJob job;
    try {
      job = await queue.enqueue(
        bookKey: bookKey,
        title: volume.row.title.isEmpty ? bookKey : volume.row.title,
        presetId: voice,
        kind: TtsRenderJobKind.manga,
      );
    } on TtsRenderRejected {
      throw const CtlFailure.conflict('这一卷正在导入有声漫画包，等它结束（tts package-task）');
    }
    return <String, Object?>{
      'taskId': ttsMangaWireKey(bookKey),
      if (pending) 'alreadyQueued': true,
      'render': ttsRenderJobJson(job),
      // 有字却没进演出稿的页（1 起）：生成时静音。调用方可先 tts annotate 只标这些页。
      'unscriptedPages': ttsMangaUnscriptedPagesJson(volume),
    };
  }

  Future<Object?> cancelRender(CtlCall call) async {
    final String bookKey = await _bookKey(call);
    final TtsRenderQueue queue = _deps.renderQueue();
    final TtsRenderJob? job = queue.latestFor(bookKey);
    if (job == null || job.isTerminal) {
      throw const CtlFailure.notFound('这一卷没有在排队 / 在跑的生成任务');
    }
    await queue.cancel(job.id);
    return <String, Object?>{
      'key': ttsMangaWireKey(bookKey),
      'render': ttsRenderJobJson(job),
    };
  }

  /// 导入外部做好的成品清单（`manifest`：`manifest.json` 的绝对路径）：与漫画卡「导入
  /// 漫画有声」同一套校验（结构、页数与 OCR 签名与本卷一致、音频都在）与登记。没过校验
  /// 422（`code` 说明原因，消息带页数 / 缺失文件）；这一卷已有登记的有声成品时要
  /// `confirm=true` 才替换（否则 409 `manga_audio_exists`）。之后的单句重生成 / 换本地
  /// 音频 / 按角色重生成原地改写这份清单与它旁边的音频（拍板 isATnQZ_eN-external）。
  Future<Object?> importManifest(CtlCall call) => _write(call, (
    String bookKey,
  ) async {
    final String raw = (call.optString('manifest') ?? '').trim();
    if (raw.isEmpty || !p.isAbsolute(raw)) {
      throw CtlFailure.badRequest(
        'manifest 应为成品清单 manifest.json 的绝对路径，收到「$raw」',
      );
    }
    final File file = File(p.normalize(raw));
    final FushiDatabase db = _deps.appModel.database;
    final MangaAudioManifestCheck check = await checkMangaAudioManifest(
      db,
      bookKey: bookKey,
      manifestFile: file,
    );
    if (check.failure case final MangaAudioImportResult failure) {
      throw _importFailure(failure, check, file);
    }
    final MangaRenderManifest manifest = check.manifest!;
    return db.transaction(() async {
      final AudiobookRow? existing = await db.getAudiobookByBookKey(bookKey);
      // 已登记成品的对齐路径（漫画有声即清单路径）；null = 这一卷还没有有声成品。
      final String? previous =
          existing != null && audiobookRowHasRegistration(existing)
          ? rootRegistry.tryResolveNullable(existing.alignmentPath)
          : null;
      final bool replaces = previous != null;
      if (replaces && call.optBool('confirm') != true) {
        throw CtlFailure(
          409,
          'manga_audio_exists',
          '这一卷已有有声成品（$previous），导入会替换它：确认后带 confirm=true 再导入',
        );
      }
      final Map<String, Object?> before = await captureAudiobookRegistration(
        db,
        bookKey,
      );
      await registerMangaAudio(
        db,
        bookKey: bookKey,
        manifestFile: file,
        manifest: manifest,
      );
      final String? revision = await audiobookRegistrationRevision(db, bookKey);
      return TtsMutationResult(
        <String, Object?>{
          'key': ttsMangaWireKey(bookKey),
          'imported': true,
          'manifest': file.absolute.path,
          'pages': manifest.pageCount,
          'lines': manifest.lines.length,
          'durationMs': manifest.lines.fold<int>(
            0,
            (int sum, MangaRenderedLine l) => sum + l.durationMs,
          ),
          'replaced': replaces,
          'previous': ?previous,
          'revision': revision,
        },
        <String, Object?>{
          'bookKey': bookKey,
          'before': before,
          'revision': revision,
          'manifest': file.absolute.path,
          'positionMs': await AudiobookRepository(db).readPositionMs(bookKey),
        },
      );
    });
  }, audio: true);

  CtlFailure _importFailure(
    MangaAudioImportResult failure,
    MangaAudioManifestCheck check,
    File file,
  ) => switch (failure) {
    MangaAudioImportResult.invalid => CtlFailure(
      422,
      'manga_audio_invalid',
      '读不出成品清单或结构不对：${file.path}',
    ),
    MangaAudioImportResult.pageMismatch => CtlFailure(
      422,
      'manga_audio_page_mismatch',
      '清单 ${check.manifest?.pageCount} 页，这一卷 ${check.volumePages} 页：不是这一卷的成品',
    ),
    MangaAudioImportResult.ocrMismatch => const CtlFailure(
      422,
      'manga_audio_ocr_mismatch',
      '清单记的 OCR 签名与这一卷当前的 OCR 不符（OCR 重跑过），高亮会错位：先按当前 OCR 重新生成',
    ),
    MangaAudioImportResult.missingAudio => CtlFailure(
      422,
      'manga_audio_missing_audio',
      '清单引用的 ${check.missingFiles.length} 个音频文件不存在：'
          '${check.missingFiles.take(5).join('、')}'
          '${check.missingFiles.length > 5 ? ' …' : ''}',
    ),
    MangaAudioImportResult.imported => throw StateError('imported 不是失败'),
  };
}
