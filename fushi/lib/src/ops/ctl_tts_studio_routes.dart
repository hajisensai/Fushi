import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart' show BookFormat, EpubBookRow;
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/render/tts_pause.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/media/audiobook/tts/irodori_voice_packs.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_unvoiced.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_voices.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_actions.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/models/app_model.dart'
    show preferencesRepositoryProvider;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/ctl_tts_support.dart' show ttsRenderJobJson;
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

/// 有声书制作台（小说 TTS 有声书）的操作实现（声明见
/// `packages/fushi_cli/lib/src/ops/specs/tts_studio_ops.dart`，[TtsStudioOps]）。
///
/// 每个实现走制作台页面背后的同一份非界面代码（`tts_studio_actions.dart`）：章节清单
/// [ttsStudioChapters]、默认声音 [ttsStudioDefaultPresetId]、声音判据 [ttsVoiceCheck]、
/// 沿用上次选项 [TtsStudioRenderOptions.fromLastJob]、发起入口
/// [enqueueTtsStudioRender]（与「开始」按钮同一套校验）、未配音列表
/// [ttsUnvoicedLineViews]；取消 / 重试是制作队列自己的方法（任务卡上的两个按钮）。
///
/// 门：书架模块（制作台从书架的书卡进）；写操作再过存储只读门。只在 app 里有：
/// 无头服务端没有 TTS 引擎（`docs/agent/server-parity-gaps.md`）。
///
/// 撤销 / 确认（risk 写在声明上）：
/// - render：不可逆（在线声音按句请求服务商；做完时制作出来的有声书按章合并——只换
///   这次做的章，导入的有声书整组替换），先确认；
/// - cancel：撤销 = 重新排上（队列的 retry，从已编码的章之后接着做）；任务之后又被
///   新任务取代 → superseded；还没停稳 → failed（稍后再撤销）；
/// - retry：不可逆，先确认（同 render）。
List<FushiOp> buildTtsStudioOps(OpDescribeKit kit) =>
    buildTtsStudioOpsFor(kit, TtsStudioOpsDeps.of(kit.context));

/// 实现用到的依赖（测试换成假件，不必起 AppModel / 真引擎）。
class TtsStudioOpsDeps {
  TtsStudioOpsDeps({
    required this.gates,
    required this.queue,
    required this.bookRow,
    required this.loadBook,
    required this.existingAudiobook,
    required this.presets,
    required this.voiceCheck,
    required this.activePresetId,
    required this.castBundle,
    required this.voicing,
    required this.verifySupported,
  });

  factory TtsStudioOpsDeps.of(OpContext context) {
    TtsServices tts() =>
        TtsServices.of(context.ref.read(preferencesRepositoryProvider));
    return TtsStudioOpsDeps(
      gates: context.gates,
      queue: () => ttsRenderQueueFor(context.appModel),
      bookRow: (String bookKey) =>
          context.appModel.database.getEpubBook(bookKey),
      loadBook: (String bookKey) =>
          loadTtsStudioBook(context.appModel, tts(), bookKey),
      existingAudiobook: (String bookKey) =>
          readTtsStudioExistingAudiobook(context.appModel.database, bookKey),
      presets: () => ttsProductionPresets(tts(), context.appModel),
      voiceCheck: (TtsVoicePreset preset) => ttsVoiceCheck(tts(), preset),
      activePresetId: () => tts().store.activePreset()?.id,
      castBundle: (String bookKey) =>
          loadTtsCastBundle(context.appModel, bookKey),
      voicing: (String bookKey) =>
          ttsVoicingStoreFor(context.appModel).load(bookKey),
      verifySupported: () => isAsrSupported,
    );
  }

  final OpGates gates;

  /// 全应用唯一的制作队列（[ttsRenderQueueFor]）。
  final TtsRenderQueue Function() queue;

  /// 书架行（没有 = null）。
  final Future<EpubBookRow?> Function(String bookKey) bookRow;

  /// 书 + 制作计划 + 章节（[loadTtsStudioBook]）。
  final Future<TtsStudioBook?> Function(String bookKey) loadBook;

  /// 这本书现有的有声书（[readTtsStudioExistingAudiobook]，与制作台同一个判据）。
  final Future<TtsExistingAudiobook> Function(String bookKey) existingAudiobook;

  /// 制作侧可选的声音（声音预设 + 声音包）。
  final List<TtsVoicePreset> Function() presets;
  final TtsVoiceCheck Function(TtsVoicePreset preset) voiceCheck;

  /// 当前朗读声音。
  final String? Function() activePresetId;
  final Future<TtsCastBundle> Function(String bookKey) castBundle;

  /// 这本书的未配音账本。
  final Future<CastVoicingLedger> Function(String bookKey) voicing;

  /// 本机能跑语音识别校对。
  final bool Function() verifySupported;
}

/// 操作本体。参数在进实现之前由 [OpArgs.parse] 按 [TtsStudioOps] 的声明校验完
/// （类型、枚举、下限）；表态参数 `confirm` 由绑定时的门判，实现读不到。
List<FushiOp> buildTtsStudioOpsFor(OpDescribeKit kit, TtsStudioOpsDeps deps) {
  final _TtsStudioCtl ctl = _TtsStudioCtl(deps);
  final OpGate books = deps.gates.module(ModuleId.books, '书架模块已在设置里关闭');
  final CtlCallAvailability writes = deps.gates.writes;
  final Map<OpParam, OpGateRule> confirmRender = <OpParam, OpGateRule>{
    TtsStudioOps.confirm: OpGateRule(
      refusal: () => const CtlFailure(
        400,
        'confirm_required',
        '发起制作要用户确认：在线声音会按句请求服务商（可能计费），做完会替换这次所选章'
            '原有的音频（导入的有声书整本替换）（confirm=true，CLI 加 --yes）',
      ),
    ),
  };
  return <FushiOp>[
    TtsStudioOps.voices.bind(availability: books, handler: ctl.voices),
    TtsStudioOps.overview.bind(availability: books, handler: ctl.overview),
    TtsStudioOps.status.bind(availability: books, handler: ctl.status),
    TtsStudioOps.unvoiced.bind(availability: books, handler: ctl.unvoiced),
    TtsStudioOps.render.bind(
      availability: books,
      availabilityFor: writes,
      gates: confirmRender,
      handler: ctl.render,
      taskStatus: ctl.taskStatus,
    ),
    TtsStudioOps.cancel.bind(
      availability: books,
      availabilityFor: writes,
      handler: ctl.cancel,
      undo: kit.inverseRouteUndo(
        payloadOf: (CtlCall call, Object? result) => <String, Object?>{
          'key': result is Map ? result['key'] : null,
          'id': result is Map && result['job'] is Map
              ? (result['job']! as Map<Object?, Object?>)['id']
              : null,
        },
        describe: (Map<String, Object?> p) => 'render job ${p['id']}',
        inverse: ctl.undoCancel,
      ),
    ),
    TtsStudioOps.retry.bind(
      availability: books,
      availabilityFor: writes,
      handler: ctl.retry,
      taskStatus: ctl.taskStatus,
    ),
  ];
}

/// 一个制作任务给调用方看的样子：与漫画有声同一份基础字段（[ttsRenderJobJson]），
/// 再加小说制作的范围与选项、校对结果。
Map<String, Object?> ttsStudioJobJson(TtsRenderJob job) => <String, Object?>{
  ...ttsRenderJobJson(job),
  'sections': job.sections,
  'verify': job.verify,
  if (job.verified) 'flagged': job.flags.length,
  'pause': job.pausePreset,
  'loudness': job.normalizeLoudness,
  if (job.loudnessSkipped) 'loudnessSkipped': true,
  'onlineConcurrency': job.onlineConcurrency,
  'sentenceGapMs': job.sentenceGapMs,
  'onRateLimit': job.rateLimitAction.name,
};

/// 长任务 id = `<条目键>@<制作任务 id>`：同一本书之后再起的任务换了 id，认得出「我起的
/// 那一次」。
String ttsStudioTaskId(String bookKey, TtsRenderJob job) =>
    '${LibraryCtlKey(LibraryCtlStore.book, bookKey).wire}@${job.id}';

class _TtsStudioCtl {
  _TtsStudioCtl(this.deps);

  final TtsStudioOpsDeps deps;

  /// 路径里的条目键 → 能进制作台的书的 bookKey。格式不对 400、没有 404、不是 EPUB 422
  /// （与制作台同一判据 [BookFormat.supportsAudiobookStudio]）。
  Future<String> _bookKey(OpArgs args) async {
    final String raw = args.requiredText(TtsStudioOps.key);
    final LibraryCtlKey? key = LibraryCtlKey.tryParse(raw);
    if (key == null || key.store != LibraryCtlStore.book) {
      throw CtlFailure.badRequest('条目键应为 book:<bookKey>，收到「$raw」');
    }
    final EpubBookRow? row = await deps.bookRow(key.id);
    if (row == null) throw CtlFailure.notFound('书架里没有 ${key.wire}');
    if (!BookFormat.parseOrEpub(row.format).supportsAudiobookStudio) {
      throw CtlFailure.rejected('${key.wire} 不是 EPUB 书：有声书制作台只做 EPUB 正文');
    }
    return key.id;
  }

  /// 书 + 计划。解包目录不在（书架行在、文件被删）422。
  Future<TtsStudioBook> _book(String bookKey) async {
    final TtsStudioBook? book = await deps.loadBook(bookKey);
    if (book == null) {
      throw const CtlFailure.rejected('这本书的解包文件不在了，重新导入后再做有声书');
    }
    return book;
  }

  String _wire(String bookKey) =>
      LibraryCtlKey(LibraryCtlStore.book, bookKey).wire;

  Future<TtsRenderJob?> _latest(String bookKey) async {
    final TtsRenderQueue queue = deps.queue();
    await queue.load();
    return queue.latestFor(bookKey);
  }

  Future<int> _unvoicedCount(String bookKey) async =>
      (await deps.voicing(bookKey)).length;

  /// 制作会用到的在线声音（默认声音 + 选角 / 系列指派），按声音清单顺序。
  Future<List<String>> _onlineVoices(
    String bookKey,
    String? defaultPresetId,
    List<TtsVoicePreset> presets,
  ) async {
    final TtsCastBundle bundle = await deps.castBundle(bookKey);
    return <String>[
      for (final TtsVoicePreset p in ttsStudioOnlineVoices(
        ids: ttsStudioRenderVoiceIds(
          defaultPresetId: defaultPresetId,
          cast: bundle.cast,
          series: bundle.series,
        ),
        presets: presets,
        check: deps.voiceCheck,
      ))
        p.id,
    ];
  }

  Map<String, Object?> _voiceJson(TtsVoicePreset preset) {
    final TtsVoiceCheck check = deps.voiceCheck(preset);
    return <String, Object?>{
      'id': preset.id,
      'name': preset.name,
      'provider': preset.providerId,
      'online': check.online,
      'usable': check.usable,
      if (check.failureCode case final String code) 'problem': code,
      if (check.problems.isNotEmpty) 'missing': check.problems,
    };
  }

  Future<Object?> voices(OpArgs args) async {
    final List<TtsVoicePreset> presets = deps.presets();
    return <String, Object?>{
      'voices': <Map<String, Object?>>[
        for (final TtsVoicePreset p in presets) _voiceJson(p),
      ],
      'active': deps.activePresetId(),
    };
  }

  Future<Object?> overview(OpArgs args) async {
    final String bookKey = await _bookKey(args);
    final TtsStudioBook book = await _book(bookKey);
    final TtsRenderJob? last = await _latest(bookKey);
    final List<TtsVoicePreset> presets = deps.presets();
    final String? voice = ttsStudioDefaultPresetId(
      presets: presets,
      preferredPresetId: last?.presetId,
      activePresetId: deps.activePresetId(),
    );
    final TtsStudioRenderOptions options = TtsStudioRenderOptions.fromLastJob(
      last,
    );
    int sentences = 0, chars = 0;
    for (final TtsStudioChapter c in book.chapters) {
      sentences += c.sentences;
      chars += c.chars;
    }
    final TtsExistingAudiobook existing = await deps.existingAudiobook(bookKey);
    final Set<int> withAudio = existing.sections;
    return <String, Object?>{
      'key': _wire(bookKey),
      'title': book.title,
      'hasAudiobook': existing.kind != TtsExistingAudiobookKind.none,
      // none / generated（按章合并）/ imported（制作整本替换它）。
      'audiobook': existing.kind.name,
      'chapters': <Map<String, Object?>>[
        for (final TtsStudioChapter c in book.chapters)
          <String, Object?>{
            'section': c.section,
            'label': c.label,
            'sentences': c.sentences,
            'chars': c.chars,
            'hasAudio': withAudio.contains(c.section),
          },
      ],
      // render 不给 sections 时做的章（与制作台默认选择同一规则）。
      'defaultSections': _sorted(
        ttsStudioDefaultSelection(
          sections: <int>[
            for (final TtsStudioChapter c in book.chapters) c.section,
          ],
          existing: existing,
        ),
      ),
      'sentences': sentences,
      'chars': chars,
      'defaults': <String, Object?>{
        'voice': voice,
        'verify': deps.verifySupported(),
        'pause': options.pause.name,
        'loudness': options.normalizeLoudness,
        'onlineConcurrency': options.onlineConcurrency,
        'sentenceGapMs': options.sentenceGapMs,
        'onRateLimit': options.rateLimitAction.name,
      },
      'verifyAvailable': deps.verifySupported(),
      'onlineVoices': await _onlineVoices(bookKey, voice, presets),
      'unvoiced': await _unvoicedCount(bookKey),
      'job': last == null ? null : ttsStudioJobJson(last),
    };
  }

  Future<Object?> status(OpArgs args) async {
    final String bookKey = await _bookKey(args);
    final TtsRenderJob? last = await _latest(bookKey);
    return <String, Object?>{
      'key': _wire(bookKey),
      'job': last == null ? null : ttsStudioJobJson(last),
      'unvoiced': await _unvoicedCount(bookKey),
    };
  }

  Future<Object?> unvoiced(OpArgs args) async {
    final String bookKey = await _bookKey(args);
    final TtsStudioBook book = await _book(bookKey);
    final TtsCastBundle bundle = await deps.castBundle(bookKey);
    final List<TtsUnvoicedLineView> lines = ttsUnvoicedLineViews(
      ledger: await deps.voicing(bookKey),
      cast: bundle.cast,
      sentences: book.plan.sentences,
    );
    final int offset = args.integer(TtsStudioOps.unvoicedOffset) ?? 0;
    final int limit =
        (args.integer(TtsStudioOps.unvoicedLimit) ??
                TtsStudioOps.unvoicedDefaultLimit)
            .clamp(1, TtsStudioOps.unvoicedMaxLimit);
    final int start = offset.clamp(0, lines.length);
    final int end = (start + limit).clamp(0, lines.length);
    return <String, Object?>{
      'key': _wire(bookKey),
      'total': lines.length,
      'offset': start,
      'lines': <Map<String, Object?>>[
        for (final TtsUnvoicedLineView l in lines.sublist(start, end))
          <String, Object?>{
            'lineId': l.lineId,
            'text': l.text,
            'code': l.code,
            'attempts': l.attempts,
          },
      ],
      'nextOffset': end < lines.length ? end : null,
    };
  }

  /// `sections` → spine 下标集合；不给 = 制作台的默认选择（[ttsStudioDefaultSelection]：
  /// 已有制作出来的章时只做还没有音频的章，否则全部章）。不是整数 400（是不是计划里
  /// 的章由发起入口判）。
  Set<int> _sections(
    OpArgs args,
    TtsStudioBook book,
    TtsExistingAudiobook existing,
  ) {
    final List<String> raw = <String>[
      for (final String item in args.strings(TtsStudioOps.sections))
        ...item.split(','),
    ];
    final Set<int> selected = <int>{};
    for (final String item in raw) {
      if (item.trim().isEmpty) continue;
      final int? section = int.tryParse(item.trim());
      if (section == null) {
        throw CtlFailure.badRequest(
          'sections 应为章编号（tts.studio.book），收到「$item」',
        );
      }
      selected.add(section);
    }
    if (selected.isNotEmpty) return selected;
    return ttsStudioDefaultSelection(
      sections: <int>[
        for (final TtsStudioChapter c in book.chapters) c.section,
      ],
      existing: existing,
    );
  }

  static List<int> _sorted(Set<int> sections) => sections.toList()..sort();

  /// 给出的选项盖在上一次任务的选项上（与制作台打开时沿用上次选择同一规则）。
  TtsStudioRenderOptions _options(OpArgs args, TtsRenderJob? last) {
    final TtsStudioRenderOptions base = TtsStudioRenderOptions.fromLastJob(
      last,
    );
    final String? pause = args.text(TtsStudioOps.pause);
    final String? onRateLimit = args.text(TtsStudioOps.onRateLimit);
    return TtsStudioRenderOptions(
      pause: pause == null ? base.pause : TtsPausePreset.parse(pause),
      normalizeLoudness:
          args.boolean(TtsStudioOps.loudness) ?? base.normalizeLoudness,
      onlineConcurrency:
          args.integer(TtsStudioOps.onlineConcurrency) ??
          base.onlineConcurrency,
      sentenceGapMs:
          args.integer(TtsStudioOps.sentenceGapMs) ?? base.sentenceGapMs,
      rateLimitAction: onRateLimit == null
          ? base.rateLimitAction
          : TtsRateLimitAction.values.byName(onRateLimit),
    );
  }

  Future<Object?> render(OpArgs args) async {
    final String bookKey = await _bookKey(args);
    final TtsStudioBook book = await _book(bookKey);
    final TtsRenderJob? last = await _latest(bookKey);
    final List<TtsVoicePreset> presets = deps.presets();
    final String? voiceId = args.text(TtsStudioOps.voice);
    final TtsVoicePreset? preset;
    if (voiceId != null) {
      preset = presets.where((TtsVoicePreset p) => p.id == voiceId).firstOrNull;
      if (preset == null) {
        throw CtlFailure.badRequest('没有声音「$voiceId」（见 tts-studio voices）');
      }
    } else {
      final String? id = ttsStudioDefaultPresetId(
        presets: presets,
        preferredPresetId: last?.presetId,
        activePresetId: deps.activePresetId(),
      );
      preset = presets.where((TtsVoicePreset p) => p.id == id).firstOrNull;
      if (preset == null) {
        throw const CtlFailure.rejected('没有可用于制作的声音（先在朗读设置里添加一个）');
      }
    }
    final TtsExistingAudiobook existing = await deps.existingAudiobook(bookKey);
    final Set<int> selected = _sections(args, book, existing);
    final TtsRenderJob job;
    try {
      job = await enqueueTtsStudioRender(
        queue: deps.queue(),
        bookKey: bookKey,
        title: book.title,
        voice: deps.voiceCheck(preset),
        chapters: book.chapters,
        selected: selected,
        verify: args.boolean(TtsStudioOps.verify) ?? true,
        verifySupported: deps.verifySupported(),
        options: _options(args, last),
      );
    } on TtsStudioStartRejected catch (e) {
      throw _startFailure(e);
    }
    return <String, Object?>{
      'taskId': ttsStudioTaskId(bookKey, job),
      'key': _wire(bookKey),
      'job': ttsStudioJobJson(job),
      // 导入的有声书整本被替换；制作出来的按章合并，没选的章（keptSections）原样保留。
      'replacesAudiobook': existing.kind == TtsExistingAudiobookKind.imported,
      'keptSections': _sorted(ttsChaptersKeptByRun(existing, selected)),
      'onlineVoices': await _onlineVoices(bookKey, preset.id, presets),
    };
  }

  static CtlFailure _startFailure(TtsStudioStartRejected e) {
    final String detail = e.detail == null ? '' : '（${e.detail}）';
    return switch (e.code) {
      'busy' => CtlFailure(
        409,
        'busy',
        '这本书已有排队 / 在跑的制作任务$detail，等它结束或先取消（tts-studio cancel）',
      ),
      'unknown_chapters' => CtlFailure(
        400,
        'unknown_chapters',
        '这些章没有可朗读的正文$detail（章编号见 tts-studio book）',
      ),
      'bad_options' => CtlFailure(400, 'bad_options', '制作参数越界$detail'),
      'empty_book' => const CtlFailure(422, 'empty_book', '这本书没有可朗读的正文'),
      'no_chapters' => const CtlFailure(422, 'no_chapters', '一章都没选'),
      'voice_unavailable' => CtlFailure(
        422,
        'voice_unavailable',
        '声音的引擎在本机不可用$detail',
      ),
      'voice_incomplete' => CtlFailure(
        422,
        'voice_incomplete',
        '声音配置不完整，缺$detail（在朗读设置里补全）',
      ),
      _ => CtlFailure(422, e.code, '制作被拒$detail'),
    };
  }

  Future<Object?> cancel(OpArgs args) async {
    final String bookKey = await _bookKey(args);
    final TtsRenderJob? job = await _latest(bookKey);
    if (job == null || job.isTerminal) {
      throw const CtlFailure.notFound('这本书没有排队 / 在跑的制作任务');
    }
    await deps.queue().cancel(job.id);
    return <String, Object?>{
      'key': _wire(bookKey),
      'job': ttsStudioJobJson(job),
    };
  }

  /// 撤销取消 = 把那个任务重新排上。任务已被新任务取代（或已删）→ 404（superseded）；
  /// 还在停（在跑的任务取消要等当前句结束）→ 409（failed，稍后再撤销）。
  Future<Object?> undoCancel(Map<String, Object?> payload) async {
    final Object? key = payload['key'];
    final Object? id = payload['id'];
    final LibraryCtlKey? parsed = key is String
        ? LibraryCtlKey.tryParse(key)
        : null;
    if (parsed == null || id is! String) {
      throw const CtlFailure.notFound('没有任务 id');
    }
    final TtsRenderJob? job = await _latest(parsed.id);
    if (job == null || job.id != id) {
      throw CtlFailure.notFound('制作任务 $id 已被新的任务取代');
    }
    if (job.status != TtsRenderJobStatus.cancelled &&
        job.status != TtsRenderJobStatus.failed) {
      throw CtlFailure.conflict('制作任务 $id 还在停止（${job.status.name}），稍后再撤销');
    }
    await deps.queue().retry(id);
    return null;
  }

  Future<Object?> retry(OpArgs args) async {
    final String bookKey = await _bookKey(args);
    final TtsRenderJob? job = await _latest(bookKey);
    if (job == null ||
        (job.status != TtsRenderJobStatus.failed &&
            job.status != TtsRenderJobStatus.cancelled)) {
      throw const CtlFailure.notFound('这本书没有失败 / 已取消的制作任务可以重试');
    }
    await deps.queue().retry(job.id);
    return <String, Object?>{
      'taskId': ttsStudioTaskId(bookKey, job),
      'key': _wire(bookKey),
      'job': ttsStudioJobJson(job),
    };
  }

  /// 长任务读数：任务 id 里的那一次任务还是这本书的最新任务才报它的进度；被新任务
  /// 取代 / 已删 → 按结束报（不拿后来的任务顶替）。
  Future<OpTaskStatus> taskStatus(String taskId) async {
    final int at = taskId.lastIndexOf('@');
    final LibraryCtlKey? key = at <= 0
        ? null
        : LibraryCtlKey.tryParse(taskId.substring(0, at));
    if (key == null) {
      return OpTaskStatus(
        terminal: true,
        summary: 'render task $taskId is not a studio task id',
      );
    }
    final String id = taskId.substring(at + 1);
    final TtsRenderJob? job = await _latest(key.id);
    if (job == null || job.id != id) {
      return OpTaskStatus(
        terminal: true,
        summary:
            'render job $id of ${key.wire} is no longer tracked (removed or '
            'replaced by a newer job)',
      );
    }
    final String? error = job.error;
    return OpTaskStatus(
      terminal: job.isTerminal,
      succeeded: job.status == TtsRenderJobStatus.done,
      summary:
          'render ${job.status.name} ${job.done}/${job.total}'
          '${error == null ? '' : ': $error'}'
          '${job.unvoiced > 0 ? ', ${job.unvoiced} lines unvoiced' : ''}',
      data: ttsStudioJobJson(job),
    );
  }
}
