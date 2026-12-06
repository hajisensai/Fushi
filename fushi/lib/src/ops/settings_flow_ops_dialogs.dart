import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/video_settings_cli_ops.dart'
    show
        discoverVideoMpvShadersForCli,
        selectVideoShaderTierForCli,
        setVideoMpvShaderDirForCli,
        videoShaderTierNameFromPrefs;
import 'package:fushi/src/media/video/video_shader_tier.dart';
import 'package:fushi/src/models/app_model.dart'
    show localAudioProvider, preferencesRepositoryProvider;
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/settings/audio_sources_cli.dart'
    show
        audioSourcesCliList,
        localAudioSubSourcesForCli,
        resetAudioSourcesForCli;
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/sync/sync_compare_cli.dart'
    show applySyncCompareForCli;
import 'package:fushi/src/updates/app_update_cli.dart'
    show
        cancelAppUpdateDownloadForCli,
        installAppUpdateForCli,
        startAppUpdateDownloadForCli;
import 'package:fushi/src/utils/misc/app_icon_apply.dart';
import 'package:fushi/src/utils/misc/app_icon_preferences.dart';
import 'package:fushi/src/utils/misc/platform_updater.dart';

/// 几个设置行打开的对话框 / 内嵌视图里的操作在控制通道上的入口（登记在
/// `settings_flow_ops.dart`，挂在打开它们的那一行之下）。每组的业务与对话框
/// 同一份，这里只是无交互入口。

/// `system.check_update_now`：「发现新版本」对话框之后的步骤（下载 / 取消 /
/// 安装）。CLI 侧 `fushi_cli update download | cancel | install --yes`。只有能
/// 应用内安装的平台才有这几步。
List<SettingsItem> appUpdateFlowOps() {
  bool inAppInstall(SettingsContext _) =>
      updaterForCurrentPlatform().supportsInAppInstall;
  return <SettingsItem>[
    SettingsActionItem(
      id: 'system.update.download',
      title: t.update_download,
      visible: inAppInstall,
      onTap: (SettingsContext _) async {},
      cli: SettingsCliAction(
        run: (SettingsContext c, Map<String, String> _) async =>
            startAppUpdateDownloadForCli(c.appModel).toJson(),
      ),
    ),
    SettingsActionItem(
      id: 'system.update.cancel',
      title: t.dialog_cancel,
      visible: inAppInstall,
      onTap: (SettingsContext _) async {},
      cli: SettingsCliAction(
        run: (SettingsContext _, Map<String, String> _) async =>
            cancelAppUpdateDownloadForCli(),
      ),
    ),
    SettingsActionItem(
      id: 'system.update.install',
      title: t.update_installing,
      visible: inAppInstall,
      onTap: (SettingsContext _) async {},
      cli: SettingsCliAction(
        confirm: true,
        run: (SettingsContext c, Map<String, String> _) async =>
            installAppUpdateForCli(c.appModel).toJson(),
      ),
    ),
  ];
}

/// `sync.compare`：「同步差异对比」对话框的「应用」按钮（实现见
/// `sync_compare_cli.dart`）。
List<SettingsItem> syncCompareFlowOps() => <SettingsItem>[
  SettingsActionItem(
    id: 'sync.compare_apply',
    title: t.sync_compare,
    onTap: (SettingsContext _) async {},
    cli: SettingsCliAction(
      confirm: true,
      params: const <SettingsCliParam>[
        SettingsCliParam(
          'keep',
          help:
              '没点名的书：auto（缺省，同对话框默认：两端已一致的跳过，其余按时间戳取较新的一侧）'
              '/ local / remote / skip',
          required: false,
        ),
        SettingsCliParam(
          'items',
          help:
              '逐条选择，JSON：{"<id>":"local|remote|skip"}（id 见 sync compare；'
              '远端独有的书给 remote = 下载）',
          required: false,
        ),
      ],
      run: (SettingsContext c, Map<String, String> args) =>
          applySyncCompareForCli(
            c.appModel,
            keep: args['keep'],
            itemsJson: args['items'],
          ),
    ),
  ),
];

/// `lookup.audio_sources`：「管理音频来源」对话框里的来源列表增删改 / 启停 /
/// 排序、重置、本地库子来源（实现见 `audio_sources_cli.dart`）。
List<SettingsItem> audioSourcesFlowOps() => <SettingsItem>[
  SettingsCustomItem(
    id: 'lookup.audio_sources.items',
    builder: (SettingsContext _) => const SizedBox.shrink(),
    searchTitle: t.manage_audio_sources,
    cliList: audioSourcesCliList,
  ),
  SettingsActionItem(
    id: 'lookup.audio_sources.reset',
    title: t.manage_audio_sources,
    destructive: true,
    onTap: (SettingsContext _) async {},
    cli: SettingsCliAction(
      confirm: true,
      run: (SettingsContext c, Map<String, String> _) async =>
          <String, Object?>{
            'sources': await resetAudioSourcesForCli(c.appModel),
          },
    ),
  ),
  SettingsActionItem(
    id: 'lookup.audio_sources.local_sources',
    title: t.manage_audio_sources,
    onTap: (SettingsContext _) async {},
    cli: SettingsCliAction(
      params: const <SettingsCliParam>[
        SettingsCliParam('path', help: '本地音频库路径（items ls 里 local 行的 path 原样给）'),
        SettingsCliParam(
          'value',
          help: '子来源顺序与启停：name1,!name2,…（! = 停用）；省略 = 只查询',
          required: false,
        ),
      ],
      run: (SettingsContext c, Map<String, String> args) =>
          localAudioSubSourcesForCli(
            c.appModel,
            localAudio: c.ref.read(localAudioProvider),
            path: args['path']!,
            spec: args['value'],
          ),
    ),
  ),
];

/// `video.player.shaders`：着色器管理视图里不是记录列表的那几样——画质档位、
/// mpv 着色器目录、从本机 mpv 发现 / 导入（实现见 `video_settings_cli_ops.dart`）。
/// 值都是全局偏好：没有播放页时写入下次播放生效，播放中即时应用。
List<SettingsItem> videoShaderFlowOps() => <SettingsItem>[
  SettingsCustomItem(
    id: 'video.player.shader_tier',
    builder: (SettingsContext _) => const SizedBox.shrink(),
    searchTitle: t.video_shader_quality_tier,
    cliValue: SettingsCliValue(
      offPageWritable: true,
      read: videoShaderTierNameFromPrefs,
      write: (SettingsContext c, String raw) async {
        await selectVideoShaderTierForCli(c, raw);
      },
      help: '一键选档：缺的 Anime4K 着色器先下载，再启用（custom = 手工勾选，只读）',
      options: (SettingsContext _) => <String>[
        for (final VideoShaderTier tier in VideoShaderTier.values) tier.name,
      ],
    ),
  ),
  SettingsCustomItem(
    id: 'video.player.mpv_shader_dir',
    builder: (SettingsContext _) => const SizedBox.shrink(),
    searchTitle: t.video_shader_pick_mpv_dir,
    cliValue: SettingsCliValue(
      offPageWritable: true,
      read: (SettingsContext c) =>
          c.ref.read(preferencesRepositoryProvider).videoMpvShaderDir,
      write: setVideoMpvShaderDirForCli,
      help: '本机 mpv 配置 / 着色器目录（绝对路径；空串 = 自动找）',
    ),
  ),
  SettingsActionItem(
    id: 'video.player.shader_discover',
    title: t.video_shader_import_from_mpv,
    subtitle: t.video_shader_import_from_mpv_hint,
    onTap: (SettingsContext _) async {},
    cli: SettingsCliAction(
      offPageRunnable: true,
      params: const <SettingsCliParam>[
        SettingsCliParam(
          'dir',
          help: '先把这个目录记成 mpv 目录再扫（同手动指定目录）',
          required: false,
          path: true,
        ),
        SettingsCliParam(
          'import',
          help: 'all 或逗号分隔的文件名：导入到着色器目录；省略 = 只列出',
          required: false,
        ),
      ],
      run: (SettingsContext c, Map<String, String> args) =>
          discoverVideoMpvShadersForCli(
            c,
            dir: args['dir'],
            import: args['import'],
          ),
    ),
  ),
];

/// `appearance.app_icon.cli.icon`：图标网格里「自定义」那一格。页面里的选图 +
/// 1:1 裁剪是交互步骤，CLI 直接用给出的图片（请先裁成正方形）；业务与页面同一份
/// [applyCustomAppIcon]。
List<SettingsItem> appIconFlowOps() => <SettingsItem>[
  SettingsActionItem(
    id: 'appearance.app_icon.cli.set_custom',
    title: t.icon_custom,
    subtitle: t.icon_custom_confirm_body,
    onTap: (SettingsContext _) {},
    cli: const SettingsCliAction(
      run: _setCustomIcon,
      params: <SettingsCliParam>[
        SettingsCliParam(
          'path',
          help: '图标图片绝对路径（按正方形渲染，非正方形会被拉伸，请先裁好）',
          path: true,
        ),
      ],
    ),
  ),
];

Future<Object?> _setCustomIcon(
  SettingsContext _,
  Map<String, String> args,
) async {
  final String path = args['path']!.trim();
  if (!File(path).isAbsolute) {
    throw ArgumentError('path 必须是绝对路径：$path');
  }
  // 与图标网格的「自定义」格同一判据：启动器不支持时直接说，不去碰原生。
  if (!await loadAppIconCustomSupport()) {
    throw StateError(t.icon_shortcut_unsupported);
  }
  final bool ok = await applyCustomAppIcon(path);
  if (!ok) {
    throw StateError(
      hostPlatform.isAndroid ? t.icon_shortcut_unsupported : '系统拒绝设置窗口图标',
    );
  }
  final AppIconSelection current = currentAppIconSelection.value;
  return <String, Object?>{
    'ok': true,
    'preset': current.presetKey,
    'customPath': current.customPath,
    if (hostPlatform.isAndroid) 'note': t.icon_shortcut_created,
  };
}
