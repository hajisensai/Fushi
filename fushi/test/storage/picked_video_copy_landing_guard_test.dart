// tests-for-changes: fushi/lib/**
// tests-for-changes: fushi/test/**
// tests-for-changes: packages/fushi_core/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_engine/test/**
// tests-for-changes: packages/fushi_server/lib/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// 拍板台 `design-b3-d3-playlist-ledger` 守卫：选择器副本（导入链：选择器 / iOS 收件箱）的
/// 落点只能是受管区域，副本只由受管文件账本（`ManagedFileKeeper`）回收。
///
/// 起因：iOS file_picker 的副本原样落在容器 `tmp/`（缓存根，不是受管根），账本登记不到，
/// 只能靠删视频时按「副本目录」另开一条显式删除路径回收——同一份副本两个删除者，`tmp/`
/// 被系统清掉后还留下坏路径。收口后：
///  1. 视频行能指着的 app 自有副本只落在两个区域：选择器副本区域（`imported_videos`，唯一
///     写入口 `adoptPickedVideoCopy`，区域由它自己取）与收件箱批次区域（`inbox_imports`，
///     批次根只取 `AppPaths.inboxImportsDirectory()`）；
///  2. 两个区域都在受管根上，且 `video_books.video_path` / `playlist_json` 的账本声明正好
///     是这两个区域——落进去就有人收，收的只有账本；
///  3. 删视频行的仓库路径里再没有「副本目录」这个概念（旧口 `pickerImportCopyDirectories` /
///     `isPickerImportCopyPath` / `keepLocalFiles` 全仓不许再出现）。
void main() {
  final Set<StorageArea> landing = <StorageArea>{
    EngineStorageArea.pickedVideoCopies,
    AppStorageArea.inboxImports,
  };

  test('副本落点区域都在受管根上、不被更深的区域遮住', () {
    final ManagedAreaTable table = kAppStorageAreas.managedAreas;
    for (final StorageArea area in landing) {
      expect(kManagedFileRoots, contains(area.root), reason: area.id);
      expect(area.root.wholeRootIsCache, isFalse, reason: area.id);
      expect(
        table.areaOf(area.root, '${area.relativePath}/x/probe.mp4')?.id,
        area.id,
        reason: '${area.id} 里的文件被认成了别的区域',
      );
    }
    expect(EngineStorageArea.pickedVideoCopies.id, kPickedVideoCopiesArea);
    expect(AppStorageArea.inboxImports.id, kInboxImportsArea);
  });

  test('video_path / playlist_json 的账本声明正好是副本落点区域', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final Set<String> want = <String>{
      for (final StorageArea a in landing) a.id,
    };
    for (final String column in <String>['video_path', 'playlist_json']) {
      final StoredPathColumn spec = storedPathColumnsAt(kFushiDbSchemaVersion)
          .singleWhere(
            (StoredPathColumn c) =>
                c.of(db).tableName == 'video_books' && c.of(db).name == column,
          );
      expect(spec.ledger, isNotNull, reason: column);
      expect(spec.ledger!.owner, ManagedFileOwnerKind.videoBook);
      expect(spec.ledger!.areas, want, reason: column);
    }
  });

  test('选择器副本只经 adoptPickedVideoCopy 落地，落点由它自己取', () {
    const String path =
        '../packages/fushi_engine/lib/media/video/video_local_files.dart';
    final String src = File(path).readAsStringSync();
    final FunctionDeclaration decl =
        DartSource.file(path).declaration('adoptPickedVideoCopy')
            as FunctionDeclaration;
    expect(
      decl.functionExpression.parameters!.toSource(),
      isNot(contains('Directory')),
      reason: '调用方不得给出落点目录：选择器副本只能落在选择器副本区域',
    );
    expect(src, contains('enginePaths.pickedVideoCopiesDirectory()'));
    // 写入口唯一：别处不许拿到区域目录自己往里写。
    final List<String> writers = <String>[
      for (final SourceFile f in <SourceFile>[
        for (final String corpusRoot in <String>[
          'lib',
          '../packages/fushi_engine/lib',
        ])
          ...dartSourcesUnder(corpusRoot),
      ])
        if (!f.path.endsWith('engine_paths.dart') &&
            f.masked.contains('pickedVideoCopiesDirectory()'))
          _rel(f.path),
    ];
    expect(writers, <String>[
      'packages/fushi_engine/lib/media/video/video_local_files.dart',
    ]);
  });

  test('收件箱批次根只取 AppPaths.inboxImportsDirectory()', () {
    int calls = 0;
    for (final SourceFile f in dartSourcesUnder('lib')) {
      final String code = f.masked;
      if (!RegExp(
        r'ImportInbox\.(?:takeBatch|unfinishedBatches)\(',
      ).hasMatch(code)) {
        continue;
      }
      final CompilationUnit unit = DartSource.file(f.path).unit;
      for (final Expression arg in namedArgumentNodes(unit, 'stagingRoot')) {
        calls++;
        expect(arg, isA<SimpleIdentifier>(), reason: arg.toSource());
        final String name = (arg as SimpleIdentifier).name;
        expect(
          nodesOf<VariableDeclaration>(unit).any(
            (VariableDeclaration v) =>
                v.name.lexeme == name &&
                v.initializer != null &&
                sameCode(
                  v.initializer!.toSource(),
                  'await AppPaths.inboxImportsDirectory()',
                ),
          ),
          isTrue,
          reason: '${_rel(f.path)} 的 stagingRoot: $name 不是收件箱批次区域',
        );
      }
    }
    expect(calls, greaterThanOrEqualTo(2), reason: '续导 + 收新批次两处');
  });

  test('旧的「副本目录」显式删除口全仓不再出现', () {
    final RegExp retired = RegExp(
      r'\b(?:pickerImportCopyDirectories|isPickerImportCopyPath|'
      r'_pickerImportCopyDirsBestEffort|keepLocalFiles)\b',
    );
    final List<String> hits = <String>[
      for (final SourceFile f in <SourceFile>[
        for (final String corpusRoot in <String>[
          'lib',
          '../packages/fushi_engine/lib',
          '../packages/fushi_core/lib',
          '../packages/fushi_server/lib',
        ])
          ...dartSourcesUnder(corpusRoot),
      ])
        if (!f.path.endsWith('picked_video_copy_landing_guard_test.dart') &&
            retired.hasMatch(f.masked))
          _rel(f.path),
      for (final File f in <File>[
        ..._dartUnder('test'),
        ..._dartUnder('../packages/fushi_engine/test'),
      ])
        if (!f.path.endsWith('picked_video_copy_landing_guard_test.dart') &&
            retired.hasMatch(_code(f)))
          _rel(f.path),
    ];
    expect(hits, isEmpty);
  });
}

Iterable<File> _dartUnder(String root) sync* {
  final Directory dir = Directory(root);
  if (!dir.existsSync()) return;
  for (final FileSystemEntity e in dir.listSync(recursive: true)) {
    if (e is File && e.path.endsWith('.dart') && !e.path.endsWith('.g.dart')) {
      yield e;
    }
  }
}

/// 去掉 `//` 注释后的源码（守卫只看代码，文档里提到旧名不算）。
///
/// 块注释与行尾注释一并掩掉，字符串里的 `//` 不误伤（共用 helpers 的掩码，不手写）。
String _code(File f) => maskComments(f.readAsStringSync());

/// cwd 是 `fushi/`：`../packages/...` 去掉 `../`，本包的加上 `fushi/`。
String _rel(String path) {
  final String posix = path.replaceAll(r'\', '/');
  return posix.startsWith('../') ? posix.substring(3) : 'fushi/$posix';
}
