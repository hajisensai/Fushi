// 同步对端删掉了使用这份复习库的配置（反馈 qnvdPQBWoF）：留下的设备弹一次提醒——哪台设备、哪份配置、
// 什么时候；确认 = true（之后不再提醒），稍后 = false。MD3 与 Apple 玻璃两套都要排得出来。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/srs/srs_sync_settings.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial;
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_engine/srs/srs_profile_departure.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  ThemeData theme({required bool glass}) => buildFushiThemeData(
    scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
    textTheme: Typography.material2021().black,
    glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
    glassDesign: glass,
  );

  final int at = DateTime(2026, 12, 14, 9, 5).millisecondsSinceEpoch;
  final SrsProfileDeparture named = SrsProfileDeparture(
    dir: 'dir-a',
    device: 'device-a',
    deviceName: 'Pixel 9 Pro XL',
    profileName: '日语',
    at: at,
  );
  final SrsProfileDeparture anonymous = SrsProfileDeparture(
    dir: 'dir-a',
    device: 'device-b',
    deviceName: '',
    profileName: '',
    at: at,
  );

  Future<Future<bool>> open(WidgetTester tester, {required bool glass}) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext opener;
    await tester.pumpWidget(
      MaterialApp(
        theme: theme(glass: glass),
        builder: (BuildContext context, Widget? child) =>
            FushiGlassScope(child: child!),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              opener = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    final Future<bool> result = showSrsLeaveNoticeDialog(
      opener,
      <SrsProfileDeparture>[named, anonymous],
    );
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    return result;
  }

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  test('副标题：配置名（有才显示）+ 删除时刻', () {
    expect(
      srsLeaveNoticeSubtitle(named),
      '${t.srs_sync_departure_profile(name: '日语')} · '
      '${t.srs_sync_departure_deleted_at(date: '2026-12-14 09:05')}',
    );
    expect(
      srsLeaveNoticeSubtitle(anonymous),
      t.srs_sync_departure_deleted_at(date: '2026-12-14 09:05'),
    );
  });

  for (final bool glass in <bool>[false, true]) {
    final String design = glass ? 'Apple 玻璃' : 'MD3';
    testWidgets('$design：列出离开的设备并说明本机数据没动；确认返回 true', (
      WidgetTester tester,
    ) async {
      final Future<bool> result = await open(tester, glass: glass);
      expect(tester.takeException(), isNull);
      expect(find.text(t.srs_sync_departure_title), findsOneWidget);
      expect(find.text(t.srs_sync_departure_body), findsOneWidget);
      expect(find.text('Pixel 9 Pro XL'), findsOneWidget);
      expect(find.text(t.srs_sync_departure_unknown_device), findsOneWidget);
      final Finder row = find.byKey(
        ValueKey<String>('srs-leave-notice-${named.key}'),
      );
      expect(tester.getSize(row).width, greaterThan(200));
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-leave-notice-acknowledge')),
      );
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(await result, isTrue);
    });

    testWidgets('$design：稍后返回 false', (WidgetTester tester) async {
      final Future<bool> result = await open(tester, glass: glass);
      await tester.tap(find.text(t.srs_sync_profile_conflict_later));
      await settle(tester);
      expect(await result, isFalse);
    });
  }
}
