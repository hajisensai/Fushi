import 'dart:io';

import 'package:drift/drift.dart' show QueryRow;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'support/fixture_db.dart';
import 'support/reentry_harness.dart';

/// v183 D3（设计 §3.2「回填」）：从 v182 正式版 fixture 走完整升级（D2 先把路径列写成
/// 逻辑路径，D3 再按路径清单的账本声明登记），开库上下文带宿主的受管区域表。
///
/// 断言三件事：
/// 1. 升级后的账本与运行期按全部属主行重建（[ManagedFileLedger.syncAll]）、排空升级期间
///    入队的值（[ManagedFileLedger.drainIntake]）的结果逐行相同——迁移与运行期是同一个
///    实现、同一个口径；
/// 2. fixture 里 Windows 设备的封面、游戏封面、有声书派生目录、字幕副本都进了账本；证明不了
///    归 Fushi 的有声书目录（`audiobooks/b-audio-epub`）与外部路径（`E:\Audiobooks\…`、`D:\Media\…`）不进；
/// 3. `d3/*` 段在提交前 / 提交后崩溃再重开，与一次跑完相同。
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v183_d3_'));
  tearDown(() => deleteTempDir(tmp));

  test('v182 fixture 升级：账本与运行期重建逐行相同，受管区域里的文件都登记', () async {
    final Directory dir = Directory(p.join(tmp.path, 'win'))
      ..createSync(recursive: true);
    final String dbPath = materializeFixture(ReleaseFixture.v182, dir);
    await _openWith(dir);

    final List<String> files = _ledgerFiles(dbPath);
    final List<String> refs = _ledgerRefs(dbPath);
    expect(
      files,
      containsAll(<String>[
        'documents/video_covers/v-win-local.jpg [video_covers] live',
        'documents/video_covers/v-src-playlist.jpg [video_covers] live',
        'documents/video_subtitles/v-win-local.ass [video_subtitles] live',
        'documents/game_covers/g-1.jpg [game_covers] live',
        'documents/audiobooks/3a044c3f [audiobooks] dir live',
        'documents/audiobooks/6e69844e [audiobooks] dir live',
        'documents/audiobooks/ad383f24 [audiobooks] dir live',
        'documents/audiobooks/fa2b8cab [audiobooks] dir live',
        'documents/video_subtitles/v-src-ep.ass [video_subtitles] live',
      ]),
    );
    expect(
      files.where(
        (String f) =>
            f.contains('audiobooks/b-audio-epub') ||
            f.contains('audiobooks/m-audio-manga'),
      ),
      isEmpty,
      reason: '不是 Fushi 派生名的有声书目录证明不了归属，不登记也就不会被删（BUG-6440）',
    );
    expect(
      files.where((String f) => f.contains('Audiobooks/MangaDrama')),
      isEmpty,
      reason: '来源 / 外部路径不归账本',
    );
    expect(
      refs,
      containsAll(<String>[
        'video_book:v-win-local->documents/video_covers/v-win-local.jpg',
        'galgame:g-1->documents/game_covers/g-1.jpg',
        'video_download_job:sub-1->documents/video_subtitles/v-src-ep.ass',
      ]),
    );

    // 运行期重建：排空升级期间入队的值、全表 syncAll，账本一行不变。
    final FushiDatabase db = FushiDatabase(dir.path, hostContext: _host());
    try {
      final ManagedFileLedger ledger = ManagedFileLedger(
        db,
        _areas,
        schemaVersion: kFushiDbSchemaVersion,
      );
      await ledger.drainIntake();
      final ManagedLedgerSyncReport report = await ledger.syncAll();
      expect(report.wrote, isFalse, reason: report.toDetail().toString());
      expect(
        (await db
                .customSelect('SELECT COUNT(*) AS n FROM managed_file_intake')
                .getSingle())
            .read<int>('n'),
        0,
      );
      final List<QueryRow> pending = await db
          .customSelect(
            "SELECT rel_path FROM managed_files WHERE state = 'pending_delete'",
          )
          .get();
      expect(pending, isEmpty, reason: '升级不该把还被指着的文件放进待删');
    } finally {
      await db.close();
    }
    expect(_ledgerFiles(dbPath), files);
    expect(_ledgerRefs(dbPath), refs);
  });

  test('d3 段故障注入：提交前 / 提交后崩溃再重开，与一次跑完相同', () async {
    await expectCrashReentrant<_D3Fault>(
      fixture: ReleaseFixture.v182,
      workDir: tmp,
      faultPoints: const <_D3Fault>[
        _D3Fault(MigrationFaultPoint.beforeSegmentCommit, 'd3/video_books'),
        _D3Fault(MigrationFaultPoint.afterSegmentCommit, 'd3/video_books'),
        _D3Fault(MigrationFaultPoint.beforeSegmentCommit, 'd3/audiobooks'),
        _D3Fault(MigrationFaultPoint.afterSegmentCommit, 'd3/galgames'),
      ],
      volatileColumns: <String>{
        ...kMigrationVolatileColumns,
        'managed_files.state_since',
        'managed_files.created_at',
        'managed_file_refs.created_at',
      },
      upgrade: (Directory dir, _D3Fault? crashAt) =>
          _openWith(dir, faults: crashAt == null ? null : _CrashAt(crashAt)),
    );
  });
}

/// Windows 设备（fixture 的 `FixtureDevice.windows`）上的受管区域（与 app 区域登记表同 id）。
final ManagedAreaTable _areas = ManagedAreaTable(const <ManagedArea>[
  ManagedArea('epub_books', StorageRootId.documents, 'fushi_books'),
  ManagedArea('audiobooks', StorageRootId.documents, 'audiobooks'),
  ManagedArea('video_covers', StorageRootId.documents, 'video_covers'),
  ManagedArea('video_subtitles', StorageRootId.documents, 'video_subtitles'),
  ManagedArea('game_covers', StorageRootId.documents, 'game_covers'),
]);

DatabaseHostContext _host({MigrationFaultInjector? faults}) {
  final StorageRootTable roots = StorageRootTable(<StorageRootId, String>{
    for (final MapEntry<String, String> e
        in FixtureDevice.windows.roots.entries)
      StorageRootId.values.byName(e.key): e.value,
  }, managedAreas: _areas);
  return DatabaseHostContext.forTests(
    resolveRoots: () async => roots,
    faults: faults,
  );
}

Future<void> _openWith(Directory dir, {MigrationFaultInjector? faults}) async {
  final FushiDatabase db = FushiDatabase(
    dir.path,
    hostContext: _host(faults: faults),
  );
  try {
    await db.customSelect('SELECT 1').get();
  } finally {
    await db.close();
  }
}

/// `<root>/<rel> [<area>][ dir] <state>`，按键排序。
List<String> _ledgerFiles(String dbPath) => readDatabase(
  dbPath,
  (sqlite3.Database db) => <String>[
    for (final sqlite3.Row row in db.select(
      'SELECT root_id, rel_path, area_id, is_dir, state FROM managed_files '
      'ORDER BY root_id, rel_path',
    ))
      '${row['root_id']}/${row['rel_path']} [${row['area_id']}]'
          '${row['is_dir'] == 1 ? ' dir' : ''} ${row['state']}',
  ],
);

/// `<owner_kind>:<owner_id>-><root>/<rel>`，按键排序。
List<String> _ledgerRefs(String dbPath) => readDatabase(
  dbPath,
  (sqlite3.Database db) => <String>[
    for (final sqlite3.Row row in db.select(
      'SELECT owner_kind, owner_id, root_id, rel_path FROM managed_file_refs '
      'ORDER BY owner_kind, owner_id, root_id, rel_path',
    ))
      '${row['owner_kind']}:${row['owner_id']}->'
          '${row['root_id']}/${row['rel_path']}',
  ],
);

final class _D3Fault {
  const _D3Fault(this.point, this.stepId);

  final MigrationFaultPoint point;
  final String stepId;

  @override
  String toString() => '${point.name} $stepId';
}

final class _CrashAt implements MigrationFaultInjector {
  _CrashAt(this.fault);

  final _D3Fault fault;

  @override
  void reached(MigrationFaultPoint point, String stepId, {String? label}) {
    if (point == fault.point && stepId == fault.stepId) {
      throw InjectedMigrationCrash(fault);
    }
  }
}
