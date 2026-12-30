import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart' show BookFormat, EpubBookRow;
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/tts/cast/cast_line_kind.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/cast/cast_voice_assignment.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_pause.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/media/audiobook/tts/cast/series_cast_resolver.dart';
import 'package:fushi/src/media/audiobook/tts/irodori_voice_packs.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_ai_editing.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_annotate_tasks.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_annotator.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_changes.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_unvoiced.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_voices.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_actions.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_text.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/models/app_model.dart'
    show preferencesRepositoryProvider;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/ctl_tts_support.dart'
    show
        TtsMutationResult,
        restoreCancelledTtsJob,
        ttsRenderJobJson,
        ttsSpeakerFromWire,
        ttsSpeakerWire;
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

/// 有声书制作台（小说 TTS 有声书）的操作实现（声明见
/// `packages/fushi_cli/lib/src/ops/specs/tts_studio_ops.dart`，[TtsStudioOps]）。
///
/// 每个实现走制作台页面背后的同一份非界面代码（`tts_studio_actions.dart`）：章节清单
/// [ttsStudioChapters]、默认声音 [ttsStudioDefaultPresetId]、声音判据 [ttsVoiceCheck]、
/// 沿用上次选项 [TtsStudioRenderOptions.forBook]、发起入口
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
/// - cast.annotate：先确认、每次表态同意发送正文；撤销 = 停下并把这次标注改过的条目退回去
///   （改动记录随任务留在进程内，重启后撤销报 superseded）；
/// - cast.voice.set / cast.line.set / cast.lines.set：条件撤销，凭据只记真正变了的条目
///   （`tts_cast_changes.dart`），之后又被改过的不覆盖。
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
    required this.castStore,
    required this.seriesStore,
    required this.annotateTasks,
    required this.aiAssigned,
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
      castStore: () => ttsCastStoreFor(context.appModel),
      seriesStore: () => seriesCastStoreFor(context.appModel),
      annotateTasks: () => ttsCastAnnotateTasksFor(context.appModel),
      aiAssigned: () => resolveTtsCastProvider(context.appModel) != null,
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

  /// 选角表与系列档案的存储（写入都走它们的串行读-改-写）。
  final TtsCastStore Function() castStore;
  final SeriesCastStore Function() seriesStore;

  /// 全应用的标注任务表（制作台页面同一张）。
  final TtsCastAnnotateTasks Function() annotateTasks;

  /// 指派了「有声书选角」（[AiFeature.audiobookCast]）的 AI 提供商。
  final bool Function() aiAssigned;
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
      undo: opCustomUndo(
        ownedFields: const <String>{'status'},
        payloadOf:
            (CtlCall call, Map<String, Object?> before, Object? result) =>
                <String, Object?>{
                  'key': result is Map ? result['key'] : null,
                  'id': result is Map && result['job'] is Map
                      ? (result['job']! as Map<Object?, Object?>)['id']
                      : null,
                },
        describe: (Map<String, Object?> p) => 'render job ${p['id']}',
        restore: ConditionalRestore(
          (Map<String, Object?> payload, Set<String> fields) =>
              restoreCancelledTtsJob(deps.queue(), payload, fields),
        ),
      ),
    ),
    TtsStudioOps.retry.bind(
      availability: books,
      availabilityFor: writes,
      handler: ctl.retry,
      taskStatus: ctl.taskStatus,
    ),
    TtsStudioOps.cast.bind(availability: books, handler: ctl.cast),
    TtsStudioOps.castLines.bind(availability: books, handler: ctl.castLines),
    TtsStudioOps.annotate.bind(
      availability: books,
      availabilityFor: writes,
      gates: <OpParam, OpGateRule>{
        TtsStudioOps.consentUpload: OpGateRule(
          refusal: () => const CtlFailure(
            400,
            'consent_required',
            '标注会把这些章的正文发给「有声书选角」指派的 AI 提供商（可能计费）：用户同意后'
                '带 consentUpload=true 再发起（CLI 加 --consent-upload）',
          ),
        ),
      },
      handler: ctl.annotate,
      taskStatus: ctl.annotateStatus,
      undo: opCustomUndo(
        ownedFields: kTtsCastAnnotateFields,
        affectedFields: opUndoFieldsWhen(
          (Map<String, Object?> p) => p['taskId'] is String,
          kTtsCastAnnotateFields,
        ),
        payloadOf:
            (CtlCall call, Map<String, Object?> before, Object? result) =>
                <String, Object?>{
                  'taskId': result is Map ? result['taskId'] : null,
                },
        describe: (Map<String, Object?> p) =>
            'speaker annotation ${p['taskId']}',
        restore: ConditionalRestore(ctl.revertAnnotate),
      ),
    ),
    TtsStudioOps.annotateCancel.bind(
      availability: books,
      availabilityFor: writes,
      handler: ctl.annotateCancel,
    ),
    TtsStudioOps.setVoice.bind(
      availability: books,
      availabilityFor: writes,
      handler: ctl.setVoice,
      undo: ctl.castEditUndo(const <String>{
        'voices',
        kTtsCastSeriesVoicesField,
      }),
    ),
    TtsStudioOps.setLine.bind(
      availability: books,
      availabilityFor: writes,
      handler: ctl.setLine,
      undo: ctl.castEditUndo(const <String>{'lines'}),
    ),
    TtsStudioOps.setLines.bind(
      availability: books,
      availabilityFor: writes,
      handler: ctl.setLines,
      undo: ctl.castEditUndo(const <String>{'lines'}),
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

/// 一次标注任务给调用方看的样子。
Map<String, Object?> ttsCastAnnotateTaskJson(
  TtsCastAnnotateTask task,
) => <String, Object?>{
  'taskId': ttsCastAnnotateTaskId(task),
  'status': task.status.name,
  if (task.phase != null) 'phase': task.phase,
  'done': task.done,
  'total': task.total,
  if (task.failure case final TtsCastAnnotateFailure f) ...<String, Object?>{
    'error': f.code,
    if (f.detail != null) 'detail': f.detail,
  },
};

/// 标注任务 id = `<条目键>@<开始时刻>`：同一本书之后再起的标注换了 id。任务只在进程内。
String ttsCastAnnotateTaskId(TtsCastAnnotateTask task) =>
    '${LibraryCtlKey(LibraryCtlStore.book, task.bookKey).wire}'
    '@${task.startedAt.microsecondsSinceEpoch}';

/// 选角表现在不能改 / 不能标注（[code] = [ttsCastEditBlocker] / [TtsCastEditBlocked]）。
CtlFailure _castBusyFailure(String code) =>
    CtlFailure(409, code, switch (code) {
      kTtsCastPackageBusyCode => '这本书正在导入 / 导出有声书包，等它结束',
      kTtsCastRenderQueuedCode =>
        '这本书的制作任务在排队，开始时会读到标了一半的选角表：先取消它（tts-studio cancel）或等它开始',
      _ => 'AI 正在标注这本书，等它结束或先取消（tts-studio annotate-cancel）',
    });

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
    final TtsExistingAudiobook existing = await deps.existingAudiobook(bookKey);
    final String? voice = ttsStudioDefaultPresetId(
      presets: presets,
      preferredPresetId: ttsStudioLastPresetId(last, existing),
      activePresetId: deps.activePresetId(),
    );
    final TtsStudioRenderOptions options = TtsStudioRenderOptions.forBook(
      last,
      existing,
    );
    int sentences = 0, chars = 0;
    for (final TtsStudioChapter c in book.chapters) {
      sentences += c.sentences;
      chars += c.chars;
    }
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
    final Set<int> selected = _sectionNumbers(args, TtsStudioOps.sections);
    if (selected.isNotEmpty) return selected;
    return ttsStudioDefaultSelection(
      sections: <int>[
        for (final TtsStudioChapter c in book.chapters) c.section,
      ],
      existing: existing,
    );
  }

  /// [param] 给的章编号；没给为空集，不是整数 400。
  static Set<int> _sectionNumbers(OpArgs args, OpParam param) {
    final List<String> raw = <String>[
      for (final String item in args.strings(param)) ...item.split(','),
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
    return selected;
  }

  static List<int> _sorted(Set<int> sections) => sections.toList()..sort();

  /// 给出的选项盖在上一次任务的选项上（与制作台打开时沿用上次选择同一规则）。
  TtsStudioRenderOptions _options(
    OpArgs args,
    TtsRenderJob? last,
    TtsExistingAudiobook existing,
  ) {
    final TtsStudioRenderOptions base = TtsStudioRenderOptions.forBook(
      last,
      existing,
    );
    final String? pause = args.text(TtsStudioOps.pause);
    final String? onRateLimit = args.text(TtsStudioOps.onRateLimit);
    return TtsStudioRenderOptions(
      opus: base.opus,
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
    final TtsExistingAudiobook existing = await deps.existingAudiobook(bookKey);
    final TtsVoicePreset? preset;
    if (voiceId != null) {
      preset = presets.where((TtsVoicePreset p) => p.id == voiceId).firstOrNull;
      if (preset == null) {
        throw CtlFailure.badRequest('没有声音「$voiceId」（见 tts-studio voices）');
      }
    } else {
      final String? id = ttsStudioDefaultPresetId(
        presets: presets,
        preferredPresetId: ttsStudioLastPresetId(last, existing),
        activePresetId: deps.activePresetId(),
      );
      preset = presets.where((TtsVoicePreset p) => p.id == id).firstOrNull;
      if (preset == null) {
        throw const CtlFailure.rejected('没有可用于制作的声音（先在朗读设置里添加一个）');
      }
    }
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
        options: _options(args, last, existing),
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
      'rejected' when e.detail == kTtsCastEditingCode => _castBusyFailure(
        kTtsCastEditingCode,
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

  Future<Object?> retry(OpArgs args) async {
    final String bookKey = await _bookKey(args);
    final TtsRenderJob? job = await _latest(bookKey);
    if (job == null ||
        (job.status != TtsRenderJobStatus.failed &&
            job.status != TtsRenderJobStatus.cancelled)) {
      throw const CtlFailure.notFound('这本书没有失败 / 已取消的制作任务可以重试');
    }
    try {
      await deps.queue().retry(job.id);
    } on TtsRenderRejected catch (e) {
      throw _startFailure(TtsStudioStartRejected('rejected', e.reason));
    }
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

  // ── 选角（多角色配音） ──

  /// 角色声音：现在用哪个、是本书设的还是从系列继承的（null = 制作时的默认声音）。
  static Map<String, Object?> _castVoiceJson(TtsCast cast, String speaker) {
    final String? voice = cast.voiceOf(speaker);
    return <String, Object?>{
      'voice': voice,
      if (voice != null)
        'voiceFrom': cast.voices.containsKey(speaker)
            ? 'book'
            : cast.voiceInherited(speaker)
            ? 'series'
            // 合声没单独配：跟里面第一个配了声音的人。
            : 'member',
    };
  }

  Map<String, Object?> _characterJson(TtsCast cast, String name, int lines) {
    final TtsCastCharacter? c = cast.roster[name];
    return <String, Object?>{
      'name': ttsSpeakerWire(name),
      if (c != null && c.aliases.isNotEmpty) 'aliases': c.aliases,
      'gender': ?c?.gender,
      'age': ?c?.age,
      'description': ?c?.description,
      'lines': lines,
      ..._castVoiceJson(cast, name),
    };
  }

  Future<Object?> cast(OpArgs args) async {
    final String bookKey = await _bookKey(args);
    final TtsStudioBook book = await _book(bookKey);
    final TtsCastBundle bundle = await deps.castBundle(bookKey);
    final TtsCast cast = bundle.cast;
    final List<({String speaker, int count})> speakers = cast.speakers();
    final TtsCastAnnotateTask? task = deps.annotateTasks().taskFor(bookKey);
    return <String, Object?>{
      'key': _wire(bookKey),
      'title': book.title,
      'series': bundle.series?.title,
      'aiAssigned': deps.aiAssigned(),
      'annotatedSections': <int>[
        for (final TtsStudioChapter c in book.chapters)
          if (cast.annotatedSections.contains(c.section)) c.section,
      ],
      'pendingSections': <int>[
        for (final TtsStudioChapter c in book.chapters)
          if (!cast.annotatedSections.contains(c.section)) c.section,
      ],
      'review': cast.reviewCount,
      'narrator': _castVoiceJson(cast, kTtsNarrator),
      'unknown': <String, Object?>{
        'lines': ttsCastUnknownCount(speakers),
        ..._castVoiceJson(cast, kTtsUnknown),
      },
      'characters': <Map<String, Object?>>[
        for (final ({String speaker, int count}) s in ttsCastCharacterRows(
          cast,
          speakers,
        ))
          _characterJson(cast, s.speaker, s.count),
      ],
      'annotate': task == null ? null : ttsCastAnnotateTaskJson(task),
    };
  }

  Map<String, Object?> _castLineJson(TtsCast cast, TtsPlanSentence s) {
    final String lineId = ttsLineKey(s.section, s.matchStart);
    final TtsCastLine? line = cast.lines[lineId];
    return <String, Object?>{
      'lineId': lineId,
      'text': s.text,
      'speaker': ttsSpeakerWire(line?.speaker ?? kTtsNarrator),
      if (line != null) ...<String, Object?>{
        'source': line.source.name,
        'confidence': ?line.confidence,
        'evidence': ?line.evidence?.name,
        'review': line.needsReview,
        'voice': ?line.voice,
        'emotion': ?line.emotion?.wire,
        'tone': ?line.tone,
      },
    };
  }

  Future<Object?> castLines(OpArgs args) async {
    final String bookKey = await _bookKey(args);
    final TtsStudioBook book = await _book(bookKey);
    final TtsCastBundle bundle = await deps.castBundle(bookKey);
    final TtsCast cast = bundle.cast;
    final int? section = args.integer(TtsStudioOps.castSection);
    if (section != null &&
        !book.chapters.any((TtsStudioChapter c) => c.section == section)) {
      throw CtlFailure.badRequest('没有第 $section 章（章编号见 tts-studio book）');
    }
    final String? wanted = args.text(TtsStudioOps.castSpeaker);
    final String? speaker = wanted == null
        ? null
        : _speaker(bundle, wanted) ??
              (throw CtlFailure.notFound('选角表里没有「$wanted」（见 tts-studio cast）'));
    final bool review = args.boolean(TtsStudioOps.castReview) ?? false;
    // 点名看旁白 / 要求全列时不按「像不像台词」筛。
    final bool all =
        !review &&
        ((args.boolean(TtsStudioOps.castAll) ?? false) ||
            speaker == kTtsNarrator);
    final List<TtsPlanSentence> lines = <TtsPlanSentence>[
      for (final TtsPlanSentence s in book.plan.sentences)
        if ((section == null || s.section == section) &&
            (speaker == null ||
                cast.speakerOf(s.section, s.matchStart) == speaker) &&
            (all || ttsCastIsReviewLine(cast, s, reviewOnly: review)))
          s,
    ];
    final int start = (args.integer(TtsStudioOps.castOffset) ?? 0).clamp(
      0,
      lines.length,
    );
    final int limit =
        (args.integer(TtsStudioOps.castLimit) ??
                TtsStudioOps.castLinesDefaultLimit)
            .clamp(1, TtsStudioOps.castLinesMaxLimit);
    final int end = (start + limit).clamp(0, lines.length);
    return <String, Object?>{
      'key': _wire(bookKey),
      'total': lines.length,
      'offset': start,
      'lines': <Map<String, Object?>>[
        for (final TtsPlanSentence s in lines.sublist(start, end))
          _castLineJson(cast, s),
      ],
      'nextOffset': end < lines.length ? end : null,
    };
  }

  /// 线上的说话人名 → 选角表里的规范名：旁白 / 不明、角色表里的名字或别名、只在台词上
  /// 出现过的名字、系列里记住的人。都不是 = null。
  static String? _speaker(TtsCastBundle bundle, String wire) {
    final String name = ttsSpeakerFromWire(wire.trim());
    if (name == kTtsNarrator || name == kTtsUnknown) return name;
    final TtsCast cast = bundle.cast;
    if (cast.lines.values.any((TtsCastLine l) => l.speaker == name)) {
      return name;
    }
    return canonicalCastName(cast.roster, name) ??
        canonicalCastName(
          bundle.series?.roster ?? const <String, TtsCastCharacter>{},
          name,
        );
  }

  Future<Object?> annotate(OpArgs args) async {
    final String bookKey = await _bookKey(args);
    if (!deps.aiAssigned()) {
      throw const CtlFailure(
        422,
        'no_ai_provider',
        '没有指派「有声书选角」的 AI 提供商（设置 › AI 里指派）',
      );
    }
    final TtsStudioBook book = await _book(bookKey);
    await deps.queue().load();
    final Set<int> known = <int>{
      for (final TtsStudioChapter c in book.chapters) c.section,
    };
    if (known.isEmpty) {
      throw const CtlFailure(422, 'empty_book', '这本书没有可朗读的正文');
    }
    final Set<int> selected = _sectionNumbers(
      args,
      TtsStudioOps.annotateSections,
    );
    final Set<int> stray = selected.difference(known);
    if (stray.isNotEmpty) {
      throw CtlFailure(
        400,
        'unknown_chapters',
        '这些章没有可朗读的正文（${_sorted(stray).join(',')}）（章编号见 tts-studio book）',
      );
    }
    final bool again = args.boolean(TtsStudioOps.annotateAgain) ?? false;
    final Set<int> done = (await deps.castBundle(
      bookKey,
    )).cast.annotatedSections;
    final Set<int> todo = <int>{
      for (final int s in selected.isEmpty ? known : selected)
        if (again || !done.contains(s)) s,
    };
    if (todo.isEmpty) {
      throw const CtlFailure(
        422,
        'already_annotated',
        '这些章都标注过了；要重新标注加 again=true（CLI 加 --again）',
      );
    }
    final TtsCastAnnotateTask task;
    try {
      task = deps.annotateTasks().start(
        TtsCastAnnotateRequest(
          bookKey: bookKey,
          plan: book.plan,
          sections: todo,
          again: again,
        ),
      );
    } on TtsCastEditBlocked catch (e) {
      throw _castBusyFailure(e.code);
    }
    return <String, Object?>{
      'taskId': ttsCastAnnotateTaskId(task),
      'key': _wire(bookKey),
      'sections': _sorted(todo),
      'annotate': ttsCastAnnotateTaskJson(task),
    };
  }

  Future<Object?> annotateCancel(OpArgs args) async {
    final String bookKey = await _bookKey(args);
    final TtsCastAnnotateTasks tasks = deps.annotateTasks();
    final TtsCastAnnotateTask? task = tasks.runningFor(bookKey);
    if (task == null) throw const CtlFailure.notFound('这本书没有正在跑的标注');
    tasks.cancel(bookKey);
    return <String, Object?>{
      'key': _wire(bookKey),
      'annotate': ttsCastAnnotateTaskJson(task),
    };
  }

  /// [taskId] 指的那一次标注；已被后来的取代 / 应用重启过为 null。
  TtsCastAnnotateTask? _annotateTask(String taskId) {
    final int at = taskId.lastIndexOf('@');
    final LibraryCtlKey? key = at <= 0
        ? null
        : LibraryCtlKey.tryParse(taskId.substring(0, at));
    if (key == null) return null;
    final TtsCastAnnotateTask? task = deps.annotateTasks().taskFor(key.id);
    return task != null && ttsCastAnnotateTaskId(task) == taskId ? task : null;
  }

  Future<OpTaskStatus> annotateStatus(String taskId) async {
    final TtsCastAnnotateTask? task = _annotateTask(taskId);
    if (task == null) {
      return OpTaskStatus(
        terminal: true,
        summary:
            'annotation $taskId is no longer tracked (replaced by a newer one, '
            'or the app restarted)',
      );
    }
    return OpTaskStatus(
      terminal: !task.isRunning,
      succeeded: task.status == TtsCastAnnotateStatus.completed,
      summary:
          'annotation ${task.status.name} ${task.phase ?? ''} '
          '${task.done}/${task.total}'
          '${task.failure == null ? '' : ': ${task.failure!.code}'}',
      data: ttsCastAnnotateTaskJson(task),
    );
  }

  /// 撤销标注：还在跑就先停下等它收尾，再把它改过的条目退回去。
  Future<OpUndoOutcome> revertAnnotate(
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final TtsCastAnnotateTask? task = _annotateTask('${payload['taskId']}');
    if (task == null) {
      return const OpUndoOutcome.superseded('这次标注已被后来的取代，或应用重启过');
    }
    if (task.isRunning) {
      deps.annotateTasks().cancel(task.bookKey);
      await task.finished;
    }
    final OpUndoOutcome outcome = await _revertCast(
      task.bookKey,
      null,
      task.changes,
      fields,
    );
    if (outcome.status == OpUndoStatus.done) task.clearChanges();
    return outcome;
  }

  /// 改选角表（和所属系列的声音）：两份档案的写锁按「系列 → 本书」嵌套拿，前后态都在锁内
  /// 取。[edit] 收到的系列档案在 [seriesKey] 为空时是 null。
  Future<List<TtsCastChange>> _editCast(
    String bookKey,
    String? seriesKey,
    void Function(TtsCast cast, SeriesCastProfile? series) edit,
  ) async {
    List<TtsCastChange> changes = const <TtsCastChange>[];
    Future<void> onBook(SeriesCastProfile? series) =>
        deps.castStore().update(bookKey, (TtsCast cast) {
          _requireCastFree(bookKey);
          changes = recordTtsCastChanges(
            cast,
            (TtsCast cast) => edit(cast, series),
          );
        });
    if (seriesKey == null) {
      await onBook(null);
      return changes;
    }
    await deps.seriesStore().update(seriesKey, (
      SeriesCastProfile series,
    ) async {
      final SeriesCastProfile draft = SeriesCastProfile(
        seriesKey: seriesKey,
        voices: series.voices.copy(),
      );
      await onBook(draft);
      changes = <TtsCastChange>[
        ...changes,
        ...recordTtsSeriesVoiceChanges(
          series.voices,
          (CastVoiceAssignment v) => v.assignFrom(draft.voices),
        ),
      ];
    });
    return changes;
  }

  static void _requireCastFree(String bookKey) {
    if (ttsCastEditBlocker(bookKey) case final String code) {
      throw _castBusyFailure(code);
    }
  }

  Future<OpUndoOutcome> _revertCast(
    String bookKey,
    String? seriesKey,
    List<TtsCastChange> changes,
    Set<String> fields,
  ) async {
    if (changes.any((TtsCastChange c) => !fields.contains(c.field))) {
      return const OpUndoOutcome.superseded('凭据里有这个操作不拥有的字段');
    }
    Future<void> onBook() => deps.castStore().update(bookKey, (TtsCast cast) {
      _requireCastFree(bookKey);
      if (!revertTtsCastChanges(cast, changes)) throw const _CastSuperseded();
    });
    try {
      if (seriesKey == null) {
        await onBook();
      } else {
        await deps.seriesStore().update(seriesKey, (
          SeriesCastProfile series,
        ) async {
          if (!revertTtsSeriesVoiceChanges(series.voices, changes)) {
            throw const _CastSuperseded();
          }
          await onBook();
        });
      }
    } on _CastSuperseded {
      return const OpUndoOutcome.superseded('选角表之后又被改过，没有覆盖');
    }
    notifyTtsCastExternalEdit(bookKey);
    return const OpUndoOutcome.done();
  }

  static List<TtsCastChange> _changesOf(Map<String, Object?> payload) =>
      <TtsCastChange>[
        if (payload['changes'] case final List<Object?> list)
          for (final Object? raw in list) ?TtsCastChange.fromJson(raw),
      ];

  /// 改声音 / 改一句说话人的撤销：凭据 = 那次写入真正改了的条目。
  OpUndo castEditUndo(Set<String> owned) => opCustomUndo(
    ownedFields: owned,
    affectedFields: (Map<String, Object?> payload) => <String>{
      for (final TtsCastChange c in _changesOf(payload)) c.field,
    },
    payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
        (result! as TtsMutationResult).undoPayload,
    describe: (Map<String, Object?> p) => 'cast of ${_wire('${p['bookKey']}')}',
    restore: ConditionalRestore((
      Map<String, Object?> payload,
      Set<String> fields,
    ) async {
      final Object? bookKey = payload['bookKey'];
      if (bookKey is! String) {
        return const OpUndoOutcome.superseded('凭据里没有书');
      }
      return _revertCast(
        bookKey,
        payload['seriesKey'] as String?,
        _changesOf(payload),
        fields,
      );
    }),
  );

  static Map<String, Object?> _editPayload(
    String bookKey,
    String? seriesKey,
    List<TtsCastChange> changes,
  ) => <String, Object?>{
    'bookKey': bookKey,
    'seriesKey': ?seriesKey,
    'changes': <Object?>[for (final TtsCastChange c in changes) c.toJson()],
  };

  Future<Object?> setVoice(OpArgs args) async {
    final String bookKey = await _bookKey(args);
    final TtsCastBundle bundle = await deps.castBundle(bookKey);
    final String wanted = args.requiredText(TtsStudioOps.character);
    final String? speaker = _speaker(bundle, wanted);
    if (speaker == null) {
      throw CtlFailure.notFound('选角表里没有「$wanted」（见 tts-studio cast）');
    }
    final String voiceId = args.rawText(TtsStudioOps.castVoice)!.trim();
    if (voiceId.isNotEmpty &&
        !deps.presets().any((TtsVoicePreset p) => p.id == voiceId)) {
      throw CtlFailure.badRequest('没有声音「$voiceId」（见 tts-studio voices）');
    }
    final String? scopeName = args.text(TtsStudioOps.scope);
    final String? seriesKey = bundle.series?.seriesKey;
    if (scopeName == TtsVoiceScope.series.name && seriesKey == null) {
      throw const CtlFailure.rejected('这本书不属于任何系列，只能 scope=book');
    }
    // 不给 = 与制作台同一默认：有系列写系列，没有写本书。
    final TtsVoiceScope scope = scopeName != null
        ? TtsVoiceScope.values.byName(scopeName)
        : seriesKey == null
        ? TtsVoiceScope.book
        : TtsVoiceScope.series;
    final String? target = scope == TtsVoiceScope.series ? seriesKey : null;
    final List<TtsCastChange> changes = await _editCast(
      bookKey,
      target,
      (TtsCast cast, SeriesCastProfile? series) => setTtsCastVoice(
        cast: cast,
        series: series,
        speaker: speaker,
        presetId: voiceId.isEmpty ? null : voiceId,
        scope: scope,
      ),
    );
    notifyTtsCastExternalEdit(bookKey);
    final TtsCast after = (await deps.castBundle(bookKey)).cast;
    return TtsMutationResult(<String, Object?>{
      'key': _wire(bookKey),
      'scope': scope.name,
      'character': <String, Object?>{
        'name': ttsSpeakerWire(speaker),
        ..._castVoiceJson(after, speaker),
      },
    }, _editPayload(bookKey, target, changes));
  }

  Future<Object?> setLine(OpArgs args) async {
    final String bookKey = await _bookKey(args);
    final String speaker = args.requiredText(TtsStudioOps.speaker);
    final ({
      List<TtsPlanSentence> lines,
      TtsCast cast,
      List<TtsCastChange> changes,
    })
    r = await _setSpeakers(
      bookKey,
      <String, String>{args.requiredText(TtsStudioOps.line): speaker},
      <String>{if (args.boolean(TtsStudioOps.newCharacter) ?? false) speaker},
      const <String, CastEmotion?>{},
      newCharacterHint: 'newCharacter=true（CLI 加 --new-character）',
    );
    return TtsMutationResult(<String, Object?>{
      'key': _wire(bookKey),
      'line': _castLineJson(r.cast, r.lines.single),
    }, _editPayload(bookKey, null, r.changes));
  }

  Future<Object?> setLines(OpArgs args) async {
    final String bookKey = await _bookKey(args);
    final Map<String, String> wanted = <String, String>{};
    final Map<String, CastEmotion?> emotions = <String, CastEmotion?>{};
    for (final Map<String, Object?> item in args.objects(
      TtsStudioOps.assignments,
    )!) {
      final Object? line = item['line'];
      final Object? speaker = item['speaker'];
      if (line is! String ||
          line.trim().isEmpty ||
          speaker is! String ||
          speaker.trim().isEmpty) {
        throw const CtlFailure.badRequest(
          'lines 的每一项都要有非空的 line（行 id）与 speaker（角色名）',
        );
      }
      if (wanted.containsKey(line.trim())) {
        throw CtlFailure.badRequest('同一句给了两次：${line.trim()}');
      }
      wanted[line.trim()] = speaker.trim();
      if (item.containsKey('emotion')) {
        emotions[line.trim()] = _emotion(item['emotion']);
      }
    }
    if (wanted.isEmpty) throw const CtlFailure.badRequest('lines 是空的');
    final ({
      List<TtsPlanSentence> lines,
      TtsCast cast,
      List<TtsCastChange> changes,
    })
    r = await _setSpeakers(
      bookKey,
      wanted,
      args.strings(TtsStudioOps.newCharacters).toSet(),
      emotions,
      newCharacterHint: 'newCharacters 里列出（CLI 用 --new-character）',
    );
    return TtsMutationResult(<String, Object?>{
      'key': _wire(bookKey),
      'set': r.lines.length,
      'changed': r.changes.length,
      'review': r.cast.reviewCount,
    }, _editPayload(bookKey, null, r.changes));
  }

  /// 线上的情绪（与漫画有声同一词表 [kTtsMangaLineEmotions]）：none / null = 清掉；不在词表里
  /// 的拒绝。
  static CastEmotion? _emotion(Object? raw) {
    final Object? wire = raw is String ? raw.trim() : raw;
    if (wire == null || wire == 'none') return null;
    return CastEmotion.parse(wire) ??
        (throw CtlFailure.badRequest(
          '没有情绪「$wire」，可用：${kTtsMangaLineEmotions.join(' / ')}（none = 清掉）',
        ));
  }

  /// 把 [wanted]（行 id → 说话人）写进选角表；有一条认不出就整批不写。[added] 是允许新增的
  /// 角色名，[emotions] 是连同改情绪的行（null = 清掉），不在里面的行情绪不动。
  Future<
    ({List<TtsPlanSentence> lines, TtsCast cast, List<TtsCastChange> changes})
  >
  _setSpeakers(
    String bookKey,
    Map<String, String> wanted,
    Set<String> added,
    Map<String, CastEmotion?> emotions, {
    required String newCharacterHint,
  }) async {
    final TtsStudioBook book = await _book(bookKey);
    final Map<String, TtsPlanSentence> byId = <String, TtsPlanSentence>{
      for (final TtsPlanSentence s in book.plan.sentences)
        if (wanted.containsKey(ttsLineKey(s.section, s.matchStart)))
          ttsLineKey(s.section, s.matchStart): s,
    };
    final List<String> missing = <String>[
      for (final String id in wanted.keys)
        if (!byId.containsKey(id)) id,
    ];
    if (missing.isNotEmpty) {
      throw CtlFailure.notFound(
        '没有这些句子：${_some(missing)}（行 id 见 tts-studio cast-lines）',
      );
    }
    final TtsCastBundle bundle = await deps.castBundle(bookKey);
    final Map<String, String?> speakers = <String, String?>{
      for (final String name in wanted.values.toSet())
        name: _speaker(bundle, name) ?? (added.contains(name) ? name : null),
    };
    final List<String> strangers = <String>[
      for (final MapEntry<String, String?> e in speakers.entries)
        if (e.value == null) e.key,
    ];
    if (strangers.isNotEmpty) {
      throw CtlFailure.badRequest(
        '选角表里没有：${_some(strangers)}（见 tts-studio cast）；确实是新角色就在 '
        '$newCharacterHint',
      );
    }
    final List<TtsCastChange> changes = await _editCast(bookKey, null, (
      TtsCast cast,
      SeriesCastProfile? _,
    ) {
      byId.forEach((String id, TtsPlanSentence s) {
        cast.setUserSpeaker(s.section, s.matchStart, speakers[wanted[id]]!);
        if (emotions.containsKey(id)) {
          cast.setUserEmotion(s.section, s.matchStart, emotions[id]);
        }
      });
    });
    notifyTtsCastExternalEdit(bookKey);
    return (
      lines: byId.values.toList(),
      cast: (await deps.castBundle(bookKey)).cast,
      changes: changes,
    );
  }

  /// 报错里最多点名几个，其余只报数。
  static String _some(List<String> items) => items.length <= 10
      ? items.join('、')
      : '${items.take(10).join('、')} 等 ${items.length} 个';
}

/// 条件还原时发现之后又被改过：从写锁里退出来、不存盘。
class _CastSuperseded implements Exception {
  const _CastSuperseded();
}
