import 'dart:convert';

import 'package:args/args.dart';

import 'package:fushi_cli/src/cli_output.dart' show jsonLine;
import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/op_routes.dart';
import 'package:fushi_cli/src/ops/specs/srs_model_ops.dart';
import 'package:fushi_cli/src/ops/specs/srs_pending_ops.dart';

/// `fushi_cli srs …`：复习：牌组 / 笔记 / 统计 / 冲突 / 重复笔记合并（路由在 engine `packages/fushi_engine/lib/srs/srs_ctl_routes.dart`，app 侧装配见 `fushi/lib/src/ops/ctl_srs_routes.dart`）。
///
/// 云同步（书 / 进度）中途的冲突走 `sync run --conflicts <策略>`（data_commands.dart）。
const List<CtlCommandGroup> srsCommandGroups = <CtlCommandGroup>[
  CtlCommandGroup(
    name: 'srs',
    summary: '复习：牌组、笔记搜索、统计、同步冲突中心、重复笔记合并',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'decks',
        summary: '列出牌组（父在前）与今天的新卡 / 学习 / 到期数',
        build: _buildDecks,
        render: _renderDecks,
      ),
      CtlCommandSpec(
        name: 'notes',
        summary: '搜索笔记 / 卡片（Anki 搜索语法；--field 按字段包含）',
        usage: '[查询...]',
        configure: _configureNotes,
        build: _buildNotes,
        render: _renderNotes,
      ),
      CtlCommandSpec(
        name: 'note',
        summary: '看一条笔记：全部字段、标签、卡片',
        usage: '<noteId>',
        build: _buildNote,
        render: _renderNote,
      ),
      CtlCommandSpec(
        name: 'stats',
        summary: '复习统计（与统计页同源）：今日、到期、卡片状态、30 天保留率、连续天数',
        configure: _configureStats,
        build: _buildStats,
        render: _renderStats,
      ),
      CtlCommandSpec(
        name: 'conflicts',
        summary: '冲突中心：被扣住的删除、被覆盖的设置 / 标志、待裁决笔记、疑似重复',
        build: _buildConflicts,
        render: _renderConflicts,
      ),
      CtlCommandSpec(
        name: 'model-templates',
        summary: '读取复习笔记类型的正反面模板',
        usage: '<笔记类型名>',
        op: SrsModelOps.templates,
        call: _readModel,
        render: renderCtlJson,
      ),
      CtlCommandSpec(
        name: 'model-styling',
        summary: '读取复习笔记类型的 CSS',
        usage: '<笔记类型名>',
        op: SrsModelOps.styling,
        call: _readModel,
        render: renderCtlJson,
      ),
      CtlCommandSpec(
        name: 'update-model-templates',
        summary: '按模板名修改正反面，可撤销',
        usage: '<AnkiConnect model JSON（name、templates）>',
        op: SrsModelOps.updateTemplates,
        call: _writeModel,
        render: renderCtlJson,
      ),
      CtlCommandSpec(
        name: 'update-model-styling',
        summary: '替换笔记类型 CSS，可撤销',
        usage: '<AnkiConnect model JSON（name、css）>',
        op: SrsModelOps.updateStyling,
        call: _writeModel,
        render: renderCtlJson,
      ),
      CtlCommandSpec(
        name: 'pending-resolve',
        summary: '批量保留或删除待裁决的删除冲突，跳过字段冲突和已处理项，写入可撤销记录',
        usage: 'keep|delete (--all | --note <id>...)',
        op: SrsPendingOps.resolve,
        configure: _configurePending,
        call: _callPending,
        render: _renderPending,
      ),
      CtlCommandSpec(
        name: 'conflict-delete',
        summary: '被扣住的删除：以删除为准（墓碑，可经 AI 操作记录撤销复活）',
        usage: '<冲突id>',
        build: _buildHeldDelete,
        render: _renderHeld,
      ),
      CtlCommandSpec(
        name: 'conflict-keep',
        summary: '被扣住的删除：保留条目（另一台设备的删除作废，不能撤销；需 --yes）',
        usage: '<冲突id>',
        configure: _configureYes,
        build: _buildHeldKeep,
        render: _renderHeld,
      ),
      CtlCommandSpec(
        name: 'conflict-resolve',
        summary: '被覆盖的设置 / 标志：--keep current（确认当前值）| replaced（改回被覆盖的值）',
        usage: '<kind> <entity> <key>',
        configure: _configureResolve,
        build: _buildResolve,
        render: _renderResolve,
      ),
      CtlCommandSpec(
        name: 'merge',
        summary: '合并重复笔记：其余笔记并进第一条（复习历史合并、空字段补齐）',
        usage: '<保留noteId> <并入noteId...>',
        build: _buildMerge,
        render: _renderMerge,
      ),
      CtlCommandSpec(
        name: 'not-duplicate',
        summary: '标记这些笔记「不是重复」，不再提示合并',
        usage: '<noteId> <noteId...>',
        build: _buildDismiss,
        render: _renderDismiss,
      ),
      CtlCommandSpec(
        name: 'card-type',
        summary:
            '批量设卡型（Lapis / Fushi 卡片正面开关）：word / sentence / word-and-sentence / click / audio',
        usage: '<卡型> (--note <id>... | --q <查询>) [--dry-run]',
        configure: _configureNoteBatch,
        build: _buildCardType,
        render: _renderNoteBatch,
      ),
      CtlCommandSpec(
        name: 'set-field',
        summary: '批量给某个字段设值（--value 省略 = 清空）；类型没有这个字段的笔记跳过',
        usage: '<字段名> [--value <值>] (--note <id>... | --q <查询>) [--dry-run]',
        configure: _configureSetField,
        build: _buildSetField,
        render: _renderNoteBatch,
      ),
      CtlCommandSpec(
        name: 'find-replace',
        summary: '批量查找替换字段原文（--in-field 限定字段，--regex 用正则，替换里 \$1 引用分组）',
        usage:
            '<查找> <替换为> (--note <id>... | --q <查询>) [--in-field 字段] [--regex] [--ignore-case] [--dry-run]',
        configure: _configureFindReplace,
        build: _buildFindReplace,
        render: _renderNoteBatch,
      ),
      CtlCommandSpec(
        name: 'retained',
        summary: '旧版本保留副本（升级时封存的旧库）：大小、到期时间、自动删除的错误',
        build: _buildRetained,
        render: _renderRetained,
      ),
      CtlCommandSpec(
        name: 'retained-delete',
        summary: '立即删除旧版本保留副本（不可撤销：之后不能退回旧版本；先核对新库，核对不过不删；需 --yes）',
        configure: _configureYes,
        build: _buildRetainedDelete,
        render: _renderRetainedDelete,
      ),
      CtlCommandSpec(
        name: 'import-mined',
        summary: '把制卡历史导入当前 profile 的默认牌组（已导入过的跳过；需 --yes）',
        configure: _configureYes,
        build: _buildImportMined,
        render: _renderImportMined,
      ),
    ],
  ),
];

CtlRequestSpec _buildImportMined(CtlCommandContext c) {
  if (!c.flag('yes')) throw const CtlUsageError('导入整份制卡历史请加 --yes');
  return const CtlRequestSpec.post(
    '$_root/import-mined',
    body: <String, Object?>{'confirm': true},
  );
}

String _renderImportMined(Object? data) => data is Map
    ? '已导入 ${data['imported']} 条，跳过 ${data['skipped']} 条（已导入过 / 词形为空）'
    : renderCtlJson(data);

const String _root = '/api/admin/srs';

/// `card-type` 的卡型（app 侧 `SrsCardType.wire`）。
const List<String> kSrsCardTypes = <String>[
  'word',
  'sentence',
  'word-and-sentence',
  'click',
  'audio',
];

/// `conflict-resolve` 的实体类型（app 侧 `SrsEntityKind.wire`）。
const List<String> kSrsEntityKinds = <String>[
  'profile',
  'deck',
  'notetype',
  'note',
  'card',
];

String _seg(String raw) => Uri.encodeComponent(raw);

// ── decks ────────────────────────────────────────────────────────────

CtlRequestSpec _buildDecks(CtlCommandContext c) =>
    const CtlRequestSpec.get('$_root/decks');

String _renderDecks(Object? data) => renderCtlTable(
  data,
  const <(String, String)>[
    ('牌组', 'name'),
    ('新', 'new'),
    ('学习', 'learn'),
    ('到期', 'review'),
    ('总卡数', 'total'),
    ('id', 'id'),
  ],
  listKey: 'decks',
  empty: '（没有牌组）',
);

// ── notes / note ─────────────────────────────────────────────────────

void _configureNotes(ArgParser parser) {
  parser
    ..addOption('field', help: '只在这个字段里找包含查询文本的（不用记搜索语法）')
    ..addOption('deck', help: '只看这个牌组（全名，含子牌组）')
    ..addFlag('cards', negatable: false, help: '按卡片列出（缺省按笔记）')
    ..addOption('limit', help: '最多列出几条（缺省 50）')
    ..addOption('offset', help: '跳过前几条');
}

CtlRequestSpec _buildNotes(CtlCommandContext c) {
  final String query = c.rest.join(' ').trim();
  if (c.option('field') != null && query.isEmpty) {
    throw const CtlUsageError('--field 需要查询文本');
  }
  final int? limit = c.intOption('limit');
  final int? offset = c.intOption('offset');
  if (limit != null && limit <= 0) throw const CtlUsageError('--limit 必须大于 0');
  if (offset != null && offset < 0) throw const CtlUsageError('--offset 不能为负');
  return CtlRequestSpec.get(
    '$_root/notes',
    query: <String, String>{
      if (query.isNotEmpty) 'q': query,
      if (c.option('field') != null) 'field': c.option('field')!,
      if (c.option('deck') != null) 'deck': c.option('deck')!,
      'mode': c.flag('cards') ? 'cards' : 'notes',
      if (limit != null) 'limit': '$limit',
      if (offset != null) 'offset': '$offset',
    },
  );
}

/// 卡片的到期格：按 RWKV 回忆率排队的复习卡（`byRecall`）没有到期日，写明 RWKV 此刻会不会出（`dueNow`）——
/// 空着或照抄存下的天数都会被读成「今天到期 / 某天到期」；其余照 [days]（`notes` 的 `dueInDays` / `note` 不给）。
String _dueCell(Map<Object?, Object?> card, Object? days) =>
    card['byRecall'] == true
    ? switch (card['dueNow']) {
        true => 'RWKV·此刻到期',
        false => 'RWKV·回忆率仍高',
        _ => 'RWKV',
      }
    : days == null
    ? ''
    : '$days';

/// [data] 的 [listKey] 列表每行补一个 `_due` 格（[_dueCell]），给表格的到期列用。
Map<Object?, Object?> _withDueCells(
  Map<Object?, Object?> data,
  String listKey,
  Object? Function(Map<Object?, Object?> row) days,
) => <Object?, Object?>{
  ...data,
  listKey: <Object?>[
    for (final Object? row
        in data[listKey] is List
            ? data[listKey]! as List<Object?>
            : const <Object?>[])
      row is Map
          ? <Object?, Object?>{...row, '_due': _dueCell(row, days(row))}
          : row,
  ],
};

String _renderNotes(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final bool cards = data['mode'] == 'cards';
  final String table = renderCtlTable(
    cards
        ? _withDueCells(
            data,
            'items',
            (Map<Object?, Object?> r) => r['dueInDays'],
          )
        : data,
    cards
        ? const <(String, String)>[
            ('排序字段', 'sortField'),
            ('牌组', 'deck'),
            ('模板', 'template'),
            ('队列', 'queue'),
            ('到期(天)', '_due'),
            ('卡片id', 'cardId'),
            ('笔记id', 'noteId'),
          ]
        : const <(String, String)>[
            ('排序字段', 'sortField'),
            ('笔记类型', 'noteType'),
            ('牌组', 'deck'),
            ('卡数', 'cards'),
            ('标签', 'tags'),
            ('笔记id', 'noteId'),
          ],
    listKey: 'items',
    empty: '（没有匹配的${cards ? '卡片' : '笔记'}）',
  );
  final List<Object?> items = data['items'] is List
      ? data['items']! as List<Object?>
      : const <Object?>[];
  return '共 ${data['total']} 条${items.length < (data['total'] as num? ?? 0) ? '（显示 ${items.length} 条）' : ''}\n$table';
}

CtlRequestSpec _buildNote(CtlCommandContext c) =>
    CtlRequestSpec.get('$_root/notes/${_seg(c.positional(0, 'noteId'))}');

String _renderNote(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final StringBuffer out = StringBuffer()
    ..writeln('${data['id']} · ${data['noteType']}')
    ..writeln(
      [
        if (data['deletedAt'] != null) '已删除',
        if (data['pendingDecision'] == true) '有待裁决的冲突',
        if (data['tags'] is List && (data['tags']! as List<Object?>).isNotEmpty)
          '标签：${(data['tags']! as List<Object?>).join(', ')}',
      ].join(' · '),
    );
  final Object? fields = data['fields'];
  if (fields is Map) {
    for (final MapEntry<Object?, Object?> f in fields.entries) {
      out.writeln('  ${f.key}: ${'${f.value}'.replaceAll('\n', ' ')}');
    }
  }
  out.write(
    renderCtlTable(
      // 这里不给到期天数（`dueDay` 是绝对日序号），只标出按 RWKV 回忆率排队的卡。
      _withDueCells(data, 'cards', (Map<Object?, Object?> _) => null),
      const <(String, String)>[
        ('卡片id', 'id'),
        ('牌组', 'deck'),
        ('队列', 'queue'),
        ('排队', '_due'),
        ('间隔(天)', 'intervalDays'),
        ('复习', 'reps'),
        ('遗忘', 'lapses'),
      ],
      listKey: 'cards',
      empty: '（没有可见卡片）',
    ),
  );
  return out.toString();
}

// ── stats ────────────────────────────────────────────────────────────

void _configureStats(ArgParser parser) {
  parser.addOption('deck', help: '只看这个牌组子树（id 或全名）');
}

CtlRequestSpec _buildStats(CtlCommandContext c) => CtlRequestSpec.get(
  '$_root/stats',
  query: <String, String>{
    if (c.option('deck') != null) 'deck': c.option('deck')!,
  },
);

String _pct(Object? v) => v is num ? '${(v * 100).toStringAsFixed(1)}%' : '—';

String _renderStats(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Map<Object?, Object?> today = data['today'] as Map? ?? const {};
  final Map<Object?, Object?> due = data['due'] as Map? ?? const {};
  final Map<Object?, Object?> cards = data['cards'] as Map? ?? const {};
  final Map<Object?, Object?> ret = data['retention30d'] as Map? ?? const {};
  final Map<Object?, Object?> streak = data['streak'] as Map? ?? const {};
  return <String>[
    if (data['deck'] != null) '牌组：${data['deck']}',
    '今天：复习 ${today['reviews']} 次 · 答对率 ${_pct(today['correctRate'])} · '
        '重来 ${today['again']} / 困难 ${today['hard']} / 良好 ${today['good']} / 简单 ${today['easy']}',
    '到期：今天 ${due['today']} · 明天 ${due['tomorrow']} · 逾期 ${due['overdue']} · 7 天内 ${due['next7Days']}',
    '卡片：新 ${cards['new']} · 学习中 ${cards['learning']} · 重学 ${cards['relearning']} · '
        '年轻 ${cards['young']} · 成熟 ${cards['mature']} · 暂停 ${cards['suspended']} · 共 ${cards['total']}',
    '30 天真实保留率：${_pct(ret['rate'])}（年轻 ${_pct(ret['young'])} · 成熟 ${_pct(ret['mature'])} · ${ret['reviews']} 次）'
        ' · 期望保留率 ${_pct(data['desiredRetention'])}',
    '连续学习：${streak['current']} 天（最长 ${streak['longest']} 天）',
  ].join('\n');
}

// ── retained（旧版本保留副本，D32） ──────────────────────────────────

CtlRequestSpec _buildRetained(CtlCommandContext c) =>
    const CtlRequestSpec.get('$_root/retained');

String _renderRetained(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? copy = data['copy'];
  if (copy != 'sealed') {
    return copy == 'tombstone' ? '保留副本已删除（原位是墓碑）' : '没有旧版本保留副本';
  }
  final Object? due = data['dueAtMs'];
  final Object? error = data['error'];
  return <String>[
    '旧版本保留副本：${data['bytes']} 字节',
    due is int
        ? '到期：${DateTime.fromMillisecondsSinceEpoch(due).toLocal()}（到期后下次开库时自动删除）'
        : '不会自动到期（删除前一直保留）',
    if (error is String && error.isNotEmpty) '自动删除没做成：$error',
  ].join('\n');
}

CtlRequestSpec _buildRetainedDelete(CtlCommandContext c) {
  if (!c.flag('yes')) {
    throw const CtlUsageError('删除旧版本保留副本不可撤销（之后不能再退回旧版本），确认请加 --yes');
  }
  return const CtlRequestSpec.post(
    '$_root/retained/delete',
    body: <String, Object?>{'confirm': true},
  );
}

String _renderRetainedDelete(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  if (data['deleted'] == true) {
    return '已删除保留副本，释放 ${data['freedBytes']} 字节';
  }
  final Object? reason = data['reason'];
  return reason is String && reason.isNotEmpty ? '没有删除：$reason' : '没有可删除的保留副本';
}

// ── conflicts ────────────────────────────────────────────────────────

CtlRequestSpec _buildConflicts(CtlCommandContext c) =>
    const CtlRequestSpec.get('$_root/conflicts');

String _renderConflicts(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final List<String> parts = <String>[];
  final Object? held = data['held'];
  if (held is List && held.isNotEmpty) {
    parts.add(
      '被扣住的删除（srs conflict-delete / conflict-keep <id>）：\n'
      '${renderCtlTable(held, const <(String, String)>[('条目', 'label'), ('类型', 'kind'), ('并发修改', 'others'), ('id', 'id')])}',
    );
  }
  final Object? fields = data['fields'];
  if (fields is List && fields.isNotEmpty) {
    final List<Map<String, Object?>> rows = <Map<String, Object?>>[
      for (final Object? f in fields)
        if (f is Map)
          <String, Object?>{
            'label': f['label'],
            'key': f['key'],
            'current': (f['current'] as Map?)?['value'],
            'replaced': (f['replaced'] as Map?)?['value'],
            'target': '${f['kind']} ${f['entity']} ${f['key']}',
          },
    ];
    parts.add(
      '被覆盖的设置 / 标志（srs conflict-resolve <kind> <entity> <key> --keep current|replaced）：\n'
      '${renderCtlTable(rows, const <(String, String)>[('条目', 'label'), ('键', 'key'), ('当前', 'current'), ('被覆盖', 'replaced'), ('参数', 'target')])}',
    );
  }
  final Object? pending = data['pendingNotes'];
  if (pending is List && pending.isNotEmpty) {
    parts.add(
      '待裁决的笔记（删除冲突可用 srs pending-resolve keep|delete --all，字段冲突在笔记编辑页处理）：\n'
      '${renderCtlTable(pending, const <(String, String)>[('笔记', 'label'), ('原因', 'reason'), ('id', 'id')])}',
    );
  }
  final Object? dups = data['duplicates'];
  if (dups is List && dups.isNotEmpty) {
    final StringBuffer out = StringBuffer(
      '疑似重复（srs merge <保留id> <并入id...> / srs not-duplicate <id...>）：',
    );
    for (final Object? g in dups) {
      if (g is! Map || g['notes'] is! List) continue;
      out.write('\n- ');
      out.write(
        <String>[
          for (final Object? n in g['notes']! as List<Object?>)
            if (n is Map) '${n['label']}（${n['id']}，复习 ${n['reviews']} 次）',
        ].join(' / '),
      );
    }
    parts.add(out.toString());
  }
  return parts.isEmpty ? '没有冲突' : parts.join('\n\n');
}

void _configureYes(ArgParser parser) {
  parser.addFlag('yes', abbr: 'y', negatable: false, help: '确认（这一步不能撤销）');
}

CtlRequestSpec _buildHeldDelete(CtlCommandContext c) => CtlRequestSpec.post(
  '$_root/conflicts/held/${_seg(c.positional(0, '冲突id'))}/delete',
);

CtlRequestSpec _buildHeldKeep(CtlCommandContext c) {
  final String id = c.positional(0, '冲突id');
  if (!c.flag('yes')) {
    throw const CtlUsageError('「保留」会让另一台设备的删除作废、冲突不再出现，确认请加 --yes');
  }
  return CtlRequestSpec.post(
    '$_root/conflicts/held/${_seg(id)}/keep',
    body: const <String, Object?>{'confirm': true},
  );
}

void _configurePending(ArgParser parser) {
  parser
    ..addFlag('all', negatable: false, help: '选择全部待裁决的删除冲突')
    ..addMultiOption('note', help: '笔记 id，可重复');
}

CtlOpCall _callPending(CtlCommandContext c) {
  final String decision = c.positional(0, 'keep|delete');
  final bool all = c.flag('all');
  final List<String> notes = c.multiOption('note');
  if (c.rest.length != 1 ||
      !SrsPendingOps.decision.enumValues!.contains(decision) ||
      all == notes.isNotEmpty ||
      notes.any((String id) => id.trim().isEmpty)) {
    throw const CtlUsageError(
      '用法：srs pending-resolve keep|delete (--all | --note <id>...)',
    );
  }
  return CtlOpCall(
    recordUndo: true,
    args: <String, Object?>{
      SrsPendingOps.decision.name: decision,
      if (all) SrsPendingOps.all.name: true,
      if (!all) SrsPendingOps.notes.name: notes,
    },
  );
}

String _renderPending(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? id = data[kCtlOpsUndoActionIdKey];
  final String action = data['decision'] == 'delete' ? '删除' : '保留';
  final String undo = id == null || data['resolved'] == 0
      ? ''
      : '；撤销：fushi_cli ai undo $id';
  return '已$action ${data['resolved']} 条，跳过 ${data['skipped'] ?? 0} 条$undo';
}

String _renderHeld(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  if (data['alreadyResolved'] == true) return '冲突已处理，本次没有改动';
  return data['deleted'] == true
      ? '已按删除处理：${data['entityKind']} ${data['entity']}'
      : '已保留：${data['entityKind']} ${data['entity']}';
}

void _configureResolve(ArgParser parser) {
  parser.addOption(
    'keep',
    allowed: const <String>['current', 'replaced'],
    help: 'current = 确认当前生效的值；replaced = 改回被覆盖的值',
  );
}

CtlRequestSpec _buildResolve(CtlCommandContext c) {
  final String kind = c.positional(0, 'kind');
  if (!kSrsEntityKinds.contains(kind)) {
    throw CtlUsageError('kind 只能是 ${kSrsEntityKinds.join(' / ')}：$kind');
  }
  final String entity = c.positional(1, 'entity');
  final String key = c.positional(2, 'key');
  final String? keep = c.option('keep');
  if (keep == null) throw const CtlUsageError('缺少 --keep current|replaced');
  return CtlRequestSpec.post(
    '$_root/conflicts/fields/resolve',
    body: <String, Object?>{
      'kind': kind,
      'entity': entity,
      'key': key,
      'keep': keep,
    },
  );
}

String _renderResolve(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  return '${data['kind']} ${data['entity']} ${data['key']} = ${data['value']}'
      '${data['keep'] == 'replaced' ? '（已改回被覆盖的值）' : '（已确认当前值）'}';
}

// ── merge / not-duplicate ────────────────────────────────────────────

CtlRequestSpec _buildMerge(CtlCommandContext c) {
  final String keep = c.positional(0, '保留noteId');
  final List<String> absorb = <String>[
    for (final String id in c.rest.skip(1))
      if (id.trim().isNotEmpty && id.trim() != keep) id.trim(),
  ];
  if (absorb.isEmpty) throw const CtlUsageError('缺少要并入的笔记 <并入noteId...>');
  return CtlRequestSpec.post(
    '$_root/duplicates/merge',
    body: <String, Object?>{'keep': keep, 'absorb': absorb},
  );
}

String _renderMerge(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? absorbed = data['absorbed'];
  return '已把 ${absorbed is List ? absorbed.join(', ') : absorbed} 并进 ${data['keep']}：'
      '${data['linkedCards']} 张卡的复习历史已合并'
      '${(data['unmatchedCards'] as num? ?? 0) > 0 ? '，${data['unmatchedCards']} 张卡没有对应模板（随笔记删除，历史仍在时间线里）' : ''}';
}

CtlRequestSpec _buildDismiss(CtlCommandContext c) {
  final List<String> notes = <String>{
    for (final String id in c.rest)
      if (id.trim().isNotEmpty) id.trim(),
  }.toList();
  if (notes.length < 2) {
    throw const CtlUsageError('至少给两条笔记 <noteId> <noteId...>');
  }
  return CtlRequestSpec.post(
    '$_root/duplicates/dismiss',
    body: <String, Object?>{'notes': notes},
  );
}

String _renderDismiss(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? notes = data['dismissed'];
  return '已标记不是重复：${notes is List ? notes.join(', ') : notes}';
}

// ── 批量改笔记 ───────────────────────────────────────────────────────

void _configureNoteBatch(ArgParser parser) {
  parser
    ..addMultiOption('note', help: '要改的笔记 id（可重复；与 --q 二选一）')
    ..addOption('q', help: '用搜索选笔记（Anki 搜索语法，同 srs notes）')
    ..addOption('field', help: '与 --q 连用：只选这个字段包含查询文本的笔记')
    ..addOption('deck', help: '与 --q 连用：只选这个牌组（全名，含子牌组）')
    ..addFlag('dry-run', negatable: false, help: '只预演：条数、跳过的笔记与改动样例，不写入');
}

void _configureSetField(ArgParser parser) {
  _configureNoteBatch(parser);
  parser.addOption('value', help: '新值（可含 HTML）；省略 = 清空');
}

void _configureFindReplace(ArgParser parser) {
  _configureNoteBatch(parser);
  parser
    ..addOption('in-field', help: '只在这个字段里替换（缺省所有字段）')
    ..addFlag('regex', negatable: false, help: '<查找> 是正则')
    ..addFlag('ignore-case', negatable: false, help: '不区分大小写');
}

/// 目标与预演参数 → body。没给 --note 也没给 --q / --field / --deck 时报用法错（不允许改全库）。
Map<String, Object?> _noteBatchBody(CtlCommandContext c) {
  final List<String> notes = <String>[
    for (final String id in c.multiOption('note'))
      if (id.trim().isNotEmpty) id.trim(),
  ];
  final String? q = c.option('q');
  final String? field = c.option('field');
  final String? deck = c.option('deck');
  if (notes.isEmpty && q == null && deck == null) {
    throw const CtlUsageError('用 --note <id> 或 --q <查询> / --deck 指定要改的笔记');
  }
  if (field != null && q == null) {
    throw const CtlUsageError('--field 需要和 --q 一起用');
  }
  return <String, Object?>{
    if (notes.isNotEmpty) 'notes': notes,
    'q': ?q,
    'field': ?field,
    'deck': ?deck,
    if (c.flag('dry-run')) 'dryRun': true,
  };
}

/// 批量改笔记：真改经操作目录（`/api/admin/ops/call`，op id = `srs.notes.<wire>`）调，与 AI 助手同一条
/// 执行路径——执行后撤销载荷记进操作记录（结果里带 [kCtlOpsUndoActionIdKey]），`fushi_cli ai undo <id>`
/// 或 app 的操作记录页可撤销。预演不写入、不留记录，直接打 `notes/batch/<wire>` 路由。
CtlRequestSpec _noteBatchCall(String wire, Map<String, Object?> args) =>
    args['dryRun'] == true
    ? CtlRequestSpec.post('$_root/notes/batch/$wire', body: args)
    : CtlRequestSpec.post(
        kCtlOpsCallPath,
        body: <String, Object?>{'id': 'srs.notes.$wire', 'args': args},
      );

CtlRequestSpec _buildCardType(CtlCommandContext c) {
  final String type = c.positional(0, '卡型');
  if (!kSrsCardTypes.contains(type)) {
    throw CtlUsageError('卡型只能是 ${kSrsCardTypes.join(' / ')}：$type');
  }
  return _noteBatchCall('card-type', <String, Object?>{
    'type': type,
    ..._noteBatchBody(c),
  });
}

CtlRequestSpec _buildSetField(CtlCommandContext c) =>
    _noteBatchCall('set-field', <String, Object?>{
      'targetField': c.positional(0, '字段名'),
      // 原样传（不 trim）：值里的空白有意义。
      'value': c.args['value'] as String? ?? '',
      ..._noteBatchBody(c),
    });

CtlRequestSpec _buildFindReplace(CtlCommandContext c) {
  final String find = c.positional(0, '查找');
  if (c.rest.length < 2) throw const CtlUsageError('缺少参数 <替换为>（替换成空串写 ""）');
  return _noteBatchCall('find-replace', <String, Object?>{
    'find': find,
    'replace': c.rest[1],
    'targetField': ?c.option('in-field'),
    if (c.flag('regex')) 'regex': true,
    if (c.flag('ignore-case')) 'caseSensitive': false,
    ..._noteBatchBody(c),
  });
}

String _renderNoteBatch(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final bool dryRun = data['dryRun'] == true;
  final Object? actionId = data[kCtlOpsUndoActionIdKey];
  final num changedNotes = data['notes'] as num? ?? 0;
  final String undoHint = actionId != null && changedNotes > 0
      ? '；撤销：fushi_cli ai undo $actionId'
      : '';
  final StringBuffer out = StringBuffer(
    dryRun
        ? '预演：将修改 ${data['notes']} 条笔记（${data['fieldChanges']} 个字段）'
        : '已修改 ${data['notes']} 条笔记（${data['fieldChanges']} 个字段$undoHint）',
  );
  final num conflicts = data['conflicts'] as num? ?? 0;
  if (conflicts > 0) out.write('，$conflicts 条笔记在此期间被别处改过、保留未动');
  final num skipped = data['skipped'] as num? ?? 0;
  if (skipped > 0) out.write('，$skipped 条笔记的类型没有所需字段、已跳过');
  final num unchanged = data['unchanged'] as num? ?? 0;
  if (unchanged > 0) out.write('，$unchanged 条本来就是目标值');
  final Object? sample = data['sample'];
  if (sample is List && sample.isNotEmpty) {
    out.write('\n样例：');
    for (final Object? row in sample) {
      if (row is! Map) continue;
      out.write(
        '\n  ${row['note']}  ${row['field']}: '
        '${jsonLine(row['before'])} → ${jsonLine(row['after'])}',
      );
    }
  }
  return out.toString();
}

CtlOpCall _readModel(CtlCommandContext c) {
  if (c.rest.length != 1) throw const CtlUsageError('请指定一个笔记类型名');
  return CtlOpCall(
    args: <String, Object?>{
      SrsModelOps.modelName.name: c.positional(0, '笔记类型名'),
    },
  );
}

CtlOpCall _writeModel(CtlCommandContext c) {
  if (c.rest.length != 1) throw const CtlUsageError('请提供单个 model JSON 对象');
  final Object? model;
  try {
    model = jsonDecode(c.positional(0, 'model JSON'));
  } on FormatException {
    throw const CtlUsageError('model 不是有效 JSON');
  }
  if (model is! Map<String, Object?> || model['name'] is! String) {
    throw const CtlUsageError('model 必须是含 name 的 JSON 对象');
  }
  return CtlOpCall(
    recordUndo: true,
    args: <String, Object?>{SrsModelOps.model.name: model},
  );
}
