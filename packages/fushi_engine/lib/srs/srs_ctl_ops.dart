import 'dart:convert';
import 'dart:math' as math;

import 'package:fushi_anki/fushi_anki_core.dart' show CardType;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show LemmaToken, kLemmaTokensMaxChars, lemmaTokensFor;
import 'package:fushi_engine/srs/ankiconnect/srs_ankiconnect_models.dart';
import 'package:fushi_engine/srs/srs_ctl_routes.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_duplicate_notes.dart';
import 'package:fushi_engine/srs/srs_lookup_exposures.dart';
import 'package:fushi_engine/srs/srs_note_batch_edit.dart';
import 'package:fushi_engine/srs/srs_note_conflict_resolve.dart';
import 'package:fushi_engine/srs/srs_trash.dart';
import 'package:fushi_srs/fushi_srs.dart';

/// 复习（SRS）：牌组 / 笔记查询、统计、sync v2 冲突、重复笔记合并、批量改笔记的操作描述（spec
/// `docs/specs/2026-10-26-ai-operations-agent-design.md` §4），与 `srs_ctl_routes.dart` 的路由一一对应。
/// app（`fushi/lib/src/ops/op_descriptions_srs.dart`）与无头服务端（`admin_srs_ctl.dart`）共用这一份。
///
/// 撤销统一按撤销凭据走（`package:fushi_engine/srs/srs_edit_undo.dart`，[srsCtlEditUndo]）：路由在
/// [SrsDbStore.undoable] 里写入、记下每个被改字段键的改前 / 改后值与修改记录的 dot；撤销时内核按库里的修改记录
/// 裁决，只还原之后没被别人动过的键（同步拉进来的别的设备的修改、AI / 别处又改过的保留现值），撤销结果按
/// 全部 / 部分 / 一处都没撤成报 done / partial / superseded，没撤成的键列在 message 里（[srsUndoOutcome]）：
/// - 被扣住的删除选「删除」：内核追加 `deleted = <时刻>`，笔记 / 卡 / 牌组只是墓碑；撤销 = 写回 `deleted = null`。
/// - 标志 / 设置类冲突：撤销 = 写回裁决前生效的值（被覆盖的候选不会重新出现在冲突中心）。
/// - 重复笔记合并：撤销 = 保留笔记被补上的字段 / 标签、保留卡上新挂的前身链接（`historyFrom/<被吸收卡>`）、
///   被吸收笔记的删除各自写回原值。
/// - 「不是重复」：撤销 = 把写上的 `notDup/<对方>` 改回原值。
/// - 批量改笔记：撤销 = 实际写下的字段写回原值。
///
/// 撤销不了、标 irreversible：被扣住的删除选「保留」——另一台设备的删除作废、冲突项消失，
/// 内核没有「重新扣住」的操作，回不到「待定」状态；删除旧版本保留副本——原路径换成墓碑库，没有命令能换回来。
///
/// [idPrefix]：操作 id 的前缀（app 为空 → `srs.decks.list`；服务端 `server.` → `server.srs.decks.list`），
/// 说明文字里互相引用的 id 一并带上。[availability]：宿主的可用性门（app 的模块开关、服务端有没有可用的
/// profile）。[scopeParams]：每条操作都追加的参数（服务端的 `profile`）。
///
/// 多 profile 宿主的撤销载荷里带 [kSrsCtlProfileParam]（执行那次作用的 profile），撤销回到同一份。
List<OpDescription> srsCtlOpDescriptions(
  SrsCtlHost host, {
  String idPrefix = '',
  OpAvailability Function()? availability,
  List<OpParam> scopeParams = const <OpParam>[],
}) {
  String op(String id) => '$idPrefix$id';
  return <OpDescription>[
    OpDescription(
      id: op('srs.retained.status'),
      method: 'GET',
      pattern: '$kSrsCtlRoot/retained',
      summary:
          'Show the old-version retained copy of the review library (the '
          'sealed old-version library file kept after the upgrade): copy = sealed / tombstone / '
          'absent / unreadable (damaged: no longer a usable way back to the '
          'old version; never deleted) / other, its size in bytes, when it expires (14 days after '
          'the first successful sync, or 30 days after the upgrade without '
          'one) and the last automatic deletion error. It still holds the '
          'pre-upgrade text of anything purged since. Profile is ignored.',
      availability: availability,
      params: scopeParams,
    ),
    OpDescription(
      id: op('srs.retained.delete'),
      method: 'POST',
      pattern: '$kSrsCtlRoot/retained/delete',
      summary:
          'Delete the old-version retained copy now (see '
          '${op('srs.retained.status')}) after checking the current library '
          'opens cleanly; it is replaced by a small tombstone so old versions '
          'still refuse to start on it. Cannot be undone: going back to the old '
          'version is no longer possible. Profile is ignored.',
      availability: availability,
      risk: OpRisk.irreversible,
      params: <OpParam>[
        OpParam.userGate(
          'confirm',
          description: 'User confirmed deleting the retained copy for good.',
        ),
        ...scopeParams,
      ],
    ),
    OpDescription(
      id: op('srs.decks.list'),
      method: 'GET',
      pattern: '$kSrsCtlRoot/decks',
      summary:
          'List review decks (parents first) with today\'s new / learning / due '
          'counts, same as the deck list page.',
      availability: availability,
      params: scopeParams,
    ),
    OpDescription(
      id: op('srs.notes.search'),
      method: 'GET',
      pattern: '$kSrsCtlRoot/notes',
      summary:
          'Search review notes or cards like the browse page. q uses Anki search '
          'syntax (e.g. "deck:Japanese", "tag:n5", "is:due", "Expression:魚*"); '
          'or give field + q to match "field contains q" without syntax.',
      availability: availability,
      params: <OpParam>[
        OpParam.string('q', description: 'Search text / Anki search query.'),
        OpParam.string(
          'field',
          description:
              'Field name to search in (q = text it must contain); omit to use '
              'q as a full Anki query.',
        ),
        OpParam.string(
          'deck',
          description: 'Only this deck (full name, includes sub-decks).',
        ),
        OpParam.string(
          'mode',
          description: 'notes (default, one row per note) or cards.',
          enumValues: <String>['notes', 'cards'],
        ),
        OpParam.integer('limit', description: 'Max rows (default 50).'),
        OpParam.integer('offset', description: 'Rows to skip.'),
        ...scopeParams,
      ],
    ),
    OpDescription(
      id: op('srs.note.get'),
      method: 'GET',
      pattern: '$kSrsCtlRoot/notes/:id',
      summary:
          'One review note: note type, all fields by name, tags and its cards '
          '(deck, queue, due, reps, lapses).',
      availability: availability,
      params: <OpParam>[
        OpParam.string(
          'id',
          description: 'Note id (from ${op('srs.notes.search')}).',
          required: true,
          inPath: true,
        ),
        ...scopeParams,
      ],
    ),
    OpDescription(
      id: op('srs.stats'),
      method: 'GET',
      pattern: '$kSrsCtlRoot/stats',
      summary:
          'Review statistics from the same source as the statistics page: '
          'today\'s reviews and answer buttons, due today / tomorrow / overdue, '
          'card counts by state, 30-day true retention, desired retention, streak.',
      availability: availability,
      params: <OpParam>[
        OpParam.string(
          'deck',
          description: 'Only this deck subtree (deck id or full name).',
        ),
        ...scopeParams,
      ],
    ),
    OpDescription(
      id: op('srs.conflicts.list'),
      method: 'GET',
      pattern: '$kSrsCtlRoot/conflicts',
      summary:
          'Review sync conflict center: held deletions (deleted on one device '
          'while edited / reviewed / moved on another), overwritten flag or '
          'setting values, notes with field conflicts, and likely duplicate notes.',
      availability: availability,
      params: scopeParams,
    ),
    OpDescription(
      id: op('srs.notes.card-type'),
      method: 'POST',
      pattern: '$kSrsCtlRoot/notes/batch/card-type',
      summary:
          'Batch-set the card type of Lapis / Fushi-card notes (the '
          'Is*Card front switches): word (front shows the word only), sentence, '
          'word-and-sentence (word + example sentence, the default for new '
          'cards), click (tap to reveal the sentence), audio, or cloze (the '
          'sentence with the target word blanked out, no audio; Fushi-card '
          'notes only). Notes whose type has no such switch are skipped. Targets: notes (ids) or a search '
          '(q / field / deck, same as ${op('srs.notes.search')}), max '
          '$kSrsCtlBatchNoteLimit '
          'notes. Use dryRun first to preview. Undo writes the old values back.',
      availability: availability,
      risk: OpRisk.write,
      params: <OpParam>[
        OpParam.string(
          'type',
          description: 'Card type.',
          required: true,
          enumValues: <String>[
            for (final CardType t in CardType.values) t.wire,
          ],
        ),
        ..._noteBatchTargetParams(op('srs.notes.search')),
        ...scopeParams,
      ],
      undo: _noteBatchUndo(host, SrsCtlNoteBatch.cardType),
    ),
    OpDescription(
      id: op('srs.notes.set-field'),
      method: 'POST',
      pattern: '$kSrsCtlRoot/notes/batch/set-field',
      summary:
          'Batch-set one field (by name, resolved per note type) to a value; an '
          'empty value clears it. Notes whose type has no such field are skipped. '
          'Targets: notes (ids) or a search (q / field / deck), max '
          '$kSrsCtlBatchNoteLimit notes. Use dryRun first. Undo writes the old '
          'values back.',
      availability: availability,
      risk: OpRisk.write,
      params: <OpParam>[
        OpParam.string(
          'targetField',
          description: 'Field name to set (e.g. "Hint", "IsClickCard").',
          required: true,
        ),
        OpParam.string(
          'value',
          description: 'New value (HTML allowed); empty / omitted clears it.',
        ),
        ..._noteBatchTargetParams(op('srs.notes.search')),
        ...scopeParams,
      ],
      undo: _noteBatchUndo(host, SrsCtlNoteBatch.setField),
    ),
    OpDescription(
      id: op('srs.notes.find-replace'),
      method: 'POST',
      pattern: '$kSrsCtlRoot/notes/batch/find-replace',
      summary:
          'Batch find & replace in note fields (like Anki\'s Find and Replace), '
          'on the raw field HTML. targetField limits it to one field (default: '
          'all fields). With regex, find is a regular expression and replace may '
          'use \$1 / \${name}. Targets: notes (ids) or a search (q / field / '
          'deck), max $kSrsCtlBatchNoteLimit notes. Use dryRun first. Undo '
          'writes the old values back.',
      availability: availability,
      risk: OpRisk.write,
      params: <OpParam>[
        OpParam.string(
          'find',
          description: 'Text / regex to find.',
          required: true,
        ),
        OpParam.string('replace', description: 'Replacement (may be empty).'),
        OpParam.string(
          'targetField',
          description: 'Only this field (name); omit for all fields.',
        ),
        OpParam.boolean('regex', description: 'find is a regular expression.'),
        OpParam.boolean(
          'caseSensitive',
          description: 'Case-sensitive match (default true).',
        ),
        ..._noteBatchTargetParams(op('srs.notes.search')),
        ...scopeParams,
      ],
      undo: _noteBatchUndo(host, SrsCtlNoteBatch.findReplace),
    ),
  ];
}

/// 批量改笔记的目标与预演参数（三条路由共用）。
List<OpParam> _noteBatchTargetParams(String searchOp) => <OpParam>[
  OpParam.stringList(
    'notes',
    description: 'Note ids to edit (from $searchOp). Or give q instead.',
  ),
  OpParam.string(
    'q',
    description:
        'Anki search selecting the notes to edit (e.g. "deck:Japanese '
        'IsWordAndSentenceCard: IsClickCard:").',
  ),
  OpParam.string(
    'field',
    description: 'With q: match notes whose this field contains q (no syntax).',
  ),
  OpParam.string('deck', description: 'With q: only this deck (full name).'),
  OpParam.boolean(
    'dryRun',
    description: 'Only preview: count, skipped notes and sample changes.',
  ),
];

// ─────────────────────────────────────────────────────────────────────────
// 撤销
// ─────────────────────────────────────────────────────────────────────────

/// 撤销结果 → 操作目录的撤销结果：全部撤回 = done；一处都没撤成 = superseded；撤回了一部分 = partial。
/// 没撤成的字段键（之后被别处改过、保留了现值）列进 message，AI / 操作记录 / `fushi_cli ai undo` 都看得到。
OpUndoOutcome srsUndoOutcome(SrsEditUndoResult r) {
  if (r.complete) return const OpUndoOutcome.done();
  const int shown = 20;
  final String kept = <String>[
    for (final SrsEditUndoKept k in r.kept.take(shown))
      '${k.kind.wire}/${k.entityId} ${k.key} = ${jsonEncode(k.current)}',
    if (r.kept.length > shown) '……另 ${r.kept.length - shown} 处',
  ].join('；');
  final String message = '${r.kept.length} 处之后被别处改过，保留了现值：$kept';
  return r.reverted == 0
      ? OpUndoOutcome.superseded(message)
      : OpUndoOutcome.partial(message);
}

/// SRS 写操作的统一撤销（语义见 `package:fushi_engine/srs/srs_edit_undo.dart`）：路由在
/// [SrsDbStore.undoable] 里写入、把撤销凭据挂在 [srsCtlUndo]；载荷 = `undo`（凭据，含每个键的改前 / 改后与
/// dot）+ [show] 给人看的字段；撤销 = [SrsDbStore.revertEdits]，只还原之后没被别人动过的键。
///
/// [legacy]：这一版之前记下的载荷（没有 `undo` 键）换成没有 dot 的凭据，内核只能按值核对。
OpUndo srsCtlEditUndo(
  SrsCtlHost host, {
  required Set<String> ownedFields,
  required Map<String, Object?> Function(CtlCall call, Object? result) show,
  required String Function(Map<String, Object?> payload) describe,
  SrsEditUndo Function(Map<String, Object?> payload)? legacy,
}) => opCustomUndo(
  ownedFields: ownedFields,
  // 凭据是空的 = 这次没有改动任何键：由 [OpUndo.revert] 统一判（旧载荷换出来的空凭据
  // 不算「已撤销」，那一代的形状可能读不出改动）。
  affectedFields: opUndoFieldsWhen(
    (Map<String, Object?> p) => !(_editCredential(p, legacy)?.isEmpty ?? false),
    ownedFields,
  ),
  payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
      <String, Object?>{
        ...show(call, result),
        'undo': (srsCtlUndo[call] ?? SrsEditUndo.empty).toJson(),
        kSrsCtlProfileParam: ?srsCtlProfileOf(call),
      },
  describe: describe,
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final SrsEditUndo? undo = _editCredential(payload, legacy);
    if (undo == null) {
      // 早期合并载荷没记删除时刻、哪些卡实际挂了前身。不能拿库里的现值当预期。
      return const OpUndoOutcome.superseded('旧合并记录缺少写入凭据，保留现值');
    }
    if (undo.items.any((SrsEditUndoItem i) => !_ownsEdit(fields, payload, i))) {
      return const OpUndoOutcome.superseded('撤销凭据超出操作的字段范围，保留现值');
    }
    final SrsCtlTarget target = await _reopen(host, payload);
    return srsUndoOutcome(await target.store.revertEdits(undo));
  }),
);

/// 载荷里的撤销凭据：现行格式在 `undo` 键下，之前的载荷经 [legacy] 换算；两样都没有
/// 返回 null。
SrsEditUndo? _editCredential(
  Map<String, Object?> payload,
  SrsEditUndo Function(Map<String, Object?> payload)? legacy,
) => payload.containsKey('undo')
    ? SrsEditUndo.fromJson(payload['undo'])
    : legacy?.call(payload);

/// 动态键的声明限定到键族，裁决操作还须匹配原冲突的种类、实体和字段。
/// 先验整份凭据，不能因混入其他操作的键而只拆开半份合并。
bool _ownsEdit(
  Set<String> fields,
  Map<String, Object?> payload,
  SrsEditUndoItem i,
) {
  if (fields.contains('conflict.flag') || fields.contains('conflict.setting')) {
    return i.kind.wire == payload['kind'] &&
        i.entityId == payload['entity'] &&
        i.key == payload['key'] &&
        fields.contains('conflict.${srsFieldClassOf(i.kind, i.key).name}');
  }
  if (fields.contains('entity.deleted')) {
    return i.kind.wire == payload['entityKind'] &&
        i.entityId == payload['entity'] &&
        i.key == SrsFieldKeys.deleted;
  }
  final String field = '${i.kind.wire}.${i.key}';
  for (final String owned in fields) {
    if (owned.endsWith('/*')) {
      final String prefix = owned.substring(0, owned.length - 1);
      if (field.startsWith(prefix) && field.length > prefix.length) return true;
    } else if (owned == field) {
      return true;
    }
  }
  return false;
}

/// 撤销时回到执行那次作用的那份库（载荷里的 [kSrsCtlProfileParam]；单库宿主没有这个键 = null）。
Future<SrsCtlTarget> _reopen(SrsCtlHost host, Map<String, Object?> payload) =>
    host.open(switch (payload[kSrsCtlProfileParam]) {
      final String profile => profile,
      _ => null,
    });

Map<String, Object?> _map(Object? raw) => raw is Map
    ? <String, Object?>{
        for (final MapEntry<Object?, Object?> e in raw.entries)
          '${e.key}': e.value,
      }
    : <String, Object?>{};

SrsEntityKind _kindOf(Map<String, Object?> payload, String key) =>
    srsCtlEntityKind('${payload[key]}');

/// 批量改笔记：撤销 = 实际写下的字段写回原值（之后又被改过的保留现值）。
OpUndo _noteBatchUndo(SrsCtlHost host, SrsCtlNoteBatch op) => srsCtlEditUndo(
  host,
  ownedFields: const <String>{'note.f/*'},
  show: (CtlCall call, Object? result) => <String, Object?>{
    'notes': (srsCtlUndo[call] ?? SrsEditUndo.empty).entityCount,
  },
  describe: (Map<String, Object?> p) => '${op.wire}：${p['notes'] ?? 0} 条笔记',
  legacy: (Map<String, Object?> p) =>
      srsLegacyNoteFieldUndo(<SrsNoteFieldChange>[
        if (p['changes'] case final List<Object?> raw)
          for (final Object? c in raw) ?SrsNoteFieldChange.fromJson(c),
      ]),
);

/// 被扣住的删除选「删除」→ 撤销 = 写回 `deleted = null`（复活）；之后已被恢复 / 重新删除的不动。
OpUndo _heldDeleteUndo(SrsCtlHost host) => srsCtlEditUndo(
  host,
  ownedFields: const <String>{'entity.deleted'},
  show: (CtlCall call, Object? result) => <String, Object?>{
    'entityKind': _map(result)['entityKind'],
    'entity': _map(result)['entity'],
  },
  describe: (Map<String, Object?> p) => '已删除 ${p['entityKind']}/${p['entity']}',
  legacy: (Map<String, Object?> p) => SrsEditUndo(<SrsEditUndoItem>[
    SrsEditUndoItem(
      kind: _kindOf(p, 'entityKind'),
      entityId: '${p['entity']}',
      key: SrsFieldKeys.deleted,
      before: null,
      after: p['deletedAt'],
    ),
  ]),
);

/// 标志 / 设置类冲突 → 撤销 = 写回裁决前生效的值。
OpUndo _fieldResolveUndo(SrsCtlHost host) => srsCtlEditUndo(
  host,
  ownedFields: const <String>{'conflict.flag', 'conflict.setting'},
  show: (CtlCall call, Object? result) => _map(result),
  describe: (Map<String, Object?> p) =>
      '${p['kind']}/${p['entity']} ${p['key']}：${jsonEncode(p['previous'])} → ${jsonEncode(p['value'])}',
  legacy: (Map<String, Object?> p) => SrsEditUndo(<SrsEditUndoItem>[
    SrsEditUndoItem(
      kind: _kindOf(p, 'kind'),
      entityId: '${p['entity']}',
      key: '${p['key']}',
      before: p['previous'],
      after: p['value'],
    ),
  ]),
);

/// 重复笔记合并 → 撤销 = 拆开：保留笔记被补上的字段写回原值、标签按差量撤、保留卡上新挂的前身链接
/// （`historyFrom/<被吸收卡>`）写回原值（血统只认 true）、被吸收的笔记恢复；之后被别处改过的键保留现值。
OpUndo _mergeUndo(SrsCtlHost host) => srsCtlEditUndo(
  host,
  ownedFields: const <String>{
    'note.f/*',
    'note.tags',
    'note.deleted',
    'card.historyFrom/*',
  },
  show: (CtlCall call, Object? result) => <String, Object?>{
    'keep': _map(result)['keep'],
    'absorb': _map(result)['absorbed'],
  },
  describe: (Map<String, Object?> p) =>
      '${opUndoStrings(p['absorb']).join(', ')} → ${p['keep']}',
);

/// 「不是重复」→ 撤销 = notDup 记录写回原值（之后被改过的保留现值）。
OpUndo _dismissUndo(SrsCtlHost host) => srsCtlEditUndo(
  host,
  ownedFields: const <String>{'note.notDup/*'},
  show: (CtlCall call, Object? result) => <String, Object?>{
    'notes': _map(result)['dismissed'],
  },
  describe: (Map<String, Object?> p) =>
      '不是重复：${opUndoStrings(p['notes']).join(', ')}',
  legacy: (Map<String, Object?> p) {
    final List<String> notes = opUndoStrings(p['notes']);
    final Map<String, Object?> prior = _map(p['prior']);
    return SrsEditUndo(<SrsEditUndoItem>[
      for (final String a in notes)
        for (final String b in notes)
          if (a != b && prior['$a/$b'] != true)
            SrsEditUndoItem(
              kind: SrsEntityKind.note,
              entityId: a,
              key: SrsDuplicateNotes.notDuplicateKey(b),
              before: prior['$a/$b'] ?? false,
              after: true,
            ),
    ]);
  },
);

/// 复习操作同时挂在 app 和多档案服务端。单库保留声明实例，服务端只补前缀和作用域。
OpSpec srsScopedSpec(OpSpec spec, String prefix, List<OpParam> scope) {
  if (prefix.isEmpty && scope.isEmpty) return spec;
  assert(!spec.raw);
  return OpSpec(
    id: '$prefix${spec.id}',
    method: spec.method,
    pattern: spec.pattern,
    summary: spec.summary,
    params: <OpParam>[...spec.params, ...scope],
    risk: spec.risk,
    longRunning: spec.longRunning,
    needsUi: spec.needsUi,
    confirm: spec.confirm,
    sensitiveResult: spec.sensitiveResult,
    installsCode: spec.installsCode,
    requiresReady: spec.requiresReady,
    inProcessOnly: spec.inProcessOnly,
    exposeToAgent: spec.exposeToAgent,
    paths: spec.paths,
  );
}

/// 冲突中心的裁决与重复笔记的处理（被扣住的删除、被覆盖的设置 / 标志、合并、标记不是重复），与页面按钮同一组
/// store 方法。写操作都记撤销凭据；「保留」回不到待定状态，不可撤销，要用户表态。
Iterable<FushiOp> srsConflictOps(
  SrsCtlHost host, {
  required String idPrefix,
  required List<OpParam> scopeParams,
  OpAvailability Function()? availability,
}) sync* {
  OpSpec scoped(OpSpec spec) => srsScopedSpec(spec, idPrefix, scopeParams);

  // 以删除为准：墓碑，内容仍在日志里；撤销 = 追加一条 deleted = null 的恢复。
  yield scoped(SrsConflictOps.heldDelete).bind(
    availability: availability,
    handler: (OpArgs args) async {
      final SrsDbStore store = (await srsCtlOpen(host, args)).store;
      final String id = _heldId(args);
      final (Map<String, Object?>? held, SrsEditUndo undo) = await store
          .undoable(() => store.resolveHeldIfPresent(id, delete: true));
      srsCtlUndo[args] = undo;
      if (held == null) return _alreadyResolved(id);
      final SrsEntityKind kind =
          SrsEntityKind.tryParse(held['entityKind'] as String?) ??
          (throw CtlFailure.conflict('冲突项的实体类型不认识：${held['entityKind']}'));
      final String entity = held['entity'] as String? ?? '';
      return <String, Object?>{
        'conflict': held['id'],
        'entityKind': kind.wire,
        'entity': entity,
        'deleted': true,
        'deletedAt': (await store.entityEdits(
          kind,
          entity,
        )).value(SrsFieldKeys.deleted),
      };
    },
    undo: _heldDeleteUndo(host),
  );
  yield scoped(SrsConflictOps.heldKeep).bind(
    availability: availability,
    gates: <OpParam, OpGateRule>{
      SrsConflictOps.confirm: OpGateRule(
        refusal: () => const CtlFailure.badRequest(
          '「保留」会让另一台设备的删除作废、冲突项不再出现，需要确认（confirm: true / --yes）',
        ),
      ),
    },
    handler: (OpArgs args) async {
      final SrsDbStore store = (await srsCtlOpen(host, args)).store;
      final String id = _heldId(args);
      final Map<String, Object?>? held = await store.resolveHeldIfPresent(
        id,
        delete: false,
      );
      if (held == null) return _alreadyResolved(id);
      return <String, Object?>{
        'conflict': held['id'],
        'entityKind': held['entityKind'],
        'entity': held['entity'],
        'deleted': false,
      };
    },
  );
  // 「确认」= 写当前值，「改回」= 写被覆盖的值（页面的两个按钮）。
  yield scoped(SrsConflictOps.fieldResolve).bind(
    availability: availability,
    handler: (OpArgs args) async {
      final SrsDbStore store = (await srsCtlOpen(host, args)).store;
      final SrsEntityKind kind = srsCtlEntityKind(
        args.requiredText(SrsConflictOps.kind),
      );
      final String entity = args.requiredText(SrsConflictOps.entity);
      final String key = args.requiredText(SrsConflictOps.key);
      final String keep = args.requiredText(SrsConflictOps.keep);
      SrsRegister? reg;
      for (final (SrsEntityKind k, String id, SrsRegister r)
          in await store.syncConflicts(entity: (kind: kind, id: entity))) {
        if (k == kind && id == entity && r.key == key) reg = r;
      }
      if (reg == null) {
        throw CtlFailure.notFound(
          '没有这项冲突：${kind.wire}/$entity/$key（srs conflicts 查看）',
        );
      }
      final Object? previous = reg.winner!.value;
      final Object? value = keep == 'current'
          ? previous
          : reg.visibleLosers.first.value;
      srsCtlUndo[args] = (await store.undoable(
        () => store.resolveConflict(kind, entity, key, value),
      )).$2;
      return <String, Object?>{
        'kind': kind.wire,
        'entity': entity,
        'key': key,
        'keep': keep,
        'value': value,
        'previous': previous,
      };
    },
    undo: _fieldResolveUndo(host),
  );
  // 把 absorb 并进 keep：复习历史并入保留卡、空字段补齐、标签取并集、被吸收者墓碑化。
  yield scoped(SrsDuplicateOps.merge).bind(
    availability: availability,
    handler: (OpArgs args) async {
      final String keep = args.requiredText(SrsDuplicateOps.keep);
      final List<String> absorb = <String>[
        for (final String id in args.strings(SrsDuplicateOps.absorb))
          if (id != keep) id,
      ];
      if (absorb.isEmpty) {
        throw const CtlFailure.badRequest('absorb 至少给一条与 keep 不同的笔记');
      }
      final SrsDbStore store = (await srsCtlOpen(host, args)).store;
      final SrsMergeReport report;
      try {
        final (SrsMergeReport r, SrsEditUndo undo) = await store.undoable(
          () => store.mergeNotes(keepId: keep, absorbIds: absorb),
        );
        report = r;
        srsCtlUndo[args] = undo;
      } on SrsMergeRejected catch (e) {
        throw switch (e.reason) {
          SrsMergeRejectReason.noteMissing => CtlFailure.notFound(e.message),
          SrsMergeRejectReason.differentNoteTypes => CtlFailure.badRequest(
            e.message,
          ),
        };
      }
      final SrsNoteView? kept = await store.note(keep);
      return <String, Object?>{
        'keep': keep,
        'absorbed': absorb,
        'linkedCards': report.linkedCards,
        'unmatchedCards': report.unmatchedCards,
        if (kept != null) 'fields': kept.fields,
        if (kept != null) 'tags': kept.tags,
      };
    },
    undo: _mergeUndo(host),
  );
  // 两两写 notDup 记录，之后不再建议这组。
  yield scoped(SrsDuplicateOps.dismiss).bind(
    availability: availability,
    handler: (OpArgs args) async {
      final List<String> notes = args
          .strings(SrsDuplicateOps.notes)
          .toSet()
          .toList();
      if (notes.length < 2) {
        throw const CtlFailure.badRequest('notes 至少给两条笔记');
      }
      final SrsDbStore store = (await srsCtlOpen(host, args)).store;
      // 只问存不存在：读笔记缓存行，不物化（BUG-6013）。
      final Map<String, SrsNoteState> states = await store.noteStates(notes);
      for (final String id in notes) {
        if (states[id] == null) throw CtlFailure.notFound('没有这条笔记：$id');
      }
      srsCtlUndo[args] = (await store.undoable(
        () => store.dismissDuplicates(notes),
      )).$2;
      return <String, Object?>{'dismissed': notes};
    },
    undo: _dismissUndo(host),
  );
}

String _heldId(OpArgs args) {
  final String id = args.requiredText(SrsConflictOps.id);
  // 内核 conflict_id 是 32 个小写十六进制字符。拼错格式的路径仍报 404。
  if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(id)) {
    throw CtlFailure.notFound('没有这项被扣住的删除：$id（srs conflicts 查看）');
  }
  return id;
}

Map<String, Object?> _alreadyResolved(String id) => <String, Object?>{
  'conflict': id,
  'alreadyResolved': true,
};

/// 与冲突中心使用相同的待决索引、写锁与撤销凭据。只有显式 all 才扩大至全部删除冲突。
FushiOp srsPendingResolveOp(
  SrsCtlHost host, {
  required String idPrefix,
  required List<OpParam> scopeParams,
  OpAvailability Function()? availability,
}) => srsScopedSpec(SrsPendingOps.resolve, idPrefix, scopeParams).bind(
  availability: availability,
  handler: (OpArgs args) async {
    final String decision = args.requiredText(SrsPendingOps.decision);
    final bool all = args.boolean(SrsPendingOps.all) ?? false;
    final Set<String> notes = args.strings(SrsPendingOps.notes).toSet();
    if (all
        ? args.body.containsKey('notes') || args.query.containsKey('notes')
        : notes.isEmpty) {
      throw const CtlFailure.badRequest(
        '请选择全部待裁决的删除（all: true）或指定非空 notes，不能同时提供',
      );
    }
    final SrsDbStore store = (await srsCtlOpen(host, args)).store;
    final SrsEditUndo undo = await srsDecidePendingDeletes(
      store,
      ids: all ? null : notes,
      delete: decision == 'delete',
    );
    srsCtlUndo[args] = undo;
    return <String, Object?>{
      'decision': decision,
      'resolved': undo.entityCount,
      if (!all) 'skipped': notes.length - undo.entityCount,
    };
  },
  undo: srsCtlEditUndo(
    host,
    // 只写待裁决笔记的删除态：确认删除写删除时刻，保留写 null。
    ownedFields: const <String>{'note.${SrsFieldKeys.deleted}'},
    show: (CtlCall call, Object? result) => _map(result),
    describe: (Map<String, Object?> p) =>
        '${p['decision'] == 'delete' ? '删除' : '保留'}了 ${p['resolved']} 条待裁决笔记',
  ),
);

/// 已删除的笔记（srs_trash.dart）：清单、恢复（可撤销）、永久删除。与「已删除的笔记」页同一份实现。独占媒体不在这里当场
/// 收：记成候选，由这份库下次维护时收。
Iterable<FushiOp> srsTrashOps(
  SrsCtlHost host, {
  required String idPrefix,
  required List<OpParam> scopeParams,
  OpAvailability Function()? availability,
}) sync* {
  Future<List<String>> targets(SrsDbStore store, OpArgs args) async {
    final bool all = args.boolean(SrsTrashOps.all) ?? false;
    final List<String> notes = args.strings(SrsTrashOps.notes);
    if (all == notes.isNotEmpty) {
      throw const CtlFailure.badRequest(
        '请选择全部已删除的笔记（all: true）或指定非空 notes，不能同时提供',
      );
    }
    return all ? srsTrashIds(store) : notes.toSet().toList();
  }

  yield srsScopedSpec(SrsTrashOps.list, idPrefix, scopeParams).bind(
    availability: availability,
    handler: (OpArgs args) async {
      final SrsDbStore store = (await srsCtlOpen(host, args)).store;
      final SrsTrashPage page = await store.trash(
        limit: math.min(
          args.integer(SrsTrashOps.limit) ?? 50,
          SrsTrashOps.maxLimit,
        ),
        offset: args.integer(SrsTrashOps.offset) ?? 0,
      );
      final SrsDeckTree tree = await store.deckTree();
      return <String, Object?>{
        'total': page.total,
        'notes': <Object?>[
          for (final SrsTrashEntry e in page.entries)
            <String, Object?>{
              'id': e.noteId,
              'label': e.label,
              'deck': tree.effectiveDeckNameOf(
                e.deckId ?? '',
                fallback: store.defaultDeckId,
              ),
              'deletedAt': _trashMoment(e.deletedAt),
              if (e.hasMedia) 'mediaKeptUntil': _trashMoment(e.mediaKeptUntil),
            },
        ],
      };
    },
  );
  yield srsScopedSpec(SrsTrashOps.restore, idPrefix, scopeParams).bind(
    availability: availability,
    handler: (OpArgs args) async {
      final SrsDbStore store = (await srsCtlOpen(host, args)).store;
      final List<String> notes = await targets(store, args);
      final SrsEditUndo undo = await srsRestoreTrashUndoable(store, notes);
      srsCtlUndo[args] = undo;
      return <String, Object?>{
        'restored': undo.entityCount,
        'skipped': notes.length - undo.entityCount,
      };
    },
    undo: srsCtlEditUndo(
      host,
      ownedFields: const <String>{'note.${SrsFieldKeys.deleted}'},
      show: (CtlCall call, Object? result) => _map(result),
      describe: (Map<String, Object?> p) => '恢复了 ${p['restored']} 条已删除的笔记',
    ),
  );
  yield srsScopedSpec(SrsTrashOps.purge, idPrefix, scopeParams).bind(
    availability: availability,
    gates: <OpParam, OpGateRule>{
      // 清掉就找不回来，谁发起都要明说（同 `srs.rebuild.clear`）。
      SrsTrashOps.confirm: OpGateRule(
        refusal: () => const CtlFailure.rejected(
          'confirmation_required: the user has to confirm erasing these notes '
          'for good (confirm: true)',
        ),
      ),
    },
    handler: (OpArgs args) async {
      final SrsDbStore store = (await srsCtlOpen(host, args)).store;
      final List<String> notes = await targets(store, args);
      final SrsTrashPurge r = await srsPurgeTrash(
        store,
        notes,
        kept: (args.boolean(SrsTrashOps.keptLibraries) ?? false)
            ? SrsPurgeKept.clear
            : SrsPurgeKept.leave,
      );
      return <String, Object?>{
        'purged': r.notes,
        'skipped': notes.length - r.notes,
        'keptLibraries': r.keptLibraries,
      };
    },
  );
}

String _trashMoment(int ms) =>
    DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String();

/// 牌组「出卡顺序」三项设置的寄存器键 → 操作参数。读、写、撤销的字段范围都从这里来。
const Map<String, OpParam> kSrsDeckOrderFields = <String, OpParam>{
  SrsFieldKeys.deckNewOrder: SrsDeckOps.newOrder,
  SrsFieldKeys.deckNewMix: SrsDeckOps.newMix,
  SrsFieldKeys.deckReviewOrder: SrsDeckOps.reviewOrder,
};

/// 牌组「出卡顺序」（新卡顺序 / 新卡与复习 / 复习顺序）的读写，与牌组设置页写同一组寄存器。随参数继承：读给实际
/// 生效的值与它来自哪个牌组；跟随上级的牌组写了也不生效，直接拒绝并说明该改哪个（设置页上这三项同样不给改）。
Iterable<FushiOp> srsDeckOrderOps(
  SrsCtlHost host, {
  required String idPrefix,
  required List<OpParam> scopeParams,
  OpAvailability Function()? availability,
}) sync* {
  Map<String, Object?> json(SrsDeckTree tree, String deck) {
    final SrsDeckView owner = tree.paramsOwner(deck);
    return <String, Object?>{
      'deck': deck,
      'name': tree.fullName(deck),
      if (owner.id != deck)
        'inheritedFrom': <String, Object?>{
          'deck': owner.id,
          'name': tree.fullName(owner.id),
        },
      SrsDeckOps.newOrder.name: owner.newCardOrder.wire,
      SrsDeckOps.newMix.name: owner.newCardMix.wire,
      SrsDeckOps.reviewOrder.name: owner.reviewCardOrder.wire,
    };
  }

  yield srsScopedSpec(SrsDeckOps.order, idPrefix, scopeParams).bind(
    availability: availability,
    handler: (OpArgs args) async {
      final SrsDbStore store = (await srsCtlOpen(host, args)).store;
      final SrsDeckTree tree = await store.deckTree();
      return json(
        tree,
        srsCtlResolveDeck(tree, args.requiredText(SrsDeckOps.deck)),
      );
    },
  );
  yield srsScopedSpec(SrsDeckOps.updateOrder, idPrefix, scopeParams).bind(
    availability: availability,
    handler: (OpArgs args) async {
      final Map<String, String> values = <String, String>{
        for (final MapEntry<String, OpParam> f in kSrsDeckOrderFields.entries)
          f.key: ?args.text(f.value),
      };
      if (values.isEmpty) {
        throw CtlFailure.badRequest(
          '至少给一项：${<String>[for (final OpParam p in kSrsDeckOrderFields.values) p.name].join(' / ')}',
        );
      }
      final SrsDbStore store = (await srsCtlOpen(host, args)).store;
      // 判断继承与写入在同一把写锁里：中途不会被别处改成跟随上级。
      return store.runExclusive(() async {
        final SrsDeckTree tree = await store.deckTree();
        final String deck = srsCtlResolveDeck(
          tree,
          args.requiredText(SrsDeckOps.deck),
        );
        final SrsDeckView owner = tree.paramsOwner(deck);
        if (owner.id != deck) {
          throw CtlFailure.badRequest(
            '「${tree.fullName(deck)}」的设置跟随「${tree.fullName(owner.id)}」，请改那个牌组',
          );
        }
        srsCtlUndo[args] = await store.editFieldsUndoable(<SrsFieldChange>[
          for (final MapEntry<String, String> v in values.entries)
            SrsFieldChange(SrsEntityKind.deck, deck, v.key, v.value),
        ]);
        return json(await store.deckTree(), deck);
      });
    },
    undo: srsCtlEditUndo(
      host,
      ownedFields: <String>{
        for (final String key in kSrsDeckOrderFields.keys) 'deck.$key',
      },
      show: (CtlCall call, Object? result) => _map(result),
      describe: (Map<String, Object?> p) => '改了牌组「${p['name']}」的出卡顺序',
    ),
  );
}

/// 「看到了、没查」的词与切词核对（`srs_lookup_exposures.dart`）。原句不出现在回包里。
FushiOp srsLookupExposuresOp(
  SrsCtlHost host, {
  required String idPrefix,
  required List<OpParam> scopeParams,
  OpAvailability Function()? availability,
  Future<List<List<LemmaToken>>?> Function(List<String> texts) tokenize =
      lemmaTokensFor,
}) => srsScopedSpec(SrsLookupOps.exposures, idPrefix, scopeParams).bind(
  availability: availability,
  handler: (OpArgs args) async {
    final SrsDbStore store = (await srsCtlOpen(host, args)).store;
    final int days = args.integer(SrsLookupOps.days) ?? 30;
    final int fromMs = DateTime.now()
        .subtract(Duration(days: days))
        .millisecondsSinceEpoch;
    final List<SrsLookupEvent> events = await store
        .lookupEventsAll(fromMs: fromMs, withContext: true)
        .toList();
    final List<String> sentences = <String>{
      for (final SrsLookupEvent e in events) ?e.context?.sentence,
    }.toList();
    final Map<String, List<LemmaToken>> tokensOf = <String, List<LemmaToken>>{};
    for (int i = 0; i < sentences.length;) {
      final List<String> batch = <String>[];
      int chars = 0;
      while (i < sentences.length &&
          (batch.isEmpty ||
              chars + sentences[i].length <= kLemmaTokensMaxChars)) {
        chars += sentences[i].length;
        batch.add(sentences[i++]);
      }
      final List<List<LemmaToken>>? tokens = await tokenize(batch);
      if (tokens == null) {
        throw const CtlFailure.rejected('没有可用的词典，切不了词');
      }
      for (int k = 0; k < batch.length; k++) {
        tokensOf[batch[k]] = tokens[k];
      }
    }
    final SrsColumns notes = await store.noteColumns(const <String>[
      'term_key',
    ]);
    final SrsStringColumn term = notes.strings('term_key');
    final SrsLookupExposures out = inferSrsLookupExposures(
      events,
      tokensOf: tokensOf,
      cardWords: <String>{for (int r = 0; r < notes.rows; r++) term[r]},
    );
    final Map<String, int> counts = <String, int>{};
    for (final ({String word, int atMs}) u in out.unlooked) {
      counts.update(u.word, (int n) => n + 1, ifAbsent: () => 1);
    }
    return <String, Object?>{
      'days': days,
      'lookups': events.length,
      'sentences': out.sentences,
      'splitChecked': out.checked,
      'splitAgreed': out.agreed,
      'unlooked': counts,
    };
  },
);

/// 与 AnkiConnect 共用字段转换和事务，按控制通道当前库记入既有撤销账本。
Iterable<FushiOp> srsModelOps(
  SrsCtlHost host, {
  required String idPrefix,
  required List<OpParam> scopeParams,
  OpAvailability Function()? availability,
}) sync* {
  for (final OpSpec op in const <OpSpec>[
    SrsModelOps.templates,
    SrsModelOps.styling,
    SrsModelOps.updateTemplates,
    SrsModelOps.updateStyling,
  ]) {
    final bool styling =
        op == SrsModelOps.styling || op == SrsModelOps.updateStyling;
    final bool write = op.risk == OpRisk.write;
    yield srsScopedSpec(op, idPrefix, scopeParams).bind(
      availability: availability,
      handler: (OpArgs args) async {
        final SrsDbStore store = (await srsCtlOpen(host, args)).store;
        try {
          if (!write) {
            return await srsReadModel(
              store,
              args.requiredText(SrsModelOps.modelName),
              styling: styling,
            );
          }
          final Map<String, Object?> model = args.object(SrsModelOps.model)!;
          final SrsEditUndo undo = await srsUpdateModel(
            store,
            model,
            styling: styling,
          );
          srsCtlUndo[args] = undo;
          return <String, Object?>{
            'name': model['name'],
            'changed': undo.items.length,
          };
        } on SrsModelError catch (e) {
          throw CtlFailure.badRequest(e.message);
        }
      },
      undo: write
          ? srsCtlEditUndo(
              host,
              // 样式只写 notetype 的 css；模板按模板 id 写 tmplDef/<id>。
              ownedFields: styling
                  ? const <String>{'notetype.${SrsFieldKeys.css}'}
                  : const <String>{'notetype.tmplDef/*'},
              show: (CtlCall call, Object? result) => _map(result),
              describe: (Map<String, Object?> p) =>
                  '更新了 ${p['name']} 的${styling ? '样式' : '模板'}',
            )
          : null,
    );
  }
}
