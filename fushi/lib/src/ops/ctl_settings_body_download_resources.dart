import 'package:flutter/widgets.dart';
import 'package:fushi/src/models/module_id.dart' show ModuleId;
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/pages/implementations/bt_site_settings_section.dart'
    show btSiteProbeErrorMessage;
import 'package:fushi/src/pages/implementations/video_download_resource_settings_section.dart';
import 'package:fushi/src/ops/ctl_settings_body_video_providers.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/ctl_settings_values.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_engine/media/torrent/bt_site_parser_rule.dart';
import 'package:fushi_engine/media/torrent/bt_site_probe.dart';
import 'package:fushi_engine/media/torrent/torznab_client.dart';
import 'package:fushi_engine/media/video/library/video_download_path_mapping.dart';
import 'package:fushi_engine/media/video/subtitle/open_subtitles_client.dart';

/// 下载中心两段外部配置（`VideoDownloadResourceSettingsSection` 的 torznab / downloadRouting）在
/// 控制通道上的条目。写入走页面同一个 [AppVideoDownloadResourceSettingsStore]，字段校验走页面同一份
/// `torznabConfigFromFields` / `videoDownloadPathMappingFromFields`——校验不过不写，报原因。
List<CtlBodyPage> buildCtlDownloadResourceBodyPages() => <CtlBodyPage>[
  _torznabPage(),
  _downloadRoutingPage(),
];

AppVideoDownloadResourceSettingsStore _store(SettingsContext c) =>
    AppVideoDownloadResourceSettingsStore(c.appModel);

Map<String, Object?> _torznabRecord(TorznabIndexerConfig config) =>
    <String, Object?>{
      'id': config.id,
      'name': config.name,
      'endpoint': config.endpoint.toString(),
      'enabled': config.enabled,
      'priority': config.priority,
      'categories': config.categories,
      'allowInsecureHttp': config.allowInsecureHttp,
      'apiKey': redactCtlSecret(config.apiKey),
    };

List<TorznabIndexerConfig> _torznabConfigs(SettingsContext c) =>
    c.appModel.prefsRepo.videoResourceTorznabConfigs;

/// 字段 → 索引器配置（与页面同一份校验）；不合法抛 [ArgumentError] 说明哪项错。
TorznabIndexerConfig _buildTorznab({
  required String id,
  required String name,
  required String endpoint,
  required String apiKey,
  required bool enabled,
  required String priority,
  required String categories,
  required bool allowInsecureHttp,
}) {
  if (name.trim().isEmpty) throw ArgumentError('name 不能为空');
  if (int.tryParse(priority.trim()) == null) {
    throw ArgumentError('priority 必须是整数，收到「$priority」');
  }
  final TorznabIndexerConfig? config = torznabConfigFromFields(
    id: id,
    name: name,
    endpoint: endpoint,
    apiKey: apiKey,
    enabled: enabled,
    priority: priority,
    categories: categories,
    allowInsecureHttp: allowInsecureHttp,
  );
  if (config != null) return config;
  final bool categoriesOk =
      categories.trim().isEmpty ||
      categories
          .split(',')
          .every((String raw) => (int.tryParse(raw.trim()) ?? -1) >= 0);
  throw ArgumentError(
    categoriesOk
        ? '${t.video_external_endpoint_invalid}（须为 https 或 loopback、不带 query；'
              'http 需 insecure_http=true）'
        : t.video_external_categories_invalid,
  );
}

TorznabIndexerConfig _requireTorznab(SettingsContext c, String id) {
  for (final TorznabIndexerConfig config in _torznabConfigs(c)) {
    if (config.id == id) return config;
  }
  throw ArgumentError('没有 id 为「$id」的 Torznab 索引器');
}

CtlBodyPage _torznabPage() => CtlBodyPage(
  breadcrumb: ctlServicesCrumb(t.video_torznab_settings_title),
  requiresModules: const <ModuleId>[ModuleId.services],
  visible: ctlResourcesAvailable,
  items: <SettingsItem>[
    SettingsCustomItem(
      id: 'services.torznab.cli.indexers',
      builder: (SettingsContext _) => const SizedBox.shrink(),
      searchTitle: t.video_torznab_settings_title,
      cliList: SettingsCliList(
        fields: _torznabFields,
        list: (SettingsContext c) async => <Map<String, Object?>>[
          for (final TorznabIndexerConfig config in _torznabConfigs(c))
            _torznabRecord(config),
        ],
        add: (SettingsContext c, Map<String, String> fields) async {
          if ((fields['endpoint'] ?? '').trim().isEmpty) {
            throw ArgumentError('缺少字段 endpoint');
          }
          final TorznabIndexerConfig config = _buildTorznab(
            id: newVideoExternalRecordId('torznab'),
            name: fields['name'] ?? '',
            endpoint: fields['endpoint']!,
            apiKey: fields['api_key'] ?? '',
            enabled: ctlBoolField(fields, 'enabled', true),
            priority: fields['priority'] ?? '100',
            categories: fields['categories'] ?? '',
            allowInsecureHttp: ctlBoolField(fields, 'insecure_http', false),
          );
          await _store(c).saveTorznabConfigs(<TorznabIndexerConfig>[
            ..._torznabConfigs(c),
            config,
          ]);
          return _torznabRecord(config);
        },
        update:
            (SettingsContext c, String id, Map<String, String> fields) async {
              final TorznabIndexerConfig old = _requireTorznab(c, id);
              final TorznabIndexerConfig next = _buildTorznab(
                id: old.id,
                name: fields['name'] ?? old.name,
                endpoint: fields['endpoint'] ?? old.endpoint.toString(),
                apiKey: fields['api_key'] ?? old.apiKey,
                enabled: ctlBoolField(fields, 'enabled', old.enabled),
                priority: fields['priority'] ?? '${old.priority}',
                categories: fields['categories'] ?? old.categories.join(','),
                allowInsecureHttp: ctlBoolField(
                  fields,
                  'insecure_http',
                  old.allowInsecureHttp,
                ),
              );
              await _store(c).saveTorznabConfigs(<TorznabIndexerConfig>[
                for (final TorznabIndexerConfig config in _torznabConfigs(c))
                  config.id == id ? next : config,
              ]);
              return _torznabRecord(next);
            },
        remove: (SettingsContext c, String id) async {
          _requireTorznab(c, id);
          await _store(c).saveTorznabConfigs(<TorznabIndexerConfig>[
            for (final TorznabIndexerConfig config in _torznabConfigs(c))
              if (config.id != id) config,
          ]);
        },
      ),
    ),
  ],
);

Map<String, Object?> _mappingRecord(VideoDownloadBackendPathMappingConfig m) =>
    <String, Object?>{
      'id': videoDownloadPathMappingId(m),
      'backendProfileId': m.backendProfileId,
      'remoteRoot': m.remoteRoot,
      'localRoot': m.localRoot,
    };

List<VideoDownloadBackendPathMappingConfig> _mappings(SettingsContext c) =>
    c.appModel.prefsRepo.videoDownloadBackendPathMappings;

VideoDownloadBackendPathMappingConfig _buildMapping({
  required String profile,
  required String remote,
  required String local,
}) {
  final VideoDownloadBackendPathMappingConfig? mapping =
      videoDownloadPathMappingFromFields(
        backendProfileId: profile,
        remoteRoot: remote,
        localRoot: local,
      );
  if (mapping == null) {
    throw ArgumentError(
      '${t.video_download_path_mapping_invalid}（profile / remote_root 不能为空，'
      'local_root 必须是绝对路径）',
    );
  }
  return mapping;
}

void _requireUniqueMapping(
  List<VideoDownloadBackendPathMappingConfig> others,
  VideoDownloadBackendPathMappingConfig mapping,
) {
  final String id = videoDownloadPathMappingId(mapping);
  if (others.any(
    (VideoDownloadBackendPathMappingConfig m) =>
        videoDownloadPathMappingId(m) == id,
  )) {
    throw ArgumentError('已有同一后端 profile + 远端根的映射「$id」');
  }
}

VideoDownloadBackendPathMappingConfig _requireMapping(
  SettingsContext c,
  String id,
) {
  for (final VideoDownloadBackendPathMappingConfig m in _mappings(c)) {
    if (videoDownloadPathMappingId(m) == id) return m;
  }
  throw ArgumentError('没有 id 为「$id」的路径映射');
}

/// 目标视频来源的写法：`none` / 空串 = 不指定；否则是本机可用视频来源的 id。
Future<void> _writeTargetSource(SettingsContext c, String raw) async {
  final String value = raw.trim();
  if (value.isEmpty || value.toLowerCase() == 'none') {
    await _store(c).saveTargetSourceId(null);
    return;
  }
  final int? id = int.tryParse(value);
  final VideoDownloadResourceSettingsSnapshot snapshot = await _store(
    c,
  ).loadResources();
  final bool known = snapshot.managedVideoSources.any(
    (ManagedVideoSourceOption s) => s.id == id,
  );
  if (id == null || !known) {
    final String options = snapshot.managedVideoSources
        .map((ManagedVideoSourceOption s) => '${s.id}（${s.label}）')
        .join('、');
    throw ArgumentError(
      '「$value」不是可用的本机视频来源；可选：none'
      '${options.isEmpty ? '' : '、$options'}',
    );
  }
  await _store(c).saveTargetSourceId(id);
}

Future<Object?> _targetSourceCandidates(
  SettingsContext c,
  Map<String, String> args,
) async {
  final VideoDownloadResourceSettingsSnapshot snapshot = await _store(
    c,
  ).loadResources();
  return <String, Object?>{
    'current': snapshot.targetSourceId?.toString() ?? 'none',
    'candidates': <Map<String, Object?>>[
      <String, Object?>{
        'value': 'none',
        'label': t.video_download_target_source_none,
      },
      for (final ManagedVideoSourceOption s in snapshot.managedVideoSources)
        <String, Object?>{
          'value': '${s.id}',
          'label': s.label,
          'rootPath': s.rootPath,
        },
    ],
  };
}

CtlBodyPage _downloadRoutingPage() => CtlBodyPage(
  breadcrumb: '${t.nav_downloads} › ${t.settings_downloads_routing_title}',
  requiresModules: const <ModuleId>[ModuleId.browse],
  items: <SettingsItem>[
    SettingsCustomItem(
      id: 'downloads.routing.cli.path_mappings',
      builder: (SettingsContext _) => const SizedBox.shrink(),
      searchTitle: t.video_download_path_mappings_title,
      cliList: SettingsCliList(
        fields: const <SettingsCliParam>[
          SettingsCliParam(
            'profile',
            help: '下载后端 profile id；add 时省略 = 用当前后端（互联设备 / 外接 qB）推导出的 id',
            required: false,
          ),
          SettingsCliParam('remote_root', help: '后端看到的远端根路径', required: false),
          SettingsCliParam(
            'local_root',
            help: '本机对应的绝对路径',
            required: false,
            path: true,
          ),
        ],
        list: (SettingsContext c) async => <Map<String, Object?>>[
          for (final VideoDownloadBackendPathMappingConfig m in _mappings(c))
            _mappingRecord(m),
        ],
        add: (SettingsContext c, Map<String, String> fields) async {
          String profile = fields['profile'] ?? '';
          if (profile.trim().isEmpty) {
            profile = (await _store(
              c,
            ).loadResources()).suggestedBackendProfileId;
          }
          final VideoDownloadBackendPathMappingConfig mapping = _buildMapping(
            profile: profile,
            remote: fields['remote_root'] ?? '',
            local: fields['local_root'] ?? '',
          );
          final List<VideoDownloadBackendPathMappingConfig> current = _mappings(
            c,
          );
          _requireUniqueMapping(current, mapping);
          await _store(c).savePathMappings(
            <VideoDownloadBackendPathMappingConfig>[...current, mapping],
          );
          return _mappingRecord(mapping);
        },
        update:
            (SettingsContext c, String id, Map<String, String> fields) async {
              final VideoDownloadBackendPathMappingConfig old = _requireMapping(
                c,
                id,
              );
              final VideoDownloadBackendPathMappingConfig next = _buildMapping(
                profile: fields['profile'] ?? old.backendProfileId,
                remote: fields['remote_root'] ?? old.remoteRoot,
                local: fields['local_root'] ?? old.localRoot,
              );
              final List<VideoDownloadBackendPathMappingConfig> others =
                  <VideoDownloadBackendPathMappingConfig>[
                    for (final VideoDownloadBackendPathMappingConfig m
                        in _mappings(c))
                      if (videoDownloadPathMappingId(m) != id) m,
                  ];
              _requireUniqueMapping(others, next);
              await _store(
                c,
              ).savePathMappings(<VideoDownloadBackendPathMappingConfig>[
                for (final VideoDownloadBackendPathMappingConfig m in _mappings(
                  c,
                ))
                  videoDownloadPathMappingId(m) == id ? next : m,
              ]);
              return _mappingRecord(next);
            },
        remove: (SettingsContext c, String id) async {
          _requireMapping(c, id);
          await _store(
            c,
          ).savePathMappings(<VideoDownloadBackendPathMappingConfig>[
            for (final VideoDownloadBackendPathMappingConfig m in _mappings(c))
              if (videoDownloadPathMappingId(m) != id) m,
          ]);
        },
      ),
    ),
    SettingsCustomItem(
      id: 'downloads.routing.cli.target_source',
      builder: (SettingsContext _) => const SizedBox.shrink(),
      searchTitle: t.video_download_target_source_title,
      cliValue: SettingsCliValue(
        read: (SettingsContext c) =>
            c.appModel.prefsRepo.videoDownloadTargetSourceId?.toString() ??
            'none',
        write: _writeTargetSource,
        help:
            'none = 不指定；或本机视频来源 id（候选见 `config run downloads.routing.cli.target_source_candidates`）',
      ),
    ),
    SettingsActionItem(
      id: 'downloads.routing.cli.target_source_candidates',
      title: '${t.video_download_target_source_title} · candidates',
      onTap: (SettingsContext c) async {
        await _targetSourceCandidates(c, const <String, String>{});
      },
      cli: const SettingsCliAction(run: _targetSourceCandidates),
    ),
  ],
);

const List<SettingsCliParam> _torznabFields = <SettingsCliParam>[
  SettingsCliParam('name', help: '索引器名称', required: false),
  SettingsCliParam(
    'endpoint',
    help:
        'Torznab API 端点（如 https://host/api/v2.0/indexers/all/results/torznab）',
    required: false,
  ),
  SettingsCliParam(
    'api_key',
    help: 'Torznab API key',
    required: false,
    secret: true,
  ),
  SettingsCliParam('enabled', help: 'true/false，默认 true', required: false),
  SettingsCliParam('priority', help: '整数，默认 100', required: false),
  SettingsCliParam(
    'categories',
    help: '逗号分隔的分类号（如 5000,5070）；空 = 不限',
    required: false,
  ),
  SettingsCliParam(
    'insecure_http',
    help: 'true/false，允许明文 http 端点，默认 false',
    required: false,
  ),
];
