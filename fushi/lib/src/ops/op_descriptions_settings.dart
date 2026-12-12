import 'package:fushi_cli/fushi_cli.dart';

import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/ops/op_preference_restore.dart';
import 'package:fushi/src/ops/settings_index.dart' show settingsIndexLinkedKeys;

/// 设置域的操作描述（spec §4.3）：设置不逐项写操作，走 schema 的四个通用操作
/// 加模块开关。值的读写都是 `ctl_settings_routes.dart` 里同一组闭包（与在设置页
/// 拨开关等价）；机密项沿用 `isCtlSecretSetting`——读回脱敏、AI 写不进去
/// （路由要求机密值只能经 stdin / 环境变量，模型给的值一律按命令行值拒绝）。
List<OpDescription> describeSettingsOps(OpDescribeKit kit) => <OpDescription>[
  const OpDescription(
    id: 'settings.search',
    method: 'GET',
    pattern: '/api/admin/settings',
    summary:
        'Search app settings by keyword (matches id, title and breadcrumb). '
        'Returns key, title, section, type, current value and allowed options.',
    params: <OpParam>[
      OpParam.string(
        'search',
        description:
            'Keyword in the UI language or English, e.g. "subtitle size".',
      ),
      OpParam.string(
        'kind',
        description: 'Row kind filter; default value.',
        enumValues: <String>[
          'value',
          'action',
          'status',
          'list',
          'custom',
          'all',
        ],
      ),
      OpParam.boolean(
        'all',
        description: 'Include rows hidden on this platform / state.',
      ),
    ],
  ),
  const OpDescription(
    id: 'settings.get',
    method: 'GET',
    pattern: '/api/admin/settings/:key',
    summary: 'Read one setting by key (value, options, range, default).',
    params: <OpParam>[
      OpParam.string(
        'key',
        description: 'Setting key from settings.search.',
        required: true,
        inPath: true,
      ),
    ],
  ),
  OpDescription(
    id: 'settings.set',
    method: 'PUT',
    pattern: '/api/admin/settings/:key',
    summary:
        'Change one setting, exactly like changing it on the settings page. '
        'Value is a bool / number / option token or label / text.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'key',
        description: 'Setting key from settings.search.',
        required: true,
        inPath: true,
      ),
      OpParam.string(
        'value',
        description:
            'New value (true/false, number, option token or label, text).',
        required: true,
      ),
    ],
    // 写一项会联动改掉别的项时（选主题会关掉正在生效的取色开关），撤销把联动项
    // 一并写回。
    undo: _settingUndo(kit),
  ),
  OpDescription(
    id: 'settings.reset',
    method: 'POST',
    pattern: '/api/admin/settings/:key/reset',
    summary: 'Reset one setting to its default value.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'key',
        description: 'Setting key.',
        required: true,
        inPath: true,
      ),
    ],
    undo: _settingUndo(kit),
  ),
  const OpDescription(
    id: 'settings.run',
    method: 'POST',
    pattern: '/api/admin/settings/:key/run',
    summary:
        'Run an action row of the settings page (clear cache, test connection, '
        'rebuild index…). Only rows listed with kind=action and runnable=true.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.string(
        'key',
        description: 'Action row key.',
        required: true,
        inPath: true,
      ),
      OpParam.object(
        'args',
        description:
            'Parameters the action row declares (see "params" in settings.get). '
            'Sent as body.args, the same shape the direct route reads.',
      ),
      OpParam.userGate(
        'confirm',
        description: 'User confirmed a destructive action.',
      ),
    ],
  ),
  const OpDescription(
    id: 'modules.list',
    method: 'GET',
    pattern: '/api/admin/modules',
    summary:
        'List feature modules (books, manga, video, music, games…) and whether each is on.',
  ),
  OpDescription(
    id: 'modules.set',
    method: 'PUT',
    pattern: '/api/admin/modules/:id',
    summary: 'Turn a feature module on or off.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'id',
        description: 'Module id from modules.list.',
        required: true,
        inPath: true,
      ),
      OpParam.boolean('enabled', description: 'true = on.', required: true),
    ],
    undo: kit.snapshotUndo(
      read: (Map<String, String> params) => _moduleEnabled(kit, params),
      ownedFields: const <String>{'enabled'},
      aroundRun: capturePreferenceWrites(kit),
      restore: preferenceRestore(kit, (
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        final Map<String, String> params = (payload['params']! as Map)
            .cast<String, String>();
        final Object? actual = await _moduleEnabled(kit, params);
        if (!fields.contains('enabled') || actual != payload['new']) {
          return const OpUndoOutcome.superseded();
        }
        if (actual != payload['old']) {
          await kit.callRoute(
            'PUT',
            '/api/admin/modules/:id',
            params: params,
            body: <String, Object?>{'enabled': payload['old']},
          );
        }
        return const OpUndoOutcome.done();
      }),
      newValue: (CtlCall call, Object? result) =>
          result is Map ? result['enabled'] : call.body['enabled'],
    ),
  ),
];

Future<Object?> _moduleEnabled(OpDescribeKit kit, Map<String, String> params) =>
    kit.readListField(
      pattern: '/api/admin/modules',
      listKey: 'modules',
      id: params['id']!,
      field: 'enabled',
    );

/// 主题与被关掉的取色开关是同一次写入。先检查全部联动项，再写任一项，
/// 否则用户后来打开的另一个开关会被选择主题的联动逻辑关掉。
OpUndo _settingUndo(OpDescribeKit kit) {
  Future<Object?> value(String key) async {
    final Object? current = await kit.callRoute(
      'GET',
      '/api/admin/settings/:key',
      params: <String, String>{'key': key},
    );
    return current is Map ? current['value'] : null;
  }

  Future<void> apply(String key, Object? old) async {
    await kit.callRoute(
      'PUT',
      '/api/admin/settings/:key',
      params: <String, String>{'key': key},
      body: <String, Object?>{'value': old},
    );
  }

  return kit.snapshotUndo(
    ownedFields: const <String>{'value', 'linked'},
    read: (Map<String, String> params) => value(params['key']!),
    newValue: (CtlCall call, Object? result) =>
        result is Map ? result['value'] : null,
    captureExtra: (CtlCall call) async => <String, Object?>{
      'linked': <String, Object?>{
        for (final String key in settingsIndexLinkedKeys(call.params['key']!))
          key: await value(key),
      },
    },
    aroundRun: (Future<Object?> Function() run, Map<String, Object?> before) =>
        capturePreferenceWrites(kit)(() async {
          final Object? result = await run();
          before['linkedAfter'] = <String, Object?>{
            for (final String key
                in (before['linked']! as Map).keys.cast<String>())
              key: await value(key),
          };
          return result;
        }, before),
    restore: preferenceRestore(kit, (
      Map<String, Object?> payload,
      Set<String> fields,
    ) async {
      final String key = (payload['params']! as Map)['key']! as String;
      final Map<Object?, Object?> linked = payload['linked']! as Map;
      final Map<Object?, Object?> expected = payload['linkedAfter']! as Map;
      if (!fields.contains('value') ||
          (!fields.contains('linked') &&
              settingsIndexLinkedKeys(key).isNotEmpty) ||
          !OpDescribeKit.sameJson(await value(key), payload['new'])) {
        return const OpUndoOutcome.superseded();
      }
      for (final String name in settingsIndexLinkedKeys(key)) {
        if (!expected.containsKey(name) ||
            !linked.containsKey(name) ||
            !OpDescribeKit.sameJson(await value(name), expected[name])) {
          return const OpUndoOutcome.superseded();
        }
      }
      if (!OpDescribeKit.sameJson(payload['old'], payload['new'])) {
        await apply(key, payload['old']);
      }
      for (final String name in settingsIndexLinkedKeys(key)) {
        if (!OpDescribeKit.sameJson(linked[name], expected[name])) {
          await apply(name, linked[name]);
        }
      }
      return const OpUndoOutcome.done();
    }),
  );
}
