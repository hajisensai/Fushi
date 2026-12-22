import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:fushi_music/music_plugin_host.dart';

import 'package:fushi/src/media/music/plugin/music_plugin_uninstall.dart';
import 'package:fushi/src/ops/op_database_restore.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

/// 本机音乐插件的操作描述；路由见 `ctl_music_plugin_routes.dart`（同为商店受限实现，经
/// `musicPluginOpsFeature` 登记）。
///
/// 撤销：启停插件 = 拨回原来的状态。irreversible：卸载插件（删插件包、存储与凭据）；装插件
/// （执行不可信代码，spec D9：装扩展一律先确认）。
List<OpDescription> describeMusicPluginOps(
  OpDescribeKit kit, {
  LocalMusicPluginManager Function()? plugins,
}) {
  return <OpDescription>[
    OpDescription(
      id: 'music.plugin.list',
      method: 'GET',
      pattern: '$_root/plugins',
      summary:
          'Music plugins installed on this device (id, name, version, '
          'capabilities, permissions, signer, enabled).',
    ),
    OpDescription(
      id: 'music.plugin.inspect',
      method: 'POST',
      pattern: '$_root/plugins/inspect',
      summary:
          'Check a music plugin package (.fushiplug / .zip) without installing: '
          'manifest, permissions, network domains, signer, digest, and whether '
          'the signer differs from the installed copy.',
      params: const <OpParam>[_packagePathParam],
    ),
    OpDescription(
      id: 'music.plugin.install',
      method: 'POST',
      pattern: '$_root/plugins/install',
      summary:
          'Install (or upgrade) a music plugin package after the user reviewed '
          'music.plugin.inspect. A changed signer clears the old login and '
          'storage. Runs third-party code.',
      risk: OpRisk.irreversible,
      installsCode: true,
      params: const <OpParam>[
        _packagePathParam,
        OpParam.string(
          'digest',
          description:
              'Digest from music.plugin.inspect; refuses if the file changed.',
        ),
        OpParam.userGate(
          'confirm',
          description: 'User reviewed the package and agreed to install it.',
        ),
      ],
    ),
    OpDescription(
      id: 'music.plugin.enable',
      method: 'PUT',
      pattern: '$_root/plugins/:id/enabled',
      summary: 'Enable or disable an installed music plugin.',
      risk: OpRisk.write,
      params: const <OpParam>[
        _pluginIdParam,
        OpParam.boolean(
          'enabled',
          description: 'true = enable, false = disable.',
          required: true,
        ),
      ],
      undo: opCustomUndo(
        payloadOf:
            (CtlCall call, Map<String, Object?> before, Object? result) =>
                <String, Object?>{
                  'id': call.params['id'],
                  if (result is Map) 'previous': result['previous'],
                  if (result is Map) 'enabled': result['enabled'],
                  if (result is Map) 'digest': result['digest'],
                },
        describe: (Map<String, Object?> p) =>
            'plugin ${p['id']} enabled=${p['enabled']}',
        ownedFields: const <String>{'enabled'},
        restore: ConditionalRestore((
          Map<String, Object?> payload,
          Set<String> ownedFields,
        ) async {
          final Object? expected = payload[ownedFields.single];
          final Object? previous = payload['previous'];
          final Object? id = payload['id'];
          if (id is! String ||
              expected is! bool ||
              previous is! bool ||
              !payload.containsKey('digest')) {
            return const OpUndoOutcome.superseded();
          }
          final LocalMusicPluginManager manager =
              plugins?.call() ??
              localMusicPluginManagerOf(kit.context.music.musicPluginManager);
          final InstalledMusicPlugin? changed = await manager
              .changeInstalledEnabled(
                id,
                previous,
                expected: expected,
                expectedDigest: payload['digest'] as String?,
              );
          return changed == null
              ? const OpUndoOutcome.superseded()
              : const OpUndoOutcome.done();
        }),
      ),
    ),
    OpDescription(
      id: 'music.plugin.uninstall',
      method: 'DELETE',
      pattern: '$_root/plugins/:id',
      summary:
          'Uninstall a music plugin: deletes its package, storage and saved '
          'login.',
      risk: OpRisk.irreversible,
      params: const <OpParam>[
        _pluginIdParam,
        OpParam.userGate(
          'confirm',
          description: 'User confirmed uninstalling the plugin.',
        ),
      ],
    ),
  ];
}

const String _root = '/api/admin/music';

const OpParam _pluginIdParam = OpParam.string(
  'id',
  description: 'Plugin id from music.plugin.list.',
  required: true,
  inPath: true,
);

const OpParam _packagePathParam = OpParam.readPath(
  'path',
  description: 'Absolute path of the .fushiplug / .zip package.',
  required: true,
);
