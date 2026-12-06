// 来源行菜单的 mutation（移除 / 重命名 / 隐私 / 保留为我的来源）只随**这一行自己**
// 的工作置灰：一个来源长扫描时，别的来源照样能移除（用户把番剧从 NAS 搬到本地后，
// 本地来源扫 800 多个文件期间想删掉已经空了的 NAS 来源，菜单全灰点不动）。会碰到
// 本来源数据的跨来源工作（owner 视频来源扫描会对账它自动登记的音乐来源）仍拦，且
// 置灰时菜单项下一行写明原因。Material 与 Apple 两套各跑一遍。
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/source_library/source_auto_scan.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/media_sources_view.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

void main() {
  late FushiDatabase db;

  setUp(() {
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(
        setup: (rawDb) => rawDb.execute('PRAGMA foreign_keys = ON'),
      ),
    );
  });

  tearDown(() => db.close());

  Future<int> insertSource(
    String label,
    String mediaKind,
    String rootPath, {
    int? autoOwner,
  }) => db.insertMediaSource(
    MediaSourcesCompanion.insert(
      label: label,
      mediaKind: mediaKind,
      rootPath: rootPath,
      createdAt: 1,
      autoOwnerSourceId: Value<int?>(autoOwner),
    ),
  );

  Future<void> pumpView(WidgetTester tester, SourceLibraryKind kind) async {
    // 菜单项多（视频行有 7 项），默认 800x600 的测试画布放不下整张弹出菜单。
    tester.view.physicalSize = const Size(420, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // 移除来源会顺带修正「默认下载来源」偏好（BUG-2755），所以装配真实偏好仓库。
    final PreferencesRepository prefs = await openMemoryPrefs(
      tester: tester,
      db: db,
    );
    final AppModel appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(
        prefsRepo: prefs,
        databaseDirectory: Directory.systemTemp,
      );
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
        child: MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(420, 1200)),
            child: Scaffold(
              body: SingleChildScrollView(child: MediaSourcesView(kind: kind)),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }

  /// 扫描期间行底进度条是无限动画，pumpAndSettle 永远不会停：一律有界 pump。
  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 1));
  }

  /// 在全局扫描占用表里占住 [sourceId]；返回的函数放掉它并等锁真正释放。
  ///
  /// 全局占用表跨用例共享、每个用例的库 id 又都从 1 起：用例结束前必须在用例体里
  /// 调它（锁在 fake async zone 里释放，tearDown 里等不到），否则下一个用例的同号
  /// 来源会一直显示在扫。
  Future<void> Function() holdScan(int sourceId) {
    final Completer<void> hold = Completer<void>();
    final Future<void> scan = sourceScanActivity.run(
      sourceId,
      () => hold.future,
    );
    addTearDown(() {
      if (!hold.isCompleted) hold.complete();
    });
    return () async {
      hold.complete();
      await scan;
    };
  }

  PopupMenuItem<Object?> menuItem(WidgetTester tester, String key) =>
      tester.widget(find.byKey(ValueKey<String>(key)));

  Future<void> openMenu(WidgetTester tester, int sourceId) async {
    await tester.tap(
      find.byKey(ValueKey<String>('media_source_menu_$sourceId')),
    );
    await settle(tester);
  }

  Future<void> closeMenu(WidgetTester tester) async {
    await tester.tapAt(Offset.zero);
    await settle(tester);
  }

  final TargetPlatformVariant platforms = TargetPlatformVariant(
    <TargetPlatform>{TargetPlatform.android, TargetPlatform.iOS},
  );

  testWidgets('another source scanning does not block removing this one; '
      'the scanning source itself stays blocked with a reason', (
    WidgetTester tester,
  ) async {
    final int scanningLocal = await insertSource('Local', 'video', 'D:/视频');
    final int emptyNas = await insertSource('NAS', 'video', 'V:/');
    await pumpView(tester, SourceLibraryKind.video);
    final Future<void> Function() release = holdScan(scanningLocal);
    await settle(tester);

    // 在扫的那一行：移除 / 重命名置灰，下一行写原因；自动扫描开关仍可用。
    await openMenu(tester, scanningLocal);
    expect(
      menuItem(tester, 'media_source_remove_$scanningLocal').enabled,
      isFalse,
      reason: '本来源扫描中不许移除',
    );
    expect(
      menuItem(tester, 'media_source_rename_$scanningLocal').enabled,
      isFalse,
    );
    expect(
      find.byKey(
        ValueKey<String>(
          'media_source_remove_${scanningLocal}_disabled_reason',
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.text(t.media_source_action_blocked_scanning),
      findsWidgets,
      reason: '置灰要说原因，别让用户以为按钮坏了',
    );
    expect(
      menuItem(tester, 'media_source_auto_scan_$scanningLocal').enabled,
      isTrue,
    );
    await closeMenu(tester);

    // 另一行：移除 / 重命名 / 隐私都可点，没有原因小字。
    await openMenu(tester, emptyNas);
    expect(
      menuItem(tester, 'media_source_remove_$emptyNas').enabled,
      isTrue,
      reason: '别的来源在扫不该挡住移除本来源',
    );
    expect(menuItem(tester, 'media_source_rename_$emptyNas').enabled, isTrue);
    expect(menuItem(tester, 'media_source_privacy_$emptyNas').enabled, isTrue);
    expect(
      find.byKey(
        ValueKey<String>('media_source_remove_${emptyNas}_disabled_reason'),
      ),
      findsNothing,
    );

    // 真的能删掉：确认框 → 确认 → 来源消失，在扫的来源不受影响。
    await tester.tap(
      find.byKey(ValueKey<String>('media_source_remove_$emptyNas')),
    );
    await settle(tester);
    expect(find.text(t.media_source_remove_keeps_media), findsOneWidget);
    await tester.tap(find.text(t.media_source_remove).last);
    await settle(tester);
    await settle(tester);

    expect(
      await tester.runAsync(() => db.getMediaSourceById(emptyNas)),
      isNull,
    );
    expect(
      await tester.runAsync(() => db.getMediaSourceById(scanningLocal)),
      isNotNull,
    );
    expect(sourceScanActivity.isScanning(scanningLocal), isTrue);
    expect(sourceScanActivity.isScanning(emptyNas), isFalse);
    expect(
      find.byKey(ValueKey<String>('media_source_menu_$emptyNas')),
      findsNothing,
    );

    await release();
    expect(sourceScanActivity.isIdle, isTrue);
    await settle(tester);
    await tester.pumpAndSettle();
  }, variant: platforms);

  testWidgets('an auto-added music source is blocked while its owner video '
      'source scans; an unrelated music source is not', (
    WidgetTester tester,
  ) async {
    final int video = await insertSource('Anime', 'video', 'D:/Anime');
    final int auto = await insertSource(
      'Drama',
      'music',
      'D:/Anime/Drama',
      autoOwner: video,
    );
    final int manual = await insertSource('Songs', 'music', 'D:/Songs');
    await pumpView(tester, SourceLibraryKind.music);
    final Future<void> Function() release = holdScan(video);
    await settle(tester);

    await openMenu(tester, auto);
    expect(
      menuItem(tester, 'media_source_remove_$auto').enabled,
      isFalse,
      reason: 'owner 视频来源扫描会对账它自动登记的音乐来源',
    );
    expect(menuItem(tester, 'media_source_keep_as_own_$auto').enabled, isFalse);
    expect(
      find.text(t.media_source_action_blocked_owner_scanning),
      findsWidgets,
    );
    await closeMenu(tester);

    await openMenu(tester, manual);
    expect(menuItem(tester, 'media_source_remove_$manual').enabled, isTrue);
    await closeMenu(tester);

    await release();
    expect(sourceScanActivity.isIdle, isTrue);
    await settle(tester);
    await tester.pumpAndSettle();
  }, variant: platforms);

  testWidgets('removing a video source whose auto-added music source is '
      'scanning is refused before the dialog', (WidgetTester tester) async {
    final int video = await insertSource('Anime', 'video', 'D:/Anime');
    final int auto = await insertSource(
      'Drama',
      'music',
      'D:/Anime/Drama',
      autoOwner: video,
    );
    await pumpView(tester, SourceLibraryKind.video);
    final Future<void> Function() release = holdScan(auto);
    await settle(tester);

    await openMenu(tester, video);
    await tester.tap(
      find.byKey(ValueKey<String>('media_source_remove_$video')),
    );
    await settle(tester);
    await settle(tester);

    expect(
      find.text(t.media_source_remove_keeps_media),
      findsNothing,
      reason: '名下自动音乐来源在扫，移除视频来源会把它一并撤掉，先拦',
    );
    expect(
      await tester.runAsync(() => db.getMediaSourceById(video)),
      isNotNull,
    );
    expect(await tester.runAsync(() => db.getMediaSourceById(auto)), isNotNull);

    await release();
    expect(sourceScanActivity.isIdle, isTrue);
    await settle(tester);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  }, variant: platforms);
}
