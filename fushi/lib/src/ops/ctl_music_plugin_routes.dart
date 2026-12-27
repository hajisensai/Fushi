import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:fushi_music/music_plugin_host.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/drag_drop/drop_classification.dart'
    show kPluginPackageExtensions;
import 'package:fushi/src/media/music/plugin/music_plugin_uninstall.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugin_gate.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_music_import_routes.dart'
    show musicCtlAbsolutePath;
import 'package:fushi/src/ops/ctl_music_routes.dart' show kMusicCtlRoot;
import 'package:fushi/src/ops/op_context.dart';

/// 本机音乐 / 歌词插件的控制通道路由：设置页插件列表的安装（`pickAndInstallMusicPlugin`
/// 选文件之后的 inspect → 确认 → install，确认改成 `confirm`）、启停、卸载。
///
/// 商店受限实现：iOS 二进制不带它（`docs/agent/ios-store-split.md`），经
/// `musicPluginOpsFeature` 进路由表。CLI 侧是 `fushi_cli music plugin-*`
/// （`packages/fushi_cli/lib/src/commands/music_import_commands.dart`）。
List<CtlRoute> buildMusicPluginCtlRoutes(OpContext context) =>
    buildMusicPluginCtlRoutesFor(
      MusicPluginCtlDeps(
        gates: context.gates,
        pluginRuntime: () => isMusicPluginSourcesAvailable,
        plugins: () => localMusicPluginManagerOf(
          context.appModel.musicHost.musicPluginManager,
        ),
        prefs: () => context.appModel.prefsRepo,
      ),
    );

/// 路由依赖（测试逐项注入）。
class MusicPluginCtlDeps {
  const MusicPluginCtlDeps({
    required this.gates,
    required this.pluginRuntime,
    required this.plugins,
    this.prefs,
  });

  final OpGates gates;

  /// 本机能不能自己跑插件（iOS 合规门 + 插件运行时）：插件路由的门只问它。
  final bool Function() pluginRuntime;

  /// 插件管理器（只在 [pluginRuntime] 为真时、过了门之后取）。
  final LocalMusicPluginManager Function() plugins;

  /// 偏好仓库（卸载插件时清它在「来源」页的条目）；null / 返回 null = 偏好没就绪，只卸载。
  final PreferencesRepository? Function()? prefs;
}

/// 路由表本体。
List<CtlRoute> buildMusicPluginCtlRoutesFor(MusicPluginCtlDeps deps) {
  final OpGates gates = deps.gates;
  final OpGate music = gates.module(ModuleId.music, kMusicModuleOffMessage);
  // 本机能不能自己跑插件：判据只有 [MusicPluginCtlDeps.pluginRuntime] 一处，两个面各取
  // 一份——
  // - 只列清单的那一份（`listingAvailability:`，「当前可用的操作」清单、进程内调用器）：
  //   没有插件运行时就不可用（`plugins_unavailable`，与迁移前的描述一致），iOS 等构建的
  //   清单里没有插件操作；HTTP 直连面上**不求值**它——
  // - HTTP 直连面由按调用的门判，排在只读门之后（与迁移前处理器里「先只读、不碰运行时」
  //   的顺序一致），没有运行时回 501 `platform_unsupported`。
  final OpGate pluginRuntime = gates.supported(
    deps.pluginRuntime,
    '本机不能运行音乐插件（插件管理不可用）',
  );
  final OpGate pluginsListed = gates.when(
    deps.pluginRuntime,
    'plugins_unavailable',
    'this device cannot run music plugins',
  );
  final CtlCallAvailability pluginCall = gateForCall(pluginRuntime);
  final CtlCallAvailability pluginWrite = allCallGates(<CtlCallAvailability>[
    gates.writes,
    pluginCall,
  ]);

  /// 插件路由的门（[pluginCall] / [pluginWrite]）已判过本机能跑插件。
  LocalMusicPluginManager pluginManager() => deps.plugins();

  Future<Uint8List> readPackage(String path) async {
    final File file = File(path);
    if (!file.existsSync()) throw CtlFailure.notFound('文件不存在：$path');
    final String ext = p.extension(path).toLowerCase().replaceFirst('.', '');
    if (!kPluginPackageExtensions.contains(ext)) {
      throw CtlFailure.badRequest(
        '不是插件包（${kPluginPackageExtensions.join(' / ')}）：$path',
      );
    }
    return file.readAsBytes();
  }

  Future<MusicPluginPackageInfo> inspect(
    LocalMusicPluginManager manager,
    Uint8List bytes,
  ) async {
    try {
      final MusicPluginPackageInfo info = await manager.inspect(bytes);
      if (manager.isLocked(info.manifest.id)) {
        throw CtlFailure.notFound('插件包不可用');
      }
      return info;
    } on MusicPluginException catch (e) {
      throw CtlFailure.rejected('插件包校验没过：${e.message}');
    }
  }

  return <CtlRoute>[
    // ── 插件 ───────────────────────────────────────────────────────────
    CtlRoute.get(
      '$kMusicCtlRoot/plugins',
      (CtlCall call) async {
        final LocalMusicPluginManager manager = pluginManager();
        return <String, Object?>{
          'plugins': <Object?>[
            for (final InstalledMusicPlugin plugin
                in await manager.listInstalled())
              if (!manager.isLocked(plugin.id))
                <String, Object?>{
                  'id': plugin.id,
                  'enabled': plugin.enabled,
                  if (plugin.info case final MusicPluginPackageInfo info)
                    ..._packageJson(info),
                  'error': ?plugin.error,
                },
          ],
        };
      },
      availability: music,
      listingAvailability: pluginsListed,
      availabilityFor: pluginCall,
    ),
    CtlRoute.post(
      '$kMusicCtlRoot/plugins/inspect',
      (CtlCall call) async {
        final LocalMusicPluginManager manager = pluginManager();
        final Uint8List bytes = await readPackage(
          musicCtlAbsolutePath(call, 'path'),
        );
        final MusicPluginPackageInfo info = await inspect(manager, bytes);
        return <String, Object?>{
          ..._packageJson(info),
          'signerChanged': await manager.signerChanged(info),
        };
      },
      availability: music,
      listingAvailability: pluginsListed,
      availabilityFor: pluginCall,
    ),
    CtlRoute.post(
      '$kMusicCtlRoot/plugins/install',
      (CtlCall call) async {
        final LocalMusicPluginManager manager = pluginManager();
        final Uint8List bytes = await readPackage(
          musicCtlAbsolutePath(call, 'path'),
        );
        final MusicPluginPackageInfo info = await inspect(manager, bytes);
        if (call.optBool('confirm') != true) {
          // 界面先弹清单 / 权限 / 签名再装；这里同样要用户看过（plugin-inspect）再确认。
          throw CtlFailure(
            409,
            'confirm_required',
            '安装「${info.manifest.name}」${info.manifest.version}'
                '（权限：${info.manifest.permissions.join('、')}）会执行插件代码：'
                '先用 plugin-inspect 看清单，确认后带 confirm=true 再装',
          );
        }
        final String? digest = call.optString('digest');
        if (digest != null && digest != info.digest) {
          throw const CtlFailure.conflict('插件包在确认之后变了（摘要不符），重新 inspect 再装');
        }
        final MusicPluginPackageInfo installed;
        try {
          installed = await manager.install(bytes, info.digest);
        } on MusicPluginException catch (e) {
          throw CtlFailure.rejected('安装失败：${e.message}');
        }
        return <String, Object?>{'installed': true, ..._packageJson(installed)};
      },
      availability: music,
      listingAvailability: pluginsListed,
      availabilityFor: pluginWrite,
    ),
    CtlRoute.put(
      '$kMusicCtlRoot/plugins/:id/enabled',
      (CtlCall call) async {
        final LocalMusicPluginManager manager = pluginManager();
        final String id = call.params['id'] ?? '';
        final bool? enabled = call.optBool('enabled');
        if (enabled == null) throw const CtlFailure.badRequest('enabled 缺失');
        final InstalledMusicPlugin? plugin = await manager
            .changeInstalledEnabled(id, enabled);
        if (plugin == null) {
          throw CtlFailure.notFound('没装插件 $id（见 music plugins）');
        }
        return <String, Object?>{
          'id': id,
          'enabled': enabled,
          'previous': plugin.enabled,
          'digest': plugin.info?.digest,
        };
      },
      availability: music,
      listingAvailability: pluginsListed,
      availabilityFor: pluginWrite,
    ),
    CtlRoute.delete(
      '$kMusicCtlRoot/plugins/:id',
      prepare: requireConfirm('卸载插件需要 confirm: true（CLI 用 --yes）'),
      (CtlCall call) async {
        final LocalMusicPluginManager manager = pluginManager();
        final String id = call.params['id'] ?? '';
        if (await _installed(manager, id) == null) {
          throw CtlFailure.notFound('没装插件 $id（见 music plugins）');
        }
        // 设置页「卸载」同一方法：删包、插件存储与加密凭据，并清「来源」页里的条目。
        await uninstallMusicPlugin(manager, deps.prefs?.call(), id);
        return <String, Object?>{'deleted': true, 'id': id};
      },
      availability: music,
      listingAvailability: pluginsListed,
      availabilityFor: pluginWrite,
    ),
  ];
}

Future<InstalledMusicPlugin?> _installed(
  LocalMusicPluginManager manager,
  String id,
) async {
  if (manager.isLocked(id)) return null;
  for (final InstalledMusicPlugin plugin in await manager.listInstalled()) {
    if (plugin.id == id) return plugin;
  }
  return null;
}

Map<String, Object?> _packageJson(MusicPluginPackageInfo info) =>
    <String, Object?>{
      'id': info.manifest.id,
      'name': info.manifest.name,
      'version': info.manifest.version,
      'capabilities': info.manifest.capabilities,
      'permissions': info.manifest.permissions,
      'networkDomains': info.manifest.networkDomains,
      'author': ?info.manifest.author,
      'signer': ?info.signer,
      'trustedSigner': info.trustedSigner,
      'digest': info.digest,
    };
