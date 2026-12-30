import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        DatabaseSnapshotDeletionResult,
        ManagedFileOwner,
        ManagedFileOwnerKind,
        deleteDatabaseSnapshotFiles,
        managedLedgerAreaIds;
import 'package:fushi_engine/sync/interconnect_file_box_prune.dart'
    show InterconnectSyncDataUsage;
import 'package:fushi/src/media/video/video_shader_downloader.dart'
    show anime4kManifestFileNames;
import 'package:path/path.dart' as p;

import 'package:fushi/src/pages/implementations/storage_usage_view.dart';
import 'package:fushi/src/settings/storage_usage_actions.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/storage_usage_service.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show FushiTextButton;
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show FushiAlertDialog;
import 'package:fushi/src/utils/components/settings_shared.dart';

import '../helpers/storage_test_owners.dart';
import '../helpers/pump_real_until.dart';

void main() {
  late Directory tempRoot;
  late Directory docs;
  late Directory support;
  late Directory cache;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('storage_view_test');
    docs = Directory(p.join(tempRoot.path, 'docs'))..createSync();
    support = Directory(p.join(tempRoot.path, 'support'))..createSync();
    cache = Directory(p.join(tempRoot.path, 'cache'))..createSync();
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

  /// FakeAsync 区里真 isolate 永不完成：注同步执行版 runner。
  ///
  /// 所有根都注成本用例的临时目录，不落到 `AppPaths`：默认的缓存根在 macOS / 移动端
  /// 会去调 path_provider 的 `getTemporaryDirectory()`，widget 测试里那条平台通道的
  /// 回复永远送不进 FakeAsync 区（扫描卡住 → pumpAndSettle 超时，只在 macOS 宿主上
  /// 红）；`documentsRootIsFushiOwned` 的默认实现读宿主真实的 SharedPreferences。
  /// 临时 docs 根本就归测试所有，按「专属根」统计。
  ///
  /// 页面每轮扫描都向 service 要一份占用报告（`report`）：数「交回过几份报告」，判删除后
  /// 的重扫是否已跑完（删过东西只补受影响的区域，不一定再取各个根，数根的调用不准）。
  int reportsDone = 0;

  /// 等删除触发的重扫跑完：[reportsBefore] 之后 service 又交回过一份报告、进度圈已收起，
  /// 且 [also]（该用例的删除结果）成立。只看「进度圈收起」不够：重扫开始前进度圈同样是
  /// 收起的，那样会在重扫还没开始时就判完成。
  Future<void> untilRescanned(
    WidgetTester tester,
    int reportsBefore,
    bool Function() also, {
    required String what,
  }) => pumpRealUntil(
    tester,
    () =>
        also() &&
        reportsDone > reportsBefore &&
        find.byType(FushiCircularProgressIndicator).evaluate().isEmpty,
    what: what,
    realStep: const Duration(milliseconds: 20),
  );

  StorageUsageService service() => _ReportCountingService(
    onReport: () => reportsDone++,
    documentsRoot: () async => docs,
    supportRoot: () async => support,
    cacheRoots: () async => <Directory>[cache],
    documentsRootIsFushiOwned: () async => true,
    isolateRunner: <R>(R Function() computation) async => computation(),
  );

  Widget wrap(Widget child) {
    return ProviderScope(
      child: TranslationProvider(
        child: MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: child)),
        ),
      ),
    );
  }

  /// 互联同步数据的归类默认走真 isolate + 异步 IO（FakeAsync 里不完成），用例按需注
  /// [measureSyncData]。
  StorageUsageView view({
    required StorageUsageService service,
    Future<List<StorageBookRef>> Function()? books,
    Future<String?> Function(String bookKey)? deleteBook,
    Future<String?> Function(String uid)? deleteSrtBook,
    Future<DatabaseSnapshotDeletionResult> Function()? deleteDatabaseSnapshots,
    Future<String?> Function(List<String> paths)? deleteFiles,
    Future<String?> Function(List<String> paths)? deleteAnime4kPresets,
    Future<List<StorageVideoRef>> Function()? videos,
    Future<String?> Function(String bookUid)? deleteVideo,
    Future<List<String>> Function(String syncDataDir)? pruneInterconnect,
    Future<InterconnectSyncDataUsage> Function(String syncDataDir)?
    measureSyncData,
    ValueNotifier<bool>? hostRunning,
  }) {
    return StorageUsageView(
      service: service,
      actions: fakeStorageActions(
        booksProvider: books,
        videosProvider: videos,
        deleteBook: deleteBook,
        deleteSrtBook: deleteSrtBook,
        deleteDatabaseSnapshots: deleteDatabaseSnapshots,
        deleteFiles: deleteFiles,
        deleteVideo: deleteVideo,
        deleteAnime4kPresets: deleteAnime4kPresets,
        pruneInterconnectFileBox: pruneInterconnect,
        measureInterconnectSyncData: measureSyncData,
        interconnectHostRunning: hostRunning == null
            ? null
            : ObservedCondition(
                isActive: () => hostRunning.value,
                changes: hostRunning,
              ),
      ),
    );
  }

  testWidgets('扫描完成后展示类目行与总量', (WidgetTester tester) async {
    writeFile(p.join(docs.path, 'fushi_books', 'keyA', 'ch1.html'), 2048);

    await tester.pumpWidget(
      wrap(
        view(
          service: service(),
          books: () async => <StorageBookRef>[
            StorageBookRef(
              id: 'keyA',
              title: '吾輩は猫である',
              extractDir: p.join(docs.path, 'fushi_books', 'keyA'),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(_rowText(t.storage_category_books), findsOneWidget);
    expect(_rowText(t.storage_category_dictionaries), findsOneWidget);
    expect(find.text(t.storage_overview_total), findsOneWidget);
    // 书籍类目 2 KB（类目行 trailing）。
    expect(find.text('2.0 KB'), findsWidgets);
  });

  testWidgets('BUG-5818：书籍类目的字节取账本；没测过的条目显示「测量中」，测量写回后页面自动重读', (
    WidgetTester tester,
  ) async {
    final String bookA = p.join(docs.path, 'fushi_books', 'keyA');
    final String bookB = p.join(docs.path, 'fushi_books', 'keyB');
    writeFile(p.join(bookA, 'ch1.html'), 10);
    writeFile(p.join(bookB, 'ch1.html'), 10);
    int measureRequests = 0;
    int? bytesB;
    final Completer<bool> measured = Completer<bool>();
    const ManagedFileOwner ownerA = (
      kind: ManagedFileOwnerKind.epubBook,
      id: 'keyA',
    );
    const ManagedFileOwner ownerB = (
      kind: ManagedFileOwnerKind.epubBook,
      id: 'keyB',
    );
    final StorageUsageService svc = service()
      ..attachManagedLedger(
        () async => StorageLedgerView(
          areaIds: managedLedgerAreaIds(),
          entries: <StorageLedgerEntry>[
            StorageLedgerEntry(
              path: bookA,
              areaId: 'epub_books',
              isDir: true,
              bytes: 3072,
              owners: const <ManagedFileOwner>{ownerA},
            ),
            StorageLedgerEntry(
              path: bookB,
              areaId: 'epub_books',
              isDir: true,
              bytes: bytesB,
              owners: const <ManagedFileOwner>{ownerB},
            ),
          ],
          requestMeasure: () {
            measureRequests++;
            return measured.future;
          },
        ),
      );

    await tester.pumpWidget(
      wrap(
        view(
          service: svc,
          books: () async => <StorageBookRef>[
            StorageBookRef(
              id: 'keyA',
              title: 'A',
              extractDir: bookA,
              ledgerOwners: const <ManagedFileOwner>{ownerA},
            ),
            StorageBookRef(
              id: 'keyB',
              title: 'B',
              extractDir: bookB,
              ledgerOwners: const <ManagedFileOwner>{ownerB},
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 类目总量 = 账本记的 3 KB（盘上只有 20 字节：没有整树走盘）。
    expect(find.text('3.0 KB'), findsWidgets);
    expect(find.text(t.storage_category_measuring), findsOneWidget);
    expect(measureRequests, greaterThanOrEqualTo(1));

    // 回收器量完、写回账本：页面不用手动刷新，自己重读一次（复审 nit）。重读是第二轮
    // 扫描，与上面删除用例同理要经 runAsync 用真实事件循环驱动。
    bytesB = 1024;
    measured.complete(true);
    await pumpRealUntil(
      tester,
      () =>
          find.text(t.storage_category_measuring).evaluate().isEmpty &&
          find.byType(FushiCircularProgressIndicator).evaluate().isEmpty,
      what: '回收器量完后页面重读收尾',
      realStep: const Duration(milliseconds: 20),
    );
    expect(find.text(t.storage_category_measuring), findsNothing);
    expect(find.text('4.0 KB'), findsWidgets);
  });

  testWidgets('展开书籍类目并删除单条：确认后走注入回调并重扫', (WidgetTester tester) async {
    final String bookDir = p.join(docs.path, 'fushi_books', 'keyA');
    writeFile(p.join(bookDir, 'ch1.html'), 1024);
    final List<String> deleted = <String>[];

    await tester.pumpWidget(
      wrap(
        view(
          service: service(),
          books: () async => <StorageBookRef>[
            StorageBookRef(id: 'keyA', title: '吾輩は猫である', extractDir: bookDir),
          ],
          deleteBook: (String bookKey) async {
            deleted.add(bookKey);
            Directory(bookDir).deleteSync(recursive: true);
            return null;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 展开书籍类目 → 出现书条目。
    await tester.tap(_rowText(t.storage_category_books));
    await tester.pumpAndSettle();
    expect(find.text('吾輩は猫である'), findsOneWidget);

    // 点条目删除 → 确认弹窗 → 确认。
    await tester.tap(find.byIcon(FushiIcons.delete).first);
    await tester.pumpAndSettle();
    expect(
      find.text(t.storage_entry_delete_confirm_title(name: '吾輩は猫である')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi-confirm-popover-action')),
    );
    // 删除后触发重扫：必须经 runAsync 用真实事件循环驱动——FakeAsync 区里
    // 第二次 listen 的 async* generator 不会启动（插桩实测：listen 已挂上、
    // generator 首行永不执行；同一路径首次扫描正常、runAsync 下完整跑通），
    // 是测试 harness 调度怪癖，产品运行时是真实事件循环不受影响。
    final int reports = reportsDone;
    await untilRescanned(
      tester,
      reports,
      () => deleted.isNotEmpty,
      what: 'book deleted and rescan finished',
    );

    expect(deleted, <String>['keyA']);
    // 重扫必须自然结束（进度圈消失）——转不停就是 _scanning 永挂的产品 bug。
    expect(find.byType(FushiCircularProgressIndicator), findsNothing);
  });

  testWidgets('BUG-1893：standalone 字幕书条目的删除走 deleteSrtBook，不走 deleteBook', (
    WidgetTester tester,
  ) async {
    // 这类书 bookKey 恒空、没有 EpubBooks 行：走 deleteBook 必然找不到行。
    final String audioDir = p.join(docs.path, 'audiobooks', 'srt-uid-1');
    writeFile(p.join(audioDir, 'ch1.mp3'), 4096);
    final List<String> deletedBooks = <String>[];
    final List<String> deletedSrt = <String>[];

    await tester.pumpWidget(
      wrap(
        view(
          service: service(),
          books: () async => <StorageBookRef>[
            StorageBookRef(
              id: 'srt-uid-1',
              title: 'ひとりぼっち',
              extractDir: '',
              audioPaths: <String>[audioDir],
              standaloneSubtitleBook: true,
            ),
          ],
          deleteBook: (String bookKey) async {
            deletedBooks.add(bookKey);
            return null;
          },
          deleteSrtBook: (String uid) async {
            deletedSrt.add(uid);
            Directory(audioDir).deleteSync(recursive: true);
            return null;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(_rowText(t.storage_category_books));
    await tester.pumpAndSettle();
    expect(find.text('ひとりぼっち'), findsOneWidget);
    // 音频大小真的显示出来了（旧实现这里是 0 B）。
    expect(find.text('4.0 KB'), findsWidgets);

    await tester.tap(find.byIcon(FushiIcons.delete).first);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi-confirm-popover-action')),
    );
    final int reports = reportsDone;
    await untilRescanned(
      tester,
      reports,
      () => deletedSrt.isNotEmpty,
      what: 'srt book deleted and rescan finished',
    );

    expect(deletedSrt, <String>['srt-uid-1']);
    expect(deletedBooks, isEmpty);
    expect(find.byType(FushiCircularProgressIndicator), findsNothing);
  });

  testWidgets('BUG-1870：数据库快照残留聚成一条带文件数的可删条目，确认后走注入原语并重扫', (
    WidgetTester tester,
  ) async {
    writeFile(p.join(support.path, 'fushi.db'), 1000);
    writeFile(p.join(support.path, 'fushi.db.corrupt-bak-1.db'), 7);
    writeFile(p.join(support.path, 'hibiki.db.bak.v16.1780592923530'), 3);
    writeFile(p.join(support.path, 'hibiki.db-wal.bak.v20.1'), 1);
    int deleteCalls = 0;

    await tester.pumpWidget(
      wrap(
        view(
          service: service(),
          deleteDatabaseSnapshots: () async {
            deleteCalls++;
            return deleteDatabaseSnapshotFiles(support);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(_rowText(t.storage_category_database));
    await tester.pumpAndSettle();
    await tester.tap(_rowText(t.storage_category_database));
    await tester.pumpAndSettle();

    // 原始文件名不再逐条铺开，取而代之的是一条带文件数的翻译标题。
    final String title = t.storage_entry_database_snapshots_label(n: 3);
    expect(find.text(title), findsOneWidget);
    expect(find.text('support/fushi.db.corrupt-bak-1.db'), findsNothing);
    expect(find.text('support/hibiki.db.bak.v16.1780592923530'), findsNothing);
    // 活库仍只读单列。
    expect(find.text('support/fushi.db'), findsOneWidget);
    // 整个类目里只有快照条目有删除按钮。
    expect(find.byTooltip(t.dialog_delete), findsOneWidget);

    // 数据库类目在页面底部，展开后的条目行在滚动视口外：先滚进来再点，
    // 否则 tap 落空、确认框不弹（widget 在树上但不在屏上）。
    await tester.ensureVisible(find.byTooltip(t.dialog_delete));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(t.dialog_delete));
    await tester.pumpAndSettle();
    expect(
      find.text(t.storage_entry_delete_confirm_title(name: title)),
      findsOneWidget,
    );
    expect(
      find.text(t.storage_entry_delete_database_snapshots_confirm_body),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi-confirm-popover-action')),
    );
    final int reports = reportsDone;
    await untilRescanned(
      tester,
      reports,
      () => deleteCalls > 0,
      what: 'snapshots deleted and rescan finished',
    );

    expect(deleteCalls, 1);
    // 真删了快照、活库一字节没动。
    expect(
      File(p.join(support.path, 'fushi.db.corrupt-bak-1.db')).existsSync(),
      isFalse,
    );
    expect(File(p.join(support.path, 'fushi.db')).lengthSync(), 1000);
    // 重扫后聚合条目消失（已无快照），活库条目仍在。
    expect(find.text(title), findsNothing);
    expect(find.text('support/fushi.db'), findsOneWidget);
    expect(find.byType(FushiCircularProgressIndicator), findsNothing);
  });

  testWidgets('BUG-1870 审查：部分快照删不掉时报出失败原因，但成功的那些照样重扫掉', (
    WidgetTester tester,
  ) async {
    writeFile(p.join(support.path, 'fushi.db'), 1000);
    writeFile(p.join(support.path, 'fushi.db.corrupt-bak-1.db'), 7);
    writeFile(p.join(support.path, 'fushi.db.corrupt-bak-2.db'), 3);
    final String stuckPath = p.join(support.path, 'fushi.db.corrupt-bak-2.db');

    await tester.pumpWidget(
      wrap(
        view(
          service: service(),
          // 真原语删掉能删的，再手工塞一条失败——模拟 Windows 上被占用的那一个。
          deleteDatabaseSnapshots: () async {
            File(
              p.join(support.path, 'fushi.db.corrupt-bak-1.db'),
            ).deleteSync();
            return DatabaseSnapshotDeletionResult(
              deleted: <String>[
                p.join(support.path, 'fushi.db.corrupt-bak-1.db'),
              ],
              failures: <String, String>{stuckPath: '另一个程序正在使用此文件'},
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(_rowText(t.storage_category_database));
    await tester.pumpAndSettle();
    await tester.tap(_rowText(t.storage_category_database));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byTooltip(t.dialog_delete));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(t.dialog_delete));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi-confirm-popover-action')),
    );
    final int reports = reportsDone;
    await untilRescanned(
      tester,
      reports,
      () =>
          !File(p.join(support.path, 'fushi.db.corrupt-bak-1.db')).existsSync(),
      what: 'deletable snapshot removed and rescan finished',
    );

    // 关键：删得掉的真删了，且页面重扫回到「还剩 1 个」——旧实现在失败分支
    // 直接跳过重扫，数字会停在删除前的 2 个。
    expect(
      File(p.join(support.path, 'fushi.db.corrupt-bak-1.db')).existsSync(),
      isFalse,
    );
    expect(File(stuckPath).existsSync(), isTrue);
    expect(
      find.text(t.storage_entry_database_snapshots_label(n: 1)),
      findsOneWidget,
    );
    expect(find.byType(FushiCircularProgressIndicator), findsNothing);
  });

  testWidgets('非书籍类目也能展开：明细列出磁盘子项，且不给删除按钮', (WidgetTester tester) async {
    writeFile(p.join(docs.path, 'custom_fonts', 'NotoSerif.ttf'), 4096);

    await tester.pumpWidget(wrap(view(service: service())));
    await tester.pumpAndSettle();

    // 展开前明细不在树上。
    expect(find.text('custom_fonts/NotoSerif.ttf'), findsNothing);

    await tester.ensureVisible(_rowText(t.storage_category_custom_fonts));
    await tester.pumpAndSettle();
    await tester.tap(_rowText(t.storage_category_custom_fonts));
    await tester.pumpAndSettle();

    expect(find.text('custom_fonts/NotoSerif.ttf'), findsOneWidget);
    // 通用明细接不上域内删除原语，一律只读——不得出现删除按钮。
    expect(find.byTooltip(t.dialog_delete), findsNothing);
  });

  testWidgets('视频下载类目按作品分组逐集列出，单集删除走注入的视频删除原语', (WidgetTester tester) async {
    final String dir = p.join(docs.path, 'remote_videos', 'anime_sources');
    final String ep2 = p.join(dir, 'ep2.mp4');
    final String ep3 = p.join(dir, 'ep3.mp4');
    writeFile(ep2, 3000);
    writeFile(ep3, 2000);
    final List<String> deleted = <String>[];

    await tester.pumpWidget(
      wrap(
        view(
          service: service(),
          videos: () async => <StorageVideoRef>[
            StorageVideoRef(
              id: 'uid3',
              title: 'Episode 3',
              videoPath: ep3,
              group: '作品A',
            ),
            StorageVideoRef(
              id: 'uid2',
              title: 'Episode 2',
              videoPath: ep2,
              group: '作品A',
            ),
          ],
          deleteVideo: (String uid) async {
            deleted.add(uid);
            File(uid == 'uid2' ? ep2 : ep3).deleteSync();
            return null;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(_rowText(t.storage_category_video_downloads));
    await tester.pumpAndSettle();
    await tester.tap(_rowText(t.storage_category_video_downloads));
    await tester.pumpAndSettle();

    // 组头 + 组内按集序（Episode 2 在 Episode 3 前），不再只有一行目录。
    expect(
      find.byKey(const ValueKey<String>('storage_entry_group:作品A')),
      findsOneWidget,
    );
    expect(find.text('remote_videos/anime_sources'), findsNothing);
    final double y2 = tester.getTopLeft(find.text('Episode 2')).dy;
    final double y3 = tester.getTopLeft(find.text('Episode 3')).dy;
    expect(y2, lessThan(y3));

    final Finder deleteEp2 = find.descendant(
      of: find.byKey(const ValueKey<String>('storage_entry:uid2')),
      matching: find.byTooltip(t.dialog_delete),
    );
    await tester.ensureVisible(deleteEp2);
    await tester.pumpAndSettle();
    await tester.tap(deleteEp2);
    await tester.pumpAndSettle();
    expect(
      find.text(t.storage_entry_delete_video_confirm_body),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi-confirm-popover-action')),
    );
    // 重扫走真实事件循环（见上方书籍删除用例的说明）。
    final int reports = reportsDone;
    await untilRescanned(
      tester,
      reports,
      () => deleted.isNotEmpty,
      what: 'video episode deleted and rescan finished',
    );
    expect(deleted, <String>['uid2']);
    expect(File(ep2).existsSync(), isFalse);
  });

  test('正式设置页正文只把一份原语接线交给页面（不逐个原语转发）', () {
    // 以前页面逐个原语收参，设置页手写转发时漏过 videosProvider / deleteVideo：
    // 视频明细在正式设置页里静默退回空列表。现在页面的构造参数只有扫描服务与
    // 一份 StorageUsageActions（所有者由它装配），结构上没有可漏的转发；这里钉住
    // 设置页交进去的就是真实接线。视频明细 / 删除按钮的行为由上面的用例咬住。
    final String source = File(
      'lib/src/settings/settings_schema_storage.dart',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      source,
      contains(
        'StorageUsageView( service: StorageUsageService.shared, '
        'actions: StorageUsageActions.of(c), )',
      ),
    );
    final String view = File(
      'lib/src/pages/implementations/storage_usage_view.dart',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      view,
      contains(
        'const StorageUsageView({ required this.service, '
        'required this.actions, super.key, });',
      ),
    );
  });

  testWidgets('可选模块区已移除：OCR 模型只剩占用行，没有下载/删除按钮', (WidgetTester tester) async {
    writeFile(
      p.join(
        support.path,
        EngineStorageArea.ocrModels.relativePath,
        'manga',
        'a.onnx',
      ),
      300,
    );

    await tester.pumpWidget(wrap(view(service: service())));
    await tester.pumpAndSettle();

    // 类目行还在（如实显示占用），但下载/删除入口已回归漫画 OCR 设置区。
    expect(_rowText(t.storage_category_ocr_models), findsOneWidget);
    expect(find.byTooltip(t.manga_ocr_delete), findsNothing);
    expect(find.byTooltip(t.manga_ocr_download), findsNothing);
  });

  testWidgets('Anime4K 预设是着色器类目里的一条普通明细：确认后交给它的所有者并重扫', (
    WidgetTester tester,
  ) async {
    final List<String> manifest = anime4kManifestFileNames();
    writeFile(p.join(docs.path, 'mpv_shaders', manifest[0]), 512);
    writeFile(p.join(docs.path, 'mpv_shaders', manifest[1]), 256);
    // 用户自导入的着色器：不归预设所有者，照旧只读。
    writeFile(p.join(docs.path, 'mpv_shaders', 'mine.glsl'), 128);
    final List<List<String>> deleted = <List<String>>[];

    await tester.pumpWidget(
      wrap(
        view(
          service: service(),
          deleteAnime4kPresets: (List<String> paths) async {
            deleted.add(paths);
            for (final String path in paths) {
              File(path).deleteSync();
            }
            return null;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(_rowText(t.storage_category_shaders));
    await tester.pumpAndSettle();
    await tester.tap(_rowText(t.storage_category_shaders));
    await tester.pumpAndSettle();
    expect(
      find.text(t.storage_entry_anime4k_presets_label(n: 2)),
      findsOneWidget,
    );
    expect(find.text('mpv_shaders/mine.glsl'), findsOneWidget);
    // 只有预设那一条给删除按钮。
    expect(find.byIcon(FushiIcons.delete), findsOneWidget);

    await tester.ensureVisible(find.byIcon(FushiIcons.delete));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(FushiIcons.delete));
    await tester.pumpAndSettle();
    expect(
      find.text(t.storage_entry_delete_anime4k_presets_confirm_body),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi-confirm-popover-action')),
    );
    final int reports = reportsDone;
    await untilRescanned(
      tester,
      reports,
      () => deleted.isNotEmpty,
      what: 'Anime4K presets deleted and rescan finished',
    );

    expect(deleted.single.map(p.basename).toSet(), <String>{
      manifest[0],
      manifest[1],
    });
    expect(
      File(p.join(docs.path, 'mpv_shaders', 'mine.glsl')).existsSync(),
      isTrue,
    );
    expect(
      find.text(t.storage_entry_anime4k_presets_label(n: 2)),
      findsNothing,
    );
  });

  testWidgets('无 Anime4K 预设时着色器类目没有可删的明细', (WidgetTester tester) async {
    writeFile(p.join(docs.path, 'mpv_shaders', 'mine.glsl'), 128);

    await tester.pumpWidget(wrap(view(service: service())));
    await tester.pumpAndSettle();

    await tester.ensureVisible(_rowText(t.storage_category_shaders));
    await tester.pumpAndSettle();
    await tester.tap(_rowText(t.storage_category_shaders));
    await tester.pumpAndSettle();
    expect(find.text('mpv_shaders/mine.glsl'), findsOneWidget);
    expect(find.byIcon(FushiIcons.delete), findsNothing);
  });

  testWidgets('派生类目（导出）的明细可直接删，走注入的 deleteFiles 原语；封面明细只读（BUG-5613）', (
    WidgetTester tester,
  ) async {
    // 用户报「导出的备份包在存储里没办法删」：这些缓存 / 可重新获取的类目此前每条
    // 明细都是 readOnly，UI 的删除按钮门控直接把它们全挡掉了。
    final String export = p.join(docs.path, 'fushiExport', 'deck.apkg');
    writeFile(export, 2048);
    // BUG-5613 对照组：封面有库行指着、混着手动封面，不许裸删。
    final String cover = p.join(docs.path, 'video_covers', 'a.jpg');
    writeFile(cover, 4096);
    final List<List<String>> deleted = <List<String>>[];

    await tester.pumpWidget(
      wrap(
        view(
          service: service(),
          deleteFiles: (List<String> paths) async {
            deleted.add(paths);
            for (final String path in paths) {
              File(path).deleteSync();
            }
            return null;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 总览卡改成环形图后（df6adc1）类目行落在 800×600 视口外，先滚入再点。
    await tester.ensureVisible(_rowText(t.storage_category_covers));
    await tester.pumpAndSettle();
    await tester.tap(_rowText(t.storage_category_covers));
    await tester.pumpAndSettle();
    expect(find.text('video_covers/a.jpg'), findsOneWidget);
    expect(
      find.byIcon(FushiIcons.delete),
      findsNothing,
      reason: '封面明细只读，不给删除按钮',
    );
    await tester.tap(_rowText(t.storage_category_covers));
    await tester.pumpAndSettle();

    await tester.ensureVisible(_rowText(t.storage_category_exports));
    await tester.pumpAndSettle();
    await tester.tap(_rowText(t.storage_category_exports));
    await tester.pumpAndSettle();
    expect(find.text('fushiExport/deck.apkg'), findsOneWidget);

    await tester.ensureVisible(find.byIcon(FushiIcons.delete).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(FushiIcons.delete).first);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi-confirm-popover-action')),
    );
    // 与书籍删除用例同款重扫驱动（FakeAsync 区里 async* 不启动）。
    final int reports = reportsDone;
    await untilRescanned(
      tester,
      reports,
      () => deleted.isNotEmpty,
      what: 'export detail deleted and rescan finished',
    );

    expect(deleted, <List<String>>[
      <String>[export],
    ]);
    expect(File(cover).existsSync(), isTrue);
  });

  testWidgets('一键清除全部缓存（jg3XoDVISk）：确认框列出类目与大小，只删缓存明细，不碰封面等用户数据', (
    WidgetTester tester,
  ) async {
    final String coverCache = p.join(cache.path, 'remote_cover_cache');
    final String imageCache = p.join(cache.path, 'libCachedImageData');
    writeFile(p.join(coverCache, 'c_a'), 1024);
    writeFile(p.join(imageCache, 'img'), 2048);
    // 用户数据对照组：手动封面（不是缓存，BUG-5613 起连逐条裸删都不允许）。
    final String manualCover = p.join(docs.path, 'video_covers', 'mine.jpg');
    writeFile(manualCover, 4096);
    final List<List<String>> deleted = <List<String>>[];

    await tester.pumpWidget(
      wrap(
        view(
          service: service(),
          deleteFiles: (List<String> paths) async {
            deleted.add(paths);
            for (final String path in paths) {
              Directory(path).deleteSync(recursive: true);
            }
            return null;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder row = find.byKey(
      const ValueKey<String>('storage_clear_cache'),
    );
    expect(row, findsOneWidget);
    expect(
      find.descendant(
        of: row,
        matching: find.text(t.storage_clear_cache_subtitle(size: '3.0 KB')),
      ),
      findsOneWidget,
    );

    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();

    // 确认框：总量说明 + 类目名与大小 + 逐条明细与大小。
    expect(find.text(t.storage_clear_cache_confirm_title), findsOneWidget);
    expect(
      find.text(t.storage_clear_cache_confirm_body(size: '3.0 KB')),
      findsOneWidget,
    );
    final Finder dialog = find.byType(FushiAlertDialog);
    expect(
      find.descendant(
        of: dialog,
        matching: find.text(t.storage_category_cache),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: dialog,
        matching: find.text('cache/libCachedImageData'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: dialog,
        matching: find.text('cache/remote_cover_cache'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('video_covers/mine.jpg')),
      findsNothing,
    );

    await tester.tap(
      find.widgetWithText(FilledButton, t.storage_clear_cache_confirm),
    );
    final int reports = reportsDone;
    await untilRescanned(
      tester,
      reports,
      () => deleted.length == 2,
      what: 'both caches cleared and rescan finished',
    );

    expect(
      deleted,
      unorderedEquals(<List<String>>[
        <String>[coverCache],
        <String>[imageCache],
      ]),
    );
    expect(File(manualCover).existsSync(), isTrue, reason: '用户数据不许动');
    expect(Directory(coverCache).existsSync(), isFalse);
    expect(Directory(imageCache).existsSync(), isFalse);
  });

  testWidgets('一键清缓存：没有缓存时提示为空，点了也不弹确认框', (WidgetTester tester) async {
    writeFile(p.join(docs.path, 'video_covers', 'mine.jpg'), 4096);

    await tester.pumpWidget(wrap(view(service: service())));
    await tester.pumpAndSettle();

    final Finder row = find.byKey(
      const ValueKey<String>('storage_clear_cache'),
    );
    expect(
      find.descendant(
        of: row,
        matching: find.text(t.storage_clear_cache_empty),
      ),
      findsOneWidget,
    );
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text(t.storage_clear_cache_confirm_title), findsNothing);
  });

  testWidgets('有引用的类目（自定义字体）仍然不给明细删除按钮', (WidgetTester tester) async {
    // 负向控制：字体有配置指着（BUG-183 那条链），裸删会留下指向空文件的配置。
    // 「能加的加按钮」不等于全都加——这条防的是以后有人顺手把它塞进可删清单。
    writeFile(p.join(docs.path, 'custom_fonts', 'mine.ttf'), 512);

    await tester.pumpWidget(wrap(view(service: service())));
    await tester.pumpAndSettle();

    await tester.ensureVisible(_rowText(t.storage_category_custom_fonts));
    await tester.pumpAndSettle();
    await tester.tap(_rowText(t.storage_category_custom_fonts));
    await tester.pumpAndSettle();
    expect(find.text('custom_fonts/mine.ttf'), findsOneWidget);
    expect(find.byIcon(FushiIcons.delete), findsNothing);
  });

  testWidgets('BUG-4991：互联 sync-data 拆成三块，只有旧版残留带「立即清理」，确认后调清理原语并重扫', (
    WidgetTester tester,
  ) async {
    writeFile(p.join(support.path, 'fushi.db'), 1000);
    final String syncData = p.join(
      support.path,
      EngineStorageArea.interconnectSyncData.relativePath,
    );
    Directory(syncData).createSync(recursive: true);
    bool pruned = false;
    final List<String> measuredDirs = <String>[];
    final List<String> prunedDirs = <String>[];

    await tester.pumpWidget(
      wrap(
        view(
          service: service(),
          measureSyncData: (String dir) async {
            measuredDirs.add(dir);
            return InterconnectSyncDataUsage(
              sharedBytes: 3 * 1024,
              srsBytes: 2 * 1024,
              deadFileBoxBytes: pruned ? 0 : 7 * 1024,
              deadFileBoxFolders: pruned ? 0 : 2,
              otherBytes: 0,
            );
          },
          pruneInterconnect: (String dir) async {
            prunedDirs.add(dir);
            pruned = true;
            return const <String>['BookA', 'BookB'];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(_rowText(t.storage_category_database));
    await tester.pumpAndSettle();
    await tester.tap(_rowText(t.storage_category_database));
    await tester.pumpAndSettle();

    final String legacyTitle = t.storage_entry_interconnect_legacy_label(n: 2);
    expect(
      find.text(t.storage_entry_interconnect_shared_label),
      findsOneWidget,
    );
    expect(find.text(t.storage_entry_interconnect_srs_label), findsOneWidget);
    expect(find.text(legacyTitle), findsOneWidget);
    // 不再整块一行。
    expect(find.text('support/sync-data'), findsNothing);
    expect(measuredDirs, <String>[syncData]);
    // 整个类目里只有旧版残留一个清理入口，其余（共享 / 复习同步 / 活库）只读。
    final Finder clean = find.widgetWithText(
      FushiTextButton,
      t.storage_entry_interconnect_legacy_clean_action,
    );
    expect(clean, findsOneWidget);
    expect(find.byTooltip(t.dialog_delete), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey<String>(
            'storage_entry:${InterconnectSyncDataOwner.kLegacyEntryId}',
          ),
        ),
        matching: clean,
      ),
      findsOneWidget,
    );

    await tester.ensureVisible(clean);
    await tester.pumpAndSettle();
    await tester.tap(clean);
    await tester.pumpAndSettle();
    expect(
      find.text(t.storage_entry_delete_confirm_title(name: legacyTitle)),
      findsOneWidget,
    );
    expect(
      find.text(t.storage_entry_interconnect_legacy_confirm_body),
      findsOneWidget,
    );
    // 未确认前不调清理原语。
    expect(prunedDirs, isEmpty);
    await tester.tap(
      find.widgetWithText(
        FilledButton,
        t.storage_entry_interconnect_legacy_clean_action,
      ),
    );
    final int reports = reportsDone;
    await untilRescanned(
      tester,
      reports,
      () => prunedDirs.isNotEmpty && measuredDirs.length > 1,
      what: 'legacy sync data pruned and rescanned',
    );
    await tester.pumpAndSettle();

    expect(prunedDirs, <String>[syncData]);
    // 清理后重扫：旧版残留消失，按钮随之消失，另两块仍在。
    expect(measuredDirs.length, greaterThan(1));
    expect(find.text(legacyTitle), findsNothing);
    expect(clean, findsNothing);
    expect(
      find.text(t.storage_entry_interconnect_shared_label),
      findsOneWidget,
    );
    expect(find.text(t.storage_entry_interconnect_srs_label), findsOneWidget);
  });

  testWidgets('BUG-4991：取消确认框不调清理原语', (WidgetTester tester) async {
    Directory(
      p.join(support.path, EngineStorageArea.interconnectSyncData.relativePath),
    ).createSync(recursive: true);
    int pruneCalls = 0;

    await tester.pumpWidget(
      wrap(
        view(
          service: service(),
          measureSyncData: (String _) async => const InterconnectSyncDataUsage(
            sharedBytes: 0,
            srsBytes: 0,
            deadFileBoxBytes: 4096,
            deadFileBoxFolders: 1,
            otherBytes: 0,
          ),
          pruneInterconnect: (String _) async {
            pruneCalls++;
            return const <String>[];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(_rowText(t.storage_category_database));
    await tester.pumpAndSettle();
    await tester.tap(_rowText(t.storage_category_database));
    await tester.pumpAndSettle();

    final Finder clean = find.widgetWithText(
      FushiTextButton,
      t.storage_entry_interconnect_legacy_clean_action,
    );
    await tester.ensureVisible(clean);
    await tester.pumpAndSettle();
    await tester.tap(clean);
    await tester.pumpAndSettle();
    // 点面板外面 = 取消。
    await tester.tapAt(const Offset(1, 1));
    await tester.pumpAndSettle();
    expect(pruneCalls, 0);
    expect(clean, findsOneWidget);
  });

  testWidgets('BUG-4991：互联 host 运行中「立即清理」禁用并写明原因，host 停下后按钮随之可用', (
    WidgetTester tester,
  ) async {
    Directory(
      p.join(support.path, EngineStorageArea.interconnectSyncData.relativePath),
    ).createSync(recursive: true);
    // 代替 FushiSyncServerController：同为 Listenable，起停时 notify。
    final ValueNotifier<bool> running = ValueNotifier<bool>(true);
    addTearDown(running.dispose);
    int pruneCalls = 0;

    await tester.pumpWidget(
      wrap(
        view(
          service: service(),
          measureSyncData: (String _) async => const InterconnectSyncDataUsage(
            sharedBytes: 0,
            srsBytes: 0,
            deadFileBoxBytes: 4096,
            deadFileBoxFolders: 1,
            otherBytes: 0,
          ),
          pruneInterconnect: (String _) async {
            pruneCalls++;
            return const <String>[];
          },
          hostRunning: running,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(_rowText(t.storage_category_database));
    await tester.pumpAndSettle();
    await tester.tap(_rowText(t.storage_category_database));
    await tester.pumpAndSettle();

    final Finder clean = find.widgetWithText(
      FushiTextButton,
      t.storage_entry_interconnect_legacy_clean_action,
    );
    final Finder reason = find.textContaining(
      t.storage_entry_interconnect_legacy_host_running,
    );
    expect(clean, findsOneWidget);
    expect(tester.widget<FushiTextButton>(clean).onPressed, isNull);
    expect(reason, findsOneWidget);
    await tester.ensureVisible(clean);
    await tester.pumpAndSettle();
    await tester.tap(clean, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(
      find.text(t.storage_entry_interconnect_legacy_confirm_body),
      findsNothing,
    );
    expect(pruneCalls, 0);

    // host 停下：同一行就地重建，按钮可用、原因消失。
    running.value = false;
    await tester.pumpAndSettle();
    expect(tester.widget<FushiTextButton>(clean).onPressed, isNotNull);
    expect(reason, findsNothing);

    // 又起来了：再次禁用。
    running.value = true;
    await tester.pumpAndSettle();
    expect(tester.widget<FushiTextButton>(clean).onPressed, isNull);
    expect(reason, findsOneWidget);
  });
}

/// 类目名在总览卡图例里也出现一次；行为断言（展开 / 删除）只认磁盘占用列表
/// 的类目行。
Finder _rowText(String text) => find.descendant(
  of: find.byType(AdaptiveSettingsRow),
  matching: find.text(text),
);

/// 每交回一份占用报告就回调一次 [onReport]（页面的扫描以 `report` 完成为结束）。
class _ReportCountingService extends StorageUsageService {
  _ReportCountingService({
    required this.onReport,
    super.documentsRoot,
    super.supportRoot,
    super.cacheRoots,
    super.documentsRootIsFushiOwned,
    super.isolateRunner,
  });

  final void Function() onReport;

  @override
  Future<StorageUsageReport> report({
    required StorageOwners owners,
    StorageUsageFreshness freshness = StorageUsageFreshness.remeasureUntracked,
    void Function(StorageCategoryUsage category)? onCategory,
    void Function(Object error)? onEnumerateError,
  }) async {
    final StorageUsageReport report = await super.report(
      owners: owners,
      freshness: freshness,
      onCategory: onCategory,
      onEnumerateError: onEnumerateError,
    );
    onReport();
    return report;
  }
}
