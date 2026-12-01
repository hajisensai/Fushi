import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/library_scan/library_scan_host.dart'
    show SourceMissingPrune;
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart'
    show kEngineScannedSourceKinds;
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/library_scanner.dart';
import 'package:test/test.dart';

/// 服务端扫描只有引擎一份实现（架构重构 E1）：库根种类取自种类登记，每个服务端可扫的
/// 种类都由引擎扫；服务端的 `library_scanner.dart` 只做装配，不再自己枚举目录、调导入器。
void main() {
  test('服务端库根种类 = 种类登记里服务端已接的种类', () {
    expect(kServerLibraryRootKinds, <String>[
      for (final SourceLibraryKind kind in SourceLibraryKind.hostedOn(
        LibraryHost.server,
      ))
        kind.dbValue,
    ]);
  });

  test('服务端已接的种类都由引擎扫描器扫（服务端宿主不代扫）', () {
    final ServerLibraryScanHost host = ServerLibraryScanHost(
      preferredSubtitleLanguage: 'ja',
      prune: const SourceMissingPrune(),
    );
    for (final SourceLibraryKind kind in SourceLibraryKind.hostedOn(
      LibraryHost.server,
    )) {
      expect(
        kEngineScannedSourceKinds.contains(kind),
        isTrue,
        reason: '${kind.dbValue} 在服务端登记为可扫，引擎必须自己扫它',
      );
      expect(host.delegatedScanner(kind), isNull);
      expect(kind.missingPolicyOn(LibraryHost.server), isNotNull);
    }
  });

  test('服务端扫描入口只经引擎扫描器：不自己枚举目录、不直接调导入器', () {
    final String src = File('lib/src/library_scanner.dart').readAsStringSync();
    for (final String forbidden in <String>[
      'EpubImporter.',
      'MangaImporter.',
      'MangaArchiveImporter',
      'saveVideoBook(',
      'importStandaloneSubtitleBook(',
      'alignAndPersistAudiobook(',
      '.list(',
      '.listSync(',
      'pruneMissingVideoRows(',
      'pruneMissingBookRows(',
    ]) {
      expect(
        src.contains(forbidden),
        isFalse,
        reason:
            'library_scanner.dart 出现 `$forbidden`：扫描判据 / 入库要进引擎 '
            '`source_library_scanner.dart`，不在服务端另写一份',
      );
    }
    expect(src, contains('SourceLibraryScanner('));
  });
}
