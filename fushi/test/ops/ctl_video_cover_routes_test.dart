// 操作 video.cover.frame（VideoCoverOps）：失败码；写封面；撤销把被覆盖的旧封面文件、引用与来源
// 标记都放回；封面之后又换过报 superseded；备份没了报 failed 且不动库。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/media_cover_service.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_video_cover_routes.dart';
import 'package:fushi/src/ops/op_context.dart';

const String _opId = 'video.cover.frame';

/// 三张内容不同、都能通过完整性校验的 PNG（IEND 之后的尾字节不影响校验）。
final Uint8List _frame = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChw'
  'GA60e6kgAAAABJRU5ErkJggg==',
);
final Uint8List _old = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

Matcher _fails(int status, [String? code]) => throwsA(
  isA<CtlFailure>()
      .having((CtlFailure f) => f.status, 'status', status)
      .having((CtlFailure f) => f.code, 'code', code ?? anything),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String uid = 'video/ep1';
  late Directory root;
  late Directory backups;
  late EnginePaths previous;
  late FushiDatabase db;
  late VideoBookRepository repo;
  late File video;
  int? duration = 60000;
  Uint8List? grabbed = _frame;
  final List<int> grabbedAt = <int>[];

  setUp(() async {
    duration = 60000;
    grabbed = _frame;
    grabbedAt.clear();
    root = Directory.systemTemp.createTempSync('cover_op_');
    backups = Directory(p.join(root.path, 'undo'));
    previous = enginePaths;
    enginePaths = FixedEnginePaths(documents: root, support: root, temp: root);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = VideoBookRepository(db);
    video = File(p.join(root.path, 'ep1.mkv'))..writeAsBytesSync(<int>[0]);
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: uid,
        title: 'Ep 1',
        videoPath: rootRegistry.toStored(video.path),
      ),
    );
  });
  tearDown(() async {
    await db.close();
    enginePaths = previous;
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException catch (_) {}
  });

  FushiOp op() => buildVideoCoverOpsFor(
    database: () => db,
    gates: OpGates.fake(moduleOn: (ModuleId _) => true, readonly: () => false),
    backupDirectory: () => backups,
    probeDurationMs: (String _) async => duration,
    grabFrame:
        ({
          required String videoPath,
          required int atMs,
          required String outputPath,
          required int? scaleWidth,
        }) async {
          grabbedAt.add(atMs);
          final Uint8List? bytes = grabbed;
          if (bytes == null) return null;
          File(outputPath).writeAsBytesSync(bytes);
          return outputPath;
        },
  ).single;

  Future<OpInvocation> run(Object? id, Object? atMs) =>
      OpInvoker(OpCatalog(<FushiOp>[op()])).invoke(_opId, <String, Object?>{
        'uid': id,
        'atMs': atMs,
      }, captureUndo: true);

  Future<OpUndoOutcome> undo(OpInvocation done) =>
      op().undo!.revert(done.undo!.storagePayload);

  Future<CoverMetaStore> store() async =>
      CoverMetaStore(await VideoStorage.coversDir());

  Future<String?> coverPath() async =>
      rootRegistry.resolveNullable((await repo.getByBookUid(uid))?.coverPath);

  Future<void> setCover(Uint8List bytes) async {
    final File picked = File(p.join(root.path, 'picked.png'))
      ..writeAsBytesSync(bytes);
    await MediaCoverService.applyVideoCoverManual(
      repo: repo,
      bookUid: uid,
      pickedPath: picked.path,
    );
  }

  test('失败码：缺参数、负时间、没有这条视频、越界', () async {
    await expectLater(run(null, 1), _fails(400));
    await expectLater(run(uid, null), _fails(400));
    await expectLater(run(uid, -1), _fails(400));
    await expectLater(run('video/none', 1), _fails(404));
    await expectLater(run(uid, 60000), _fails(400));
    expect(grabbedAt, isEmpty);
  });

  test('上锁的视频当作没有，不去截画面', () async {
    await db.setMediaLocked(TagHostKind.video, uid, true);
    await expectLater(run(uid, 1), _fails(404));
    expect(grabbedAt, isEmpty);
  });

  test('失败码：流媒体、文件不在、读不出时长、截不出画面、资料清理中', () async {
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/stream',
        title: 'S',
        videoPath: StoredPath.uri('https://cdn.example/a.m3u8'),
      ),
    );
    await expectLater(run('video/stream', 1), _fails(422, 'not_local_video'));
    duration = null;
    await expectLater(run(uid, 1), _fails(422, 'duration_unknown'));
    duration = 60000;
    grabbed = null;
    await expectLater(run(uid, 1), _fails(422, 'frame_failed'));
    grabbed = _frame;
    final VideoScrapeOperationLease lease =
        VideoScrapeOperationGate.tryEnterMaintenance()!;
    try {
      await expectLater(run(uid, 1), _fails(409));
    } finally {
      lease.release();
    }
    video.deleteSync();
    await expectLater(run(uid, 1), _fails(404));
    expect(await coverPath(), isNull);
  });

  test('原来没有封面：取帧写入；撤销后引用、文件与来源标记都没有', () async {
    final OpInvocation done = await run(uid, 12345);
    expect(grabbedAt, <int>[12345]);
    final String written = (await coverPath())!;
    expect(File(written).readAsBytesSync(), _frame);
    expect((await (await store()).getFresh(uid))!.origin, CoverOrigin.manual);

    expect((await undo(done)).status, OpUndoStatus.done);
    expect(await coverPath(), isNull);
    expect(File(written).existsSync(), isFalse);
    expect(await (await store()).getFresh(uid), isNull);
    expect((await undo(done)).status, OpUndoStatus.superseded);
  });

  test('旧封面被同路径覆盖：撤销放回原文件与原来源标记', () async {
    await setCover(_old);
    await (await store()).set(
      uid,
      const CoverMeta(origin: CoverOrigin.autoFrame),
    );
    final String path = (await coverPath())!;

    final OpInvocation done = await run(uid, 1000);
    expect(await coverPath(), path, reason: '固定文件名，同路径覆盖');
    expect(File(path).readAsBytesSync(), _frame);

    expect((await undo(done)).status, OpUndoStatus.done);
    expect(await coverPath(), path);
    expect(File(path).readAsBytesSync(), _old);
    expect(
      (await (await store()).getFresh(uid))!.origin,
      CoverOrigin.autoFrame,
    );
  });

  test('旧封面在用户自己的图片上：只改回引用，不动那个文件', () async {
    final File own = File(p.join(root.path, 'mine.png'))
      ..writeAsBytesSync(_old);
    await repo.updateCover(uid, rootRegistry.toStored(own.path));
    final OpInvocation done = await run(uid, 1000);
    final String written = (await coverPath())!;
    expect(written, isNot(own.path));

    expect((await undo(done)).status, OpUndoStatus.done);
    expect(p.equals((await coverPath())!, own.path), isTrue);
    expect(own.readAsBytesSync(), _old);
    expect(File(written).existsSync(), isFalse);
  });

  test('之后又换过封面：superseded，新封面不动', () async {
    final OpInvocation done = await run(uid, 1000);
    await setCover(_old);
    expect((await undo(done)).status, OpUndoStatus.superseded);
    expect(File((await coverPath())!).readAsBytesSync(), _old);
  });

  test('备份没了：failed，现有封面不动', () async {
    await setCover(_old);
    final OpInvocation done = await run(uid, 1000);
    backups.deleteSync(recursive: true);
    expect((await undo(done)).status, OpUndoStatus.failed);
    expect(File((await coverPath())!).readAsBytesSync(), _frame);
  });
}
