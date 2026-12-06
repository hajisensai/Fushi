import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/ops/ctl_settings_values.dart';
import 'package:fushi/src/ops/settings_flow_ops.dart';
import 'package:fushi/src/ops/settings_index.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';

import '../helpers/test_platform_services.dart';

/// 架构重构 O3：原先另写在 `ops/ctl_settings_body_*.dart` 里的控制通道条目，迁到
/// schema 后 wire id 一个不丢——都从 schema 这一棵树里索引出来。
///
/// - 对话框 / 独立编辑页 / 数据视图里的操作（`ops/settings_flow_ops.dart` 登记
///   的流程入口）：进索引但不是设置行（`destinationId == null`，伴屏不列）；
///   登记的拥有者必须是 schema 里真实存在的行 / 顶层分类；
/// - 原先只在自绘正文里画、现在成了 schema 行的值（Jellyfin 两枚开关）：是真正
///   的设置行，带所属分类（设置搜索、伴屏同时看得见）。
void main() {
  late SettingsContext settings;

  Future<void> captureContext(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appProvider.overrideWith(
            (Ref ref) => AppModel(testPlatformServices()),
          ),
        ],
        child: MaterialApp(
          home: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? _) {
              settings = SettingsContext(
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
  }

  const List<String> flowOpIds = <String>[
    'system.update.download',
    'system.update.cancel',
    'system.update.install',
    'sync.compare_apply',
    'lookup.audio_sources.items',
    'lookup.audio_sources.reset',
    'lookup.audio_sources.local_sources',
    'video.player.shader_tier',
    'video.player.mpv_shader_dir',
    'video.player.shader_discover',
    'lookup.browser_extension.cli.status',
    'lookup.browser_extension.cli.prepare',
    'lookup.browser_extension.cli.verify',
    'lookup.browser_extension.cli.open_test_page',
    'lookup.browser_extension.cli.open_extensions_page',
    'library.content_language.cli.item',
    'lookup.ime_language.cli.check',
    'appearance.custom_themes.cli.themes',
    'lookup.custom_css.cli.visual_rules',
    'appearance.font_catalog.cli.fonts',
    'appearance.font_catalog.cli.recommended',
    'appearance.font_catalog.cli.system_fonts',
    'appearance.font_catalog.cli.target.body',
    'services.media_server.plex.sign_in',
    'appearance.app_icon.cli.set_custom',
    'services.discovery_sources.cli.sources',
    'services.opds_servers.cli.servers',
    'services.opds_servers.cli.test',
    'services.alist_sites.cli.sites',
    'services.audiobookshelf_servers.cli.sign_in',
    // 正文是数据视图的分类：挂在分类上。
    'storage.cli.categories',
    'storage.cli.entries',
    'storage.cli.anime4k_delete',
    'media_tracking.cli.status',
    'media_tracking.cli.connect',
  ];

  testWidgets('迁走的控制通道 id 全部由 schema 索引出来', (WidgetTester tester) async {
    await captureContext(tester);
    final Map<String, SettingsIndexEntry> index = buildSettingsIndex(settings);
    final List<String> missing = <String>[
      for (final String id in flowOpIds)
        if (!index.containsKey(id)) id,
    ];
    expect(missing, isEmpty, reason: '这些 wire id 从 schema 里找不到了：$missing');
    for (final String id in flowOpIds) {
      expect(index[id]!.destinationId, isNull, reason: '$id 是流程入口，不是设置行，不该进伴屏');
    }
  });

  testWidgets('Jellyfin 两枚开关与应用图标是 schema 行（带所属分类）', (
    WidgetTester tester,
  ) async {
    await captureContext(tester);
    final Map<String, SettingsIndexEntry> index = buildSettingsIndex(settings);
    for (final String id in <String>[
      'services.media_server.jellyfin.show_in_library',
      'services.media_server.jellyfin.auto_list_videos',
    ]) {
      expect(
        index[id]?.destinationId,
        SettingsDestinationId.services,
        reason: id,
      );
      expect(index[id]!.type, CtlSettingType.boolean, reason: id);
    }
    expect(
      index['appearance.app_icon.cli.icon']?.destinationId,
      SettingsDestinationId.appearance,
    );
  });

  testWidgets('流程入口登记的拥有者都是 schema 里真实存在的行 / 顶层分类', (
    WidgetTester tester,
  ) async {
    await captureContext(tester);
    final Set<String> rowIds = <String>{};
    final Set<SettingsDestinationId> topIds = <SettingsDestinationId>{};
    void walk(SettingsDestination page, int depth) {
      for (final SettingsSection section in page.sections) {
        for (final SettingsItem item in section.items) {
          rowIds.add(item.id);
          final SettingsDestination Function()? subPage = item.subPage;
          if (subPage != null && depth < 3) walk(subPage(), depth + 1);
        }
      }
    }

    for (final SettingsDestination page in buildSettingsSchema(settings)) {
      topIds.add(page.id);
      walk(page, 0);
    }
    final List<String> missingRows = <String>[
      for (final String id in settingsFlowOpRowOwners)
        if (!rowIds.contains(id)) id,
    ];
    expect(missingRows, isEmpty, reason: '拥有者行不在 schema 里：$missingRows');
    final List<SettingsDestinationId> missingPages = <SettingsDestinationId>[
      for (final SettingsDestinationId id in settingsFlowOpPageOwners)
        if (!topIds.contains(id)) id,
    ];
    expect(missingPages, isEmpty, reason: '拥有者分类不在 schema 里：$missingPages');
  });
}
