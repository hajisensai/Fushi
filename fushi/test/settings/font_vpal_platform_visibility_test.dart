import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';

/// BUG-6503：Linux 竖排只发 `vert`、不发 `vpal`，「竖排比例字距」在那里拨了没反应，
/// 所以不显示；其它平台竖排时照旧显示。
void main() {
  late FushiDatabase db;
  late ReaderSettings readerSettings;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    MediaSource.setDatabase(db);
    readerSettings = ReaderSettings(db);
    await readerSettings.refreshFromDb();
    ReaderFushiSource.readerSettings = readerSettings;
  });

  tearDown(() async {
    ReaderFushiSource.readerSettings = null;
    await db.close();
  });

  // 「直角引号」同理：Linux 不注入引号字体（见 ReaderVerticalQuoteFont.supported）。
  for (final String id in <String>[
    'reading_display.font_vpal',
    'reading_display.vert_corner_quotes',
  ]) {
    testWidgets('$id：Linux 隐藏，其它平台只在竖排显示', (WidgetTester tester) async {
      late SettingsContext settingsContext;
      late SettingsItem item;
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appProvider.overrideWith(
              (Ref ref) => AppModel(testPlatformServices()),
            ),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (BuildContext context, WidgetRef ref, _) {
                settingsContext = SettingsContext(
                  context: context,
                  ref: ref,
                  readerSource: ReaderFushiSource.instance,
                  refresh: () {},
                );
                item = buildSettingsSchema(settingsContext)
                    .expand((SettingsDestination d) => d.sections)
                    .expand((SettingsSection s) => s.items)
                    .firstWhere((SettingsItem i) => i.id == id);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      bool visibleOn(TargetPlatform platform) {
        debugDefaultTargetPlatformOverride = platform;
        try {
          return item.isVisible(settingsContext);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      }

      await readerSettings.setWritingMode('vertical-rl');
      expect(visibleOn(TargetPlatform.linux), isFalse);
      expect(visibleOn(TargetPlatform.windows), isTrue);
      expect(visibleOn(TargetPlatform.android), isTrue);

      await readerSettings.setWritingMode('horizontal-tb');
      expect(visibleOn(TargetPlatform.windows), isFalse);
    });
  }
}
