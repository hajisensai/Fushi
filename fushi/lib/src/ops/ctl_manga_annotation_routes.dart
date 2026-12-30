/// 漫画演出标注交给外部 AI 来做（声明见 `packages/fushi_cli/lib/src/ops/specs/
/// manga_annotation_ops.dart`，[MangaAnnotationOps]）。
///
/// 与 app 自己请求服务商标注（`tts.manga.annotate`、复核页「AI 标注」）是同一份逻辑：
/// 会话 [MangaAudioAnnotateSession] 给出同一个 [MangaAnnotateExchange]——取材把它的提示词、
/// 遮盖后的文字与页图交出去，提交把回复交回同一道解析、校验与落地。这里只做进出线 JSON、
/// 互斥与撤销；撤销恢复与 `tts.manga.annotate` 共用 [restoreMangaAnnotation]。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/foundation/private_fingerprint.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/cast/cast_prompt_roster.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_exchange.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_validate.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/ai/ai_manga_audio_assistant.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_write_gate.dart';
import 'package:fushi/src/ops/ctl_online_support.dart' show parseCtlIndexRanges;
import 'package:fushi/src/ops/ctl_tts_support.dart';
import 'package:fushi/src/ops/op_context.dart';

List<FushiOp> buildMangaAnnotationOps(OpContext context) {
  final TtsCtlDeps deps = ttsCtlDeps(context);
  final _MangaAnnotationHandlers h = _MangaAnnotationHandlers(deps);
  final OpGate manga = ttsMangaGate(deps);
  return <FushiOp>[
    MangaAnnotationOps.input.bind(handler: h.input, availability: manga),
    MangaAnnotationOps.submit.bind(
      handler: h.submit,
      availability: manga,
      availabilityFor: deps.gates.writesUnless(isDryRunCall),
      undo: opCustomUndo(
        ownedFields: mangaAnnotationFields,
        affectedFields: opUndoFieldsWhen(
          (Map<String, Object?> payload) => payload['before'] is Map,
          mangaAnnotationFields,
        ),
        payloadOf: (CtlCall call, Map<String, Object?> _, Object? result) =>
            (result! as TtsMutationResult).undoPayload,
        describe: (Map<String, Object?> payload) =>
            ttsMangaWireKey('${payload['bookKey']}'),
        restore: ConditionalRestore(
          (Map<String, Object?> payload, Set<String> fields) => runMangaUndo(
            deps,
            payload,
            () => restoreMangaAnnotation(
              deps,
              '${payload['bookKey']}',
              payload['before'] as Map<Object?, Object?>?,
              fields,
            ),
          ),
        ),
      ),
    ),
  ];
}

class _MangaAnnotationHandlers {
  _MangaAnnotationHandlers(this._deps);

  final TtsCtlDeps _deps;

  Future<Object?> input(OpArgs args) async {
    final String bookKey = await ttsMangaBookKey(
      _deps,
      args.requiredText(MangaAnnotationOps.key),
    );
    final int limit =
        args.integer(MangaAnnotationOps.limit) ??
        MangaAnnotationOps.defaultLimit;
    if (limit > MangaAnnotationOps.maxLimit) {
      throw const CtlFailure.badRequest(
        'limit 最多 ${MangaAnnotationOps.maxLimit}',
      );
    }
    final MangaAudioAnnotateSession session = await _open(bookKey);
    final PrivateFingerprint fingerprint = await PrivateFingerprint.load();
    // 只在内存里清：给出的「已有标注」就是提交时会接着用的那一份。
    final bool stale = session.resetStale();
    final SettingMap settings = await SettingMap.load();
    final MangaAnnotateExchange exchange = session.exchange(settings);
    final MokuroPayload payload = session.volume.payload;
    final String? spec = args.text(MangaAnnotationOps.pages);
    final List<int> wanted = spec != null
        ? parseCtlIndexRanges(spec, payload.images.length)
        : <int>[
            for (int i = 0; i < payload.images.length; i++)
              if (payload.images[i].blocks.isNotEmpty &&
                  !session.script.annotatedPages.contains(i))
                i,
          ];
    final bool withRoster =
        args.boolean(MangaAnnotationOps.withRoster) ??
        session.script.annotatedPages.isEmpty;
    final Directory cache = Directory(
      p.join(
        (await _deps.annotationImageCache()).path,
        '${sha1.convert(utf8.encode(bookKey))}',
      ),
    );
    Future<String?> image(int page) => materializeMangaAnnotatePageImage(
      session.volume,
      page,
      cache: cache,
      substitutions: exchange.substitutions,
    );
    final CastPromptRoster roster = exchange.promptRoster();
    return <String, Object?>{
      'key': ttsMangaWireKey(bookKey),
      'title': settings.mask(session.volume.row.title),
      'pageCount': payload.images.length,
      // OCR 在上次标注之后变过：旧标注已不算数，提交时会整卷清掉重来。
      'stale': stale,
      'cast': <Object?>[
        for (final TtsCastCharacter c in roster.characters) _characterJson(c),
      ],
      'instructions': <String, Object?>{
        'page': exchange.systemPrompt(kMangaPageSystemPrompt),
        if (withRoster)
          'roster': exchange.systemPrompt(kMangaRosterSystemPrompt),
      },
      if (withRoster) 'roster': await _rosterRequest(exchange, image),
      'pages': <Object?>[
        for (final int page in wanted.take(limit))
          <String, Object?>{
            'page': page + 1,
            'revision': session.pageRevision(page, fingerprint),
            'annotated': session.script.annotatedPages.contains(page),
            'image': await image(page),
            'blocks': _blocksJson(exchange, page),
            'lines': <Object?>[
              for (final MangaScriptLine line in session.script.linesOnPage(
                page,
              ))
                _lineJson(exchange, roster, line),
            ],
            'prompt': exchange.pagePrompt(page).user,
          },
      ],
      'remaining': <int>[for (final int page in wanted.skip(limit)) page + 1],
    };
  }

  /// 角色表那一遍：封面 + 头几页有字的页，与 [MangaAnnotateRunner] 选的同一批。
  Future<Map<String, Object?>> _rosterRequest(
    MangaAnnotateExchange exchange,
    Future<String?> Function(int page) image,
  ) async {
    final String? cover = await image(0);
    final List<int> pages = <int>[];
    final List<String> images = <String>[?cover];
    for (final int page in mangaRosterImagePages(exchange.payload.images)) {
      final String? at = await image(page);
      if (at == null) continue;
      pages.add(page);
      images.add(at);
    }
    return <String, Object?>{
      'images': images,
      'prompt': exchange
          .rosterPrompt(pages: pages, hasCover: cover != null)
          .user,
    };
  }

  Future<Object?> submit(OpArgs args) async {
    final String bookKey = await ttsMangaBookKey(
      _deps,
      args.requiredText(MangaAnnotationOps.key),
    );
    final bool dryRun = args.boolean(MangaAnnotationOps.dryRun) ?? false;
    final Map<String, Object?>? roster = args.object(MangaAnnotationOps.roster);
    final List<Map<String, Object?>> pages =
        args.objects(MangaAnnotationOps.submitPages) ??
        const <Map<String, Object?>>[];
    if (roster == null && pages.isEmpty) {
      throw const CtlFailure.badRequest('roster 与 pages 至少给一个');
    }
    void check() {
      requireNotAnnotating(_deps, bookKey);
      if (!dryRun) requireNoPackageTask(_deps, bookKey);
    }

    check();
    // 换页没收尾的先补完；它要拿同一把锁，只能在进闸之前做。
    await MangaAudioPageUpdates.settle(_deps.appModel.database, bookKey);
    return mangaAudioWriteGate.run(bookKey, () async {
      check();
      final MangaAudioAnnotateSession session = await _open(
        bookKey,
        ownsVolume: true,
      );
      final Map<String, Object?> before = await captureMangaAnnotateSnapshot(
        _deps,
        bookKey,
      );
      final SettingMap settings = await SettingMap.load();
      final ({MangaAnnotateSubmission result, bool reset, bool saved}) done =
          await session.submit(
            roster: roster == null ? null : jsonEncode(roster),
            pages: _replies(session, pages, await PrivateFingerprint.load()),
            settings: settings,
            dryRun: dryRun,
          );
      return TtsMutationResult(
        <String, Object?>{
          'key': ttsMangaWireKey(bookKey),
          'dryRun': dryRun,
          'saved': done.saved,
          'reset': done.reset && done.result.anyLanded,
          if (done.result.roster case final MangaRosterLanding r)
            'roster': <String, Object?>{
              'landed': r.code == null,
              'code': ?r.code,
              'characters': r.characters.length,
            },
          'pages': <Object?>[
            for (final MapEntry<int, MangaPageLanding> e
                in done.result.pages.entries)
              _landingJson(
                e.key,
                e.value,
                settings: settings,
                submitted: pages.firstWhere(
                  (Map<String, Object?> entry) =>
                      ttsMangaPageIndex(entry['page'], session.pageCount) ==
                      e.key,
                )['lines'],
              ),
          ],
        },
        <String, Object?>{
          'bookKey': bookKey,
          if (done.saved) ...<String, Object?>{
            kTtsMangaPageEpochKey: await mangaPageEpochOf(_deps, bookKey),
            'before': <String, Object?>{
              ...before,
              'revision': await mangaAnnotationRevision(_deps, bookKey),
            },
          },
        },
      );
    });
  }

  /// 逐页核对修订号（有一页对不上就整批不收），其余字段原样当作那一页的回复。
  Map<int, String> _replies(
    MangaAudioAnnotateSession session,
    List<Map<String, Object?>> pages,
    PrivateFingerprint fingerprint,
  ) {
    final Map<int, String> replies = <int, String>{};
    for (final Map<String, Object?> entry in pages) {
      final int page = ttsMangaPageIndex(entry['page'], session.pageCount);
      if (replies.containsKey(page)) {
        throw CtlFailure.badRequest('第 ${page + 1} 页交了不止一次');
      }
      requireMangaPageRevision(
        page,
        entry['revision'],
        now: session.pageRevision(page, fingerprint),
        what: '识别内容或标注',
      );
      replies[page] = jsonEncode(
        <String, Object?>{...entry}
          ..remove('page')
          ..remove('revision'),
      );
    }
    return replies;
  }

  Future<MangaAudioAnnotateSession> _open(
    String bookKey, {
    bool ownsVolume = false,
  }) async {
    try {
      return await MangaAudioAnnotateSession.open(
        _deps.appModel,
        bookKey,
        ownsVolume: ownsVolume,
      );
    } on MangaAudioAnnotateError catch (e) {
      throw switch (e.code) {
        kMangaAudioPagesUpdating => CtlFailure(
          409,
          e.code,
          '来源里的页变了，正在把有声内容对到新页号，稍后再试',
        ),
        'not_found' => CtlFailure.notFound('书架里没有 ${ttsMangaWireKey(bookKey)}'),
        _ => CtlFailure.rejected(
          '${ttsMangaWireKey(bookKey)} 读不出 OCR 结果（先识别文字）',
        ),
      };
    }
  }
}

/// 提交里的 `revision` 必须是那一页现在的 [now]：没带 400，对不上 409（读取之后 [what] 变过）。
void requireMangaPageRevision(
  int page,
  Object? revision, {
  required String now,
  required String what,
}) {
  if (revision is! String || revision.isEmpty) {
    throw CtlFailure.badRequest('第 ${page + 1} 页缺少 revision（读取时每页都给了）');
  }
  if (revision != now) {
    throw CtlFailure.conflict('第 ${page + 1} 页的$what在读取之后变过，重新读取这一页再提交');
  }
}

/// 块的位置：页面像素里的左上右下（与 OCR 结果同一坐标系）。
List<int> mangaBlockBoxJson(MokuroBlock block) => <int>[
  block.rectangle.left.round(),
  block.rectangle.top.round(),
  block.rectangle.right.round(),
  block.rectangle.bottom.round(),
];

List<Object?> _blocksJson(MangaAnnotateExchange exchange, int page) {
  final List<MokuroBlock> blocks = exchange.payload.images[page].blocks;
  return <Object?>[
    for (int i = 0; i < blocks.length; i++)
      <String, Object?>{
        'index': i,
        'box': mangaBlockBoxJson(blocks[i]),
        'vertical': blocks[i].isVertical,
        'text': exchange.blockTextOf(blocks[i]),
      },
  ];
}

Map<String, Object?> _characterJson(TtsCastCharacter c) => <String, Object?>{
  'name': c.name,
  if (c.aliases.isNotEmpty) 'aliases': c.aliases,
  'gender': ?c.gender,
  'age': ?c.age,
  'desc': ?c.description,
};

/// 已有的一句，键名与输出格式里的同名（`b` / `s` / `k`），改几处就能原样交回。
Map<String, Object?> _lineJson(
  MangaAnnotateExchange exchange,
  CastPromptRoster roster,
  MangaScriptLine line,
) => <String, Object?>{
  'b': line.blocks,
  's': mangaPromptSpeaker(roster.speakerFor(line.speaker)),
  'k': line.kind.wire,
  'text': exchange.textOf(line),
  // 用户改过的行：提交覆盖不了它。
  if (line.source == TtsCastSource.user) 'editedByUser': true,
};

/// 一页的结果。校验看到的是还原成原词的行，所以丢弃的行照 [submitted]（交来的原样）回，
/// 说明文字重新遮住。
Map<String, Object?> _landingJson(
  int page,
  MangaPageLanding landing, {
  required SettingMap settings,
  required Object? submitted,
}) {
  final MangaPageAnnotation? annotation = landing.annotation;
  return <String, Object?>{
    'page': page + 1,
    'landed': landing.landed,
    'code': ?landing.code,
    'lines': landing.landed ? annotation!.validation.accepted.length : 0,
    'dropped': <Object?>[
      for (final MangaRejectedLine r
          in annotation?.validation.rejected ?? const <MangaRejectedLine>[])
        <String, Object?>{
          'index': r.index,
          'reason': r.reason.name,
          if (r.detail case final String detail)
            'detail': settings.mask(detail),
          if (submitted case final List<Object?> lines
              when r.index < lines.length)
            'line': lines[r.index],
        },
    ],
    if (landing.landed && annotation!.validation.unclaimedBlocks.isNotEmpty)
      'unusedBlocks': annotation.validation.unclaimedBlocks,
  };
}
