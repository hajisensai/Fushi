// tests-for-changes: fushi/lib/src/settings/settings_schema_appearance.dart
// tests-for-changes: fushi/lib/src/settings/settings_destination.dart
// tests-for-changes: fushi/lib/src/settings/settings_kit.dart
// tests-for-changes: fushi/lib/src/utils/components/settings_shared.dart
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart' show CtlBodyPage;
import 'package:fushi/src/ops/settings_index.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_kit.dart'
    show SettingsResetSpec, settingsResetSpecFor;
import 'package:fushi/src/settings/settings_schema_appearance.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';

/// 「界面大小」设置层：范围随视口封顶、持久 300% 在手机上写不超上限、出厂默认是
/// 种子值（全新安装不显示「已修改」）、同一偏好只有一个设置项且带加减按钮。
const String _id = 'appearance.app_ui_scale';
const Size _phone = Size(360, 800);

SettingsSliderItem _item() {
  for (final SettingsSection section in buildAppearanceDestination().sections) {
    for (final SettingsItem item in section.items) {
      if (item.id == _id) return item as SettingsSliderItem;
    }
  }
  throw StateError('missing $_id');
}

class _Fixture {
  _Fixture(this.settingsContext, this.theme);

  final SettingsContext settingsContext;
  final ThemeNotifier theme;
}

Future<_Fixture> _pump(WidgetTester tester) async {
  final FushiDatabase db = FushiDatabase.forTesting(
    DatabaseConnection(NativeDatabase.memory()),
  );
  addTearDown(db.close);
  await tester.runAsync(db.prefsCore.load);
  final ThemeNotifier theme = ThemeNotifier(db, () => const TextTheme());
  addTearDown(theme.dispose);
  final AppModel model = AppModel(testPlatformServices())
    ..themeNotifier = theme;
  late SettingsContext ctx;
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[appProvider.overrideWith((Ref ref) => model)],
      child: MaterialApp(
        home: Consumer(
          builder: (BuildContext context, WidgetRef ref, Widget? _) {
            ctx = SettingsContext(
              context: context,
              ref: ref,
              readerSource: ReaderFushiSource.instance,
              refresh: () {},
            );
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  // 首启：按手机视口种子（落盘异步，放 runAsync 里等完）。
  await tester.runAsync(() async {
    theme.resolveAppUiScaleForViewport(
      viewport: _phone,
      platform: TargetPlatform.android,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
  return _Fixture(ctx, theme);
}

void main() {
  testWidgets('手机视口：范围上限 150%、12 档；写 300% 被夹到上限，持久值不超过它', (
    WidgetTester tester,
  ) async {
    final _Fixture f = await _pump(tester);
    final SettingsSliderItem item = _item();

    final SettingsSliderBounds bounds = item.resolveBounds(f.settingsContext);
    expect(bounds.max, 1.5);
    expect(bounds.divisions, 12);

    await tester.runAsync(() async {
      await item.onChanged(f.settingsContext, 3.0);
    });
    expect(f.theme.customAppUiScale, lessThanOrEqualTo(1.5));
    expect(f.theme.appUiScale, lessThanOrEqualTo(1.5));
  });

  testWidgets('设置索引里界面大小只有一个可写项，上限与滑条同口径', (WidgetTester tester) async {
    final _Fixture f = await _pump(tester);
    final Map<String, SettingsIndexEntry> index = buildSettingsIndex(
      f.settingsContext,
      destinations: <SettingsDestination>[buildAppearanceDestination()],
      bodyPages: const <CtlBodyPage>[],
    );
    expect(index.keys.where((String k) => k.contains('app_ui_scale')), <String>[
      _id,
    ]);
    expect(_item().stepButtons, isTrue, reason: '加减按钮在同一行，不另立设置项');
  });

  testWidgets('全新种子后不显示已修改；改到 100% 才算修改，恢复默认回到种子值', (
    WidgetTester tester,
  ) async {
    final _Fixture f = await _pump(tester);
    final SettingsSliderItem item = _item();

    SettingsResetSpec? spec = settingsResetSpecFor(item, f.settingsContext);
    expect(spec, isNotNull);
    expect(spec!.modified, isFalse, reason: '什么都没动，出厂种子值不是「已修改」');

    final double seeded = f.theme.appUiScale;
    expect(seeded, isNot(1.0), reason: '手机视口的种子值不是 100%，才能区分写死 1.0 的旧默认');
    await tester.runAsync(() async {
      await item.onChanged(f.settingsContext, 1.0);
    });
    spec = settingsResetSpecFor(item, f.settingsContext)!;
    expect(spec.modified, isTrue);

    await tester.runAsync(spec.reset);
    expect(f.theme.appUiScale, closeTo(seeded, 0.051));
    expect(settingsResetSpecFor(item, f.settingsContext)!.modified, isFalse);
  });

  testWidgets('持久 300% 的手机上：滑条行带加减按钮，到上限时「＋」置灰、「−」可调回', (
    WidgetTester tester,
  ) async {
    final List<double> committed = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AdaptiveSettingsSliderRow(
            title: 'UI size',
            value: 1.5,
            min: 0.3,
            max: 1.5,
            divisions: 12,
            step: 0.1,
            stepButtons: true,
            onChanged: (double v) {},
            onChangeEnd: committed.add,
          ),
        ),
      ),
    );
    final Finder minus = find.byTooltip('Decrease UI size');
    final Finder plus = find.byTooltip('Increase UI size');
    expect(minus, findsOneWidget);
    expect(plus, findsOneWidget);

    await tester.tap(plus);
    await tester.pump();
    expect(committed, isEmpty, reason: '已在上限，加号不生效');

    await tester.tap(minus);
    await tester.pump();
    expect(committed, hasLength(1));
    expect(committed.single, closeTo(1.4, 1e-9));
  });
}
