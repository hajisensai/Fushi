// 复习运行时对「别的设备删了这份复习库的配置」离开通知的提醒接线（`SrsAppRuntime._maybeShowLeaveNotices`）：
// 不在复习页不弹；在复习页弹一次；选「稍后」后同步再读到也不重弹、下次进复习页才再弹；确认后记进已读并清空
// `srsLeaveNotices`。焦点驱动：确认按钮自动持焦，Enter 确认，Esc 关掉 = 稍后。
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/srs/srs_app_runtime.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial;
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_profile_departure.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../helpers/memory_prefs.dart';
import '../helpers/pump_real_until.dart';
import '../helpers/test_platform_services.dart';
import 'srs_test_support.dart';

class _RuntimeAppModel extends AppModel {
  _RuntimeAppModel(this._db) : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  final FushiDatabase _db;

  @override
  FushiDatabase get database => _db;

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _RuntimeAppModelPrefs
            ? prefsRepo
            : _RuntimeAppModelPrefs(prefsRepo),
      );
}

class _RuntimeAppModelPrefs extends PreferencesRepository {
  _RuntimeAppModelPrefs(super.base) : super.sharing();

  @override
  String get fushiApiKey => '';
}

Future<void> _settle(WidgetTester tester, {int rounds = 8}) async {
  for (int i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

/// 等离开通知对话框弹出（只看对话框在不在，不按轮数猜）。
Future<void> _untilNoticeShown(WidgetTester tester) => pumpRealUntil(
  tester,
  () => find.text(t.srs_sync_departure_title).evaluate().isNotEmpty,
  what: '进复习页后离开通知对话框弹出',
  pumpStep: const Duration(milliseconds: 60),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  final SrsProfileDeparture notice = SrsProfileDeparture(
    dir: '01928c3e-0000-7000-8000-00000000000a',
    device: '01928c3e-1111-7000-8000-0000000000a1',
    deviceName: 'Pixel 9',
    profileName: '日语',
    at: DateTime(2026, 12, 14, 10).millisecondsSinceEpoch,
  );

  testWidgets('离开通知：不在复习页不弹；稍后不重弹、下次进复习页再弹；确认后记已读并清空', (
    WidgetTester tester,
  ) async {
    LocaleSettings.setLocale(AppLocale.en);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final Directory tmp = Directory.systemTemp.createTempSync(
      'fushi_leave_rt_',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));
    final SrsDepartureLedger ledger = SrsDepartureLedger(
      file: () async => File(p.join(tmp.path, 'srs_departures.json')),
    );
    final SrsProfileDepartures departures = SrsProfileDepartures(
      ledger: ledger,
      onNotices: (List<SrsProfileDeparture> n) => srsLeaveNotices.value = n,
    );
    final _RuntimeAppModel app = _RuntimeAppModel(db);
    final SrsAppRuntime runtime = SrsAppRuntime(
      app: app,
      prefs: () => app.prefsRepo,
      readStore: () async => null,
      readMedia: () async => null,
      engine: () => const SrsTestEngine(),
      noteDetachedLocalWrite: () {},
      noteSyncRoundChanged: () {},
      departures: departures,
    );
    homeShellTabNotifier.value = HomeTab.home;
    srsLeaveNotices.value = const <SrsProfileDeparture>[];
    addTearDown(() {
      homeShellTabNotifier.value = HomeTab.home;
      srsLeaveNotices.value = const <SrsProfileDeparture>[];
    });

    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: app.navigatorKey,
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
            textTheme: Typography.material2021().black,
            glass: FushiGlassMaterial.off,
            glassDesign: false,
          ),
          builder: (BuildContext context, Widget? child) =>
              FushiGlassScope(child: child!),
          home: const SizedBox.shrink(),
        ),
      ),
    );
    runtime.install();
    addTearDown(runtime.dispose);

    // 不在复习页：收到通知也不弹。
    srsLeaveNotices.value = <SrsProfileDeparture>[notice];
    await _settle(tester);
    expect(find.text(t.srs_sync_departure_title), findsNothing);

    // 进复习页：弹一次。选「稍后」（Esc 关掉）。
    homeShellTabNotifier.value = HomeTab.srs;
    await _untilNoticeShown(tester);
    expect(find.text(t.srs_sync_departure_title), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(find.text(t.srs_sync_departure_title), findsNothing);
    expect(srsLeaveNotices.value, hasLength(1), reason: '稍后不清通知');

    // 同步后台又读到：不当场再弹，也没记已读。
    srsLeaveNotices.value = <SrsProfileDeparture>[notice];
    await _settle(tester);
    expect(find.text(t.srs_sync_departure_title), findsNothing);
    expect(await tester.runAsync(ledger.seen), isEmpty);

    // 离开复习页再回来：再弹；Enter 确认。
    homeShellTabNotifier.value = HomeTab.home;
    await _settle(tester);
    homeShellTabNotifier.value = HomeTab.srs;
    await _untilNoticeShown(tester);
    expect(find.text(t.srs_sync_departure_title), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    // 确认后先落已读账本、再清通知，是异步的：等状态本身，不按轮数猜。
    await pumpRealUntil(
      tester,
      () =>
          srsLeaveNotices.value.isEmpty &&
          find.text(t.srs_sync_departure_title).evaluate().isEmpty,
      what: '确认后离开通知被清空、对话框关闭',
      pumpStep: const Duration(milliseconds: 60),
    );
    expect(find.text(t.srs_sync_departure_title), findsNothing);
    expect(srsLeaveNotices.value, isEmpty);
    expect(await tester.runAsync(ledger.seen), contains(notice.key));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
