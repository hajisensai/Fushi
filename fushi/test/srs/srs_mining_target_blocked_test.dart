// BUG-6357：卡落进 Fushi 复习、复习库在换代途中（要升级……）时，读制卡落点的地方不再静默：开窗入口
// （添加制卡按钮、高级制卡）不开窗、出与制卡失败同一条提示；设置页「Fushi 复习」分区出说明横幅 +「打开复习」。
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/settings/popup_header_buttons_list.dart';
import 'package:fushi/src/srs/srs_mining_target_blocked.dart';
import 'package:fushi/src/srs/srs_providers.dart'
    show
        SrsMiningChoices,
        ensureSrsMiningTargetReadable,
        miningDestinationProvider,
        srsMiningChoicesProvider;
import 'package:fushi/src/utils/misc/error_log_service.dart'
    show mineFailureOpenReview;
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_anki/fushi_anki.dart' show AnkiErrorCode, MineOutcome;
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsGenState, SrsStoreNotMigrated;
import 'package:material_ui/material_ui.dart';

const SrsStoreNotMigrated _needsMigration = SrsStoreNotMigrated(
  'not migrated',
  SrsGenState.needsMigration,
);

void main() {
  tearDown(() {
    FushiToast.debugReset();
    mineFailureOpenReview = null;
  });

  group('srsMiningTargetBlockedOutcome', () {
    test('库要升级 → 带「要升级」分类码的失败结果（与制卡失败同一套文案来源）', () {
      final MineOutcome? outcome = srsMiningTargetBlockedOutcome(
        _needsMigration,
      );
      expect(outcome?.errorCode, AnkiErrorCode.srsNeedsMigration);
    });

    test('别的错误 / 没有错误 → null（不在这里吞、也不在这里解释）', () {
      expect(srsMiningTargetBlockedOutcome(StateError('boom')), isNull);
      expect(srsMiningTargetBlockedOutcome(null), isNull);
    });
  });

  /// 在 [destination] 与 [choices] 下拿一个 [WidgetRef]，跑 [ensureSrsMiningTargetReadable]。
  Future<bool> runEnsure(
    WidgetTester tester, {
    required MiningDestination destination,
    required Future<SrsMiningChoices?> Function() choices,
  }) async {
    final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
    FushiToast.navigatorKey = navKey;
    late WidgetRef captured;
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          miningDestinationProvider.overrideWithValue(destination),
          srsMiningChoicesProvider.overrideWith((Ref ref) => choices()),
        ],
        child: MaterialApp(
          navigatorKey: navKey,
          home: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? child) {
              captured = ref;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    late bool result;
    await tester.runAsync(() async {
      result = await ensureSrsMiningTargetReadable(captured);
    });
    await tester.pump();
    return result;
  }

  testWidgets('卡落进复习、库要升级：不开窗，出制卡失败同款提示 +「打开复习」', (WidgetTester tester) async {
    int opened = 0;
    mineFailureOpenReview = () => opened++;
    final bool ok = await runEnsure(
      tester,
      destination: const ReviewDestination(),
      choices: () async => throw _needsMigration,
    );
    expect(ok, isFalse);
    final notice = FushiToast.debugMineNotices.entries.single.notice;
    expect(notice.status, MineToastStatus.failed);
    expect(notice.message, t.srs_mining_error_needs_migration);
    expect(notice.action?.label, t.srs_mining_open_review);
    notice.action!.onPressed();
    expect(opened, 1);
  });

  testWidgets('卡落进 Anki：不读复习库，直接放行', (WidgetTester tester) async {
    bool read = false;
    final bool ok = await runEnsure(
      tester,
      destination: const AnkiDestination(),
      choices: () async {
        read = true;
        throw _needsMigration;
      },
    );
    expect(ok, isTrue);
    expect(read, isFalse);
    expect(FushiToast.debugMineNotices.entries, isEmpty);
  });

  testWidgets('落点读得出来：放行、不出提示', (WidgetTester tester) async {
    final bool ok = await runEnsure(
      tester,
      destination: const ReviewDestination(),
      choices: () async => null,
    );
    expect(ok, isTrue);
    expect(FushiToast.debugMineNotices.entries, isEmpty);
  });

  testWidgets('别的错误照旧抛出（真的打不开不当成「要升级」）', (WidgetTester tester) async {
    Object? thrown;
    final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
    late WidgetRef captured;
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          miningDestinationProvider.overrideWithValue(
            const ReviewDestination(),
          ),
          srsMiningChoicesProvider.overrideWith(
            (Ref ref) async => throw StateError('broken'),
          ),
        ],
        child: MaterialApp(
          navigatorKey: navKey,
          home: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? child) {
              captured = ref;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      try {
        await ensureSrsMiningTargetReadable(captured);
      } catch (e) {
        thrown = e;
      }
    });
    expect(thrown, isA<StateError>());
  });

  group('srsMiningTargetBlockedNotice', () {
    Future<void> pumpNotice(
      WidgetTester tester,
      AsyncValue<SrsMiningChoices?> value,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) =>
                  srsMiningTargetBlockedNotice(value) ?? const SizedBox(),
            ),
          ),
        ),
      );
    }

    testWidgets('库要升级：说明 +「打开复习」，点下走同一个动作', (WidgetTester tester) async {
      int opened = 0;
      mineFailureOpenReview = () => opened++;
      await pumpNotice(
        tester,
        AsyncValue<SrsMiningChoices?>.error(_needsMigration, StackTrace.empty),
      );
      expect(find.text(t.srs_mining_error_needs_migration), findsOneWidget);
      await tester.tap(
        find.byKey(
          const ValueKey<String>('srs-mining-target-blocked-open-review'),
        ),
      );
      expect(opened, 1);
    });

    testWidgets('没装「打开复习」（弹窗 / 查词窗进程）：只说明，不出按钮', (WidgetTester tester) async {
      await pumpNotice(
        tester,
        AsyncValue<SrsMiningChoices?>.error(_needsMigration, StackTrace.empty),
      );
      expect(find.text(t.srs_mining_error_needs_migration), findsOneWidget);
      expect(
        find.byKey(
          const ValueKey<String>('srs-mining-target-blocked-open-review'),
        ),
        findsNothing,
      );
    });

    test('读得出来 / 还在读 / 别的错误：不出横幅', () {
      expect(
        srsMiningTargetBlockedNotice(
          const AsyncValue<SrsMiningChoices?>.data(null),
        ),
        isNull,
      );
      expect(
        srsMiningTargetBlockedNotice(
          const AsyncValue<SrsMiningChoices?>.loading(),
        ),
        isNull,
      );
      expect(
        srsMiningTargetBlockedNotice(
          AsyncValue<SrsMiningChoices?>.error(
            StateError('x'),
            StackTrace.empty,
          ),
        ),
        isNull,
      );
    });
  });

  testWidgets('「添加制卡按钮」：落点读不出来（已提示过原因）时不开编辑器', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    int asked = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PopupHeaderButtonsList(
              prefs: prefs,
              onChanged: () {},
              loadSchemeTarget: () async {
                asked++;
                return null;
              },
            ),
          ),
        ),
      ),
    );
    final Finder add = find.byKey(
      const ValueKey<String>('popup-header-button-add-scheme'),
    );
    await tester.ensureVisible(add);
    await tester.pumpAndSettle();
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(asked, 1);
    expect(find.byType(Dialog), findsNothing);
    expect(prefs.popupHeaderButtons.schemes, isEmpty);
  });
}
