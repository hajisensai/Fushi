// 服务端入库后增强的接线（设计 §3.4：服务端在 runtime 起 worker，扫描循环不再内联抽封面）：
// 走真实的 `fushi_server scan`（withServerRuntime + ServerRuntime.enrichment + drain），只把
// 抽帧换成替身（没有 ffmpeg 的机器也能验）。
import 'dart:io';

import 'package:drift/drift.dart' show QueryRow;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart'
    show videoCoverFileName;
import 'package:fushi_server/src/cli.dart' show runFushiServerCli;
import 'package:fushi_server/src/config/server_config.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'command_harness.dart';

void main() {
  late CommandHarness h;
  late Directory library;
  late File video;
  bool extractSucceeds = false;
  int extractCalls = 0;

  setUp(() async {
    h = await CommandHarness.create();
    library = Directory(p.join(h.tmp.path, 'library'))..createSync();
    video = File(p.join(library.path, 'Show - 01.mkv'))..writeAsStringSync('x');
    await ServerConfig.defaults(dataDir: h.dataDir)
        .copyWith(
          libraries: <LibraryRootConfig>[
            LibraryRootConfig(
              id: 'anime',
              path: library.path,
              kind: SourceLibraryKind.video,
            ),
          ],
        )
        .save(h.configFile);
    extractSucceeds = false;
    extractCalls = 0;
    debugVideoCoverEnrichmentExtractor =
        ({
          required String videoPath,
          required String bookUid,
          required bool diagnosticOnly,
        }) async {
          extractCalls++;
          if (!extractSucceeds) return null;
          final Directory dir = await enginePaths.videoCoversDirectory();
          await dir.create(recursive: true);
          final File cover = File(
            p.join(dir.path, videoCoverFileName(bookUid)),
          );
          await cover.writeAsBytes(<int>[1, 2, 3]);
          return cover.path;
        };
  });

  tearDown(() async {
    debugVideoCoverEnrichmentExtractor = null;
    await h.dispose();
  });

  Future<int> scan() => runFushiServerCli(<String>[
    'scan',
    '--no-scrape',
    '--config',
    h.configFile.path,
  ]).timeout(const Duration(minutes: 2));

  Future<({String? cover, List<Map<String, Object?>> coverJobs})>
  readBack() async {
    final FushiDatabase db = h.openDb();
    try {
      final List<QueryRow> books = await db
          .customSelect('SELECT cover_path FROM video_books')
          .get();
      final List<QueryRow> jobs = await db
          .customSelect(
            'SELECT state, last_error FROM library_enrichment_jobs '
            "WHERE job_kind = 'cover'",
          )
          .get();
      return (
        cover: books.single.read<String?>('cover_path'),
        coverJobs: <Map<String, Object?>>[
          for (final QueryRow row in jobs) row.data,
        ],
      );
    } finally {
      await db.close();
    }
  }

  test(
    'scan 入库的新视频由 runtime 的 worker 补封面；抽不出记 failed，再次显式 scan 放回重试',
    () async {
      expect(await scan(), 0, reason: 'drain 必须返回，命令才会退出');
      expect(extractCalls, 1, reason: '新视频的封面作业被 worker 消费');
      ({String? cover, List<Map<String, Object?>> coverJobs}) state =
          await readBack();
      expect(state.cover, isNull);
      expect(state.coverJobs.single['state'], 'failed');
      expect(state.coverJobs.single['last_error'], 'extract-failed');

      extractSucceeds = true;
      expect(await scan(), 0);
      expect(extractCalls, 2, reason: '显式 scan = 重新获取：失败作业放回队列');
      state = await readBack();
      expect(state.cover, isNotNull);
      // cover_path 列存的是逻辑路径（StoredPath 文本），先经根注册表还原成本机路径再看文件在不在。
      expect(
        File(
          rootRegistry.localPathOrEmpty(StoredPath.parse(state.cover!)),
        ).existsSync(),
        isTrue,
      );
      expect(state.coverJobs, isEmpty, reason: '做完即删行');
      expect(video.existsSync(), isTrue);
    },
  );
}
