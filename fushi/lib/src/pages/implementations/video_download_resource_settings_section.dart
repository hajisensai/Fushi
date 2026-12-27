import 'dart:async';
import 'dart:io';

import 'package:fushi/src/media/downloads/download_preferences.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/media/torrent/torznab_client.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/library/video_download_path_mapping.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/source_toggle_section.dart';
import 'package:fushi/src/pages/implementations/video_external_provider_settings_section.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/settings/settings_schema_widgets.dart'
    show SettingsSectionFooter;
import 'package:fushi/src/settings/settings_search.dart';
import 'package:fushi_core/fushi_core.dart';

@immutable
class ManagedVideoSourceOption {
  const ManagedVideoSourceOption({
    required this.id,
    required this.label,
    required this.rootPath,
  });

  final int id;
  final String label;
  final String rootPath;
}

@immutable
class VideoDownloadResourceSettingsSnapshot {
  const VideoDownloadResourceSettingsSnapshot({
    this.torznabConfigs = const <TorznabIndexerConfig>[],
    this.pathMappings = const <VideoDownloadBackendPathMappingConfig>[],
    this.managedVideoSources = const <ManagedVideoSourceOption>[],
    this.targetSourceId,
    this.suggestedBackendProfileId = '',
  });

  final List<TorznabIndexerConfig> torznabConfigs;
  final List<VideoDownloadBackendPathMappingConfig> pathMappings;
  final List<ManagedVideoSourceOption> managedVideoSources;
  final int? targetSourceId;
  final String suggestedBackendProfileId;
}

abstract interface class VideoDownloadResourceSettingsStore {
  Future<VideoDownloadResourceSettingsSnapshot> loadResources();

  Future<void> saveTorznabConfigs(List<TorznabIndexerConfig> configs);

  Future<void> savePathMappings(
    List<VideoDownloadBackendPathMappingConfig> mappings,
  );

  Future<void> saveTargetSourceId(int? sourceId);
}

class AppVideoDownloadResourceSettingsStore
    implements VideoDownloadResourceSettingsStore {
  const AppVideoDownloadResourceSettingsStore(this.appModel);

  final AppModel appModel;

  @override
  Future<VideoDownloadResourceSettingsSnapshot> loadResources() async {
    final List<MediaSourceRow> rows = await appModel.database
        .getMediaSourcesByKind('video');
    final List<ManagedVideoSourceOption> sources = <ManagedVideoSourceOption>[];
    for (final MediaSourceRow row in rows) {
      if (row.transport != 'local' || !p.isAbsolute(row.rootPath)) continue;
      if (!await Directory(row.rootPath).exists()) continue;
      sources.add(
        ManagedVideoSourceOption(
          id: row.id,
          label: row.label,
          rootPath: row.rootPath,
        ),
      );
    }
    final int? storedTarget = appModel.prefsRepo.videoDownloadTargetSourceId;
    final int? target =
        sources.any(
          (ManagedVideoSourceOption source) => source.id == storedTarget,
        )
        ? storedTarget
        : null;
    final QbConnectionConfig torrentConfig = effectiveTorrentConfig(
      appModel.prefsRepo.qbConnectionConfig,
    );
    String suggestedBackendProfileId = '';
    try {
      suggestedBackendProfileId = buildVideoDownloadBackendIdentity(
        config: torrentConfig,
        // 路径映射只对「下载器不在本机」的后端有意义：互联设备或外接 qB。
        resolvedBackend:
            torrentConfig.backend == QbConnectionConfig.backendFushiHost
            ? QbConnectionConfig.backendFushiHost
            : QbConnectionConfig.backendQbittorrent,
        embeddedInstallationId: '',
      ).profileId;
    } on VideoDownloadBackendUnavailable {
      // 远端后端还没配好（没选下载设备 / 没填 qB 地址）：还没有稳定的实例身份。
    }
    return VideoDownloadResourceSettingsSnapshot(
      torznabConfigs: appModel.prefsRepo.videoResourceTorznabConfigs,
      pathMappings: appModel.prefsRepo.videoDownloadBackendPathMappings,
      managedVideoSources: sources,
      targetSourceId: target,
      suggestedBackendProfileId: suggestedBackendProfileId,
    );
  }

  @override
  Future<void> saveTorznabConfigs(List<TorznabIndexerConfig> configs) async {
    await appModel.prefsRepo.setVideoResourceTorznabConfigs(configs);
    await appModel.downloadCenter.reloadVideoDownloadPipelineRuntime();
  }

  @override
  Future<void> savePathMappings(
    List<VideoDownloadBackendPathMappingConfig> mappings,
  ) => appModel.prefsRepo.setVideoDownloadBackendPathMappings(mappings);

  @override
  Future<void> saveTargetSourceId(int? sourceId) =>
      appModel.prefsRepo.setVideoDownloadTargetSourceId(sourceId);
}

/// [VideoDownloadResourceSettingsSection] 渲染哪一段。两段归属不同设置分区（在线服务 / 下载）。
enum VideoDownloadResourceScope {
  /// 资源索引器：Torznab 索引器。用户 BT 站是独立的设置区
  /// （`bt_site_settings_section.dart`），不在这份快照里。
  torznab,

  /// 下载落盘管道：下载后端路径映射 + 下载目标视频来源。不是在线服务，留在
  /// 「下载」分区。
  downloadRouting,
}

/// 下载中心依赖的设备本地外部配置（索引器、落盘管道）。字段校验与密钥处理的规则同
/// [VideoExternalProviderSettingsSection]。
class VideoDownloadResourceSettingsSection extends ConsumerStatefulWidget {
  const VideoDownloadResourceSettingsSection({
    super.key,
    required this.scope,
    this.store,
  });

  /// 测试注入口；生产路径从 [AppModel] 构造设备本地 store。
  final VideoDownloadResourceSettingsStore? store;

  final VideoDownloadResourceScope scope;

  @override
  ConsumerState<VideoDownloadResourceSettingsSection> createState() =>
      _VideoDownloadResourceSettingsSectionState();
}

class _VideoDownloadResourceSettingsSectionState
    extends ConsumerState<VideoDownloadResourceSettingsSection>
    with StateResourceScope<VideoDownloadResourceSettingsSection> {
  VideoDownloadResourceSettingsStore? _store;
  bool _loading = true;
  bool _saveFailed = false;
  Future<void> _saveTail = Future<void>.value();
  List<_TorznabDraft> _torznab = <_TorznabDraft>[];
  List<_PathMappingDraft> _mappings = <_PathMappingDraft>[];
  List<ManagedVideoSourceOption> _sources = <ManagedVideoSourceOption>[];
  int? _targetSourceId;
  String _suggestedBackendProfileId = '';
  Timer? _torznabSaveDebounce;
  Timer? _mappingSaveDebounce;

  @override
  void initState() {
    super.initState();
    schedulePostFrame((_) => _load());
  }

  @override
  void dispose() {
    final bool flushTorznab = _torznabSaveDebounce?.isActive ?? false;
    final bool flushMappings = _mappingSaveDebounce?.isActive ?? false;
    _torznabSaveDebounce?.cancel();
    _mappingSaveDebounce?.cancel();
    if (flushTorznab) unawaited(_saveTorznabIfValid());
    if (flushMappings) unawaited(_saveMappingsIfValid());
    super.dispose();
  }

  Future<void> _load() async {
    final VideoDownloadResourceSettingsStore store =
        widget.store ??
        AppVideoDownloadResourceSettingsStore(ref.read(appProvider));
    _store = store;
    try {
      final VideoDownloadResourceSettingsSnapshot snapshot = await store
          .loadResources();
      if (!mounted) return;
      setState(() {
        _torznab = snapshot.torznabConfigs
            .map(_TorznabDraft.fromConfig)
            .toList(growable: true);
        _mappings = snapshot.pathMappings
            .map(_PathMappingDraft.fromConfig)
            .toList(growable: true);
        _sources = snapshot.managedVideoSources;
        _targetSourceId = snapshot.targetSourceId;
        _suggestedBackendProfileId = snapshot.suggestedBackendProfileId;
        _loading = false;
      });
    } on Object {
      if (mounted) {
        setState(() {
          _loading = false;
          _saveFailed = true;
        });
      }
    }
  }

  Future<void> _save(
    Future<void> Function(VideoDownloadResourceSettingsStore) task,
  ) {
    final VideoDownloadResourceSettingsStore? store = _store;
    if (store == null) return Future<void>.value();
    _saveTail = _saveTail.then((_) async {
      try {
        await task(store);
        if (mounted && _saveFailed) setState(() => _saveFailed = false);
      } on Object {
        if (mounted) setState(() => _saveFailed = true);
      }
    });
    return _saveTail;
  }

  Future<void> _saveTorznabIfValid() async {
    _torznabSaveDebounce?.cancel();
    _torznabSaveDebounce = null;
    final List<TorznabIndexerConfig> configs = <TorznabIndexerConfig>[];
    for (final _TorznabDraft draft in _torznab) {
      final TorznabIndexerConfig? config = draft.toConfig();
      if (config == null) return;
      configs.add(config);
    }
    await _save(
      (VideoDownloadResourceSettingsStore store) =>
          store.saveTorznabConfigs(configs),
    );
  }

  Future<void> _saveMappingsIfValid() async {
    _mappingSaveDebounce?.cancel();
    _mappingSaveDebounce = null;
    final List<VideoDownloadBackendPathMappingConfig> mappings =
        <VideoDownloadBackendPathMappingConfig>[];
    for (final _PathMappingDraft draft in _mappings) {
      final VideoDownloadBackendPathMappingConfig? mapping = draft.toConfig();
      if (mapping == null) return;
      mappings.add(mapping);
    }
    await _save(
      (VideoDownloadResourceSettingsStore store) =>
          store.savePathMappings(mappings),
    );
  }

  void _updateTorznab(int index, _TorznabDraft value) {
    setState(() => _torznab[index] = value);
    _torznabSaveDebounce?.cancel();
    _torznabSaveDebounce = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(_saveTorznabIfValid()),
    );
  }

  void _updateMapping(int index, _PathMappingDraft value) {
    setState(() => _mappings[index] = value);
    _mappingSaveDebounce?.cancel();
    _mappingSaveDebounce = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(_saveMappingsIfValid()),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const FushiLoadingView();
    if (_store == null) return const SizedBox.shrink();
    final ThemeData theme = Theme.of(context);
    return switch (widget.scope) {
      // 下载落盘管道是「下载设置」里的一页：渲染成真正的设置分组（MD3 分段卡 /
      // Apple inset grouped），分组自己承接行基线，不再套表单基线。
      VideoDownloadResourceScope.downloadRouting => Column(
        key: ValueKey<VideoDownloadResourceScope>(widget.scope),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_saveFailed)
            alignExternalSettingsBaseline(
              context,
              externalSettingsSaveFailedBanner(),
            ),
          ..._downloadRoutingGroups(theme),
        ],
      ),
      // 说明 / 标题按行基线缩进，成组的输入行铺到分组卡两边（见 [SettingsCardBody]）。
      VideoDownloadResourceScope.torznab => SettingsCardBody(
        inset: FushiDesignTokens.of(context).spacing.rowHorizontal,
        key: ValueKey<VideoDownloadResourceScope>(widget.scope),
        children: <Widget>[
          if (_saveFailed) externalSettingsSaveFailedBanner(),
          ..._torznabBlocks(theme),
          const SizedBox(height: 8),
        ],
      ),
    };
  }

  List<Widget> _torznabBlocks(ThemeData theme) {
    return <Widget>[
      SourceSectionHeading(
        title: t.video_torznab_settings_title,
        hint: t.video_torznab_settings_hint,
        icon: FushiIcons.travelExplore,
      ),
      for (int index = 0; index < _torznab.length; index++)
        _torznabCard(theme, index),
      Align(
        alignment: Alignment.centerLeft,
        child: FushiFilledButton.tonalIcon(
          key: const ValueKey<String>('video-torznab-add'),
          onPressed: () => setState(
            () => _torznab.add(_TorznabDraft.empty(_newDraftId('torznab'))),
          ),
          icon: const FushiIcon(FushiIcons.add),
          label: Text(t.video_torznab_add),
        ),
      ),
    ];
  }

  /// 分组里的一整行输入框。
  Widget _field({
    required Key key,
    required String label,
    required String initialValue,
    required ValueChanged<String> onChanged,
    String? helper,
    String? errorText,
    bool secret = false,
    TextInputType? keyboardType,
  }) => SettingsGroupField(
    field: externalSettingsField(
      key: key,
      label: label,
      initialValue: initialValue,
      onChanged: onChanged,
      helper: helper,
      errorText: errorText,
      secret: secret,
      keyboardType: keyboardType,
    ),
  );

  Widget _torznabCard(ThemeData theme, int index) {
    final _TorznabDraft draft = _torznab[index];
    // M3E：每个索引器一张描边卡（卡 20 圆角），卡头 = 形状底图标 + 启用开关 +
    // 删除；卡间距 8 与分段列表同一节奏。
    return FushiCard(
      key: ValueKey<String>('video-torznab-${draft.id}'),
      variant: FushiCardVariant.outlined,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: SettingsCardBody(
        children: <Widget>[
          Row(
            children: <Widget>[
              FushiListLeadingIcon(
                FushiIcons.travelExplore,
                shape: FushiLeadingShape.square,
                tone: draft.enabled
                    ? FushiCardTone.primary
                    : FushiCardTone.secondary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FushiSwitchListTile(
                  key: ValueKey<String>('video-torznab-$index-enabled'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(t.video_external_enabled),
                  value: draft.enabled,
                  onChanged: (bool value) =>
                      _updateTorznab(index, draft.copyWith(enabled: value)),
                ),
              ),
              FushiIconButtonControl(
                key: ValueKey<String>('video-torznab-$index-remove'),
                tooltip: t.video_external_remove,
                onPressed: () {
                  setState(() => _torznab.removeAt(index));
                  _saveTorznabIfValid();
                },
                icon: const FushiIcon(FushiIcons.delete),
              ),
            ],
          ),
          SettingsGroupRows.fields(
            leadingDivider: true,
            fields: <Widget>[
              _field(
                key: ValueKey<String>('video-torznab-$index-name'),
                label: t.video_torznab_name,
                initialValue: draft.name,
                errorText: draft.name.trim().isEmpty
                    ? t.video_external_save_error
                    : null,
                onChanged: (String value) =>
                    _updateTorznab(index, draft.copyWith(name: value)),
              ),
              _field(
                key: ValueKey<String>('video-torznab-$index-endpoint'),
                label: t.video_torznab_endpoint,
                initialValue: draft.endpoint,
                helper: t.video_torznab_endpoint_hint,
                keyboardType: TextInputType.url,
                errorText: draft.hasValidEndpoint
                    ? null
                    : t.video_external_endpoint_invalid,
                onChanged: (String value) =>
                    _updateTorznab(index, draft.copyWith(endpoint: value)),
              ),
              _field(
                key: ValueKey<String>('video-torznab-$index-api-key'),
                label: t.video_torznab_api_key,
                initialValue: draft.apiKey,
                secret: true,
                onChanged: (String value) =>
                    _updateTorznab(index, draft.copyWith(apiKey: value)),
              ),
              _field(
                key: ValueKey<String>('video-torznab-$index-priority'),
                label: t.video_torznab_priority,
                initialValue: draft.priority,
                keyboardType: TextInputType.number,
                errorText: int.tryParse(draft.priority.trim()) == null
                    ? t.video_external_save_error
                    : null,
                onChanged: (String value) =>
                    _updateTorznab(index, draft.copyWith(priority: value)),
              ),
              _field(
                key: ValueKey<String>('video-torznab-$index-categories'),
                label: t.video_torznab_categories,
                initialValue: draft.categories,
                helper: t.video_torznab_categories_hint,
                keyboardType: TextInputType.number,
                errorText: draft.categoriesValid
                    ? null
                    : t.video_external_categories_invalid,
                onChanged: (String value) =>
                    _updateTorznab(index, draft.copyWith(categories: value)),
              ),
              AdaptiveSettingsSwitchRow(
                key: ValueKey<String>('video-torznab-$index-insecure-http'),
                title: t.video_external_insecure_http,
                subtitle: t.video_external_insecure_http_hint,
                value: draft.allowInsecureHttp,
                onChanged: (bool value) => _updateTorznab(
                  index,
                  draft.copyWith(allowInsecureHttp: value),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 下载落盘管道：路径映射 + 下载目标视频来源，每块都是真正的设置分组。
  ///
  /// 每条映射是一个独立分组（三个输入行 + 删除行），「添加映射」是映射分组之后
  /// 的一个动作分组，分组标题只挂在第一个分组上、说明落在脚注里——不再是卡片
  /// 套卡片 + 自绘小节标题 + 硬分割线。
  List<Widget> _downloadRoutingGroups(ThemeData theme) {
    final String mappingsTitle = t.video_download_path_mappings_title;
    final List<Widget> mappingGroups = <Widget>[
      for (int index = 0; index < _mappings.length; index++)
        _mappingGroup(index, title: index == 0 ? mappingsTitle : null),
      AdaptiveSettingsSection(
        key: const ValueKey<String>('video-path-mapping-add-group'),
        title: _mappings.isEmpty ? mappingsTitle : null,
        children: <Widget>[
          AdaptiveSettingsRow(
            key: const ValueKey<String>('video-path-mapping-add'),
            title: t.video_download_path_mapping_add,
            icon: FushiIcons.add,
            showIcon: true,
            onTap: () => setState(
              () => _mappings.add(
                _PathMappingDraft.empty(
                  _newDraftId('mapping'),
                  suggestedBackendProfileId: _suggestedBackendProfileId,
                ),
              ),
            ),
          ),
        ],
      ),
      SettingsSectionFooter(t.video_download_path_mappings_hint),
    ];
    return <Widget>[
      SettingsSearchTarget(
        id: 'downloads.path_mappings',
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: mappingGroups,
        ),
      ),
      SettingsSearchTarget(
        id: 'downloads.target_source',
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            AdaptiveSettingsSection(
              title: t.video_download_target_source_title,
              children: <Widget>[
                if (_sources.isEmpty)
                  AdaptiveSettingsRow(
                    title: t.video_download_target_source_none,
                    subtitle: t.video_download_target_source_empty,
                  )
                else
                  Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: FushiDesignTokens.of(
                        context,
                      ).spacing.rowHorizontal,
                      vertical: 10,
                    ),
                    child: _targetSourceField(theme),
                  ),
              ],
            ),
            SettingsSectionFooter(t.video_download_target_source_hint),
          ],
        ),
      ),
    ];
  }

  /// 一条路径映射的分组：三个输入行（标题在上、输入框在下撑满行宽）+ 删除行。
  /// 非法值的提示挂在输入框自己的错误态上。
  Widget _mappingGroup(int index, {String? title}) {
    final _PathMappingDraft draft = _mappings[index];
    Widget input({
      required String keySuffix,
      required String label,
      required String initialValue,
      required String? errorText,
      required ValueChanged<String> onChanged,
    }) {
      return AdaptiveSettingsRow(
        title: label,
        controlBelow: true,
        trailing: FushiTextFormFieldControl(
          key: ValueKey<String>('video-path-mapping-$index-$keySuffix'),
          initialValue: initialValue,
          decoration: InputDecoration(
            errorText: errorText,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
          onChanged: onChanged,
        ),
      );
    }

    return AdaptiveSettingsSection(
      key: ValueKey<String>('video-path-mapping-${draft.id}'),
      title: title,
      children: <Widget>[
        input(
          keySuffix: 'profile',
          label: t.video_download_backend_profile_id,
          initialValue: draft.backendProfileId,
          errorText: draft.backendProfileId.trim().isEmpty
              ? t.video_download_path_mapping_invalid
              : null,
          onChanged: (String value) =>
              _updateMapping(index, draft.copyWith(backendProfileId: value)),
        ),
        input(
          keySuffix: 'remote',
          label: t.video_download_remote_root,
          initialValue: draft.remoteRoot,
          errorText: draft.remoteRoot.trim().isEmpty
              ? t.video_download_path_mapping_invalid
              : null,
          onChanged: (String value) =>
              _updateMapping(index, draft.copyWith(remoteRoot: value)),
        ),
        input(
          keySuffix: 'local',
          label: t.video_download_local_root,
          initialValue: draft.localRoot,
          errorText: p.isAbsolute(draft.localRoot.trim())
              ? null
              : t.video_download_path_mapping_invalid,
          onChanged: (String value) =>
              _updateMapping(index, draft.copyWith(localRoot: value)),
        ),
        AdaptiveSettingsRow(
          key: ValueKey<String>('video-path-mapping-$index-remove'),
          title: t.video_external_remove,
          icon: FushiIcons.delete,
          showIcon: true,

          onTap: () {
            setState(() => _mappings.removeAt(index));
            _saveMappingsIfValid();
          },
        ),
      ],
    );
  }

  Widget _targetSourceField(ThemeData theme) {
    return FushiDropdownButtonFormField<int>(
      key: ValueKey<String>('video-target-source-${_targetSourceId ?? 'none'}'),
      initialValue: _targetSourceId ?? 0,
      // 分组标题已经说明这是什么，下拉框自己不再挂浮动标签。
      decoration: const InputDecoration(
        isDense: true,
        border: OutlineInputBorder(),
      ),
      isExpanded: true,
      items: <DropdownMenuItem<int>>[
        DropdownMenuItem<int>(
          value: 0,
          child: Text(t.video_download_target_source_none),
        ),
        for (final ManagedVideoSourceOption source in _sources)
          DropdownMenuItem<int>(
            value: source.id,
            child: Text(
              '${source.label} — ${source.rootPath}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: (int? sourceId) {
        final int? selected = sourceId == 0 ? null : sourceId;
        setState(() => _targetSourceId = selected);
        _save(
          (VideoDownloadResourceSettingsStore store) =>
              store.saveTargetSourceId(selected),
        );
      },
    );
  }
}

String _newDraftId(String prefix) => newVideoExternalRecordId(prefix);

/// 新 Torznab 索引器 / 路径映射草稿的 id。设置页与控制通道共用。
String newVideoExternalRecordId(String prefix) =>
    '$prefix-${DateTime.now().microsecondsSinceEpoch}';

/// 表单字段 → Torznab 索引器配置；任一字段不合法返回 null（端点须过 provider
/// 自身的 HTTPS/loopback 校验、不带 query / userinfo / fragment；优先级整数；
/// 分类逗号分隔的非负整数）。设置页与控制通道共用同一份校验。
TorznabIndexerConfig? torznabConfigFromFields({
  required String id,
  required String name,
  required String endpoint,
  required String apiKey,
  required bool enabled,
  required String priority,
  required String categories,
  required bool allowInsecureHttp,
}) => _TorznabDraft(
  id: id,
  name: name,
  endpoint: endpoint,
  apiKey: apiKey,
  enabled: enabled,
  priority: priority,
  categories: categories,
  allowInsecureHttp: allowInsecureHttp,
).toConfig();

/// 表单字段 → 下载后端路径映射；三项任一为空或本机根不是绝对路径返回 null。
/// 设置页与控制通道共用同一份校验。
VideoDownloadBackendPathMappingConfig? videoDownloadPathMappingFromFields({
  required String backendProfileId,
  required String remoteRoot,
  required String localRoot,
}) => _PathMappingDraft(
  id: '',
  backendProfileId: backendProfileId,
  remoteRoot: remoteRoot,
  localRoot: localRoot,
).toConfig();

/// 路径映射记录的稳定 id（设置页草稿与控制通道同一写法）。
String videoDownloadPathMappingId(VideoDownloadBackendPathMappingConfig m) =>
    '${m.backendProfileId}:${m.remoteRoot}';

@immutable
class _TorznabDraft {
  const _TorznabDraft({
    required this.id,
    required this.name,
    required this.endpoint,
    required this.apiKey,
    required this.enabled,
    required this.priority,
    required this.categories,
    required this.allowInsecureHttp,
  });

  factory _TorznabDraft.empty(String id) => _TorznabDraft(
    id: id,
    name: '',
    endpoint: '',
    apiKey: '',
    enabled: true,
    priority: '100',
    categories: '',
    allowInsecureHttp: false,
  );

  factory _TorznabDraft.fromConfig(TorznabIndexerConfig config) =>
      _TorznabDraft(
        id: config.id,
        name: config.name,
        endpoint: config.endpoint.toString(),
        apiKey: config.apiKey,
        enabled: config.enabled,
        priority: '${config.priority}',
        categories: config.categories.join(','),
        allowInsecureHttp: config.allowInsecureHttp,
      );

  final String id;
  final String name;
  final String endpoint;
  final String apiKey;
  final bool enabled;
  final String priority;
  final String categories;
  final bool allowInsecureHttp;

  List<int>? get parsedCategories {
    if (categories.trim().isEmpty) return const <int>[];
    final List<int> values = <int>[];
    for (final String raw in categories.split(',')) {
      final int? value = int.tryParse(raw.trim());
      if (value == null || value < 0) return null;
      values.add(value);
    }
    return values;
  }

  bool get categoriesValid => parsedCategories != null;

  bool get hasValidEndpoint => _parseEndpoint() != null;

  TorznabEndpointParts? _parseEndpoint() {
    try {
      final Uri raw = Uri.parse(endpoint.trim());
      if (raw.hasQuery || raw.userInfo.isNotEmpty || raw.hasFragment) {
        return null;
      }
      final TorznabEndpointParts parts = splitTorznabEndpointCredentials(
        endpoint,
        apiKey: apiKey,
      );
      TorznabIndexerConfig(
        id: id,
        name: name,
        endpoint: parts.endpoint,
        apiKey: parts.apiKey,
        allowInsecureHttp: allowInsecureHttp,
      );
      return parts;
    } on Object {
      return null;
    }
  }

  TorznabIndexerConfig? toConfig() {
    final TorznabEndpointParts? parts = _parseEndpoint();
    final int? parsedPriority = int.tryParse(priority.trim());
    final List<int>? parsed = parsedCategories;
    if (name.trim().isEmpty ||
        parts == null ||
        parsedPriority == null ||
        parsed == null) {
      return null;
    }
    try {
      return TorznabIndexerConfig(
        id: id,
        name: name.trim(),
        endpoint: parts.endpoint,
        apiKey: parts.apiKey,
        enabled: enabled,
        priority: parsedPriority,
        categories: parsed,
        allowInsecureHttp: allowInsecureHttp,
      );
    } on Object {
      return null;
    }
  }

  _TorznabDraft copyWith({
    String? name,
    String? endpoint,
    String? apiKey,
    bool? enabled,
    String? priority,
    String? categories,
    bool? allowInsecureHttp,
  }) => _TorznabDraft(
    id: id,
    name: name ?? this.name,
    endpoint: endpoint ?? this.endpoint,
    apiKey: apiKey ?? this.apiKey,
    enabled: enabled ?? this.enabled,
    priority: priority ?? this.priority,
    categories: categories ?? this.categories,
    allowInsecureHttp: allowInsecureHttp ?? this.allowInsecureHttp,
  );
}

@immutable
class _PathMappingDraft {
  const _PathMappingDraft({
    required this.id,
    required this.backendProfileId,
    required this.remoteRoot,
    required this.localRoot,
  });

  factory _PathMappingDraft.empty(
    String id, {
    String suggestedBackendProfileId = '',
  }) => _PathMappingDraft(
    id: id,
    backendProfileId: suggestedBackendProfileId,
    remoteRoot: '',
    localRoot: '',
  );

  factory _PathMappingDraft.fromConfig(
    VideoDownloadBackendPathMappingConfig config,
  ) => _PathMappingDraft(
    id: videoDownloadPathMappingId(config),
    backendProfileId: config.backendProfileId,
    remoteRoot: config.remoteRoot,
    localRoot: config.localRoot,
  );

  final String id;
  final String backendProfileId;
  final String remoteRoot;
  final String localRoot;

  VideoDownloadBackendPathMappingConfig? toConfig() {
    final VideoDownloadBackendPathMappingConfig value =
        VideoDownloadBackendPathMappingConfig(
          backendProfileId: backendProfileId.trim(),
          remoteRoot: remoteRoot.trim(),
          localRoot: localRoot.trim(),
        );
    return value.isValid && p.isAbsolute(value.localRoot) ? value : null;
  }

  _PathMappingDraft copyWith({
    String? backendProfileId,
    String? remoteRoot,
    String? localRoot,
  }) => _PathMappingDraft(
    id: id,
    backendProfileId: backendProfileId ?? this.backendProfileId,
    remoteRoot: remoteRoot ?? this.remoteRoot,
    localRoot: localRoot ?? this.localRoot,
  );
}
