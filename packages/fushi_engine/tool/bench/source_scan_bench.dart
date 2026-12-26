// 大库来源扫描与归组分阶段计时 runner（#5558 第一步）。
//
// 配合 `tool/gen_scan_bench_library.py` 生成的合成库，分别测出：
//   1. walk   — LocalSourceFileSystem.listFiles(recursive: true) 遍历目录
//   2. plan   — planScanFromFileList 分类 + sidecar 配对
//   3. parse  — 逐条 parseVideoPath（调用 Rust fushi_compute 文件名解析）
//   4. group  — groupVideosIntoPlaylists（含兄弟集合差分与季/集排序）
//   5. db     — 临时 SQLite 逐行/事务 upsertVideoBook 写入（可选，--skip-db 跳过）
//
// 用法（需先准备 FUSHI_COMPUTE_LIB）：
//   python3 tool/gen_scan_bench_library.py init /tmp/scan_bench --clean
//   dart tool/bench/source_scan_bench.dart /tmp/scan_bench --label first
//   python3 tool/gen_scan_bench_library.py verify-noop /tmp/scan_bench
//   dart tool/bench/source_scan_bench.dart /tmp/scan_bench --label noop --db /tmp/scan_bench.db
//   python3 tool/gen_scan_bench_library.py mutate /tmp/scan_bench
//   dart tool/bench/source_scan_bench.dart /tmp/scan_bench --label mutate --db /tmp/scan_bench.db
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/library_scan/source_file_system.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:path/path.dart' as p;

int _ms(Stopwatch sw) => sw.elapsedMilliseconds;

double _msDouble(Stopwatch sw) =>
    double.parse((sw.elapsedMicroseconds / 1000.0).toStringAsFixed(2));

Future<void> main(List<String> args) async {
  if (args.isEmpty || args.contains('--help') || args.contains('-h')) {
    stdout.writeln(
      'Usage: dart tool/bench/source_scan_bench.dart <library_root> '
      '[--label name] [--db path] [--skip-db] [--repeats N]',
    );
    exit(args.isEmpty ? 64 : 0);
  }

  final String root = Directory(args[0]).absolute.path;
  String label = 'run';
  String? dbPath;
  bool skipDb = false;
  int repeats = 1;

  for (int i = 1; i < args.length; i++) {
    final String arg = args[i];
    if (arg == '--label' && i + 1 < args.length) {
      label = args[++i];
    } else if (arg == '--db' && i + 1 < args.length) {
      dbPath = args[++i];
    } else if (arg == '--skip-db') {
      skipDb = true;
    } else if (arg == '--repeats' && i + 1 < args.length) {
      repeats = int.tryParse(args[++i]) ?? 1;
    }
  }

  if (!Directory(root).existsSync()) {
    stderr.writeln('Library root does not exist: $root');
    exit(1);
  }
  rootRegistry.registerRoots(StorageRootTable.none);

  final LocalSourceFileSystem fs = LocalSourceFileSystem();
  final List<Map<String, Object?>> runs = <Map<String, Object?>>[];

  for (int r = 0; r < repeats; r++) {
    final Stopwatch totalSw = Stopwatch()..start();

    // 1. 遍历目录
    final Stopwatch walkSw = Stopwatch()..start();
    final List<SourceFileEntry> rawEntries = await fs.listFiles(
      root,
      recursive: true,
    );
    walkSw.stop();
    final List<SourceFileEntry> entries = excludeSourceJunkEntries(
      rawEntries,
      scanRoot: root,
    );

    // 2. 规划分类与 sidecar 关联
    final Stopwatch planSw = Stopwatch()..start();
    final ScanPlan plan = planScanFromFileList(entries);
    planSw.stop();

    final List<String> videoPaths = <String>[
      for (final ScanVideoItem v in plan.videos) v.videoPath,
    ];

    // 3. 文件名/路径解析（Rust fushi_compute）
    final Stopwatch parseSw = Stopwatch()..start();
    final List<VideoNameInfo> parsed = <VideoNameInfo>[
      for (final String path in videoPaths)
        parseVideoPath(path, directorySeason: null),
    ];
    parseSw.stop();

    // 4. 系列归组（含兄弟集合差分 + 季/集排序）
    final Stopwatch groupSw = Stopwatch()..start();
    final List<VideoGroup> groups = groupVideosIntoPlaylists(videoPaths);
    groupSw.stop();

    // 5. 写库 / 差量对比（临时 Drift SQLite，模拟首扫整批入库与重扫跳过未变项）
    double dbMs = 0;
    int dbWritten = 0;
    int dbSkipped = 0;
    if (!skipDb) {
      final Stopwatch dbSw = Stopwatch()..start();
      final bool isTempDb = dbPath == null;
      final Directory? tempDir = isTempDb
          ? Directory.systemTemp.createTempSync('fushi_scan_bench_')
          : null;
      final String targetDb = dbPath ?? p.join(tempDir!.path, 'bench.db');
      final FushiDatabase db = FushiDatabase.openFile(
        targetDb,
        access: const StorageWriteAccess.exempt('standalone scan benchmark DB'),
        hostContext: DatabaseHostContext.forBackupBlob(
          resolveRoots: () async => StorageRootTable.none,
          prefRegistry: PrefKeyRegistry(const <PrefKeyDef>[]),
          legacyHints: LegacyRootHints.none,
        ),
        isMainProcess: false,
      );
      try {
        final Map<String, VideoBookRow> existingByPath = <String, VideoBookRow>{
          for (final VideoBookRow row in await db.allVideoBooks())
            rootRegistry.localPathOrEmpty(row.videoPath): row,
        };
        final List<VideoBooksCompanion> toWrite = <VideoBooksCompanion>[];
        for (int i = 0; i < videoPaths.length; i++) {
          final String path = videoPaths[i];
          if (existingByPath.containsKey(path)) {
            dbSkipped++;
            continue;
          }
          final String uid =
              'bench_${path.hashCode.toUnsigned(64).toRadixString(16)}_$i';
          toWrite.add(
            VideoBooksCompanion.insert(
              bookUid: uid,
              title: parsed[i].series,
              videoPath: rootRegistry.toStored(path),
              importedAt: Value<int?>(DateTime.now().millisecondsSinceEpoch),
            ),
          );
        }
        if (toWrite.isNotEmpty) {
          await db.transaction(() async {
            for (final VideoBooksCompanion c in toWrite) {
              await db.upsertVideoBook(c);
            }
          });
          dbWritten = toWrite.length;
        }
      } finally {
        await db.close();
        if (isTempDb && tempDir != null) {
          tempDir.deleteSync(recursive: true);
        }
      }
      dbSw.stop();
      dbMs = _msDouble(dbSw);
    }

    totalSw.stop();
    runs.add(<String, Object?>{
      'label': label,
      'run': r + 1,
      'rawEntries': rawEntries.length,
      'filteredEntries': entries.length,
      'videos': videoPaths.length,
      'books': plan.books.length,
      'mangas': plan.mangas.length,
      'groups': groups.length,
      'parsedCount': parsed.length,
      'walkMs': _msDouble(walkSw),
      'planMs': _msDouble(planSw),
      'parseMs': _msDouble(parseSw),
      'groupMs': _msDouble(groupSw),
      'dbMs': dbMs,
      'dbWritten': dbWritten,
      'dbSkipped': dbSkipped,
      'totalMs': _msDouble(totalSw),
      'totalWholeMs': _ms(totalSw),
    });
  }

  stdout.writeln(
    const JsonEncoder.withIndent(
      '  ',
    ).convert(<String, Object?>{'issue': 5558, 'root': root, 'runs': runs}),
  );
}
