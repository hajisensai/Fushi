import 'package:fushi/src/restricted/downloads_ops_feature.dart';
import 'package:flutter/widgets.dart';
import 'package:fushi/src/models/module_id.dart' show ModuleId;
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/pages/implementations/video_external_provider_settings_section.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/ctl_settings_values.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/restricted/bt_site_settings_feature.dart';
import 'package:fushi_engine/media/video/subtitle/open_subtitles_client.dart';

/// 视频外部提供方（`VideoExternalProviderSettingsSection` 的 jimaku /
/// openSubtitles / subdl 各 scope，正文自绘 widget）
/// 在控制通道上的条目；「BT 站」页夹在中间，由 [btSiteSettingsFeature] 给。
///
/// 写入全部走页面同一个 [AppVideoExternalSettingsStore]（同一组 AppModel /
/// prefs 方法，含下载流水线运行时重建），字段校验走页面同一份
/// `openSubtitlesConfigFromFields`——校验不过不写，报原因。
///
/// AJATT 开关与默认字幕语言已是 schema 行（`services.subtitle_preferences` /
/// `services.subtitle_default_language`），这里不重复。
///
/// id 统一 `<页面原前缀>.cli.<名>`：页面的 `services.*` / `downloads.*` 是设置搜索
/// 的 reveal 目标，不能重复。
List<CtlBodyPage> buildCtlVideoProvidersBodyPages() => <CtlBodyPage>[
  _jimakuPage(),
  _openSubtitlesPage(),
  _subdlPage(),
  ?btSiteSettingsFeature.orNull?.ctlPage(),
  ...?downloadsOpsFeature.orNull?.resourceSettingsBodyPages(),
];

AppVideoExternalSettingsStore _store(SettingsContext c) =>
    AppVideoExternalSettingsStore(c.appModel);

/// 资源索引器两页在 iOS 上整节不渲染（App Store 合规，与 schema 同一判据）。
bool ctlResourcesAvailable(SettingsContext c) =>
    StoreRestrictedCapability.externalDiscovery.isAvailable;

String ctlServicesCrumb(String leaf) =>
    '${t.settings_destination_services} › $leaf';

// ── 字幕来源 ──────────────────────────────────────────────────────────────────

CtlBodyPage _jimakuPage() => CtlBodyPage(
  breadcrumb: ctlServicesCrumb('Jimaku'),
  requiresModules: const <ModuleId>[ModuleId.services],
  items: <SettingsItem>[
    SettingsSwitchItem(
      id: 'services.jimaku.cli.enabled',
      title: 'Jimaku · ${t.video_external_enabled}',
      subtitle: t.video_jimaku_enabled_hint,
      value: (SettingsContext c) => c.appModel.prefsRepo.jimakuEnabled,
      onChanged: (SettingsContext c, bool v) => _store(c).saveJimakuEnabled(v),
      defaultValue: true,
    ),
    SettingsTextItem(
      id: 'services.jimaku.cli.api_key',
      title: t.video_jimaku_api_key,
      subtitle: t.video_jimaku_api_key_hint,
      secret: true,
      value: (SettingsContext c) => c.appModel.prefsRepo.jimakuApiKey,
      onChanged: (SettingsContext c, String v) => _store(c).saveJimakuApiKey(v),
    ),
  ],
);

CtlBodyPage _subdlPage() => CtlBodyPage(
  breadcrumb: ctlServicesCrumb('SubDL'),
  requiresModules: const <ModuleId>[ModuleId.services],
  items: <SettingsItem>[
    SettingsSwitchItem(
      id: 'services.subdl.cli.enabled',
      title: 'SubDL · ${t.video_external_enabled}',
      subtitle: t.video_subdl_enabled_hint,
      value: (SettingsContext c) =>
          c.appModel.prefsRepo.videoSubtitleSubdlEnabled,
      onChanged: (SettingsContext c, bool v) => _store(c).saveSubdlEnabled(v),
      defaultValue: true,
    ),
    SettingsTextItem(
      id: 'services.subdl.cli.api_key',
      title: 'SubDL · ${t.video_external_api_key}',
      subtitle: t.video_subdl_api_key_hint,
      secret: true,
      value: (SettingsContext c) =>
          c.appModel.prefsRepo.videoSubtitleSubdlApiKey,
      onChanged: (SettingsContext c, String v) => _store(c).saveSubdlApiKey(v),
    ),
  ],
);

/// OpenSubtitles 表单的一份可改快照（与页面草稿同形）。
typedef _OsFields = ({
  String endpoint,
  String apiKey,
  String username,
  String password,
  String userAgent,
  bool enabled,
  bool allowInsecureHttp,
});

_OsFields _osFields(SettingsContext c) {
  final OpenSubtitlesConfig config =
      c.appModel.prefsRepo.videoSubtitleOpenSubtitlesConfig;
  return (
    endpoint: config.baseUrl.toString(),
    apiKey: config.apiKey,
    username: config.username ?? '',
    password: config.password ?? '',
    userAgent: config.userAgent,
    enabled: config.enabled,
    allowInsecureHttp: config.allowInsecureHttp,
  );
}

/// 改 OpenSubtitles 的一个字段：整份过页面同一份校验，不合法不写。
Future<void> _writeOpenSubtitles(
  SettingsContext c,
  _OsFields Function(_OsFields f) mutate,
) async {
  final _OsFields f = mutate(_osFields(c));
  final OpenSubtitlesConfig? config = openSubtitlesConfigFromFields(
    endpoint: f.endpoint,
    apiKey: f.apiKey,
    username: f.username,
    password: f.password,
    userAgent: f.userAgent,
    enabled: f.enabled,
    allowInsecureHttp: f.allowInsecureHttp,
  );
  if (config == null) {
    throw ArgumentError(
      f.userAgent.trim().isEmpty
          ? 'User-Agent 不能为空'
          : '${t.video_external_endpoint_invalid}（须为 https 或 loopback；'
                'http 需先把 insecure_http 设为 true）',
    );
  }
  await _store(c).saveOpenSubtitlesConfig(config);
}

CtlBodyPage _openSubtitlesPage() => CtlBodyPage(
  breadcrumb: ctlServicesCrumb(t.video_opensubtitles_settings_title),
  requiresModules: const <ModuleId>[ModuleId.services],
  items: <SettingsItem>[
    SettingsCustomItem(
      id: 'services.opensubtitles.cli.enabled',
      builder: (SettingsContext _) => const SizedBox.shrink(),
      searchTitle: 'OpenSubtitles · ${t.video_external_enabled}',
      cliValue: SettingsCliValue(
        read: (SettingsContext c) => '${_osFields(c).enabled}',
        write: (SettingsContext c, String raw) {
          final bool v = parseCtlSettingBool(raw);
          return _writeOpenSubtitles(
            c,
            (_OsFields f) => (
              endpoint: f.endpoint,
              apiKey: f.apiKey,
              username: f.username,
              password: f.password,
              userAgent: f.userAgent,
              enabled: v,
              allowInsecureHttp: f.allowInsecureHttp,
            ),
          );
        },
        help: 'true / false',
        options: (SettingsContext _) => const <String>['true', 'false'],
      ),
    ),
    SettingsCustomItem(
      id: 'services.opensubtitles.cli.endpoint',
      builder: (SettingsContext _) => const SizedBox.shrink(),
      searchTitle: t.video_opensubtitles_endpoint,
      cliValue: SettingsCliValue(
        read: (SettingsContext c) => _osFields(c).endpoint,
        write: (SettingsContext c, String raw) => _writeOpenSubtitles(
          c,
          (_OsFields f) => (
            endpoint: raw.trim(),
            apiKey: f.apiKey,
            username: f.username,
            password: f.password,
            userAgent: f.userAgent,
            enabled: f.enabled,
            allowInsecureHttp: f.allowInsecureHttp,
          ),
        ),
        help: 'API 端点 URL（https；loopback 或开了 insecure_http 才可 http）',
      ),
    ),
    SettingsTextItem(
      id: 'services.opensubtitles.cli.api_key',
      title: 'OpenSubtitles · ${t.video_external_api_key}',
      secret: true,
      value: (SettingsContext c) => _osFields(c).apiKey,
      onChanged: (SettingsContext c, String v) => _writeOpenSubtitles(
        c,
        (_OsFields f) => (
          endpoint: f.endpoint,
          apiKey: v,
          username: f.username,
          password: f.password,
          userAgent: f.userAgent,
          enabled: f.enabled,
          allowInsecureHttp: f.allowInsecureHttp,
        ),
      ),
    ),
    SettingsCustomItem(
      id: 'services.opensubtitles.cli.username',
      builder: (SettingsContext _) => const SizedBox.shrink(),
      searchTitle: t.video_external_username_optional,
      cliValue: SettingsCliValue(
        read: (SettingsContext c) => _osFields(c).username,
        write: (SettingsContext c, String raw) => _writeOpenSubtitles(
          c,
          (_OsFields f) => (
            endpoint: f.endpoint,
            apiKey: f.apiKey,
            username: raw,
            password: f.password,
            userAgent: f.userAgent,
            enabled: f.enabled,
            allowInsecureHttp: f.allowInsecureHttp,
          ),
        ),
        help: '登录用户名；空串 = 不登录',
      ),
    ),
    SettingsTextItem(
      id: 'services.opensubtitles.cli.password',
      title: t.video_external_password_optional,
      secret: true,
      value: (SettingsContext c) => _osFields(c).password,
      onChanged: (SettingsContext c, String v) => _writeOpenSubtitles(
        c,
        (_OsFields f) => (
          endpoint: f.endpoint,
          apiKey: f.apiKey,
          username: f.username,
          password: v,
          userAgent: f.userAgent,
          enabled: f.enabled,
          allowInsecureHttp: f.allowInsecureHttp,
        ),
      ),
    ),
    SettingsCustomItem(
      id: 'services.opensubtitles.cli.user_agent',
      builder: (SettingsContext _) => const SizedBox.shrink(),
      searchTitle: t.video_opensubtitles_user_agent,
      cliValue: SettingsCliValue(
        read: (SettingsContext c) => _osFields(c).userAgent,
        write: (SettingsContext c, String raw) => _writeOpenSubtitles(
          c,
          (_OsFields f) => (
            endpoint: f.endpoint,
            apiKey: f.apiKey,
            username: f.username,
            password: f.password,
            userAgent: raw,
            enabled: f.enabled,
            allowInsecureHttp: f.allowInsecureHttp,
          ),
        ),
        help: 'User-Agent（不能为空）',
      ),
    ),
    SettingsCustomItem(
      id: 'services.opensubtitles.cli.insecure_http',
      builder: (SettingsContext _) => const SizedBox.shrink(),
      searchTitle: 'OpenSubtitles · ${t.video_external_insecure_http}',
      cliValue: SettingsCliValue(
        read: (SettingsContext c) => '${_osFields(c).allowInsecureHttp}',
        write: (SettingsContext c, String raw) {
          final bool v = parseCtlSettingBool(raw);
          return _writeOpenSubtitles(
            c,
            (_OsFields f) => (
              endpoint: f.endpoint,
              apiKey: f.apiKey,
              username: f.username,
              password: f.password,
              userAgent: f.userAgent,
              enabled: f.enabled,
              allowInsecureHttp: v,
            ),
          );
        },
        help: 'true / false（${t.video_external_insecure_http_hint}）',
        options: (SettingsContext _) => const <String>['true', 'false'],
      ),
    ),
  ],
);

// ── 资源索引器 ────────────────────────────────────────────────────────────────

bool ctlBoolField(Map<String, String> fields, String name, bool fallback) {
  final String? raw = fields[name];
  return raw == null ? fallback : parseCtlSettingBool(raw);
}
