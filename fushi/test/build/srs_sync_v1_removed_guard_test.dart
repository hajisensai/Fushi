// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_core/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**
// tests-for-changes: packages/fushi_srs/lib/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        AdjacentStrings,
        AstNode,
        ClassDeclaration,
        Comment,
        CompilationUnit,
        EnumDeclaration,
        ExtensionDeclaration,
        ExtensionTypeDeclaration,
        FormalParameter,
        FunctionDeclaration,
        InstanceCreationExpression,
        InterpolationString,
        MethodDeclaration,
        MixinDeclaration,
        NamedType,
        SimpleIdentifier,
        SimpleStringLiteral,
        TypeAlias,
        VariableDeclaration;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

/// 复习同步 v2 替换了旧同步层与旧定时备份层（docs/specs/2026-10-25-srs-sync-v2-plan.md P7：「无双份实现」）。
/// 旧实现已整体删除：任何生产代码重新引用它们的符号或文件，就是又长出了第二套同步 / 备份。
///
/// 只扫生产源码（各包 `lib/`）；注释里提到旧名字不算（经 AST 跳过注释）。
const Set<String> _removedSymbols = <String>{
  'SrsSyncEngine',
  'SrsSyncDirectory',
  'SrsSyncReplica',
  'SrsMemoryReplica',
  'SrsSyncLocalState',
  'SrsDirectoryState',
  'SrsSyncOptions',
  'SrsCursorFile',
  'SrsBackupStore',
  'SrsBackupController',
  'SrsBackupLimits',
  'SrsBackupArchive',
  'SrsBackupManifest',
  'SrsBackupSnapshotReader',
  'srsPointInTimeRestore',
  'srsBackupControllerProvider',
  'srsBackupStoreProvider',
};

const List<String> _removedPathFragments = <String>[
  'srs_backup_store.dart',
  'srs_backup_retention.dart',
  'srs_point_in_time_restore.dart',
  'srs_asset_store_directory.dart',
  'fushi_srs/src/sync/',
];

const Set<String> _removedSyncRelativePaths = <String>{
  'src/sync/sync_engine.dart',
  'src/sync/sync_files.dart',
  'src/sync/memory_replica.dart',
};

final List<String> _removedNeedles = <String>[
  ..._removedSymbols,
  ..._removedPathFragments,
  ..._removedSyncRelativePaths,
];

String? _declaredName(AstNode node) => switch (node) {
  ClassDeclaration() => node.namePart.typeName.lexeme,
  EnumDeclaration() => node.namePart.typeName.lexeme,
  MixinDeclaration() => node.name.lexeme,
  ExtensionDeclaration() => node.name?.lexeme,
  ExtensionTypeDeclaration() => node.namePart.typeName.lexeme,
  TypeAlias() => node.name.lexeme,
  FunctionDeclaration() => node.name.lexeme,
  MethodDeclaration() => node.name.lexeme,
  VariableDeclaration() => node.name.lexeme,
  FormalParameter() => node.name?.lexeme,
  _ => null,
};

void _collectRemovedHits(
  String path,
  CompilationUnit unit,
  List<String> offenders,
) {
  for (final SimpleIdentifier id in nodesOf<SimpleIdentifier>(unit)) {
    if (id.thisOrAncestorOfType<Comment>() != null) continue;
    if (_removedSymbols.contains(id.name)) {
      offenders.add('$path: ${id.name}');
    }
  }
  for (final NamedType type in nodesOf<NamedType>(unit)) {
    if (type.thisOrAncestorOfType<Comment>() != null) continue;
    if (_removedSymbols.contains(type.name.lexeme)) {
      offenders.add('$path: ${type.name.lexeme}');
    }
  }
  // `new` / `const` 的命名构造，类名不在 NamedType.name 上（见 constructedNameOf）。
  for (final InstanceCreationExpression e
      in nodesOf<InstanceCreationExpression>(unit)) {
    final String name = constructedNameOf(e).type;
    if (_removedSymbols.contains(name)) offenders.add('$path: $name');
  }
  for (final AstNode node in nodesOf<AstNode>(unit)) {
    final String? name = _declaredName(node);
    if (name != null && _removedSymbols.contains(name)) {
      offenders.add('$path: $name');
    }
  }

  void checkString(String value, {required bool exactRelative}) {
    for (final String fragment in _removedPathFragments) {
      if (value.contains(fragment)) {
        offenders.add('$path: $fragment');
      }
    }
    if (exactRelative && _removedSyncRelativePaths.contains(value)) {
      offenders.add('$path: $value');
    }
  }

  for (final SimpleStringLiteral lit in nodesOf<SimpleStringLiteral>(unit)) {
    if (lit.parent is AdjacentStrings) continue;
    checkString(lit.value, exactRelative: true);
  }
  for (final AdjacentStrings lit in nodesOf<AdjacentStrings>(unit)) {
    final String? joined = lit.stringValue;
    if (joined != null) {
      checkString(joined, exactRelative: true);
    }
  }
  for (final InterpolationString part in nodesOf<InterpolationString>(unit)) {
    checkString(part.value, exactRelative: false);
  }
}

void main() {
  test('生产源码不再引用旧 SRS 同步引擎 / 旧定时备份', () {
    final List<String> roots = <String>[
      'lib',
      for (final String pkg in <String>[
        'fushi_engine',
        'fushi_srs',
        'fushi_core',
        'fushi_server',
      ])
        '../packages/$pkg/lib',
    ];
    int scanned = 0;
    final List<String> offenders = <String>[];
    for (final String root in roots) {
      expect(
        Directory(root).existsSync(),
        isTrue,
        reason: '请从 fushi/ 包根跑测试：$root',
      );
      for (final SourceFile e in dartSourcesUnder(root)) {
        scanned++;
        if (!mentionsAny(e.masked, _removedNeedles)) continue;
        _collectRemovedHits(e.path, e.unit, offenders);
      }
    }
    expectScanScale(
      scanned,
      what: '各包 lib/ 下的 .dart',
      atLeast: 2000,
      measured: 2729,
    );
    expect(offenders, isEmpty);
  });
}
