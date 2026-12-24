// 字段寄存器与物化搬进 Rust（native/fushi_fsrs/src/registers.rs）之后的回归门：
//
// 固定向量 test/registers/fixtures/register_vectors.json.gz 由**删除前的 Dart 实现**生成
// （test/registers/fixtures/gen_register_vectors.dart.txt，在 34834441d7 上运行）：2400 个用例——
// 笔记 / 笔记类型（含内置默认值）/ 牌组 / profile 的修改记录集（并发、支配、不连续 dot、同 ID 重复与
// 同 ID 异内容、服务器时刻钳位、删除与删除并发、内联样式与引用行、代理对 writerId 的 UTF-16 序、
// int 与 double / -0.0、坏类型）→ 寄存器、删除时刻、与删除并发的修改、物化视图、no-op 判定；
// 卡片血统（成环、缺失前身、historyFrom 值不为 true）→ 血统与继承后的标志（Dart 包装 `srsCardLineages` 已删，
// 这 300 个用例搬到 native/fushi_fsrs/tests/fixtures/card_lineage_vectors.json、由 Rust 测试对拍）；落库支配裁剪；
// Anki 导入判重；卡片历史的钳位标记；坏数据。全部要求与旧实现逐条一致。
//
// 要真实原生库（FUSHI_FSRS_LIB，缺省本仓 prebuilt/）；库加载失败直接判红，不 skip。
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

List<Map<String, Object?>> _vectors() {
  final File f = File('test/registers/fixtures/register_vectors.json.gz');
  final Map<String, Object?> root =
      jsonDecode(utf8.decode(gzip.decode(f.readAsBytesSync())))
          as Map<String, Object?>;
  return (root['vectors']! as List<Object?>).cast<Map<String, Object?>>();
}

Map<String, Object?> _map(Object? v) => (v! as Map).cast<String, Object?>();

/// 向量生成之后牌组视图新加的字段，按它们的缺省补进期望视图（向量的输入里本来就没有这些键，
/// 旧实现的视图里自然也没有）：`rwkvQueue.refreshEvery`（2026-10-23，fb7289744c）、
/// `rwkvQueue.ignoreLimit`（2026-10-30）。
Object? _withLaterDefaults(Object? view) {
  if (view is! Map) return view;
  final Map<String, Object?> v = view.cast<String, Object?>();
  final Object? q = v['rwkvQueue'];
  if (q is! Map) return v;
  const SrsRwkvQueueSettings d = SrsRwkvQueueSettings();
  return <String, Object?>{
    for (final MapEntry<String, Object?> e in v.entries)
      e.key: e.key == 'rwkvQueue'
          ? <String, Object?>{
              ...q.cast<String, Object?>(),
              if (!q.containsKey('refreshEvery'))
                'refreshEvery': d.refreshEvery,
              if (!q.containsKey('ignoreLimit'))
                'ignoreLimit': d.ignoreReviewLimit,
            }
          : e.value,
  };
}

/// 向量生成之后改了的语义：步长写成空列表 = 不用步长（2026-10-30；以前回落默认步长）。
/// 按胜出的 `steps` 修改把期望视图里对应的一项改成空列表。
Object? _withEmptySteps(Object? view, Map<String, Object?> vector) {
  if (view is! Map || vector['kind'] != 'deck') return view;
  final Map<String, Object?> e = _map(vector['expect']);
  String? winner;
  for (final Object? r in e['regs']! as List<Object?>) {
    final List<Object?> reg = r! as List<Object?>;
    final List<Object?> ids = reg[1]! as List<Object?>;
    if (reg[0] == 'steps' && ids.isNotEmpty) winner = ids.first as String?;
  }
  if (winner == null) return view;
  // 同一 id 的重复修改（向量里故意造的 dup）值不一致时，胜出哪份由内核定，这里不改期望。
  final List<Object?> values = <Object?>[
    for (final Object? j in vector['edits']! as List<Object?>)
      if (_map(jsonDecode(j! as String)) case final Map<String, Object?> edit
          when edit['id'] == winner)
        edit['v'],
  ];
  if (values.isEmpty ||
      values.any((Object? x) => jsonEncode(x) != jsonEncode(values.first)) ||
      values.first is! Map) {
    return view;
  }
  final Map<String, Object?> value = _map(values.first);
  bool empty(String k) => value[k] is List && (value[k]! as List).isEmpty;
  return <String, Object?>{
    for (final MapEntry<String, Object?> en
        in view.cast<String, Object?>().entries)
      en.key:
          (en.key == 'learnSteps' && empty('learn')) ||
              (en.key == 'relearnSteps' && empty('relearn'))
          ? <double>[]
          : en.value,
  };
}

/// 向量生成之后改了的语义（BUG-6458 / BUG-6473）：类型不符的值 = 没写过。旧实现在这里抛类型错误，一个坏值就让
/// 整棵牌组树、整批笔记类型打不开。返回把这些值换成 null（没写过）的同一份输入，两份的物化视图必须相同。
Map<String, Object?> _withMistypedValuesUnset(Map<String, Object?> v) {
  Object? unset(Object? key, Object? value) => switch (key) {
    SrsFieldKeys.name ||
    SrsFieldKeys.css ||
    SrsFieldKeys.termField ||
    SrsFieldKeys.noteType ||
    SrsFieldKeys.noteDeck => value is String ? value : null,
    SrsFieldKeys.deckRetention => value is num ? value : null,
    SrsFieldKeys.deckMaxInterval => value is int ? value : null,
    // 字段 / 模板定义是整份快照：只有类型不符的那几项算没写。
    final String k
        when value is Map &&
            (k.startsWith('fieldDef/') || k.startsWith('tmplDef/')) =>
      <Object?, Object?>{
        for (final MapEntry<Object?, Object?> e in value.entries)
          e.key: switch (e.key) {
            'name' || 'front' || 'back' => e.value is String ? e.value : null,
            'ord' || 'ankiNum' => e.value is int ? e.value : null,
            _ => e.value,
          },
      },
    _ => value,
  };
  return <String, Object?>{
    ...v,
    'edits': <Object?>[
      for (final Object? j in v['edits']! as List<Object?>)
        if (_map(jsonDecode(j! as String)) case final Map<String, Object?> e)
          jsonEncode(<String, Object?>{...e, 'v': unset(e['f'], e['v'])}),
    ],
  };
}

/// 向量里寄存器 [key] 的生效值：`expect.regs` 里胜出的记录 id 在 `edits` 里的值。同一 id 的重复修改（向量里
/// 故意造的 dup，值可以不同）按内核规则「同 ID 留最后一条」（registers.rs 文件头）取 `edits` 里最后一条。
/// 没有这个键或没有胜出者时返回 `null`。
({Object? value})? _winnerValue(Map<String, Object?> vector, String key) {
  String? winner;
  for (final Object? r in _map(vector['expect'])['regs']! as List<Object?>) {
    final List<Object?> reg = r! as List<Object?>;
    final List<Object?> ids = reg[1]! as List<Object?>;
    if (reg[0] == key && ids.isNotEmpty) winner = ids.first as String?;
  }
  if (winner == null) return null;
  final List<Object?> values = <Object?>[
    for (final Object? j in vector['edits']! as List<Object?>)
      if (_map(jsonDecode(j! as String)) case final Map<String, Object?> edit
          when edit['id'] == winner)
        edit['v'],
  ];
  if (values.isEmpty) return null;
  return (value: values.last);
}

/// 向量生成之后改了的语义：内置默认牌组没写过 `rwkvQueue`（或生效值为 null）时按推荐值读出（2026-11-06，
/// PR #2933；registers.rs `deck_view`，值 = [SrsRwkvQueueSettings.forNewDeck]，与新建牌组写进去的同一份）。
Object? _withBuiltinDefaultRwkvQueue(
  Object? view,
  Map<String, Object?> vector,
) {
  if (view is! Map || vector['kind'] != 'deck') return view;
  final Map<String, Object?> v = view.cast<String, Object?>();
  if (v['builtinKey'] != 'default') return v;
  final ({Object? value})? w = _winnerValue(vector, 'rwkvQueue');
  final bool unset =
      !_hasReg(vector, 'rwkvQueue') || (w != null && w.value == null);
  if (!unset) return v;
  return <String, Object?>{
    for (final MapEntry<String, Object?> e in v.entries)
      e.key: e.key == 'rwkvQueue'
          ? SrsRwkvQueueSettings.forNewDeck.toValue()
          : e.value,
  };
}

/// 向量里有没有寄存器 [key]（有生效记录）。
bool _hasReg(Map<String, Object?> vector, String key) =>
    (_map(vector['expect'])['regs']! as List<Object?>).any((Object? r) {
      final List<Object?> reg = r! as List<Object?>;
      return reg[0] == key && (reg[1]! as List<Object?>).isNotEmpty;
    });

/// 向量里某前缀（`f/` / `fieldDef/` / `tmplDef/` / `fieldDesc/`）下生效值确定为 null 的子键。
Set<String> _nullEntries(Map<String, Object?> vector, String prefix) =>
    <String>{
      for (final Object? r in _map(vector['expect'])['regs']! as List<Object?>)
        if ((r! as List<Object?>)[0] case final String key
            when key.startsWith(prefix))
          if (_winnerValue(vector, key) case (value: null))
            key.substring(prefix.length),
    };

/// 向量生成之后改了的语义（BUG-3987，2026-11-01）：生效值为 null 的映射项（笔记 `f/`、笔记类型 `fieldDef/`
/// `tmplDef/` `fieldDesc/`）= 未设，与没有记录同一状态（registers.rs `Entity::is_set`）。时间线恢复把「那一刻
/// 还没有的键」写回 null，旧实现把它物化成一份全空的项——内置笔记类型的空模板盖住代码默认模板（编辑页正反面
/// 都空）。现在这一项不存在：笔记少这一个字段（读的地方一律按缺字段 = 空串：`SrsNoteView.field`、导出、卡面
/// 渲染）；笔记类型非内置的少这一项，内置的回落代码默认定义（重新按 ord / id 排序，与 `note_type_view` 一致），
/// null 的字段说明不再盖掉内置字段的默认说明。
///
/// 向量冻结的是已删除的旧实现的输出，没法重生，所以按向量自己的输入把期望显式改成新语义。
Object? _withNullMapEntriesUnset(Object? view, Map<String, Object?> vector) {
  if (view is! Map) return view;
  final Map<String, Object?> v = view.cast<String, Object?>();
  switch (vector['kind']) {
    case 'note':
      final Set<String> unset = _nullEntries(vector, 'f/');
      if (unset.isEmpty) return view;
      return <String, Object?>{
        ...v,
        'fields': <Object?>[
          for (final Object? f in v['fields']! as List<Object?>)
            if (!unset.contains((f! as List<Object?>)[0])) f,
        ],
      };
    case 'notetype':
      final Set<String> defs = _nullEntries(vector, 'fieldDef/');
      final Set<String> tmpls = _nullEntries(vector, 'tmplDef/');
      final Set<String> descs = _nullEntries(vector, 'fieldDesc/');
      if (defs.isEmpty && tmpls.isEmpty && descs.isEmpty) return view;
      final SrsBuiltinNoteType? builtin = vector['builtin'] == null
          ? null
          : _builtinOf(_map(vector['builtin']));
      // 字段说明（`fieldDesc/` 生效且非 null 时盖在定义上，见 note_type_view）。
      String? descOverride(String id) =>
          switch (_winnerValue(vector, 'fieldDesc/$id')) {
            (value: final String s) => s,
            (value: final Object _) => '',
            _ => null,
          };
      int byOrd(Object? a, Object? b) {
        final Map<String, Object?> x = _map(a), y = _map(b);
        final int c = (x['ord']! as int).compareTo(y['ord']! as int);
        return c != 0 ? c : (x['id']! as String).compareTo(y['id']! as String);
      }

      final List<Object?> fields = <Object?>[
        for (final Object? f in v['fields']! as List<Object?>)
          if (!defs.contains(_map(f)['id']))
            // 定义是记录写的（不是 null）时内置默认说明早被整份定义替换掉，null 说明仍是空串；
            // 定义跟随内置时 null 说明回落内置默认说明。
            descs.contains(_map(f)['id']) &&
                    !_hasReg(vector, 'fieldDef/${_map(f)['id']}')
                ? <String, Object?>{
                    ..._map(f),
                    'description':
                        builtin?.fields
                            .where((SrsFieldDef b) => b.id == _map(f)['id'])
                            .firstOrNull
                            ?.description ??
                        '',
                  }
                : f,
        if (builtin != null)
          for (final SrsFieldDef b in builtin.fields)
            if (defs.contains(b.id) && !b.deleted)
              _fieldDefJson(
                b.copyWith(description: descOverride(b.id) ?? b.description),
              ),
      ]..sort(byOrd);
      final List<Object?> templates = <Object?>[
        for (final Object? t in v['templates']! as List<Object?>)
          if (!tmpls.contains(_map(t)['id'])) t,
        if (builtin != null)
          for (final SrsTemplateDef b in builtin.templates)
            if (tmpls.contains(b.id) && !b.deleted) _tmplDefJson(b),
      ]..sort(byOrd);
      return <String, Object?>{...v, 'fields': fields, 'templates': templates};
  }
  return view;
}

/// 向量生成之后改了的语义（BUG-5881，2026-12-06）：已删除的笔记只看与删除并发的修改（registers.rs
/// `pending_decision`），遗留的字段冲突不再算待裁决——删除是这条笔记上最后的决定，被删的内容看不见也没法编辑；
/// 恢复后字段冲突照旧待裁决。向量冻结的是已删除的旧实现的输出，按向量自己的 `concurrent` 把期望改成新语义。
Object? _withDeletedPendingOnlyConcurrent(
  Object? view,
  Map<String, Object?> vector,
) {
  if (view is! Map || vector['kind'] != 'note') return view;
  final Map<String, Object?> v = view.cast<String, Object?>();
  if (v['deletedAt'] == null) return v;
  final bool concurrent =
      (_map(vector['expect'])['concurrent']! as List<Object?>).isNotEmpty;
  return <String, Object?>{...v, 'pending': concurrent};
}

/// 同一处语义改动（BUG-5881）的写入一侧：删除键上有与删除并发的修改（待裁决）时，再写一次删除一律要写（新记录见过
/// 全部候选，写下它就是裁决；registers.rs `write_is_noop`），即使值与生效的删除相同。
Object? _withDeletedDecisionWrites(Object? noop, Map<String, Object?> vector) {
  if ((_map(vector['expect'])['concurrent']! as List<Object?>).isEmpty) {
    return noop;
  }
  return <Object?>[
    for (final Object? n in noop! as List<Object?>)
      if (n! as List<Object?> case [
        final Object? k,
        final Object? v,
        _,
      ] when k == 'deleted')
        <Object?>[k, v, false]
      else
        n,
  ];
}

List<SrsEditItem> _items(Object? edits, Map<String, Object?> server) {
  return <SrsEditItem>[
    for (final Object? j in edits! as List<Object?>)
      SrsEditItem.stored(
        Uint8List.fromList(utf8.encode(j! as String)),
        server[_idOf(j as String)] as int?,
      ),
  ];
}

String? _idOf(String json) {
  final Object? id = (jsonDecode(json) as Map)['id'];
  return id is String ? id : null;
}

// ------------------------------------------------------------------ 与生成脚本同一份序列化

List<Object?> _regs(SrsEntityEdits edits) => <Object?>[
  for (final String k in edits.keys)
    <Object?>[
      k,
      <String>[for (final SrsFieldEdit e in edits[k]!.live) e.id],
      edits[k]!.conflicted,
      <String>[for (final SrsFieldEdit e in edits[k]!.visibleLosers) e.id],
    ],
];

Map<String, Object?> _noteJson(SrsNoteView n) => <String, Object?>{
  'id': n.id,
  'noteTypeId': n.noteTypeId,
  'guid': n.guid,
  'createdAt': n.createdAt,
  'fields': <Object?>[
    for (final MapEntry<String, String> e in n.fields.entries)
      <String>[e.key, e.value],
  ],
  'tags': n.tags,
  'source': n.source?.toJson(),
  'deckId': n.deckId,
  'deletedAt': n.deletedAt,
  'pending': n.hasPendingDecision,
};

Map<String, Object?> _fieldDefJson(SrsFieldDef f) => <String, Object?>{
  'id': f.id,
  ...f.toValue(),
  'description': f.description,
};

Map<String, Object?> _tmplDefJson(SrsTemplateDef t) => <String, Object?>{
  'id': t.id,
  ...t.toValue(),
};

Map<String, Object?> _noteTypeJson(SrsNoteTypeView t) => <String, Object?>{
  'id': t.id,
  'ankiNum': t.ankiNum,
  'kind': t.kind,
  'name': t.name,
  'fields': <Object?>[for (final SrsFieldDef f in t.fields) _fieldDefJson(f)],
  'templates': <Object?>[
    for (final SrsTemplateDef x in t.templates) _tmplDefJson(x),
  ],
  'css': t.css,
  'termFieldId': t.termFieldId,
  'deletedAt': t.deletedAt,
  'builtinKey': t.builtinKey,
};

Map<String, Object?> _deckJson(SrsDeckView d) => <String, Object?>{
  'id': d.id,
  'name': d.name,
  'parentId': d.parentId,
  'ownParams': d.ownParams,
  'newPerDay': d.newPerDay,
  'reviewsPerDay': d.reviewsPerDay,
  'learnSteps': d.learnSteps,
  'relearnSteps': d.relearnSteps,
  'desiredRetention': d.desiredRetention,
  'algorithmWire': d.algorithmWire,
  'algorithmAuto': d.algorithmAuto,
  'fsrs6': d.fsrs6?.toValue(),
  'fsrs7': d.fsrs7?.toValue(),
  'autoOptimize': d.autoOptimize,
  'maxIntervalDays': d.maxIntervalDays,
  'collapsed': d.collapsed,
  'position': d.position,
  'autoplayAudio': d.autoplayAudio,
  'replayQuestionAudio': d.replayQuestionAudio,
  'rwkvQueue': d.rwkvQueue.toValue(),
  'optimizeBaselineAt': d.optimizeBaselineAt,
  'optimizeBaselineCount': d.optimizeBaselineCount,
  'deletedAt': d.deletedAt,
  'builtinKey': d.builtinKey,
  'createdAt': d.createdAt,
};

SrsBuiltinNoteType _builtinOf(Map<String, Object?> b) => SrsBuiltinNoteType(
  key: b['key']! as String,
  name: b['name']! as String,
  kind: b['kind']! as String,
  fields: <SrsFieldDef>[
    for (final Object? f in b['fields']! as List<Object?>)
      SrsFieldDef(
        id: _map(f)['id']! as String,
        name: _map(f)['name']! as String,
        ord: _map(f)['ord']! as int,
        ankiNum: _map(f)['ankiNum'] as int?,
        description: _map(f)['description']! as String,
        deleted: _map(f)['deleted'] == true,
      ),
  ],
  templates: <SrsTemplateDef>[
    for (final Object? t in b['templates']! as List<Object?>)
      SrsTemplateDef(
        id: _map(t)['id']! as String,
        name: _map(t)['name']! as String,
        ord: _map(t)['ord']! as int,
        front: _map(t)['front']! as String,
        back: _map(t)['back']! as String,
        ankiNum: _map(t)['ankiNum'] as int?,
        deleted: _map(t)['deleted'] == true,
      ),
  ],
  css: b['css']! as String,
  termFieldId: b['termFieldId'] as String?,
);

/// 内核对一个实体用例的结果（序列化成与向量同形状）；坏数据抛 [FormatException]。
Map<String, Object?> _runEntity(Map<String, Object?> v) {
  final Map<String, Object?> server = _map(v['server']);
  final List<SrsEditItem> items = _items(v['edits'], server);
  // 坏数据用例（kind = edits）没有身份记录，只要寄存器。
  final SrsEntitySource src = SrsEntitySource.record(
    v['record'] == null
        ? const SrsEntityRecord(
            id: 'x',
            profileUid: 'p',
            kind: SrsEntityKind.note,
            payload: <String, Object?>{},
          )
        : SrsEntityRecord.fromJson(_map(v['record'])),
    items,
  );
  final (SrsEntityEdits edits, Object? view) = switch (v['kind']) {
    'note' => () {
      final SrsNoteView n = srsMaterializeNotes(<SrsEntitySource>[src]).single;
      return (n.edits, _noteJson(n));
    }(),
    'notetype' => () {
      final Object? b = v['builtin'];
      final SrsNoteTypeView t = srsMaterializeNoteTypes(
        <(SrsEntitySource, SrsBuiltinNoteType?)>[
          (src, b == null ? null : _builtinOf(_map(b))),
        ],
      ).single;
      return (t.edits, _noteTypeJson(t));
    }(),
    'deck' => () {
      final SrsDeckView d = srsMaterializeDecks(<SrsEntitySource>[src]).single;
      return (d.edits, _deckJson(d));
    }(),
    _ => (srsEntityEditsOf(<List<SrsEditItem>>[items]).single, null),
  };
  return <String, Object?>{
    'regs': _regs(edits),
    'deletedAt': edits.deletedAt,
    'concurrent': <String>[
      for (final SrsFieldEdit e in edits.concurrentWithDelete) e.id,
    ],
    'view': view,
    'noop': <Object?>[
      for (final List<Object?> n
          in ((_map(v['expect'])['noop'] as List?) ?? const <Object?>[])
              .cast<List<Object?>>())
        <Object?>[
          n[0],
          n[1],
          srsEntityEditIsNoop(
            edits,
            n[0]! as String,
            jsonDecode(n[1]! as String),
          ),
        ],
    ],
  };
}

bool _isError(Map<String, Object?> e) => e['error'] != null;

void main() {
  test('原生库可加载（硬依赖）', () {
    expect(FushiFsrs.instance, isNotNull, reason: 'fushi_fsrs 原生库缺失');
  });

  final List<Map<String, Object?>> vectors = _vectors();
  List<Map<String, Object?>> ofKind(Set<String> kinds) =>
      <Map<String, Object?>>[
        for (final Map<String, Object?> v in vectors)
          if (kinds.contains(v['kind'])) v,
      ];

  test('向量规模哨兵', () {
    expect(vectors, hasLength(2400));
    int conflicted = 0;
    int concurrent = 0;
    int noopTrue = 0;
    int styled = 0;
    for (final Map<String, Object?> v in ofKind(<String>{
      'note',
      'notetype',
      'deck',
      'profile',
    })) {
      final Map<String, Object?> e = _map(v['expect']);
      if (_isError(e)) continue;
      for (final Object? r in e['regs']! as List<Object?>) {
        if ((r! as List)[2] == true) conflicted++;
      }
      if ((e['concurrent']! as List).isNotEmpty) concurrent++;
      for (final Object? n in e['noop']! as List<Object?>) {
        if ((n! as List)[2] == true) noopTrue++;
      }
      if (jsonEncode(v['edits']).contains('_fushi_style_')) styled++;
    }
    expect(conflicted, greaterThan(800));
    expect(concurrent, greaterThan(150));
    expect(noopTrue, greaterThan(500));
    expect(styled, greaterThan(100));
  });

  test('实体：寄存器 / 删除 / 删除并发 / 物化视图 / no-op 与旧实现逐条一致', () {
    int checked = 0;
    int unsetAdjusted = 0;
    int deletedPendingAdjusted = 0;
    int noopAdjusted = 0;
    final Map<Object?, int> mistyped = <Object?, int>{};
    for (final Map<String, Object?> v in ofKind(<String>{
      'note',
      'notetype',
      'deck',
      'profile',
      'edits',
    })) {
      final Map<String, Object?> e = _map(v['expect']);
      // `edits` 是坏数据（记录本身解不开），照旧要报错；别的错误都是值的类型不符。
      if (_isError(e) && v['kind'] != 'edits') {
        final Map<String, Object?> got = _runEntity(v);
        final Map<String, Object?> want = _runEntity(
          _withMistypedValuesUnset(v),
        );
        // 冲突按原值判（折叠口径不变，坏值与好值并存仍是冲突），所以只比视图，不比寄存器与由它得出的待裁决。
        String viewOf(Map<String, Object?> r) =>
            jsonEncode(_map(r['view'])..remove('pending'));
        expect(viewOf(got), viewOf(want), reason: jsonEncode(v));
        mistyped[v['kind']] = (mistyped[v['kind']] ?? 0) + 1;
        continue;
      }
      if (_isError(e)) {
        expect(
          () => _runEntity(v),
          throwsFormatException,
          reason: jsonEncode(v),
        );
        continue;
      }
      final Map<String, Object?> got = _runEntity(v);
      expect(got['regs'], e['regs'], reason: 'regs ${jsonEncode(v)}');
      if (v['kind'] == 'edits') continue;
      expect(got['deletedAt'], e['deletedAt']);
      expect(got['concurrent'], e['concurrent']);
      final Object? before = _withBuiltinDefaultRwkvQueue(
        _withEmptySteps(_withLaterDefaults(e['view']), v),
        v,
      );
      final Object? unset = _withNullMapEntriesUnset(before, v);
      if (jsonEncode(unset) != jsonEncode(before)) unsetAdjusted++;
      final Object? want = _withDeletedPendingOnlyConcurrent(unset, v);
      if (jsonEncode(want) != jsonEncode(unset)) deletedPendingAdjusted++;
      expect(jsonEncode(got['view']), jsonEncode(want), reason: jsonEncode(v));
      final Object? noop = _withDeletedDecisionWrites(e['noop'], v);
      if (jsonEncode(noop) != jsonEncode(e['noop'])) noopAdjusted++;
      expect(got['noop'], noop, reason: jsonEncode(v));
      checked++;
    }
    expect(checked, greaterThan(1200));
    // BUG-6458 / BUG-6473 语义偏离的向量条数（旧实现抛类型错误的，全部在内）。
    expect(mistyped, <Object?, int>{'note': 10, 'notetype': 9, 'deck': 7});
    // BUG-3987 语义偏离实际改动的向量条数（全部来自 null 的 f/ fieldDef/ tmplDef/ fieldDesc/）。
    expect(unsetAdjusted, 33);
    // BUG-5881 语义偏离实际改动的向量条数（已删、有字段冲突、没有与删除并发的修改的笔记）。
    expect(deletedPendingAdjusted, 2);
    // 同一处改动的写入一侧：删除待裁决时同值的删除不再算空写（向量条数）。
    expect(noopAdjusted, 34);
  });

  test('整批与逐个同结果（一批多个实体一次 FFI）', () {
    final List<Map<String, Object?>> notes = <Map<String, Object?>>[
      for (final Map<String, Object?> v in ofKind(<String>{'note'}))
        if (!_isError(_map(v['expect']))) v,
    ];
    final List<SrsNoteView> batch = srsMaterializeNotes(<SrsEntitySource>[
      for (final Map<String, Object?> v in notes)
        SrsEntitySource.record(
          SrsEntityRecord.fromJson(_map(v['record'])),
          _items(v['edits'], _map(v['server'])),
        ),
    ]);
    for (int i = 0; i < notes.length; i++) {
      final Map<String, Object?> e = _map(notes[i]['expect']);
      expect(
        jsonEncode(_noteJson(batch[i])),
        jsonEncode(
          _withDeletedPendingOnlyConcurrent(
            _withNullMapEntriesUnset(e['view'], notes[i]),
            notes[i],
          ),
        ),
      );
      expect(_regs(batch[i].edits), e['regs']);
    }
  });

  test('内存里的记录（SrsEntityEdits.build）与落库原文同结果', () {
    for (final Map<String, Object?> v in ofKind(<String>{'note', 'deck'})) {
      final Map<String, Object?> e = _map(v['expect']);
      if (_isError(e)) continue;
      final Map<String, Object?> server = _map(v['server']);
      final SrsEntityEdits built = SrsEntityEdits.build(<SrsFieldEdit>[
        for (final Object? j in v['edits']! as List<Object?>)
          SrsFieldEdit.fromJson(
            (jsonDecode(j! as String) as Map).cast<String, Object?>(),
          ),
      ], serverTimeOf: (String id) => server[id] as int?);
      expect(_regs(built), e['regs']);
      expect(built.deletedAt, e['deletedAt']);
    }
  });

  test('落库支配裁剪与旧实现逐条一致', () {
    int deleted = 0;
    for (final Map<String, Object?> v in ofKind(<String>{'landing'})) {
      final Map<String, Object?> e = _map(v['expect']);
      final List<SrsEditItem> existing = _items(
        v['existing'],
        const <String, Object?>{},
      );
      final List<SrsEditItem> incoming = _items(
        v['incoming'],
        const <String, Object?>{},
      );
      final SrsLanding got = srsLandEdits(existing, incoming);
      expect(got.landed, e['landed'], reason: jsonEncode(v));
      final List<SrsEditItem> all = <SrsEditItem>[...existing, ...incoming];
      expect(<String>[
        for (final List<int> d in got.dominated)
          for (final int i in d) all[i].edit.id,
      ], e['deleted']);
      deleted += (e['deleted']! as List).length;
    }
    expect(deleted, greaterThan(50));
  });

  test('Anki 导入判重与旧 srsImportEquivalent 逐条一致（整批一次 FFI）', () {
    final List<Map<String, Object?>> cases = ofKind(<String>{'import'});
    SrsReviewLog log(Object? j) => SrsReviewLog.fromJson(
      (jsonDecode(j! as String) as Map).cast<String, Object?>(),
    );
    final List<bool> got = srsImportEquivalentAny(
      <(SrsReviewLog, List<SrsReviewLog>)>[
        for (final Map<String, Object?> v in cases)
          (
            log(v['imported']),
            <SrsReviewLog>[
              for (final Object? n in v['natives']! as List<Object?>) log(n),
            ],
          ),
      ],
    );
    expect(got, <bool>[
      for (final Map<String, Object?> v in cases) v['expect']! as bool,
    ]);
    expect(got.where((bool b) => b).length, greaterThan(15));
  });

  test('卡片历史：排序与钳位标记与旧 sortKeyOf 一致', () {
    int clamped = 0;
    for (final Map<String, Object?> v in ofKind(<String>{'clamp'})) {
      final Map<String, Object?> e = _map(v['expect']);
      final Map<String, Object?> server = _map(v['server']);
      final SrsCardHistory h = SrsCardHistory(<SrsReviewLog>[
        for (final Object? j in v['logs']! as List<Object?>)
          SrsReviewLog.fromJson(
            (jsonDecode(j! as String) as Map).cast<String, Object?>(),
          ),
      ], serverTimeOf: (String id) => server[id] as int?);
      expect(<String>[for (final SrsReviewLog l in h.all) l.id], e['all']);
      expect(<String>[
        for (final SrsReviewLog l in h.all)
          if (h.isClamped(l)) l.id,
      ], e['clamped']);
      for (int i = 1; i < h.all.length; i++) {
        expect(h.isAfter(h.all[i], h.all[i - 1]), isTrue);
        expect(h.isAfter(h.all[i - 1], h.all[i]), isFalse);
      }
      clamped += (e['clamped']! as List).length;
    }
    expect(clamped, greaterThan(100));
  });
}
