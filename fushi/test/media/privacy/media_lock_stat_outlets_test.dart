import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/privacy/visible_stat_facts.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_settings_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/platform/widget_snapshot.dart';
import 'package:fushi/src/platform/widget_snapshot_source.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/second_screen/companion/companion_main_services.dart';
import 'package:fushi/src/second_screen/companion/companion_protocol.dart';
import 'package:fushi/src/stats/study_diag_export.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi_engine/stats/stat_facts.dart';

import '../../helpers/book_stream_overrides.dart';
import '../../helpers/test_platform_services.dart';

/// 统计页以外的统计出口（控制通道 / 伴屏 / 桌面小组件 / 诊断导出）与上锁作品（BUG-6381）：
/// 标题与数值都不含上锁作品，锁定 / 解锁当场生效；目标分子按全量算。
class _ContainerRef implements WidgetRef {
  _ContainerRef(this.container);

  final ProviderContainer container;

  @override
  T read<T>(ProviderListenable<T> provider) => container.read(provider);

  @override
  ProviderSubscription<T> listenManual<T>(
    ProviderListenable<T> provider,
    void Function(T? previous, T next) listener, {
    void Function(Object error, StackTrace stackTrace)? onError,
    bool fireImmediately = false,
  }) => container.listen<T>(
    provider,
    listener,
    onError: onError,
    fireImmediately: fireImmediately,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试 ref 不支持 ${invocation.memberName}');
}

class _RecordingPublisher implements WidgetSnapshotPublisher {
  final List<Map<String, Object?>> published = <Map<String, Object?>>[];

  @override
  bool get platformSupported => true;

  @override
  Future<void> publish(Map<String, Object?> snapshot) async =>
      published.add(snapshot);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

const int _openMs = 120000;
const int _lockedMs = 360000;

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel pathProvider = MethodChannel(
    'plugins.flutter.io/path_provider',
  );
  late FushiDatabase db;
  late PreferencesRepository prefs;
  late AppModel appModel;
  late ProviderContainer container;
  late Directory tempDir;

  Future<void> seedBook(String key, String title, int ms, int chars) async {
    final DateTime now = DateTime.now();
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: key,
        title: title,
        epubPath: '/tmp/$key.epub',
        extractDir: rootRegistry.toStored('/tmp/$key'),
        chapterCount: 1,
        chaptersJson: '["c"]',
        importedAt: 0,
      ),
    );
    await db.upsertStudySegment(
      StudySegmentsCompanion.insert(
        uid: 'seg-$key',
        deviceId: 'd',
        mediaKind: kActivityMediaBook,
        mediaKey: key,
        title: title,
        startAt: now.millisecondsSinceEpoch - ms,
        endAt: now.millisecondsSinceEpoch,
        dateKey: await db.resolveActiveStatDateKey(now),
        hour: now.hour,
        durationMs: Value<int>(ms),
        chars: Value<int>(chars),
        updatedAt: 1,
        profileId: Value<int>(await db.resolveActiveProfileId()),
      ),
    );
  }

  setUp(() async {
    MediaLockSession.instance.resetForTest();
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    tempDir = Directory.systemTemp.createTempSync('fushi_lock_outlets_');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      pathProvider,
      (MethodCall call) async => tempDir.path,
    );
    AppPaths.debugDataRootReader = () async => null;
    appModel = AppModel(testPlatformServices())
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: tempDir)
      ..wireDatabaseForTesting(db);
    container = ProviderContainer(
      overrides: <Override>[
        appProvider.overrideWith((Ref ref) => appModel),
        platformServicesProvider.overrideWithValue(appModel.platformServices),
        // 书架那几路是 drift 流，裸容器里没有常驻订阅者就读不完；这里只测统计块。
        completedEpubBookKeysOneShotOverride(),
        fushiBooksProvider.overrideWith((ref, language) async => <MediaItem>[]),
        bookLastReadAtProvider.overrideWith((ref) async => <String, int>{}),
        epubBookUidByKeyProvider.overrideWith(
          (ref) async => <String, String>{},
        ),
      ],
    );
    await container.read(profileRepositoryProvider).ensureDefaultProfile();
    await prefs.setSrsMiningTarget(SrsMiningTarget.anki);
    await seedBook('bk-open', 'Open Book', _openMs, 200);
    await seedBook('bk-locked', 'Locked Book', _lockedMs, 600);
  });

  tearDown(() async {
    MediaLockSession.instance.resetForTest();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(pathProvider, null);
    AppPaths.debugDataRootReader = null;
    container.dispose();
    await db.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> lock() => db.setMediaLocked(TagHostKind.epub, 'bk-locked', true);

  test('默认入口：没有上锁返回共享缓存里的原对象；上锁只换过滤结果，不让事实面重算', () async {
    final StatFacts raw = await loadRawStatFacts(
      db,
      use: StatRawUse.studyGoals,
    );
    expect(await loadVisibleStatFacts(db), same(raw));

    await lock();
    final StatFacts visible = await loadVisibleStatFacts(db);
    expect(visible.sessions.map((s) => s.title), <String>['Open Book']);
    expect(await loadVisibleStatFacts(db), same(visible));
    // 与统计无关的写入、解锁再上锁：事实面与过滤结果都还是同一份。
    await db.setPref('unrelated_key', '1');
    MediaLockSession.instance.unlock();
    expect(await loadVisibleStatFacts(db), same(raw));
    MediaLockSession.instance.relock();
    expect(await loadVisibleStatFacts(db), same(visible));

    expect(
      (await loadVisibleStatRecency(db, kActivityMediaBook)).byKey.keys,
      <String>['bk-open'],
    );
    // 改了上锁标记：按新内容重滤。
    await db.setMediaLocked(TagHostKind.epub, 'bk-open', true);
    expect((await loadVisibleStatFacts(db)).sessions, isEmpty);
    expect(await loadRawStatFacts(db, use: StatRawUse.studyGoals), same(raw));
  });

  test('控制通道 stats / stats/sessions：上锁作品的标题与数值不出现，字段形状不变', () async {
    final List<CtlRoute> routes = buildSettingsCtlRoutes(
      OpContext(ref: _ContainerRef(container)),
    );
    Future<Map<String, Object?>> get(String path) async {
      final CtlRoute route = routes.singleWhere(
        (CtlRoute r) => r.method == 'GET' && r.pattern == path,
      );
      return (await route.invoke(CtlCall(method: 'GET', path: path)))!
          as Map<String, Object?>;
    }

    Object? shape(Object? v) => switch (v) {
      final Map<String, Object?> m => <String, Object?>{
        for (final MapEntry<String, Object?> e in m.entries)
          e.key: shape(e.value),
      },
      final List<Object?> l => l.isEmpty ? null : shape(l.first),
      _ => v.runtimeType,
    };

    final Map<String, Object?> before = await get('/api/admin/stats');
    final Map<String, Object?> sessionsBefore = await get(
      '/api/admin/stats/sessions',
    );
    expect(jsonEncode(before), contains('Locked Book'));

    await lock();
    final Map<String, Object?> stats = await get('/api/admin/stats');
    final Map<String, Object?> sessions = await get(
      '/api/admin/stats/sessions',
    );
    expect(jsonEncode(stats), isNot(contains('ocked')));
    expect(jsonEncode(sessions), isNot(contains('ocked')));
    final Map<String, Object?> totals =
        stats['totals']! as Map<String, Object?>;
    expect(totals.values, contains(200));
    expect(totals.values, isNot(contains(800)));
    expect(sessions['total'], 1);
    expect(shape(stats), shape(before));
    expect(shape(sessions), shape(sessionsBefore));

    MediaLockSession.instance.unlock();
    expect(await get('/api/admin/stats'), before);
  });

  test('诊断导出的会话快照不含上锁作品', () async {
    await lock();
    final String text = await buildStudyDiagExport(
      db,
      appVersion: '1',
      readingIdleTimeoutMinutes: 10,
      statDayResetHour: 0,
    );
    expect(text, contains('Open Book'));
    expect(text, isNot(contains('Locked Book')));
  });

  test('伴屏「今日」：时长不含上锁作品，解锁后恢复', () async {
    final FutureProvider<CompanionDailySummary> summary =
        FutureProvider<CompanionDailySummary>(collectCompanionDailySummary);
    Future<int> readingMs() async {
      container.invalidate(summary);
      return (await container.read(summary.future)).readingMs;
    }

    expect(await readingMs(), _openMs + _lockedMs);
    await lock();
    expect(await readingMs(), _openMs);
    MediaLockSession.instance.unlock();
    expect(await readingMs(), _openMs + _lockedMs);
  });

  test('桌面小组件：锁定 / 解锁当场重出快照；今日不含上锁作品，目标按全量', () async {
    await prefs.setStudyGoals(<StudyGoal>[
      StudyGoal(
        id: 'c',
        metric: StudyGoalId.chars,
        period: StudyGoalPeriod.daily,
        target: 1000,
      ),
    ]);
    final _RecordingPublisher publisher = _RecordingPublisher();
    final WidgetSnapshotSource source = WidgetSnapshotSource(
      ref: _ContainerRef(container),
      isActive: () => true,
      publisher: publisher,
      // 去抖不会到点：能等到的重出只可能来自锁定 / 解锁的即时通路。
      debounce: const Duration(hours: 1),
    );
    addTearDown(source.dispose);
    // 下载块 / 播放块的轻量重发也会发布，按内容等，不数第几份。
    Future<Map<String, Object?>> untilTotal(int ms) async {
      final Stopwatch waited = Stopwatch()..start();
      while (true) {
        final Map<String, Object?>? today =
            publisher.published.lastOrNull?['today'] as Map<String, Object?>?;
        if (today != null && today['totalMs'] == ms) return today;
        if (waited.elapsed > const Duration(seconds: 20)) {
          fail('没有发布今日 $ms ms 的快照，最后一份：$today');
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    source.start();
    expect((await untilTotal(_openMs + _lockedMs))['goal'], closeTo(0.8, 1e-9));

    await lock();
    expect((await untilTotal(_openMs))['goal'], closeTo(0.8, 1e-9));

    MediaLockSession.instance.unlock();
    await untilTotal(_openMs + _lockedMs);
  });
}
