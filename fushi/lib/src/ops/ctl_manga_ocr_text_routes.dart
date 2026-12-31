/// 漫画识别文字的逐块读取与修订（声明见 `packages/fushi_cli/lib/src/ops/specs/
/// manga_ocr_text_ops.dart`，[MangaOcrTextOps]；CLI `ocr blocks` / `ocr set-blocks`）。
///
/// 校验与落块在引擎 [editMangaPageTexts]（与大模型重读同一套），落盘、互斥与下游状态在
/// [rewriteMangaPageTexts]；这里只做进出线 JSON 与撤销。
library;

import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/private_fingerprint.dart';
import 'package:fushi_engine/media/manga/manga_json_document.dart'
    show mangaPageRevision, mangaPageSignature;
import 'package:fushi_engine/media/manga/manga_storage.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_block_text_edit.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render_plan.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/manga/audio/manga_audio_render_service.dart'
    show MangaAudioVolume, loadMangaAudioVolume;
import 'package:fushi/src/media/manga/audio/manga_audio_stores.dart'
    show mangaAudioEditTarget;
import 'package:fushi/src/media/manga/library/manga_block_text_store.dart';
import 'package:fushi/src/media/manga/library/manga_ocr_status.dart'
    show mangaOcrUnitTargets;
import 'package:fushi/src/media/manga/manga_json_writeback.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/ocr/manga_auto_ocr.dart'
    show MangaOcrTarget;
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/ctl_manga_annotation_routes.dart'
    show mangaBlockBoxJson, requireMangaPageRevision;
import 'package:fushi/src/ops/ctl_library_lookup.dart';
import 'package:fushi/src/ops/ctl_online_support.dart' show parseCtlIndexRanges;
import 'package:fushi/src/ops/ctl_tts_support.dart'
    show TtsMutationResult, ttsMangaLineJson, ttsMangaPageIndex;
import 'package:fushi/src/ops/op_context.dart';

/// 撤销拥有的内容：被改的那几页。
const Set<String> _fields = <String>{'pages'};

List<FushiOp> buildMangaOcrTextOps(OpContext context) {
  final _MangaOcrTextHandlers h = _MangaOcrTextHandlers(context);
  final OpGate manga = context.gates.module(
    LibraryCtlKind.manga.module,
    '漫画模块已在设置里关闭',
  );
  return <FushiOp>[
    MangaOcrTextOps.get.bind(handler: h.get, availability: manga),
    MangaOcrTextOps.set.bind(
      handler: h.set,
      availability: manga,
      availabilityFor: context.gates.writesUnless(isDryRunCall),
      undo: opCustomUndo(
        ownedFields: _fields,
        affectedFields: opUndoFieldsWhen(
          (Map<String, Object?> payload) =>
              (payload['pages'] as List<Object?>? ?? const <Object?>[])
                  .isNotEmpty,
          _fields,
        ),
        payloadOf: (CtlCall call, Map<String, Object?> _, Object? result) =>
            (result! as TtsMutationResult).undoPayload,
        describe: (Map<String, Object?> payload) =>
            LibraryCtlKey(LibraryCtlStore.book, '${payload['bookKey']}').wire,
        restore: ConditionalRestore(h.restore),
      ),
    ),
  ];
}

class _MangaOcrTextHandlers {
  _MangaOcrTextHandlers(this._context);

  final OpContext _context;

  FushiDatabase get _db => _context.appModel.database;
  MangaOcrJobRegistry get _registry =>
      _context.ref.read(mangaOcrJobRegistryProvider);

  /// 键 + 章号 → 那一份识别结果。本地卷就是整卷；在线作品要给第几章，且已下载。
  Future<({EpubBookRow row, MangaOcrTarget target, bool local})> _target(
    String raw,
    int? chapter,
  ) async {
    final LibraryCtlKey? key = LibraryCtlKey.tryParse(raw);
    if (key == null || key.store != LibraryCtlStore.book) {
      throw CtlFailure.badRequest('漫画条目键应为 book:<bookKey>，收到「$raw」');
    }
    final EpubBookRow row = await CtlLibraryLookup(_db).requireBook(key.id);
    if (row.format != BookFormat.manga.dbValue) {
      throw CtlFailure.rejected('${key.wire} 不是漫画');
    }
    final bool local = _isLocal(row);
    final List<MangaOcrTarget> units = mangaOcrUnitTargets(row);
    if (local) return (row: row, target: units.single, local: true);
    if (chapter == null) {
      throw CtlFailure.badRequest(
        '${key.wire} 是在线作品，要给 chapter（第几章，1..${units.length}）',
      );
    }
    if (chapter > units.length) {
      throw CtlFailure.badRequest('chapter 应为 1..${units.length}，收到 $chapter');
    }
    return (row: row, target: units[chapter - 1], local: false);
  }

  static bool _isLocal(EpubBookRow row) =>
      OnlineMangaLibraryEntry.tryParse(row.sourceMetadata) == null;

  Future<MokuroPayload> _read(MangaOcrTarget target, bool local) async {
    if (!await File(target.mangaJsonPath).exists()) {
      throw CtlFailure.notFound(
        local ? '「${target.title}」没有识别结果' : '「${target.title}」还没下载',
      );
    }
    try {
      return await readMangaJsonInBackground(target.mangaJsonPath);
    } on FormatException {
      throw CtlFailure.rejected('「${target.title}」的识别结果读不出来');
    }
  }

  Future<Object?> get(OpArgs args) async {
    final int limit =
        args.integer(MangaOcrTextOps.limit) ?? MangaOcrTextOps.defaultLimit;
    if (limit > MangaOcrTextOps.maxLimit) {
      throw const CtlFailure.badRequest('limit 最多 ${MangaOcrTextOps.maxLimit}');
    }
    final int? chapter = args.integer(MangaOcrTextOps.chapter);
    final (:EpubBookRow row, :MangaOcrTarget target, :bool local) =
        await _target(args.requiredText(MangaOcrTextOps.key), chapter);
    final MokuroPayload payload = await _read(target, local);
    final List<int> wanted = parseCtlIndexRanges(
      args.text(MangaOcrTextOps.pages),
      payload.images.length,
    );
    final String images = MangaStorage.imagesDirectory(target.directory).path;
    final SettingMap settings = await SettingMap.load();
    final PrivateFingerprint fingerprint = await PrivateFingerprint.load();
    return <String, Object?>{
      'key': LibraryCtlKey(LibraryCtlStore.book, row.bookKey).wire,
      'title': settings.mask(target.title),
      if (!local) 'chapter': chapter,
      'pageCount': payload.images.length,
      'recognizing': _registry.isRecognizing(row.bookKey, target.directory),
      'pages': <Object?>[
        for (final int page in wanted.take(limit))
          _pageJson(page, payload.images[page], images, settings, fingerprint),
      ],
      'remaining': <int>[for (final int page in wanted.skip(limit)) page + 1],
    };
  }

  /// 给出去的修订号：页内容含换词表遮住的字，所以用本机密钥算。
  static String _revision(MokuroImage image, PrivateFingerprint fingerprint) =>
      fingerprint.of(mangaPageRevision(image));

  static Map<String, Object?> _pageJson(
    int page,
    MokuroImage image,
    String imagesRoot,
    SettingMap settings,
    PrivateFingerprint fingerprint,
  ) => <String, Object?>{
    'page': page + 1,
    'revision': _revision(image, fingerprint),
    // 有遮住的词就只给文字：图上印着原词（大模型重读同样只发文字）。
    if (mangaPageHasMaskedText(image, settings))
      'textOnly': true
    else
      'image': MangaStorage.resolvePageFilePath(
        imagesRoot,
        MangaStorage.pageRelativePath(image.url),
      ),
    'width': image.size.width,
    'height': image.size.height,
    'blocks': <Object?>[
      for (int i = 0; i < image.blocks.length; i++)
        <String, Object?>{
          'index': i,
          'box': mangaBlockBoxJson(image.blocks[i]),
          'vertical': image.blocks[i].isVertical,
          'text': maskedMangaBlockText(image.blocks[i], settings),
          'confidence': ?image.blocks[i].confidence,
          if (image.blocks[i].aiRecognized) 'aiRecognized': true,
          if (image.blocks[i].pdfTextLayer) 'pdfTextLayer': true,
        },
    ],
  };

  Future<Object?> set(OpArgs args) async {
    final bool dryRun = args.boolean(MangaOcrTextOps.dryRun) ?? false;
    final int? chapter = args.integer(MangaOcrTextOps.chapter);
    final (:EpubBookRow row, :MangaOcrTarget target, :bool local) =
        await _target(args.requiredText(MangaOcrTextOps.key), chapter);
    if (_registry.isRecognizing(row.bookKey, target.directory)) {
      throw _recognizing();
    }
    final MokuroPayload payload = await _read(target, local);
    final SettingMap settings = await SettingMap.load();
    final PrivateFingerprint fingerprint = await PrivateFingerprint.load();
    final Map<int, MangaPageTextEdit> edits = _edits(
      payload,
      settings,
      fingerprint,
      args.objects(MangaOcrTextOps.editPages) ?? const <Map<String, Object?>>[],
    );
    final List<int> changed = <int>[
      for (final MapEntry<int, MangaPageTextEdit> e in edits.entries)
        if (e.value.changed.isNotEmpty) e.key,
    ];
    final Map<String, Object?> audio = local && changed.isNotEmpty
        ? await _affectedAudio(row.bookKey, payload, edits)
        : const <String, Object?>{};
    if (!dryRun && changed.isNotEmpty) {
      await _write(row.bookKey, target, local, <MangaPageTextRewrite>[
        for (final int page in changed)
          (
            page: page,
            revision: mangaPageRevision(payload.images[page]),
            next: mangaPageSignature(edits[page]!.page),
          ),
      ]);
    }
    return TtsMutationResult(
      <String, Object?>{
        'key': LibraryCtlKey(LibraryCtlStore.book, row.bookKey).wire,
        'dryRun': dryRun,
        'changed': edits.values.fold<int>(
          0,
          (int n, MangaPageTextEdit e) => n + e.changed.length,
        ),
        'pages': <Object?>[
          for (final MapEntry<int, MangaPageTextEdit> e in edits.entries)
            _editJson(e.key, e.value, fingerprint),
        ],
        ...settings.maskJson(audio)! as Map<String, Object?>,
      },
      <String, Object?>{
        'bookKey': row.bookKey,
        'unit': p.basename(target.directory),
        'pages': <Object?>[
          if (!dryRun)
            for (final int page in changed)
              <String, Object?>{
                'page': page,
                'before': mangaPageSignature(payload.images[page]),
                'after': mangaPageRevision(edits[page]!.page),
              },
        ],
      },
    );
  }

  Map<int, MangaPageTextEdit> _edits(
    MokuroPayload payload,
    SettingMap settings,
    PrivateFingerprint fingerprint,
    List<Map<String, Object?>> pages,
  ) {
    if (pages.isEmpty || pages.length > MangaOcrTextOps.maxEditPages) {
      throw const CtlFailure.badRequest(
        'pages 应为 1..${MangaOcrTextOps.maxEditPages} 页',
      );
    }
    final Map<int, MangaPageTextEdit> edits = <int, MangaPageTextEdit>{};
    for (final Map<String, Object?> entry in pages) {
      final int page = ttsMangaPageIndex(entry['page'], payload.images.length);
      if (edits.containsKey(page)) {
        throw CtlFailure.badRequest('第 ${page + 1} 页交了不止一次');
      }
      requireMangaPageRevision(
        page,
        entry['revision'],
        now: _revision(payload.images[page], fingerprint),
        what: '识别内容',
      );
      final Object? blocks = entry['blocks'];
      if (blocks is! List || blocks.any((Object? b) => b is! Map)) {
        throw CtlFailure.badRequest(
          '第 ${page + 1} 页的 blocks 应为 [{"index", "text"}]',
        );
      }
      edits[page] =
          editMangaPageTexts(payload.images[page], <MangaBlockTextInput>[
            for (final Object? b in blocks)
              (index: (b! as Map)['index'], text: (b as Map)['text']),
          ], settings: settings);
    }
    return edits;
  }

  static Map<String, Object?> _editJson(
    int page,
    MangaPageTextEdit edit,
    PrivateFingerprint fingerprint,
  ) => <String, Object?>{
    'page': page + 1,
    'revision': _revision(edit.page, fingerprint),
    'changed': <Object?>[
      for (final MangaBlockTextChange c in edit.changed)
        <String, Object?>{
          'index': c.index,
          'before': c.before,
          'after': c.after,
        },
    ],
    'unchanged': edit.unchanged,
    'rejected': <Object?>[
      for (final MangaBlockTextReject r in edit.rejected)
        <String, Object?>{
          'index': r.index,
          'text': r.text,
          'reason': r.reason.name,
        },
    ],
  };

  /// 改字牵动的演出稿与成品：已生成的音频念的还是旧字的句子（要重新生成），以及演出稿里
  /// 另有修正文字、不会跟着这次改动走的句子。
  Future<Map<String, Object?>> _affectedAudio(
    String bookKey,
    MokuroPayload payload,
    Map<int, MangaPageTextEdit> edits,
  ) async {
    final MangaAudioVolume? volume = await loadMangaAudioVolume(
      _context.appModel,
      bookKey,
    );
    if (volume == null || volume.script.lines.isEmpty) {
      return const <String, Object?>{};
    }
    bool touches(int page, Iterable<int> blocks) =>
        edits[page]?.changed.any(
          (MangaBlockTextChange c) => blocks.contains(c.index),
        ) ??
        false;
    final MangaRenderManifest? manifest = await MangaRenderManifest.load(
      (await mangaAudioEditTarget(_context.appModel, bookKey)).manifestFile,
    );
    final List<MangaSpokenTextChange> outdated = manifest == null
        ? const <MangaSpokenTextChange>[]
        : <MangaSpokenTextChange>[
            for (final MangaSpokenTextChange c in mangaSpokenTextChanges(
              script: volume.script,
              pageBlocks: <List<MokuroBlock>>[
                for (int i = 0; i < payload.images.length; i++)
                  (edits[i]?.page ?? payload.images[i]).blocks,
              ],
              manifest: manifest,
            ))
              if (touches(c.rendered.page, c.rendered.blocks)) c,
          ];
    final List<MangaScriptLine> overridden = <MangaScriptLine>[
      for (final MangaScriptLine line in volume.script.lines)
        if (touches(
          line.page,
          line.say != null ? line.blocks : line.textFixes.keys,
        ))
          line,
    ];
    return <String, Object?>{
      if (outdated.isNotEmpty)
        'outdatedAudio': <Object?>[
          for (final MangaSpokenTextChange c in outdated)
            <String, Object?>{
              'line': c.rendered.lineId,
              'page': c.rendered.page + 1,
              'spoken': c.rendered.spokenText,
              'text': c.spoken,
            },
        ],
      if (overridden.isNotEmpty)
        'overriddenInScript': <Object?>[
          for (final MangaScriptLine line in overridden)
            ttsMangaLineJson(volume, line),
        ],
    };
  }

  Future<void> _write(
    String bookKey,
    MangaOcrTarget target,
    bool local,
    List<MangaPageTextRewrite> rewrites,
  ) async {
    final MangaTextRewriteOutcome outcome;
    try {
      outcome = await rewriteMangaPageTexts(
        db: _db,
        registry: _registry,
        target: target,
        local: local,
        rewrites: rewrites,
      );
    } on MangaAudioVolumeBusyException catch (e) {
      throw CtlFailure.conflict(_busyText(e.reason));
    }
    switch (outcome) {
      case MangaTextRewriteOutcome.written:
        return;
      case MangaTextRewriteOutcome.recognizing:
        throw _recognizing();
      case MangaTextRewriteOutcome.changed:
        throw const CtlFailure.conflict('识别内容在读取之后变过，重新读取再提交');
    }
  }

  static CtlFailure _recognizing() =>
      const CtlFailure.conflict('这一卷正在识别，等它结束或先取消（ocr cancel）');

  static String _busyText(String reason) => switch (reason) {
    'annotating' => '这一卷正在标注，等它结束或先取消（tts annotate-cancel）',
    'rendering' => '这一卷正在生成有声，等它结束或先取消（tts render-cancel）',
    'exporting' || 'importing' => '这一卷正在导入或导出有声漫画包，等它结束（tts package-task）',
    kMangaAudioPagesUpdating => '来源里的页变了，正在把有声内容对到新页号，稍后再试',
    _ => '这一卷的有声内容正被占用，等它结束再试',
  };

  Future<OpUndoOutcome> restore(
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    if (!fields.contains('pages')) return const OpUndoOutcome.done();
    final EpubBookRow? row = await CtlLibraryLookup.ignoringLock(
      _db,
    ).book('${payload['bookKey']}');
    final MangaOcrTarget? target = row == null
        ? null
        : mangaOcrUnitTargets(row)
              .where(
                (MangaOcrTarget t) =>
                    p.basename(t.directory) == payload['unit'],
              )
              .firstOrNull;
    if (row == null || target == null) {
      return const OpUndoOutcome.superseded('这一卷已经不在书架里');
    }
    final List<MangaPageTextRewrite> rewrites = <MangaPageTextRewrite>[
      for (final Object? raw in payload['pages']! as List<Object?>)
        if (raw case {
          'page': final int page,
          'before': final String before,
          'after': final String after,
        })
          (page: page, revision: after, next: before),
    ];
    final MangaTextRewriteOutcome outcome;
    try {
      outcome = await rewriteMangaPageTexts(
        db: _db,
        registry: _registry,
        target: target,
        local: _isLocal(row),
        rewrites: rewrites,
      );
    } on MangaAudioVolumeBusyException catch (e) {
      return OpUndoOutcome.failed(_busyText(e.reason));
    }
    return switch (outcome) {
      MangaTextRewriteOutcome.written => const OpUndoOutcome.done(),
      MangaTextRewriteOutcome.recognizing => const OpUndoOutcome.failed(
        '这一卷正在识别，等它结束再撤销',
      ),
      MangaTextRewriteOutcome.changed => const OpUndoOutcome.superseded(
        '这几页的识别内容之后又变过，没有覆盖',
      ),
    };
  }
}
