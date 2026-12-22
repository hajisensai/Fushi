import 'dart:convert';

import 'package:args/args.dart';

import 'package:fushi_cli/src/cli_output.dart' show jsonLine, tr;
import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_routes.dart';
import 'package:fushi_cli/src/ops/specs/srs_deck_ops.dart';
import 'package:fushi_cli/src/ops/specs/srs_model_ops.dart';
import 'package:fushi_cli/src/ops/specs/srs_pending_ops.dart';

/// app 与 server admin 共用 engine 的 SRS 路由和同一份命令声明。
/// server 另外还有配置面命令（在服务端登记）；桌面端单独提供制卡历史导入，
/// 删除保留副本的拼法是 retained-delete，服务端是 retained delete。
const List<CtlCommandGroup> srsCommandGroups = <CtlCommandGroup>[
  CtlCommandGroup(
    name: 'srs',
    summary: '复习：牌组、笔记搜索、统计、同步冲突中心、重复笔记合并',
    commands: <CtlCommandSpec>[
      ..._sharedSrsCommands,
      _RetainedDelete('retained-delete'),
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

const String _targets = '(--note <id>... | --q <查询>)';
const String _serverTargets = '(--note <id>... | --query <搜索>)';
const String _serverTargetsEn = '(--note <id>... | --query <search>)';

const List<CtlCommandSpec> serverSrsDataCommands = <CtlCommandSpec>[
  ..._sharedSrsCommands,
  _RetainedDelete('retained delete'),
];

/// 两种拼法走同一个构造器，不互设别名，避免另一端也接受本端的删除语法。
class _RetainedDelete extends CtlCommandSpec {
  const _RetainedDelete(String name)
    : super(
        name: name,
        summary: '立即删除旧版本保留副本（不可撤销：之后不能退回旧版本；先核对新库，核对不过不删；需 --yes）',
        summaryEn:
            'Delete the retained copy now. This checks the current library first and cannot be undone',
        serverUsage: '--yes',
        configure: _configureYes,
        build: _buildRetainedDelete,
        deletion: CtlDeletion.irreversible,
        localizedRender: _renderRetainedDelete,
      );
}

const List<CtlCommandSpec> _sharedSrsCommands = <CtlCommandSpec>[
  CtlCommandSpec(
    name: 'decks',
    summary: '列出牌组（父在前）与今天的新卡 / 学习 / 到期数',
    summaryEn: "Decks (parents first) with today's new / learning / due counts",
    build: _buildDecks,
    localizedRender: _renderDecks,
  ),
  CtlCommandSpec(
    name: 'deck-order',
    summary: '看一个牌组的出卡顺序设置：新卡顺序、新卡与复习、复习顺序',
    summaryEn:
        'Card order settings of a deck: new card order, new / review mix, review order',
    usage: '<牌组全名或 id>',
    usageEn: '<deck name or id>',
    op: SrsDeckOps.order,
    call: _readDeckOrder,
    render: renderCtlJson,
  ),
  CtlCommandSpec(
    name: 'set-deck-order',
    summary: '改一个牌组的出卡顺序设置（没给的不动），可撤销',
    summaryEn:
        'Change the card order settings of a deck, omitted ones are kept (undoable)',
    usage: '<牌组全名或 id> [--new-order <值>] [--new-mix <值>] [--review-order <值>]',
    usageEn:
        '<deck name or id> [--new-order <value>] [--new-mix <value>] [--review-order <value>]',
    op: SrsDeckOps.updateOrder,
    configure: _configureDeckOrder,
    call: _writeDeckOrder,
    render: renderCtlJson,
  ),
  CtlCommandSpec(
    name: 'notes',
    summary: '搜索笔记 / 卡片（Anki 搜索语法；--field 按字段包含）',
    summaryEn:
        'Search notes / cards (Anki search syntax, --field matches a substring)',
    usage: '[查询...]',
    serverUsage:
        '[搜索...] [--field 字段] [--deck 牌组] [--cards] [--limit n] [--offset n]',
    usageEn:
        '[search...] [--field name] [--deck name] [--cards] [--limit n] [--offset n]',
    configure: _configureNotes,
    build: _buildNotes,
    localizedRender: _renderNotes,
  ),
  CtlCommandSpec(
    name: 'note',
    summary: '看一条笔记：全部字段、标签、卡片',
    summaryEn: 'One note with all fields, tags and cards',
    usage: '<noteId>',
    build: _buildNote,
    localizedRender: _renderNote,
  ),
  CtlCommandSpec(
    name: 'stats',
    summary: '复习统计（与统计页同源）：今日、到期、卡片状态、30 天保留率、连续天数',
    summaryEn:
        'Statistics for today, due counts, card states, 30-day retention and streak',
    serverUsage: '[--deck 牌组]',
    usageEn: '[--deck name]',
    configure: _configureStats,
    build: _buildStats,
    localizedRender: _renderStats,
  ),
  CtlCommandSpec(
    name: 'conflicts',
    summary: '冲突中心：被扣住的删除、被覆盖的设置 / 标志、待裁决笔记、疑似重复',
    summaryEn:
        'Conflict center for held deletions, overwritten settings / flags, pending notes and likely duplicates',
    build: _buildConflicts,
    localizedRender: _renderConflicts,
  ),
  CtlCommandSpec(
    name: 'model-templates',
    summary: '读取复习笔记类型的正反面模板',
    summaryEn: 'Read the front / back templates of a review note type',
    usage: '<笔记类型名>',
    usageEn: '<note type name>',
    op: SrsModelOps.templates,
    call: _readModel,
    render: renderCtlJson,
  ),
  CtlCommandSpec(
    name: 'model-styling',
    summary: '读取复习笔记类型的 CSS',
    summaryEn: 'Read the CSS of a review note type',
    usage: '<笔记类型名>',
    usageEn: '<note type name>',
    op: SrsModelOps.styling,
    call: _readModel,
    render: renderCtlJson,
  ),
  CtlCommandSpec(
    name: 'update-model-templates',
    summary: '按模板名修改正反面，可撤销',
    summaryEn: 'Update front / back templates by template name (undoable)',
    usage: '<AnkiConnect model JSON（name、templates）>',
    usageEn: '<AnkiConnect model JSON (name, templates)>',
    op: SrsModelOps.updateTemplates,
    call: _writeModel,
    render: renderCtlJson,
  ),
  CtlCommandSpec(
    name: 'update-model-styling',
    summary: '替换笔记类型 CSS，可撤销',
    summaryEn: 'Replace the note type CSS (undoable)',
    usage: '<AnkiConnect model JSON（name、css）>',
    usageEn: '<AnkiConnect model JSON (name, css)>',
    op: SrsModelOps.updateStyling,
    call: _writeModel,
    render: renderCtlJson,
  ),
  CtlCommandSpec(
    name: 'pending-resolve',
    summary: '批量保留或删除待裁决的删除冲突，跳过字段冲突和已处理项，写入可撤销记录',
    summaryEn:
        'Keep or delete pending note deletions in bulk; field conflicts and resolved items are skipped (undoable)',
    usage: 'keep|delete (--all | --note <id>...)',
    op: SrsPendingOps.resolve,
    configure: _configurePending,
    call: _callPending,
    localizedRender: _renderPending,
  ),
  CtlCommandSpec(
    name: 'conflict-delete',
    summary: '被扣住的删除：以删除为准（墓碑，内容仍在日志里）',
    summaryEn: 'Accept a held deletion (a tombstone, content stays in the log)',
    usage: '<冲突id>',
    usageEn: '<conflict id>',
    build: _buildHeldDelete,
    localizedRender: _renderHeld,
  ),
  CtlCommandSpec(
    name: 'conflict-keep',
    summary: '被扣住的删除：保留条目（另一台设备的删除作废，不能撤销；需 --yes）',
    summaryEn:
        "Keep the item and discard the other device's deletion (cannot be undone)",
    usage: '<冲突id>',
    serverUsage: '<冲突 id> --yes',
    usageEn: '<conflict id> --yes',
    configure: _configureYes,
    build: _buildHeldKeep,
    localizedRender: _renderHeld,
  ),
  CtlCommandSpec(
    name: 'conflict-resolve',
    summary: '被覆盖的设置 / 标志：--keep current（确认当前值）| replaced（改回被覆盖的值）',
    summaryEn:
        'Confirm the current value or restore the overwritten setting / flag',
    usage: '<kind> <entity> <key> --keep current|replaced',
    configure: _configureResolve,
    build: _buildResolve,
    localizedRender: _renderResolve,
  ),
  CtlCommandSpec(
    name: 'merge',
    summary: '合并重复笔记：其余笔记并进第一条（复习历史合并、空字段补齐）',
    summaryEn:
        'Merge duplicates into the first note, joining review history and filling empty fields',
    usage: '<保留noteId> <并入noteId...>',
    usageEn: '<kept note id> <absorbed note id...>',
    build: _buildMerge,
    localizedRender: _renderMerge,
  ),
  CtlCommandSpec(
    name: 'not-duplicate',
    summary: '标记这些笔记「不是重复」，不再提示合并',
    summaryEn:
        'Mark these notes as not duplicates and stop suggesting the merge',
    usage: '<noteId> <noteId...>',
    build: _buildDismiss,
    localizedRender: _renderDismiss,
  ),
  CtlCommandSpec(
    name: 'card-type',
    summary:
        '批量设卡型（Lapis / Fushi 卡片正面开关）：word / sentence / word-and-sentence / click / audio / cloze（只有 Fushi 卡片）',
    summaryEn:
        'Batch-set card type to word / sentence / word-and-sentence / click / audio / cloze (Fushi cards only)',
    usage: '<卡型> $_targets [--dry-run]',
    serverUsage: '<卡型> $_serverTargets [--dry-run]',
    usageEn: '<type> $_serverTargetsEn [--dry-run]',
    configure: _configureNoteBatch,
    build: _buildCardType,
    localizedRender: _renderNoteBatch,
  ),
  CtlCommandSpec(
    name: 'set-field',
    summary: '批量给某个字段设值（--value 省略 = 清空）；类型没有这个字段的笔记跳过',
    summaryEn: 'Batch-set one field (omit --value to clear it)',
    usage: '<字段名> [--value <值>] $_targets [--dry-run]',
    serverUsage: '<字段名> [--value <值>] $_serverTargets [--dry-run]',
    usageEn: '<field name> [--value <value>] $_serverTargetsEn [--dry-run]',
    configure: _configureSetField,
    build: _buildSetField,
    localizedRender: _renderNoteBatch,
  ),
  CtlCommandSpec(
    name: 'find-replace',
    summary: '批量查找替换字段原文（--in-field 限定字段，--regex 用正则，替换里 \$1 引用分组）',
    summaryEn: 'Batch find & replace on the raw field text',
    usage:
        '<查找> <替换为> $_targets [--in-field 字段] [--regex] [--ignore-case] [--dry-run]',
    serverUsage:
        '<查找> <替换为> $_serverTargets [--in-field 字段] [--regex] [--ignore-case] [--dry-run]',
    usageEn:
        '<find> <replace> $_serverTargetsEn [--in-field name] [--regex] [--ignore-case] [--dry-run]',
    configure: _configureFindReplace,
    build: _buildFindReplace,
    localizedRender: _renderNoteBatch,
  ),
  CtlCommandSpec(
    name: 'retained',
    summary: '旧版本保留副本（升级时封存的旧库）：大小、到期时间、自动删除的错误',
    summaryEn: 'Old-version retained copy size, expiry and auto-delete error',
    serverUsage: '[status]',
    build: _buildRetained,
    localizedRender: _renderRetained,
  ),
];

// server ctl 的参数表是平的，桌面端是按子命令挂选项。两边复用同一组选项注册。
void addCtlSrsOptions(ArgParser parser) {
  parser.addOption(
    CtlSurface.server.srsProfileOption!,
    help: tr(
      '要操作的复习库 profile uid（只提供一份时可省）',
      'SRS profile uid (optional when serving a single profile)',
    ),
  );
  _configureNotes(parser, tr);
  _configureYes(parser, tr);
  _configureResolve(parser, tr);
  _allPendingOption(parser, tr);
  _configureDeckOrder(parser, tr);
  _batchOptions(parser, tr, CtlSurface.server.srsQueryOption);
  _valueOption(parser, tr);
  _replaceOptions(parser, tr);
}

String _zh(String zh, String en) => zh;

void _configureNotes(ArgParser parser, [CtlTranslate tr = _zh]) {
  _filters(parser, tr);
  parser
    ..addFlag(
      'cards',
      negatable: false,
      help: tr('按卡片列出（缺省按笔记）', 'List cards (notes by default)'),
    )
    ..addOption('limit', help: tr('最多列出几条（缺省 50）', 'Maximum rows (default 50)'))
    ..addOption('offset', help: tr('跳过前几条', 'Rows to skip'));
}

void _filters(ArgParser parser, CtlTranslate tr) {
  parser.addOption(
    'field',
    help: tr(
      '只匹配这个字段包含搜索文本的笔记',
      'Match notes containing the search text in this field',
    ),
  );
  _configureStats(parser, tr);
}

void _configureStats(ArgParser parser, [CtlTranslate tr = _zh]) {
  parser.addOption(
    'deck',
    help: tr(
      '只看这个牌组（全名，含子牌组；统计也可给 id）',
      'Only this deck (full name including sub-decks, stats also accepts an id)',
    ),
  );
}

void _configureYes(ArgParser parser, [CtlTranslate tr = _zh]) {
  parser.addFlag(
    'yes',
    abbr: 'y',
    negatable: false,
    help: tr('确认（这一步不能撤销）', 'Confirm (this cannot be undone)'),
  );
}

void _configureResolve(ArgParser parser, [CtlTranslate tr = _zh]) {
  parser.addOption(
    'keep',
    allowed: const <String>['current', 'replaced'],
    help: tr(
      'current = 确认当前生效的值；replaced = 改回被覆盖的值',
      'current = confirm the value in effect, replaced = restore the overwritten one',
    ),
  );
}

/// 出卡顺序的选项 → 操作参数；可选值取自操作声明。
const Map<String, OpParam> _deckOrderOptions = <String, OpParam>{
  'new-order': SrsDeckOps.newOrder,
  'new-mix': SrsDeckOps.newMix,
  'review-order': SrsDeckOps.reviewOrder,
};

void _configureDeckOrder(ArgParser parser, [CtlTranslate tr = _zh]) {
  void add(String name, String help) => parser.addOption(
    name,
    allowed: _deckOrderOptions[name]!.enumValues,
    help: help,
  );
  add(
    'new-order',
    tr(
      '新卡顺序：按词频 / 按位置 / 按牌组 / 词频 + 等待（每 4 张里 1 张取加入得最早的）',
      'New card order: by frequency / position / deck, or frequency + waiting (1 in 4 is the oldest)',
    ),
  );
  add(
    'new-mix',
    tr('新卡在复习之后 / 之前 / 穿插', 'New cards after / before / mixed with reviews'),
  );
  add('review-order', tr('复习顺序', 'Review order'));
}

CtlOpCall _readDeckOrder(CtlCommandContext c) => CtlOpCall(
  args: <String, Object?>{SrsDeckOps.deck.name: _deckArg(c), ..._profileArg(c)},
);

CtlOpCall _writeDeckOrder(CtlCommandContext c) {
  final Map<String, Object?> values = <String, Object?>{
    for (final MapEntry<String, OpParam> o in _deckOrderOptions.entries)
      o.value.name: ?c.option(o.key),
  };
  final String deck = _deckArg(c);
  if (values.isEmpty) {
    final String options = <String>[
      for (final String o in _deckOrderOptions.keys) '--$o',
    ].join(' / ');
    throw CtlUsageError(
      c.text('至少给一项：$options', 'Give at least one of $options'),
    );
  }
  return CtlOpCall(
    recordUndo: true,
    args: <String, Object?>{
      SrsDeckOps.deck.name: deck,
      ...values,
      ..._profileArg(c),
    },
  );
}

/// 牌组名可以带空格，剩下的位置参数合起来就是一个名字。
String _deckArg(CtlCommandContext c) {
  final String deck = c.rest.join(' ').trim();
  if (deck.isEmpty) {
    throw CtlUsageError(c.text('请指定牌组（全名或 id）', 'Provide a deck (name or id)'));
  }
  return deck;
}

void _allPendingOption(ArgParser parser, CtlTranslate tr) {
  parser.addFlag(
    'all',
    negatable: false,
    help: tr(
      'srs pending-resolve：选择全部待裁决的删除冲突',
      'srs pending-resolve: select all pending note deletions',
    ),
  );
}

// 桌面端按子命令挂选项；服务端的平铺参数表里 --note 已由批量改笔记的选项登记，
// --all 由 addCtlSrsOptions 补上。
void _configurePending(ArgParser parser) {
  _allPendingOption(parser, _zh);
  parser.addMultiOption('note', help: '笔记 id，可重复');
}

CtlOpCall _callPending(CtlCommandContext c) {
  final String decision = c.positional(0, 'keep|delete');
  final bool all = c.flag('all');
  final List<String> notes = c.multiOption('note');
  if (c.rest.length != 1 ||
      !SrsPendingOps.decision.enumValues!.contains(decision) ||
      all == notes.isNotEmpty ||
      notes.any((String id) => id.trim().isEmpty)) {
    throw CtlUsageError(
      c.text(
        '用法：srs pending-resolve keep|delete (--all | --note <id>...)',
        'Usage: srs pending-resolve keep|delete (--all | --note <id>...)',
      ),
    );
  }
  return CtlOpCall(
    recordUndo: true,
    args: <String, Object?>{
      SrsPendingOps.decision.name: decision,
      if (all) SrsPendingOps.all.name: true,
      if (!all) SrsPendingOps.notes.name: notes,
      ..._profileArg(c),
    },
  );
}

String _renderPending(Object? data, CtlTranslate tr) {
  if (data is! Map) return renderCtlJson(data);
  final Object? id = data[kCtlOpsUndoActionIdKey];
  final bool deleted = data['decision'] == 'delete';
  final Object? resolved = data['resolved'];
  final Object? skipped = data['skipped'] ?? 0;
  final String done = deleted
      ? tr(
          '已删除 $resolved 条，跳过 $skipped 条',
          'Deleted $resolved, skipped $skipped',
        )
      : tr('已保留 $resolved 条，跳过 $skipped 条', 'Kept $resolved, skipped $skipped');
  if (id == null || resolved == 0) return done;
  return '$done${tr('；撤销：fushi_cli ai undo $id', '. Undo: fushi_cli ai undo $id')}';
}

void _batchOptions(ArgParser parser, CtlTranslate tr, String query) {
  parser
    ..addMultiOption(
      'note',
      help: tr(
        '要改的笔记 id（可重复；与 --$query 二选一）',
        'Note id to edit (repeatable, or use --$query)',
      ),
    )
    ..addFlag(
      'dry-run',
      negatable: false,
      help: tr(
        '只预演：条数、跳过的笔记与改动样例，不写入',
        'Preview counts, skipped notes and sample changes without writing',
      ),
    );
}

void _valueOption(ArgParser parser, CtlTranslate tr) {
  parser.addOption(
    'value',
    help: tr('新值（可含 HTML）；省略 = 清空', 'New value (HTML allowed), omit to clear'),
  );
}

void _replaceOptions(ArgParser parser, CtlTranslate tr) {
  parser
    ..addOption(
      'in-field',
      help: tr(
        '只在这个字段里替换（缺省所有字段）',
        'Only replace in this field (all fields by default)',
      ),
    )
    ..addFlag(
      'regex',
      negatable: false,
      help: tr('<查找> 是正则', '<find> is a regular expression'),
    )
    ..addFlag(
      'ignore-case',
      negatable: false,
      help: tr('不区分大小写', 'Case-insensitive'),
    );
}

void _configureNoteBatch(ArgParser parser) {
  final String query = CtlSurface.desktop.srsQueryOption;
  _batchOptions(parser, _zh, query);
  parser.addOption(query, help: '用搜索选笔记（Anki 搜索语法，同 srs notes）');
  _filters(parser, _zh);
}

void _configureSetField(ArgParser parser) {
  _configureNoteBatch(parser);
  _valueOption(parser, _zh);
}

void _configureFindReplace(ArgParser parser) {
  _configureNoteBatch(parser);
  _replaceOptions(parser, _zh);
}

// 同进程可持有多份复习库的端（[CtlSurface.srsProfileOption]）给指向某个 profile 的
// 路由追加 profile；retained 操作的是整个目录，不走这两个助手、不带 profile。
String? _profile(CtlCommandContext c) => switch (c.surface.srsProfileOption) {
  final String option => c.option(option),
  null => null,
};

/// 经操作目录调用（[CtlOpCall]）的 SRS 命令同样要带上 profile：服务端多库时缺了它判 409。
Map<String, Object?> _profileArg(CtlCommandContext c) => <String, Object?>{
  'profile': ?_profile(c),
};

CtlRequestSpec _get(
  CtlCommandContext c,
  String path, [
  Map<String, String>? query,
]) {
  final String? profile = _profile(c);
  return CtlRequestSpec.get(
    '$_root/$path',
    query: profile == null
        ? query
        : <String, String>{...?query, 'profile': profile},
  );
}

CtlRequestSpec _post(
  CtlCommandContext c,
  String path, [
  Map<String, Object?>? body,
]) {
  final String? profile = _profile(c);
  return CtlRequestSpec.post(
    '$_root/$path',
    body: profile == null
        ? body
        : <String, Object?>{...?body, 'profile': profile},
  );
}

CtlRequestSpec _buildDecks(CtlCommandContext c) => _get(c, 'decks');

CtlRequestSpec _buildStats(CtlCommandContext c) =>
    _get(c, 'stats', <String, String>{'deck': ?c.option('deck')});

CtlRequestSpec _buildNote(CtlCommandContext c) =>
    _get(c, 'notes/${_seg(c.positional(0, 'noteId'))}');

CtlRequestSpec _buildNotes(CtlCommandContext c) {
  final String query = c.rest.join(' ').trim();
  if (c.option('field') != null && query.isEmpty) {
    throw CtlUsageError(c.text('--field 需要查询文本', '--field needs search text'));
  }
  final int? limit = c.intOption('limit');
  final int? offset = c.intOption('offset');
  if (limit != null && limit <= 0) {
    throw CtlUsageError(
      c.text('--limit 必须大于 0', '--limit must be an integer above 0'),
    );
  }
  if (offset != null && offset < 0) {
    throw CtlUsageError(
      c.text('--offset 不能为负', '--offset must be a non-negative integer'),
    );
  }
  return _get(c, 'notes', <String, String>{
    if (query.isNotEmpty) 'q': query,
    'field': ?c.option('field'),
    'deck': ?c.option('deck'),
    'mode': c.flag('cards') ? 'cards' : 'notes',
    if (limit != null) 'limit': '$limit',
    if (offset != null) 'offset': '$offset',
  });
}

CtlRequestSpec _buildRetained(CtlCommandContext c) {
  if ((c.optionalPositional(0) ?? 'status') != 'status') {
    throw CtlUsageError(
      c.text('srs retained 只接受 status', 'srs retained only accepts status'),
    );
  }
  return const CtlRequestSpec.get('$_root/retained');
}

CtlRequestSpec _buildRetainedDelete(CtlCommandContext c) =>
    const CtlRequestSpec.post(
      '$_root/retained/delete',
      body: <String, Object?>{'confirm': true},
    );

CtlRequestSpec _buildConflicts(CtlCommandContext c) => _get(c, 'conflicts');

CtlRequestSpec _buildHeldDelete(CtlCommandContext c) => _post(
  c,
  'conflicts/held/${_seg(c.positional(0, c.text('冲突id', 'conflict id')))}/delete',
);

CtlRequestSpec _buildHeldKeep(CtlCommandContext c) {
  final String id = c.positional(0, c.text('冲突id', 'conflict id'));
  if (!c.flag('yes')) {
    throw CtlUsageError(
      c.text(
        '「保留」会让另一台设备的删除作废、冲突不再出现，确认请加 --yes',
        "Keeping discards the other device's deletion and the conflict will not come back. Add --yes to confirm",
      ),
    );
  }
  return _post(c, 'conflicts/held/${_seg(id)}/keep', const <String, Object?>{
    'confirm': true,
  });
}

CtlRequestSpec _buildResolve(CtlCommandContext c) {
  final String kind = c.positional(0, 'kind');
  if (!kSrsEntityKinds.contains(kind)) {
    throw CtlUsageError(
      c.text(
        'kind 只能是 ${kSrsEntityKinds.join(' / ')}：$kind',
        'kind must be one of ${kSrsEntityKinds.join(' / ')}: $kind',
      ),
    );
  }
  final String entity = c.positional(1, 'entity');
  final String key = c.positional(2, 'key');
  final String? keep = c.option('keep');
  if (keep == null) {
    throw CtlUsageError(
      c.text('缺少 --keep current|replaced', 'Missing --keep current|replaced'),
    );
  }
  return _post(c, 'conflicts/fields/resolve', <String, Object?>{
    'kind': kind,
    'entity': entity,
    'key': key,
    'keep': keep,
  });
}

CtlRequestSpec _buildMerge(CtlCommandContext c) {
  final String keep = c.positional(0, c.text('保留noteId', 'kept note id'));
  final List<String> absorb = <String>[
    for (final String id in c.rest.skip(1))
      if (id.trim().isNotEmpty && id.trim() != keep) id.trim(),
  ];
  if (absorb.isEmpty) {
    throw CtlUsageError(
      c.text('缺少要并入的笔记 <并入noteId...>', 'Missing <absorbed note id...>'),
    );
  }
  return _post(c, 'duplicates/merge', <String, Object?>{
    'keep': keep,
    'absorb': absorb,
  });
}

CtlRequestSpec _buildDismiss(CtlCommandContext c) {
  final List<String> notes = <String>{
    for (final String id in c.rest)
      if (id.trim().isNotEmpty) id.trim(),
  }.toList();
  if (notes.length < 2) {
    throw CtlUsageError(
      c.text(
        '至少给两条笔记 <noteId> <noteId...>',
        'Provide at least two notes <noteId> <noteId...>',
      ),
    );
  }
  return _post(c, 'duplicates/dismiss', <String, Object?>{'notes': notes});
}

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

/// `card-type` 的卡型（app 侧 `CardType.wire`）。
const List<String> kSrsCardTypes = <String>[
  'word',
  'sentence',
  'word-and-sentence',
  'click',
  'audio',
  'cloze',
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

/// 卡片的到期格：按 RWKV 回忆率排队的复习卡（`byRecall`）没有到期日，写明 RWKV 此刻会不会出（`dueNow`）——
/// 空着或照抄存下的天数都会被读成「今天到期 / 某天到期」；其余照 [days]（`notes` 的 `dueInDays` / `note` 不给）。
String _dueCell(Map<Object?, Object?> card, Object? days, CtlTranslate tr) =>
    card['byRecall'] == true
    ? switch (card['dueNow']) {
        true => tr('RWKV·此刻到期', 'RWKV·due now'),
        false => tr('RWKV·回忆率仍高', 'RWKV·recall still high'),
        _ => 'RWKV',
      }
    : days == null
    ? ''
    : '$days';

/// [data] 的 [listKey] 列表每行补一个 `_due` 格（[_dueCell]），给表格的到期列用。
Map<Object?, Object?> _withDueCells(
  Map<Object?, Object?> data,
  String listKey,
  CtlTranslate tr,
  Object? Function(Map<Object?, Object?> row) days,
) => <Object?, Object?>{
  ...data,
  listKey: <Object?>[
    for (final Object? row
        in data[listKey] is List
            ? data[listKey]! as List<Object?>
            : const <Object?>[])
      row is Map
          ? <Object?, Object?>{...row, '_due': _dueCell(row, days(row), tr)}
          : row,
  ],
};

/// 目标与预演参数 → body。没给 --note 也没给 --q / --field / --deck 时报用法错（不允许改全库）。
Map<String, Object?> _noteBatchBody(CtlCommandContext c) {
  final List<String> notes = <String>[
    for (final String id in c.multiOption('note'))
      if (id.trim().isNotEmpty) id.trim(),
  ];
  final String query = c.surface.srsQueryOption;
  final String? q = c.option(query);
  final String? field = c.option('field');
  final String? deck = c.option('deck');
  if (notes.isEmpty && q == null && deck == null) {
    throw CtlUsageError(
      c.text(
        '用 --note <id> 或 --$query <查询> / --deck 指定要改的笔记',
        'Select the notes to edit with --note <id> or --$query <search> / --deck',
      ),
    );
  }
  if (field != null && q == null) {
    throw CtlUsageError(
      c.text('--field 需要和 --$query 一起用', '--field needs --$query'),
    );
  }
  return <String, Object?>{
    if (notes.isNotEmpty) 'notes': notes,
    'q': ?q,
    'field': ?field,
    'deck': ?deck,
    if (c.flag('dry-run')) 'dryRun': true,
  };
}

/// 桌面端批量改笔记：真改经操作目录（`/api/admin/ops/call`，op id = `srs.notes.<wire>`）调，与 AI 助手同一条
/// 执行路径——执行后撤销载荷记进操作记录（结果里带 [kCtlOpsUndoActionIdKey]），`fushi_cli ai undo <id>`
/// 或 app 的操作记录页可撤销。预演不写入、不留记录，直接打 `notes/batch/<wire>` 路由。
/// 没有操作目录入口的端（[CtlSurface.opsCallPath] 为空，服务端）直接打路由，不留撤销记录。
CtlRequestSpec _noteBatchCall(
  CtlCommandContext c,
  String wire,
  Map<String, Object?> args,
) => switch (c.surface.opsCallPath) {
  final String ops when args['dryRun'] != true => CtlRequestSpec.post(
    ops,
    body: <String, Object?>{'id': 'srs.notes.$wire', 'args': args},
  ),
  _ => _post(c, 'notes/batch/$wire', args),
};

CtlRequestSpec _buildCardType(CtlCommandContext c) {
  final String type = c.positional(0, c.text('卡型', 'type'));
  if (!kSrsCardTypes.contains(type)) {
    throw CtlUsageError(
      c.text(
        '卡型只能是 ${kSrsCardTypes.join(' / ')}：$type',
        'Card type must be one of ${kSrsCardTypes.join(' / ')}: $type',
      ),
    );
  }
  return _noteBatchCall(c, 'card-type', <String, Object?>{
    'type': type,
    ..._noteBatchBody(c),
  });
}

CtlRequestSpec _buildSetField(CtlCommandContext c) =>
    _noteBatchCall(c, 'set-field', <String, Object?>{
      'targetField': c.positional(0, c.text('字段名', 'field name')),
      // 原样传（不 trim）：值里的空白有意义。
      'value': c.args['value'] as String? ?? '',
      ..._noteBatchBody(c),
    });

CtlRequestSpec _buildFindReplace(CtlCommandContext c) {
  // 查找串不能为空或全空白（两端同一条校验）；查找串与替换串都原样发送。
  final String find = c.positional(0, c.text('查找', 'find'));
  if (c.rest.length < 2) {
    throw CtlUsageError(
      c.text(
        '缺少参数 <替换为>（替换成空串写 ""）',
        'Missing <replace> (use "" to replace with nothing)',
      ),
    );
  }
  return _noteBatchCall(c, 'find-replace', <String, Object?>{
    'find': find,
    'replace': c.rest[1],
    'targetField': ?c.option('in-field'),
    if (c.flag('regex')) 'regex': true,
    if (c.flag('ignore-case')) 'caseSensitive': false,
    ..._noteBatchBody(c),
  });
}

String _pct(Object? v) => v is num ? '${(v * 100).toStringAsFixed(1)}%' : '—';

/// 到期一格：RWKV 牌组的数是估计（「≈」），被每日上限截断时附上截断前的合格数，与 app 牌组列表同一口径。
Object? _reviewCell(Map<Object?, Object?> deck, CtlTranslate tr) {
  final Object? review = deck['review'];
  final String shown = deck['reviewByRwkv'] == true
      ? '≈$review ${tr('（估计）', '(estimate)')}'
      : '$review';
  final Object? eligible = deck['reviewEligible'];
  return review is int && eligible is int && eligible > review
      ? '$shown ${tr('（符合 $eligible，受每日上限限制）', '($eligible qualify, daily limit)')}'
      : shown;
}

String _renderDecks(Object? response, CtlTranslate tr) => renderCtlTable(
  response is Map && response['decks'] is List
      ? <String, Object?>{
          'decks': <Object?>[
            for (final Object? d in response['decks']! as List<Object?>)
              if (d is Map)
                <Object?, Object?>{...d, 'review': _reviewCell(d, tr)}
              else
                d,
          ],
        }
      : response,
  <(String, String)>[
    (tr('牌组', 'Deck'), 'name'),
    (tr('新', 'New'), 'new'),
    (tr('学习', 'Learning'), 'learn'),
    (tr('到期', 'Due'), 'review'),
    (tr('总卡数', 'Cards'), 'total'),
    ('id', 'id'),
  ],
  listKey: 'decks',
  empty: tr('（没有牌组）', '(no decks)'),
);

String _renderNotes(Object? response, CtlTranslate tr) {
  if (response is! Map) return renderCtlJson(response);
  final bool cards = response['mode'] == 'cards';
  final StringBuffer out = StringBuffer();
  final Object? items = response['items'];
  final int shown = items is List ? items.length : 0;
  final num total = response['total'] as num? ?? 0;
  out.writeln(
    shown < total
        ? tr('共 $total 条（显示 $shown 条）', '$total in total ($shown shown)')
        : tr('共 $total 条', '$total in total'),
  );
  out.write(
    renderCtlTable(
      cards
          ? _withDueCells(
              response,
              'items',
              tr,
              (Map<Object?, Object?> r) => r['dueInDays'],
            )
          : response,
      cards
          ? <(String, String)>[
              (tr('排序字段', 'Sort field'), 'sortField'),
              (tr('牌组', 'Deck'), 'deck'),
              (tr('模板', 'Template'), 'template'),
              (tr('队列', 'Queue'), 'queue'),
              (tr('到期(天)', 'Due (days)'), '_due'),
              (tr('卡片 id', 'Card id'), 'cardId'),
              (tr('笔记 id', 'Note id'), 'noteId'),
            ]
          : <(String, String)>[
              (tr('排序字段', 'Sort field'), 'sortField'),
              (tr('笔记类型', 'Note type'), 'noteType'),
              (tr('牌组', 'Deck'), 'deck'),
              (tr('卡数', 'Cards'), 'cards'),
              (tr('标签', 'Tags'), 'tags'),
              (tr('笔记 id', 'Note id'), 'noteId'),
            ],
      listKey: 'items',
      empty: cards
          ? tr('（没有匹配的卡片）', '(no matching cards)')
          : tr('（没有匹配的笔记）', '(no matching notes)'),
    ),
  );
  return out.toString();
}

String _renderNote(Object? response, CtlTranslate tr) {
  if (response is! Map) return renderCtlJson(response);
  final StringBuffer out = StringBuffer()
    ..writeln('${response['id']} · ${response['noteType']}');
  final Object? tags = response['tags'];
  final List<String> marks = <String>[
    if (response['deletedAt'] != null) tr('已删除', 'deleted'),
    if (response['pendingDecision'] == true)
      tr('有待裁决的冲突', 'has a conflict waiting for a decision'),
    if (tags is List && tags.isNotEmpty)
      tr('标签：${tags.join(', ')}', 'tags: ${tags.join(', ')}'),
  ];
  if (marks.isNotEmpty) out.writeln(marks.join(' · '));
  final Object? fields = response['fields'];
  if (fields is Map) {
    for (final MapEntry<Object?, Object?> f in fields.entries) {
      out.writeln('  ${f.key}: ${'${f.value}'.replaceAll('\n', ' ')}');
    }
  }
  out.write(
    renderCtlTable(
      _withDueCells(response, 'cards', tr, (Map<Object?, Object?> _) => null),
      <(String, String)>[
        (tr('卡片 id', 'Card id'), 'id'),
        (tr('牌组', 'Deck'), 'deck'),
        (tr('队列', 'Queue'), 'queue'),
        (tr('排队', 'Scheduling'), '_due'),
        (tr('间隔(天)', 'Interval (days)'), 'intervalDays'),
        (tr('复习', 'Reviews'), 'reps'),
        (tr('遗忘', 'Lapses'), 'lapses'),
      ],
      listKey: 'cards',
      empty: tr('（没有可见卡片）', '(no visible cards)'),
    ),
  );
  return out.toString();
}

String _renderStats(Object? response, CtlTranslate tr) {
  if (response is! Map) return renderCtlJson(response);
  final StringBuffer out = StringBuffer();
  final Map<Object?, Object?> today = response['today'] as Map? ?? const {};
  final Map<Object?, Object?> due = response['due'] as Map? ?? const {};
  final Map<Object?, Object?> cards = response['cards'] as Map? ?? const {};
  final Map<Object?, Object?> ret =
      response['retention30d'] as Map? ?? const {};
  final Map<Object?, Object?> streak = response['streak'] as Map? ?? const {};
  if (response['deck'] != null) {
    out.writeln(tr('牌组：${response['deck']}', 'Deck: ${response['deck']}'));
  }
  out
    ..writeln(
      tr(
        '今天：复习 ${today['reviews']} 次 · 答对率 ${_pct(today['correctRate'])} · '
            '重来 ${today['again']} / 困难 ${today['hard']} / 良好 ${today['good']} / 简单 ${today['easy']}',
        'Today: ${today['reviews']} reviews · ${_pct(today['correctRate'])} correct · '
            'again ${today['again']} / hard ${today['hard']} / good ${today['good']} / easy ${today['easy']}',
      ),
    )
    ..writeln(
      tr(
        '到期：今天 ${due['today']} · 明天 ${due['tomorrow']} · 逾期 ${due['overdue']} · 7 天内 ${due['next7Days']}',
        'Due: today ${due['today']} · tomorrow ${due['tomorrow']} · overdue ${due['overdue']} · next 7 days ${due['next7Days']}',
      ),
    )
    ..writeln(
      tr(
        '卡片：新 ${cards['new']} · 学习中 ${cards['learning']} · 重学 ${cards['relearning']} · '
            '年轻 ${cards['young']} · 成熟 ${cards['mature']} · 暂停 ${cards['suspended']} · 共 ${cards['total']}',
        'Cards: new ${cards['new']} · learning ${cards['learning']} · relearning ${cards['relearning']} · '
            'young ${cards['young']} · mature ${cards['mature']} · suspended ${cards['suspended']} · total ${cards['total']}',
      ),
    )
    ..writeln(
      tr(
        '30 天真实保留率：${_pct(ret['rate'])}（年轻 ${_pct(ret['young'])} · 成熟 ${_pct(ret['mature'])} · ${ret['reviews']} 次）'
            ' · 期望保留率 ${_pct(response['desiredRetention'])}',
        '30-day true retention: ${_pct(ret['rate'])} (young ${_pct(ret['young'])} · mature ${_pct(ret['mature'])} · ${ret['reviews']} reviews)'
            ' · desired retention ${_pct(response['desiredRetention'])}',
      ),
    )
    ..write(
      tr(
        '连续学习：${streak['current']} 天（最长 ${streak['longest']} 天）',
        'Streak: ${streak['current']} days (longest ${streak['longest']})',
      ),
    );
  return out.toString();
}

String _renderConflicts(Object? response, CtlTranslate tr) {
  if (response is! Map) return renderCtlJson(response);
  final List<String> parts = <String>[];
  final Object? held = response['held'];
  if (held is List && held.isNotEmpty) {
    parts.add(
      '${tr('被扣住的删除（srs conflict-delete / conflict-keep <id>）：', 'Held deletions (srs conflict-delete / conflict-keep <id>):')}\n'
      '${renderCtlTable(held, <(String, String)>[(tr('条目', 'Item'), 'label'), (tr('类型', 'Kind'), 'kind'), (tr('并发修改', 'Concurrent edits'), 'others'), ('id', 'id')])}',
    );
  }
  final Object? fields = response['fields'];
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
      '${tr('被覆盖的设置 / 标志（srs conflict-resolve <kind> <entity> <key> --keep current|replaced）：', 'Overwritten settings / flags (srs conflict-resolve <kind> <entity> <key> --keep current|replaced):')}\n'
      '${renderCtlTable(rows, <(String, String)>[(tr('条目', 'Item'), 'label'), (tr('键', 'Key'), 'key'), (tr('当前', 'Current'), 'current'), (tr('被覆盖', 'Replaced'), 'replaced'), (tr('参数', 'Arguments'), 'target')])}',
    );
  }
  final Object? pending = response['pendingNotes'];
  if (pending is List && pending.isNotEmpty) {
    parts.add(
      '${tr('待裁决的笔记（删除冲突可用 srs pending-resolve keep|delete --all，字段冲突在笔记编辑页处理）：', 'Notes waiting for a decision (for deletions use srs pending-resolve keep|delete --all; resolve field conflicts in the note editor):')}\n'
      '${renderCtlTable(pending, <(String, String)>[(tr('笔记', 'Note'), 'label'), (tr('原因', 'Reason'), 'reason'), ('id', 'id')])}',
    );
  }
  final Object? dups = response['duplicates'];
  if (dups is List && dups.isNotEmpty) {
    final StringBuffer text = StringBuffer(
      tr(
        '疑似重复（srs merge <保留 id> <并入 id...> / srs not-duplicate <id...>）：',
        'Likely duplicates (srs merge <kept id> <absorbed id...> / srs not-duplicate <id...>):',
      ),
    );
    for (final Object? g in dups) {
      if (g is! Map || g['notes'] is! List) continue;
      text.write('\n- ');
      text.write(
        <String>[
          for (final Object? n in g['notes']! as List<Object?>)
            if (n is Map)
              tr(
                '${n['label']}（${n['id']}，复习 ${n['reviews']} 次）',
                '${n['label']} (${n['id']}, ${n['reviews']} reviews)',
              ),
        ].join(' / '),
      );
    }
    parts.add(text.toString());
  }
  return parts.isEmpty ? tr('没有冲突', 'No conflicts') : parts.join('\n\n');
}

String _renderRetained(Object? response, CtlTranslate tr) {
  if (response is! Map) return renderCtlJson(response);
  final Object? copy = response['copy'];
  if (copy != 'sealed') {
    return switch (copy) {
      'tombstone' => tr(
        '保留副本已删除（原位是墓碑）',
        'The retained copy has been deleted (a tombstone is in its place)',
      ),
      // BUG-5079：保留副本坏了，退回旧版本这条路没了；新库不受影响。
      'unreadable' => tr(
        '旧版本保留副本已损坏（不是可读的 SQLite 文件），不能再用它退回旧版本；当前复习库不受影响',
        'The old-version retained copy is damaged (not a readable SQLite file) and can no longer be used to go back to the old version; the current review library is not affected',
      ),
      _ => tr('没有旧版本保留副本', 'No old-version retained copy'),
    };
  }
  final StringBuffer out = StringBuffer();
  final Object? bytes = response['bytes'];
  final Object? due = response['dueAtMs'];
  out.writeln(
    tr('旧版本保留副本：$bytes 字节', 'Old-version retained copy: $bytes bytes'),
  );
  out.write(
    due is int
        ? tr(
            '到期：${DateTime.fromMillisecondsSinceEpoch(due).toLocal()}（到期后下次开库时自动删除）',
            'Due: ${DateTime.fromMillisecondsSinceEpoch(due).toLocal()} (deleted automatically at the next library open after that)',
          )
        : tr(
            '不会自动到期（删除前一直保留）',
            'Never expires on its own (kept until deleted)',
          ),
  );
  final Object? error = response['error'];
  if (error is String && error.isNotEmpty) {
    out
      ..writeln()
      ..write(
        tr('自动删除没做成：$error', 'Automatic deletion did not happen: $error'),
      );
  }
  return out.toString();
}

String _renderRetainedDelete(Object? response, CtlTranslate tr) {
  if (response is! Map) return renderCtlJson(response);
  if (response['deleted'] == true) {
    return tr(
      '已删除保留副本，释放 ${response['freedBytes']} 字节',
      'Retained copy deleted, ${response['freedBytes']} bytes freed',
    );
  }
  final Object? reason = response['reason'];
  return reason is String && reason.isNotEmpty
      ? tr('没有删除：$reason', 'Nothing deleted: $reason')
      : tr('没有可删除的保留副本', 'No retained copy to delete');
}

String _renderHeld(Object? response, CtlTranslate tr) {
  if (response is! Map) return renderCtlJson(response);
  if (response['alreadyResolved'] == true) {
    return tr('冲突已处理，本次没有改动', 'Already resolved. No change made.');
  }
  final String what = '${response['entityKind']} ${response['entity']}';
  return response['deleted'] == true
      ? tr('已按删除处理：$what', 'Deleted: $what')
      : tr('已保留：$what', 'Kept: $what');
}

String _renderResolve(Object? response, CtlTranslate tr) {
  if (response is! Map) return renderCtlJson(response);
  final String what =
      '${response['kind']} ${response['entity']} ${response['key']} = ${response['value']}';
  return response['keep'] == 'replaced'
      ? tr('$what（已改回被覆盖的值）', '$what (restored the overwritten value)')
      : tr('$what（已确认当前值）', '$what (confirmed the current value)');
}

String _renderMerge(Object? response, CtlTranslate tr) {
  if (response is! Map) return renderCtlJson(response);
  final Object? absorbed = response['absorbed'];
  final String ids = absorbed is List ? absorbed.join(', ') : '$absorbed';
  final num unmatched = response['unmatchedCards'] as num? ?? 0;
  return tr(
    '已把 $ids 并进 ${response['keep']}：${response['linkedCards']} 张卡的复习历史已合并'
        '${unmatched > 0 ? '，$unmatched 张卡没有对应模板（随笔记删除，历史仍在时间线里）' : ''}',
    'Merged $ids into ${response['keep']}: review history of ${response['linkedCards']} card(s) joined'
        '${unmatched > 0 ? ', $unmatched card(s) had no matching template (deleted with the note; their history stays in the timeline)' : ''}',
  );
}

String _renderDismiss(Object? response, CtlTranslate tr) {
  if (response is! Map) return renderCtlJson(response);
  final Object? notes = response['dismissed'];
  final String ids = notes is List ? notes.join(', ') : '$notes';
  return tr('已标记不是重复：$ids', 'Marked as not duplicates: $ids');
}

String _renderNoteBatch(Object? response, CtlTranslate tr) {
  if (response is! Map) return renderCtlJson(response);
  final Object? actionId = response[kCtlOpsUndoActionIdKey];
  final String undoHint =
      actionId != null && (response['notes'] as num? ?? 0) > 0
      ? tr(
          '；撤销：fushi_cli ai undo $actionId',
          ' (undo with fushi_cli ai undo $actionId)',
        )
      : '';
  final StringBuffer text = StringBuffer(
    response['dryRun'] == true
        ? tr(
            '预演：将修改 ${response['notes']} 条笔记（${response['fieldChanges']} 个字段）',
            'Preview: would change ${response['notes']} note(s) (${response['fieldChanges']} field(s))',
          )
        : tr(
            '已修改 ${response['notes']} 条笔记（${response['fieldChanges']} 个字段$undoHint）',
            'Changed ${response['notes']} note(s) (${response['fieldChanges']} field(s))$undoHint',
          ),
  );
  final num conflicts = response['conflicts'] as num? ?? 0;
  if (conflicts > 0) {
    text.write(
      tr(
        '，$conflicts 条笔记在此期间被别处改过、保留未动',
        ', $conflicts note(s) were edited elsewhere meanwhile and left alone',
      ),
    );
  }
  final num skipped = response['skipped'] as num? ?? 0;
  if (skipped > 0) {
    text.write(
      tr(
        '，$skipped 条笔记的类型没有所需字段、已跳过',
        ', $skipped note(s) skipped (their type lacks the field)',
      ),
    );
  }
  final num unchanged = response['unchanged'] as num? ?? 0;
  if (unchanged > 0) {
    text.write(
      tr('，$unchanged 条本来就是目标值', ', $unchanged already had the target value'),
    );
  }
  final Object? sample = response['sample'];
  if (sample is List && sample.isNotEmpty) {
    text.write(tr('\n样例：', '\nSample:'));
    for (final Object? row in sample) {
      if (row is! Map) continue;
      text.write(
        '\n  ${row['note']}  ${row['field']}: '
        '${jsonLine(row['before'])} → ${jsonLine(row['after'])}',
      );
    }
  }
  return text.toString();
}

CtlOpCall _readModel(CtlCommandContext c) {
  if (c.rest.length != 1) throw const CtlUsageError('请指定一个笔记类型名');
  return CtlOpCall(
    args: <String, Object?>{
      SrsModelOps.modelName.name: c.positional(0, '笔记类型名'),
      ..._profileArg(c),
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
    args: <String, Object?>{SrsModelOps.model.name: model, ..._profileArg(c)},
  );
}
