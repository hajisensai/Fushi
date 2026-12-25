// tests-for-changes: fushi/lib/src/ops/**
// tests-for-changes: packages/fushi_cli/lib/src/ops/**
// tests-for-changes: packages/fushi_engine/lib/sync/**

import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';

/// 任何存储访问都会经 `ref` 取 `AppModel`：这里一碰就抛，用来分辨「撤销在进后端之前就
/// 有了结论」和「撤销进了后端的条件比较」。
class _PoisonedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw const _ReachedBackend();
}

class _ReachedBackend implements Exception {
  const _ReachedBackend();
}

/// 升级前（条件撤销之前，develop 版本）写进 `ai_agent_actions.undo_payload_json` 的载荷
/// 形状。那一代没有字段范围键（`_fushiUndoFields`），也没有写入凭据（偏好写版本、文件
/// 摘要、任务创建时刻……），形状来自 develop 的撤销通用件：
///
/// - `snapshot`：`OpDescribeKit.snapshotUndo` / `readBackUndo` 的 `{params, old, new}`；
/// - `scoped`：`opScopedSnapshotUndo` 的 `{params, body, old, new}`；
/// - `byId`：`inverseRouteUndo` 与大多数 `opCustomUndo` 的「对象 id + 设备」；
/// - `empty`：没有任何键（损坏 / 被截断的记录）。
///
/// 值都是不存在的对象（`legacy-…`），不指向任何真实文件。
const Map<String, Map<String, Object?>> _legacyFamilies =
    <String, Map<String, Object?>>{
      'empty': <String, Object?>{},
      'snapshot': <String, Object?>{
        'params': <String, Object?>{
          'id': 'legacy-1',
          'key': 'book:legacy-1',
          'name': 'legacy-1',
        },
        'old': 'legacy-old',
        'new': 'legacy-new',
      },
      'scoped': <String, Object?>{
        'params': <String, Object?>{'id': 'legacy-1', 'key': 'book:legacy-1'},
        'body': <String, Object?>{'id': 'legacy-1', 'key': 'book:legacy-1'},
        'old': 'legacy-old',
        'new': 'legacy-new',
      },
      'byId': <String, Object?>{
        'id': 'legacy-1',
        'key': 'book:legacy-1',
        'jobId': 'legacy-1',
        'device': null,
      },
    };

/// 各操作遇到升级前载荷时的结论表（操作 id → 载荷形状 → 结论）。只在本文件用
/// `FUSHI_OP_UNDO_LEGACY_WRITE=1 dart tool/heavy.dart --here=write-baseline -- flutter test
/// test/ops/op_undo_legacy_payload_test.dart --no-pub` 重写。
const String _goldenPath = 'test/ops/goldens/op_undo_legacy_payload.json';

/// 一次撤销的结论：
/// - `superseded` / `failed`：没进后端就判了，什么都没写；
/// - `backend`：进了这个操作的存储后端——之后写不写由后端的条件比较决定（见下面的
///   说明）；
/// - `error:type` / `error:format`：读载荷时就抛了（字段类型不对 / 不是数字等），操作
///   记录页把它报成撤销失败，什么都没写。只认这两种「载荷读不懂」的异常；别的异常
///   不是合法结论，原样抛出让用例红（不拿一个兜底把实现里的错记成「拒绝」）。
Future<String> _verdict(OpUndo undo, Map<String, Object?> payload) async {
  try {
    final OpUndoOutcome outcome = await undo.revert(
      (jsonDecode(jsonEncode(payload)) as Map).cast<String, Object?>(),
    );
    return outcome.status.name;
  } on _ReachedBackend {
    return 'backend';
  } on TypeError {
    return 'error:type';
  } on FormatException {
    return 'error:format';
  }
}

/// 允许的结论（见 [_verdict]）。`done` / `partial` 不在里面。
const Set<String> _allowedVerdicts = <String>{
  'superseded',
  'failed',
  'backend',
  'error:type',
  'error:format',
};

void main() {
  /// 结论（拍板 pr5159a，2026-12-14）：
  ///
  /// 升级前的操作记录**不保证可撤销**。条件撤销按「字段 + 写入凭据」比较后才写，旧
  /// 记录没有凭据：
  /// 1. 没有一个操作会在不看现状的情况下把旧载荷当成「已撤销」——本表里不允许出现
  ///    `done` / `partial`（这两种结论只可能来自后端比较过之后）；
  /// 2. 偏好类（经 `preferenceRestore`）缺写版本、文件类缺摘要等，在进后端之前或后端
  ///    比较的第一步就判 `superseded`；
  /// 3. 结论是 `backend` 的操作把旧载荷交给了自己的条件还原：后端在同一事务 / 写锁里
  ///    拿「现状」和载荷里的 `new` / 对象身份比较，对不上就 `superseded`、对象不在就
  ///    `superseded` 或 `failed`，对得上才写回 `old`——这是 develop 版本就有的「值没被
  ///    别人改过才还原」语义，每个操作的这条比较由它自己的行为测试钉住
  ///    （`op_undo_contract_coverage_test.dart`）。下载任务、订阅这类明确承诺「读得出
  ///    每一代旧载荷」的，另有真实后端上的旧载荷用例
  ///    （`packages/fushi_server/test/download_ops_contract_test.dart`「旧格式载荷」）。
  ///
  /// 本表把「哪些操作对哪种旧形状走哪条路」钉成金样：以后谁改了某个撤销对旧载荷的
  /// 处理（多放行、或改成拒绝），金样会变，评审时看得见。
  test('各可撤销操作遇到升级前（develop 版本）载荷：结论只会是拒绝或交后端条件比较', () async {
    final OpContext context = OpContext(ref: _PoisonedRef());
    final OpCatalog catalog = buildAppOpCatalog(
      context,
      buildDomainOpRoutes(context),
    );
    final Map<String, Map<String, String>> table =
        <String, Map<String, String>>{};
    final List<String> violations = <String>[];
    final List<FushiOp> undoable = <FushiOp>[
      for (final FushiOp op in catalog.ops)
        if (op.undo != null) op,
    ]..sort((FushiOp a, FushiOp b) => a.id.compareTo(b.id));
    expect(undoable, isNotEmpty);
    for (final FushiOp op in undoable) {
      final Map<String, String> row = <String, String>{};
      for (final MapEntry<String, Map<String, Object?>> family
          in _legacyFamilies.entries) {
        String verdict;
        try {
          verdict = await _verdict(op.undo!, family.value);
        } on Object catch (error) {
          // 不属于「载荷读不懂」的异常不是合法结论：记进违规清单，一次跑完全表。
          verdict = 'threw ${error.runtimeType}: $error';
        }
        if (!_allowedVerdicts.contains(verdict)) {
          violations.add('${op.id} × ${family.key} → $verdict');
        }
        row[family.key] = verdict;
      }
      table[op.id] = row;
    }
    expect(
      violations,
      isEmpty,
      reason:
          '这些操作把升级前的载荷在没看现状的情况下判成了已撤销 / 部分撤销：旧记录没有'
          '写入凭据，只能拒绝或交后端的条件比较。「这次什么都没改」要由记账时冻结的字段'
          '范围证明（OpUndo.affectedFields 回空集，由 OpUndo.revert 统一判），不在 '
          'restore 里凭载荷缺某个键就回 done：\n${violations.join('\n')}',
    );

    final File file = File(_goldenPath);
    final String actual =
        '${const JsonEncoder.withIndent('  ').convert(table)}\n';
    if (Platform.environment['FUSHI_OP_UNDO_LEGACY_WRITE'] == '1') {
      file.writeAsStringSync(actual);
      return;
    }
    expect(file.existsSync(), isTrue, reason: '缺 $_goldenPath：按文件头的命令生成');
    final Map<String, Object?> golden =
        jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    final List<String> drift = <String>[
      for (final String id in <String>{
        ...table.keys,
        ...golden.keys,
      }.toList()..sort())
        if (jsonEncode(table[id]) != jsonEncode(golden[id]))
          '$id: 金样 ${jsonEncode(golden[id])} → 现在 ${jsonEncode(table[id])}',
    ];
    expect(
      drift,
      isEmpty,
      reason:
          '这些操作对升级前载荷的处理变了（新加的可撤销操作也要进表）。确认没有把旧载荷'
          '多放行成误写之后，按文件头的命令重写金样：\n${drift.join('\n')}',
    );
  });
}
