import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/settings_flow_ops.dart';
import 'package:fushi/src/ops/settings_index.dart' show settingsIndexVirtuals;
import 'package:fushi/src/settings/settings_cli_values.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema.dart';

import '../helpers/test_platform_services.dart';

/// 控制通道（`fushi_cli config run`）只走动作声明的 [SettingsActionItem.cli]，
/// 不再去调可能弹确认框 / 选择器的 onTap。于是「新加一个动作却忘了声明 cli」在
/// CLI 上表现为「只能在设置页里点」——静默的覆盖缺口。本守卫遍历整棵 schema
/// （含子页）与逃生口页面条目，要求每个动作都显式声明怎么在 CLI 上执行。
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

  List<SettingsItem> allItems() {
    final List<SettingsItem> items = <SettingsItem>[];
    void walk(SettingsDestination page, int depth) {
      if (depth == 0) items.addAll(settingsPageFlowOps(page.id));
      for (final SettingsSection section in page.sections) {
        for (final SettingsItem item in section.items) {
          items.add(item);
          items.addAll(settingsRowFlowOps(item.id));
          final SettingsDestination Function()? subPage = item.subPage;
          if (subPage != null && depth < 3) {
            walk(subPage(), depth + 1);
          }
        }
      }
    }

    for (final SettingsDestination destination in buildSettingsSchema(
      settings,
    )) {
      walk(destination, 0);
    }
    for (final CtlBodyPage page in buildCtlBodyPages()) {
      items.addAll(page.items);
    }
    return items;
  }

  testWidgets('每个动作行都声明了控制通道入口', (WidgetTester tester) async {
    await captureContext(tester);
    final List<SettingsActionItem> actions = allItems()
        .whereType<SettingsActionItem>()
        .toList();
    expect(actions.length, greaterThan(20), reason: '遍历没走到 schema');
    final List<String> missing = <String>[
      for (final SettingsActionItem action in actions)
        if (action.cli == null) action.id,
    ];
    expect(missing, isEmpty, reason: '这些动作没有 cli：$missing');
    for (final SettingsActionItem action in actions) {
      final SettingsCliAction cli = action.cli!;
      final int modes =
          (cli.run != null ? 1 : 0) +
          (cli.sameAsTap ? 1 : 0) +
          (cli.unsupportedHint != null ? 1 : 0);
      expect(modes, 1, reason: '${action.id} 的 cli 必须恰好是三种之一');
      if (cli.unsupportedHint != null) {
        expect(cli.unsupportedHint, isNotEmpty, reason: action.id);
      }
      final Set<String> names = <String>{};
      for (final SettingsCliParam param in cli.params) {
        expect(names.add(param.name), isTrue, reason: '${action.id} 参数重名');
      }
    }
  });

  testWidgets('点名要求可经 CLI 读写的自绘行都声明了 cliValue / cliList', (
    WidgetTester tester,
  ) async {
    await captureContext(tester);
    final Map<String, SettingsCustomItem> custom = <String, SettingsCustomItem>{
      for (final SettingsCustomItem item
          in allItems().whereType<SettingsCustomItem>())
        item.id: item,
    };
    const List<String> valueRows = <String>[
      'video.player.subtitle_text_color',
      'video.player.subtitle_shadow_color',
      'video.player.subtitle_outline_color',
      'video.player.subtitle_bg_color',
      'video.player.mpv_raw',
      'video.player.danmaku_block_rules',
      'video.player.controls_editor',
      'video.player.immersive_controls_editor',
      'reading_controls.controls_editor',
      'manga.controls_editor',
      'game.gal_hook_text_color',
      'listening.floating_lyric_color_text',
      'listening.lyrics.control_layout_editor',
      'video.remote.control_layout_editor',
      'video.player.subtitle_sync',
    ];
    const List<String> listRows = <String>[
      'video.player.mpv_lua_scripts_list',
      'video.player.shaders',
      'ai.web_knowledge.custom',
      'services.media_server.jellyfin',
      'services.media_server.plex',
      'card_creation.popup_buttons.list',
      'study_goals.list',
      'ai.field_prompt.variants',
    ];
    for (final String id in valueRows) {
      expect(custom[id]?.cliValue, isNotNull, reason: '$id 缺 cliValue');
    }
    for (final String id in listRows) {
      expect(custom[id]?.cliList, isNotNull, reason: '$id 缺 cliList');
    }
  });

  testWidgets('自绘行的 cliAction 只能是带 run 的入口或 unsupported（没有 onTap 可调）', (
    WidgetTester tester,
  ) async {
    await captureContext(tester);
    for (final SettingsCustomItem item
        in allItems().whereType<SettingsCustomItem>()) {
      final SettingsCliAction? cli = item.cliAction;
      if (cli == null) continue;
      expect(cli.sameAsTap, isFalse, reason: '${item.id} 是自绘行，没有 onTap 可调');
    }
  });

  testWidgets('BUG-6161 misc：带参数 / 播放中动作的自绘行都声明了带 run 的 cliAction', (
    WidgetTester tester,
  ) async {
    await captureContext(tester);
    final Map<String, SettingsItem> byId = <String, SettingsItem>{
      for (final SettingsItem item in allItems()) item.id: item,
    };
    for (final String id in <String>[
      'card_creation.anki.rows',
      'models.video_subtitle.moss_files',
      'video.player.quality_entry',
      'video.player.subtitle_sync',
    ]) {
      expect(byId[id]?.cliAction?.run, isNotNull, reason: '$id 缺 cliAction');
    }
    // 播放中才可见的行：离开播放页也要能路由到执行体（由执行体给 409），而不是按
    // 可见性回 422「不可见」。
    expect(
      byId['video.player.quality_entry']!.cliAction!.offPageRunnable,
      isTrue,
    );
    expect(
      byId['video.player.subtitle_sync']!.cliValue!.offPageWritable,
      isTrue,
    );
    // MOSS：只有 delete 要 --yes。
    final SettingsCliAction moss =
        byId['models.video_subtitle.moss_files']!.cliAction!;
    expect(moss.needsConfirm(const <String, String>{'op': 'delete'}), isTrue);
    expect(moss.needsConfirm(const <String, String>{'op': 'status'}), isFalse);
    expect(moss.needsConfirm(const <String, String>{}), isFalse);
  });

  testWidgets('「传输 ▾」行（云备份页 + 互联页 × 词典 / 本地音频 / 字体）都能经 config run 上传下载', (
    WidgetTester tester,
  ) async {
    await captureContext(tester);
    final Map<String, SettingsItem> byId = <String, SettingsItem>{
      for (final SettingsItem item in allItems()) item.id: item,
    };
    for (final String page in <String>['sync', 'interconnect']) {
      for (final String kind in <String>[
        'dictionary',
        'local_audio',
        'fonts',
      ]) {
        final String id = '$page.${kind}_transfer';
        final SettingsCliAction? cli = byId[id]?.cliAction;
        expect(cli?.run, isNotNull, reason: '$id 缺 cliAction');
        expect(
          cli!.params.map((SettingsCliParam p) => p.name),
          contains('direction'),
          reason: id,
        );
      }
    }
  });

  /// 按类收口：自绘行（[SettingsCustomItem]）的控制通道入口全是 opt-in，「行尾画了个
  /// 按钮 / 菜单、却没声明 CLI」不会让任何守卫红——「本地音频数据库 · 传输 ▾」就这样
  /// 在 CLI 上缺了很久。这里要求每个自绘行要么声明了某种控制通道入口（值 / 列表 /
  /// 动作 / 子页 / 恢复默认 / 虚拟键 / 流程入口），要么点名列在下面的清单里（纯展示、
  /// 预览、说明类，或已知待补）。清单与现状必须**相等**：新增无入口的自绘行要显式
  /// 加进来（并想清楚它是不是真的不需要 CLI），补上入口后要从清单删掉。
  testWidgets('没有控制通道入口的自绘行与点名清单相等', (WidgetTester tester) async {
    await captureContext(tester);
    final Set<String> cliless = <String>{
      for (final SettingsCustomItem item
          in allItems().whereType<SettingsCustomItem>())
        if (item.cliValue == null &&
            item.cliList == null &&
            item.cliAction == null &&
            item.subPage == null &&
            item.reset == null &&
            !settingsIndexVirtuals.containsKey(item.id) &&
            settingsRowFlowOps(item.id).isEmpty)
          item.id,
    };
    final Set<String> listed = _kCliLessCustomRows.toSet();
    final List<String> added = (cliless.difference(listed).toList()..sort());
    final List<String> covered = (listed.difference(cliless).toList()..sort());
    expect(
      <String>[...added, ...covered],
      isEmpty,
      reason:
          '无控制通道入口的自绘行变了。\n'
          '新出现（先声明 cliValue / cliList / cliAction，确实不需要的再加进 '
          '_kCliLessCustomRows）：\n${added.map((String id) => "  '$id',").join('\n')}\n'
          '已有入口或已不存在（从清单删掉）：\n'
          '${covered.map((String id) => "  '$id',").join('\n')}',
    );
  });

  test('颜色写法：#RRGGBB 补不透明、#AARRGGBB 原样、坏写法抛 FormatException', () {
    expect(parseSettingsCliColor('#112233'), 0xFF112233);
    expect(parseSettingsCliColor('#80112233'), 0x80112233);
    expect(parseSettingsCliColor('0xff000000'), 0xFF000000);
    expect(() => parseSettingsCliColor('red'), throwsFormatException);
    expect(() => parseSettingsCliColor('#12345'), throwsFormatException);
    expect(formatSettingsCliColor(0x80112233), '#80112233');
  });
}

/// 没有控制通道入口的自绘行（见「没有控制通道入口的自绘行与点名清单相等」），分三类：
/// 纯展示 / 已由独立命令覆盖 / 待补（BUG-6161 登记，补一个删一个）。
const List<String> _kCliLessCustomRows = <String>[
  // ── 纯展示：预览、版本号、说明、一次性提示，没有可在 CLI 上做的事 ──
  'lookup.popup_size_preview',
  'sync.asset_legacy_notice',
  'system.app_version',
  'system.tmdb_attribution',
  'video.quality.windows_black_flash_notice',
  'video.subtitle.preview',
  // ── 行内操作已有独立 CLI 命令 / 别的设置键（module、profile、sync run、backup、
  //    storage migrate、debug、video 播放命令、card_creation.anki.cli.*）──
  'appearance.nav_module_order',
  'card_creation.anki.configured_rows',
  'card_creation.anki.delivery_rows',
  'card_creation.content.rows',
  'card_creation.notices.rows',
  'card_creation.tags.rows',
  'interconnect.remote_debug',
  'interconnect.remote_debug_viewer.sources',
  'profiles.current',
  'sync.auto_backup.status',
  'sync.backup_export',
  'sync.backup_import',
  'sync.data_storage_location',
  'sync.sync_now',
  'video.player.audio_track',
  'video.player.subtitle_track',
  // ── 待补：行内操作在 CLI 上做不到 ──
  'appearance.page_backdrop.accent_candidates',
  'appearance.page_backdrop.module.books.preset',
  'appearance.page_backdrop.module.browse.preset',
  'appearance.page_backdrop.module.dictionaries.preset',
  'appearance.page_backdrop.module.games.preset',
  'appearance.page_backdrop.module.home.preset',
  'appearance.page_backdrop.module.manga.preset',
  'appearance.page_backdrop.module.music.preset',
  'appearance.page_backdrop.module.settings.preset',
  'appearance.page_backdrop.module.srs.preset',
  'appearance.page_backdrop.module.video.preset',
  'appearance.page_backdrop.module.web.preset',
  'appearance.page_backdrop.page.srs_review.preset',
  'appearance.page_backdrop.preset',
  'interconnect.backup_backend',
  'interconnect.host_update',
  'interconnect.profile_download',
  'interconnect.profile_upload',
  'interconnect.source_share_items.list',
  'sync.account_status',
  'sync.auto_backup.cloud',
  'sync.auto_backup.contents',
  'sync.auto_backup.folder',
  'sync.auto_backup.server',
  'sync.auto_backup.time',
  'sync.ftp_config',
  'sync.fushi_server_config',
  'sync.lan_devices',
  'sync.mode',
  'sync.server_mode',
  'sync.sftp_config',
  'sync.webdav_config',
];
