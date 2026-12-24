// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_engine/lib/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/preference_keys.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/aggregate_push_receipt.dart';
import 'package:fushi_engine/sync/collection_settled_tombstones.dart';
import 'package:fushi_engine/sync/video_metadata_pull_ledger.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';

/// 架构重构 F5 第一步在 app 登记表上的落点：写偏好抬不抬跨进程水位 `prefs_version` 按
/// 键类别（`PrefKeyRegistry.signalsOtherProcesses`）。别的进程（`:popup`、悬浮词典、
/// 第二块屏面板）只靠这个水位决定要不要整表重载偏好缓存，所以：
/// * 它们从**自己的缓存**读的状态键必须声明成跨进程状态（漏了 = 弹窗拿着过期值）；
/// * 高频写的状态键必须声明成状态（漏了 = 每写一次别的进程整表重读，F5 想消掉的代价）。
void main() {
  bool signals(String key) => kFushiPrefRegistry.signalsOtherProcesses(key);

  test('弹窗类宿主从自己的偏好缓存读的状态键：写入抬水位', () {
    for (final String key in <String>[
      // 主进程发布给 `:popup` 镜像的作品会话。
      kWorkProfileSessionPrefKey,
      // `srsMiningTarget` / `moduleEnabled(ModuleId.srs)` 的判定标记：新装时主进程
      // 只写这一把键，不抬水位的话先起来的热弹窗一直按判定前读。
      PreferencesRepository.srsMiningTargetInstallDefaultKey,
      // AI 多 key 轮换的冷却记录：弹窗查词的 AI 请求从自己的缓存挑 key。
      PreferencesRepository.aiKeyHealthPrefKey,
      // `:popup` 启动时也跑远程查词开关迁移，从缓存读这个标记。
      PreferencesRepository.remoteLookupHostSwitchesMigratedKey,
    ]) {
      expect(signals(key), isTrue, reason: key);
    }
  });

  test('每个按通道分槽的基名 × 全部通道：已登记且写入不抬水位', () {
    for (final String base in SyncRepository.perChannelPrefBases) {
      for (final SyncChannelScope scope in SyncChannelScope.all) {
        final String key = scope.key(base);
        expect(kFushiPrefRegistry.isDeclared(key), isTrue, reason: key);
        expect(signals(key), isFalse, reason: key);
      }
    }
  });

  test('源码里每一处 SyncChannelScope.key(<基名>) 都在按通道基名清单里', () {
    final Set<String> bases = _perChannelBasesUsedInSource();
    // 非空 = 扫描确实扫到了（防目录或正则失效后零命中假绿）。
    expect(bases, contains('sync_aggregate_last_pushed_hash'));
    expect(
      bases.difference(SyncRepository.perChannelPrefBases.toSet()),
      isEmpty,
      reason:
          '新增的按通道偏好键要在 SyncRepository.prefKeyDefs 登记（类别、策略与真实编码）'
          '并计入 perChannelPrefBases',
    );
  });

  test('聚合快照上次上传哈希：登记的编码与引擎实际读写（getPrefTyped<String>）一致', () {
    for (final SyncChannelScope scope in SyncChannelScope.all) {
      final String key = scope.key(kAggregateLastPushedHashPrefBase);
      final PrefKeyDef? def = kFushiPrefRegistry.lookup(key);
      expect(def, isA<PrefKey<String>>(), reason: key);
      final PrefKey<String> typed = def! as PrefKey<String>;
      // 引擎经 setPrefTyped<String> 写 = PrefCodec.encode；登记表按同一编码读回。
      expect(typed.encode('h1'), PrefCodec.encode('h1'), reason: key);
      expect(typed.decode(PrefCodec.encode('h1')), 'h1', reason: key);
      expect(typed.decode(null), '', reason: key);
    }
  });

  test('按通道分槽的键族（互联 host 的账、刮削元数据的账、已裁决的合集墓碑）：写入不抬水位', () {
    for (final SyncChannelScope scope in SyncChannelScope.all) {
      for (final String key in <String>[
        aggregateHostLedgerPrefKey(scope),
        videoMetadataPullLedgerPrefKey(scope),
        collectionSettledTombstonesPrefKey(scope),
      ]) {
        expect(kFushiPrefRegistry.lookup(key), isA<PrefKeyFamily<String>>());
        expect(signals(key), isFalse, reason: key);
        expect(
          SyncRepository.deviceLocalPrefKeys.contains(key),
          isTrue,
          reason: '随备份带走会让新设备以为都拉过了：$key',
        );
      }
    }
  });

  test('用户设置与未登记的键：写入抬水位', () {
    expect(signals('nobody_registered_me'), isTrue);
    expect(signals(kDesktopCloseToTrayPref.name), isTrue);
  });

  test('版本键自己登记为状态（写库入口另外排除它，不在自己的值上再抬）', () {
    expect(signals(PreferencesRepository.prefsVersionKey), isFalse);
  });
}

/// 扫描 app 与引擎源码里 `<…scope…>.key(<基名>)`、`SyncChannelScope.xxx(…).key(<基名>)`
/// 的每一处调用，把基名解析成字符串（字面量直接取；标识符按源码里同名变量 / 常量声明的
/// 字符串字面量初值解析）。调用点与常量声明都按语法树取：注释、字符串里的同形文本不是
/// AST 节点，不算。解析不出来的调用点必须在 [_kNotPrefBaseCallSites] 里写明理由，否则
/// 直接失败——不让「换了个写法」悄悄漏出扫描。
Set<String> _perChannelBasesUsedInSource() {
  final Map<String, String> sources = <String, String>{
    for (final SourceFile f in <SourceFile>[
      for (final String corpusRoot in <String>[
        'lib',
        '../packages/fushi_engine/lib',
      ])
        ...dartSourcesUnder(corpusRoot),
    ])
      f.path: f.text,
  };
  // （文件名, 实参原文, 唯一的位置实参——不是恰好一个位置实参时为 null，照报未解析）。
  final List<(String, String, Expression?)>
  sites = <(String, String, Expression?)>[
    for (final MapEntry<String, String> e in sources.entries)
      if (e.value.contains('ChannelScope'))
        for (final MethodInvocation call in nodesOf<MethodInvocation>(
          DartSource(e.value).unit,
        ))
          if (call.methodName.name == 'key' && _isChannelScope(call.realTarget))
            (
              File(e.key).uri.pathSegments.last,
              call.argumentList.arguments
                  .map((Argument a) => a.toSource())
                  .join(', '),
              switch (call.argumentList.arguments) {
                NodeList<Argument>(length: 1, single: final Expression a) => a,
                _ => null,
              },
            ),
  ];
  // 标识符实参（`_keyRootFolderId`、`SyncRepository.syncRemoteAccountPrefBase`）按名字
  // 找声明：只解析原文里出现了这些名字的文件。
  final Set<String> names = <String>{
    for (final (String _, String _, Expression? arg) in sites)
      if (_identifierName(arg) case final String name) name,
  };
  final Map<String, Set<String>> consts = <String, Set<String>>{};
  for (final String src in sources.values) {
    if (!names.any(src.contains)) continue;
    for (final VariableDeclaration v in nodesOf<VariableDeclaration>(
      DartSource(src).unit,
    )) {
      final Expression? init = v.initializer;
      if (names.contains(v.name.lexeme) && init is SimpleStringLiteral) {
        (consts[v.name.lexeme] ??= <String>{}).add(init.value);
      }
    }
  }
  final Set<String> bases = <String>{};
  final List<String> unresolved = <String>[];
  for (final (String file, String argSource, Expression? arg) in sites) {
    final String site = '$file:$argSource';
    if (_kNotPrefBaseCallSites.contains(site)) continue;
    final String? base = switch (arg) {
      SimpleStringLiteral(:final String value) => value,
      _ => switch (consts[_identifierName(arg)]) {
        final Set<String> values when values.length == 1 => values.single,
        _ => null,
      },
    };
    if (base == null) {
      unresolved.add(site);
    } else {
      bases.add(base);
    }
  }
  expect(unresolved, isEmpty, reason: '解析不出基名的 scope.key(...) 调用点');
  return bases;
}

/// `.key(` 的接收者是名字以 scope / Scope 结尾的标识符（`scope`、`channelScope`、
/// `widget.scope`），或 `SyncChannelScope.xxx(…)` 的返回值。
bool _isChannelScope(Expression? target) => switch (target) {
  SimpleIdentifier(:final String name) => _scopeName(name),
  PrefixedIdentifier(:final SimpleIdentifier identifier) => _scopeName(
    identifier.name,
  ),
  PropertyAccess(:final SimpleIdentifier propertyName) => _scopeName(
    propertyName.name,
  ),
  final MethodInvocation call => switch (receiverOf(call)) {
    SimpleIdentifier(name: 'SyncChannelScope') => true,
    _ => false,
  },
  _ => false,
};

bool _scopeName(String name) =>
    name.endsWith('scope') || name.endsWith('Scope');

/// 标识符实参的名字（`A.b` 取 `b`）；别的形态返回 null。
String? _identifierName(Expression? e) => switch (e) {
  SimpleIdentifier(:final String name) => name,
  PrefixedIdentifier(:final SimpleIdentifier identifier) => identifier.name,
  PropertyAccess(:final SimpleIdentifier propertyName) => propertyName.name,
  _ => null,
};

/// 不是「偏好键基名」的 `scope.key(...)` 调用点（`<文件名>:<实参>`）及理由。
const Set<String> _kNotPrefBaseCallSites = <String>{
  // `sync_baselines` 表的进度基线维度名，不是偏好键（`progressBaselineDimensionOf`）。
  "sync_manager.dart:'progress'",
  // 登记表自身按基名清单展开的循环变量。
  'sync_repository.dart:base',
};
