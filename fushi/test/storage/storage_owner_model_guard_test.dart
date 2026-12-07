// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;

import 'package:fushi/src/settings/storage_usage_actions.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/storage_usage_service.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';
import '../helpers/storage_test_owners.dart';

/// D1 守卫：存储条目的知识只在所有者那里（`StorageAreaOwner` / `StorageEntryOwner`）。
///
/// 被守住的那类问题：存储页把各所有者的知识重新编码一遍——扫描器按落盘规则反推路径
/// （有声书 persist 目录、字幕任务树、互联同步数据、快照文件名、备份包文件名），页面 /
/// 控制通道按明细种类写删除分流、标题、确认文案。所有者一改，这些抄本就静默过时。
///
/// 三道闸，都是结构性的（不是对一遍清单）：
///  1. 扫描器的依赖面：只许依赖登记表、路径工具与所有者**接口**，够不着任何所有者的
///     布局知识；
///  2. 扫描器与呈现端（页面 / 控制通道）不许自己写可删性，也不许裸删；
///  3. 可删性的字面量只出现在登记表与所有者里。
void main() {
  String source(String path) => File(path).readAsStringSync();

  /// 注释换成等长空白后的代码（文档里提到符号名不算依赖）。
  String codeOf(String path) => maskComments(source(path));

  Set<String> importsOf(String path) => <String>{
    for (final RegExpMatch m in RegExp(
      r'''^(?:import|export)\s+'([^']+)'[^;]*;''',
      multiLine: true,
    ).allMatches(source(path)))
      m.group(1)!,
  };

  test('扫描器只依赖登记表、路径工具与所有者接口（够不着所有者的布局）', () {
    const String engine = '../packages/fushi_engine/lib/storage';
    expect(importsOf('$engine/storage_usage_scanner.dart'), <String>{
      // `unawaited(ledger.requestMeasure())`：让回收器后台补量待测的账本条目。
      'dart:async',
      'dart:io',
      'package:path/path.dart',
      'package:fushi_engine/foundation/storage_area.dart',
      // 受管文件账本的读模型（第 3 批 D3）：账本登记区域的字节取账本，不整树走盘。它是
      // 跨区域的通用账本，不带任何所有者的布局（见下一条）。
      'package:fushi_engine/storage/storage_ledger_view.dart',
      'package:fushi_engine/storage/storage_tree_walk.dart',
      'package:fushi_engine/storage/storage_usage.dart',
      'package:fushi_engine/storage/storage_usage_snapshot.dart',
    }, reason: '扫描器要用某个子系统的落盘规则时，给那个子系统写所有者，不要把依赖加到这里');
    expect(importsOf('$engine/storage_ledger_view.dart'), <String>{
      // 账本表、属主枚举与路径换算（rootRegistry）都在 fushi_core。
      'package:fushi_core/fushi_core.dart',
      'package:path/path.dart',
    }, reason: '账本读模型只读账本，不依赖任何具体所有者的落盘规则');
    expect(importsOf('$engine/storage_usage.dart'), <String>{
      'dart:io',
      'package:path/path.dart',
      // 视频明细按标题自然序（纯排序函数）。
      'package:fushi_engine/media/collections/shelf_sort.dart',
      'package:fushi_engine/foundation/storage_area.dart',
      // 所有者经扫描上下文取受管文件账本的读模型（StorageLedgerView.byOwner，BUG-5818）；
      // 它是通用账本，不带具体所有者（见上一条对它自身依赖的约束）。
      'package:fushi_engine/storage/storage_ledger_view.dart',
      'package:fushi_engine/storage/storage_tree_walk.dart',
    }, reason: '所有者接口不带文案与任何具体所有者');
    expect(importsOf('$engine/storage_tree_walk.dart'), <String>{
      'dart:io',
      // `measureTreeBytes` 等只要一个数的调用方的后台入口：经带根的
      // `runIsolateWithRoots` 起 isolate（第 3 批起裸 `Isolate.run` 被 lint 禁用），
      // 只 show 这一个名字（下一条钉住）。
      'package:fushi_core/fushi_core.dart',
      'package:path/path.dart',
    });
    expect(
      RegExp(
        r"import 'package:fushi_core/fushi_core\.dart'\s+show runIsolateWithRoots;",
      ).hasMatch(source('$engine/storage_tree_walk.dart')),
      isTrue,
      reason: '目录遍历只从 fushi_core 取后台 isolate 入口，不碰别的子系统',
    );
    // app 的服务只做装配：登记表、根在哪、哪些缓存根整个属于 Fushi。
    expect(importsOf('lib/src/storage/storage_usage_service.dart'), <String>{
      'dart:io',
      'package:path/path.dart',
      // 库连接、会话临时根与带根的后台 isolate 入口（runIsolateWithRoots）。
      'package:fushi_core/fushi_core.dart',
      // 把受管文件账本的读模型接给扫描器（attachManagedLedger，BUG-5818）。
      'package:fushi_engine/storage/storage_ledger_view.dart',
      'package:fushi_engine/storage/storage_tree_walk.dart',
      'package:fushi_engine/storage/storage_usage.dart',
      'package:fushi_engine/storage/storage_usage_scanner.dart',
      'package:fushi_engine/storage/storage_usage_snapshot_service.dart',
      'package:fushi/src/storage/app_paths.dart',
      'package:fushi/src/storage/app_storage_areas.dart',
    });
  });

  test('扫描器 / 页面 / 控制通道不写可删性、不裸删、不按明细种类分流', () {
    const List<String> files = <String>[
      '../packages/fushi_engine/lib/storage/storage_usage_scanner.dart',
      'lib/src/storage/storage_usage_service.dart',
      'lib/src/pages/implementations/storage_usage_view.dart',
      'lib/src/ops/settings_flow_ops_storage.dart',
    ];
    final RegExp deletabilityLiteral = RegExp(
      r'StorageEntryDeletability\.(?:no|confirm|cacheBulk)\b',
    );
    final RegExp rawDelete = RegExp(r'\.delete(?:Sync)?\(');
    for (final String path in files) {
      final String code = codeOf(path);
      expect(
        deletabilityLiteral.hasMatch(code),
        isFalse,
        reason: '$path：可删性来自登记表（区域 / 根）或所有者的认领，这里只转交',
      );
      expect(
        rawDelete.hasMatch(code),
        isFalse,
        reason: '$path：删除一律经快照服务的 deleteEntry 交给明细的所有者',
      );
      expect(
        code.contains('wireKindOf(') || code.contains('.wireKind =='),
        isFalse,
        reason: '$path：不按明细种类分流；要不同的呈现 / 删除就写在所有者里',
      );
    }
  });

  test('可删性字面量只出现在登记表与所有者里（只减不增）', () {
    final RegExp literal = RegExp(
      r'StorageEntryDeletability\.(?:no|confirm|cacheBulk)\b',
    );
    final Set<String> actual = <String>{
      for (final String root in const <String>[
        'lib',
        '../packages/fushi_engine/lib',
        '../packages/fushi_server/lib',
      ])
        for (final FileSystemEntity e in Directory(
          root,
        ).listSync(recursive: true))
          if (e is File &&
              e.path.endsWith('.dart') &&
              literal.hasMatch(codeOf(e.path)))
            e.path.replaceAll(r'\', '/'),
    };
    expect(actual, <String>{
      // 登记表：区域 / 根的默认可删性。
      '../packages/fushi_engine/lib/foundation/storage_area.dart',
      'lib/src/storage/app_storage_areas.dart',
      // 所有者接口（条目构造期校验、认领的默认值）与具体所有者。
      '../packages/fushi_engine/lib/storage/storage_usage.dart',
      'lib/src/settings/storage_owners.dart',
      // 一键清缓存的计划：只**读** cacheBulk 这一档。
      'lib/src/settings/storage_usage_actions.dart',
    });
  });

  test('真实接线装配出来的所有者覆盖了每一种有专门删除链的数据', () {
    // 所有者清单只有一份（StorageUsageActions.owners），页面与控制通道都从它拿；
    // 这里钉住「接线给了原语就一定有对应的所有者」，漏接一个 = 那类数据退回只读子项。
    final StorageOwners owners = fakeStorageActions(
      videos: const <StorageVideoRef>[],
    ).owners;
    expect(
      <Type>{
        for (final StorageAreaOwner owner in owners.areaOwners)
          owner.runtimeType,
      },
      <Type>{
        BookStorageOwner,
        DictionaryStorageOwner,
        VideoStorageOwner,
        DatabaseSnapshotsOwner,
        InterconnectSyncDataOwner,
        BackupArchivesOwner,
        SubtitleJobsStorageOwner,
        EpubImageIndexStorageOwner,
        ScratchSessionsOwner,
        Anime4kPresetsStorageOwner,
      },
    );
    expect(owners.files.deletesPlainFiles, isTrue);
    // 整个负责某个区域的所有者，区域必须登记在它自己的类目下。
    for (final StorageAreaOwner owner in owners.areaOwners) {
      for (final StorageArea area in owner.exhaustiveAreas) {
        expect(area.category, owner.category, reason: area.id);
      }
    }
  });

  test('每个封面区域要么有封面岛按来源判可删，要么写明为什么还认不出来源', () async {
    // 被守住的那类问题：BUG-5613 把封面整类改成只读，是因为没有「按来源」的判据可用；
    // 现在判据由各媒体岛给。新加一个封面区域、或者某个岛没接进真实接线，就会退回
    // 「要么误删用户封面、要么整类删不了」——两边加起来必须正好是全部封面区域。
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final Set<String> islands = <String>{
      for (final CoverStorageOwner owner in StorageUsageActions.coverOwnersFor(
        db,
        thumbnailsDirectory: Directory.systemTemp,
      ))
        owner.area.id,
    };
    final Set<String> unrecorded = kCoverAreasWithoutRecordedOrigin.keys
        .toSet();
    // 覆盖导入的暂存目录（`game_covers.import-tmp` 等）与目标同类目，但里面是导入中途的
    // 半成品、只读展示，不是一个放封面的区域。
    final Set<String> coverAreas = <String>{
      for (final StorageArea area in kAppStorageAreas.areas)
        if (area.category == StorageCategoryId.covers &&
            area is! TreeImportStagingArea)
          area.id,
    };
    expect(islands.intersection(unrecorded), isEmpty);
    expect(islands.union(unrecorded), coverAreas);
    for (final CoverStorageOwner owner in StorageUsageActions.coverOwnersFor(
      db,
      thumbnailsDirectory: Directory.systemTemp,
    )) {
      expect(owner.category, StorageCategoryId.covers, reason: owner.area.id);
    }
  });

  test('封面岛只给来源与删除原语，不自己写可删性、不自己列条目', () {
    // 可删性只由来源推出（CoverStorageOwner.enumerate 写死）：岛覆写 enumerate 或写
    // 可删性字面量，就能绕过「用户定的 / 来源没记录的只读」。
    final DartSource owners = DartSource.library(
      'lib/src/settings/storage_owners.dart',
    );
    final List<ClassDeclaration> islands = <ClassDeclaration>[
      for (final CompilationUnit unit in owners.units)
        for (final CompilationUnitMember m in unit.declarations)
          if (m is ClassDeclaration &&
              m.extendsClause?.superclass.name.lexeme == 'CoverStorageOwner')
            m,
    ];
    expect(islands, isNotEmpty);
    for (final ClassDeclaration island in islands) {
      final String body = owners.code(island);
      expect(
        body.contains('enumerate('),
        isFalse,
        reason: '${island.namePart.typeName.lexeme} 不许覆写 enumerate',
      );
      expect(
        body.contains('StorageEntryDeletability.'),
        isFalse,
        reason: '${island.namePart.typeName.lexeme} 不许自己给可删性',
      );
    }
  });
}
