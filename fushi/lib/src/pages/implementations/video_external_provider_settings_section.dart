import 'dart:async';
import 'dart:io';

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
import 'package:fushi_engine/media/video/jimaku_client.dart';
import 'package:fushi_engine/media/video/subtitle/open_subtitles_client.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/source_toggle_section.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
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
class VideoExternalSettingsSnapshot {
  const VideoExternalSettingsSnapshot({
    this.openSubtitlesConfig,
    this.jimakuApiKey = '',
    this.jimakuEnabled = true,
    this.subdlApiKey = '',
    this.subdlEnabled = true,
    this.ajattEnabled = true,
    this.preferredSubtitleLanguage = '',
  });

  final OpenSubtitlesConfig? openSubtitlesConfig;

  /// Jimaku 的 API key。
  final String jimakuApiKey;

  /// Jimaku 是否参与字幕搜索。与 [jimakuApiKey] 组成 `enabled && key` 双门控，
  /// 形状与 OpenSubtitles（`enabled` 长在它的 config 里）并列。
  ///
  /// **默认 true**：本开关出现之前「填了 key」即启用，默认 false 会让存量用户
  /// 升级后 Jimaku 无声失效。
  final bool jimakuEnabled;

  /// SubDL 的 API key（搜索必须带 key，站点 panel 免费生成）。
  final String subdlApiKey;

  /// SubDL 是否参与字幕搜索。与 [subdlApiKey] 组成 `enabled && key` 双门控，
  /// 形状与 Jimaku 逐字同形。默认 true：key 为空即不装配。
  final bool subdlEnabled;

  /// AJATT 日语字幕库（kitsunekko 镜像）是否参与字幕搜索。零配置源，只有开关，
  /// 默认 true（没填任何 key 的用户唯一能用的源）。
  final bool ajattEnabled;

  final String preferredSubtitleLanguage;
}

abstract interface class VideoExternalSettingsStore {
  Future<VideoExternalSettingsSnapshot> load();

  Future<void> saveOpenSubtitlesConfig(OpenSubtitlesConfig config);

  Future<void> saveJimakuApiKey(String apiKey);

  Future<void> saveJimakuEnabled(bool enabled);

  Future<void> saveSubdlApiKey(String apiKey);

  Future<void> saveSubdlEnabled(bool enabled);

  Future<void> saveAjattEnabled(bool enabled);

  Future<void> savePreferredSubtitleLanguage(String language);
}

class AppVideoExternalSettingsStore implements VideoExternalSettingsStore {
  const AppVideoExternalSettingsStore(this.appModel);

  final AppModel appModel;

  @override
  Future<VideoExternalSettingsSnapshot> load() async =>
      VideoExternalSettingsSnapshot(
        openSubtitlesConfig:
            appModel.prefsRepo.videoSubtitleOpenSubtitlesConfig,
        jimakuApiKey: appModel.prefsRepo.jimakuApiKey,
        jimakuEnabled: appModel.prefsRepo.jimakuEnabled,
        subdlApiKey: appModel.prefsRepo.videoSubtitleSubdlApiKey,
        subdlEnabled: appModel.prefsRepo.videoSubtitleSubdlEnabled,
        ajattEnabled: appModel.prefsRepo.videoSubtitleAjattEnabled,
        preferredSubtitleLanguage: appModel.prefsRepo.jimakuDefaultLanguage,
      );

  @override
  Future<void> saveOpenSubtitlesConfig(OpenSubtitlesConfig config) async {
    await appModel.prefsRepo.setVideoSubtitleOpenSubtitlesConfig(config);
    await appModel.downloadCenter.reloadVideoDownloadPipelineRuntime();
  }

  @override
  // `setJimakuApiKey` 自己会重建下载流水线运行时（字幕 registry 按 key 非空注册），
  // 所以这里不再补一次 reload。
  Future<void> saveJimakuApiKey(String apiKey) =>
      appModel.setJimakuApiKey(apiKey.trim());

  @override
  // 同上：`setJimakuEnabled` 自己重建下载流水线运行时。
  Future<void> saveJimakuEnabled(bool enabled) =>
      appModel.setJimakuEnabled(enabled);

  @override
  // 同上：`setVideoSubtitleSubdlApiKey` 自己重建下载流水线运行时。
  Future<void> saveSubdlApiKey(String apiKey) =>
      appModel.setVideoSubtitleSubdlApiKey(apiKey.trim());

  @override
  // 同上：`setVideoSubtitleSubdlEnabled` 自己重建下载流水线运行时。
  Future<void> saveSubdlEnabled(bool enabled) =>
      appModel.setVideoSubtitleSubdlEnabled(enabled);

  @override
  // 同上：`setVideoSubtitleAjattEnabled` 自己重建下载流水线运行时。
  Future<void> saveAjattEnabled(bool enabled) =>
      appModel.setVideoSubtitleAjattEnabled(enabled);

  @override
  Future<void> savePreferredSubtitleLanguage(String language) =>
      appModel.setJimakuDefaultLanguage(language);
}

/// [VideoExternalProviderSettingsSection] 渲染哪一段。在线索引器与下载落盘管道是另一份组件
/// （`video_download_resource_settings_section.dart`）。
enum VideoExternalProviderScope {
  /// 在线字幕来源：Jimaku + OpenSubtitles + SubDL + AJATT + 默认字幕语言。
  ///
  /// 两家 registry 是并列的（`video_subtitle_registry.dart`：动漫搜 Jimaku +
  /// OpenSubtitles，其余只搜 OpenSubtitles），所以两家必须并列出现在同一节里；
  /// 只列一家会让用户以为另一家不存在（用户 2026-08-18 反馈，BUG-1712）。
  subtitleSources,
  jimaku,
  openSubtitles,
  subdl,
  subtitlePreferences,
}

/// 发现/下载闭环所依赖的设备本地外部配置。
///
/// 密钥字段始终遮罩；端点只有通过 provider 自身的 HTTPS/loopback 安全校验后才写入
/// Preferences。表单错误只显示稳定的本地化提示，不把含密钥的 URL 或异常正文写进
/// snack、日志或诊断导出。
class VideoExternalProviderSettingsSection extends ConsumerStatefulWidget {
  const VideoExternalProviderSettingsSection({
    super.key,
    required this.scope,
    this.store,
  });

  /// 测试注入口；生产路径从 [AppModel] 构造设备本地 store。
  final VideoExternalSettingsStore? store;

  /// 渲染哪一段（见 [VideoExternalProviderScope]）。各段写同一个 store，各自只
  /// 保存自己那段的字段（`_save*` 按字段落盘，不整份快照回写）。
  final VideoExternalProviderScope scope;

  @override
  ConsumerState<VideoExternalProviderSettingsSection> createState() =>
      _VideoExternalProviderSettingsSectionState();
}

class _VideoExternalProviderSettingsSectionState
    extends ConsumerState<VideoExternalProviderSettingsSection>
    with StateResourceScope<VideoExternalProviderSettingsSection> {
  VideoExternalSettingsStore? _store;
  bool _loading = true;
  bool _saveFailed = false;
  Future<void> _saveTail = Future<void>.value();
  late _OpenSubtitlesDraft _openSubtitles;
  String _preferredLanguage = '';
  String _jimakuApiKey = '';
  bool _jimakuEnabled = true;
  String _subdlApiKey = '';
  bool _subdlEnabled = true;
  bool _ajattEnabled = true;
  Timer? _openSubtitlesSaveDebounce;
  Timer? _jimakuSaveDebounce;
  Timer? _subdlSaveDebounce;
  @override
  void initState() {
    super.initState();
    _openSubtitles = _OpenSubtitlesDraft.fromConfig(null);
    schedulePostFrame((_) => _load());
  }

  @override
  void dispose() {
    final bool flushOpenSubtitles =
        _openSubtitlesSaveDebounce?.isActive ?? false;
    final bool flushJimaku = _jimakuSaveDebounce?.isActive ?? false;
    final bool flushSubdl = _subdlSaveDebounce?.isActive ?? false;
    _openSubtitlesSaveDebounce?.cancel();
    _jimakuSaveDebounce?.cancel();
    _subdlSaveDebounce?.cancel();
    if (flushOpenSubtitles) unawaited(_saveOpenSubtitlesIfValid());
    if (flushJimaku) unawaited(_saveJimakuApiKey());
    if (flushSubdl) unawaited(_saveSubdlApiKey());
    super.dispose();
  }

  Future<void> _load() async {
    // 注入的存储（测试）或 app 的存储：设置页只在初始化完成后出现，不按「库开着没有」
    // 改道成空白页。
    final VideoExternalSettingsStore store =
        widget.store ?? AppVideoExternalSettingsStore(ref.read(appProvider));
    _store = store;
    try {
      final VideoExternalSettingsSnapshot snapshot = await store.load();
      if (!mounted) return;
      setState(() {
        _openSubtitles = _OpenSubtitlesDraft.fromConfig(
          snapshot.openSubtitlesConfig,
        );
        _preferredLanguage = snapshot.preferredSubtitleLanguage;
        _jimakuApiKey = snapshot.jimakuApiKey;
        _jimakuEnabled = snapshot.jimakuEnabled;
        _subdlApiKey = snapshot.subdlApiKey;
        _subdlEnabled = snapshot.subdlEnabled;
        _ajattEnabled = snapshot.ajattEnabled;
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

  Future<void> _save(Future<void> Function(VideoExternalSettingsStore) task) {
    final VideoExternalSettingsStore? store = _store;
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

  Future<void> _saveOpenSubtitlesIfValid() async {
    _openSubtitlesSaveDebounce?.cancel();
    _openSubtitlesSaveDebounce = null;
    final OpenSubtitlesConfig? config = _openSubtitles.toConfig();
    if (config == null) return;
    await _save(
      (VideoExternalSettingsStore store) =>
          store.saveOpenSubtitlesConfig(config),
    );
  }

  void _updateOpenSubtitles(_OpenSubtitlesDraft value) {
    setState(() => _openSubtitles = value);
    _openSubtitlesSaveDebounce?.cancel();
    _openSubtitlesSaveDebounce = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(_saveOpenSubtitlesIfValid()),
    );
  }

  void _updateJimakuApiKey(String value) {
    _jimakuApiKey = value;
    _jimakuSaveDebounce?.cancel();
    _jimakuSaveDebounce = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(_saveJimakuApiKey()),
    );
  }

  Future<void> _saveJimakuApiKey() {
    final String apiKey = _jimakuApiKey;
    return _save(
      (VideoExternalSettingsStore store) => store.saveJimakuApiKey(apiKey),
    );
  }

  void _updateSubdlApiKey(String value) {
    _subdlApiKey = value;
    _subdlSaveDebounce?.cancel();
    _subdlSaveDebounce = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(_saveSubdlApiKey()),
    );
  }

  Future<void> _saveSubdlApiKey() {
    final String apiKey = _subdlApiKey;
    return _save(
      (VideoExternalSettingsStore store) => store.saveSubdlApiKey(apiKey),
    );
  }

  /// 小节标题：实现在 [SourceSectionHeading]（发现来源开关区渲染的是同一份）。
  /// `theme` 参数保留是为了不动本文件里十来个调用点的形状。
  Widget _sectionHeading(
    ThemeData theme,
    String title,
    String hint, {
    IconData? icon,
  }) => SourceSectionHeading(title: title, hint: hint, icon: icon);

  Widget _field({
    required Key key,
    required String label,
    required String initialValue,
    required ValueChanged<String> onChanged,
    String? hint,
    String? helper,
    String? errorText,
    bool secret = false,
    TextInputType? keyboardType,
  }) {
    final Widget field = externalSettingsField(
      key: key,
      label: label,
      initialValue: initialValue,
      onChanged: onChanged,
      hint: hint,
      helper: helper,
      errorText: errorText,
      secret: secret,
      keyboardType: keyboardType,
    );
    final String? target = key is ValueKey<String>
        ? const <String, String>{
            'video-jimaku-api-key': 'services.jimaku.api_key',
            'video-subdl-api-key': 'services.subdl.api_key',
            'video-opensubtitles-endpoint': 'services.opensubtitles.endpoint',
            'video-opensubtitles-api-key': 'services.opensubtitles.api_key',
            'video-opensubtitles-username': 'services.opensubtitles.username',
            'video-opensubtitles-password': 'services.opensubtitles.password',
            'video-opensubtitles-user-agent':
                'services.opensubtitles.user_agent',
          }[key.value]
        : null;
    return target == null
        ? field
        : SettingsSearchTarget(id: target, child: field);
  }

  Widget _openSubtitlesFields() {
    final _OpenSubtitlesDraft draft = _openSubtitles;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiSwitchListTile(
          key: const ValueKey<String>('video-opensubtitles-enabled'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(t.video_external_enabled),
          value: draft.enabled,
          onChanged: (bool value) =>
              _updateOpenSubtitles(draft.copyWith(enabled: value)),
        ),
        _field(
          key: const ValueKey<String>('video-opensubtitles-endpoint'),
          label: t.video_opensubtitles_endpoint,
          initialValue: draft.endpoint,
          helper: t.video_torznab_endpoint_hint,
          keyboardType: TextInputType.url,
          errorText: draft.hasValidEndpoint
              ? null
              : t.video_external_endpoint_invalid,
          onChanged: (String value) =>
              _updateOpenSubtitles(draft.copyWith(endpoint: value)),
        ),
        _field(
          key: const ValueKey<String>('video-opensubtitles-api-key'),
          label: t.video_external_api_key,
          initialValue: draft.apiKey,
          secret: true,
          helper:
              draft
                      .copyWith(apiKey: '')
                      .toConfig()
                      ?.effectiveApiKey
                      .isNotEmpty ==
                  true
              ? t.video_opensubtitles_app_key_hint
              : null,
          onChanged: (String value) =>
              _updateOpenSubtitles(draft.copyWith(apiKey: value)),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: _field(
                key: const ValueKey<String>('video-opensubtitles-username'),
                label: t.video_external_username_optional,
                initialValue: draft.username,
                onChanged: (String value) =>
                    _updateOpenSubtitles(draft.copyWith(username: value)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _field(
                key: const ValueKey<String>('video-opensubtitles-password'),
                label: t.video_external_password_optional,
                initialValue: draft.password,
                secret: true,
                onChanged: (String value) =>
                    _updateOpenSubtitles(draft.copyWith(password: value)),
              ),
            ),
          ],
        ),
        _field(
          key: const ValueKey<String>('video-opensubtitles-user-agent'),
          label: t.video_opensubtitles_user_agent,
          initialValue: draft.userAgent,
          errorText: draft.userAgent.trim().isEmpty
              ? t.video_external_save_error
              : null,
          onChanged: (String value) =>
              _updateOpenSubtitles(draft.copyWith(userAgent: value)),
        ),
        FushiSwitchListTile(
          key: const ValueKey<String>('video-opensubtitles-insecure-http'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(t.video_external_insecure_http),
          subtitle: Text(t.video_external_insecure_http_hint),
          value: draft.allowInsecureHttp,
          onChanged: (bool value) =>
              _updateOpenSubtitles(draft.copyWith(allowInsecureHttp: value)),
        ),
      ],
    );
  }

  /// Jimaku：启用开关 + 一把 key，`enabled && key` 双门控。
  ///
  /// 开关与 OpenSubtitles 那个逐字同形（同一个 `video_external_enabled` 标签、
  /// 同一种 SwitchListTile），因为两家在 registry 里本来就是并列的来源；一家有
  /// 开关一家没有，用户只会以为「Jimaku 关不掉」。
  ///
  /// key 输入框这里不 setState —— 输入框自己持有文本，重建只会把光标弹回去。
  Widget _jimakuFields() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiSwitchListTile(
          key: const ValueKey<String>('video-jimaku-enabled'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(t.video_external_enabled),
          subtitle: Text(t.video_jimaku_enabled_hint, maxLines: 3),
          value: _jimakuEnabled,
          onChanged: (bool value) {
            setState(() => _jimakuEnabled = value);
            _save(
              (VideoExternalSettingsStore store) =>
                  store.saveJimakuEnabled(value),
            );
          },
        ),
        _field(
          key: const ValueKey<String>('video-jimaku-api-key'),
          label: t.video_jimaku_api_key,
          initialValue: _jimakuApiKey,
          helper: t.video_jimaku_api_key_hint,
          secret: true,
          onChanged: _updateJimakuApiKey,
        ),
      ],
    );
  }

  /// SubDL：开关 + API key，与 [_jimakuFields] 逐字同形（同一种双门控）。
  Widget _subdlFields() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiSwitchListTile(
          key: const ValueKey<String>('video-subdl-enabled'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(t.video_external_enabled),
          subtitle: Text(t.video_subdl_enabled_hint, maxLines: 3),
          value: _subdlEnabled,
          onChanged: (bool value) {
            setState(() => _subdlEnabled = value);
            _save(
              (VideoExternalSettingsStore store) =>
                  store.saveSubdlEnabled(value),
            );
          },
        ),
        _field(
          key: const ValueKey<String>('video-subdl-api-key'),
          label: t.video_external_api_key,
          initialValue: _subdlApiKey,
          helper: t.video_subdl_api_key_hint,
          secret: true,
          onChanged: _updateSubdlApiKey,
        ),
      ],
    );
  }

  /// 默认字幕语言：两家 provider 共用的**一个**偏好（存量键名
  /// `jimaku_default_language` 冻结不追改），所以它属于「字幕来源」这一节，
  /// 而不是某一家的卡片内字段——此前它长在 OpenSubtitles 块里，读起来像
  /// 「OpenSubtitles 的首选语言」，实际连 Jimaku 一起管。
  Widget _subtitleLanguageField() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SizedBox(
        width: double.infinity,
        child: FushiDropdownButtonFormField<String>(
          key: const ValueKey<String>('video-subtitle-default-language'),
          initialValue: _preferredLanguage,
          // `isExpanded` + 逐项省略：不加的话 DropdownButton 按**内容固有宽度**
          // 排版，长标签在 360px 紧凑布局里直接横向溢出（`compact layout has no
          // horizontal overflow` 会红）。这里的选项以前全是 `日本語` / `中文`
          // 这类两三字的短标签，才一直没暴露；`''` 从「全部」改成「跟随视频语言」
          // 后就撞上了——而且这不是中文特有：17 份 i18n 里未翻译的那些落的是英文
          // 原串 `Follow video language`，比中文还长。所以修的是约束，不是文案。
          isExpanded: true,
          decoration: InputDecoration(
            labelText: t.video_setting_jimaku_default_language,
            helperText: t.video_setting_jimaku_default_language_hint,
            helperMaxLines: 3,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
          items: <DropdownMenuItem<String>>[
            DropdownMenuItem<String>(
              value: '',
              // 与设置页那份同一语义：`''` = 跟随视频语言，不是「全部」。
              child: Text(
                t.video_jimaku_language_follow_video,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            for (final String language in kJimakuLanguageCodes)
              DropdownMenuItem<String>(
                value: language,
                child: Text(
                  jimakuLanguageLabel(language),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (String? value) {
            final String language = value ?? '';
            setState(() => _preferredLanguage = language);
            _save(
              (VideoExternalSettingsStore store) =>
                  store.savePreferredSubtitleLanguage(language),
            );
          },
        ),
      ),
    );
  }

  /// 两家在线字幕来源 + 共用的默认语言。设置 → 视频 → 字幕与设置 → 下载 →
  /// 外部资源与字幕来源渲染的是同一份。
  List<Widget> _subtitleSourceBlocks(ThemeData theme) {
    return <Widget>[
      _sectionHeading(
        theme,
        // 品牌名，不进 i18n（同设置页 TMDB 的处理）。
        'Jimaku',
        t.video_jimaku_scope_hint,
        icon: FushiIcons.subtitles,
      ),
      _jimakuFields(),
      _sectionHeading(
        theme,
        t.video_opensubtitles_settings_title,
        t.video_opensubtitles_settings_hint,
        icon: FushiIcons.subtitles,
      ),
      _openSubtitlesFields(),
      _sectionHeading(
        theme,
        // 品牌名，不进 i18n（同 Jimaku）。
        'SubDL',
        t.video_subdl_settings_hint,
        icon: FushiIcons.subtitles,
      ),
      _subdlFields(),
      _sectionHeading(
        theme,
        // 品牌名，不进 i18n（同 Jimaku）。
        'AJATT',
        t.video_ajatt_settings_hint,
        icon: FushiIcons.subtitles,
      ),
      _ajattFields(),
      _subtitleLanguageField(),
    ];
  }

  /// AJATT 只有一个开关：零配置、无 key、无配额（见 `ajatt_catalog.dart` 文件头）。
  Widget _ajattFields() {
    return FushiSwitchListTile(
      key: const ValueKey<String>('video-ajatt-enabled'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(t.video_external_enabled),
      subtitle: Text(t.video_ajatt_enabled_hint, maxLines: 3),
      value: _ajattEnabled,
      onChanged: (bool value) {
        setState(() => _ajattEnabled = value);
        _save(
          (VideoExternalSettingsStore store) => store.saveAjattEnabled(value),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const FushiLoadingView();
    }
    if (_store == null) return const SizedBox.shrink();
    final ThemeData theme = Theme.of(context);
    final List<Widget> blocks = switch (widget.scope) {
      VideoExternalProviderScope.jimaku => <Widget>[_jimakuFields()],
      VideoExternalProviderScope.openSubtitles => <Widget>[
        _openSubtitlesFields(),
      ],
      VideoExternalProviderScope.subdl => <Widget>[_subdlFields()],
      VideoExternalProviderScope.subtitlePreferences => <Widget>[
        _sectionHeading(theme, 'AJATT', t.video_ajatt_settings_hint),
        _ajattFields(),
        _subtitleLanguageField(),
      ],
      VideoExternalProviderScope.subtitleSources => _subtitleSourceBlocks(
        theme,
      ),
    };
    return alignExternalSettingsBaseline(
      context,
      Column(
        key: ValueKey<VideoExternalProviderScope>(widget.scope),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_saveFailed) externalSettingsSaveFailedBanner(),
          ...blocks,
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

/// 把整段落到与普通设置行同一条 16px 左右基线上，正文吃满剩下的宽度。
///
/// 这一段此前三种行各有一套左右边界：输入框自己缩到 480；`SwitchListTile`
/// 直接吃 `CrossAxisAlignment.stretch` 的紧约束、贴到 pane 最右；用户名/密码
/// 的 `Row` 又是全宽再各占一半。宽窗下看起来就是「输入框只占左半边、开关孤零
/// 零在最右、中间一大片空白」。
///
/// 左右基线由本组件自己承接（`rowHorizontal`，与 `DiscoverySourceSettingsSection`
/// / 普通设置行同一条）：设置 schema 的 `SettingsCustomItem` 是裸渲染、不给
/// 内边距，此前本段被宿主 [TorrentSettingsSection] 包着才有边距，一旦单独挂进
/// 设置分区就整块贴到卡片左沿，标题/输入框比上一行的图标还靠左（用户截图）。
///
/// BUG-1858：基线之外此前还收了一层 560 右边界（BUG-1084/BUG-1278 的结论）。
/// 但那层只加在本组件和下载设置上，同一个「在线服务」页里下面的元数据刮削行
/// （`SettingsTextItem`）照旧撑满 pane——于是一页之内两种输入框宽度。用户
/// 2026-08-25 实报并拍板统一成撑满，右边界这层随之删除：全 app 设置输入框只
/// 剩「吃满内容区」这一条规则（见 [SettingsFormField] 的宽度契约）。
Widget alignExternalSettingsBaseline(BuildContext context, Widget content) {
  return Padding(
    padding: EdgeInsets.symmetric(
      horizontal: FushiDesignTokens.of(context).spacing.rowHorizontal,
    ),
    child: SizedBox(width: double.infinity, child: content),
  );
}

Widget externalSettingsSaveFailedBanner() => Padding(
  padding: const EdgeInsets.only(top: 8, bottom: 8),
  child: FushiInlineNotice(
    message: t.video_external_save_error,
    severity: FushiNoticeSeverity.error,
    icon: FushiIcons.error,
  ),
);

Widget externalSettingsField({
  required Key key,
  required String label,
  required String initialValue,
  required ValueChanged<String> onChanged,
  String? hint,
  String? helper,
  String? errorText,
  bool secret = false,
  TextInputType? keyboardType,
}) {
  // 宽度由整段的外层容器（[alignExternalSettingsBaseline]）统一承接，字段自己不再加
  // 一层 maxWidth——那份局部限宽正是几何撕裂的来源：同一个 Column 里输入框缩到
  // 480、Switch 吃满 stretch 紧约束占满整宽、用户名/密码 Row 又各占一半，
  // 三种行三套左右边界。这条契约现在写在 [SettingsFormField] 上，下载设置那段
  // 用的是同一个原语。
  return SettingsFormField(
    key: key,
    label: label,
    initialValue: initialValue,
    obscureText: secret,
    keyboardType: keyboardType,
    hintText: hint,
    helperText: helper,
    errorText: errorText,
    onChanged: onChanged,
  );
}

/// 表单字段 → OpenSubtitles 配置；端点不合法或 User-Agent 为空返回 null。
/// 用户名 / 密码空串 = 不登录。设置页与控制通道共用同一份校验。
OpenSubtitlesConfig? openSubtitlesConfigFromFields({
  required String endpoint,
  required String apiKey,
  required String username,
  required String password,
  required String userAgent,
  required bool enabled,
  required bool allowInsecureHttp,
}) => _OpenSubtitlesDraft(
  endpoint: endpoint,
  apiKey: apiKey,
  username: username,
  password: password,
  userAgent: userAgent,
  enabled: enabled,
  allowInsecureHttp: allowInsecureHttp,
).toConfig();

@immutable
class _OpenSubtitlesDraft {
  const _OpenSubtitlesDraft({
    required this.endpoint,
    required this.apiKey,
    required this.username,
    required this.password,
    required this.userAgent,
    required this.enabled,
    required this.allowInsecureHttp,
  });

  /// 未配置态同样走 [OpenSubtitlesConfig.unconfigured]，不再另写一份默认。
  ///
  /// BUG-2429：这里曾有一个 `empty()` 把 `enabled` 硬写成 false（与 config 的构造
  /// 默认相反），于是用户一进本页、随便碰一个字段，debounce 保存就把这个没人选过的
  /// false 落盘，内置应用密钥从此失效。
  factory _OpenSubtitlesDraft.fromConfig(OpenSubtitlesConfig? config) {
    final OpenSubtitlesConfig source =
        config ?? OpenSubtitlesConfig.unconfigured();
    return _OpenSubtitlesDraft(
      endpoint: source.baseUrl.toString(),
      apiKey: source.apiKey,
      username: source.username ?? '',
      password: source.password ?? '',
      userAgent: source.userAgent,
      enabled: source.enabled,
      allowInsecureHttp: source.allowInsecureHttp,
    );
  }

  final String endpoint;
  final String apiKey;
  final String username;
  final String password;
  final String userAgent;
  final bool enabled;
  final bool allowInsecureHttp;

  bool get hasValidEndpoint => toConfig() != null;

  OpenSubtitlesConfig? toConfig() {
    final Uri? parsed = Uri.tryParse(endpoint.trim());
    if (parsed == null || userAgent.trim().isEmpty) return null;
    try {
      return OpenSubtitlesConfig(
        apiKey: apiKey,
        username: username.trim().isEmpty ? null : username.trim(),
        password: password.isEmpty ? null : password,
        userAgent: userAgent.trim(),
        baseUrl: parsed,
        enabled: enabled,
        allowInsecureHttp: allowInsecureHttp,
      );
    } on Object {
      return null;
    }
  }

  _OpenSubtitlesDraft copyWith({
    String? endpoint,
    String? apiKey,
    String? username,
    String? password,
    String? userAgent,
    bool? enabled,
    bool? allowInsecureHttp,
  }) => _OpenSubtitlesDraft(
    endpoint: endpoint ?? this.endpoint,
    apiKey: apiKey ?? this.apiKey,
    username: username ?? this.username,
    password: password ?? this.password,
    userAgent: userAgent ?? this.userAgent,
    enabled: enabled ?? this.enabled,
    allowInsecureHttp: allowInsecureHttp ?? this.allowInsecureHttp,
  );
}
