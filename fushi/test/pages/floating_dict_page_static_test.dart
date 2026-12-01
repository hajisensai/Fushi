import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/floating_dict_page.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';

import '../helpers/memory_prefs.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import '../helpers/test_platform_services.dart';

void main() {
  test('floating dictionary page compiles with shared popup chrome', () {
    expect(
      const FloatingDictPage(channel: MethodChannel('fushi.test/floating')),
      isA<FloatingDictPage>(),
    );
  });

  testWidgets('floating dictionary page uses shared overlay popup shell', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          memoryHostAppOverride(await openMemoryHost(tester: tester)),
        ],
        child: const MaterialApp(
          home: FloatingDictPage(channel: MethodChannel('fushi.test/floating')),
        ),
      ),
    );

    expect(find.byType(FushiOverlayScaffold), findsOneWidget);
    expect(find.byType(FushiPopupSurface), findsOneWidget);
    expect(find.byType(FushiCompactSearchRow), findsOneWidget);
  });
}
