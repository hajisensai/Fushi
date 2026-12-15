import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_cli/fushi_cli.dart'
    show CtlCommandGroup, kCtlCommandGroups;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/settings_flow_ops.dart';
import 'package:fushi/src/ops/settings_index.dart'
    show
        CtlSettingKind,
        SettingsIndexEntry,
        buildSettingsIndex,
        settingsIndexVirtuals;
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

  testWidgets('unsupported 指路里写的 config set/run 键与 fushi_cli 命令都真实存在且种类相符', (
    WidgetTester tester,
  ) async {
    await captureContext(tester);
    final Map<String, SettingsIndexEntry> index = buildSettingsIndex(settings);
    final Map<String, CtlCommandGroup> groups = <String, CtlCommandGroup>{
      for (final CtlCommandGroup g in kCtlCommandGroups) g.name: g,
    };
    final List<String> problems = <String>[];
    int checked = 0;

    void checkKey(String owner, String verb, String key) {
      checked++;
      final SettingsIndexEntry? entry = index[key];
      if (entry == null) {
        problems.add('$owner: `config $verb $key` 的键不存在');
        return;
      }
      final bool ok = verb == 'run'
          ? entry.kind == CtlSettingKind.action &&
                entry.item?.cliAction?.unsupportedHint == null
          : entry.kind == CtlSettingKind.value;
      if (!ok) {
        problems.add('$owner: `config $verb $key` 种类不符（实际 ${entry.kind}）');
      }
    }

    void checkCommand(String owner, String group, String names) {
      checked++;
      final CtlCommandGroup? g = groups[group];
      if (g == null) {
        problems.add('$owner: fushi_cli 没有命令组 `$group`');
        return;
      }
      for (final String name in names.split('|')) {
        if (g.find(name.trim()) == null) {
          problems.add('$owner: `fushi_cli $group $name` 不存在');
        }
      }
    }

    for (final SettingsItem item in allItems()) {
      final String? hint = item.cliAction?.unsupportedHint;
      if (hint == null) continue;
      String? verb;
      String prefix = '';
      // 指路是给人看的文案：反引号里的一段是一条命令 / 键（奇数下标的段）。
      final List<String> quoted = hint.split('`');
      for (int i = 1; i < quoted.length - 1; i += 2) {
        final String seg = quoted[i].trim();
        if (seg.isEmpty) continue;
        final List<String> cfg = seg.split(' ');
        if (cfg.length == 3 &&
            cfg[0] == 'config' &&
            (cfg[1] == 'set' || cfg[1] == 'run') &&
            cfg[2].isNotEmpty &&
            !cfg[2].contains(RegExp(r'\s'))) {
          verb = cfg[1];
          final String key = cfg[2];
          prefix = key.substring(0, key.lastIndexOf('.') + 1);
          checkKey(item.id, cfg[1], key);
          continue;
        }
        if (verb != null && RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(seg)) {
          checkKey(item.id, verb, '$prefix$seg');
          continue;
        }
        verb = null;
        final List<String> words = seg
            .replaceFirst(RegExp(r'^fushi_cli '), '')
            .split(RegExp(r'\s+'));
        if (words.length >= 2 && groups.containsKey(words[0])) {
          checkCommand(item.id, words[0], words[1]);
        } else if (words.length >= 2 && seg.startsWith('fushi_cli ')) {
          checkCommand(item.id, words[0], words[1]);
        } else {
          problems.add(
            '${item.id}: 指路里的 `$seg` 既不是 config set/run 键也不是 fushi_cli 命令',
          );
        }
      }
    }
    expect(checked, greaterThan(15), reason: '没解析到指路引用');
    expect(problems, isEmpty);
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
      'interconnect.source_share_items.list',
      'sync.fushi_server_config',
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

  testWidgets('BUG-6187 misc：带参数 / 播放中动作的自绘行都声明了带 run 的 cliAction', (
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

  testWidgets('互联页自绘行（备份后端 / 配置搬运 / 主机更新 / 地址 / 局域网 / 主机服务）都能经 config run 执行', (
    WidgetTester tester,
  ) async {
    await captureContext(tester);
    final Map<String, SettingsItem> byId = <String, SettingsItem>{
      for (final SettingsItem item in allItems()) item.id: item,
    };
    for (final String id in <String>[
      'interconnect.backup_backend',
      'interconnect.profile_upload',
      'interconnect.profile_download',
      'interconnect.host_update',
      'sync.fushi_server_config',
      'sync.lan_devices',
      'sync.server_mode',
    ]) {
      expect(byId[id]?.cliAction?.run, isNotNull, reason: '$id 缺 cliAction');
    }
    // 重置令牌 / 翻 TLS 是破坏性的：整条主机服务动作要 --yes。
    expect(byId['sync.server_mode']!.cliAction!.confirm, isTrue);
    // 手动令牌只收 --secret-stdin / --secret-from-env。
    expect(
      byId['sync.fushi_server_config']!.cliAction!.params
          .singleWhere((SettingsCliParam p) => p.name == 'token')
          .secret,
      isTrue,
    );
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

/// 没有控制通道入口的自绘行（见「没有控制通道入口的自绘行与点名清单相等」），分两类：
/// 纯展示 / 待补（BUG-6187 登记，补一个删一个）。
const List<String> _kCliLessCustomRows = <String>[
  // ── 纯展示：预览、版本号、说明、一次性提示，没有可在 CLI 上做的事 ──
  'lookup.popup_size_preview',
  'sync.asset_legacy_notice',
  'system.app_version',
  'system.tmdb_attribution',
  'video.quality.windows_black_flash_notice',
  'video.subtitle.preview',
  // ── 待补：行内操作在 CLI 上做不到 ──
];
