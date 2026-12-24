import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/op_preference_restore.dart';
import 'package:fushi/src/ops/ctl_settings_model_routes.dart';
import 'package:fushi/src/ops/op_database_restore.dart';
import 'package:fushi/src/ops/ctl_settings_wire.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/shortcuts/shortcut_preferences.dart';
import 'package:fushi/src/settings/created_file_undo.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/models/module_id.dart' show ModuleId, orderModules;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart'
    show AiWireProtocol, AiProviderConfig, AiReasoningEffort;

import 'package:fushi/src/ops/ctl_settings_routes.dart'
    show profileWriteUndo, settingItemCreationUndo;
import 'package:fushi/src/ops/op_describe_kit.dart';

/// 设置域其余路由：Profile、统计、快捷键、模块排序、设置记录列表、AI 提供商、
/// 模型文件、朗读声音、后台任务的操作描述（spec
/// `docs/specs/2026-10-26-ai-operations-agent-design.md` §4）。
///
/// 凭据纪律（spec §4.3 / §10）：AI 提供商的 API Key（`apiKey` / `apiKeySource` /
/// `clearKeys` / `appendKey`）、记录列表与朗读声音的 `secrets` / `secretSource`
/// **一概不声明**——模型传不进来（`OpInvoker` 拒绝未声明参数），只能用户在设置页或
/// CLI 经 stdin / 环境变量填。读接口回的都是脱敏形态（key 只给尾号、secret 只给
/// 键名）。
List<OpDescription> describeSettingsMoreOps(OpDescribeKit kit) =>
    <OpDescription>[
      ..._moduleOrderOps(kit),
      ..._profileOps(kit),
      ..._statsOps(kit),
      ..._shortcutOps(kit),
      ..._settingItemOps(kit),
      ..._aiOps(kit),
      ..._modelOps(kit),
      ..._voiceOps(kit),
      ..._taskOps(),
    ];

// ── 模块排序 ─────────────────────────────────────────────────────────────

List<OpDescription> _moduleOrderOps(OpDescribeKit kit) => <OpDescription>[
  OpDescription(
    id: 'modules.order',
    method: 'POST',
    pattern: '/api/admin/modules/order',
    summary:
        'Reorder the bottom bar / sidebar modules: the given modules move to '
        'the front in that order, the rest keep their relative order.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.stringList(
        'order',
        description: 'Module ids from modules.list, in the wanted order.',
        required: true,
      ),
    ],
    undo: kit.snapshotUndo(
      ownedFields: const <String>{'order'},
      aroundRun: capturePreferenceWrites(kit),
      read: (Map<String, String> params) async => _order(kit),
      newValue: (CtlCall call, Object? result) =>
          result is Map ? result['order'] : null,
      restore: preferenceRestore(kit, (
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        if (!fields.contains('order') ||
            !OpDescribeKit.sameJson(_order(kit), payload['new'])) {
          return const OpUndoOutcome.superseded();
        }
        await kit.callRoute(
          'POST',
          '/api/admin/modules/order',
          body: <String, Object?>{'order': payload['old']},
        );
        return const OpUndoOutcome.done();
      }),
    ),
  ),
];

// ── Profile ──────────────────────────────────────────────────────────────

const OpParam _profileRef = OpParam.string(
  'id',
  description: 'Profile id (or exact name) from settings.profile.list.',
  required: true,
  inPath: true,
);

List<OpDescription> _profileOps(OpDescribeKit kit) => <OpDescription>[
  const OpDescription(
    id: 'settings.profile.list',
    method: 'GET',
    pattern: '/api/admin/profiles',
    summary:
        'List settings profiles, the active one, and the media type / '
        'language → profile auto-switch bindings.',
  ),
  OpDescription(
    id: 'settings.profile.create',
    method: 'POST',
    pattern: '/api/admin/profiles',
    summary:
        'Create a new profile and switch to it. Undo switches back and deletes '
        'the new profile.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string('name', description: 'Profile name.', required: true),
    ],
    undo: profileWriteUndo(kit.context),
  ),
  OpDescription(
    id: 'settings.profile.import',
    method: 'POST',
    pattern: '/api/admin/profiles/import',
    summary:
        'Import a profile file as a new profile, or over an existing one '
        '(into). The file carries a whole set of settings, including ones the '
        'app executes (raw mpv config). Undo deletes the new profile / '
        'restores the overwritten one.',
    risk: OpRisk.write,
    // 文件里装的是整套设置，含 app 之后会执行的那些（原始 mpv 配置……）：逐项的
    // execTarget 行只许用户改，不能换成「导入一个文件」就绕过去。切换 / 绑定 Profile
    // 不用再确认：外来内容只能从这里进库，进来的都是用户点过头的。
    confirm: true,
    params: const <OpParam>[
      OpParam.execTarget(
        'path',
        description: 'Absolute path of the profile JSON file.',
        required: true,
      ),
      OpParam.string(
        'into',
        description:
            'Profile id or name to overwrite; omit to import as a new profile.',
      ),
      OpParam.userGate(
        'confirm',
        description: 'User approved overwriting an existing profile.',
      ),
    ],
    undo: profileWriteUndo(kit.context),
  ),
  OpDescription(
    id: 'settings.profile.activate',
    method: 'POST',
    pattern: '/api/admin/profiles/:id/activate',
    summary: 'Switch to another profile. Undo switches back.',
    risk: OpRisk.write,
    params: const <OpParam>[_profileRef],
    undo: kit.snapshotUndo(
      read: (Map<String, String> params) async =>
          (await _profiles(kit)).activeId,
      ownedFields: const <String>{'activeProfileId'},
      restore: ConditionalRestore((
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        if (!fields.contains('activeProfileId') ||
            payload['new'] is! int ||
            payload['old'] is! int) {
          return const OpUndoOutcome.superseded();
        }
        final ProfileViewModel vm = kit.context.ref.read(
          profileViewModelProvider.notifier,
        );
        return await vm.restoreActiveProfile(
              payload['new']! as int,
              payload['old']! as int,
            )
            ? const OpUndoOutcome.done()
            : const OpUndoOutcome.superseded();
      }),
      newValue: (CtlCall call, Object? result) => _resultProfileId(result),
    ),
  ),
  OpDescription(
    id: 'settings.profile.rename',
    method: 'PUT',
    pattern: '/api/admin/profiles/:id',
    summary: 'Rename a profile. Undo restores the old name.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _profileRef,
      OpParam.string('name', description: 'New name.', required: true),
    ],
    undo: kit.snapshotUndo(
      ownedFields: const <String>{'name'},
      read: (Map<String, String> params) async =>
          (await _profiles(kit)).resolve(params['id']!)['name'],
      newValue: (CtlCall call, Object? result) =>
          result is Map && result['profile'] is Map
          ? (result['profile'] as Map)['name']
          : null,
      recordExtra:
          (CtlCall call, Map<String, Object?> before, Object? result) =>
              <String, Object?>{'id': _resultProfileId(result)},
      restore: databaseRestore(
        kit,
        (
          FushiDatabase db,
          Map<String, Object?> payload,
          Set<String> fields,
        ) async {
          final int? id = int.tryParse('${payload['id']}');
          if (!fields.contains('name') ||
              id == null ||
              payload['old'] is! String ||
              payload['new'] is! String) {
            return const OpUndoOutcome.superseded();
          }
          if ((await db.getProfileById(id))?.name != payload['new']) {
            return const OpUndoOutcome.superseded();
          }
          await db.updateProfileName(id, payload['old']! as String);
          return const OpUndoOutcome.done();
        },
        afterCommit: (Map<String, Object?> payload) =>
            kit.context.ref.read(profileViewModelProvider.notifier).reload(),
      ),
    ),
  ),
  OpDescription(
    id: 'settings.profile.copy',
    method: 'POST',
    pattern: '/api/admin/profiles/:id/copy',
    summary:
        'Copy a profile under a new name (the active profile stays). Undo '
        'deletes the copy.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _profileRef,
      OpParam.string('name', description: 'Name of the copy.', required: true),
    ],
    undo: profileWriteUndo(kit.context),
  ),
  const OpDescription(
    id: 'settings.profile.delete',
    method: 'DELETE',
    pattern: '/api/admin/profiles/:id',
    summary:
        'Delete a profile, all its settings and its local review (SRS) data '
        '(at least one must remain). The review data is backed up to a '
        '.fushisrs file first; if that backup fails nothing is deleted. '
        'Cannot be undone.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      _profileRef,
      OpParam.userGate(
        'confirm',
        description: 'User confirmed deleting the profile.',
      ),
    ],
  ),
  OpDescription(
    id: 'settings.profile.export',
    method: 'POST',
    pattern: '/api/admin/profiles/:id/export',
    summary:
        'Export a profile to a JSON file (refuses to overwrite an existing '
        'file). Undo deletes the exported file. The file can land anywhere on '
        'this device, so the user confirms the path first.',
    risk: OpRisk.write,
    confirm: true,
    params: const <OpParam>[
      _profileRef,
      OpParam.writePath(
        'path',
        description: 'Absolute path of the new file.',
        required: true,
      ),
    ],
    undo: _exportedFileUndo(),
  ),
  const OpDescription(
    id: 'settings.profile.binding.list',
    method: 'GET',
    pattern: '/api/admin/profiles/bindings',
    summary:
        'List the auto-switch bindings: media type → profile and content '
        'language → profile.',
  ),
  OpDescription(
    id: 'settings.profile.binding.set',
    method: 'PUT',
    pattern: '/api/admin/profiles/bindings/:scope/:key',
    summary:
        'Bind a media type or content language to a profile (opening such '
        'media switches to it), or unbind with profile=none. Undo restores the '
        'previous binding.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'scope',
        description: 'media or language.',
        required: true,
        inPath: true,
        enumValues: <String>['media', 'language'],
      ),
      OpParam.string(
        'key',
        description:
            'Media type (epub, srtbook, audiobook, lyrics, video, …) or '
            'BCP-47 language tag (ja, en, zh-Hant).',
        required: true,
        inPath: true,
      ),
      OpParam.string(
        'profile',
        description: 'Profile id or name, or none to unbind.',
        required: true,
      ),
    ],
    undo: kit.snapshotUndo(
      read: (Map<String, String> params) async => _bindingOf(
        await kit.callRoute('GET', '/api/admin/profiles/bindings'),
        params,
      ),
      ownedFields: const <String>{'profileId'},
      restore: databaseRestore(kit, (
        FushiDatabase db,
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        final Map<String, String> params = _params(payload);
        final Object? old = payload['old'];
        if (!fields.contains('profileId') ||
            (old is int && await db.getProfileById(old) == null)) {
          return const OpUndoOutcome.superseded();
        }
        if (_bindingOf(
              await kit.callRoute('GET', '/api/admin/profiles/bindings'),
              params,
            ) !=
            payload['new']) {
          return const OpUndoOutcome.superseded();
        }
        await kit.callRoute(
          'PUT',
          '/api/admin/profiles/bindings/:scope/:key',
          params: params,
          body: <String, Object?>{'profile': old == null ? 'none' : '$old'},
        );
        return const OpUndoOutcome.done();
      }),
      newValue: (CtlCall call, Object? result) =>
          _bindingOf(result, call.params),
    ),
  ),
];

List<String> _order(OpDescribeKit kit) => orderModules(
  kit.context.preferences.moduleOrder,
).map((ModuleId module) => module.name).toList();

/// `GET /api/admin/profiles` 的快照。
class _ProfileList {
  _ProfileList(this.activeId, this.rows);

  final Object? activeId;
  final List<Map<Object?, Object?>> rows;

  /// 与路由同一口径：整数优先按 id，其次唯一名字。
  Map<Object?, Object?> resolve(String ref) {
    for (final Map<Object?, Object?> row in rows) {
      if ('${row['id']}' == ref.trim()) return row;
    }
    final List<Map<Object?, Object?>> byName = <Map<Object?, Object?>>[
      for (final Map<Object?, Object?> row in rows)
        if (row['name'] == ref.trim()) row,
    ];
    if (byName.length == 1) return byName.single;
    throw CtlFailure.notFound('没有 Profile「$ref」');
  }
}

Future<_ProfileList> _profiles(OpDescribeKit kit) async {
  final Object? listed = await kit.callRoute('GET', '/api/admin/profiles');
  final Map<Object?, Object?> map = listed is Map
      ? listed
      : const <Object?, Object?>{};
  return _ProfileList(map['activeProfileId'], <Map<Object?, Object?>>[
    for (final Object? row in (map['profiles'] as List? ?? const <Object?>[]))
      if (row is Map) row,
  ]);
}

Object? _resultProfileId(Object? result) =>
    result is Map && result['profile'] is Map
    ? (result['profile'] as Map)['id']
    : null;

/// 绑定表（`GET /api/admin/profiles/bindings` 同形）里 [params] 指的那一行的 profileId。
Object? _bindingOf(Object? listed, Map<String, String> params) {
  if (listed is! Map) return null;
  final String scope = params['scope']!.trim().toLowerCase() == 'lang'
      ? 'language'
      : params['scope']!.trim().toLowerCase();
  final String key = params['key']!.trim().toLowerCase();
  for (final Object? row in (listed[scope] as List? ?? const <Object?>[])) {
    if (row is Map && '${row['key']}'.toLowerCase() == key) {
      return row['profileId'];
    }
  }
  return null;
}

// ── 学习统计 ─────────────────────────────────────────────────────────────

const List<OpParam> _statFilters = <OpParam>[
  OpParam.string(
    'window',
    description: 'Time window (default 7d).',
    enumValues: <String>['today', '7d', '30d', 'all'],
  ),
  OpParam.string(
    'kind',
    description: 'Media filter: read (books + listening), watch, game.',
    enumValues: <String>['read', 'watch', 'game'],
  ),
];

List<OpDescription> _statsOps(OpDescribeKit kit) => <OpDescription>[
  const OpDescription(
    id: 'stats.summary',
    method: 'GET',
    pattern: '/api/admin/stats',
    summary:
        'Study statistics of the active profile for a time window: time, '
        'characters, pages and per-title totals.',
    params: _statFilters,
  ),
  const OpDescription(
    id: 'stats.sessions',
    method: 'GET',
    pattern: '/api/admin/stats/sessions',
    summary: 'Recent study sessions (newest first) for a time window.',
    params: <OpParam>[
      ..._statFilters,
      OpParam.integer('limit', description: 'Max sessions (default 20).'),
    ],
  ),
  OpDescription(
    id: 'stats.export',
    method: 'POST',
    pattern: '/api/admin/stats/export',
    summary:
        'Write the statistics diagnostic log to a file (same as Settings › '
        'Diagnostics). Refuses to overwrite. Undo deletes the file. The file '
        'can land anywhere on this device, so the user confirms the path '
        'first.',
    risk: OpRisk.write,
    confirm: true,
    params: const <OpParam>[
      OpParam.writePath(
        'path',
        description: 'Absolute path of the new file.',
        required: true,
      ),
    ],
    undo: _exportedFileUndo(),
  ),
];

/// 撤销 = 删掉这次写出的新文件（不声明 `confirm`，模型覆盖不了已有文件）。
/// 将文件先原子移到同目录，再核验内容；期间同名新建的文件不受影响。
OpUndo _exportedFileUndo() => OpUndo(
  ownedFields: const <String>{'file'},
  record: (CtlCall call, Map<String, Object?> before, Object? result) {
    final Object? path = result is Map ? result['path'] : null;
    return OpUndoRecord(
      payload: <String, Object?>{
        'path': path,
        'digest': call.undoReceipt?.data['digest'],
      },
      after: path is String ? path : null,
    );
  },
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final Object? path = payload['path'];
    if (path is! String || payload['digest'] == null) {
      return const OpUndoOutcome.failed('没有导出文件凭据');
    }
    if (!fields.contains('file')) return const OpUndoOutcome.superseded();
    try {
      return await removeCreatedFileIfCurrent(
            File(path),
            payload['digest']! as String,
          )
          ? const OpUndoOutcome.done()
          : const OpUndoOutcome.superseded();
    } on FileSystemException catch (error) {
      return OpUndoOutcome.failed(error.toString());
    }
  }),
);

// ── 快捷键 ───────────────────────────────────────────────────────────────

const OpParam _shortcutAction = OpParam.string(
  'action',
  description: 'Action key from settings.shortcut.list (action column).',
  required: true,
  inPath: true,
);

List<OpDescription> _shortcutOps(OpDescribeKit kit) => <OpDescription>[
  const OpDescription(
    id: 'settings.shortcut.list',
    method: 'GET',
    pattern: '/api/admin/shortcuts',
    summary:
        'List keyboard / gamepad / mouse shortcuts per action, with tokens '
        'that settings.shortcut.set accepts.',
    params: <OpParam>[
      OpParam.string(
        'scope',
        description: 'Only one scope (reader, video, global, …).',
      ),
    ],
  ),
  OpDescription(
    id: 'settings.shortcut.set',
    method: 'PUT',
    pattern: '/api/admin/shortcuts/:action',
    summary:
        'Bind keys / buttons to an action. Undo restores the previous bindings '
        '(including bindings taken from other actions with conflict=steal).',
    risk: OpRisk.write,
    params: const <OpParam>[
      _shortcutAction,
      OpParam.stringList(
        'bindings',
        description:
            'Binding tokens, e.g. "Ctrl+F", "PageDown", gamepad / mouse tokens '
            'as shown by settings.shortcut.list.',
        required: true,
      ),
      OpParam.string(
        'mode',
        description:
            'replace (default: replaces the channels mentioned) or add.',
        enumValues: <String>['replace', 'add'],
      ),
      OpParam.string(
        'conflict',
        description:
            'When a binding is used by another action: fail (default), steal '
            '(remove it there) or keep (both keep it).',
        enumValues: <String>['fail', 'steal', 'keep'],
      ),
    ],
    undo: _shortcutsUndo(kit),
  ),
  OpDescription(
    id: 'settings.shortcut.unbind',
    method: 'POST',
    pattern: '/api/admin/shortcuts/:action/unbind',
    summary:
        'Remove bindings from an action (or all with all=true). Undo restores '
        'them.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _shortcutAction,
      OpParam.stringList(
        'bindings',
        description: 'Tokens to remove (from settings.shortcut.list).',
      ),
      OpParam.boolean(
        'all',
        description: 'Remove every binding of the action.',
      ),
      OpParam.userGate(
        'confirm',
        description: 'User approved clearing every binding of the action.',
      ),
    ],
    undo: _shortcutsUndo(kit),
  ),
  OpDescription(
    id: 'settings.shortcut.reset',
    method: 'POST',
    pattern: '/api/admin/shortcuts/reset',
    summary:
        'Reset shortcuts to defaults: one action, one scope, or all (give '
        'exactly one). Undo restores the previous bindings.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string('action', description: 'One action key.'),
      OpParam.string('scope', description: 'One scope name.'),
      OpParam.boolean('all', description: 'The whole shortcut table.'),
      OpParam.userGate(
        'confirm',
        description: 'User approved resetting a scope / all shortcuts.',
      ),
    ],
    undo: _shortcutsUndo(kit),
  ),
];

/// 只记录实际发生变化的动作，包含被抢占的旧归属动作。一次交换整组绑定，
/// 避免逐条解绑再绑定的中间态。
OpUndo _shortcutsUndo(OpDescribeKit kit) => OpUndo(
  ownedFields: const <String>{'bindings'},
  aroundRun: capturePreferenceWrites(
    kit,
    record: (Map<String, Object?> before, Object? result) {
      before['written'] = kit.context.appModel.shortcutRegistry.toJson();
    },
  ),
  capture: (CtlCall call) async => <String, Object?>{
    'table': kit.context.appModel.shortcutRegistry.toJson(),
  },
  record: (CtlCall call, Map<String, Object?> before, Object? result) {
    final Map<Object?, Object?> table = before['table']! as Map;
    final Map<String, Object?> now = before['written']! as Map<String, Object?>;
    final List<String> keys = <String>[
      for (final ShortcutAction action in ShortcutAction.values)
        if (!OpDescribeKit.sameJson(table[action.key], now[action.key]))
          action.key,
    ];
    return OpUndoRecord(
      payload: <String, Object?>{
        'prefVersions': before['prefVersions'],
        'old': <String, Object?>{
          for (final String key in keys) key: table[key],
        },
        'new': <String, Object?>{for (final String key in keys) key: now[key]},
      },
      after: keys.join(', '),
    );
  },
  restore: preferenceRestore(kit, (
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    if (!fields.contains('bindings')) return const OpUndoOutcome.superseded();
    final FushiShortcutRegistry registry =
        kit.context.appModel.shortcutRegistry;
    final Map<String, Object?> now = registry.toJson();
    final Map<Object?, Object?> old = payload['old']! as Map;
    final Map<Object?, Object?> expected = payload['new']! as Map;
    for (final ShortcutAction action in ShortcutAction.values) {
      if (!old.containsKey(action.key)) continue;
      if (!OpDescribeKit.sameJson(now[action.key], expected[action.key])) {
        return const OpUndoOutcome.superseded();
      }
      now[action.key] = old[action.key];
    }
    registry.loadFromJson(now);
    await saveShortcutRegistry(registry, kit.context.preferences.core);
    return const OpUndoOutcome.done();
  }, mergeFields: true),
);

// ── 设置记录列表 ─────────────────────────────────────────────────────────

const OpParam _listKey = OpParam.string(
  'key',
  description: 'List setting key (settings.search with kind=list).',
  required: true,
  inPath: true,
);

const OpParam _itemId = OpParam.string(
  'id',
  description: 'Record id from settings.item.list.',
  required: true,
  inPath: true,
);

List<OpDescription> _settingItemOps(OpDescribeKit kit) => <OpDescription>[
  const OpDescription(
    id: 'settings.item.list',
    method: 'GET',
    pattern: '/api/admin/settings/:key/items',
    summary:
        'List the records of a list setting (media servers, audio sources, '
        'fonts, custom themes, discovery sources…). Secrets are redacted.',
    params: <OpParam>[_listKey],
  ),
  OpDescription(
    id: 'settings.item.add',
    method: 'POST',
    pattern: '/api/admin/settings/:key/items',
    summary:
        'Add a record to a list setting. Credential fields (passwords, tokens, '
        'API keys) cannot be set here: the user must enter secrets on the '
        'settings page. Undo deletes the new record.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _listKey,
      OpParam.object(
        'args',
        description:
            'Field values by name (fields are listed in "params" of '
            'settings.get for this key).',
      ),
    ],
    undo: settingItemCreationUndo(kit),
  ),
  OpDescription(
    id: 'settings.item.update',
    method: 'PUT',
    pattern: '/api/admin/settings/:key/items/:id',
    summary:
        'Change fields of one record in a list setting (credential fields '
        'cannot be set here). Undo restores the changed fields.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _listKey,
      _itemId,
      OpParam.object(
        'args',
        description: 'Only the fields to change, by name.',
        required: true,
      ),
    ],
    undo: _settingItemUpdateUndo(kit),
  ),
  const OpDescription(
    id: 'settings.item.remove',
    method: 'DELETE',
    pattern: '/api/admin/settings/:key/items/:id',
    summary:
        'Delete one record from a list setting. Cannot be undone (stored '
        'credentials of the record are lost).',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      _listKey,
      _itemId,
      OpParam.userGate(
        'confirm',
        description: 'User confirmed deleting the record.',
      ),
    ],
  ),
];

Future<Map<Object?, Object?>> _settingItem(
  OpDescribeKit kit,
  Map<String, String> params,
) async {
  final Object? listed = await kit.callRoute(
    'GET',
    '/api/admin/settings/:key/items',
    params: <String, String>{'key': params['key']!},
  );
  for (final Object? row
      in (listed is Map
          ? listed['items'] as List? ?? const <Object?>[]
          : const <Object?>[])) {
    if (row is Map && '${row['id']}' == params['id']) return row;
  }
  throw CtlFailure.notFound('没有记录「${params['id']}」');
}

/// 只回滚这次改过的字段：执行前读记录里这些字段的旧值，撤销时用 update 路由写回。
/// 列表输出里读不到的字段（只写字段）回不去，撤销报失败而不是瞎写。
OpUndo _settingItemUpdateUndo(OpDescribeKit kit) => OpUndo(
  ownedFields: const <String>{'args'},
  aroundRun: capturePreferenceWrites(kit),
  capture: (CtlCall call) async {
    final Map<Object?, Object?> item = await _settingItem(kit, call.params);
    final Object? args = call.body['args'];
    final List<String> keys = <String>[
      if (args is Map)
        for (final Object? k in args.keys) '$k',
    ];
    return <String, Object?>{
      'params': call.params,
      'old': <String, Object?>{
        for (final String k in keys)
          if (item.containsKey(k)) k: item[k],
      },
      'unreadable': <String>[
        for (final String k in keys)
          if (!item.containsKey(k)) k,
      ],
    };
  },
  record: (CtlCall call, Map<String, Object?> before, Object? result) {
    final Map<Object?, Object?> item = result is Map && result['item'] is Map
        ? result['item'] as Map
        : const <Object?, Object?>{};
    final Map<Object?, Object?> old =
        before['old'] as Map? ?? const <Object?, Object?>{};
    final Map<String, Object?> after = <String, Object?>{
      for (final Object? k in old.keys)
        if (!OpDescribeKit.sameJson(old[k], item[k])) '$k': item[k],
    };
    return OpUndoRecord(
      payload: <String, Object?>{...before, 'new': after},
      before: _shortDisplay(old),
      after: _shortDisplay(after),
    );
  },
  restore: preferenceRestore(kit, (
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final List<Object?> unreadable =
        payload['unreadable'] as List? ?? const <Object?>[];
    if (unreadable.isNotEmpty) {
      return OpUndoOutcome.failed(
        '字段 ${unreadable.join(', ')} 读不回旧值，请在设置页手动改回',
      );
    }
    final Map<String, String> params = <String, String>{
      for (final MapEntry<Object?, Object?> e
          in (payload['params'] as Map? ?? const <Object?, Object?>{}).entries)
        '${e.key}': '${e.value}',
    };
    final Map<Object?, Object?> current = await _settingItem(kit, params);
    final Map<Object?, Object?> after =
        payload['new'] as Map? ?? const <Object?, Object?>{};
    if (!fields.contains('args')) return const OpUndoOutcome.superseded();
    if (after.isEmpty) return const OpUndoOutcome.done();
    for (final MapEntry<Object?, Object?> e in after.entries) {
      if (!OpDescribeKit.sameJson(current[e.key], e.value)) {
        return const OpUndoOutcome.superseded();
      }
    }
    final Map<Object?, Object?> old =
        payload['old'] as Map? ?? const <Object?, Object?>{};
    await kit.callRoute(
      'PUT',
      '/api/admin/settings/:key/items/:id',
      params: params,
      body: <String, Object?>{
        'args': <String, Object?>{
          for (final Object? key in after.keys)
            if (old.containsKey(key)) '$key': _fieldText(old[key]),
        },
      },
    );
    return const OpUndoOutcome.done();
  }, mergeFields: true),
);

String _fieldText(Object? value) => switch (value) {
  null => '',
  String() => value,
  num() || bool() => '$value',
  _ => jsonEncode(value),
};

// ── AI 提供商 ────────────────────────────────────────────────────────────

const OpParam _providerRef = OpParam.string(
  'id',
  description: 'Provider id from settings.ai.provider.list.',
  required: true,
  inPath: true,
);

/// 新增时可填的 base URL。改已有提供商的 URL 刻意不声明：路由改 URL 会保留已存的
/// API Key，模型（受网页 / 字幕里的提示注入）把 URL 指到别处，下一次请求就把 key
/// 发出去——撤销收不回已外泄的 key。新增的提供商虽然没有 key，但 URL 仍是模型给的：
/// 接着 `settings.ai.provider.probe` 或把某个功能（含 AI 助手自己）指派给它，app 就会
/// 向那个地址发请求、把对话内容发过去，撤销收不回，所以新增一律先确认（见下）。
const OpParam _providerBaseUrl = OpParam.remoteUrl(
  'baseUrl',
  description: 'API base URL.',
);

/// protocol 的取值由 [AiWireProtocol.cliName] 派生（协议登记只有那一份），所以本表不是 const。
final List<OpParam> _providerEditable = <OpParam>[
  const OpParam.string('name', description: 'Display name.'),
  const OpParam.string('model', description: 'Model name.'),
  OpParam.string(
    'protocol',
    description: 'Wire protocol override.',
    enumValues: <String>[
      for (final AiWireProtocol p in AiWireProtocol.values) p.cliName,
    ],
  ),
  OpParam.string(
    'reasoning',
    description:
        'Reasoning effort (none = provider default, off = turn thinking off '
        'where the endpoint supports it).',
    enumValues: <String>[
      for (final AiReasoningEffort e in AiReasoningEffort.values) e.storageKey,
    ],
  ),
  const OpParam.boolean('enabled', description: 'Provider enabled.'),
  const OpParam.integer(
    'rpm',
    description: 'Max requests per minute (0 = no cap).',
  ),
  // allowInsecureHttp（明文 http 发送 API Key）刻意不声明：userGate 对可逆操作会被
  // 运行时直接注入成 true，等于替用户放开明文；只能用户自己在设置页打开。
];

List<OpDescription> _aiOps(OpDescribeKit kit) => <OpDescription>[
  const OpDescription(
    id: 'settings.ai.preset.list',
    method: 'GET',
    pattern: '/api/admin/ai/presets',
    summary:
        'List built-in LLM provider presets (OpenAI, Anthropic, Gemini, '
        'Ollama, LM Studio…) with protocol, base URL and suggested model.',
  ),
  const OpDescription(
    id: 'settings.ai.provider.list',
    method: 'GET',
    pattern: '/api/admin/ai/providers',
    summary:
        'List configured LLM providers (API keys only as last characters) and '
        'the default provider.',
  ),
  OpDescription(
    id: 'settings.ai.provider.add',
    method: 'POST',
    pattern: '/api/admin/ai/providers',
    summary:
        'Add an LLM provider from a preset. The API key cannot be set here: '
        'the user must enter it on the Settings › Models › LLM page. Undo '
        'deletes the provider (and restores the previous default). The user '
        'confirms first: a new provider points the app at a new address.',
    risk: OpRisk.write,
    confirm: true,
    params: <OpParam>[
      const OpParam.string(
        'preset',
        description: 'Preset id from settings.ai.preset.list.',
        required: true,
      ),
      _providerBaseUrl,
      ..._providerEditable,
      const OpParam.boolean(
        'makeDefault',
        description: 'Also make it the default provider.',
      ),
    ],
    undo: _providerAddUndo(kit),
  ),
  OpDescription(
    id: 'settings.ai.provider.update',
    method: 'PUT',
    pattern: '/api/admin/ai/providers/:id',
    summary:
        'Change an LLM provider\'s name, model, protocol, reasoning, enabled '
        'or rate limit. The base URL and API keys cannot be changed here: the '
        'user must edit them on the Settings › Models › LLM page. Undo '
        'restores the previous values.',
    risk: OpRisk.write,
    params: <OpParam>[_providerRef, ..._providerEditable],
    undo: _providerUpdateUndo(kit),
  ),
  const OpDescription(
    id: 'settings.ai.provider.delete',
    method: 'DELETE',
    pattern: '/api/admin/ai/providers/:id',
    summary:
        'Delete an LLM provider, its stored API keys and every feature '
        'assignment pointing to it. Cannot be undone (keys only the user can '
        're-enter).',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      _providerRef,
      OpParam.userGate(
        'confirm',
        description: 'User confirmed deleting the provider.',
      ),
    ],
  ),
  const OpDescription(
    id: 'settings.ai.provider.probe',
    method: 'POST',
    pattern: '/api/admin/ai/providers/:id/probe',
    summary:
        'Test an LLM provider connection (one chat ping, or list models). '
        'Changes nothing.',
    params: <OpParam>[
      _providerRef,
      OpParam.boolean(
        'models',
        description:
            'List available models instead of a chat ping. `details` carries '
            'what the upstream reports per model (display name, image input, '
            'price per million tokens in USD); missing fields are omitted.',
      ),
    ],
  ),
  const OpDescription(
    id: 'settings.ai.feature.list',
    method: 'GET',
    pattern: '/api/admin/ai/features',
    summary:
        'List AI features and which provider each uses (default / off / a '
        'provider) and whether it is usable.',
  ),
  OpDescription(
    id: 'settings.ai.feature.assign',
    method: 'PUT',
    pattern: '/api/admin/ai/features/:feature',
    summary:
        'Choose the provider for one AI feature: default, off, or a provider. '
        'Undo restores the previous choice.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'feature',
        description: 'Feature name from settings.ai.feature.list.',
        required: true,
        inPath: true,
      ),
      OpParam.string(
        'provider',
        description: 'default, off, or a provider id / name.',
        required: true,
      ),
    ],
    undo: _assignmentUndo(kit, feature: true),
  ),
  OpDescription(
    id: 'settings.ai.default.set',
    method: 'PUT',
    pattern: '/api/admin/ai/default',
    summary:
        'Set the default LLM provider (used by features set to default), or '
        'none. Undo restores the previous default.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'provider',
        description: 'Provider id / name, or none.',
        required: true,
      ),
    ],
    undo: _assignmentUndo(kit, feature: false),
  ),
];

OpUndo _assignmentUndo(OpDescribeKit kit, {required bool feature}) {
  AiFeature? target(Map<String, String> params) {
    if (!feature) return null;
    final AiFeature? value = parseCtlAiFeature(params['feature']!);
    if (value == null) throw const CtlFailure.notFound('没有这个 AI 功能');
    return value;
  }

  String? read(Map<String, String> params) {
    final AiFeatureAssignments assignments =
        kit.context.preferences.storedAiFeatureAssignments;
    final AiFeature? key = target(params);
    return key == null
        ? assignments.defaultProviderId
        : assignments.providerIdFor(key);
  }

  return kit.snapshotUndo(
    ownedFields: feature
        ? const <String>{'assignment'}
        : const <String>{'defaultProviderId'},
    aroundRun: capturePreferenceWrites(kit),
    read: (Map<String, String> params) async => read(params),
    newValue: (CtlCall call, Object? result) {
      if (result is! Map) return null;
      final AiFeature? key = target(call.params);
      if (key == null) return result['defaultProviderId'];
      for (final Object? row in result['features']! as List) {
        if (row is Map && row['feature'] == key.name) {
          return switch (row['assignment']) {
            'off' => kAiFeatureDisabled,
            'default' => null,
            final Object? value => value,
          };
        }
      }
      return null;
    },
    restore: preferenceRestore(kit, (
      Map<String, Object?> payload,
      Set<String> fields,
    ) async {
      final PreferencesRepository prefs = kit.context.preferences;
      final Map<String, String> params = _params(payload);
      final String? old = payload['old'] as String?;
      if (!fields.contains(feature ? 'assignment' : 'defaultProviderId') ||
          read(params) != payload['new'] ||
          (old != null &&
              old != kAiFeatureDisabled &&
              !prefs.aiProviders.any((AiProviderConfig p) => p.id == old))) {
        return const OpUndoOutcome.superseded();
      }
      final AiFeature? key = target(params);
      final AiFeatureAssignments current = prefs.storedAiFeatureAssignments;
      await prefs.setAiFeatureAssignments(
        key == null
            ? current.withDefault(old)
            : current.withAssignment(key, old),
      );
      return const OpUndoOutcome.done();
    }, mergeFields: true),
  );
}

OpUndo _providerUpdateUndo(OpDescribeKit kit) {
  Map<String, Object?> snapshot(String ref) {
    final AiProviderConfig target = resolveCtlAiProvider(
      kit.context.preferences.aiProviders,
      ref,
    );
    return <String, Object?>{...ctlAiProviderJson(target), 'name': target.name};
  }

  return _editedFieldsUndo(
    kit,
    ownedFields: const <String>{
      'name',
      'model',
      'protocol',
      'reasoning',
      'enabled',
      'rpm',
    },
    snapshot: snapshot,
    apply: (String id, Map<String, Object?> patch) async {
      final PreferencesRepository prefs = kit.context.preferences;
      final List<AiProviderConfig> providers = prefs.aiProviders;
      final AiProviderConfig target = resolveCtlAiProvider(providers, id);
      final AiProviderConfig updated = updateCtlAiProvider(
        target,
        name: patch['name'] as String?,
        model: patch['model'] as String?,
        protocol: patch['protocol'] == null
            ? null
            : parseCtlAiProtocol('${patch['protocol']}'),
        reasoning: patch['reasoning'] == null
            ? null
            : parseCtlAiReasoning('${patch['reasoning']}'),
        enabled: patch['enabled'] as bool?,
        rpm: patch['rpm'] as int?,
      );
      await prefs.setAiProviders(<AiProviderConfig>[
        for (final AiProviderConfig p in providers) p.id == id ? updated : p,
      ]);
    },
  );
}

/// 不删除已有新指派、凭据或后续配置的提供商，也不改动其他功能的指派。
OpUndo _providerAddUndo(OpDescribeKit kit) => opCustomUndo(
  ownedFields: const <String>{'provider', 'defaultProviderId'},
  aroundRun: capturePreferenceWrites(
    kit,
    record: (Map<String, Object?> before, Object? result) {
      final Map<Object?, Object?> provider =
          (result! as Map)['provider']! as Map;
      final String id = provider['id']! as String;
      before['id'] = id;
      before['digest'] = _digest(
        resolveCtlAiProvider(kit.context.preferences.aiProviders, id).toJson(),
      );
    },
  ),
  capture: (CtlCall call) async => <String, Object?>{
    'oldDefault':
        kit.context.preferences.storedAiFeatureAssignments.defaultProviderId,
    'madeDefault': call.body['makeDefault'] == true,
  },
  payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
      before,
  restore: preferenceRestore(kit, (
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final PreferencesRepository prefs = kit.context.preferences;
    final String id = payload['id']! as String;
    final List<AiProviderConfig> providers = prefs.aiProviders;
    final AiFeatureAssignments assignments = prefs.storedAiFeatureAssignments;
    final String? previous = payload['oldDefault'] as String?;
    final bool madeDefault = payload['madeDefault'] == true;
    if (!fields.contains('provider') ||
        (madeDefault && !fields.contains('defaultProviderId')) ||
        _digest(resolveCtlAiProvider(providers, id).toJson()) !=
            payload['digest'] ||
        assignments.providerIdByFeature.containsValue(id) ||
        (assignments.defaultProviderId == id) != madeDefault ||
        (madeDefault &&
            previous != null &&
            !providers.any((AiProviderConfig p) => p.id == previous))) {
      return const OpUndoOutcome.superseded();
    }
    if (madeDefault) {
      await prefs.setAiFeatureAssignments(assignments.withDefault(previous));
    }
    await prefs.setAiProviders(
      providers.where((AiProviderConfig p) => p.id != id),
    );
    return const OpUndoOutcome.done();
  }, mergeFields: true),
);

// ── 模型文件 ─────────────────────────────────────────────────────────────

const List<OpParam> _modelRef = <OpParam>[
  OpParam.string(
    'kind',
    description: 'Model kind.',
    required: true,
    inPath: true,
    enumValues: <String>['asr', 'ocr', 'gpt-sovits', 'irodori'],
  ),
  OpParam.string(
    'id',
    description:
        'Model id from settings.model.list (ASR pack id or language tag, OCR '
        'model key, "local" for gpt-sovits / irodori).',
    required: true,
    inPath: true,
  ),
];

List<OpDescription> _modelOps(OpDescribeKit kit) => <OpDescription>[
  const OpDescription(
    id: 'settings.model.list',
    method: 'GET',
    pattern: '/api/admin/models',
    summary:
        'List local model files (speech-to-text ASR packs, manga OCR models, '
        'local GPT-SoVITS / Irodori TTS servers) with download / ready state.',
  ),
  const OpDescription(
    id: 'settings.model.get',
    method: 'GET',
    pattern: '/api/admin/models/:kind/:id',
    summary: 'Status and download progress of one model.',
    params: _modelRef,
  ),
  OpDescription(
    id: 'settings.model.download',
    method: 'POST',
    pattern: '/api/admin/models/:kind/:id/download',
    summary:
        'Start downloading / installing a model in the background; poll '
        'settings.model.get. Sizes: ASR packs and OCR models are hundreds of '
        'MB, Irodori-TTS several GB, GPT-SoVITS over 10 GB. Undo cancels the '
        'download and deletes the downloaded files. dir lets the caller pick '
        'where the files are installed, so the user confirms first.',
    risk: OpRisk.write,
    confirm: true,
    params: const <OpParam>[
      ..._modelRef,
      OpParam.string(
        'source',
        description:
            'gpt-sovits: hf / ms; irodori: hf / hf-mirror (download mirror).',
      ),
      OpParam.string(
        'variant',
        description: 'gpt-sovits package variant (default by GPU).',
      ),
      OpParam.string(
        'model',
        description:
            'irodori model: small / mf / large (v4) or v5-small (installs a '
            'separate v5 environment).',
      ),
      OpParam.string(
        'backend',
        description: 'irodori torch backend (default by GPU).',
      ),
      // 装完就从这里启动：除了先确认，也不许模型装到网络共享上。
      OpParam(
        'dir',
        OpParamType.string,
        description: 'gpt-sovits / irodori absolute install directory.',
        role: OpParamRole.writePath,
        modelGuard: networkShareNotForModel,
      ),
    ],
    undo: settingsModelDownloadUndo(kit, cancel: false),
  ),
  OpDescription(
    id: 'settings.model.cancel',
    method: 'POST',
    pattern: '/api/admin/models/:kind/:id/cancel',
    summary:
        'Cancel a running model download (partial files are kept and resumed '
        'next time). Undo restarts the download.',
    risk: OpRisk.write,
    params: _modelRef,
    undo: settingsModelDownloadUndo(kit, cancel: true),
  ),
  OpDescription(
    id: 'settings.model.link',
    method: 'POST',
    pattern: '/api/admin/models/:kind/:id/link',
    summary:
        'Point the local GPT-SoVITS engine at an existing package directory '
        '(gpt-sovits only; nothing is copied). Undo restores the previous '
        'directory. Programs in that directory are run later, so the user '
        'confirms first.',
    risk: OpRisk.write,
    confirm: true,
    params: const <OpParam>[
      ..._modelRef,
      OpParam.execTarget(
        'dir',
        description: 'Absolute path of the GPT-SoVITS package.',
        required: true,
      ),
    ],
    undo: settingsModelLinkUndo(kit),
  ),
  OpDescription(
    id: 'settings.model.start',
    method: 'POST',
    pattern: '/api/admin/models/:kind/:id/start',
    summary:
        'Start the local GPT-SoVITS / Irodori TTS server. Undo stops it if it '
        'was not running.',
    risk: OpRisk.write,
    params: _modelRef,
    undo: settingsModelServerUndo(kit),
  ),
  OpDescription(
    id: 'settings.model.stop',
    method: 'POST',
    pattern: '/api/admin/models/:kind/:id/stop',
    summary:
        'Stop the local GPT-SoVITS / Irodori TTS server. Undo starts it again '
        'if it was running.',
    risk: OpRisk.write,
    params: _modelRef,
    undo: settingsModelServerUndo(kit),
  ),
  const OpDescription(
    id: 'settings.model.delete',
    method: 'DELETE',
    pattern: '/api/admin/models/:kind/:id',
    summary:
        'Delete a downloaded model\'s files (a user-linked directory is only '
        'forgotten, not deleted). Cannot be undone; re-downloading is large.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      ..._modelRef,
      OpParam.userGate(
        'confirm',
        description: 'User confirmed deleting the model files.',
      ),
    ],
  ),
];

// ── 朗读声音 ─────────────────────────────────────────────────────────────

const OpParam _voiceRef = OpParam.string(
  'id',
  description: 'Voice id (or exact name) from settings.voice.list.',
  required: true,
  inPath: true,
);

List<OpDescription> _voiceOps(OpDescribeKit kit) => <OpDescription>[
  const OpDescription(
    id: 'settings.voice.list',
    method: 'GET',
    pattern: '/api/admin/voices',
    summary:
        'List text-to-speech voice presets, the default voice and the speech '
        'speed (secret parameters only by name).',
  ),
  const OpDescription(
    id: 'settings.voice.engine.list',
    method: 'GET',
    pattern: '/api/admin/voices/engines',
    summary: 'List available TTS engines and the parameters each accepts.',
  ),
  OpDescription(
    id: 'settings.voice.add',
    method: 'POST',
    pattern: '/api/admin/voices',
    summary:
        'Add a TTS voice preset for an engine. Secret parameters (API keys) '
        'cannot be set here: the user must enter them on the voice settings '
        'page. Undo deletes the preset and restores the previous default.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'engine',
        description: 'Engine id from settings.voice.engine.list.',
        required: true,
      ),
      OpParam.string('name', description: 'Preset name.'),
      OpParam.string(
        'group',
        description: 'Group shown in voice lists, e.g. a series title.',
      ),
      OpParam.object(
        'params',
        description:
            'Non-secret engine parameters by key (from settings.voice.engine.list).',
      ),
      OpParam.boolean('use', description: 'Make it the default voice.'),
    ],
    undo: _voiceAddUndo(kit),
  ),
  OpDescription(
    id: 'settings.voice.update',
    method: 'PUT',
    pattern: '/api/admin/voices/:id',
    summary:
        'Change a voice preset\'s name, group or non-secret parameters (empty '
        'value removes a parameter). Undo restores the previous values.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _voiceRef,
      OpParam.string('name', description: 'New name.'),
      OpParam.string(
        'group',
        description: 'New group; an empty string removes it from its group.',
      ),
      OpParam.object(
        'params',
        description: 'Non-secret engine parameters to change, by key.',
      ),
      OpParam.boolean(
        'regenerate',
        description: 'Invalidate cached audio of this voice.',
      ),
    ],
    undo: _voiceUpdateUndo(kit),
  ),
  OpDescription(
    id: 'settings.voice.activate',
    method: 'POST',
    pattern: '/api/admin/voices/:id/activate',
    summary: 'Make a voice preset the default. Undo restores the old default.',
    risk: OpRisk.write,
    params: const <OpParam>[_voiceRef],
    undo: kit.snapshotUndo(
      ownedFields: const <String>{'activePresetId'},
      aroundRun: capturePreferenceWrites(kit),
      read: (Map<String, String> params) async => _voices(kit).activePresetId,
      captureExtra: (CtlCall call) async => <String, Object?>{
        'oldSelected': _voices(kit).hasSelectedVoice,
      },
      newValue: (CtlCall call, Object? result) => _voices(kit).activePresetId,
      recordExtra:
          (CtlCall call, Map<String, Object?> before, Object? result) =>
              <String, Object?>{'newSelected': _voices(kit).hasSelectedVoice},
      restore: preferenceRestore(kit, (
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        final TtsPresetStore store = _voices(kit);
        final String? old = payload['old'] as String?;
        final Object? oldSelected = payload['oldSelected'];
        final Object? newSelected = payload['newSelected'];
        if (!fields.contains('activePresetId') ||
            oldSelected is! bool ||
            newSelected is! bool ||
            store.activePresetId != payload['new'] ||
            store.hasSelectedVoice != newSelected ||
            (old != null &&
                !store.loadPresets().any((TtsVoicePreset p) => p.id == old))) {
          return const OpUndoOutcome.superseded();
        }
        await store.restoreActiveSelection((id: old, selected: oldSelected));
        return const OpUndoOutcome.done();
      }),
    ),
  ),
  const OpDescription(
    id: 'settings.voice.delete',
    method: 'DELETE',
    pattern: '/api/admin/voices/:id',
    summary:
        'Delete a voice preset, its stored secrets and its imported reference '
        'audio. Cannot be undone.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      _voiceRef,
      OpParam.userGate(
        'confirm',
        description: 'User confirmed deleting the voice.',
      ),
    ],
  ),
  const OpDescription(
    id: 'settings.voice.voices',
    method: 'GET',
    pattern: '/api/admin/voices/:id/voices',
    summary:
        'List the speaker voices the preset\'s engine offers (Edge, system '
        'voices…), to pick a value for its voice parameter.',
    params: <OpParam>[_voiceRef],
  ),
  OpDescription(
    id: 'settings.voice.speed',
    method: 'PUT',
    pattern: '/api/admin/tts/speed',
    summary:
        'Set the text-to-speech playback speed (same range as the audiobook '
        'speed slider). Undo restores the old speed.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.number(
        'speed',
        description: 'Speed multiplier, e.g. 1.25.',
        required: true,
      ),
    ],
    undo: kit.snapshotUndo(
      ownedFields: const <String>{'speed'},
      aroundRun: capturePreferenceWrites(kit),
      read: (Map<String, String> params) async => _voices(kit).speed,
      newValue: (CtlCall call, Object? result) =>
          result is Map ? result['speed'] : null,
      restore: preferenceRestore(kit, (
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        final TtsPresetStore store = _voices(kit);
        if (!fields.contains('speed') || store.speed != payload['new']) {
          return const OpUndoOutcome.superseded();
        }
        await store.setSpeed((payload['old']! as num).toDouble());
        return const OpUndoOutcome.done();
      }),
    ),
  ),
];

TtsPresetStore _voices(OpDescribeKit kit) =>
    TtsPresetStore(kit.context.preferences);

OpUndo _voiceUpdateUndo(OpDescribeKit kit) => _editedFieldsUndo(
  kit,
  ownedFields: const <String>{'name', 'group', 'params', 'revision'},
  snapshot: (String id) {
    final TtsVoicePreset voice = resolveCtlTtsPreset(
      _voices(kit).loadPresets(),
      id,
    );
    return <String, Object?>{
      'id': voice.id,
      'name': voice.name,
      'group': voice.group,
      'params': voice.params,
      'revision': voice.revision,
    };
  },
  apply: (String id, Map<String, Object?> patch) async {
    final TtsPresetStore store = _voices(kit);
    final List<TtsVoicePreset> presets = store.loadPresets();
    final TtsVoicePreset target = resolveCtlTtsPreset(presets, id);
    final Map<String, String> params = Map<String, String>.of(target.params);
    for (final MapEntry<Object?, Object?> entry
        in (patch['params'] as Map? ?? const <Object?, Object?>{}).entries) {
      if (entry.value == null) {
        params.remove(entry.key);
      } else {
        params[entry.key! as String] = entry.value! as String;
      }
    }
    final TtsVoicePreset updated = target.copyWith(
      name: patch['name'] as String?,
      group: patch['group'] as String?,
      revision: patch['revision'] as int?,
      params: params,
    );
    await store.savePresets(<TtsVoicePreset>[
      for (final TtsVoicePreset p in presets) p.id == id ? updated : p,
    ]);
  },
);

OpUndo _voiceAddUndo(OpDescribeKit kit) => opCustomUndo(
  ownedFields: const <String>{'preset', 'activePresetId'},
  aroundRun: capturePreferenceWrites(
    kit,
    record: (Map<String, Object?> before, Object? result) {
      final Map<Object?, Object?> voice = (result! as Map)['voice']! as Map;
      final String id = voice['id']! as String;
      final TtsPresetStore store = _voices(kit);
      before['id'] = id;
      before['selected'] = store.activePresetId == id;
      before['newSelected'] = store.hasSelectedVoice;
      before['digest'] = _digest(
        resolveCtlTtsPreset(store.loadPresets(), id).toJson(),
      );
    },
  ),
  capture: (CtlCall call) async => <String, Object?>{
    'oldActive': _voices(kit).activePresetId,
    'oldSelected': _voices(kit).hasSelectedVoice,
  },
  payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
      before,
  restore: preferenceRestore(kit, (
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final String id = payload['id']! as String;
    final TtsPresetStore store = _voices(kit);
    final List<TtsVoicePreset> presets = store.loadPresets();
    final String? previous = payload['oldActive'] as String?;
    final bool selected = payload['selected'] == true;
    final Object? oldSelected = payload['oldSelected'];
    final Object? newSelected = payload['newSelected'];
    if (!fields.contains('preset') ||
        (selected &&
            (!fields.contains('activePresetId') ||
                oldSelected is! bool ||
                newSelected is! bool ||
                store.hasSelectedVoice != newSelected)) ||
        _digest(resolveCtlTtsPreset(presets, id).toJson()) !=
            payload['digest'] ||
        (store.activePresetId == id) != selected ||
        store.loadMediaVoices().forgetPreset(id) ||
        (selected &&
            previous != null &&
            !presets.any((TtsVoicePreset p) => p.id == previous))) {
      return const OpUndoOutcome.superseded();
    }
    if (selected) {
      await store.restoreActiveSelection((
        id: previous,
        selected: oldSelected! as bool,
      ));
    }
    await store.savePresets(<TtsVoicePreset>[
      for (final TtsVoicePreset p in presets)
        if (p.id != id) p,
    ]);
    return const OpUndoOutcome.done();
  }, mergeFields: true),
);

// ── 后台任务 ─────────────────────────────────────────────────────────────

List<OpDescription> _taskOps() => const <OpDescription>[
  OpDescription(
    id: 'task.list',
    method: 'GET',
    pattern: '/api/admin/tasks',
    summary:
        'List recent settings background tasks (app update download / install, '
        'Plex sign-in, backup import…) with their state.',
    params: <OpParam>[
      OpParam.string(
        'kind',
        description: 'Task kind or kind prefix, e.g. update.',
      ),
    ],
  ),
  OpDescription(
    id: 'task.get',
    method: 'GET',
    pattern: '/api/admin/tasks/:id',
    summary:
        'Read one background task; optionally wait up to N seconds for it to '
        'finish.',
    params: <OpParam>[
      OpParam.string(
        'id',
        description: 'Task id from task.list or from the call that started it.',
        required: true,
        inPath: true,
      ),
      OpParam.integer(
        'wait',
        description: 'Seconds to wait for completion (0–600).',
      ),
    ],
  ),
  OpDescription(
    id: 'task.cancel',
    method: 'POST',
    pattern: '/api/admin/tasks/:id/cancel',
    summary:
        'Cancel a running background task (refused once it is committing). '
        'A cancelled task cannot be resumed.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.string(
        'id',
        description: 'Task id from task.list.',
        required: true,
        inPath: true,
      ),
    ],
  ),
];

// ── 通用私有形态 ─────────────────────────────────────────────────────────

Map<String, String> _params(Map<String, Object?> payload) =>
    (payload['params']! as Map).cast<String, String>();

String _digest(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

/// 名称会变，用稳定 id 定位；只存本次确实改动的字段，嵌套参数细到参数名。
OpUndo _editedFieldsUndo(
  OpDescribeKit kit, {
  required Set<String> ownedFields,
  required Map<String, Object?> Function(String ref) snapshot,
  required Future<void> Function(String id, Map<String, Object?> patch) apply,
}) => OpUndo(
  ownedFields: ownedFields,
  aroundRun: capturePreferenceWrites(
    kit,
    record: (Map<String, Object?> before, Object? result) {
      before['written'] = snapshot(before['id']! as String);
    },
  ),
  capture: (CtlCall call) async {
    final Map<String, Object?> row = snapshot(call.params['id']!);
    return <String, Object?>{
      'id': row['id'],
      'old': <String, Object?>{for (final String f in ownedFields) f: row[f]},
    };
  },
  record: (CtlCall call, Map<String, Object?> before, Object? result) {
    final Map<String, Object?> now =
        before.remove('written')! as Map<String, Object?>;
    final Map<Object?, Object?> previous = before['old']! as Map;
    final Map<String, Object?> old = <String, Object?>{};
    final Map<String, Object?> after = <String, Object?>{};
    for (final String key in ownedFields) {
      if (OpDescribeKit.sameJson(previous[key], now[key])) continue;
      if (previous[key] is Map && now[key] is Map) {
        final Map<Object?, Object?> a = previous[key]! as Map;
        final Map<Object?, Object?> b = now[key]! as Map;
        final Iterable<String> diff = <String>{
          ...a.keys.cast<String>(),
          ...b.keys.cast<String>(),
        }.where((String k) => a[k] != b[k]);
        old[key] = <String, Object?>{for (final String k in diff) k: a[k]};
        after[key] = <String, Object?>{for (final String k in diff) k: b[k]};
      } else {
        old[key] = previous[key];
        after[key] = now[key];
      }
    }
    return OpUndoRecord(
      payload: <String, Object?>{...before, 'old': old, 'new': after},
      before: _shortDisplay(old),
      after: _shortDisplay(after),
    );
  },
  restore: preferenceRestore(kit, (
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final String id = payload['id']! as String;
    final Map<String, Object?> current = snapshot(id);
    if (current['id'] != id) return const OpUndoOutcome.superseded();
    final Map<Object?, Object?> after = payload['new']! as Map;
    final Map<Object?, Object?> old = payload['old']! as Map;
    final Map<String, Object?> patch = <String, Object?>{};
    for (final String key in fields) {
      if (!after.containsKey(key)) continue;
      final Object? expected = after[key];
      if (expected is Map) {
        final Map<Object?, Object?> actual = current[key]! as Map;
        final Map<Object?, Object?> previous = old[key]! as Map;
        if (expected.keys.any((Object? k) => expected[k] != actual[k])) {
          return const OpUndoOutcome.superseded();
        }
        patch[key] = <String, Object?>{
          for (final String k in expected.keys.cast<String>()) k: previous[k],
        };
      } else {
        if (current[key] != expected) return const OpUndoOutcome.superseded();
        patch[key] = old[key];
      }
    }
    if (patch.isNotEmpty) await apply(id, patch);
    return const OpUndoOutcome.done();
  }, mergeFields: true),
);

String? _shortDisplay(Object? value) {
  if (value == null) return null;
  final String text = value is String ? value : jsonEncode(value);
  return text.length > 200 ? '${text.substring(0, 200)}…' : text;
}
