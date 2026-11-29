import 'dart:io';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_schema.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/source_guard.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';

/// TODO-180：快捷键是全局输入配置，不属于阅读设置；入口必须位于「通用 › 键盘与
/// 手柄」，并且不能再出现在书内 reading controls / ReaderGroup.behavior。
///
/// 用真 schema（prefs-backed AppModel + 内存 DB）断言入口可见、不再标实验性，
/// 且整个 schema 里只在「通用」出现。
///
/// 撤销修改即转红。
void main() {
  const String kShortcutItemId = 'system.keyboard_shortcuts';

  SettingsItem? findById(List<SettingsDestination> destinations, String id) {
    for (final SettingsDestination dest in destinations) {
      for (final SettingsSection section in dest.sections) {
        for (final SettingsItem item in section.items) {
          if (item.id == id) return item;
        }
      }
    }
    return null;
  }

  testWidgets('shortcut settings entry is visible in general settings only', (
    WidgetTester tester,
  ) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final ReaderSettings? prevReaderSettings = ReaderFushiSource.readerSettings;
    final ReaderSettings readerSettings = ReaderSettings(db);
    await readerSettings.refreshFromDb();
    ReaderFushiSource.readerSettings = readerSettings;
    addTearDown(() => ReaderFushiSource.readerSettings = prevReaderSettings);

    final ThemeNotifier themeNotifier =
        ThemeNotifier(db, () => const TextTheme())
          ..loadFromPrefsSnapshot(<String, String>{
            'design_system': PrefCodec.encode('material'),
            'app_theme_key': PrefCodec.encode('system-theme'),
            'brightness_mode': PrefCodec.encode('system'),
            'custom_theme_seed': PrefCodec.encode(0xFF1F4959),
          });
    addTearDown(themeNotifier.dispose);

    final Directory tmpDir = Directory.systemTemp.createTempSync(
      'fushi_shortcut_entry_',
    );
    addTearDown(() {
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final PreferencesRepository prefsRepo = PreferencesRepository(db);
    await prefsRepo.loadFromDb();
    final AppModel appModel = AppModel(testPlatformServices())
      ..themeNotifier = themeNotifier
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(
        prefsRepo: prefsRepo,
        databaseDirectory: tmpDir,
      )
      ..populateLanguages()
      ..populateLocales();

    List<SettingsDestination> destinations = const <SettingsDestination>[];
    Map<ReaderGroup, List<SettingsItem>> readerItems =
        const <ReaderGroup, List<SettingsItem>>{};

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => appModel)],
        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: Consumer(
            builder: (BuildContext ctx, WidgetRef ref, _) {
              final SettingsContext sctx = SettingsContext(
                context: ctx,
                appModel: ref.read(appProvider),
                ref: ref,
                readerSource: ReaderFushiSource.instance,
                refresh: () {},
              );
              destinations = buildSettingsSchema(sctx);
              readerItems = collectReaderItems(sctx);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pump();

    // 1) 入口可见：出现在 schema 里（不再被注释隐藏）。
    final SettingsItem? item = findById(destinations, kShortcutItemId);
    expect(item, isNotNull, reason: '快捷键设置入口应在 settings schema 中可见（已从隐藏恢复）');
    expect(item, isA<SettingsNavigationItem>());
    expect(item!.title, t.settings_general_shortcuts_title);

    // 2) 「实验性」后缀已摘除（用户决策，快捷键页功能已齐备）：副标题只是一句
    //    用途说明，不是实验性标记。
    expect(
      item.subtitle,
      t.settings_general_shortcuts_hint,
      reason: '快捷键入口不应再标记为实验性（用户已拍板摘除）',
    );

    // 3) 不再加进书籍（阅读器）设置：快捷键是系统/全局输入配置。
    expect(item.reader, isNull, reason: '快捷键入口不应再出现在书内阅读设置');

    final List<SettingsItem> behaviorItems =
        readerItems[ReaderGroup.behavior] ?? const <SettingsItem>[];
    expect(
      behaviorItems.any((SettingsItem i) => i.id == kShortcutItemId),
      isFalse,
      reason: 'collectReaderItems 的 behavior 组不应含快捷键入口',
    );

    // 它只落在「通用」的「键盘与手柄」分区，别的分类（含系统、阅读）里都没有。
    final List<SettingsDestinationId> owners = <SettingsDestinationId>[
      for (final SettingsDestination d in destinations)
        if (d.sections.any(
          (SettingsSection s) =>
              s.items.any((SettingsItem i) => i.id == kShortcutItemId),
        ))
          d.id,
    ];
    expect(owners, <SettingsDestinationId>[
      SettingsDestinationId.general,
    ], reason: '快捷键入口应只位于「通用」设置下');
    final SettingsDestination general = destinations.firstWhere(
      (SettingsDestination d) => d.id == SettingsDestinationId.general,
    );
    expect(
      general.sections
          .firstWhere((SettingsSection s) => s.id == 'general.section.input')
          .items
          .map((SettingsItem i) => i.id),
      contains(kShortcutItemId),
      reason: '快捷键入口应在「通用 › 键盘与手柄」分区',
    );

    final SettingsDestination reading = destinations.firstWhere(
      (SettingsDestination d) => d.id == SettingsDestinationId.reading,
    );
    final bool inReading = reading.sections.any(
      (SettingsSection s) => s.items.any(
        (SettingsItem i) =>
            i.title == t.settings_general_shortcuts_title ||
            i.title == t.shortcut_settings_title,
      ),
    );
    expect(inReading, isFalse, reason: '快捷键入口不应继续位于「阅读」设置分组下');
  });

  test(
    'shortcut settings entry is no longer commented out in schema source',
    () {
      final String source = File(
        'lib/src/settings/settings_schema_system.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      // 入口的 onTap 推 ShortcutSettingsPage，且推它的那行不能是注释行
      // （旧隐藏态是整块 `// SettingsNavigationItem(...)` 注释）。
      //
      // 注释剥离改用共享的 `maskComments`（换等长空白）：旧写法只跳整行 `//`，
      // 把整块入口改写成 `/* SettingsNavigationItem(...) */` 就能骗绿。
      final String code = maskComments(source);
      expect(
        code,
        contains('const ShortcutSettingsPage()'),
        reason: '入口应推 ShortcutSettingsPage（注释里的同名文本不算）',
      );
      final List<String> activePageLines = code
          .split('\n')
          .where((String line) => line.contains('ShortcutSettingsPage'))
          .toList();
      expect(
        activePageLines,
        isNotEmpty,
        reason: '推 ShortcutSettingsPage 的那行必须是未注释的真实代码',
      );
      // 这一条**必须**扫原文：它守的正是「旧隐藏态的那段注释」已被删除。
      expect(source, isNot(contains('快捷键设置入口暂时隐藏')), reason: '旧的「暂时隐藏」注释应已移除');
    },
  );
}
