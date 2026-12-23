// 媒体检查页（只读盘点）：MD3 与 Apple 两套设计系统各 pump 一次；归类规则本身在
// packages/fushi_engine/test/srs/srs_media_inventory_test.dart。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/srs/srs_media_check_page.dart';
import 'package:fushi/src/srs/srs_media_check.dart';
import 'package:fushi/src/sync/auto_backup/restore_point_catalog.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_inventory.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'srs_test_support.dart';

SrsMediaInventoryFile _file(String name, int bytes) =>
    SrsMediaInventoryFile(name: name, bytes: bytes, modifiedMs: 1700000000000);

SrsMediaInventory _inventory() {
  final SrsMediaInventory v = SrsMediaInventory();
  final SrsMediaInventoryFile big = _file('big.mp3', 2048);
  final SrsMediaInventoryFile small = _file('small.png', 1024);
  final SrsMediaInventoryFile odd = _file('holiday.jpg', 512);
  final SrsMediaInventoryFile old = _file('old.png', 100);
  for (final SrsMediaInventoryFile f in <SrsMediaInventoryFile>[
    big,
    small,
    odd,
    old,
  ]) {
    v.total.add(f);
  }
  v.kept[SrsMediaKeeper.history]!.add(old);
  v.unreferenced.addAll(<SrsMediaInventoryFile>[big, small]);
  v.uncertain.add((odd, SrsMediaDoubt.unrecognizedName));
  v.missing.add('gone.png');
  return v;
}

Future<void> _pump(
  WidgetTester tester, {
  required bool apple,
  required Future<SrsMediaInventory> Function() take,
}) async {
  tester.view.physicalSize = const Size(900, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    TranslationProvider(
      child: MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
          textTheme: Typography.material2021().black,
          glass: FushiGlassMaterial.off,
          glassDesign: apple,
        ),
        builder: (BuildContext context, Widget? child) =>
            FushiGlassScope(child: child!),
        home: SrsMediaCheckPage(take: take, media: null),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  for (final bool apple in <bool>[false, true]) {
    final String ds = apple ? 'Apple' : 'MD3';

    testWidgets('[$ds] 占用空间、未引用、不确定、缺失都列出来，页上没有删除', (
      WidgetTester tester,
    ) async {
      await _pump(tester, apple: apple, take: () async => _inventory());
      expect(tester.takeException(), isNull);
      Finder under(String key, String text) => find.descendant(
        of: find.byKey(ValueKey<String>('srs-media-check-$key')),
        matching: find.textContaining(text),
      );
      expect(under('total', '3.6 KB'), findsOneWidget);
      expect(
        under('kept-history', t.srs_media_check_files(n: 1)),
        findsOneWidget,
      );
      expect(under('unreferenced', '3.0 KB'), findsOneWidget);
      expect(under('unreferenced-0', 'big.mp3'), findsOneWidget);
      expect(under('unreferenced-1', 'small.png'), findsOneWidget);
      expect(under('uncertain-0', 'holiday.jpg'), findsOneWidget);
      expect(
        under('uncertain-0', t.srs_media_check_doubt_name),
        findsOneWidget,
      );
      expect(under('missing-0', 'gone.png'), findsOneWidget);
      expect(find.text(t.srs_media_check_read_only), findsOneWidget);
      expect(find.byIcon(FushiIcons.delete), findsNothing);
      expect(find.byIcon(FushiIcons.deleteSweep), findsNothing);
    });

    testWidgets('[$ds] 有来源读不了：点名，未引用为空；重新检查再盘一遍', (WidgetTester tester) async {
      int runs = 0;
      await _pump(
        tester,
        apple: apple,
        take: () async {
          runs++;
          final SrsMediaInventory v = SrsMediaInventory();
          v.total.add(_file('a.png', 1));
          if (runs == 1) {
            v.unreadable.add(
              const SrsMediaUnreadableSource(
                SrsMediaKeeper.restorePoint,
                'point-7',
                FormatException('bad'),
              ),
            );
          }
          return v;
        },
      );
      expect(find.textContaining('point-7'), findsOneWidget);
      expect(find.text(t.srs_media_check_unreferenced_none), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-media-check-again')),
      );
      await tester.pumpAndSettle();
      expect(runs, 2);
      expect(find.textContaining('point-7'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('盘点失败：给出原因，能重新检查', (WidgetTester tester) async {
    int runs = 0;
    await _pump(
      tester,
      apple: false,
      take: () async =>
          ++runs == 1 ? throw StateError('no list') : _inventory(),
    );
    expect(find.textContaining('no list'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('srs-media-check-again')),
    );
    await tester.pumpAndSettle();
    expect(find.text('big.mp3'), findsOneWidget);
  });

  test('来源清单：待发队列、草稿、带复习库快照或整包备份的还原点；只有主库的不算', () {
    RestorePointEntry entry(String id, List<String> files) {
      final RestorePoint point = RestorePoint(
        id: id,
        directory: p.join('r', id),
        kind: RestorePointKind.scheduled,
        database: RestorePointDatabase.fushi,
        createdAtMs: 0,
        fromSchema: 1,
        toSchema: 1,
        files: <RestorePointFile>[
          for (final String f in files) RestorePointFile(name: f, size: 1),
        ],
      );
      return RestorePointEntry(
        id: id,
        source: RestorePointEntrySource.store,
        path: point.directory,
        createdAt: DateTime(2026),
        sizeBytes: 1,
        point: point,
        schema: 1,
      );
    }

    final List<SrsMediaSource> sources = srsMediaCheckSources(
      pendingMines: Directory('q'),
      drafts: Directory('d'),
      tempParent: Directory('t'),
      restorePoints: <RestorePointEntry>[
        entry('main', <String>['fushi.db']),
        entry('both', <String>['fushi.db', 'srs4.db']),
        entry('zip', <String>[kRestorePointArchiveFileName]),
      ],
    );
    expect(
      <(SrsMediaKeeper, String)>[
        for (final SrsMediaSource s in sources)
          (
            s.keeper,
            switch (s) {
              SrsMediaJsonDirectorySource(:final String path) => path,
              SrsMediaSnapshotSource(:final String path) => path,
              SrsMediaArchiveSource(:final String path) => path,
              SrsMediaUnavailableSource(:final String path) => path,
            },
          ),
      ],
      <(SrsMediaKeeper, String)>[
        (SrsMediaKeeper.syncQueue, 'q'),
        (SrsMediaKeeper.draft, 'd'),
        (SrsMediaKeeper.restorePoint, p.join('r', 'both', 'srs4.db')),
        (
          SrsMediaKeeper.restorePoint,
          p.join('r', 'zip', kRestorePointArchiveFileName),
        ),
      ],
    );
  });

  group('还原点清单之外的来源', () {
    late Directory tmp;
    late Directory media;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('srs_media_check_');
      media = Directory(p.join(tmp.path, 'media'))..createSync();
    });
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // 句柄滞后（Windows）：留给系统清理。
      }
    });

    /// 内容寻址名 [c]×40 的旧文件（过了宽限期）。
    String put(String c) {
      final String name = '${c * 40}.png';
      File(p.join(media.path, name))
        ..writeAsBytesSync(<int>[1])
        ..setLastModifiedSync(DateTime.now().subtract(const Duration(days: 9)));
      return name;
    }

    Future<SrsMediaInventory> take({String? backupFolder}) async {
      final (FushiDatabase db, SrsDbStore store) = await openSrsTestStore();
      addTearDown(db.close);
      return srsTakeMediaInventory(
        store,
        media,
        sources: srsMediaCheckUnlistedSources(
          databaseDirectory: tmp.path,
          backupFolder: backupFolder,
        ),
      );
    }

    test('只有覆盖还原的回退副本提到的文件算保留；副本带着没并回去的 -wal 时算不确定', () async {
      final String kept = put('a');
      final String loose = put('b');
      final SrsStorage old = await openSrsTestStorage();
      final (FushiDatabase db, SrsDbStore store) = await openSrsTestStore(
        storage: old,
      );
      addTearDown(db.close);
      await store.createNote(
        noteTypeId: store.lapisNoteTypeId,
        fieldsById: <String, String>{
          srsLapisFieldId(kSrsTestProfile, 'Expression'): '猫',
          srsLapisFieldId(kSrsTestProfile, 'Sentence'): '<img src="$kept">',
        },
      );
      final String copy = p.join(
        tmp.path,
        '${kSrsGen4RollbackCopyPrefix}20261222T000000Z-2',
      );
      old.core.snapshotInto(copy, stripDeviceLocal: false);

      final SrsMediaInventory v = await take();
      expect(v.unreadable, isEmpty);
      expect(v.kept[SrsMediaKeeper.restorePoint]!.files, 1);
      expect(v.unreferenced.single.name, loose);

      File('$copy-wal').writeAsBytesSync(<int>[1]);
      final SrsMediaInventory w = await take();
      expect(w.unreferenced, isEmpty);
      expect(w.unreadable.single.label, contains(p.basename(copy)));
    });

    test('自定义备份文件夹没接上、还原点元数据坏了：没有候选；没写完的残留不算', () async {
      put('a');
      final Directory folder = Directory(p.join(tmp.path, 'folder'))
        ..createSync();
      Directory(p.join(folder.path, 'photos')).createSync();
      expect(
        (await take(backupFolder: folder.path)).unreferenced,
        hasLength(1),
      );

      final SrsMediaInventory gone = await take(
        backupFolder: p.join(tmp.path, 'unplugged'),
      );
      expect(gone.unreferenced, isEmpty);
      expect(gone.unreadable.single.label, contains('unplugged'));

      final Directory broken = Directory(p.join(folder.path, 'broken'))
        ..createSync();
      File(
        p.join(broken.path, kRestorePointMetaFileName),
      ).writeAsStringSync('{');
      final SrsMediaInventory bad = await take(backupFolder: folder.path);
      expect(bad.unreferenced, isEmpty);
      expect(bad.uncertain.single.$2, SrsMediaDoubt.unreadableSource);
      expect(bad.unreadable.single.label, contains('broken'));
    });
  });
}
