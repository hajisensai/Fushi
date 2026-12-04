// 导入对话框手动导入单个本地视频按内容认身份（架构重构 E4，集成方拍板）：同一路径或另一
// 路径上的同一份内容再导入都复用已有行，不再建 `X (2)` 重复行；复用时选了外挂字幕就挂到那一行（与主页拖字幕到
// 视频卡同一条链路），不另建条目、不记「新增」活动。
//
// 选择器临时副本（`PickedFilePath.isRealPath == false`）走真实的收进持久目录 / 删多余副本
// 链路：新建行存的是持久目录里的路径，按内容认回已有行时副本删掉，之后的重试指向行上的
// 文件（不是已删的副本）。
//
// 经真实 `_doImport` 路径（对话框确认按钮）。封面抽帧只在新建时的 prepare 里跑，测试里
// 拿不到帧时留空占位，不影响身份断言。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/import/import_flow_mixin.dart'
    show ImportFlowMixin;
import 'package:fushi/src/media/import/real_path_directory_picker.dart'
    show PickedFilePath;
import 'package:fushi/src/media/video/video_import_dialog.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart' show enginePaths;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../helpers/glass_unwrap.dart';
import '../../helpers/real_until.dart';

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

  /// 把对话框作为一条路由推上去（预填 [picked]，缺省是 [videoPath] 这个真实路径）。
  Future<_OpenDialog> openDialog(
    WidgetTester tester, {
    String? subtitlePath,
    PickedFilePath? picked,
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
        initialVideo:
            picked ?? PickedFilePath(path: videoPath, isRealPath: true),
        initialSubtitlePath: subtitlePath,
      ),
    );
    final Future<String?> closed = Navigator.of(hostContext).push(route);
    await tester.pumpAndSettle();
    return _OpenDialog(route: route, popped: popped, closed: closed);
  }

  Finder confirmButton() =>
      find.widgetWithText(FilledButton, t.video_import_confirm);

  /// 点确认，在真实时钟里跑到对话框关掉自己的路由、或这次导入结束（`importing` 复位）为止。
  /// 导入链路有真实文件 / 数据库 IO，点击与等待都放在真实时钟里（关窗是 `closeOwnRoute`
  /// 同步 pop，观察者的 didPop 当场收到）。
  Future<void> confirm(WidgetTester tester, _OpenDialog dialog) async {
    expect(
      tester
          .widget<FilledButton>(glassUnwrap<FilledButton>(confirmButton()))
          .onPressed,
      isNotNull,
    );
    final ImportFlowMixin<VideoImportDialog> flow =
        tester.state<State<VideoImportDialog>>(find.byType(VideoImportDialog))
            as ImportFlowMixin<VideoImportDialog>;
    await tester.runAsync(() async {
      await tester.tap(confirmButton());
      await untilReal(
        () => dialog.popped.routes.contains(dialog.route) || !flow.importing,
        what: '导入结束（对话框关掉或导入流程收尾）',
        interval: const Duration(milliseconds: 20),
      );
    });
    await tester.pumpAndSettle();
  }

  /// 打开对话框、点确认，返回它关窗时带回的 bookUid。
  Future<String?> importThroughDialog(
    WidgetTester tester, {
    String? subtitlePath,
    PickedFilePath? picked,
  }) async {
    final _OpenDialog dialog = await openDialog(
      tester,
      subtitlePath: subtitlePath,
      picked: picked,
    );
    await confirm(tester, dialog);
    expect(
      dialog.popped.routes,
      contains(dialog.route),
      reason: 'import did not close the dialog',
    );
    expect(tester.takeException(), isNull);
    return dialog.closed;
  }

  /// 选择器交来的临时副本（iOS 导入模式 / 安卓 cache）：[videoPath] 内容的一份拷贝。
  PickedFilePath pickerCopy(String name) {
    final File copy = File(p.join(tmp.path, 'picker_cache', name, 'ep01.mkv'))
      ..createSync(recursive: true);
    copy.writeAsBytesSync(File(videoPath).readAsBytesSync());
    return PickedFilePath(path: copy.path, isRealPath: false);
  }

  testWidgets('同一路径再导入复用已有行，不建重复行', (WidgetTester tester) async {
    final String existing = await seedExistingRow(tester);

    final String? uid = await importThroughDialog(tester);

    expect(uid, existing);
    final List<VideoBookRow> rows = (await tester.runAsync(db.allVideoBooks))!;
    expect(rows.map((VideoBookRow r) => r.bookUid), <String>[existing]);
  });

  testWidgets('另一路径上的同一份内容（移动端每次选到的临时副本路径都不同）复用已有行，副本删掉', (
    WidgetTester tester,
  ) async {
    final String existing = await seedExistingRow(tester);
    final PickedFilePath copy = pickerCopy('x1');

    final String? uid = await importThroughDialog(tester, picked: copy);

    expect(uid, existing);
    final List<VideoBookRow> rows = (await tester.runAsync(db.allVideoBooks))!;
    expect(rows.map((VideoBookRow r) => r.bookUid), <String>[existing]);
    expect(rootRegistry.resolveNullable(rows.single.videoPath), videoPath);
    expect(File(copy.path).existsSync(), isFalse, reason: '多余的临时副本要删掉');
    expect(File(videoPath).existsSync(), isTrue);
  });

  testWidgets('临时副本新建时收进持久目录，重选同一内容复用且只有一行', (WidgetTester tester) async {
    final PickedFilePath first = pickerCopy('x1');

    final String? created = await importThroughDialog(tester, picked: first);

    expect(created, isNotNull);
    final String copiesRoot = (await tester.runAsync(
      () async => (await enginePaths.pickedVideoCopiesDirectory()).path,
    ))!;
    List<VideoBookRow> rows = (await tester.runAsync(db.allVideoBooks))!;
    expect(rows, hasLength(1));
    final String stored = rootRegistry.localPathOrEmpty(rows.single.videoPath);
    expect(p.isWithin(copiesRoot, stored), isTrue, reason: '临时副本不能原样落库');
    expect(File(stored).existsSync(), isTrue);
    expect(File(first.path).existsSync(), isFalse);

    final PickedFilePath second = pickerCopy('x2');
    final String? again = await importThroughDialog(tester, picked: second);

    expect(again, created);
    rows = (await tester.runAsync(db.allVideoBooks))!;
    expect(
      rows.map((VideoBookRow r) => rootRegistry.localPathOrEmpty(r.videoPath)),
      <String>[stored],
    );
    expect(File(second.path).existsSync(), isFalse);
    expect(File(stored).existsSync(), isTrue);
  });

  testWidgets('复用时挂字幕失败后重试：指向行上仍在的文件，不按已删的副本重走', (WidgetTester tester) async {
    final String existing = await seedExistingRow(tester);
    final _OpenDialog dialog = await openDialog(
      tester,
      picked: pickerCopy('x1'),
      subtitlePath: p.join(tmp.path, 'Show', 'missing.srt'),
    );

    await confirm(tester, dialog);
    expect(
      dialog.popped.routes,
      isNot(contains(dialog.route)),
      reason: '挂不上字幕要留在对话框里让用户改',
    );

    // 去掉字幕再导入（字幕行是第二个可清除的块）。
    await tester.tap(find.byTooltip(t.dialog_clear).last);
    await tester.pumpAndSettle();
    await confirm(tester, dialog);

    expect(dialog.popped.routes, contains(dialog.route));
    expect(await dialog.closed, existing);
    final List<VideoBookRow> rows = (await tester.runAsync(db.allVideoBooks))!;
    expect(rows.map((VideoBookRow r) => r.bookUid), <String>[existing]);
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
    final StoredSubtitleSource? source = rows.single.subtitleSource;
    expect(source, isA<StoredSubtitleFile>());
    expect(
      p.basename(
        rootRegistry.localPathOrEmpty((source! as StoredSubtitleFile).path),
      ),
      'ep01.srt',
    );
    final int cues = (await tester.runAsync(
      () => repo.loadCues(existing).then((List<Object?> c) => c.length),
    ))!;
    expect(cues, 1);
  });
}

class _OpenDialog {
  _OpenDialog({
    required this.route,
    required this.popped,
    required this.closed,
  });

  final Route<String> route;
  final _PopObserver popped;
  final Future<String?> closed;
}

class _PopObserver extends NavigatorObserver {
  final List<Route<dynamic>> routes = <Route<dynamic>>[];

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      routes.add(route);
}
