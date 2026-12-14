import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/import/import_inbox.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart'
    show AppLibraryScanHost;
import 'package:fushi/src/media/source_library/source_kind_ui.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart'
    show kEngineScannedSourceKinds;

/// 种类登记（fushi_core `SourceLibraryKind`）与 app 能力表（`source_kind_ui.dart`）对齐
/// （架构重构 E2）：新种类没接到 app 的某个能力面、或能力面与登记的宿主支持状态说法
/// 不一致，就在这里红。穷举本身由 `sourceKindUiOf` 的 switch 在编译期保证。
void main() {
  test('app 已接的种类都有扫描实现：引擎自己扫，或 app 宿主代扫（E1）', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final AppLibraryScanHost host = AppLibraryScanHost(db);
    for (final SourceLibraryKind kind in SourceLibraryKind.hostedOn(
      LibraryHost.app,
    )) {
      final bool engine = kEngineScannedSourceKinds.contains(kind);
      final bool delegated = host.delegatedScanner(kind) != null;
      expect(
        engine != delegated,
        isTrue,
        reason:
            '${kind.dbValue}：要么引擎扫（kEngineScannedSourceKinds），要么 app '
            '宿主代扫（AppLibraryScanHost.delegatedScanner），恰好一个',
      );
    }
  });

  test('app 能力表恰好覆盖登记里 app 已接的种类', () {
    for (final SourceLibraryKind kind in SourceLibraryKind.values) {
      expect(
        sourceKindUiOf(kind) != null,
        kind.isHostedOn(LibraryHost.app),
        reason:
            '${kind.dbValue}：登记说 app ${kind.on(LibraryHost.app).runtimeType}，'
            '能力表要与之一致',
      );
    }
  });

  // 一个模块可以有多种来源（书库 = 书 + 有声书文件夹，拍板 design-arch-audiobook-kind）：
  // 来源页按 [sourceKindsOfModule] 列出模块下全部种类，主种类（第一个）承接导入页的
  // 「导入文件夹」「收件箱」，其余种类在「添加来源」里各占一项。
  test('每个有来源的模块：主种类排第一、不带专属添加文案；其余种类都带', () {
    for (final ModuleId module in ModuleId.values) {
      final List<SourceLibraryKind> kinds = sourceKindsOfModule(module);
      if (kinds.isEmpty) continue;
      expect(
        sourceKindUiOf(kinds.first)!.addFolderTitle,
        isNull,
        reason: '${module.name} 的主种类 ${kinds.first.dbValue} 用通用的「本地文件夹」',
      );
      for (final SourceLibraryKind kind in kinds.skip(1)) {
        expect(
          sourceKindUiOf(kind)!.addFolderTitle,
          isNotNull,
          reason:
              '${kind.dbValue} 与 ${kinds.first.dbValue} 同在 ${module.name}，'
              '「添加来源」里要有自己的一项',
        );
      }
    }
  });

  test('导入文件夹（仅此一次）与收件箱只挂在模块的主种类上', () {
    for (final ModuleId module in ModuleId.values) {
      for (final SourceLibraryKind kind in sourceKindsOfModule(
        module,
      ).skip(1)) {
        final SourceKindUi ui = sourceKindUiOf(kind)!;
        expect(ui.folderImportAsSourceHint, isNull, reason: kind.dbValue);
        expect(ui.inboxFolderName, isNull, reason: kind.dbValue);
        expect(ui.audioCdImport, isFalse, reason: kind.dbValue);
      }
    }
  });

  test('同一模块下各种类的计数文案不同（同一列表里分得出是哪种来源）', () {
    for (final ModuleId module in ModuleId.values) {
      final List<String> labels = <String>[
        for (final SourceLibraryKind kind in sourceKindsOfModule(module))
          sourceKindUiOf(kind)!.countLabel(2),
      ];
      expect(labels.toSet(), hasLength(labels.length), reason: module.name);
    }
  });

  test('已接的种类在每个宿主上都有缺失策略；没接的没有', () {
    for (final SourceLibraryKind kind in SourceLibraryKind.values) {
      for (final LibraryHost host in LibraryHost.values) {
        expect(
          kind.missingPolicyOn(host) != null,
          kind.isHostedOn(host),
          reason: '${kind.dbValue} @ ${host.name}',
        );
      }
    }
  });

  test('网络传输只取来源访问层认得的那几种，local 不写进清单', () {
    const Set<String> known = <String>{'sftp', 'ftp', 'webdav', 'alist'};
    for (final SourceLibraryKind kind in SourceLibraryKind.values) {
      expect(known.containsAll(kind.networkTransports), isTrue);
      expect(kind.networkTransports, isNot(contains('local')));
      expect(kind.allowsTransport('local'), isTrue);
    }
  });

  test('收件箱子目录派生自能力表，彼此不重名，且只收内容可由扫描器导入的种类', () {
    final Map<SourceLibraryKind, String> names = ImportInbox.kindFolderNames;
    expect(names.values.toSet(), hasLength(names.length));
    for (final SourceLibraryKind kind in names.keys) {
      expect(kind.isHostedOn(LibraryHost.app), isTrue, reason: kind.dbValue);
      expect(
        names[kind],
        sourceKindUiOf(kind)!.inboxFolderName,
        reason: kind.dbValue,
      );
    }
  });
}
