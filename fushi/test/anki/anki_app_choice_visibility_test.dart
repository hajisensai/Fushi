// 「Anki 应用」行（制卡设置 › Anki 分组第一行）：只在 Android、走 AnkiDroid、且这台
// 设备上确有得选（装了两份以上，或指定的那份不在了）时出现；目标为 Fushi 复习时隐藏。
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/anki_view_model.dart'
    show ankiDroidAppsProvider, ankiDroidAppsSnapshotProvider;
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/anki_settings_page.dart'
    show AnkiSectionRow;
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/platform/platform_providers.dart'
    show platformServicesProvider;
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema_card_creation.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

class _TargetAppModel extends AppModel {
  _TargetAppModel() : super(testPlatformServices()) {
    wireMemoryHost(this, _testHost);
  }

  SrsMiningTarget _target = SrsMiningTarget.anki;

  @override
  ModuleVisibility get moduleVisibility =>
      ModuleVisibility(<ModuleId>{ModuleId.srs});

  @override
  SrsMiningTarget get srsMiningTarget => _target;

  // 设置显隐只读 miningDestination（它自己读偏好）；这里用测试可控的目标喂同一个解析器。
  @override
  MiningDestination get miningDestination => resolveMiningDestination(
    MiningInputs(
      srsModuleEnabled: true,
      target: _target,
      forwardToPairedHost: false,
    ),
  );

  void switchTo(SrsMiningTarget target) {
    _target = target;
    notifyListeners();
  }
}

late MemoryHost _testHost;

const AnkiDroidApp _droid = AnkiDroidApp(
  packageName: 'com.ichi2.anki',
  label: 'AnkiDroid',
  granted: true,
);
const AnkiDroidApp _kuma3 = AnkiDroidApp(
  packageName: 'io.github.pedrubik2000.kuma3',
  label: 'kuma3 Anki',
  granted: false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async => _testHost = await openMemoryHost());
  tearDown(() => debugHostPlatformOverride = null);

  late SettingsDestination dest;
  setUpAll(() => dest = buildCardCreationDestination());

  SettingsBodySearchEntry appEntry() => dest.bodySearchEntries.singleWhere(
    (SettingsBodySearchEntry e) => e.id == 'card_creation.anki.app',
  );

  Future<(SettingsContext Function(), _TargetAppModel)> pumpWith(
    WidgetTester tester,
    AnkiDroidApps apps,
  ) async {
    final _TargetAppModel app = _TargetAppModel();
    late SettingsContext ctx;
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appProvider.overrideWith((Ref ref) => app),
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          ankiDroidAppsProvider.overrideWith((Ref ref) async => apps),
        ],
        child: Consumer(
          builder: (BuildContext context, WidgetRef ref, Widget? _) {
            ref.watch(appProvider);
            // 与设置页一样在 build 里订阅：native 快照到了宿主重建，行随之出现。
            ref.watch(ankiDroidAppsSnapshotProvider);
            ctx = SettingsContext(
              context: context,
              ref: ref,
              readerSource: ReaderFushiSource.instance,
              refresh: () {},
            );
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pump();
    return (() => ctx, app);
  }

  testWidgets('Android 上装了 AnkiDroid 与 kuma3：出现在 Anki 分组第一行；切到复习隐藏', (
    WidgetTester tester,
  ) async {
    debugHostPlatformOverride = HostPlatform.android;
    final (
      SettingsContext Function() ctx,
      _TargetAppModel app,
    ) = await pumpWith(
      tester,
      const AnkiDroidApps(
        apps: <AnkiDroidApp>[_droid, _kuma3],
        activePackage: 'com.ichi2.anki',
      ),
    );
    expect(appEntry().isVisible(ctx()), isTrue);
    expect(ankiSectionRowsFor(ctx()).first, AnkiSectionRow.app);

    app.switchTo(SrsMiningTarget.srs);
    await tester.pump();
    expect(appEntry().isVisible(ctx()), isFalse);
    expect(ankiSectionRowsFor(ctx()), isNot(contains(AnkiSectionRow.app)));
  });

  testWidgets('只装一份：没得选，不出现', (WidgetTester tester) async {
    debugHostPlatformOverride = HostPlatform.android;
    final (SettingsContext Function() ctx, _) = await pumpWith(
      tester,
      const AnkiDroidApps(
        apps: <AnkiDroidApp>[_droid],
        activePackage: 'com.ichi2.anki',
      ),
    );
    expect(appEntry().isVisible(ctx()), isFalse);
    expect(ankiSectionRowsFor(ctx()), isNot(contains(AnkiSectionRow.app)));
  });

  testWidgets('指定的 kuma3 被卸载：只剩一份也出现，让用户看到回退', (WidgetTester tester) async {
    debugHostPlatformOverride = HostPlatform.android;
    final (SettingsContext Function() ctx, _) = await pumpWith(
      tester,
      const AnkiDroidApps(
        apps: <AnkiDroidApp>[_droid],
        preferredPackage: 'io.github.pedrubik2000.kuma3',
        activePackage: 'com.ichi2.anki',
      ),
    );
    expect(appEntry().isVisible(ctx()), isTrue);
    expect(ankiSectionRowsFor(ctx()).first, AnkiSectionRow.app);
  });

  testWidgets('非 Android：没有 AnkiDroid，不出现', (WidgetTester tester) async {
    debugHostPlatformOverride = HostPlatform.windows;
    final (SettingsContext Function() ctx, _) = await pumpWith(
      tester,
      const AnkiDroidApps(
        apps: <AnkiDroidApp>[_droid, _kuma3],
        activePackage: 'com.ichi2.anki',
      ),
    );
    expect(appEntry().isVisible(ctx()), isFalse);
    expect(ankiSectionRowsFor(ctx()), isNot(contains(AnkiSectionRow.app)));
  });
}
