import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_engine/media/torrent/torznab_client.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/media/video/dandanplay_client.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_languages.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi/src/media/video/scraper/tmdb_default_key.dart';
import 'package:fushi/src/media/video/video_settings_actions.dart';
import 'package:fushi/src/pages/implementations/discovery_source_settings_section.dart';
import 'package:fushi/src/pages/implementations/alist_site_settings_section.dart';
import 'package:fushi/src/pages/implementations/bt_site_settings_section.dart';
import 'package:fushi/src/pages/implementations/audiobookshelf_server_settings_section.dart';
import 'package:fushi/src/pages/implementations/kavita/kavita_server_settings_section.dart';
import 'package:fushi/src/pages/implementations/music/music_server_settings.dart';
import 'package:fushi/src/pages/implementations/opds_server_settings_section.dart';
import 'package:fushi/src/pages/implementations/video_external_provider_settings_section.dart';
import 'package:fushi/src/models/app_model.dart'
    show preferencesRepositoryProvider;
import 'package:fushi/src/models/module_registry.dart';
import 'package:fushi/src/media/music/server/music_servers.dart'
    show kMusicServerBitrateChoices;
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/settings/settings_actions.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_detail_page.dart';
import 'package:fushi/src/settings/settings_page_reset.dart'
    show settingsSectionModifiedSummary;
import 'package:fushi/src/sync/jellyfin_settings_widget.dart';
import 'package:fushi/src/sync/plex_settings_widget.dart';
import 'package:fushi/src/sync/plex_video_client.dart' show PlexServerConfig;
import 'package:fushi/src/media/video/media_server/media_server_config.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/jellyfin_video_client.dart'
    show JellyfinServerConfig;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi_engine/media/video/subtitle/open_subtitles_client.dart';
import 'package:fushi_engine/media/video/jimaku_client.dart'
    show jimakuLanguageLabel, kJimakuLanguageCodes;

/// 「在线服务」一级设置分类：第三方 API / 索引器 / 媒体服务器的凭据与端点。
///
/// 此前这些东西按「服务于哪个媒介」散在两页：字幕两家（Jimaku / OpenSubtitles）
/// 在视频页与下载页各挂一份同一组件，刮削三家（MAL / TMDB / AniDB 文件识别 / Jellyfin）在视频，
/// 索引器（内置来源 / Torznab / 发现来源）在下载，Dandanplay 服务器在视频·弹幕。
/// 用户在视频页配完 Jimaku 不知道下载页还有 Torznab；BUG-1712 的双挂载修法是把
/// 症状固化成结构。互联分区那条「同步主机服务配置」开关早已把这组服务当成一个
/// 整体下发（interconnect_service_config.dart），设置页却没有对应的编辑面。
///
/// 成员判据：**第三方**在线服务的凭据/端点/开关。不归此的：qBittorrent（本机下载
/// 后端）、云盘备份后端（与同步模式选择器绑死）、AnkiConnect / Yomitan（各自域的
/// 核心集成）。持久化键一个不动——只是编辑面搬家，零数据迁移。
///
/// 原分区各留一条 [buildOpenServicesItem] 跳转行，用户在字幕/下载语境里仍一步可达。
SettingsDestination buildServicesDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.services,
    // 「功能模块」门控：关掉本模块 = 整条分类不渲染 / 不进搜索索引 / 主从详情不可选
    // （三条渲染路径共用 isVisible）。归属表见 module_registry.dart，别在此另写判据。
    visible: (SettingsContext c) => isSettingsDestinationVisible(
      SettingsDestinationId.services,
      c.appModel.moduleVisibility,
    ),
    title: t.settings_destination_services,
    summary: t.settings_services_summary_accounts,
    icon: FushiIcons.cloud,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'services.subtitles',
        title: t.section_services_subtitles,
        // 2026-10-09 所有者：沿用 AI 页（#2042）的折叠形态。字幕来源是本页最常用
        // 的一组，默认展开；其余两组默认收起。分组头报「N 项已配置」（与行上状态
        // 同一份判据）+「N 项已修改」。顺序保持原样，见 [_servicesSectionSummary]。
        presentation: SettingsSectionPresentation.expanded,
        summaryBuilder: (SettingsContext c) =>
            _servicesSectionSummary('services.subtitles', c),
        items: <SettingsItem>[
          _externalServicePage(
            id: 'services.jimaku',
            title: 'Jimaku',
            scope: VideoExternalProviderScope.jimaku,
            status: (SettingsContext c) => !c.appModel.prefsRepo.jimakuEnabled
                ? t.settings_service_disabled
                : c.appModel.prefsRepo.jimakuApiKey.trim().isEmpty
                ? t.settings_service_not_configured
                : t.settings_service_configured,
            entries: <SettingsBodySearchEntry>[
              SettingsBodySearchEntry(
                id: 'services.jimaku.api_key',
                title: t.video_jimaku_api_key,
                hasRevealTarget: true,
              ),
            ],
          ),
          _externalServicePage(
            id: 'services.opensubtitles',
            title: t.video_opensubtitles_settings_title,
            scope: VideoExternalProviderScope.openSubtitles,
            status: (SettingsContext c) {
              // 偏好永不返回 null（未配置 = 构造默认），所以这里与运行时装配、
              // 详情页开关看的是同一个对象、同一套判据（BUG-2429）。
              final OpenSubtitlesConfig config =
                  c.appModel.prefsRepo.videoSubtitleOpenSubtitlesConfig;
              if (!config.enabled) {
                return t.settings_service_disabled;
              }
              if (config.effectiveApiKey.isEmpty) {
                return t.settings_service_not_configured;
              }
              return config.apiKey.trim().isEmpty
                  ? t.settings_service_builtin
                  : t.settings_service_configured;
            },
            entries: <SettingsBodySearchEntry>[
              SettingsBodySearchEntry(
                id: 'services.opensubtitles.endpoint',
                title: t.video_opensubtitles_endpoint,
                hasRevealTarget: true,
              ),
              SettingsBodySearchEntry(
                id: 'services.opensubtitles.api_key',
                title: t.video_external_api_key,
                hasRevealTarget: true,
              ),
              SettingsBodySearchEntry(
                id: 'services.opensubtitles.username',
                title: t.video_external_username_optional,
                hasRevealTarget: true,
              ),
              SettingsBodySearchEntry(
                id: 'services.opensubtitles.password',
                title: t.video_external_password_optional,
                hasRevealTarget: true,
              ),
              SettingsBodySearchEntry(
                id: 'services.opensubtitles.user_agent',
                title: t.video_opensubtitles_user_agent,
                hasRevealTarget: true,
              ),
            ],
          ),
          _externalServicePage(
            id: 'services.subdl',
            title: 'SubDL',
            scope: VideoExternalProviderScope.subdl,
            status: (SettingsContext c) =>
                !c.appModel.prefsRepo.videoSubtitleSubdlEnabled
                ? t.settings_service_disabled
                : c.appModel.prefsRepo.videoSubtitleSubdlApiKey.trim().isEmpty
                ? t.settings_service_not_configured
                : t.settings_service_configured,
            entries: <SettingsBodySearchEntry>[
              SettingsBodySearchEntry(
                id: 'services.subdl.api_key',
                title: t.video_external_api_key,
                hasRevealTarget: true,
              ),
            ],
          ),
          // 读写走 AppModel 入口，持久化键不变。「搜索字幕的语言」不在本分区：它属于
          // 视频字幕的使用偏好，见 [buildSubtitleSearchLanguageItem]。
          SettingsSwitchItem(
            id: 'services.subtitle_preferences',
            title: t.settings_services_ajatt_title,
            subtitle: t.video_ajatt_enabled_hint,
            icon: FushiIcons.subtitles,
            value: (SettingsContext c) =>
                c.appModel.prefsRepo.videoSubtitleAjattEnabled,
            onChanged: (SettingsContext c, bool value) =>
                c.appModel.setVideoSubtitleAjattEnabled(value),
            defaultValue: true,
          ),
        ],
      ),
      SettingsSection(
        id: 'services.resources',
        title: t.section_services_resources,
        // iOS 上整节不渲染：BT 站、Torznab、内置发现来源这些配置的全部消费端
        // （内置发现源与下载中心）都已按 App Store 合规移除
        // （[StoreRestrictedCapability.externalDiscovery]），留着就是一组配了也
        // 不会生效的字段。用户自己的 OPDS / AList 服务器不在此节，住「媒体服务器」
        // 节、iOS 也保留（2026-10-27 用户拍板，`userConfiguredServersAvailable`）。用 section 级 `visible` 而不是逐项加判据：三条渲染路径
        // （分类正文 / 主从详情 / 设置搜索索引）共用它，逐项写会漏掉搜索索引。
        visible: (_) => StoreRestrictedCapability.externalDiscovery.isAvailable,
        presentation: SettingsSectionPresentation.collapsed,
        summaryBuilder: (SettingsContext c) =>
            _servicesSectionSummary('services.resources', c),
        items: <SettingsItem>[
          // 用户自己添加的 BT 站（Fushi 不内置任何 BT 站）。
          _servicePage(
            id: 'services.bt_sites',
            title: t.bt_site_section_title,
            status: (SettingsContext c) {
              final List<BtSiteConfig> sites = c.appModel.prefsRepo.btSites;
              if (sites.isEmpty) return t.settings_service_not_configured;
              return sites.any((BtSiteConfig site) => site.enabled)
                  ? t.settings_service_configured
                  : t.settings_service_disabled;
            },
            body: (SettingsContext c) => const BtSiteSettingsSection(),
          ),
          _externalServicePage(
            id: 'services.torznab',
            title: t.video_torznab_settings_title,
            scope: VideoExternalProviderScope.torznab,
            status: (SettingsContext c) =>
                c.appModel.prefsRepo.videoResourceTorznabConfigs.isEmpty
                ? t.settings_service_not_configured
                : c.appModel.prefsRepo.videoResourceTorznabConfigs.any(
                    (TorznabIndexerConfig config) => config.enabled,
                  )
                ? t.settings_service_configured
                : t.settings_service_disabled,
          ),
          _servicePage(
            id: 'services.discovery_sources',
            title: t.discovery_sources_settings_title,
            status: (SettingsContext c) => t.settings_service_builtin,
            body: (SettingsContext c) => const DiscoverySourceSettingsSection(),
          ),
        ],
      ),
      SettingsSection(
        id: 'services.metadata',
        title: t.section_services_metadata,
        presentation: SettingsSectionPresentation.collapsed,
        summaryBuilder: (SettingsContext c) =>
            _servicesSectionSummary('services.metadata', c),
        items: <SettingsItem>[
          SettingsNavigationItem(
            id: 'services.metadata.configure',
            title: 'AniDB',
            // 状态与「测试登录」/ 协调器共用同一份配置快照判「配齐」：客户端名
            // 留空走内置身份也算配齐，别按四个偏好键各自判空（BUG-2586）。
            subtitleBuilder: (SettingsContext c) {
              final VideoSourceScrapeGlobalConfig config =
                  VideoSourceScrapeGlobalConfig.fromPreferences(
                    c.appModel.prefsRepo,
                    resolvedTmdbApiKey: '',
                    uiLocaleTag: kFallbackVideoMetadataLocale,
                  );
              if (!config.hashEnabled) {
                return t.settings_service_disabled;
              }
              return config.anidbHashReady
                  ? t.settings_service_configured
                  : t.settings_service_not_configured;
            },
            child: () => SettingsDestination(
              id: SettingsDestinationId.services,
              title: 'AniDB',
              icon: FushiIcons.fingerprint,
              sections: <SettingsSection>[
                SettingsSection(
                  id: 'services.metadata.credentials',
                  items: <SettingsItem>[
                    SettingsSwitchItem(
                      id: 'services.metadata.anidb_hash_enabled',
                      title: t.video_anidb_hash_enabled,
                      subtitle: t.video_anidb_hash_hint,
                      icon: FushiIcons.fingerprint,
                      value: (SettingsContext settingsContext) =>
                          settingsContext.ref
                              .read(preferencesRepositoryProvider)
                              .prefOf<bool>(
                                kVideoAniDbHashEnabledPref,
                                kVideoAniDbHashEnabledDefault,
                              ),
                      onChanged:
                          (SettingsContext settingsContext, bool value) async {
                            await settingsContext.appModel.prefsRepo.setPref(
                              kVideoAniDbHashEnabledPref,
                              value,
                            );
                            await settingsContext.appModel.downloadCenter
                                .reloadVideoDownloadPipelineRuntime();
                          },
                    ),
                    SettingsTextItem(
                      id: 'services.metadata.anidb_username',
                      title: t.video_anidb_username,
                      icon: FushiIcons.person,
                      value: (SettingsContext settingsContext) =>
                          settingsContext.ref
                              .read(preferencesRepositoryProvider)
                              .prefOf<String>(kVideoAniDbUsernamePref, ''),
                      onChanged:
                          (SettingsContext settingsContext, String value) =>
                              commitVideoMetadataRuntimePreference(
                                settingsContext,
                                kVideoAniDbUsernamePref,
                                value,
                              ),
                    ),
                    SettingsTextItem(
                      id: 'services.metadata.anidb_password',
                      title: t.video_anidb_password,
                      icon: FushiIcons.lock,
                      secret: true,
                      value: (SettingsContext settingsContext) =>
                          settingsContext.ref
                              .read(preferencesRepositoryProvider)
                              .prefOf<String>(kVideoAniDbPasswordPref, ''),
                      onChanged:
                          (SettingsContext settingsContext, String value) =>
                              commitVideoMetadataRuntimePreference(
                                settingsContext,
                                kVideoAniDbPasswordPref,
                                value,
                                trimValue: false,
                              ),
                    ),
                    SettingsTextItem(
                      id: 'services.metadata.anidb_udp_api_key',
                      title: t.video_anidb_udp_api_key,
                      subtitle: t.video_anidb_udp_api_key_hint,
                      icon: FushiIcons.lock,
                      secret: true,
                      value: (SettingsContext settingsContext) =>
                          settingsContext.ref
                              .read(preferencesRepositoryProvider)
                              .prefOf<String>(kVideoAniDbUdpApiKeyPref, ''),
                      onChanged:
                          (SettingsContext settingsContext, String value) =>
                              commitVideoMetadataRuntimePreference(
                                settingsContext,
                                kVideoAniDbUdpApiKeyPref,
                                value,
                                trimValue: false,
                              ),
                    ),
                    SettingsTextItem(
                      id: 'services.metadata.anidb_client',
                      title: t.video_source_scrape_anidb_client,
                      subtitle: t.video_source_scrape_anidb_client_hint,
                      icon: Icons.badge_outlined,
                      value: (SettingsContext settingsContext) =>
                          settingsContext.ref
                              .read(preferencesRepositoryProvider)
                              .prefOf<String>(
                                kVideoMetadataAniDbClientNamePref,
                                '',
                              ),
                      onChanged:
                          (
                            SettingsContext settingsContext,
                            String value,
                          ) async {
                            await commitVideoMetadataRuntimePreference(
                              settingsContext,
                              kVideoMetadataAniDbClientNamePref,
                              value,
                            );
                          },
                    ),
                    SettingsTextItem(
                      id: 'services.metadata.anidb_client_version',
                      title: t.video_source_scrape_anidb_client_version,
                      subtitle: t.video_source_scrape_anidb_client_version_hint,
                      icon: Icons.numbers_outlined,
                      placeholder: '1',
                      value: (SettingsContext settingsContext) =>
                          settingsContext.ref
                              .read(preferencesRepositoryProvider)
                              .prefOf<String>(
                                kVideoMetadataAniDbClientVersionPref,
                                '',
                              ),
                      onChanged:
                          (
                            SettingsContext settingsContext,
                            String value,
                          ) async {
                            await commitVideoMetadataRuntimePreference(
                              settingsContext,
                              kVideoMetadataAniDbClientVersionPref,
                              value,
                            );
                          },
                    ),
                    // 填完账号能当场验证登录（BUG-2581）：以前只有跑一次刮削、翻报告才知道。
                    SettingsActionItem(
                      id: 'services.metadata.anidb_login_test',
                      title: t.video_anidb_login_test,
                      subtitle: t.video_anidb_login_test_hint,
                      icon: Icons.login_outlined,
                      onTap: testAniDbLogin,
                      cli: SettingsCliAction(
                        run:
                            (
                              SettingsContext c,
                              Map<String, String> args,
                            ) async {
                              final ({bool ok, String message}) result =
                                  await verifyAniDbLogin(c.appModel.prefsRepo);
                              if (!result.ok) throw StateError(result.message);
                              return <String, Object?>{
                                'ok': result.ok,
                                'message': result.message,
                              };
                            },
                      ),
                    ),
                    // HTTP 资料接口与 UDP 是 AniDB 上两条登记（BUG-2623），
                    // 状态行只按解析出的 HTTP 身份展示，不借用 UDP 身份。
                    SettingsStatusItem(
                      id: 'services.metadata.anidb_http_api',
                      title: t.video_anidb_http_api,
                      icon: FushiIcons.cloud,
                      subtitleBuilder: (SettingsContext c) =>
                          anidbHttpApiStatusLabel(
                            VideoSourceScrapeGlobalConfig.fromPreferences(
                              c.appModel.prefsRepo,
                              resolvedTmdbApiKey: '',
                              uiLocaleTag: kFallbackVideoMetadataLocale,
                            ),
                          ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          SettingsNavigationItem(
            id: 'services.metadata.tmdb',
            title: 'TMDB',
            subtitleBuilder: (SettingsContext c) =>
                (c.ref
                        .read(preferencesRepositoryProvider)
                        .prefOf<String>(kVideoScraperTmdbApiKeyPref, ''))
                    .trim()
                    .isEmpty
                ? t.settings_service_builtin
                : t.settings_service_configured,
            child: () => SettingsDestination(
              id: SettingsDestinationId.services,
              title: 'TMDB',
              icon: FushiIcons.key,
              sections: <SettingsSection>[
                SettingsSection(
                  id: 'services.tmdb.credentials',
                  items: <SettingsItem>[
                    // 自定义 TMDB API key —— **内置 key 的逃生口**，不是必填项。
                    //
                    // 刮削默认用随包内置的项目 key（见 tmdb_default_key.dart），绝大多数用户
                    // 永远不需要碰这里。留这个入口只为两种情况：① 内置 key 被 TMDB 吊销/限流
                    // 时用户能自救；② 用户想用自己的配额。留空 = 用内置 key。
                    //
                    // secret: true → 明文遮蔽 + 眼睛按钮，与其它 API key 项一致。
                    SettingsTextItem(
                      id: 'services.metadata.tmdb_api_key',
                      title: t.video_setting_tmdb_key,
                      subtitle: t.video_setting_tmdb_key_hint,
                      icon: FushiIcons.key,
                      secret: true,
                      value: (SettingsContext settingsContext) =>
                          settingsContext.ref
                              .read(preferencesRepositoryProvider)
                              .prefOf<String>(kVideoScraperTmdbApiKeyPref, ''),
                      onChanged:
                          (SettingsContext settingsContext, String value) =>
                              commitVideoMetadataRuntimePreference(
                                settingsContext,
                                kVideoScraperTmdbApiKeyPref,
                                value,
                              ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          // 楽天ブックス书籍检索凭据（书籍「在线匹配封面」的可选源）。两项都填了楽天
          // 才出现在源下拉里。凭据设备本地：不进备份 / 同步 / Profile（键登记见
          // preference_keys.dart）。
          SettingsNavigationItem(
            id: 'services.metadata.rakuten_books',
            title: '楽天ブックス',
            subtitleBuilder: (SettingsContext c) =>
                c.appModel.bookScrapeRakutenCredentials.isComplete
                ? t.settings_service_configured
                : t.settings_service_not_configured,
            child: () => SettingsDestination(
              id: SettingsDestinationId.services,
              title: '楽天ブックス',
              icon: FushiIcons.key,
              sections: <SettingsSection>[
                SettingsSection(
                  id: 'services.rakuten_books.credentials',
                  items: <SettingsItem>[
                    SettingsTextItem(
                      id: 'services.metadata.rakuten_application_id',
                      title: t.book_scrape_rakuten_application_id,
                      subtitle: t.book_scrape_rakuten_settings_hint,
                      icon: FushiIcons.key,
                      secret: true,
                      value: (SettingsContext c) =>
                          c.appModel.prefsRepo.bookScrapeRakutenApplicationId,
                      onChanged: (SettingsContext c, String value) => c
                          .appModel
                          .prefsRepo
                          .setBookScrapeRakutenApplicationId(value),
                    ),
                    SettingsTextItem(
                      id: 'services.metadata.rakuten_access_key',
                      title: t.book_scrape_rakuten_access_key,
                      subtitle: t.book_scrape_rakuten_settings_hint,
                      icon: FushiIcons.lock,
                      secret: true,
                      value: (SettingsContext c) =>
                          c.appModel.prefsRepo.bookScrapeRakutenAccessKey,
                      onChanged: (SettingsContext c, String value) => c
                          .appModel
                          .prefsRepo
                          .setBookScrapeRakutenAccessKey(value),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
      buildMediaServersSection(),
      // 弹幕服务器与媒体服务器的账号不是一类东西，单独成区更好找。
      SettingsSection(
        id: 'services.danmaku',
        title: t.section_video_danmaku,
        items: <SettingsItem>[
          SettingsNavigationItem(
            id: 'services.danmaku.configure',
            title: 'Dandanplay',
            subtitleBuilder: (SettingsContext c) =>
                c.appModel.prefsRepo.videoDanmakuConfig.baseUrl.trim().isEmpty
                ? t.settings_service_builtin
                : t.settings_service_configured,
            child: () => SettingsDestination(
              id: SettingsDestinationId.services,
              title: 'Dandanplay',
              icon: FushiIcons.server,
              sections: <SettingsSection>[
                SettingsSection(
                  id: 'services.danmaku.endpoint',
                  items: <SettingsItem>[
                    SettingsTextItem(
                      id: 'services.danmaku.server_url',
                      title: t.video_setting_danmaku_server_url,
                      icon: FushiIcons.server,
                      keyboardType: TextInputType.url,
                      value: (SettingsContext settingsContext) =>
                          settingsContext
                              .appModel
                              .prefsRepo
                              .videoDanmakuConfig
                              .baseUrl,
                      onChanged:
                          (
                            SettingsContext settingsContext,
                            String value,
                          ) async {
                            final DandanplayConfig current = settingsContext
                                .appModel
                                .prefsRepo
                                .videoDanmakuConfig;
                            await settingsContext.appModel.prefsRepo
                                .setVideoDanmakuConfig(
                                  current.copyWith(baseUrl: value.trim()),
                                );
                            settingsContext.refresh();
                          },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    ],
  );
}

/// 「搜索字幕的语言」：在线字幕检索（Jimaku 等）用的默认语言。
///
/// 它决定的是视频字幕的行为而不是哪个账号，所以由「视频 › 字幕」放置；定义留在
/// 本文件以沿用 Jimaku 语言表。因为离开了在线服务分类，分类级的模块门控要在
/// 这里补上，保证「在线服务」模块关掉时它仍不出现。
SettingsItem buildSubtitleSearchLanguageItem() {
  return SettingsSegmentedItem<String>(
    id: 'services.subtitle_default_language',
    title: t.settings_services_subtitle_search_language_title,
    subtitle: t.video_setting_jimaku_default_language_hint,
    icon: FushiIcons.language,
    dropdown: true,
    visible: (SettingsContext c) => isSettingsDestinationVisible(
      SettingsDestinationId.services,
      c.appModel.moduleVisibility,
    ),
    options: <SettingsSegmentOption<String>>[
      SettingsSegmentOption<String>(
        value: '',
        label: t.video_jimaku_language_follow_video,
      ),
      for (final String language in kJimakuLanguageCodes)
        SettingsSegmentOption<String>(
          value: language,
          label: jimakuLanguageLabel(language),
        ),
    ],
    selected: (SettingsContext c) => c.appModel.prefsRepo.jimakuDefaultLanguage,
    onChanged: (SettingsContext c, String value) =>
        c.appModel.setJimakuDefaultLanguage(value),
    defaultValue: '',
  );
}

/// 在线服务分组头的摘要：「N 项已配置」+「N 项已修改」，都为零就不显示。
///
/// 「已配置」直接数本组可见服务行**当前显示的状态文案**是否为
/// [t.settings_service_configured]——与行上状态同一份判据、逐字一致，不另写一套
/// 「配齐」规则（AniDB 的判据见 BUG-2586，必须走配置快照）。「使用内置配置」
/// 不算：那是用户什么都没填。「已修改」数的是 AJATT / 默认字幕语言这类有默认值的
/// 声明式行（与页级「恢复本页默认」同一判据）。
///
/// 分组顺序**保持原样**、不把已配置的组挪到前面：位置稳定才有肌肉记忆、顶部
/// 分区跳转条与焦点遍历顺序也不随配置变化跳动；状态已由摘要在收起时报出。
String? _servicesSectionSummary(String sectionId, SettingsContext context) {
  final SettingsSection section = buildServicesDestination().sections
      .firstWhere((SettingsSection s) => s.id == sectionId);
  final String configuredLabel = t.settings_service_configured;
  final int configured = section.items
      .where(
        (SettingsItem item) =>
            item is SettingsNavigationItem &&
            item.isVisible(context) &&
            item.resolveSubtitle(context) == configuredLabel,
      )
      .length;
  final String? modified = settingsSectionModifiedSummary(section, context);
  final List<String> parts = <String>[
    if (configured > 0) t.settings_services_configured_count(n: configured),
    if (modified != null) modified,
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

SettingsNavigationItem _externalServicePage({
  required String id,
  required String title,
  required VideoExternalProviderScope scope,
  required SettingsSubtitleBuilder status,
  List<SettingsBodySearchEntry> entries = const <SettingsBodySearchEntry>[],
}) => _servicePage(
  id: id,
  title: title,
  status: status,
  entries: entries,
  body: (SettingsContext c) =>
      VideoExternalProviderSettingsSection(scope: scope),
);

SettingsNavigationItem _servicePage({
  required String id,
  required String title,
  required SettingsSubtitleBuilder status,
  required SettingsItemBuilder body,
  List<SettingsBodySearchEntry> entries = const <SettingsBodySearchEntry>[],
  List<SettingsSection> sections = const <SettingsSection>[],
}) => SettingsNavigationItem(
  id: id,
  title: title,
  subtitleBuilder: status,
  child: () => SettingsDestination(
    id: SettingsDestinationId.services,
    title: title,
    icon: FushiIcons.cloud,
    sections: sections,
    body: body,
    bodySearchEntries: entries,
  ),
);

/// 从别的分区跳到「在线服务」的导航行（视频·字幕、下载各放一条）。
///
/// 迁走的条目不在原地留副本——那正是 BUG-1712 双挂载的老路；留一条跳转让原语境
/// 里的用户一步到达。推整页详情路由而非切主从选中态：主从壳没有对外的选分区
/// API，而 pushed 详情页在宽/窄两种布局下都成立（搜索结果在窄屏也是这样跳的）。
SettingsNavigationItem buildOpenServicesItem(String id) {
  return SettingsNavigationItem(
    id: id,
    title: t.settings_destination_services,
    subtitle: t.settings_services_link_subtitle,
    icon: FushiIcons.cloud,
    showIcon: true,
    // 与它指向的分类同门控：services 模块关掉时整行不渲染。留着就是一条通往已关
    // 模块的暗门（宿主分类——视频 / 下载——可能仍开着，所以宿主的 destination 级
    // 门控盖不住这一行）。
    visible: (SettingsContext c) => isSettingsDestinationVisible(
      SettingsDestinationId.services,
      c.appModel.moduleVisibility,
    ),
    onTap: (SettingsContext settingsContext) async {
      await pushSettingsPage(
        settingsContext,
        (_) => SettingsDetailPage(destination: buildServicesDestination()),
      );
    },
  );
}

/// 「在线服务 › 媒体服务器 › 服务器曲库」行的状态：只读本地偏好（与 OPDS / Kavita /
/// Audiobookshelf 行同一种同步判据）。加过 OpenSubsonic、打开了 Apple Music，或已把
/// 任一台服务器（含 Jellyfin 家族）混排进曲库，都算已配置。
String musicServersSettingsStatus(SettingsContext c) {
  final bool configured =
      c.appModel.prefsRepo.musicSubsonicServers.isNotEmpty ||
      c.appModel.prefsRepo.musicAppleMusicEnabled ||
      c.appModel.prefsRepo.musicServerLibraryMix.isNotEmpty;
  return configured
      ? t.settings_service_configured
      : t.settings_service_not_configured;
}

/// 服务器曲库子页：设置 › 在线服务 › 媒体服务器的那一行，与曲库页「来源 › 添加 ›
/// 服务器」共用这一棵树（同壳、同正文、同串流音质行），不在模块页另拼一份。
///
/// 串流音质 `services.music_servers.bitrate` 是声明式行（设置搜索、控制通道、页级
/// 「恢复默认」都认得）；偏好键 `musicServerMaxBitrate` 不变，只是编辑面搬家。
SettingsDestination buildMusicServersDestination() => SettingsDestination(
  id: SettingsDestinationId.services,
  title: t.music_servers_title,
  icon: FushiIcons.cloud,
  body: (SettingsContext c) => MusicServerSettingsBody(appModel: c.appModel),
  bodySearchEntries: <SettingsBodySearchEntry>[
    SettingsBodySearchEntry(
      id: 'services.music_servers.add_subsonic',
      title: t.music_server_add_subsonic,
      subtitle: 'OpenSubsonic · Subsonic · Navidrome',
    ),
    SettingsBodySearchEntry(
      id: 'services.music_servers.apple_music',
      title: t.music_apple_music_enable,
      subtitle: t.music_apple_music_enable_hint,
    ),
  ],
  sections: <SettingsSection>[
    SettingsSection(
      id: 'services.music_servers.playback',
      items: <SettingsItem>[
        SettingsSegmentedItem<int>(
          id: 'services.music_servers.bitrate',
          title: t.music_server_bitrate_title,
          subtitle: t.music_server_bitrate_hint,
          icon: FushiIcons.highQuality,
          defaultValue: 0,
          options: <SettingsSegmentOption<int>>[
            SettingsSegmentOption<int>(
              value: 0,
              label: t.music_server_bitrate_original,
            ),
            for (final int kbps in kMusicServerBitrateChoices)
              SettingsSegmentOption<int>(value: kbps, label: '$kbps kbps'),
          ],
          selected: (SettingsContext c) =>
              c.appModel.prefsRepo.musicServerMaxBitrate,
          onChanged: (SettingsContext c, int v) =>
              c.appModel.prefsRepo.setMusicServerMaxBitrate(v),
        ),
      ],
    ),
  ],
);

/// Reads saved authentication locally; a saved token is configuration, not proof
/// of a currently reachable server. Network validation remains in its real page.
class _JellyfinSettingsLink extends StatefulWidget {
  const _JellyfinSettingsLink({required this.settingsContext});
  final SettingsContext settingsContext;

  @override
  State<_JellyfinSettingsLink> createState() => _JellyfinSettingsLinkState();
}

class _JellyfinSettingsLinkState extends State<_JellyfinSettingsLink> {
  late Future<JellyfinServerConfig?> _config;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _config = SyncRepository(
      widget.settingsContext.appModel.database,
    ).getJellyfinServer();
  }

  Future<void> _open() async {
    // 必须走 `.subPage`：默认构造器按 id 回顶层 schema 找「最新声明」，而这页
    // 复用父分类 `services` 的 id，按 id 找回来的是整页「在线服务」（BUG-2485）。
    await pushSettingsPage(
      widget.settingsContext,
      (_) => const SettingsDetailPage.subPage(buildJellyfinSettingsDestination),
    );
    if (mounted) {
      setState(_load);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<JellyfinServerConfig?>(
    future: _config,
    builder:
        (BuildContext context, AsyncSnapshot<JellyfinServerConfig?> snapshot) =>
            AdaptiveSettingsNavigationRow(
              title: 'Jellyfin · Emby',
              subtitle: snapshot.connectionState != ConnectionState.done
                  ? t.jellyfin_settings_title
                  : snapshot.data == null
                  ? t.settings_service_not_configured
                  : t.settings_service_configured,
              onTap: _open,
            ),
  );
}

/// Jellyfin / Emby 配置子页。两枚全局偏好是 schema 行（设置搜索、控制通道、伴屏
/// 都认得）；已登录服务器列表与登录表单是正文（记录列表的控制通道入口是
/// `services.media_server.jellyfin` 行的 cliList）。
SettingsDestination buildJellyfinSettingsDestination() => SettingsDestination(
  id: SettingsDestinationId.services,
  title: 'Jellyfin · Emby',
  icon: FushiIcons.cloud,
  sections: <SettingsSection>[
    SettingsSection(
      id: 'services.media_server.jellyfin.library',
      items: <SettingsItem>[
        // B4：混排是显式 opt-in（默认关）：开了才把服务器条目拍平混进首页 /
        // 系列 / 全部视频；关着时条目只在「媒体服务器」分区按服务器自己的树浏览。
        SettingsSwitchItem(
          id: 'services.media_server.jellyfin.show_in_library',
          title: t.jellyfin_show_in_library_title,
          subtitle: t.jellyfin_show_in_library_hint,
          value: (SettingsContext c) =>
              c.ref.read(preferencesRepositoryProvider).jellyfinShowInLibrary,
          onChanged: (SettingsContext c, bool value) async {
            await c.ref
                .read(preferencesRepositoryProvider)
                .setJellyfinShowInLibrary(value);
            c.refresh();
          },
          defaultValue: false,
        ),
        // BUG-1891 止血阀 ①：进页面自动枚举的总开关（默认开，小库无感）。全局
        // 偏好（非每服务器——换服务器重登也该保持）。混排关着时没有意义——库页
        // 根本不会去问服务器要拍平清单——所以禁用而不是藏起来，用户能看出两者的
        // 从属关系。
        SettingsSwitchItem(
          id: 'services.media_server.jellyfin.auto_list_videos',
          title: t.jellyfin_auto_list_title,
          subtitle: t.jellyfin_auto_list_hint,
          value: (SettingsContext c) =>
              c.ref.read(preferencesRepositoryProvider).jellyfinAutoListVideos,
          enabled: (SettingsContext c) =>
              c.ref.read(preferencesRepositoryProvider).jellyfinShowInLibrary,
          onChanged: (SettingsContext c, bool value) async {
            await c.ref
                .read(preferencesRepositoryProvider)
                .setJellyfinAutoListVideos(value);
            c.refresh();
          },
          defaultValue: true,
        ),
      ],
    ),
  ],
  body: (SettingsContext c) => JellyfinConfigWidget(settingsContext: c),
);

/// Plex 配置子页。正文是已登录服务器列表、plex.tv PIN 登录与手动添加；PIN 登录
/// 在控制通道上是本页入口行的流程入口（后台任务：打印授权链接与 PIN，
/// `fushi_cli task get <id> --wait 60` 等结果）。
SettingsDestination buildPlexSettingsDestination() => SettingsDestination(
  id: SettingsDestinationId.services,
  title: 'Plex',
  icon: FushiIcons.cloud,
  sections: const <SettingsSection>[],
  body: (SettingsContext c) => PlexConfigWidget(settingsContext: c),
);

/// Plex 入口行：与 [_JellyfinSettingsLink] 同形，只读本地配置判「已配置」。
class _PlexSettingsLink extends StatefulWidget {
  const _PlexSettingsLink({required this.settingsContext});
  final SettingsContext settingsContext;

  @override
  State<_PlexSettingsLink> createState() => _PlexSettingsLinkState();
}

class _PlexSettingsLinkState extends State<_PlexSettingsLink> {
  late Future<bool> _configured;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _configured = SyncRepository(widget.settingsContext.appModel.database)
        .getMediaServers()
        .then(
          (List<MediaServerConfig> servers) =>
              servers.any((MediaServerConfig s) => s is PlexServerConfig),
        );
  }

  Future<void> _open() async {
    // 与 Jellyfin 入口同理必须走 `.subPage`（BUG-2485）。
    await pushSettingsPage(
      widget.settingsContext,
      (_) => const SettingsDetailPage.subPage(buildPlexSettingsDestination),
    );
    if (mounted) {
      setState(_load);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: _configured,
    builder: (BuildContext context, AsyncSnapshot<bool> snapshot) =>
        AdaptiveSettingsNavigationRow(
          title: 'Plex',
          subtitle: snapshot.connectionState != ConnectionState.done
              ? t.video_library_media_servers
              : snapshot.data == true
              ? t.settings_service_configured
              : t.settings_service_not_configured,
          onTap: _open,
        ),
  );
}

/// AniDB HTTP 资料接口的静态状态：只看配置快照里的 **HTTP** 身份（与 UDP 分开，
/// BUG-2623）。运行期被 AniDB 拒绝（302 闩）/ 封禁不在这里体现。
String anidbHttpApiStatusLabel(VideoSourceScrapeGlobalConfig config) =>
    config.anidbHttpClientConfigured
    ? t.video_anidb_http_api_available(
        client: config.anidbHttpClientName,
        version: '${config.anidbHttpClientVersion}',
      )
    : t.video_anidb_http_api_unregistered;

/// 「媒体服务器」一节（Jellyfin / Emby / Plex / OPDS / AList / Kavita / ABS / 音乐服务器）：
/// 设置 › 在线服务 里嵌这一节，[buildMediaServersDestination] 独立页也用这同一节，
/// 两处不各写一份。
SettingsSection buildMediaServersSection() {
  // 媒体服务器保持常显不折叠：Jellyfin / Plex 两行的「已配置」要异步读数据库
  // （_JellyfinSettingsLink / _PlexSettingsLink），同步的分组摘要数不到它们，
  // 收起后摘要只会少报；三行本身已各带状态，常显即可。
  return SettingsSection(
    id: 'services.media',
    title: t.video_library_media_servers,
    items: <SettingsItem>[
      SettingsCustomItem(
        id: 'services.media_server.jellyfin',
        searchTitle: 'Jellyfin · Emby · ${t.jellyfin_settings_title}',
        cliList: buildJellyfinCliList(),
        child: buildJellyfinSettingsDestination,
        builder: (SettingsContext c) =>
            _JellyfinSettingsLink(settingsContext: c),
      ),
      SettingsCustomItem(
        id: 'services.media_server.plex',
        searchTitle: 'Plex · ${t.video_library_media_servers}',
        cliList: buildPlexCliList(),
        child: buildPlexSettingsDestination,
        builder: (SettingsContext c) => _PlexSettingsLink(settingsContext: c),
      ),
      // 以下四项都是用户自己填地址的服务器（同 Jellyfin / Plex）：浏览、阅读 /
      // 串流与下载到本机都不属于 App Store 受限能力，iOS 也保留（2026-10-27 用户
      // 拍板，判据 `userConfiguredServersAvailable`，见 store_compliance.dart）。
      // 所以放在常显的这一节，而不是 iOS 上整节隐藏的「资源」里。
      _servicePage(
        id: 'services.opds_servers',
        title: t.discovery_opds_settings_title,
        status: (SettingsContext c) =>
            c.appModel.prefsRepo.discoveryOpdsServers.isEmpty
            ? t.settings_service_not_configured
            : t.settings_service_configured,
        body: (SettingsContext c) => const OpdsServerSettingsSection(),
      ),
      _servicePage(
        id: 'services.alist_sites',
        title: t.discovery_alist_settings_title,
        status: (SettingsContext c) =>
            c.appModel.prefsRepo.discoveryAListSites.isEmpty
            ? t.settings_service_not_configured
            : t.settings_service_configured,
        body: (SettingsContext c) => const AListSiteSettingsSection(),
      ),
      _servicePage(
        id: 'services.kavita_servers',
        title: t.kavita_settings_title,
        status: (SettingsContext c) =>
            c.appModel.prefsRepo.kavitaServers.isEmpty
            ? t.settings_service_not_configured
            : t.settings_service_configured,
        body: (SettingsContext c) => const KavitaServerSettingsSection(),
      ),
      _servicePage(
        id: 'services.audiobookshelf_servers',
        title: t.discovery_audiobookshelf_settings_title,
        status: (SettingsContext c) =>
            c.appModel.prefsRepo.discoveryAudiobookshelfServers.isEmpty
            ? t.settings_service_not_configured
            : t.settings_service_configured,
        body: (SettingsContext c) =>
            const AudiobookshelfServerSettingsSection(),
        // 首页「继续」混排是显式 opt-in（默认关，与 Jellyfin 的「在视频库中混排
        // 显示」同原则）。schema 原生开关：设置搜索 / 控制通道 / 覆盖测试都认得。
        sections: <SettingsSection>[
          SettingsSection(
            id: 'services.audiobookshelf.home',
            items: <SettingsItem>[
              SettingsSwitchItem(
                id: 'services.audiobookshelf.show_in_home',
                title: t.discovery_audiobookshelf_home_continue_title,
                subtitle: t.discovery_audiobookshelf_home_continue_hint,
                value: (SettingsContext c) =>
                    c.appModel.prefsRepo.audiobookshelfShowInHome,
                onChanged: (SettingsContext c, bool value) =>
                    c.appModel.prefsRepo.setAudiobookshelfShowInHome(value),
                defaultValue: false,
              ),
            ],
          ),
        ],
      ),
      // 音乐的服务器曲库（OpenSubsonic 增删、Jellyfin 家族与 OpenSubsonic 的混排开关、
      // Apple Music、串流音质）：和上面几项一样是用户自填地址的服务器凭据，与它们同
      // 一节、同一种行（PR #3039 遗留，反馈 983broef-P）。曲库页「来源 › 添加 ›
      // 服务器」推的也是同一个 [buildMusicServersDestination]，两处不各写一份。
      SettingsNavigationItem(
        id: 'services.music_servers',
        title: t.music_servers_title,
        subtitleBuilder: musicServersSettingsStatus,
        child: buildMusicServersDestination,
      ),
    ],
  );
}

/// 媒体服务器管理独立页：「去设置添加服务器」类入口推它（[SettingsDetailPage.subPage]）。
///
/// 用户 2026-11-24 拍板（BUG-5445）：只要媒体服务器页签 / 入口在，就一定进得去服务器
/// 设置，不管「在线服务」模块开没开——已登录的服务器在模块关着时照样能浏览 / 播放，
/// 增删改服务器是它的一部分。所以本页**不挂** [buildServicesDestination] 的模块门
/// （`visible` 留空）；在线服务分类里其余条目（字幕源 / 索引器 / 刮削凭据 / 弹幕等）
/// 仍随分类一起受模块门控。id 沿用 services（子页同父分类 id，见
/// [SettingsDetailPage.subPage]）。
SettingsDestination buildMediaServersDestination() => SettingsDestination(
  id: SettingsDestinationId.services,
  title: t.video_library_media_servers,
  icon: FushiIcons.server,
  sections: <SettingsSection>[buildMediaServersSection()],
);
