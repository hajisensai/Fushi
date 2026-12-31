import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/anki/mined_card_undo.dart';
import 'package:fushi/src/anki/mined_state_signal.dart';
import 'package:fushi/src/models/app_model.dart' show dictionaryLookupProvider;
import 'package:fushi/src/ops/ctl_dictionary_json.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/sync/remote_mine_result.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart'
    show mineOutcomeNoticeText;

/// 已有 Anki 卡片的操作实现（拍板台 W_Qgzh5FzV；声明见
/// `packages/fushi_cli/lib/src/ops/specs/anki_card_ops.dart`）。
///
/// 与查词页「+」、已制卡对话框同一个 [ankiRepositoryProvider] 与同一组仓库方法：卡制到哪里
/// （AnkiConnect / AnkiDroid / Fushi 复习），这里就读写哪里的卡。改字段与「已有就更新」的
/// 旧内容随撤销凭据持久化，重启 app 之后也撤得回；撤销前核对那些字段还是写进去的样子。
List<FushiOp> buildAnkiCardOps(OpContext context) => buildAnkiCardOpsFor(
  anki: () => context.ref.read(ankiRepositoryProvider),
  // 与查词页同一条查词链（远端优先，BUG-4321）：瘦客户端靠电脑的词典补释义。
  lookup: (LookupQuery query) =>
      context.ref.read(dictionaryLookupProvider).lookup(query),
);

/// 操作本体：仓库与查词按回调注入（测试给假仓库）。
List<FushiOp> buildAnkiCardOpsFor({
  required BaseAnkiRepository Function() anki,
  required Future<DictionarySearchResult?> Function(LookupQuery query) lookup,
}) {
  OpAvailability when(
    bool Function(BaseAnkiRepository repo) supported,
    String what,
  ) {
    final BaseAnkiRepository repo = anki();
    if (repo.forwardsToPairedDevice) {
      return const OpAvailability.unavailable(
        'platform_unsupported',
        'cards are saved to the paired device; run this on that device',
        '现在制卡写到已配对的主机上，已有的卡要在那台设备上查找 / 修改',
      );
    }
    return supported(repo)
        ? const OpAvailability.available()
        : OpAvailability.unavailable(
            'platform_unsupported',
            'the current Anki backend cannot $what existing cards',
            '当前的 Anki 后端不支持这个操作（AnkiMobile 与内置同步客户端不开放已有的卡）',
          );
  }

  return <FushiOp>[
    AnkiCardOps.find.bind(
      availability: () =>
          when((BaseAnkiRepository r) => r.canVerifyExistingCards, 'look up'),
      handler: (OpArgs args) => _reachingAnki(() => _find(anki(), args)),
    ),
    AnkiCardOps.update.bind(
      availability: () =>
          when((BaseAnkiRepository r) => r.canUndoOverwrite, 'edit'),
      handler: (OpArgs args) => _reachingAnki(() async {
        final AnkiNoteHandle note = _handleOf(args);
        final MinedNoteOverwrite? change = await anki().editMinedNoteFields(
          note,
          _stringFields(args.object(AnkiCardOps.fields)),
        );
        args.undoReceipt?.data.addAll(_overwriteReceipt(change));
        if (change != null) MinedStateSignal.instance.notifyAll();
        return <String, Object?>{
          ...note.toJson(),
          'changedFields': change?.before.keys.toList() ?? const <String>[],
        };
      }),
      undo: _cardUndo(anki),
    ),
    AnkiCardOps.delete.bind(
      availability: () =>
          when((BaseAnkiRepository r) => r.canDeleteMinedNotes, 'delete'),
      handler: (OpArgs args) async {
        final AnkiNoteHandle note = _handleOf(args);
        final MinedCardDeleteResult result = await deleteMinedCard(
          repo: anki(),
          note: note,
        );
        return switch (result) {
          MinedCardDeleteResult.deleted => <String, Object?>{
            ...note.toJson(),
            'deleted': true,
          },
          MinedCardDeleteResult.alreadyGone => throw CtlFailure.notFound(
            minedCardDeleteResultText(result),
          ),
          MinedCardDeleteResult.collectionChanged ||
          MinedCardDeleteResult.failed => throw CtlFailure.conflict(
            minedCardDeleteResultText(result),
          ),
        };
      },
    ),
    AnkiCardOps.mine.bind(
      handler: (OpArgs args) => _mine(anki(), lookup, args),
      undo: _cardUndo(anki),
    ),
  ];
}

// ── 查找 ────────────────────────────────────────────────────────────────────

const int _kDefaultFindLimit = 10;
const int _kDefaultMaxFieldChars = 2000;

Future<Object?> _find(BaseAnkiRepository repo, OpArgs args) async {
  final String expression = args.requiredText(AnkiCardOps.expression);
  final String reading = args.text(AnkiCardOps.reading) ?? '';
  final int maxChars =
      args.integer(AnkiCardOps.maxFieldChars) ?? _kDefaultMaxFieldChars;
  final List<MinedNoteRef> refs = await _matches(repo, expression, reading);
  final int limit = args.integer(AnkiCardOps.limit) ?? _kDefaultFindLimit;
  return <String, Object?>{
    'expression': expression,
    if (reading.isNotEmpty) 'reading': reading,
    'count': refs.length,
    'notes': <Map<String, Object?>>[
      for (final MinedNoteRef ref in refs.take(limit))
        ...?await _noteJson(repo, ref, maxChars),
    ],
  };
}

/// 这个词已有的卡，新的在前。[BaseAnkiRepository.findMatchingNotes] 问不到 Anki 时也回空表
/// （查词弹窗要的容错）；这里「没有」会被转述给用户、并决定要不要新建，所以空表必须再问一次
/// 三态的查重，问不到就报错。
Future<List<MinedNoteRef>> _matches(
  BaseAnkiRepository repo,
  String expression,
  String reading,
) async {
  final List<MinedNoteRef> refs = await repo.findMatchingNotes(
    expression,
    reading,
  );
  if (refs.isEmpty && await repo.probeDuplicate(expression, reading) != false) {
    throw const CtlFailure.conflict(
      '没能从 Anki 查到结果：Anki 没有打开、没有应答，或还没配置牌组 / 笔记类型',
    );
  }
  return refs;
}

/// 查到之后、读之前被删掉的回 null。后端读不了整张卡（内置同步客户端）时只有编号与预览。
Future<List<Map<String, Object?>>?> _noteJson(
  BaseAnkiRepository repo,
  MinedNoteRef ref,
  int maxChars,
) async {
  if (!repo.canUndoOverwrite) {
    return <Map<String, Object?>>[
      <String, Object?>{...ref.note.toJson(), 'preview': ref.preview},
    ];
  }
  final Map<String, String>? fields = await repo.readMinedNoteFields(ref.note);
  if (fields == null) return null;
  final MinedNoteMeta? meta = await repo.minedNoteMeta(ref.note);
  final List<String> cut = <String>[
    for (final MapEntry<String, String> e in fields.entries)
      if (maxChars > 0 && e.value.length > maxChars) e.key,
  ];
  return <Map<String, Object?>>[
    <String, Object?>{
      ...ref.note.toJson(),
      'preview': ref.preview,
      if (meta != null) ...<String, Object?>{
        'noteType': ?meta.noteTypeName,
        'decks': meta.deckNames,
        'tags': meta.tags,
      },
      'fields': <String, String>{
        for (final MapEntry<String, String> e in fields.entries)
          e.key: cut.contains(e.key) ? _cut(e.value, maxChars) : e.value,
      },
      if (cut.isNotEmpty) 'truncatedFields': cut,
    },
  ];
}

/// 不把代理对切成半个。
String _cut(String value, int max) {
  final int unit = value.codeUnitAt(max - 1);
  return value.substring(0, unit >= 0xD800 && unit < 0xDC00 ? max - 1 : max);
}

// ── 制卡 ────────────────────────────────────────────────────────────────────

Future<Object?> _mine(
  BaseAnkiRepository repo,
  Future<DictionarySearchResult?> Function(LookupQuery query) lookup,
  OpArgs args,
) async {
  final String word = args.requiredText(AnkiCardOps.word);
  final String? reading = args.text(AnkiCardOps.mineReading);
  final String? glossary = args.text(AnkiCardOps.glossary);
  DictionarySearchResult? found;
  if ((args.boolean(AnkiCardOps.lookup) ?? true) &&
      (reading == null || glossary == null)) {
    found = await lookup(
      LookupQuery(
        rawTerm: word,
        maxTerms: 10,
        language: args.text(AnkiCardOps.language),
      ),
    );
  }
  final Map<String, String> fields = buildCtlMineFields(
    word: word,
    reading: reading,
    sentence: args.text(AnkiCardOps.sentence),
    glossary: glossary,
    extra: _stringFields(args.object(AnkiCardOps.extraFields)),
    lookup: found,
    allowDuplicate: args.boolean(AnkiCardOps.allowDuplicate) ?? false,
  );
  final String rawPayloadJson = jsonEncode(fields);
  final AnkiMiningContext miningContext = AnkiMiningContext(
    sentence: fields['sentence'] ?? '',
    documentTitle: args.text(AnkiCardOps.source),
    source: AnkiMiningSource.book,
  );

  final AnkiNoteHandle? existing =
      args.boolean(AnkiCardOps.updateExisting) ?? false
      ? await _reachingAnki(
          () => _soleExisting(
            repo,
            fields['expression'] ?? word,
            fields['reading'] ?? '',
          ),
        )
      : null;
  final MineOutcome outcome;
  if (existing != null) {
    final MinedNoteOverwriteResult result = await repo
        .overwriteMinedNoteUndoably(
          note: existing,
          rawPayloadJson: rawPayloadJson,
          context: miningContext,
        );
    outcome = result.outcome;
    args.undoReceipt?.data.addAll(_overwriteReceipt(result.undo));
  } else {
    // 与查词页「+」（dictionary_page_mixin.onMineEntry）同一 repo.mineEntry；
    // 结果分类与浏览器扩展 /api/mine 同一个 remoteMineResultFromOutcome。
    outcome = await repo.mineEntry(
      rawPayloadJson: rawPayloadJson,
      context: miningContext,
    );
    final Map<String, Object?>? receipt = args.undoReceipt?.data;
    if (receipt != null) receipt.addAll(await _createdReceipt(repo, outcome));
  }
  final RemoteMineResult view = remoteMineResultFromOutcome(outcome);
  return <String, Object?>{
    'ok':
        outcome.result == MineResult.success ||
        outcome.result == MineResult.queued,
    'result': outcome.result.name,
    if (existing != null) 'updatedExisting': true,
    ...?(outcome.note ?? existing)?.toJson(),
    if (outcome.deckName != null) 'deckName': outcome.deckName,
    if (view.message != null) 'message': view.message,
    if (view.detail != null) 'detail': view.detail,
    // 随结果带回的提示（如「保存到」被主机退回默认 BUG-4287、按钮点名的笔记类型这里没有）。
    'notice': ?mineOutcomeNoticeText(outcome),
    'noteTypeFallback': ?outcome.noteTypeFallback,
    'expression': fields['expression'],
    'reading': fields['reading'],
    'glossaryFilled': (fields['glossary'] ?? '').isNotEmpty,
  };
}

/// 「已有就更新」要覆写的那张：没有 = null（照常新建）；不止一张不替用户挑。
Future<AnkiNoteHandle?> _soleExisting(
  BaseAnkiRepository repo,
  String expression,
  String reading,
) async {
  if (repo.forwardsToPairedDevice || !repo.canUndoOverwrite) {
    throw const CtlFailure.rejected('当前的制卡去向不能修改已有的卡，没有制卡；去掉「已有就更新」再试');
  }
  final List<MinedNoteRef> refs = await _matches(repo, expression, reading);
  if (refs.isEmpty) return null;
  if (refs.length == 1) return refs.single.note;
  throw CtlFailure(
    409,
    'conflict',
    'Anki 里有 ${refs.length} 张「$expression」的卡，没有改动任何一张：'
        '先用 anki.note.find 选定一张，再用 anki.note.update 修改',
    <String, Object?>{
      'notes': <Map<String, Object?>>[
        for (final MinedNoteRef ref in refs.take(_kDefaultFindLimit))
          <String, Object?>{...ref.note.toJson(), 'preview': ref.preview},
      ],
    },
  );
}

// ── 撤销 ────────────────────────────────────────────────────────────────────
//
// 凭据的形状（`kind`）：`overwrite` 改过一张已有的卡（字段的旧值与写后值）；`created` 新建了
// 一张（内容摘要，撤销前核对没有被编辑过）；`queued` 进了待发队列；`external` 建成了、但这个
// 后端拿不回卡。空凭据 = 这次什么都没写。

Map<String, Object?> _overwriteReceipt(MinedNoteOverwrite? change) =>
    change == null
    ? const <String, Object?>{}
    : <String, Object?>{
        'kind': 'overwrite',
        ...change.note.toJson(),
        'before': change.before,
        'after': change.after,
      };

Future<Map<String, Object?>> _createdReceipt(
  BaseAnkiRepository repo,
  MineOutcome outcome,
) async {
  if (outcome.result == MineResult.queued) {
    return const <String, Object?>{'kind': 'queued'};
  }
  if (outcome.result != MineResult.success) return const <String, Object?>{};
  final AnkiNoteHandle? note = outcome.note;
  if (note != null && repo.canDeleteMinedNotes && repo.canUndoOverwrite) {
    try {
      final Map<String, String>? card = await repo.readMinedNoteFields(note);
      if (card != null) {
        return <String, Object?>{
          'kind': 'created',
          ...note.toJson(),
          'digest': _digestOf(card),
        };
      }
    } on Exception {
      // 卡已经建成，只是读不回来：没有可核对的内容，撤销时如实说要手动删。
    }
  }
  return const <String, Object?>{'kind': 'external'};
}

String _digestOf(Map<String, String> fields) => sha256
    .convert(
      utf8.encode(
        jsonEncode(<List<String>>[
          for (final String name in fields.keys.toList()..sort())
            <String>[name, fields[name]!],
        ]),
      ),
    )
    .toString();

OpUndo _cardUndo(BaseAnkiRepository Function() anki) => OpUndo(
  ownedFields: const <String>{'fields', 'note'},
  affectedFields: (Map<String, Object?> payload) => switch (payload['kind']) {
    null => const <String>{},
    'overwrite' => const <String>{'fields'},
    _ => const <String>{'note'},
  },
  record: (OpArgs args, Map<String, Object?> before, Object? result) {
    final Map<String, Object?> data = args.undoReceipt!.data;
    return OpUndoRecord(
      payload: Map<String, Object?>.of(data),
      before: _fieldsPreview(data['before']),
      after: _fieldsPreview(data['after']),
    );
  },
  restore: ConditionalRestore(
    (Map<String, Object?> payload, Set<String> fields) =>
        _restore(anki(), payload),
  ),
);

String? _fieldsPreview(Object? fields) => fields is Map
    ? <String>[
        for (final MapEntry<Object?, Object?> e in fields.entries)
          '${e.key}: ${BaseAnkiRepository.previewFromFieldValue('${e.value}')}',
      ].join('\n')
    : null;

Future<OpUndoOutcome> _restore(
  BaseAnkiRepository repo,
  Map<String, Object?> payload,
) async {
  switch (payload['kind']) {
    case 'queued':
      return const OpUndoOutcome.failed(
        '这张卡还在待发队列里或已从队列发出：没发出的用 anki.pending.discard 丢弃',
      );
    case 'external':
      return const OpUndoOutcome.failed(
        '卡已经建好，但这个 Anki 后端不让 Fushi 取回它，请在 Anki 里删',
      );
  }
  final AnkiNoteHandle? note = AnkiNoteHandle.fromMap(payload);
  if (note == null) return const OpUndoOutcome.failed('撤销载荷不完整');
  if (repo.forwardsToPairedDevice) {
    return const OpUndoOutcome.failed('现在制卡写到已配对的主机上，换回当时的制卡去向再撤销');
  }
  try {
    if (payload['kind'] == 'overwrite') {
      final Map<String, String>? before = _stringMapOf(payload['before']);
      final Map<String, String>? after = _stringMapOf(payload['after']);
      if (before == null || after == null) {
        return const OpUndoOutcome.failed('撤销载荷不完整');
      }
      await repo.undoMinedNoteOverwrite(
        MinedNoteOverwrite(note: note, before: before, after: after),
      );
      MinedStateSignal.instance.notifyAll();
      return const OpUndoOutcome.done();
    }
    final Map<String, String>? card = await repo.readMinedNoteFields(note);
    if (card == null) {
      return OpUndoOutcome.superseded(t.anki_mined_card_already_gone);
    }
    if (_digestOf(card) != payload['digest']) {
      return OpUndoOutcome.superseded(t.anki_overwrite_undo_changed_since);
    }
    final MinedCardDeleteResult result = await deleteMinedCard(
      repo: repo,
      note: note,
    );
    return switch (result) {
      MinedCardDeleteResult.deleted => const OpUndoOutcome.done(),
      MinedCardDeleteResult.alreadyGone => OpUndoOutcome.superseded(
        minedCardDeleteResultText(result),
      ),
      MinedCardDeleteResult.collectionChanged || MinedCardDeleteResult.failed =>
        OpUndoOutcome.failed(minedCardDeleteResultText(result)),
    };
  } on MinedNoteUndoException catch (e) {
    return OpUndoOutcome.superseded(switch (e.failure) {
      MinedNoteUndoFailure.noteGone => t.anki_mined_card_already_gone,
      MinedNoteUndoFailure.changedSince => t.anki_overwrite_undo_changed_since,
    });
  } on AnkiNoteCollectionMismatch {
    return OpUndoOutcome.failed(t.anki_error_note_collection_changed);
  } on Exception catch (e) {
    return OpUndoOutcome.failed('${t.anki_card_action_failed}：$e');
  }
}

// ── 参数与错误 ──────────────────────────────────────────────────────────────

AnkiNoteHandle _handleOf(OpArgs args) =>
    AnkiNoteHandle.fromMap(<Object?, Object?>{
      'noteId': args.requiredText(AnkiCardOps.noteId),
      AnkiNoteHandle.collectionKey: args.requiredText(
        AnkiCardOps.noteCollection,
      ),
    }) ??
    (throw const CtlFailure.badRequest('noteId 必须是正整数'));

Map<String, String> _stringFields(Map<String, Object?>? raw) =>
    <String, String>{
      for (final MapEntry<String, Object?> e
          in (raw ?? const <String, Object?>{}).entries)
        if (e.value != null) e.key: '${e.value}',
    };

Map<String, String>? _stringMapOf(Object? raw) => raw is Map
    ? <String, String>{
        for (final MapEntry<Object?, Object?> e in raw.entries)
          '${e.key}': '${e.value}',
      }
    : null;

/// 读写已有的卡：把仓库的类型化异常翻成操作失败；其余的是 Anki 没应答 / 拒绝。
Future<T> _reachingAnki<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on CtlFailure {
    rethrow;
  } on AnkiNoteCollectionMismatch {
    throw CtlFailure.conflict(t.anki_error_note_collection_changed);
  } on MinedNoteEditException catch (e) {
    throw e.noteGone
        ? CtlFailure.notFound(t.anki_mined_card_already_gone)
        : CtlFailure.badRequest('这张卡没有这些字段：${e.unknownFields.join('、')}');
  } on Exception catch (e) {
    throw CtlFailure.conflict('${t.anki_card_action_failed}：$e');
  }
}
