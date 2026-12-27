import 'package:flutter/widgets.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/discovery/sources/bt_site_host.dart';
import 'package:fushi/src/models/bt_site_preferences.dart';
import 'package:fushi/src/models/module_id.dart' show ModuleId;
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/ctl_settings_body_video_providers.dart'
    show ctlBoolField, ctlResourcesAvailable, ctlServicesCrumb;
import 'package:fushi/src/pages/implementations/bt_site_settings_section.dart'
    show btSiteProbeErrorMessage;
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_engine/media/torrent/bt_site_parser_rule.dart';
import 'package:fushi_engine/media/torrent/bt_site_probe.dart';

/// BT 站一条记录：只给名称与主机名，**不回显完整地址**（可能带站点 passkey），
/// 也不回显站点接口格式（内部字段）。
Map<String, Object?> _btSiteRecord(BtSiteConfig site) => <String, Object?>{
  'id': site.id,
  'name': site.displayName,
  'host': site.baseUrl.host,
  'enabled': site.enabled,
  'domains': <String>[
    for (final BtSiteDomain d in BtSiteDomain.values)
      if (site.domains.contains(d)) d.name,
  ],
  'effectiveDomains': <String>[
    for (final BtSiteDomain d in BtSiteDomain.values)
      if (site.effectiveDomains.contains(d)) d.name,
  ],
  'allowInsecureHttp': site.allowInsecureHttp,
  // 只报有没有，不回显规则正文以外的凭据（Cookie 永不回显）。
  'parserRule': site.parser != null,
  'cookieSet': site.cookie.isNotEmpty,
};

/// `parser` 字段：空串 = 不用规则（自动识别）；畸形报错说明哪里不对。
BtSiteParserRule? _parseBtSiteParserField(String raw) {
  final String text = raw.trim();
  if (text.isEmpty) return null;
  try {
    return BtSiteParserRule.fromJson(text);
  } on FormatException catch (error) {
    throw ArgumentError(t.bt_site_parser_invalid_error(reason: error.message));
  }
}

BtSiteConfig _requireBtSite(SettingsContext c, String id) {
  for (final BtSiteConfig site in c.appModel.prefsRepo.btSites) {
    if (site.id == id) return site;
  }
  throw ArgumentError('没有 id 为「$id」的 BT 站');
}

/// `anime,movie` → 域集合；不认识的名字报错，至少一个域。
Set<BtSiteDomain> _parseBtSiteDomains(String raw) {
  final Set<BtSiteDomain> domains = <BtSiteDomain>{};
  for (final String part in raw.split(',')) {
    final String name = part.trim().toLowerCase();
    if (name.isEmpty) continue;
    final BtSiteDomain? domain = BtSiteDomain.fromWire(name);
    if (domain == null) {
      throw ArgumentError(
        '不认识的媒体域「$name」，可选：'
        '${BtSiteDomain.values.map((BtSiteDomain d) => d.name).join(', ')}',
      );
    }
    domains.add(domain);
  }
  if (domains.isEmpty) throw ArgumentError(t.bt_site_domains_required_error);
  return domains;
}

/// 自动识别（或按 [parser] 验证）；失败只报中性提示（不列格式、不举站名）。
Future<BtSiteProbeResult> _detectBtSite(
  SettingsContext c,
  String url, {
  required bool allowInsecureHttp,
  BtSiteParserRule? parser,
  String cookie = '',
}) async {
  try {
    return await c.appModel.discoveryHost.detectBtSite(
      url,
      allowInsecureHttp: allowInsecureHttp,
      parser: parser,
      cookie: cookie,
    );
  } on Object catch (error) {
    throw ArgumentError(btSiteProbeErrorMessage(error));
  }
}

const List<SettingsCliParam> _btSiteFields = <SettingsCliParam>[
  SettingsCliParam(
    'url',
    help: '站点地址（可能带 passkey，按凭据只收 stdin / 环境变量）；改地址会重新识别',
    required: false,
    secret: true,
  ),
  SettingsCliParam('name', help: '名称，空 = 用主机名', required: false),
  SettingsCliParam(
    'domains',
    help: '逗号分隔的媒体域：anime,movie,tv,novel,audiobook,manga,game',
    required: false,
  ),
  SettingsCliParam('enabled', help: 'true/false，默认 true', required: false),
  SettingsCliParam(
    'insecure_http',
    help: 'true/false，允许明文 http（局域网），默认 false；改动会重新识别',
    required: false,
  ),
  SettingsCliParam(
    'parser',
    help:
        '解析规则 JSON（自动识别不了的站点用；空串 = 去掉规则改回自动识别）；'
        '改动会按规则重新验证',
    required: false,
  ),
  SettingsCliParam(
    'cookie',
    help: '登录 Cookie（只用于带解析规则的站点；凭据，只收 stdin / 环境变量）',
    required: false,
    secret: true,
  ),
];

/// 「BT 站」设置区（`BtSiteSettingsSection`）在控制通道上的条目。
CtlBodyPage buildCtlBtSitesPage() => CtlBodyPage(
  breadcrumb: ctlServicesCrumb(t.bt_site_section_title),
  requiresModules: const <ModuleId>[ModuleId.services],
  visible: ctlResourcesAvailable,
  items: <SettingsItem>[
    SettingsCustomItem(
      id: 'services.bt_sites.cli.sites',
      builder: (SettingsContext _) => const SizedBox.shrink(),
      searchTitle: t.bt_site_section_title,
      cliList: SettingsCliList(
        fields: _btSiteFields,
        list: (SettingsContext c) async => <Map<String, Object?>>[
          for (final BtSiteConfig site in c.appModel.prefsRepo.btSites)
            _btSiteRecord(site),
        ],
        add: (SettingsContext c, Map<String, String> fields) async {
          final String url = (fields['url'] ?? '').trim();
          if (url.isEmpty) throw ArgumentError('缺少字段 url');
          final Set<BtSiteDomain> domains = _parseBtSiteDomains(
            fields['domains'] ?? '',
          );
          final bool allowInsecureHttp = ctlBoolField(
            fields,
            'insecure_http',
            false,
          );
          final BtSiteParserRule? parser = _parseBtSiteParserField(
            fields['parser'] ?? '',
          );
          final String cookie = (fields['cookie'] ?? '').trim();
          final BtSiteProbeResult probe = await _detectBtSite(
            c,
            url,
            allowInsecureHttp: allowInsecureHttp,
            parser: parser,
            cookie: cookie,
          );
          final BtSiteConfig site = probe.applyTo(
            id: newBtSiteId(),
            name: (fields['name'] ?? '').trim(),
            domains: domains,
            enabled: ctlBoolField(fields, 'enabled', true),
            allowInsecureHttp: allowInsecureHttp,
            cookie: cookie,
          );
          await c.appModel.discoveryHost.setBtSites(<BtSiteConfig>[
            ...c.appModel.prefsRepo.btSites,
            site,
          ]);
          return _btSiteRecord(site);
        },
        update:
            (SettingsContext c, String id, Map<String, String> fields) async {
              final BtSiteConfig old = _requireBtSite(c, id);
              final String name = fields['name']?.trim() ?? old.name;
              final Set<BtSiteDomain> domains = fields.containsKey('domains')
                  ? _parseBtSiteDomains(fields['domains']!)
                  : old.domains;
              final bool enabled = ctlBoolField(fields, 'enabled', old.enabled);
              final bool allowInsecureHttp = ctlBoolField(
                fields,
                'insecure_http',
                old.allowInsecureHttp,
              );
              final String? url = fields['url']?.trim();
              final bool parserChanged = fields.containsKey('parser');
              final BtSiteParserRule? parser = parserChanged
                  ? _parseBtSiteParserField(fields['parser']!)
                  : old.parser;
              final String cookie = fields['cookie']?.trim() ?? old.cookie;
              final bool reprobe =
                  (url != null && url != old.baseUrl.toString()) ||
                  allowInsecureHttp != old.allowInsecureHttp ||
                  parserChanged ||
                  cookie != old.cookie;
              final BtSiteConfig next;
              if (reprobe) {
                // 已有规则的站点重新验证时带上规则与 Cookie，不退回自动识别。
                final BtSiteProbeResult probe = await _detectBtSite(
                  c,
                  url ?? old.baseUrl.toString(),
                  allowInsecureHttp: allowInsecureHttp,
                  parser: parser,
                  cookie: cookie,
                );
                next = probe.applyTo(
                  id: old.id,
                  name: name,
                  domains: domains,
                  enabled: enabled,
                  allowInsecureHttp: allowInsecureHttp,
                  cookie: cookie,
                );
              } else {
                next = old.copyWith(
                  name: name,
                  domains: domains,
                  enabled: enabled,
                );
              }
              await c.appModel.discoveryHost.setBtSites(<BtSiteConfig>[
                for (final BtSiteConfig site in c.appModel.prefsRepo.btSites)
                  site.id == id ? next : site,
              ]);
              return _btSiteRecord(next);
            },
        remove: (SettingsContext c, String id) async {
          _requireBtSite(c, id);
          await c.appModel.discoveryHost.setBtSites(<BtSiteConfig>[
            for (final BtSiteConfig site in c.appModel.prefsRepo.btSites)
              if (site.id != id) site,
          ]);
        },
      ),
    ),
  ],
);
