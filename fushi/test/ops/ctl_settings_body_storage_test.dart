import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_shader_downloader.dart'
    show anime4kManifestFileNames;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/ops/settings_flow_ops_storage.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/storage_usage_actions.dart';
import 'package:fushi/src/storage/storage_usage_service.dart';
import 'package:fushi_core/fushi_core.dart' show DatabaseSnapshotDeletionResult;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../helpers/test_platform_services.dart';

/// 存储页的控制通道条目：列出占用、按明细删除（真删临时目录里的文件）、只读
/// 明细拒删；Anime4K 预设是着色器类目里一条普通明细，经 `entries rm` 删。
void main() {
  late Directory tempRoot;
  late Directory docs;
  late Directory support;
  late SettingsContext sc;
  late List<String> deletedBooks;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('ctl_storage_test');
    docs = Directory(p.join(tempRoot.path, 'docs'))..createSync();
    support = Directory(p.join(tempRoot.path, 'support'))..createSync();
    deletedBooks = <String>[];
  });

  tearDown(() {
    try {
      tempRoot.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄延迟释放：留给系统临时目录清理。
    }
  });

  void writeFile(String path, int bytes) {
    final File f = File(path);
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(List<int>.filled(bytes, 0x61));
  }

  StorageUsageService service() => StorageUsageService(
    documentsRoot: () async => docs,
    supportRoot: () async => support,
    cacheRoots: () async => const <Directory>[],
    documentsRootIsFushiOwned: () async => true,
    isolateRunner: <R>(R Function() computation) async => computation(),
  );

  StorageUsageActions actions(SettingsContext _) => StorageUsageActions(
    booksProvider: () async => <StorageBookRef>[
      StorageBookRef(
        id: 'keyA',
        title: 'Book A',
        extractDir: p.join(docs.path, 'fushi_books', 'keyA'),
      ),
    ],
    dictionaryNamesProvider: () async => const <String>[],
    deleteBook: (String key) async {
      deletedBooks.add(key);
      return null;
    },
    deleteSrtBook: (String _) async => null,
    deleteDictionary: (String _) async => null,
    deleteDatabaseSnapshots: () async => const DatabaseSnapshotDeletionResult(
      deleted: <String>[],
      failures: <String, String>{},
    ),
    deleteFiles: deleteStorageDerivedFiles,
  );

  List<SettingsItem> items() =>
      storageFlowOps(service: service, actions: actions);

  SettingsCliList list(String name) =>
      (items().singleWhere(
                (SettingsItem i) => i.id == '$kCtlStorageIdPrefix$name',
              )
              as SettingsCustomItem)
          .cliList!;

  Future<void> pumpContext(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appProvider.overrideWith(
            (Ref ref) => AppModel(testPlatformServices()),
          ),
        ],
        child: MaterialApp(
          home: Consumer(
            builder: (BuildContext context, WidgetRef ref, _) {
              sc = SettingsContext(
                context: context,
                ref: ref,
                readerSource: ReaderFushiSource.instance,
                refresh: () {},
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
  }

  testWidgets('categories 列出各类目字节数，没有按数据种类加的专用列', (WidgetTester tester) async {
    writeFile(p.join(docs.path, 'thumbnails', 'a.png'), 2048);
    writeFile(p.join(docs.path, 'mpv_shaders', 'x.glsl'), 100);
    await pumpContext(tester);
    await tester.runAsync(() async {
      final List<Map<String, Object?>> rows = await list('categories').list(sc);
      final Map<String, Object?> covers = rows.singleWhere(
        (Map<String, Object?> r) => r['id'] == 'covers',
      );
      expect(covers['bytes'], 2048);
      expect(covers['size'], '2.0 KB');
      // BUG-5613：封面有库行指着、混着手动封面，明细只读。
      expect(covers['deletableEntries'], 0);
      final Map<String, Object?> shaders = rows.singleWhere(
        (Map<String, Object?> r) => r['id'] == 'shaders',
      );
      expect(shaders.containsKey('anime4kBytes'), isFalse);
      expect(shaders['bytes'], 100);
      expect(rows.first['id'], 'covers', reason: '按体积降序');
    });
  });

  testWidgets('entries rm 真删派生文件、书走 deleteBook、只读明细与坏 id 拒删', (
    WidgetTester tester,
  ) async {
    final String thumb = p.join(docs.path, 'thumbnails', 'a.png');
    writeFile(thumb, 2048);
    final String export = p.join(docs.path, 'fushiExport', 'deck.apkg');
    writeFile(export, 1024);
    writeFile(p.join(docs.path, 'video_subtitles', 's.srt'), 64);
    writeFile(p.join(docs.path, 'fushi_books', 'keyA', 'ch1.html'), 512);
    await pumpContext(tester);
    await tester.runAsync(() async {
      final SettingsCliList entries = list('entries');
      final List<Map<String, Object?>> rows = await entries.list(sc);

      final Map<String, Object?> thumbRow = rows.singleWhere(
        (Map<String, Object?> r) => r['category'] == 'covers',
      );
      // BUG-5613：封面明细只读，控制通道 rm 同样拒删，文件原样留着。
      expect(thumbRow['kind'], 'readOnly');
      expect(thumbRow['deletable'], isFalse);
      await expectLater(
        entries.remove!(sc, thumbRow['id']! as String),
        throwsArgumentError,
      );
      expect(File(thumb).existsSync(), isTrue);

      final Map<String, Object?> exportRow = rows.singleWhere(
        (Map<String, Object?> r) => r['category'] == 'exports',
      );
      expect(exportRow['kind'], 'derivedFile');
      expect(exportRow['deletable'], isTrue);
      await entries.remove!(sc, exportRow['id']! as String);
      expect(File(export).existsSync(), isFalse);

      final Map<String, Object?> subRow = rows.singleWhere(
        (Map<String, Object?> r) => r['category'] == 'subtitles',
      );
      expect(subRow['deletable'], isFalse);
      await expectLater(
        entries.remove!(sc, subRow['id']! as String),
        throwsArgumentError,
      );

      await entries.remove!(sc, 'books:keyA');
      expect(deletedBooks, <String>['keyA']);

      await expectLater(
        entries.remove!(sc, 'no-separator'),
        throwsArgumentError,
      );
      await expectLater(
        entries.remove!(sc, 'covers:/gone'),
        throwsArgumentError,
      );
    });
  });

  testWidgets('Anime4K 预设是着色器类目的一条聚合明细：entries rm 只删清单内文件', (
    WidgetTester tester,
  ) async {
    final List<String> manifest = anime4kManifestFileNames();
    final String presetA = p.join(docs.path, 'mpv_shaders', manifest[0]);
    final String presetB = p.join(docs.path, 'mpv_shaders', manifest[1]);
    final String own = p.join(docs.path, 'mpv_shaders', 'my_own.glsl');
    writeFile(presetA, 10);
    writeFile(presetB, 20);
    writeFile(own, 30);
    await pumpContext(tester);
    await tester.runAsync(() async {
      final SettingsCliList entries = list('entries');
      final List<Map<String, Object?>> shaders = <Map<String, Object?>>[
        for (final Map<String, Object?> r in await entries.list(sc))
          if (r['category'] == 'shaders') r,
      ];
      final Map<String, Object?> presets = shaders.singleWhere(
        (Map<String, Object?> r) => r['kind'] == 'anime4kPresets',
      );
      expect(presets['id'], 'shaders:anime4k-presets');
      expect(presets['bytes'], 30);
      expect(presets['deletable'], isTrue);
      // 用户自导入的着色器不归预设所有者：照旧是只读子项。
      final Map<String, Object?> ownRow = shaders.singleWhere(
        (Map<String, Object?> r) => r['kind'] == 'readOnly',
      );
      expect(ownRow['label'], 'mpv_shaders/my_own.glsl');

      await entries.remove!(sc, presets['id']! as String);
      expect(File(presetA).existsSync(), isFalse);
      expect(File(presetB).existsSync(), isFalse);
      expect(File(own).existsSync(), isTrue, reason: '非清单文件绝不能被删');
      expect(
        items().any(
          (SettingsItem i) => i.id == '${kCtlStorageIdPrefix}anime4k_delete',
        ),
        isFalse,
        reason: '专用动作已收编进明细删除',
      );
    });
  });

  test('ids 唯一且都带 storage.cli. 前缀', () {
    final List<String> ids = items().map((SettingsItem i) => i.id).toList();
    expect(ids.toSet().length, ids.length);
    expect(
      ids.every((String id) => id.startsWith(kCtlStorageIdPrefix)),
      isTrue,
    );
  });
}
