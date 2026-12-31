import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart' show ManagedFileWrites;
import 'package:fushi_engine/sync/interconnect_plugin_relay.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:fushi_music/music_plugin_host.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/music/plugin/music_plugin_login.dart';
import 'package:fushi/src/media/music/plugin/music_plugin_relay_host.dart';
import 'package:fushi/src/media/music/plugin/music_plugin_settings.dart';
import 'package:fushi/src/media/music/plugin/music_plugin_uninstall.dart';
import 'package:fushi/src/media/music/plugin/music_plugin_vault_key.dart';
import 'package:fushi/src/media/music/plugin/music_shared_plugin_store.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/ops/ctl_music_plugin_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/ops/op_descriptions_music_plugin.dart';
import 'package:fushi/src/restricted/music_plugin_feature.dart';
import 'package:fushi/src/restricted/music_plugin_ops_feature.dart';
import 'package:fushi/src/restricted/music_plugin_ui_feature.dart';
import 'package:fushi/src/sync/shared_plugin_store.dart';

/// 装上「在本机安装 / 运行音乐插件」的实现（运行时、界面、控制通道）。
void installMusicPluginFeature() {
  musicPluginFeature.install(const _MusicPluginFeature());
  musicPluginUiFeature.install(const _MusicPluginUiFeature());
  musicPluginOpsFeature.install(const _MusicPluginOpsFeature());
}

final class _MusicPluginFeature implements MusicPluginFeature {
  const _MusicPluginFeature();

  @override
  bool get runtimeSupported => LocalMusicPluginManager.isSupported;

  @override
  MusicPluginManager createManager({
    required Directory rootDir,
    required MusicPluginLogSink log,
    required bool Function() sessionUnlocked,
    required void Function() onLockChanged,
    MusicPluginRelay? relay,
  }) => LocalMusicPluginManager(
    relay: relay,
    rootDir: rootDir,
    log: log,
    sessionUnlocked: sessionUnlocked,
    onLockChanged: onLockChanged,
    // 插件目录是数据目录里的受管文件：与库同一道存储只读门。
    ensureWritable: ManagedFileWrites.ensureWritable,
    // 非 Windows：保险库数据密钥在系统安全存储里（含旧版明文密钥文件的一次性迁移）。
    vaultKey: MusicPluginVaultKey(
      vaultRoot: rootDir.path,
      store: const FlutterMusicPluginSecretStore(),
    ).call,
    httpClientFactory: createAppHttpClient,
  );

  @override
  InterconnectPluginRelayHost createRelayHost({
    required MusicPluginManager Function() manager,
    required Future<bool> Function() enabled,
    required Future<bool> Function(String peerToken) isOwnerDevicePeer,
    required Future<Set<String>> Function() sharedItems,
  }) => AppMusicPluginRelayHost(
    manager: () => localMusicPluginManagerOf(manager()),
    enabled: enabled,
    isOwnerDevicePeer: isOwnerDevicePeer,
    httpClientFactory: createAppHttpClient,
    sharedItems: sharedItems,
  );

  @override
  SharedPluginStore sharedStore(MusicPluginManager manager) =>
      MusicSharedPluginStore(localMusicPluginManagerOf(manager));
}

final class _MusicPluginUiFeature implements MusicPluginUiFeature {
  const _MusicPluginUiFeature();

  @override
  Widget managementBody({required AppModel appModel}) =>
      MusicPluginSettingsBody(appModel: appModel);

  @override
  Widget dropTarget({
    required MusicPluginManager manager,
    required Widget child,
  }) => MusicPluginDropTarget(
    manager: localMusicPluginManagerOf(manager),
    child: child,
  );

  @override
  Future<bool> pickAndInstall(
    BuildContext context,
    MusicPluginManager manager,
  ) => pickAndInstallMusicPlugin(context, localMusicPluginManagerOf(manager));

  @override
  Widget loginPage({
    required AppModel appModel,
    required MusicPluginManifest manifest,
  }) => MusicPluginLoginPage(appModel: appModel, manifest: manifest);
}

final class _MusicPluginOpsFeature implements MusicPluginOpsFeature {
  const _MusicPluginOpsFeature();

  @override
  List<CtlRoute> routes(OpContext context) =>
      buildMusicPluginCtlRoutes(context);

  @override
  List<OpDescription> describe(OpDescribeKit kit) =>
      describeMusicPluginOps(kit);
}
