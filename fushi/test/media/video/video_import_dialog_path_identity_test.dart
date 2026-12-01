// 导入对话框手动导入单个本地视频按内容认身份（架构重构 E4，集成方拍板）：同一路径或另一
// 路径上的同一份内容再导入都复用已有行，不再建 `X (2)` 重复行；复用时选了外挂字幕就挂到那一行（与主页拖字幕到
// 视频卡同一条链路），不另建条目、不记「新增」活动。
//
// 经真实 `_doImport` 路径（对话框确认按钮），封面与 ffmpeg 只在新建时的 prepare 里跑，
// 复用路径不进 prepare，所以测试不需要 ffmpeg。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../helpers/glass_unwrap.dart';

const MethodChannel _pathProvider = MethodChannel(
  'plugins.flutter.io/path_provider',
);

void main() {
  late Directory tmp;
  late FushiDatabase db;
  late VideoBookRepository repo;
  late String videoPath;

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    tmp = Directory.systemTemp.createTempSync('video_import_path_identity_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = VideoBookRepository(db);
    final File video = File(p.join(tmp.path, 'Show', 'ep01.mkv'))
      ..createSync(recursive: true);
    video.writeAsBytesSync(List<int>.filled(256, 3));
    videoPath = video.path;
    AppPaths.debugResetDocumentsLayoutCache();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          _pathProvider,
          (MethodCall call) async => switch (call.method) {
            'getApplicationDocumentsDirectory' => p.join(tmp.path, 'documents'),
            'getTemporaryDirectory' => p.join(tmp.path, 'systemp'),
            'getApplicationSupportDirectory' => p.join(tmp.path, 'support'),
            _ => null,
          },
        );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pathProvider, null);
    AppPaths.debugResetDocumentsLayoutCache();
    await db.close();
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上偶有句柄未放：临时目录交给系统清理。
    }
  });

  Future<String> seedExistingRow(WidgetTester tester) async =>
      (await tester.runAsync(
        () => VideoLibraryIntake(db).admitLocalFiles(<LocalVideoFileAdmission>[
          LocalVideoFileAdmission(
            path: videoPath,
            prepare: videoRowDraft(const VideoRowDraft(title: 'ep01')),
          ),
        ]),
      ))!.single.admittedOrThrow.bookUid;

  /// 把对话框作为一条路由推上去、点确认，返回它关窗时带回的 bookUid。
  Future<String?> importThroughDialog(
    WidgetTester tester, {
    String? subtitlePath,
    String? pickedPath,
  }) async {
    late BuildContext hostContext;
    final _PopObserver popped = _PopObserver();
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorObservers: <NavigatorObserver>[popped],
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) {
                hostContext = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      ),
    );
    final MaterialPageRoute<String> route = MaterialPageRoute<String>(
      builder: (_) => VideoImportDialog(
        repo: repo,
        initialVideoPath: pickedPath ?? videoPath,
        initialSubtitlePath: subtitlePath,
      ),
    );
    final Future<String?> closed = Navigator.of(hostContext).push(route);
    await tester.pumpAndSettle();
    final Finder confirm = find.widgetWithText(
      FilledButton,
      t.video_import_confirm,
    );
    expect(
      tester.widget<FilledButton>(glassUnwrap<FilledButton>(confirm)).onPressed,
      isNotNull,
    );
    // 导入链路有真实文件 / 数据库 IO，在真实时钟里跑到对话框关掉自己的路由为止
    // （关窗是 `closeOwnRoute` 同步 pop，观察者的 didPop 当场收到）。
    await tester.runAsync(() async {
      await tester.tap(confirm);
      final Stopwatch waited = Stopwatch()..start();
      while (!popped.routes.contains(route) &&
          waited.elapsed < const Duration(seconds: 20)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    expect(
      popped.routes,
      contains(route),
      reason: 'import did not close the dialog',
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    return closed;
  }

  testWidgets('同一路径再导入复用已有行，不建重复行', (WidgetTester tester) async {
    final String existing = await seedExistingRow(tester);

    final String? uid = await importThroughDialog(tester);

    expect(uid, existing);
    final List<VideoBookRow> rows = (await tester.runAsync(db.allVideoBooks))!;
    expect(rows.map((VideoBookRow r) => r.bookUid), <String>[existing]);
  });

  testWidgets('另一路径上的同一份内容（移动端每次选到的临时副本路径都不同）复用已有行', (
    WidgetTester tester,
  ) async {
    final String existing = await seedExistingRow(tester);
    final File copy = File(p.join(tmp.path, 'picker_cache', 'x1', 'ep01.mkv'))
      ..createSync(recursive: true);
    copy.writeAsBytesSync(File(videoPath).readAsBytesSync());

    final String? uid = await importThroughDialog(
      tester,
      pickedPath: copy.path,
    );

    expect(uid, existing);
    final List<VideoBookRow> rows = (await tester.runAsync(db.allVideoBooks))!;
    expect(rows.map((VideoBookRow r) => r.bookUid), <String>[existing]);
    expect(rows.single.videoPath, videoPath);
  });

  testWidgets('复用已有行时选了外挂字幕：挂到那一行，不另建条目', (WidgetTester tester) async {
    final String existing = await seedExistingRow(tester);
    final File subtitle = File(p.join(tmp.path, 'Show', 'ep01.srt'))
      ..writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\nhello\n');

    final String? uid = await importThroughDialog(
      tester,
      subtitlePath: subtitle.path,
    );

    expect(uid, existing);
    final List<VideoBookRow> rows = (await tester.runAsync(db.allVideoBooks))!;
    expect(rows, hasLength(1));
    // 挂上的是持久目录里的副本（与主页拖字幕到视频卡同一条链路）。
    expect(rows.single.subtitleSource, isNotNull);
    expect(p.basename(rows.single.subtitleSource!), 'ep01.srt');
    final int cues = (await tester.runAsync(
      () => repo.loadCues(existing).then((List<Object?> c) => c.length),
    ))!;
    expect(cues, 1);
  });
}

class _PopObserver extends NavigatorObserver {
  final List<Route<dynamic>> routes = <Route<dynamic>>[];

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      routes.add(route);
}
