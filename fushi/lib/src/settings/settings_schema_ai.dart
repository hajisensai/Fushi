import 'package:material_ui/material_ui.dart';
import 'package:fushi_engine/ai/mcp_client/mcp_client_toolbox.dart'
    show McpServerStatus;
import 'package:fushi_engine/ai/web_knowledge.dart';
import 'package:fushi_engine/media/library_curate/library_curate_run.dart'
    show LibraryCurateAiBlock, LibraryCurateState;
import 'package:fushi_engine/media/library_curate/library_curator.dart'
    show LibraryCurator;
import 'package:fushi_engine/media/video/acquisition/video_acquisition_models.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/ai/ai_srs_field_actions.dart';
import 'package:fushi/src/ai/ai_srs_field_assistant.dart' show AiSrsFieldTask;
import 'package:fushi/src/pages/implementations/srs/srs_field_ai_action.dart'
    show
        srsFieldAiOutputLanguage,
        srsFieldAiOutputLanguageName,
        srsFieldAiOutputLanguageTags;
import 'package:fushi/src/pages/implementations/srs/srs_field_ai_prompt_editor_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_ai_sheet.dart'
    show srsFieldAiTaskLabel;
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/settings_shared.dart'
    show AdaptiveSettingsNavigationRow;
import 'package:fushi/src/ai/agent/ai_agent_controller.dart'
    show AiAgentController;
import 'package:fushi/src/ai/mcp/ai_mcp_access.dart';
import 'package:fushi/src/ai/mcp/ai_mcp_ui.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/pages/implementations/ai_agent_history_page.dart';
import 'package:fushi/src/pages/implementations/ai_agent_page.dart';
import 'package:fushi/src/pages/implementations/ai_mcp_servers_page.dart'
    show openAiMcpServersPage;
import 'package:fushi/src/pages/implementations/ai_provider_settings_section.dart';
import 'package:fushi/src/pages/implementations/ai_web_knowledge_sites_section.dart';
import 'package:fushi/src/pages/implementations/ai_web_search_section.dart';
import 'package:fushi/src/media/library_curate/library_curate_auto.dart'
    show appLibraryCurator, libraryCurateActiveAiBlock;
import 'package:fushi/src/models/module_registry.dart' show isAiModuleEnabled;
import 'package:fushi/src/media/library_curate/library_agent_review_state.dart'
    show LibraryAgentReviewState;
import 'package:fushi/src/media/collections/library_organize_runner.dart'
    show runLibraryCurateInteractive;
import 'package:fushi/src/pages/implementations/library_organize_history_page.dart';
import 'package:fushi/src/pages/implementations/torrent_settings_section.dart'
    show kDownloadExecutionHostSettingsItemId;
import 'package:fushi/src/settings/ai_field_prompt_variants_cli.dart';
import 'package:fushi/src/settings/settings_actions.dart' show pushSettingsPage;
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_detail_page.dart'
    show SettingsDetailPage;
import 'package:fushi/src/settings/settings_schema_downloads.dart'
    show buildDownloadsDestination;
import 'package:fushi/src/settings/settings_search.dart'
    show SettingsSearchReveal;
import 'package:fushi/src/settings/settings_kit.dart' show settingsResetSpecFor;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart'
    show subtitleLanguageNativeName;

/// 「AI」一级设置分类：用户自配的大模型提供商 + 每个功能用哪家。
///
/// 归在独立的「AI」模块（`ModuleId.ai`，2026-10-13 起；此前挂在 `services` 下）：
/// 用户要能把 AI 整块关掉而不连坐在线服务。判据表见 `module_registry.dart`，别在
/// 此另写一份。
///
/// 提供商与功能指派走 [SettingsDestination.body] 逃生口：提供商是一份**可增删的
/// 记录列表**（每条还带自己的探测状态与模型下拉），schema 的声明式 item 树表达
/// 不了；与 OPDS / Torznab 段同一条切法。body 之后再挂声明式 section（`AI 下视频`
/// 的画质 / 片源 / 码率 / 字幕语言默认值），`bodyBeforeSections` 让 body 排在前面。
///
/// **必须零参、返回纯字面量树**：schema 按 locale 缓存（见 `settings_schema.dart`
/// 的 `_SettingsSchemaCache`），任何构造期读运行状态的口子都会让缓存发陈旧数据，
/// 守卫 `test/settings/settings_schema_cache_test.dart` 钉死这条。
SettingsDestination buildAiDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.ai,
    title: t.ai_settings_title,
    summary: t.ai_settings_summary,
    icon: FushiIcons.aiAssistant,
    body: (SettingsContext settingsContext) =>
        const AiProviderSettingsSection(),
    bodyBeforeSections: true,
    sections: <SettingsSection>[
      // AI 助手（spec 2026-10-26）：打开对话 + 操作记录（过了会话也能撤销）。
      SettingsSection(
        id: 'ai.agent',
        title: t.ai_feature_agent,
        items: <SettingsItem>[
          SettingsActionItem(
            id: 'ai.agent_open',
            title: t.ai_agent_title,
            subtitle: t.ai_feature_agent_summary,
            icon: FushiIcons.aiAssistant,
            cli: const SettingsCliAction.unsupported(
              '对话页只在界面里开；命令行用 fushi_cli ai ask "<一句话>"',
            ),
            onTap: (SettingsContext c) => pushAiAgentPage(c.context),
          ),
          SettingsActionItem(
            id: 'ai.agent_history',
            title: t.ai_agent_history_title,
            subtitle: t.ai_agent_history_summary,
            icon: FushiIcons.history,
            cli: const SettingsCliAction.unsupported(
              '操作记录只在界面里看；命令行用 fushi_cli ai log / fushi_cli ai undo <id>',
            ),
            onTap: (SettingsContext c) =>
                openAiAgentHistoryPage(c.context, c.appModel),
          ),
          // 反方向：AI 助手当 MCP 客户端，调用户接入的外部 MCP server（spec
          // docs/specs/2026-11-05-ai-mcp-client-design.md）。各平台都有（网络地址型
          // server）；本地程序型只在桌面，由页面自己判断。配置只能在这页亲手改。
          SettingsActionItem(
            id: 'ai.mcp_servers',
            title: t.ai_mcp_client_title,
            subtitle: t.ai_mcp_client_summary,
            icon: FushiIcons.hub,
            cli: const SettingsCliAction.unsupported(
              'MCP 服务器只在设置页里由用户亲手配置：本地程序型 server 会在本机执行命令，'
              '不能由控制通道或 AI 自己添加',
            ),
            onTap: (SettingsContext c) => openAiMcpServersPage(
              c.context,
              c.prefs,
              liveStatuses: () =>
                  AiAgentController.instanceOrNull?.mcpToolbox.statuses ??
                  const <String, McpServerStatus>{},
            ),
          ),
        ],
      ),
      // 外部访问：外部 AI 程序反过来调用本机 Fushi，和「AI 助手」方向相反，单独成组。
      SettingsSection(
        id: 'ai.section.external_access',
        title: t.settings_ai_section_external_access,
        visible: (_) => isDesktopPlatform,
        items: <SettingsItem>[
          // 外部 AI 访问（MCP，docs/mcp-external-ai.md）：只在桌面（挂在本机控制通道
          // `/mcp` 上）。默认关；授权开关与配对令牌只能在这里亲手操作——AI 自己的
          // settings.set 写不进开关（userOnly），令牌不经控制通道签发。
          SettingsSwitchItem(
            id: 'ai.mcp_access',
            title: t.ai_mcp_access,
            subtitle: t.ai_mcp_access_hint,
            icon: FushiIcons.link,
            userOnly: true,
            visible: (_) => isDesktopPlatform,
            value: (SettingsContext c) => c.prefs.aiMcpEnabled,
            onChanged: (SettingsContext c, bool value) =>
                c.prefs.setAiMcpEnabled(value),
            defaultValue: false,
          ),
          SettingsActionItem(
            id: 'ai.mcp_token',
            title: t.ai_mcp_token,
            subtitle: t.ai_mcp_token_hint,
            icon: FushiIcons.key,
            visible: (SettingsContext c) =>
                isDesktopPlatform && c.prefs.aiMcpEnabled,
            cli: const SettingsCliAction.unsupported(
              '配对令牌只在设置页里由用户亲手生成：令牌授权的是外部 AI，不能由控制通道或 AI 自己签发',
            ),
            onTap: (SettingsContext c) => showAiMcpTokenIssueDialog(
              c.context,
              () => issueAiMcpToken(c.prefs),
            ),
          ),
        ],
      ),
      // 联网资料：app 自己抓条目正文喂给 AI，与提供商有没有联网工具无关，所以不另设
      // 门控——整页已经过 AI 模块门，这一段跟着页面走。内置站是声明式开关；自定义
      // MediaWiki 站点是可增删的记录列表，走 custom 行（同提供商列表的切法）。
      //
      // 2026-10-08 所有者：AI 页外层只放总配置（提供商 / 默认提供商），各功能的单独
      // 配置折叠起来。下面几段都是功能级配置，默认折叠，收起时摘要报改过几项。
      SettingsSection(
        id: 'ai.web_knowledge',
        title: t.ai_web_knowledge_section,
        footer: t.ai_web_knowledge_section_hint,
        presentation: SettingsSectionPresentation.collapsed,
        summaryBuilder: (SettingsContext c) =>
            _aiSectionModifiedSummary('ai.web_knowledge', c),
        items: <SettingsItem>[
          for (final WebKnowledgeSite site in kBuiltinWebKnowledgeSites)
            SettingsSwitchItem(
              id: 'ai.web_knowledge.${site.id}',
              title: webKnowledgeSiteDisplayLabel(site),
              icon: FushiIcons.globe,
              value: (SettingsContext c) =>
                  c.prefs.aiWebKnowledgeEnabledSiteIds.contains(site.id),
              onChanged: (SettingsContext c, bool value) =>
                  setWebKnowledgeSiteEnabled(c.prefs, site.id, enabled: value),
              defaultValue: true,
            ),
          // 自定义站点是可增删的记录：每条一行，与上面内置站的开关行同组并列。
          SettingsCustomItem.rows(
            id: 'ai.web_knowledge.custom',
            searchTitle: t.ai_web_knowledge_custom_title,
            cliList: buildWebKnowledgeCustomCliList(),
            rowsBuilder: (SettingsContext c) =>
                buildAiWebKnowledgeCustomSiteRows(
                  c.context,
                  c.prefs,
                  c.refresh,
                ),
          ),
        ],
      ),
      // 联网搜索：真正的搜索引擎（SearXNG / Brave），与上面固定资料站并列。
      SettingsSection(
        id: 'ai.web_search',
        title: t.ai_web_search_section,
        footer: t.ai_web_search_section_hint,
        presentation: SettingsSectionPresentation.collapsed,
        summaryBuilder: (SettingsContext c) =>
            _aiSectionModifiedSummary('ai.web_search', c),
        items: buildAiWebSearchItems(),
      ),
      // 卡片字段 AI（笔记编辑页 / 复习页 / 浏览检查器里字段旁的 AI 键）：输出语言 + 可编辑的
      // 提示词（每个内置动作一行 + 变体行）。提示词行一律 userOnly——AI 助手经控制通道既写不进也恢复不了默认；内置动作行
      // 声明 reset，参与页级「恢复本页默认」与折叠摘要的改动计数。偏好只在渲染时读。
      SettingsSection(
        id: 'ai.field_actions',
        title: t.ai_field_actions_section,
        footer: t.ai_field_actions_section_hint,
        presentation: SettingsSectionPresentation.collapsed,
        summaryBuilder: (SettingsContext c) =>
            _aiSectionModifiedSummary('ai.field_actions', c),
        items: <SettingsItem>[
          SettingsSegmentedItem<String>(
            id: 'ai.output_language',
            dropdown: true,
            title: t.ai_output_language,
            subtitle: t.ai_output_language_hint,
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: '',
                label: t.ai_output_language_app,
              ),
              // 语言名用各语言的自称（与交给 AI 的语言名同一函数），不随界面语言变。
              for (final String tag in srsFieldAiOutputLanguageTags())
                SettingsSegmentOption<String>(
                  value: tag,
                  label: srsFieldAiOutputLanguageName(tag),
                ),
            ],
            selected: (SettingsContext c) => c.prefs.aiOutputLanguage,
            onChanged: (SettingsContext c, String value) =>
                c.prefs.setAiOutputLanguage(value),
            defaultValue: '',
          ),
          for (final AiSrsFieldTemplate template in kAiSrsFieldTemplates)
            _fieldPromptTemplateItem(template),
          SettingsCustomItem.rows(
            id: 'ai.field_prompt.variants',
            searchTitle: t.ai_field_actions_variants,
            userOnly: true,
            // userOnly：AI 助手只能 ls，增删改被控制通道按 isModelWritableSetting 拒。
            cliList: aiFieldPromptVariantsCliList,
            rowsBuilder: _fieldPromptVariantRows,
          ),
        ],
      ),
      SettingsSection(
        id: 'ai.video_download',
        title: t.ai_video_download_section,
        // 「AI 下视频」= 在线发现 + 下载中心两条能力都在才有意义：iOS 合规砍掉任一
        // 条（判据只在 store_compliance.dart 写一次）或用户关了下载模块，这一段
        // 整个不渲染、不进搜索索引。
        requiresModules: const <ModuleId>[ModuleId.browse],
        visible: (SettingsContext c) =>
            StoreRestrictedCapability.downloads.isAvailable &&
            StoreRestrictedCapability.externalDiscovery.isAvailable,
        presentation: SettingsSectionPresentation.collapsed,
        summaryBuilder: (SettingsContext c) =>
            _aiSectionModifiedSummary('ai.video_download', c),
        items: <SettingsItem>[
          // 经 Fushi 互联交给已配对电脑办（PR #1749 的 `/api/assistant` 会话）：判据是
          // 「下载执行设备」偏好。控件只在下载页渲染一份（反馈 sOLqsIv6R9 拍板），这里
          // 只留一行链接：跳到下载页并定位、高亮那一行（未配对时那一行给说明 + 去配对）。
          SettingsNavigationItem(
            id: 'ai.interconnect_host',
            title: t.ai_interconnect_host_title,
            subtitle: t.ai_interconnect_host_link_hint,
            icon: FushiIcons.devices,
            requiresModules: const <ModuleId>[ModuleId.browse],
            onTap: openDownloadExecutionHostSetting,
          ),
          SettingsSegmentedItem<String>(
            id: 'ai.video_download_quality',
            dropdown: true,
            title: t.ai_video_download_quality,
            subtitle: t.ai_video_download_quality_hint,
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: '',
                label: t.ai_video_download_quality_unset,
              ),
              SettingsSegmentOption<String>(
                value: kVideoAcquisitionPrefAsk,
                label: t.ai_video_download_quality_ask,
              ),
              // 档位字面量（`2160p` …）是分辨率事实，不翻译；`best` / `any` 才有文案。
              for (final VideoAcquisitionQuality quality
                  in VideoAcquisitionQuality.values)
                SettingsSegmentOption<String>(
                  value: quality.storageKey,
                  label: switch (quality) {
                    VideoAcquisitionQuality.best =>
                      t.ai_video_download_quality_best,
                    VideoAcquisitionQuality.any =>
                      t.ai_video_download_quality_any,
                    _ => quality.storageKey,
                  },
                ),
            ],
            selected: (SettingsContext c) => c.prefs.aiVideoDownloadQuality,
            onChanged: (SettingsContext c, String value) =>
                c.prefs.setAiVideoDownloadQuality(value),
            defaultValue: '',
          ),
          SettingsSegmentedItem<VideoAcquisitionSourcePref>(
            id: 'ai.video_download_source',
            dropdown: true,
            title: t.ai_video_download_source,
            subtitle: t.ai_video_download_source_hint,
            options: <SettingsSegmentOption<VideoAcquisitionSourcePref>>[
              for (final VideoAcquisitionSourcePref source
                  in VideoAcquisitionSourcePref.values)
                SettingsSegmentOption<VideoAcquisitionSourcePref>(
                  value: source,
                  label: switch (source) {
                    VideoAcquisitionSourcePref.any =>
                      t.ai_video_download_source_any,
                    VideoAcquisitionSourcePref.best =>
                      t.ai_video_download_source_best,
                    VideoAcquisitionSourcePref.bluray =>
                      t.ai_video_download_source_bluray,
                    VideoAcquisitionSourcePref.web =>
                      t.ai_video_download_source_web,
                  },
                ),
            ],
            selected: (SettingsContext c) =>
                VideoAcquisitionSourcePref.parse(c.prefs.aiVideoDownloadSource),
            onChanged: (SettingsContext c, VideoAcquisitionSourcePref value) =>
                c.prefs.setAiVideoDownloadSource(value.storageKey),
            defaultValue: VideoAcquisitionSourcePref.any,
          ),
          SettingsSegmentedItem<VideoAcquisitionBitratePref>(
            id: 'ai.video_download_bitrate',
            dropdown: true,
            title: t.ai_video_download_bitrate,
            subtitle: t.ai_video_download_bitrate_hint,
            options: <SettingsSegmentOption<VideoAcquisitionBitratePref>>[
              for (final VideoAcquisitionBitratePref bitrate
                  in VideoAcquisitionBitratePref.values)
                SettingsSegmentOption<VideoAcquisitionBitratePref>(
                  value: bitrate,
                  label: switch (bitrate) {
                    VideoAcquisitionBitratePref.any =>
                      t.ai_video_download_bitrate_any,
                    VideoAcquisitionBitratePref.high =>
                      t.ai_video_download_bitrate_high,
                    VideoAcquisitionBitratePref.low =>
                      t.ai_video_download_bitrate_low,
                  },
                ),
            ],
            selected: (SettingsContext c) => VideoAcquisitionBitratePref.parse(
              c.prefs.aiVideoDownloadBitrate,
            ),
            onChanged: (SettingsContext c, VideoAcquisitionBitratePref value) =>
                c.prefs.setAiVideoDownloadBitrate(value.storageKey),
            defaultValue: VideoAcquisitionBitratePref.any,
          ),
          // 跳过特典：对所有下载进视频来源的任务生效（管线现读偏好），放在这一段是
          // 因为「带不带 PV」是用户在配 AI 下视频时提的；键是全局下载偏好。
          SettingsSwitchItem(
            id: 'ai.video_download_skip_extras',
            title: t.ai_video_download_skip_extras,
            subtitle: t.ai_video_download_skip_extras_hint,
            icon: Icons.movie_filter_outlined,
            value: (SettingsContext c) => c.prefs.videoDownloadSkipExtras,
            onChanged: (SettingsContext c, bool value) =>
                c.prefs.setVideoDownloadSkipExtras(value),
            defaultValue: false,
          ),
          SettingsSegmentedItem<String>(
            id: 'ai.video_download_subtitle_language',
            dropdown: true,
            title: t.ai_video_download_subtitle_language,
            subtitle: t.ai_video_download_subtitle_language_hint,
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: '',
                label: t.ai_video_download_subtitle_language_unset,
              ),
              SettingsSegmentOption<String>(
                value: kVideoAcquisitionPrefAsk,
                label: t.ai_video_download_subtitle_language_ask,
              ),
              SettingsSegmentOption<String>(
                value: kVideoAcquisitionSubtitleOriginal,
                label: t.ai_video_download_subtitle_language_original,
              ),
              // 语言名用母语写法（与字幕面板同一函数），不随界面语言变。
              for (final String code in kVideoAcquisitionSubtitleLanguageCodes)
                SettingsSegmentOption<String>(
                  value: code,
                  label: subtitleLanguageNativeName(code),
                ),
              SettingsSegmentOption<String>(
                value: kVideoAcquisitionSubtitleNone,
                label: t.ai_video_download_subtitle_language_none,
              ),
            ],
            selected: (SettingsContext c) =>
                c.prefs.aiVideoDownloadSubtitleLanguage,
            onChanged: (SettingsContext c, String value) =>
                c.prefs.setAiVideoDownloadSubtitleLanguage(value),
            defaultValue: '',
          ),
        ],
      ),
      // AI 整理库（spec docs/specs/2026-10-20-ai-library-organize-design.md §10）：
      // 导入后自动整理的开关（设备本地，默认关；副标题就是「会发送什么」的完整说明，
      // 用户亲手打开即同意——不另弹模态框）+ 整理记录（按次 / 按处撤销、允许再次
      // 建议被拒绝的分组）。
      SettingsSection(
        id: 'ai.library_organize',
        title: t.ai_feature_library_organize,
        presentation: SettingsSectionPresentation.collapsed,
        summaryBuilder: (SettingsContext c) =>
            _aiSectionModifiedSummary('ai.library_organize', c),
        items: <SettingsItem>[
          // AI 库管家（spec docs/specs/2026-11-18-ai-library-curator-design.md §9）：
          // 自动路径**默认关**（用户 2026-11-26：「不要自动开，要问了用户才开」，默认
          // 只有手动触发；副标题写明发送什么、可能计费）。用户打开后它接管导入后的
          // 自动任务，下面旧的「导入后自动整理」开关收起来——两套自动任务并成一处，
          // 不会对同一批条目重复跑。
          SettingsSwitchItem(
            id: 'ai.library_curate_auto',
            title: t.library_curate_auto_setting,
            subtitle: t.library_curate_auto_setting_notice,
            // 自动路径的 AI 因额度用尽 / 鉴权被拒等停用着（BUG-5538）：把原因和
            // 「它什么时候会再试」写在开关下面——自动跑没人看着，不说就没人知道。
            subtitleBuilder: (SettingsContext c) {
              if (!c.prefs.libraryCurateAuto) return null;
              final LibraryCurateAiBlock? block = libraryCurateActiveAiBlock(
                c.prefs,
                stateJson: c.prefs.libraryCurateState,
                aiModuleEnabled: isAiModuleEnabled(c.appModel.moduleVisibility),
                now: DateTime.now(),
              );
              if (block == null) return null;
              return '${t.library_curate_auto_setting_ai_paused(reason: aiFailureText(block.code))}'
                  '\n\n${t.library_curate_auto_setting_notice}';
            },
            icon: FushiIcons.aiAssistant,
            value: (SettingsContext c) => c.prefs.libraryCurateAuto,
            // 重新打开 = 用户明确要它继续：解除上次额度用尽 / 鉴权被拒后的 AI 停用
            // 与失败单元的退避（BUG-5546），水位与进度保留。
            onChanged: (SettingsContext c, bool value) async {
              final PreferencesRepository prefs = c.prefs;
              await prefs.setLibraryCurateAuto(value);
              if (value) {
                // 经编排器：有一趟在跑时由它收尾合并，不被整份写回盖掉。
                final LibraryCurator? curator = appLibraryCurator();
                if (curator != null) {
                  await curator.resumeAuto();
                } else {
                  final LibraryCurateState state = LibraryCurateState.decode(
                    prefs.libraryCurateState,
                  )..resume();
                  await prefs.setLibraryCurateState(state.encode());
                }
              }
            },
            defaultValue: false,
          ),
          // 流水线之后的 AI 助手自动复查（spec 2026-11-22 §7，默认关——用户
          // 2026-11-26 改拍板；没指派「AI 助手」提供商时不发请求，副标题写明发什么、
          // 全库复查请求多）。
          SettingsSwitchItem(
            id: 'ai.library_agent_review_auto',
            title: t.library_agent_review_auto_setting,
            subtitle: t.library_agent_review_auto_setting_notice,
            icon: FushiIcons.aiAssistant,
            value: (SettingsContext c) => c.prefs.libraryAgentReviewAuto,
            // 重新打开 = 用户明确要它继续：解除连败熔断与退避（BUG-5365），复查
            // 进度保留。
            onChanged: (SettingsContext c, bool value) async {
              final PreferencesRepository prefs = c.prefs;
              await prefs.setLibraryAgentReviewAuto(value);
              if (value) {
                await prefs.setLibraryAgentReviewState(
                  LibraryAgentReviewState.parse(
                    prefs.libraryAgentReviewState,
                  ).resumed().encode(),
                );
              }
            },
            defaultValue: false,
          ),
          // AI 管库 v3（spec docs/specs/2026-11-22-ai-library-agent-design.md §3.5）：
          // 整库重排交给助手的长程模式（读全库 → 成批改 → 自查 → 汇报，每批可撤销）；
          // 下面的「立即整理」仍是库管家流水线（增量、便宜、步骤写死）。
          SettingsActionItem(
            id: 'ai.library_reorganize',
            title: t.library_reorganize_action,
            subtitle: t.library_reorganize_action_subtitle,
            icon: FushiIcons.aiAssistant,
            cli: const SettingsCliAction.unsupported(
              '整库重排是 AI 助手的对话任务；命令行可直接调 library.map / '
              'library.changes.apply',
            ),
            onTap: (SettingsContext c) => openAiAgent(
              c.context,
              initialPrompt: t.library_reorganize_prompt,
            ),
          ),
          SettingsActionItem(
            id: 'ai.library_curate_run',
            title: t.library_curate_run_action,
            icon: FushiIcons.aiAssistant,
            cli: const SettingsCliAction.unsupported(
              '命令行整理整个库用 fushi_cli library curate（--estimate 先估算）',
            ),
            onTap: (SettingsContext c) => runLibraryCurateInteractive(
              context: c.context,
              appModel: c.appModel,
            ),
          ),
          SettingsSwitchItem(
            id: 'ai.library_organize_auto',
            title: t.library_organize_auto_setting,
            subtitle: t.library_organize_auto_setting_notice,
            icon: FushiIcons.aiAssistant,
            visible: (SettingsContext c) => !c.prefs.libraryCurateAuto,
            value: (SettingsContext c) => c.prefs.libraryOrganizeAuto,
            onChanged: (SettingsContext c, bool value) =>
                c.prefs.setLibraryOrganizeAuto(value),
            defaultValue: false,
          ),
          SettingsActionItem(
            id: 'ai.library_organize_history',
            title: t.library_organize_history_title,
            icon: FushiIcons.history,
            cli: const SettingsCliAction.unsupported(
              '整理记录只在界面里看；命令行整理用 fushi_cli library organize',
            ),
            onTap: (SettingsContext c) =>
                openLibraryOrganizeHistoryPage(c.context, c.appModel),
          ),
        ],
      ),
    ],
    bodySearchEntries: <SettingsBodySearchEntry>[
      SettingsBodySearchEntry(
        id: 'ai.providers',
        title: t.ai_providers_section,
        subtitle: t.ai_providers_section_summary,
      ),
      SettingsBodySearchEntry(
        id: 'ai.features',
        title: t.ai_features_section,
        subtitle: t.ai_features_section_summary,
      ),
    ],
  );
}

/// 折叠分组的摘要：本组有几项改过默认值（判据与页级「恢复本页默认」同一个
/// [settingsResetSpecFor]）；一项都没改就不显示摘要。
///
/// 在渲染时按 id 回查本页 schema 的那一组，而不是在构造期捕获 item 列表——
/// [buildAiDestination] 必须保持零参的纯字面量树（见其文档）。
String? _aiSectionModifiedSummary(String sectionId, SettingsContext context) {
  final SettingsSection section = buildAiDestination().sections.firstWhere(
    (SettingsSection candidate) => candidate.id == sectionId,
  );
  final int count = section.items
      .where(
        (SettingsItem item) =>
            settingsResetSpecFor(item, context)?.modified ?? false,
      )
      .length;
  return count == 0 ? null : t.settings_section_modified_count(n: count);
}

/// 打开卡片字段 AI 提示词编辑页（设置里没有笔记，预览用示例笔记），关页后重建本页。
Future<void> _openFieldPromptEditor(
  SettingsContext c,
  SrsFieldAiPromptRef target,
  AiSrsFieldTask task,
) async {
  await openSrsFieldAiPromptEditor(
    c.context,
    store: c.prefs,
    target: target,
    preview: srsFieldAiSamplePreview(
      task: task,
      outputLanguage: srsFieldAiOutputLanguage(c.prefs),
    ),
  );
  c.refresh();
}

/// 一个内置动作的设置行：点开编辑；改过 = 「已修改」，可单项 / 页级恢复默认。
SettingsCustomItem _fieldPromptTemplateItem(AiSrsFieldTemplate template) {
  final SrsFieldAiPromptRef ref = SrsFieldAiPromptRef.template(template.id);
  final String title = srsFieldAiPromptTitle(ref, AiSrsFieldActions.empty);
  return SettingsCustomItem(
    id: 'ai.field_prompt.${template.id}',
    searchTitle: title,
    userOnly: true,
    reset: SettingsCustomReset(
      isModified: (SettingsContext c) =>
          c.prefs.aiFieldActions.isOverridden(template.id),
      reset: (SettingsContext c) async {
        final AiSrsFieldActions actions = c.prefs.aiFieldActions;
        await c.prefs.setAiFieldActions(actions.resetTemplate(template.id));
        c.refresh();
      },
      currentLabel: (SettingsContext c) =>
          c.prefs.aiFieldActions.isOverridden(template.id)
          ? t.srs_field_ai_prompt_edited
          : t.srs_field_ai_prompt_builtin,
      defaultLabel: (SettingsContext c) => t.srs_field_ai_prompt_builtin,
    ),
    builder: (SettingsContext c) {
      final bool edited = c.prefs.aiFieldActions.isOverridden(template.id);
      return FushiPressScale(
        child: AdaptiveSettingsNavigationRow(
          key: ValueKey<String>('ai-field-prompt-${template.id}'),
          title: title,
          subtitle: edited
              ? t.srs_field_ai_prompt_edited
              : t.srs_field_ai_prompt_builtin,
          icon: FushiIcons.edit,
          onTap: () => _openFieldPromptEditor(c, ref, template.task),
        ),
      );
    },
  );
}

/// 用户复制出来的变体：每个一行，点开编辑（改名 / 改正文 / 删除都在编辑页）。
List<Widget> _fieldPromptVariantRows(SettingsContext c) => <Widget>[
  for (final AiSrsFieldVariant v in c.prefs.aiFieldActions.knownVariants)
    FushiPressScale(
      child: AdaptiveSettingsNavigationRow(
        key: ValueKey<String>('ai-field-prompt-variant-${v.id}'),
        title: v.name,
        subtitle: t.srs_field_ai_prompt_variant_of(
          task: srsFieldAiTaskLabel(v.task!),
        ),
        icon: FushiIcons.copy,
        onTap: () => _openFieldPromptEditor(
          c,
          SrsFieldAiPromptRef.variant(v.id),
          v.task!,
        ),
      ),
    ),
];

/// 「AI › 交给互联电脑办」的跳转：登记一次性定位挂点，推出下载设置页，由那一行的
/// `SettingsSearchTarget` 消费（滚入视口 + 闪烁高亮）。
Future<void> openDownloadExecutionHostSetting(SettingsContext c) async {
  SettingsSearchReveal.pendingItemId = kDownloadExecutionHostSettingsItemId;
  await pushSettingsPage(
    c,
    (_) => SettingsDetailPage(destination: buildDownloadsDestination()),
  );
}

/// 「已配对设备可以使用本机的 AI 助手」：本机当互联主机时远端 AI 助手的门（与服务端
/// ai.agent_for_peers 同一判据）。它是对已配对设备的授权，和别的「允许已配对设备…」
/// 一起放在「Fushi 互联 › 主机服务」；因为不在 AI 页里了，要自己跟着 AI 模块门控。
/// 默认关；授权开关只能在设置里亲手拨，控制通道 / AI 自己写不进去（userOnly）。
SettingsItem buildAiAgentForPeersItem() {
  return SettingsSwitchItem(
    id: 'ai.agent_for_peers',
    title: t.ai_agent_peer_access,
    subtitle: t.ai_agent_peer_access_hint,
    icon: FushiIcons.devices,
    userOnly: true,
    // 运行时同一判据：远端会话先问 AI 模块（`createAppAgentAssistantHost` 的
    // aiModuleEnabled），模块关着这项不起作用。
    requiresModules: const <ModuleId>[ModuleId.ai],
    value: (SettingsContext c) => c.prefs.aiAgentForPeers,
    onChanged: (SettingsContext c, bool value) =>
        c.prefs.setAiAgentForPeers(value),
    defaultValue: false,
  );
}

/// `ai.field_prompt.variants` 的控制通道声明。
final SettingsCliList aiFieldPromptVariantsCliList = SettingsCliList(
  fields: <SettingsCliParam>[
    SettingsCliParam(
      'task',
      help:
          '变体属于哪个动作：${AiSrsFieldTask.values.map(aiSrsFieldTaskWire).join(' / ')}'
          '（add 必填，之后不能改）',
      required: false,
    ),
    const SettingsCliParam(
      'name',
      help: '变体名（同一任务下不能重名；add 缺省 = 「<任务名> (copy)」）',
      required: false,
    ),
    const SettingsCliParam(
      'template',
      help: '提示词模板（add 缺省 = 复制该任务当前生效的模板）',
      required: false,
    ),
    const SettingsCliParam('guidance', help: '补充说明', required: false),
    const SettingsCliParam(
      'mode',
      help: '回复格式：structured / plain',
      required: false,
    ),
  ],
  list: (SettingsContext c) async => listAiFieldPromptVariantsForCli(c.prefs),
  add: (SettingsContext c, Map<String, String> fields) =>
      addAiFieldPromptVariantForCli(c.prefs, fields),
  update: (SettingsContext c, String id, Map<String, String> fields) =>
      updateAiFieldPromptVariantForCli(c.prefs, id, fields),
  remove: (SettingsContext c, String id) =>
      removeAiFieldPromptVariantForCli(c.prefs, id),
);
