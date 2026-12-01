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

  test('app 已接的种类各属一个不同的功能模块', () {
    final List<ModuleId> modules = <ModuleId>[
      for (final SourceLibraryKind kind in SourceLibraryKind.hostedOn(
        LibraryHost.app,
      ))
        sourceKindUiOf(kind)!.module,
    ];
    expect(modules.toSet(), hasLength(modules.length));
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
