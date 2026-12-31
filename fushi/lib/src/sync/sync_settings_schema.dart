import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/media/download_tasks/download_execution_host_pref.dart';
import 'package:clipboard/clipboard.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:fushi_platform/fushi_channels.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:fushi/src/utils/components/settings_text_roles.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/migration_page.dart';
import 'package:fushi/src/pages/implementations/game_stream_join_page.dart';
import 'package:fushi/src/pages/implementations/interconnect_download_tasks_page.dart';
import 'package:fushi/src/pages/implementations/interconnect_network_check_page.dart'
    show openInterconnectNetworkCheckPage;
import 'package:fushi/src/pages/implementations/migration_import_page.dart';
import 'package:fushi/src/pages/implementations/external_reader_import_page.dart';
import 'package:fushi/src/migration/migration_target_channel.dart';
import 'package:fushi/src/settings/settings_actions.dart' show pushSettingsPage;
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_cli_values.dart'
    show settingsCliFlag;
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_detail_page.dart';
import 'package:fushi/src/settings/settings_schema_ai.dart'
    show buildAiAgentForPeersItem;
import 'package:fushi/src/settings/settings_schema_lookup.dart'
    show buildLookupDestination;
import 'package:fushi/src/settings/settings_search.dart'
    show SettingsSearchReveal;
import 'package:fushi/src/startup/media_handle_registry.dart';
import 'package:fushi/src/startup/user_exit_gate.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/data_root_migrator.dart';
import 'package:fushi/src/storage/data_root_provenance.dart';
import 'package:fushi_engine/storage/long_path_tree.dart' show listTreeSync;
import 'package:fushi/src/storage/macos_data_root_access.dart';
import 'package:fushi/src/sync/backup_merge/backup_merge_engine.dart'
    show BackupMergePreview;
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:fushi_engine/srs/srs_backup_merge.dart'
    show SrsBackupMergeAction, SrsBackupMergeResult;
import 'package:fushi/src/sync/backup_archive_name.dart';
import 'package:fushi/src/sync/backup_validating_overlay_route.dart';
import 'package:fushi/src/sync/desktop_oauth.dart'
    show DesktopOAuthLaunch, DesktopOAuthLaunchObserver;
import 'package:fushi/src/sync/desktop_oauth_wait_dialog.dart';
import 'package:fushi/src/sync/dropbox_sync_backend.dart';
import 'package:fushi/src/sync/ftp_sync_backend.dart';
import 'package:fushi/src/sync/interconnect_host_update_tile.dart';
import 'package:fushi/src/sync/remote_debug_settings.dart';
import 'package:fushi/src/sync/interconnect_host_channel.dart'
    show InterconnectRoute, probeInterconnectRouteCredential;
import 'package:fushi/src/updates/host_self_update_service.dart'
    show hostRemoteUpdatePlatformSupported;
import 'package:fushi/src/sync/interconnect_source_share_items.dart';
import 'package:fushi/src/sync/remote_book_client.dart' show RemoteBookClient;
import 'package:fushi/src/sync/hidden_remote_books.dart'
    show resolveShelfRemoteBookSources;
import 'package:fushi/src/sync/remote_book_source_host.dart'
    show remoteBookSourceHost;
import 'package:fushi/src/pages/implementations/hidden_remote_books_page.dart';
import 'package:fushi/src/pages/implementations/activity_feed.dart'
    show formatActivityRelativeTime;
import 'package:fushi/src/pages/implementations/library_recovery_page.dart'
    show openRestorePointsPage;
import 'package:fushi/src/storage/storage_usage_service.dart'
    show formatStorageBytes;
import 'package:fushi/src/sync/auto_backup/auto_backup_controller.dart'
    show AutoBackupController, AutoBackupMirrorKind, AutoBackupOutcome;
import 'package:fushi/src/sync/auto_backup/auto_backup_messages.dart'
    show autoBackupErrorText;
import 'package:fushi/src/sync/auto_backup/auto_backup_schedule.dart'
    show isAutoBackupOverdue;
import 'package:fushi/src/sync/auto_backup/auto_backup_settings.dart';
import 'package:fushi/src/sync/auto_backup/restore_point_actions.dart'
    show RestorePointUiFlows;
import 'package:fushi/src/sync/auto_backup/auto_backup_status.dart'
    show AutoBackupMirrorStatus, AutoBackupStatus;
import 'package:fushi/src/sync/auto_backup/backup_folder_mirror.dart'
    show AutoBackupMirrorFolder;
import 'package:fushi/src/sync/auto_backup/backup_folder_platform.dart'
    show BackupFolderPlatform;
import 'package:fushi/src/utils/components/fushi_date_time_picker.dart'
    show showFushiTimePicker;
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/sync/mine_to_server_target_picker.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:fushi_engine/sync/interconnect_device_name.dart';
import 'package:fushi/src/sync/interconnect_link_pairing.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/windows_interconnect_firewall.dart';
import 'package:fushi/src/sync/interconnect_dictionary_lookup_section.dart';
import 'package:fushi/src/sync/remote_dictionary_catalog_service.dart'
    show RemoteDictionaryCatalogService;
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_engine/sync/interconnect_p2p.dart'
    show parseInterconnectP2pUrl;
import 'package:fushi/src/sync/interconnect_p2p_path_badge.dart';
import 'package:fushi_engine/sync/pairing/fushi_pair_link.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:fushi/src/sync/interconnect_url.dart';
import 'package:fushi/src/sync/onedrive_sync_backend.dart';
import 'package:fushi/src/sync/fushi_server_controller.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi/src/sync/lan_discovery_service.dart';
import 'package:fushi/src/sync/interconnect_settings_cli.dart';
import 'package:fushi/src/sync/asset_transfer_cli.dart'
    show assetTransferCliAction;
import 'package:fushi/src/sync/manual_sync_ui.dart';
import 'package:fushi_engine/sync/pairing/fushi_pair_v2_client.dart';
import 'package:fushi_engine/sync/pairing/fushi_ping_client.dart';
import 'package:fushi_engine/sync/pairing/discovered_pairing_probe.dart';
import 'package:fushi/src/sync/sftp_sync_backend.dart';
import 'package:fushi/src/sync/ssh_connection.dart';
import 'package:fushi/src/sync/ssh_host_key_prompt.dart';
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart'
    show fingerprintEquals;
import 'package:fushi_engine/sync/tls/fushi_tofu_probe.dart';
import 'package:fushi/src/sync/sync_activity.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi/src/sync/sync_baseline_scope.dart'
    show signOutSyncBackend;
import 'package:fushi/src/sync/sync_compare_cli.dart'
    show listSyncCompareForCli;
import 'package:fushi/src/sync/sync_compare_dialog.dart';
import 'package:fushi/src/sync/sync_error_messages.dart';
import 'package:fushi/src/sync/sync_progress.dart';
import 'package:fushi/src/sync/sync_message_dialog.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/mine_to_server_gate.dart';
import 'package:fushi/src/sync/interconnect_role.dart'
    show
        kCloudAutoSyncApplicability,
        kInterconnectClientApplicability,
        kInterconnectRemoteDebugApplicability,
        kManualSyncApplicability;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/webdav_ops.dart';
import 'package:fushi/src/sync/webdav_sync_backend.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_reorder_drag_listener.dart';
import 'package:fushi/src/utils/components/fushi_reorderable_column.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_platform/fushi_platform.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import 'package:fushi/src/utils/misc/fushi_share.dart';
import 'package:fushi_engine/utils/net/url_input_normalizer.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';

/// [summarizeSyncReport] 的实现搬去了 manual_sync_ui.dart（媒体页下拉同步共用），
/// 这里再导出一次以保持既有导入点（test/sync/sync_summary_test.dart）不变。
export 'package:fushi/src/sync/manual_sync_ui.dart' show summarizeSyncReport;

part 'sync_settings_schema/account.part.dart';
part 'sync_settings_schema/backend_config.part.dart';
part 'sync_settings_schema/interconnect.part.dart';
part 'sync_settings_schema/interconnect_link.part.dart';
part 'sync_settings_schema/actions.part.dart';
part 'sync_settings_schema/backup.part.dart';
part 'sync_settings_schema/auto_backup.part.dart';
part 'sync_settings_schema/data_root.part.dart';

SettingsDestination buildSyncBackupDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.syncBackup,
    title: t.settings_destination_sync_backup,
    summary: t.settings_sync_summary_cloud_backup,
    icon: FushiIcons.sync,
    prepare: _prepareSyncSettings,
    sections: <SettingsSection>[
      // ── Group 1: Sync method — the backend + its own auth/config ──────
      // Each control is scoped to the backend it actually applies to:
      // OAuth account row for cloud backends; credential box for WebDAV/FTP/
      // SFTP; URL list + LAN discovery for the Fushi P2P backend.
      SettingsSection(
        id: 'sync.method.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.sync_section_method,
        items: <SettingsItem>[
          // 云备份通道总开关（与「Fushi 互联」页的 interconnect.enabled 对称）。关掉 =
          // 本设备不再跑任何云同步（常规 / 复习 / 资产传输 / 云端占位卡），但后端选择与
          // 账号凭据原样保留——只想留互联的用户不必为此退出云盘账号。
          SettingsSwitchItem(
            id: 'sync.cloud_enabled',
            title: t.sync_cloud_enable,
            subtitle: t.sync_cloud_enable_hint,
            icon: FushiIcons.cloud,
            value: (SettingsContext ctx) => _syncSettings(ctx).cloudSyncEnabled,
            onChanged: (SettingsContext ctx, bool value) =>
                _syncSettings(ctx).setCloudSyncEnabled(value),
          ),
          SettingsCustomItem(
            id: 'sync.mode',
            icon: FushiIcons.cloud,
            visible: _cloudSyncOn,
            cliValue: _syncModeCliValue,
            builder: (SettingsContext ctx) =>
                _BackendSelectorWidget(settingsContext: ctx),
          ),
          SettingsCustomItem(
            id: 'sync.account_status',
            icon: FushiIcons.account,
            cliAction: _syncAccountCliAction,
            visible: (SettingsContext ctx) =>
                _cloudSyncOn(ctx) &&
                isOAuthSyncBackend(_syncSettings(ctx).backendType),
            builder: (SettingsContext ctx) =>
                _SyncAccountWidget(settingsContext: ctx),
          ),
          // WebDAV / FTP / SFTP 的凭据表单挪进子页「服务器设置」（C1）：主页只留
          // 一行入口，不再随所选后端伸缩。三套表单本身（_CredentialConfigWidget）
          // 不动，可见性谓词逐字搬进 _buildSyncServerSettingsPage。
          SettingsNavigationItem(
            id: 'sync.server_settings',
            title: t.sync_server_settings,
            subtitle: t.sync_server_settings_hint,
            icon: FushiIcons.server,
            visible: (SettingsContext ctx) =>
                _cloudSyncOn(ctx) &&
                hasServerSettings(_syncSettings(ctx).backendType),
            child: _buildSyncServerSettingsPage,
          ),
          // 互联被选为同步方式时的指引行（BUG-1088）：连接配置（URL/token/配对/
          // LAN 发现/host 开关）在独立的「Fushi 互联」分类里，这里只指路不复制。
          SettingsStatusItem(
            id: 'sync.interconnect_config_note',
            title: t.sync_backend_fushi_server,
            subtitle: t.interconnect_moved_note,
            icon: FushiIcons.devices,
            visible: (SettingsContext ctx) =>
                _cloudSyncOn(ctx) &&
                _syncSettings(ctx).backendType == SyncBackendType.fushiServer,
          ),
        ],
      ),
      // ── Group 2: What to sync — five same-shaped switches, every backend ─
      // 同形态的开关一组；动作行（资产传输）与时机（自动同步/立即同步）各自成节，
      // 不再与开关混排（C1：「分组乱」的直接来源）。
      SettingsSection(
        id: 'sync.content.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.sync_section_content,
        items: <SettingsItem>[
          SettingsSwitchItem(
            id: 'sync.statistics',
            title: t.sync_statistics,
            subtitle: t.settings_sync_statistics_hint,
            icon: FushiIcons.statistics,
            value: (SettingsContext ctx) => _syncSettings(ctx).syncStats,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).syncStats = value;
              final SyncRepository repo = SyncRepository(ctx.appModel.database);
              await repo.setSyncStatsEnabled(value);
              // 没单独设过的收藏夹开关跟着变，界面上要看得出来。
              _syncSettings(ctx).syncFavorites = await repo
                  .isSyncFavoritesEnabled();
              ctx.refresh();
            },
          ),
          // 云备份通道的收藏夹（BUG-2421）：没单独设过时跟着上面的「同步统计」。互联通道
          // 另有自己的开关（interconnect.share_favorites），所以只在云通道会跑时显示。
          SettingsSwitchItem(
            id: 'sync.favorites',
            title: t.sync_favorites,
            subtitle: t.interconnect_share_favorites_hint,
            icon: FushiIcons.star,
            visible: (SettingsContext ctx) =>
                _cloudSyncOn(ctx) &&
                _syncSettings(ctx).backendType != SyncBackendType.fushiServer,
            value: (SettingsContext ctx) => _syncSettings(ctx).syncFavorites,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).syncFavorites = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setSyncFavoritesEnabled(value);
            },
          ),
          // 设备级「同步设置」（反馈 AWp-0BtDDv，默认关）：可移植的偏好设置随云备份与
          // 互联两条通道同步，不可移植项（本机路径 / 窗口 / 平台专属 / 外部工具连接）
          // 的判定在 PortableSettingsPolicy。两条通道共用，同上不设 visible 门控。
          SettingsSwitchItem(
            id: 'sync.settings',
            title: t.sync_settings_sync,
            subtitle: t.sync_settings_sync_hint,
            icon: FushiIcons.settings,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).syncPortableSettings,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).syncPortableSettings = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setSettingsSyncEnabled(value);
            },
          ),
          // 设备级「同步浏览历史」（默认关）：云备份与互联两条通道共用，本机作互联
          // host 时也按它决定发不发 / 收不收历史，所以不设 visible 门控。历史不跟
          // 「同步统计 / 共享收藏夹」走——浏览轨迹的隐私分量远高于收藏。
          SettingsSwitchItem(
            id: 'sync.web_history',
            title: t.sync_web_history,
            subtitle: t.sync_web_history_hint,
            icon: FushiIcons.globe,
            value: (SettingsContext ctx) => _syncSettings(ctx).syncWebHistory,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).syncWebHistory = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setWebHistorySyncEnabled(value);
            },
          ),
          // 「上传X文件」三个开关都是 OUTBOUND：把本机资产推给**云备份**后端。BUG-988
          // 起互联通道不再复用这套共享开关——互联的内容上传由「上传到互联对端」分项开关
          // 单独控制（见 buildInterconnectDestination），二者互不牵连。故这三个开关只在
          // 云通道本身没有出站语义时才隐藏：同步方式被选成互联（该通道按互联专属开关
          // 走，共享开关是死开关）。云后端（Google Drive/WebDAV/...）无论本机是否在做
          // 互联 host 都照常出站——旧的 `!_isHostingInterconnect` 门控把 host 设备上的
          // 云盘上传开关整排藏掉，是解耦前遗留的错误特例（BUG-1088）。
          SettingsSwitchItem(
            id: 'sync.content',
            title: t.sync_content,
            subtitle: t.sync_content_warning,
            icon: FushiIcons.books,
            visible: (SettingsContext ctx) =>
                _cloudSyncOn(ctx) &&
                _syncSettings(ctx).backendType != SyncBackendType.fushiServer,
            value: (SettingsContext ctx) => _syncSettings(ctx).syncContent,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).syncContent = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setSyncContentEnabled(value);
            },
          ),
          // 漫画与书籍分开（所有者 2026-10-21）：漫画卷体积大，独立 opt-in；未设置过时
          // 继承「上传书籍文件」（见 SyncRepository.isSyncMangaContentEnabled）。
          SettingsSwitchItem(
            id: 'sync.manga_content',
            title: t.sync_manga_content,
            subtitle: t.sync_manga_content_warning,
            icon: FushiIcons.manga,
            visible: (SettingsContext ctx) =>
                _cloudSyncOn(ctx) &&
                _syncSettings(ctx).backendType != SyncBackendType.fushiServer,
            value: (SettingsContext ctx) => _syncSettings(ctx).syncMangaContent,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).syncMangaContent = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setSyncMangaContentEnabled(value);
            },
          ),
          // 上传视频文件（多端库联合视图 §2.6）：默认关。云后端走 syncVideoAssets 的
          // `__videos__` 伪装资产（run() 非互联分支）；互联（fushiServer）走
          // _syncVideosLive 的 host 上传端点（client→host）。两条通道同为 upload-only
          // （host→client 仍按需流式/下载，且与本开关正交——客户端手动浏览/下载远端视频
          // 只看 show_remote_entries，从不受此开关门控）。可见性同上两个上传开关。
          SettingsSwitchItem(
            id: 'sync.video_files',
            title: t.sync_video_files,
            subtitle: t.sync_video_files_warning,
            icon: FushiIcons.video,
            visible: (SettingsContext ctx) =>
                _cloudSyncOn(ctx) &&
                _syncSettings(ctx).backendType != SyncBackendType.fushiServer,
            value: (SettingsContext ctx) => _syncSettings(ctx).syncVideoFiles,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).syncVideoFiles = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setSyncVideoFilesEnabled(value);
            },
          ),
          SettingsSwitchItem(
            id: 'sync.audiobook_files',
            title: t.sync_audiobook_files,
            subtitle: t.sync_audiobook_files_warning,
            icon: FushiIcons.audiobook,
            visible: (SettingsContext ctx) =>
                _cloudSyncOn(ctx) &&
                _syncSettings(ctx).backendType != SyncBackendType.fushiServer,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).syncAudioBookFiles,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).syncAudioBookFiles = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setSyncAudioBookFilesEnabled(value);
            },
          ),
        ],
      ),
      // 远端占位卡的显示偏好与「同步什么」是两回事（前者管显示、后者管上传），拆成
      // 独立分区，用户找「为什么书架里有本机没有的书」时不必在上传开关里翻。
      SettingsSection(
        id: 'sync.section.remote_entries',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_sync_section_remote_entries,
        items: <SettingsItem>[
          // 远端占位卡开关抽成共享 builder：同步内容分类与 Fushi 互联分类共享同一份
          // 定义（占位卡渲染的是互联对端的远端条目，逻辑上属互联，故互联分类也提供）。
          buildShowRemoteEntriesItem(),
          // 书架上「仅从本机移除」的远端书找回列表（反馈 nvlhtczbro）：紧挨着
          // 「显示远端条目」，同属远端占位卡的显示偏好。
          buildHiddenRemoteBooksItem(),
        ],
      ),
      // ── Group 3: When to sync — auto-sync + manual actions ────────────
      SettingsSection(
        id: 'sync.when.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.sync_section_when,
        items: <SettingsItem>[
          SettingsSwitchItem(
            id: 'sync.auto_sync',
            title: t.sync_auto_sync,
            // 反馈 5nWEirdCs2：本开关只管云同步通道；互联通道的自动同步在互联页单独
            // 一个开关（默认开），见 interconnect.auto_sync。
            subtitle: t.sync_auto_sync_cloud_hint,
            icon: FushiIcons.sync,
            // Auto-sync is an OUTBOUND switch: it triggers app-open/background/
            // book-close pushes through the cloud slot. Outbound only vanishes
            // when the selected sync method IS the interconnect and this device
            // only hosts (clients pull from / push to it, BUG-084). A cloud
            // backend keeps its outbound regardless of hosting (BUG-1088). The
            // auto-sync runtime reads the same applicability.
            applicability: kCloudAutoSyncApplicability,
            value: (SettingsContext ctx) => _syncSettings(ctx).autoSync,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).autoSync = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setAutoSyncEnabled(value);
            },
          ),
          // 反馈 VNz9dsLeIy：复习数据自己的自动同步（默认开）。常规同步轮次的开关只管轮次，复习数据
          // 另有几处后台触发（常规同步通道之后的复习步骤、复习后的推送、互联快速通道、本机作为主机收到
          // 写入）——关掉这一项就只剩牌组列表「立即同步」与进复习页的节流同步。
          // 它对云通道与互联通道（含本机当主机）都起作用，所以放在恒显示的「何时同步」里、只挂复习
          // 模块（拍板台 review-setting-visible-vs-effective）：以前摆在互联页「与已配对设备共享」区，
          // 互联关着或本机当主机时整区藏起来，云通道的复习自动同步却照样读它。
          SettingsSwitchItem(
            id: 'sync.srs_auto_sync',
            title: t.srs_sync_auto,
            subtitle: t.srs_sync_auto_hint,
            icon: FushiIcons.cloudSync,
            requiresModules: const <ModuleId>[ModuleId.srs],
            value: (SettingsContext ctx) => _syncSettings(ctx).srsAutoSync,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).srsAutoSync = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setSrsAutoSyncEnabled(value);
            },
          ),
          // Sync-method-is-interconnect + host-only (not also a client of another
          // host) has no OUTBOUND sync: the host is a passive data source that
          // connected clients pull from / push to, so "sync now" / "compare"
          // would misleadingly say "set up sync first". Hide them for that
          // combination only and explain instead (BUG-084); a cloud backend keeps
          // outbound while hosting (BUG-1088). runManualFullSync reads the same
          // applicability and answers the same way.
          SettingsStatusItem(
            id: 'sync.server_mode_note',
            visible: (SettingsContext ctx) =>
                !settingApplies(kManualSyncApplicability, ctx),
            title: t.sync_server_mode_active,
            subtitle: t.sync_server_mode_clients_drive,
            icon: FushiIcons.server,
          ),
          SettingsCustomItem(
            id: 'sync.sync_now',
            cliAction: const SettingsCliAction.unsupported(
              '在命令行用 `fushi_cli sync run [cloud | interconnect]` 立即同步',
            ),
            icon: FushiIcons.sync,
            applicability: kManualSyncApplicability,
            builder: (SettingsContext ctx) =>
                _SyncNowWidget(settingsContext: ctx),
          ),
          SettingsActionItem(
            id: 'sync.compare',
            title: t.sync_compare,
            subtitle: t.settings_sync_compare_hint,
            icon: FushiIcons.swap,
            applicability: kManualSyncApplicability,
            // 列出差异与默认选择；逐条选择后提交走 sync.compare_apply
            // （`fushi_cli sync compare` / `sync compare-apply`，sync_compare_cli.dart）。
            cli: SettingsCliAction(
              run: (SettingsContext ctx, Map<String, String> _) =>
                  listSyncCompareForCli(ctx.appModel),
            ),
            onTap: (SettingsContext ctx) => showSyncCompareDialog(
              ctx.context,
              ctx.appModel.database,
              // 750a：远端独有书带有声书时一并补下音频包（解包落
              // <appDirectory>/audiobooks，与 host 导入位置一致）。
              audioDatabaseRoot: Directory(
                EngineStorageArea.audiobooks.pathUnder(
                  ctx.appModel.appDirectory.path,
                ),
              ),
            ),
          ),
        ],
      ),
      // ── Group 4: Dictionaries & local audio transfer — explicit actions ─
      // 词典与本地音频源数据库不再是「开关 + 自动双向同步」，而是显式动作：上传把
      // 本机独有的推上去，下载把远端独有的拉下来。开关表达不了「现在把这台机器的
      // 词典推过去」这种一次性意图，而它一旦开着就会在每轮 sweep 里悄悄搬几百 MB
      // —— 方向该由用户在点的那一刻给出。一类资产一行，方向在行尾菜单里选（C1，
      // 焦点模型见 _AssetTransferMenuRow）。
      //
      // 可见性与「上传X文件」三个开关同因：只在**云备份通道**上跑（见
      // runManualAssetTransfer），同步方式被选成互联时那条通道没有出站语义，留着
      // 就是死按钮。互联对端的内容上传由互联页自己那组开关管。
      SettingsSection(
        id: 'sync.assets.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        // 资产传输只走云备份通道（见 runManualAssetTransfer），云通道关着整节无意义。
        visible: _cloudSyncOn,
        title: t.sync_section_assets,
        items: <SettingsItem>[
          // 一次性告知，排在传输动作之前：升级前开着那两个自动同步开关的存量用户，
          // 升级后同步会静默停下（见 SyncRepository 里废弃键那段注释）。只对读到
          // 遗留 true 的库占位，用户确认后彻底消失。
          SettingsCustomItem(
            id: 'sync.asset_legacy_notice',
            searchTitle: t.sync_asset_legacy_notice_title,
            visible: (SettingsContext ctx) =>
                _syncSettings(ctx).backendType != SyncBackendType.fushiServer,
            icon: FushiIcons.info,
            builder: (SettingsContext ctx) =>
                _LegacyAssetSyncNotice(settingsContext: ctx),
          ),
          SettingsCustomItem(
            id: 'sync.dictionary_transfer',
            cliAction: assetTransferCliAction(
              SyncAssetKind.dictionary,
              SyncAssetChannelScope.cloud,
            ),
            searchTitle: t.sync_asset_dictionary,
            visible: (SettingsContext ctx) =>
                _syncSettings(ctx).backendType != SyncBackendType.fushiServer,
            icon: FushiIcons.readingMode,
            builder: (SettingsContext ctx) => _AssetTransferMenuRow(
              settingsContext: ctx,
              kind: SyncAssetKind.dictionary,
              title: t.sync_asset_dictionary,
              icon: FushiIcons.readingMode,
            ),
          ),
          SettingsCustomItem(
            id: 'sync.local_audio_transfer',
            cliAction: assetTransferCliAction(
              SyncAssetKind.localAudio,
              SyncAssetChannelScope.cloud,
            ),
            searchTitle: t.sync_asset_local_audio,
            visible: (SettingsContext ctx) =>
                _syncSettings(ctx).backendType != SyncBackendType.fushiServer,
            icon: FushiIcons.audio,
            builder: (SettingsContext ctx) => _AssetTransferMenuRow(
              settingsContext: ctx,
              kind: SyncAssetKind.localAudio,
              title: t.sync_asset_local_audio,
              icon: FushiIcons.audio,
            ),
          ),
          // 用户导入的字体文件 + 字体库配置（各用途的选用顺序与开关）。备份 zip 早就
          // 带字体（BUG-183），这一行补上同步通道：换一台设备点「下载」即得同一套字体。
          SettingsCustomItem(
            id: 'sync.fonts_transfer',
            cliAction: assetTransferCliAction(
              SyncAssetKind.fonts,
              SyncAssetChannelScope.cloud,
            ),
            searchTitle: t.sync_asset_fonts,
            visible: (SettingsContext ctx) =>
                _syncSettings(ctx).backendType != SyncBackendType.fushiServer,
            icon: FushiIcons.font,
            builder: (SettingsContext ctx) => _AssetTransferMenuRow(
              settingsContext: ctx,
              kind: SyncAssetKind.fonts,
              title: t.sync_asset_fonts,
              icon: FushiIcons.font,
            ),
          ),
        ],
      ),
      // ── Group 5: Local backup — independent of sync ──────────────────
      SettingsSection(
        id: 'sync.backup.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.sync_section_backup,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'sync.backup_export',
            cliAction: const SettingsCliAction.unsupported(
              '在命令行用 `fushi_cli backup create [--all | --book ...]` 导出备份',
            ),
            icon: FushiIcons.upload,
            builder: (SettingsContext ctx) =>
                _BackupExportWidget(settingsContext: ctx),
          ),
          SettingsCustomItem(
            id: 'sync.backup_import',
            cliAction: const SettingsCliAction.unsupported(
              '在命令行用 `fushi_cli backup restore <文件> --merge | --replace` 导入备份',
            ),
            icon: FushiIcons.download,
            builder: (SettingsContext ctx) =>
                _BackupImportWidget(settingsContext: ctx),
          ),
          // 合并导入默认「只添加内容、不动本机设置」；开了这项才把备份里的可移植设置
          // 按修改时刻并进来（反馈 AWp-0BtDDv，默认关）。覆盖导入有自己的「导入设置」。
          SettingsSwitchItem(
            id: 'sync.backup_merge_settings',
            title: t.backup_merge_import_settings,
            subtitle: t.backup_merge_import_settings_hint,
            icon: FushiIcons.settings,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).backupMergeSettings,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).backupMergeSettings = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setBackupMergeSettingsEnabled(value);
            },
          ),
          // 第三方阅读器的备份：Hoshi Reader（iOS / Android）的书库备份、
          // ッツ Ebook Reader 的导出 zip / `ttu-reader-data` 文件夹。书 + 阅读位置 +
          // 统计。五端都给——备份文件本身跨端通用。id 沿用 `sync.hoshi_import`
          // （CLI 已公开的名字，改名会让脚本失效）。
          SettingsActionItem(
            id: 'sync.hoshi_import',
            title: t.external_import_entry,
            subtitle: t.external_import_entry_subtitle,
            icon: FushiIcons.importFile,
            // CLI 直接给备份文件（代替系统文件选择器）：扫描 → 预览 →（非 dry_run）
            // 起后台导入任务（task get / task cancel），与导入页同一个
            // ExternalReaderImportService。
            cli: SettingsCliAction(
              params: const <SettingsCliParam>[
                SettingsCliParam(
                  'value',
                  help: '备份文件（.hoshi / .hoshi_b / .zip）或备份文件夹的绝对路径',
                  path: true,
                ),
                SettingsCliParam(
                  'dry_run',
                  help: 'true = 只扫描并预览，不导入',
                  required: false,
                ),
              ],
              run: (SettingsContext ctx, Map<String, String> args) =>
                  runExternalReaderImportFromCli(
                    ctx,
                    args['value']!,
                    dryRun: settingsCliFlag(args, 'dry_run'),
                  ),
            ),
            onTap: (SettingsContext ctx) => pushSettingsPage(
              ctx,
              (_) => ExternalReaderImportPage(appModel: ctx.appModel),
            ),
          ),
          // Hibiki→Fushi 跨包名迁移入口（改名迁移计划 P1-3/P2-2）；仅 Android——
          // 桌面端数据目录可直接搬迁，不走导出/导入通道。同一份代码按**运行时
          // 包名**切方向：老包（app.hibiki.reader，过渡版基线）显示导出入口，
          // Fushi 显示导入入口，基线分支无需分叉。
          if (!kIsWeb && Platform.isAndroid)
            SettingsCustomItem(
              id: 'sync.migration_to_fushi',
              icon: FushiIcons.moveFile,
              builder: (SettingsContext ctx) {
                final bool runningAsLegacy =
                    ctx.appModel.packageInfo.packageName == kHibikiPackageName;
                return AdaptiveSettingsRow(
                  title: runningAsLegacy
                      ? t.migration_settings_entry
                      : t.migration_import_entry,
                  subtitle: runningAsLegacy
                      ? t.migration_settings_entry_subtitle
                      : t.migration_import_entry_subtitle,
                  icon: FushiIcons.moveFile,
                  onTap: () => Navigator.of(ctx.context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => runningAsLegacy
                          ? MigrationPage(appModel: ctx.appModel)
                          : MigrationImportPage(appModel: ctx.appModel),
                    ),
                  ),
                );
              },
            ),
        ],
      ),
      // ── Group 5b: Automatic backup (restore points) ─────────────────
      _autoBackupSection(),
    ],
  );
}

/// 凭据式后端（WebDAV / FTP / SFTP）才有「服务器设置」子页；OAuth 后端在浏览器
/// 里登录（账号行），互联的连接配置在自己的分类里。
@visibleForTesting
bool hasServerSettings(SyncBackendType type) =>
    type == SyncBackendType.webDav ||
    type == SyncBackendType.ftp ||
    type == SyncBackendType.sftp;

/// 「服务器设置」子页（C1）：所选后端的凭据表单 + 连接测试。三套表单及其可见性
/// 谓词与原先在主页「同步方式」节里时逐字相同，只是搬了个地方。子页共用父分类的
/// id、靠闭包取新鲜树（见 [SettingsNavigationItem.child]）；零参、构造期只读
/// i18n 常量，与顶层分类同一条 schema 缓存纪律。
SettingsDestination _buildSyncServerSettingsPage() {
  return SettingsDestination(
    id: SettingsDestinationId.syncBackup,
    title: t.sync_server_settings,
    icon: FushiIcons.server,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'sync.webdav.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'sync.webdav_config',
            icon: FushiIcons.server,
            cliAction: _WebDavConfigWidget.cli,
            visible: (SettingsContext ctx) =>
                _syncSettings(ctx).backendType == SyncBackendType.webDav,
            builder: (SettingsContext ctx) =>
                _WebDavConfigWidget(settingsContext: ctx),
          ),
          SettingsCustomItem(
            id: 'sync.ftp_config',
            icon: FushiIcons.server,
            cliAction: _FtpConfigWidget.cli,
            visible: (SettingsContext ctx) =>
                _syncSettings(ctx).backendType == SyncBackendType.ftp,
            builder: (SettingsContext ctx) =>
                _FtpConfigWidget(settingsContext: ctx),
          ),
          SettingsCustomItem(
            id: 'sync.sftp_config',
            icon: FushiIcons.server,
            cliAction: _SftpConfigWidget.cli,
            visible: (SettingsContext ctx) =>
                _syncSettings(ctx).backendType == SyncBackendType.sftp,
            builder: (SettingsContext ctx) =>
                _SftpConfigWidget(settingsContext: ctx),
          ),
        ],
      ),
    ],
  );
}

/// 桌面端「数据存储位置」小节（TODO-935 E2）。历史上挂在同步备份大类尾部，
/// 2026-07-26 用户拍板挪出同步备份（数据根是设备级存储配置，与备份无关），
/// 2026-08-22「存储」大类落地后再从「系统」挪到「存储」——与磁盘占用同页：
/// 数据放哪 + 占了多少是同一个问题的两半。
/// 构建函数留在本库（[_DataRootWidget] 是本库私有 part），由
/// `settings_schema_storage.dart` 调用；item id 保持 'sync.data_storage_location'
/// 不变（历史命名前缀，搜索/导航锚点，仅换展示分类）。iOS 沙箱固定，整个 section
/// 隐藏；桌面选新目录、Android 内部 / 外部切换，都走已实现的 DataRootMigrator 迁移 +
/// 迁移成功后自动重启。
/// 桌面可改到任意目录；Android 在内部 / 外部 app 专属目录之间切换；iOS 沙箱固定、不显示。
bool get _dataStorageLocationAvailable =>
    isDesktopPlatform || (!kIsWeb && Platform.isAndroid);

SettingsSection buildDataStorageLocationSection() {
  return SettingsSection(
    id: 'storage.location.section',
    presentation: SettingsSectionPresentation.alwaysExpanded,
    title: t.settings_section_data_storage,
    visible: (SettingsContext ctx) => _dataStorageLocationAvailable,
    items: <SettingsItem>[
      SettingsCustomItem(
        id: 'sync.data_storage_location',
        cliAction: const SettingsCliAction.unsupported(
          '在命令行用 `fushi_cli storage migrate <目录>` 迁移数据位置，`fushi_cli storage root` 查看当前位置',
        ),
        icon: FushiIcons.folder,
        visible: (SettingsContext ctx) => _dataStorageLocationAvailable,
        builder: (SettingsContext ctx) => _DataRootWidget(settingsContext: ctx),
      ),
    ],
  );
}

/// Fushi 互联独立一级分类：设备直连（client 连接配置 + LAN 发现）与本机作为
/// 服务器（host 模式）。与 [buildSyncBackupDestination] 同库定义，共享
/// `_syncSettings` 私有状态与全部互联 widget；配置区可见性仍以「互联被选为
/// 同步方式」门控（与拆分前在同步分类内的行为一致，零行为变化），未启用时
/// 只显示一行指引说明去哪里启用。
SettingsDestination buildInterconnectDestination() {
  bool interconnectActive(SettingsContext ctx) =>
      _syncSettings(ctx).interconnectEnabled;
  return SettingsDestination(
    id: SettingsDestinationId.interconnect,
    title: t.settings_destination_interconnect,
    summary: t.interconnect_summary,
    icon: FushiIcons.devices,
    prepare: _prepareSyncSettings,
    sections: <SettingsSection>[
      // 互联总开关（独立于云备份后端，二者可并存）。开关常显；关闭时下方配置区隐藏，
      // 副标题说明互联与云同步互不排斥。footer 用一句话讲清角色模型（哪台开服务器、
      // 哪台连接、两种角色可以同时担任）——此前整页没有任何地方交代这一点，用户面对
      // 平铺的 client/host 两大区不知道该在哪台设备上动哪个开关。
      SettingsSection(
        id: 'interconnect.enabled.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        footer: t.interconnect_enable_footer_roles,
        items: <SettingsItem>[
          SettingsSwitchItem(
            id: 'interconnect.enabled',
            title: t.interconnect_enable,
            subtitle: t.interconnect_enable_hint,
            icon: FushiIcons.hub,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectEnabled,
            onChanged: (SettingsContext ctx, bool value) =>
                _syncSettings(ctx).setInterconnectEnabled(value),
          ),
        ],
      ),
      // 设备：client 连接配置（URL/token/配对）+ LAN 自动发现整块在子页「配对与设备」
      // （对端列表与 LAN 发现是整页最高的两个 widget，主页只留一行带实时摘要的入口），
      // 「主机服务」入口与它并排——都是「这台设备跟哪些设备怎么连」。
      SettingsSection(
        id: 'interconnect.client.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.interconnect_section_client,
        visible: interconnectActive,
        items: <SettingsItem>[
          SettingsNavigationItem(
            id: 'interconnect.devices',
            title: t.interconnect_devices_page,
            subtitle: t.interconnect_devices_hint,
            // 有对端就报数量，没有就留提示（告诉用户子页里能做什么）。
            subtitleBuilder: (SettingsContext ctx) {
              final int n = _syncSettings(ctx).peerCount;
              return n == 0 ? null : t.interconnect_devices_paired_count(n: n);
            },
            icon: FushiIcons.devices,
            child: _buildInterconnectDevicesPage,
          ),
          SettingsNavigationItem(
            id: 'interconnect.host',
            title: t.interconnect_host_page,
            subtitle: t.interconnect_host_hint,
            subtitleBuilder: (SettingsContext ctx) {
              final _SyncSettingsState s = _syncSettings(ctx);
              return s.serverEnabled
                  ? t.interconnect_host_running(port: s.serverPort)
                  : t.interconnect_host_off;
            },
            icon: FushiIcons.server,
            child: _buildInterconnectHostPage,
          ),
          // 网络检测：哪条地址通、IPv6 / 公网 IPv4 / P2P、在外面能不能连回家，
          // 以及手输地址失效时的「换成新地址」与固定 IP / 开 IPv6 的指南。
          SettingsActionItem(
            id: 'interconnect.network_check',
            title: t.interconnect_netcheck_title,
            subtitle: t.interconnect_netcheck_settings_hint,
            icon: FushiIcons.lan,
            cli: const SettingsCliAction.unsupported(
              '网络检测是交互页面：实时探测已配对设备与本机网络，并在页面里给出换地址确认与'
              '处理指南',
            ),
            onTap: (SettingsContext ctx) => openInterconnectNetworkCheckPage(
              ctx.context,
              services: ctx.ref.read(interconnectNetworkCheckServicesProvider),
            ),
          ),
        ],
      ),
      // 互联功能：不是配置而是「用互联能做的事」（看下载任务、加入串流），和设备
      // 配对分开，免得动作行混在连接配置里。
      SettingsSection(
        id: 'interconnect.section.features',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_interconnect_section_features,
        visible: interconnectActive,
        items: <SettingsItem>[
          // 反馈 _sZllpFQWm / BUG-3698：从配对设备下到本机的任务（暂停 / 继续 / 取消）。
          // 这类任务此前只在「浏览 → 下载」里列出，iOS 没有浏览模块就无处可停；
          // 互联下载不是商店受限能力，这里不挂任何合规门，五端都在。
          SettingsActionItem(
            id: 'interconnect.download_tasks',
            title: t.interconnect_download_tasks_title,
            subtitle: t.interconnect_download_tasks_hint,
            icon: FushiIcons.download,
            cli: const SettingsCliAction.unsupported(
              '互联下载任务是本机 app 内存里的传输队列（暂停 / 继续 / 取消要作用在正在跑的'
              '传输上），只能在 app 里管理',
            ),
            onTap: (SettingsContext ctx) => pushSettingsPage(
              ctx,
              (BuildContext context) => const InterconnectDownloadTasksPage(),
            ),
          ),
          SettingsActionItem(
            id: 'interconnect.game_stream',
            title: t.game_stream_join,
            subtitle: t.settings_interconnect_game_stream_hint,
            icon: FushiIcons.cast,
            cli: const SettingsCliAction.unsupported(
              '加入游戏串流是实时画面接收界面（串流本身只能在 app 里看）；'
              '游戏库操作用 fushi_cli game 命令',
            ),
            onTap: (SettingsContext ctx) => pushSettingsPage(
              ctx,
              (BuildContext context) => GameStreamJoinPage(
                repository: SyncRepository(ctx.appModel.database),
                readSettings: () =>
                    ctx.appModel.prefsRepo.gameStreamVideoSettings,
                writeSettings:
                    ctx.appModel.prefsRepo.setGameStreamVideoSettings,
                dictionaryConfigFor: ctx
                    .appModel
                    .dictionaryLookup
                    .remoteLookupDictionaryConfigFor,
                readLookupLayout: () =>
                    ctx.appModel.prefsRepo.gameStreamLookupLayout,
                writeLookupLayout:
                    ctx.appModel.prefsRepo.setGameStreamLookupLayout,
                readButtonProfile: () =>
                    ctx.appModel.prefsRepo.gameStreamButtonProfile,
                writeButtonProfile:
                    ctx.appModel.prefsRepo.setGameStreamButtonProfile,
                readSecondScreen: () =>
                    ctx.appModel.prefsRepo.gameStreamSecondScreen,
                writeSecondScreen:
                    ctx.appModel.prefsRepo.setGameStreamSecondScreen,
              ),
            ),
          ),
        ],
      ),
      // 与已配对设备共享：统计 + 收藏夹的双向合并开关。刻意**不并进下面的「上传到
      // 互联对端」区块**——那一区是纯 OUTBOUND 的重内容文件、脚注向用户承诺「默认
      // 全部关闭」；这两项是轻量个人数据、双向合并、且默认开启（拆开关前它们本来就
      // 在跟着云备份的「同步统计」无条件流动，只是用户看不见也关不掉）。混在一起会
      // 让那句脚注当场变成假话。
      SettingsSection(
        id: 'interconnect.share.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.interconnect_share_section,
        footer: t.interconnect_share_section_footer,
        applicability: kInterconnectClientApplicability,
        items: <SettingsItem>[
          SettingsSwitchItem(
            id: 'interconnect.share_statistics',
            title: t.interconnect_share_statistics,
            subtitle: t.interconnect_share_statistics_hint,
            icon: FushiIcons.barChart,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectSyncStats,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).interconnectSyncStats = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setInterconnectSyncStatsEnabled(value);
            },
          ),
          SettingsSwitchItem(
            id: 'interconnect.share_favorites',
            title: t.interconnect_share_favorites,
            subtitle: t.interconnect_share_favorites_hint,
            icon: FushiIcons.star,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectSyncFavorites,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).interconnectSyncFavorites = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setInterconnectSyncFavoritesEnabled(value);
            },
          ),
          // 反馈 5nWEirdCs2（所有者拍板方案 A）：上面两项（以及书/视频进度、合集等）
          // 只在「一轮同步」里与对端合并。拆开关前轮次由同步分类那个默认关的全局「自动
          // 同步」驱动，互联页的「双向合并、默认开启」于是是句空话。现在互联通道有自己
          // 的自动同步开关（默认开，老用户按旧开关迁移，见
          // SyncRepository.isInterconnectAutoSyncEnabled），与上面两项同区：它就是
          // 「这些内容什么时候合并」的答案。不是镜像——同步分类那个只管云通道。
          SettingsSwitchItem(
            id: 'interconnect.auto_sync',
            title: t.interconnect_auto_sync,
            subtitle: t.interconnect_auto_sync_hint,
            icon: FushiIcons.sync,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectAutoSync,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).interconnectAutoSync = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setInterconnectAutoSyncEnabled(value);
            },
          ),
        ],
      ),
      // BUG-988：上传到互联对端——互联通道专属的「本设备内容要不要上传给对端」分项开关，
      // 独立于云备份的同名开关（那套只管云通道），也独立于上面的「启用互联」连接开关。
      // 默认全关：用户开互联只为远端看/读时不会被自动上传裹挟，想传哪类自己勾。与云备份
      // 上传开关同为 OUTBOUND，只在本机是互联 client（有已配对的 host）时起作用；本机同时当
      // 主机不影响它（角色可并存，拍板台 review-interconnect-role-single-source）。显隐与互联
      // 通道的分资产开关读同一个 [kInterconnectClientApplicability]。
      SettingsSection(
        id: 'interconnect.upload.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.interconnect_upload_section,
        footer: t.interconnect_upload_section_footer,
        applicability: kInterconnectClientApplicability,
        items: <SettingsItem>[
          SettingsSwitchItem(
            id: 'interconnect.upload_content',
            title: t.interconnect_upload_content,
            subtitle: t.interconnect_upload_content_hint,
            icon: FushiIcons.books,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectSyncContent,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).interconnectSyncContent = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setInterconnectSyncContentEnabled(value);
            },
          ),
          SettingsSwitchItem(
            id: 'interconnect.upload_manga_content',
            title: t.interconnect_upload_manga_content,
            subtitle: t.interconnect_upload_manga_content_hint,
            icon: FushiIcons.manga,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectSyncMangaContent,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).interconnectSyncMangaContent = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setInterconnectSyncMangaContentEnabled(value);
            },
          ),
          SettingsSwitchItem(
            id: 'interconnect.upload_audiobook_files',
            title: t.interconnect_upload_audiobook_files,
            subtitle: t.interconnect_upload_audiobook_files_hint,
            icon: FushiIcons.audiobook,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectSyncAudioBookFiles,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).interconnectSyncAudioBookFiles = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setInterconnectSyncAudioBookFilesEnabled(value);
            },
          ),
          SettingsSwitchItem(
            id: 'interconnect.upload_video_files',
            title: t.interconnect_upload_video_files,
            subtitle: t.interconnect_upload_video_files_hint,
            icon: FushiIcons.video,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectSyncVideoFiles,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).interconnectSyncVideoFiles = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setInterconnectSyncVideoFilesEnabled(value);
            },
          ),
          // BUG-2494：互联通道自己一行显式的上传/下载动作，跑在
          // SyncAssetChannelScope.interconnect 上，只碰互联对端、不碰云盘。
          // BUG-2762：这一行是互联页词典的**唯一**入口。以前上面还有一个「上传词典」
          // 自动同步开关，与本行在同一组里并排成两个「词典」，且开关实际驱动的是双向
          // union、文案却是「上传」；现在与云备份页同形——词典只由显式动作搬。
          SettingsCustomItem(
            id: 'interconnect.dictionary_transfer',
            cliAction: assetTransferCliAction(
              SyncAssetKind.dictionary,
              SyncAssetChannelScope.interconnect,
            ),
            searchTitle: t.sync_asset_dictionary,
            icon: FushiIcons.readingMode,
            builder: (SettingsContext ctx) => _AssetTransferMenuRow(
              settingsContext: ctx,
              kind: SyncAssetKind.dictionary,
              title: t.sync_asset_dictionary,
              icon: FushiIcons.readingMode,
              scope: SyncAssetChannelScope.interconnect,
            ),
          ),
          // 反馈 #5mB56tqXHa：本地音频数据库与词典同属显式搬运——互联协议（live 端点）
          // 早已支持（_syncLocalAudioLive），只是互联页缺这一行入口。
          SettingsCustomItem(
            id: 'interconnect.local_audio_transfer',
            cliAction: assetTransferCliAction(
              SyncAssetKind.localAudio,
              SyncAssetChannelScope.interconnect,
            ),
            searchTitle: t.sync_asset_local_audio,
            icon: FushiIcons.audio,
            builder: (SettingsContext ctx) => _AssetTransferMenuRow(
              settingsContext: ctx,
              kind: SyncAssetKind.localAudio,
              title: t.sync_asset_local_audio,
              icon: FushiIcons.audio,
              scope: SyncAssetChannelScope.interconnect,
            ),
          ),
          SettingsCustomItem(
            id: 'interconnect.fonts_transfer',
            cliAction: assetTransferCliAction(
              SyncAssetKind.fonts,
              SyncAssetChannelScope.interconnect,
            ),
            searchTitle: t.sync_asset_fonts,
            icon: FushiIcons.font,
            builder: (SettingsContext ctx) => _AssetTransferMenuRow(
              settingsContext: ctx,
              kind: SyncAssetKind.fonts,
              title: t.sync_asset_fonts,
              icon: FushiIcons.font,
              scope: SyncAssetChannelScope.interconnect,
            ),
          ),
        ],
      ),
      // 互联相关配置（远端词典查询 / 音频来源 / 远端占位卡）散落在查词、同步分类，
      // 逻辑上都作用于互联对端。此前在这里镜像三行同一 builder；用户拍板（2026-09-06）
      // 改成一行指路——不再重复渲染开关，点进去落到查词分类并定位到远端查词那一行。
      SettingsSection(
        id: 'interconnect.related.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.interconnect_section_related,
        visible: interconnectActive,
        items: <SettingsItem>[
          SettingsNavigationItem(
            id: 'interconnect.related_settings',
            title: t.interconnect_related_entry,
            subtitle: t.interconnect_related_entry_hint,
            icon: FushiIcons.travelExplore,
            onTap: (SettingsContext ctx) async {
              SettingsSearchReveal.pendingItemId = 'lookup.remote_lookup';
              await pushSettingsPage(
                ctx,
                (_) =>
                    SettingsDetailPage(destination: buildLookupDestination()),
              );
            },
          ),
        ],
      ),
      // 使用主机的能力：把某类工作交给对端主机、或从主机拿配置与更新。只有 client 角色
      // 讲得通，故与上传区同一个判据（[kInterconnectClientApplicability]）——本机同时当主机
      // 也照样显示、照样生效（角色可并存）。
      // 「制卡到已配对设备」的开关属于制卡的去向，由制卡分类通过 [buildMineToServerItems]
      // 摆放。
      SettingsSection(
        id: 'interconnect.delegate.section',
        presentation: SettingsSectionPresentation.collapsed,
        title: t.interconnect_section_delegate,
        applicability: kInterconnectClientApplicability,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'interconnect.backup_backend',
            icon: FushiIcons.backup,
            cliAction: SettingsCliAction(
              run: (SettingsContext c, Map<String, String> _) async =>
                  <String, Object?>{
                    'backend': (await useInterconnectAsBackupBackend(c)).name,
                  },
            ),
            builder: (SettingsContext ctx) =>
                _InterconnectBackupBackendWidget(settingsContext: ctx),
          ),
          // apikey 同步设定重设计（2026-08-17）：service-config 接收开关。此前
          // host 的外部服务 API key（Jimaku/TMDB/Torznab/OpenSubtitles/追番）经
          // 互联单向下发是一条**无 UI 无开关**的隐形通道——用户既不知道配对后
          // key 会同步过来，也关不掉。开关落设备本地（信任决策不跨设备跟随），
          // 默认开 = 既有行为不变；关掉只是不再请求，已导入的值不回滚。
          SettingsSwitchItem(
            id: 'interconnect.service_config_sync',
            title: t.sync_interconnect_service_config_toggle,
            subtitle: t.sync_interconnect_service_config_toggle_desc,
            icon: FushiIcons.key,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectServiceConfigSync,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).interconnectServiceConfigSync = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setInterconnectServiceConfigSyncEnabled(value);
            },
          ),
          // 互联「来源共享」接收开关（拍板台 wOMR4_Er7s）：host 上用户自配的服务器来源
          // 与已装插件自动出现在本机。只对把本机标为「我的设备」的 host 生效（host 侧另有
          // 一道门）。默认开；关掉只是不再请求，已收下的不回滚。
          SettingsSwitchItem(
            id: 'interconnect.source_share_sync',
            title: t.sync_interconnect_source_share_toggle,
            subtitle: t.sync_interconnect_source_share_toggle_desc,
            icon: FushiIcons.cloud,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectSourceShareSync,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).interconnectSourceShareSync = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setInterconnectSourceShareEnabled(value);
            },
          ),
          // 「也接收插件」（默认关）：插件是第三方可执行代码，「我的设备」是 host 单方面标的，
          // 往本机装代码必须这台设备的主人自己点头。关着时插件整类跳过、账本原样留着。
          SettingsSwitchItem(
            id: 'interconnect.source_share_plugins',
            title: t.sync_interconnect_source_share_plugins_toggle,
            subtitle: t.sync_interconnect_source_share_plugins_toggle_desc,
            icon: FushiIcons.browserExtension,
            visible: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectSourceShareSync,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectSourceSharePlugins,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).interconnectSourceSharePlugins = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setInterconnectSourceSharePluginsEnabled(value);
            },
          ),
          // 跟随已配对设备自动登录 Fushi 账户（所有者 2026-10-16 拍板：默认开、无按钮无
          // 确认）。仅对把本机标记为「我的设备」的已配对 host 生效（host 侧另有一道门）；
          // 只在本机这个 Profile 从没登录过账户时生效，主动退出过就不再自动登回去。本机
          // 只交出自己新生成的公钥，私钥不经互联。
          SettingsSwitchItem(
            id: 'interconnect.leaderboard_follow_login',
            title: t.interconnect_leaderboard_follow_login_toggle,
            subtitle: t.interconnect_leaderboard_follow_login_toggle_desc,
            icon: FushiIcons.profiles,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).leaderboardFollowPairedLogin,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).leaderboardFollowPairedLogin = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setLeaderboardFollowPairedLoginEnabled(value);
            },
          ),
          // 「配置文件」（Profile）双向搬运：用户诉求是把一台设备调好的配置搬到另一
          // 台，而不是每台重配一遍。做成**一次性动作**而不是自动跟随开关——整份配置
          // 会在对端落一份新 Profile，什么时候搬该由用户在点的那一刻决定（与云通道
          // 那四个资产上传/下载行同一取舍，见 sync.dictionary_upload 附近的说明）。
          // 备份包不走这里：它已有「用互联做备份后端」的既有通道。
          SettingsCustomItem(
            id: 'interconnect.profile_upload',
            searchTitle: t.interconnect_profile_upload,
            icon: FushiIcons.restoreBackup,
            cliAction: interconnectProfileTransferCliAction(upload: true),
            builder: (SettingsContext ctx) =>
                _InterconnectProfileTransferWidget(
                  settingsContext: ctx,
                  direction: _ProfileTransferDirection.upload,
                ),
          ),
          SettingsCustomItem(
            id: 'interconnect.profile_download',
            searchTitle: t.interconnect_profile_download,
            icon: FushiIcons.restoreBackup,
            cliAction: interconnectProfileTransferCliAction(upload: false),
            builder: (SettingsContext ctx) =>
                _InterconnectProfileTransferWidget(
                  settingsContext: ctx,
                  direction: _ProfileTransferDirection.download,
                ),
          ),
          // 主机版本 / 更新主机（反馈 Pp8XPyve0N）：在 client 上就能看到 host 跑的
          // 版本、让它自己下载安装新版。门（host 开关 / 平台 / peer token / nonce）全在
          // host 端，这一行只展示状态与 host 给的拒绝原因。
          SettingsCustomItem(
            id: 'interconnect.host_update',
            searchTitle: t.interconnect_host_update_title,
            icon: FushiIcons.server,
            cliAction: interconnectHostUpdateCliAction(),
            builder: (SettingsContext ctx) => InterconnectHostUpdateTile(
              remote: InterconnectHostUpdateRemote(
                SyncRepository(ctx.appModel.database),
              ),
            ),
          ),
        ],
      ),
      // 限时远程调试（拍板台 Q-VhIhw-1v）：本机的调试窗口（用户手动开、到点强制关，开着时
      // 已配对设备可只读看本机日志；本机当 client 时自动推给所连 host），与看别的设备日志的
      // 入口。host / client 两种角色都讲得通：至少担任一种时显示，推送也读同一个判据
      // （[kInterconnectRemoteDebugApplicability]）。
      SettingsSection(
        id: 'interconnect.remote_debug.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.interconnect_remote_debug_title,
        applicability: kInterconnectRemoteDebugApplicability,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'interconnect.remote_debug',
            cliAction: const SettingsCliAction.unsupported(
              '在命令行用 `fushi_cli debug open [--hours N]` / `debug close` / `debug status` 管理限时远程调试窗口',
            ),
            searchTitle: t.interconnect_remote_debug_title,
            icon: FushiIcons.timer,
            builder: (SettingsContext ctx) => RemoteDebugWindowTile(
              repository: SyncRepository(ctx.appModel.database),
            ),
          ),
          SettingsNavigationItem(
            id: 'interconnect.remote_debug_viewer',
            title: t.interconnect_remote_debug_viewer,
            subtitle: t.interconnect_remote_debug_viewer_hint,
            icon: FushiIcons.code,
            child: _buildRemoteDebugViewerPage,
          ),
        ],
      ),
    ],
  );
}

/// 从别的分类（查词 › 词典服务器）直达「互联 › 配对与设备」：互联开着就推与互联
/// 主页那行同一个子页（`.subPage`，见 [SettingsNavigationItem.child]）；互联还没开时
/// 子页里的配对控件没有意义，落到互联主页（总开关就在顶上）。
Future<void> openInterconnectPairingPage(SettingsContext ctx) async {
  final bool enabled = await SyncRepository(
    ctx.appModel.database,
  ).isInterconnectEnabled();
  if (!ctx.context.mounted) return;
  await pushSettingsPage(
    ctx,
    (_) => enabled
        ? const SettingsDetailPage.subPage(_buildInterconnectDevicesPage)
        : SettingsDetailPage(destination: buildInterconnectDestination()),
  );
}

/// 「制卡到已配对设备」两项（开关 + 目标）。它们的前置条件、目标设备、失效条件都由
/// 互联决定，所以定义留在本文件（私有状态与 helper 在此），由制卡分类的「卡片去向」
/// 摆放。显隐与制卡是否真的转发读同一个判据 [kMineToServerApplicability]（本机是互联 client：
/// 互联模块开着、互联已启用、有已配对的 host）：开关藏起来的时候它也不起作用（#4911）。
List<SettingsItem> buildMineToServerItems() {
  return <SettingsItem>[
    SettingsSwitchItem(
      id: 'interconnect.mine_to_server',
      title: t.anki_mine_to_server,
      subtitle: t.anki_mine_to_server_hint,
      icon: FushiIcons.ankiCard,
      applicability: kMineToServerApplicability,
      value: (SettingsContext ctx) => ctx.appModel.prefsRepo.mineToServerSwitch,
      onChanged: (SettingsContext ctx, bool value) =>
          ctx.appModel.prefsRepo.setMineToServer(value),
    ),
    // §4.8（所有者 2026-11-06）：手机选卡落到主机的哪里——主机默认（只带本机当前 profile，由主机
    // 自己的设置决定）/ 主机的某份复习 profile 与牌组 / 主机的 Anki 牌组。按主机存在本机。
    SettingsActionItem(
      id: 'interconnect.mine_to_server_target',
      title: t.anki_mine_to_server_target,
      icon: FushiIcons.ankiCard,
      applicability: kMineToServerApplicability,
      visible: (SettingsContext ctx) =>
          ctx.appModel.prefsRepo.mineToServerSwitch,
      subtitleBuilder: (SettingsContext ctx) =>
          mineToServerTargetSubtitle(_mineTargetAccess(ctx.appModel)),
      onTap: (SettingsContext ctx) async {
        await pickMineToServerTarget(
          ctx.context,
          _mineTargetAccess(ctx.appModel),
        );
        ctx.refresh();
      },
      cli: SettingsCliAction(
        params: const <SettingsCliParam>[
          SettingsCliParam('kind', help: 'default | review | anki'),
          SettingsCliParam(
            'profile',
            required: false,
            help: 'Review profile uid on the paired device (kind=review)',
          ),
          SettingsCliParam(
            'deck',
            required: false,
            help: 'Deck name on the paired device (omit = its default deck)',
          ),
        ],
        run: (SettingsContext ctx, Map<String, String> args) =>
            setMineToServerTargetFromCli(_mineTargetAccess(ctx.appModel), args),
      ),
    ),
  ];
}

/// 「配对与设备」子页（C2）：client 连接配置（URL/token/配对）+ LAN 自动发现，
/// 两个 widget 原样搬入。item id 沿用 'sync.' 前缀（历史命名，非持久化 key，
/// 保持稳定便于排查）。
SettingsDestination _buildInterconnectDevicesPage() {
  return SettingsDestination(
    id: SettingsDestinationId.interconnect,
    title: t.interconnect_devices_page,
    icon: FushiIcons.devices,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'interconnect.server_config.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'sync.fushi_server_config',
            icon: FushiIcons.devices,
            // 地址列表（增删改 / 启停 / 排序 / 按 host 的查词开关）+ 测试 / 手动令牌。
            // 配对走 sync.lan_devices 的 connect 或 peer pair。
            cliList: interconnectClientUrlsCliList,
            cliAction: interconnectClientConfigCliAction(),
            userOnly: true,
            builder: (SettingsContext ctx) =>
                _FushiServerConfigWidget(settingsContext: ctx),
          ),
          SettingsCustomItem(
            id: 'sync.lan_devices',
            icon: FushiIcons.wifi,
            cliAction: interconnectLanDevicesCliAction(),
            builder: (SettingsContext ctx) =>
                _LanDiscoveryWidget(settingsContext: ctx),
          ),
        ],
      ),
    ],
  );
}

/// 「查看远程调试日志」子页：所连主机 + 推到本机的各设备，点进去看那一路日志。
/// 看日志的 CLI 入口是 `fushi_cli debug host-logs / peers / peer-logs`（-f 跟随）。
SettingsDestination _buildRemoteDebugViewerPage() {
  return SettingsDestination(
    id: SettingsDestinationId.interconnect,
    title: t.interconnect_remote_debug_viewer,
    icon: FushiIcons.code,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'interconnect.remote_debug_viewer.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'interconnect.remote_debug_viewer.sources',
            cliAction: const SettingsCliAction.unsupported(
              '在命令行用 `fushi_cli debug host-logs` / `debug peers` / `debug peer-logs [-f]` 查看远程调试日志',
            ),
            icon: FushiIcons.code,
            builder: (SettingsContext ctx) => RemoteDebugSourcesList(
              repository: SyncRepository(ctx.appModel.database),
            ),
          ),
        ],
      ),
    ],
  );
}

/// 「选择要共享的来源」子页：本机每条服务器来源 / 插件一个开关（默认全关）。
SettingsDestination _buildSourceShareItemsPage() {
  return SettingsDestination(
    id: SettingsDestinationId.interconnect,
    title: t.sync_interconnect_source_share_items,
    icon: FushiIcons.share,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'interconnect.source_share_items.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        footer: t.sync_interconnect_source_share_items_hint,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'interconnect.source_share_items.list',
            icon: FushiIcons.share,
            cliList: interconnectSourceShareCliList,
            builder: (SettingsContext ctx) =>
                InterconnectSourceShareItemsList(appModel: ctx.appModel),
          ),
        ],
      ),
    ],
  );
}

/// 「主机服务」子页（C2）：host 模式开关 + 端口 + TLS + token + 已配对列表，以及
/// host 侧「配置文件」读写许可，原样搬入。
SettingsDestination _buildInterconnectHostPage() {
  return SettingsDestination(
    id: SettingsDestinationId.interconnect,
    title: t.interconnect_host_page,
    icon: FushiIcons.server,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'interconnect.server_mode.section',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_interconnect_host_section_service,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'sync.server_mode',
            icon: FushiIcons.server,
            // 端口 / TLS / 公网地址 / P2P 与中继 / 「我的设备」/ 重置令牌。改的是本机
            // host 的服务配置（TLS 一翻已配对设备要重新配对、重置令牌旧令牌作废），
            // 一律带 --yes。启停 host、吊销设备用 peer host start|stop / peer revoke。
            cliAction: SettingsCliAction(
              confirm: true,
              params: const <SettingsCliParam>[
                SettingsCliParam(
                  'op',
                  help: 'status（缺省）/ set / owner / reset_token',
                  required: false,
                ),
                SettingsCliParam(
                  'port',
                  help: 'op=set：端口 1–65535（下次启动 host 时生效）',
                  required: false,
                ),
                SettingsCliParam(
                  'tls',
                  help: 'op=set：true / false（host 在跑时立即重启）',
                  required: false,
                ),
                SettingsCliParam(
                  'public_urls',
                  help: 'op=set：公网 / 反代 / DDNS 地址，逗号或换行分隔；空串 = 清空',
                  required: false,
                ),
                SettingsCliParam(
                  'p2p',
                  help: 'op=set：true / false，允许经 P2P 隧道远程连接',
                  required: false,
                ),
                SettingsCliParam(
                  'relay_urls',
                  help: 'op=set：自建中继地址，逗号或换行分隔；空串 = 用默认',
                  required: false,
                ),
                SettingsCliParam(
                  'peer',
                  help: 'op=owner：已配对设备的 peerId（op=status 里列出）',
                  required: false,
                ),
                SettingsCliParam(
                  'owner',
                  help: 'op=owner：true = 标成「我的设备」，false = 取消',
                  required: false,
                ),
              ],
              run: (SettingsContext c, Map<String, String> args) =>
                  interconnectHostActionForCli(
                    SyncRepository(c.appModel.database),
                    c.ref.read(syncHostProvider).syncServerController,
                    args,
                    hooks: (
                      portChanged: (int port) =>
                          _syncSettings(c).serverPort = port,
                      runningChanged: (bool running) =>
                          _syncSettings(c).setServerEnabled(running),
                    ),
                  ),
            ),
            userOnly: true,
            builder: (SettingsContext ctx) =>
                _ServerModeWidget(settingsContext: ctx),
          ),
        ],
      ),
      // 授权开关集中在一处：已配对设备能用本机做什么，不再散在各功能页里。
      SettingsSection(
        id: 'interconnect.section.host_permissions',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_interconnect_host_section_permissions,
        footer: t.settings_interconnect_host_section_permissions_footer,
        items: <SettingsItem>[
          // 弱网转码：对端在外面用手机网络播本机的片子时，host 按对端选的画质档
          // 切段转码成 HLS。默认开——它是纯按需的，对端不报画质档就一个 ffmpeg
          // 都不会起，行为与从前逐字节相同；关掉它的意愿（「这台机器不想被烤」）
          // 该由用户显式表达。判据另有 ffmpeg 可用性那道（移动端当 host 时能力位
          // 恒 false，这个开关开着也不会转）。
          SettingsSwitchItem(
            id: 'interconnect.transcode_host',
            title: t.interconnect_transcode_host_toggle,
            subtitle: t.interconnect_transcode_host_toggle_desc,
            icon: FushiIcons.video,
            value: (SettingsContext ctx) =>
                ctx.appModel.prefsRepo.interconnectTranscodeEnabled,
            onChanged: (SettingsContext ctx, bool value) async {
              await ctx.appModel.prefsRepo.setInterconnectTranscodeEnabled(
                value,
              );
            },
          ),
          // 「互联主机」AI 提供商（反馈 M8KvhMTHVS）：已配对设备把补全交给本机，用本机的
          // 提供商执行，key 不出本机。默认开，与「AI 下视频 / AI 助手整场交给主机办」同一
          // 口径（那两条已默认花本机 AI 额度）；对端不发请求就一次也不调。
          SettingsSwitchItem(
            id: 'interconnect.ai_relay_host',
            title: t.interconnect_ai_relay_host_toggle,
            subtitle: t.interconnect_ai_relay_host_toggle_desc,
            icon: FushiIcons.ai,
            value: (SettingsContext ctx) =>
                ctx.appModel.prefsRepo.interconnectAiRelayEnabled,
            onChanged: (SettingsContext ctx, bool value) async {
              await ctx.appModel.prefsRepo.setInterconnectAiRelayEnabled(value);
            },
          ),
          buildAiAgentForPeersItem(),
          // 游戏串流「从库里启动」许可。默认关：开了就等于允许已配对设备在本机起
          // 游戏进程，必须是主机主人的显式意愿；端点另有 HTTPS + 已配对 peer token
          // 两道门。只在有本地游戏库的 Windows 上出现。
          SettingsSwitchItem(
            id: 'interconnect.game_stream_remote_launch',
            title: t.game_stream_remote_launch_title,
            subtitle: t.game_stream_remote_launch_hint,
            icon: FushiIcons.games,
            visible: (SettingsContext ctx) => Platform.isWindows,
            value: (SettingsContext ctx) =>
                ctx.appModel.prefsRepo.gameStreamRemoteLaunchEnabled,
            onChanged: (SettingsContext ctx, bool value) async {
              await ctx.appModel.prefsRepo.setGameStreamRemoteLaunchEnabled(
                value,
              );
            },
          ),
          // host 侧「配置文件」读写许可。默认关：入站写没有显式开关就是一条无 UI 的
          // 隐形通道（BUG-988 立过的规矩），出站同理——整份 Profile 比四个内容上传
          // 开关更敏感。端点另有 TLS + 已配对 peer token 两道门，本开关是用户意图那道。
          SettingsSwitchItem(
            id: 'interconnect.profile_transfer_host',
            title: t.interconnect_profile_host_toggle,
            subtitle: t.interconnect_profile_host_toggle_desc,
            icon: FushiIcons.profiles,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectProfileTransfer,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).interconnectProfileTransfer = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setInterconnectProfileTransferEnabled(value);
            },
          ),
          // 允许已配对设备跟随本机 Fushi 账户自动登录（总闸，默认开，所有者 2026-10-16
          // 拍板）。仅对标记为「我的设备」的已配对设备生效（配对审批选「允许 · 这是我的
          // 设备」或在已配对设备列表里手动标记；升级前配对的设备默认「仅互联」，不追溯
          // 授权）。对端只交来它自己的公钥，由本机账户代绑；本机私钥 / 恢复码从不外传。
          // 端点另有 HTTPS + 已配对 peer token 两道门；本开关关掉 = 403 disabled。
          SettingsSwitchItem(
            id: 'interconnect.leaderboard_link_host',
            title: t.interconnect_leaderboard_link_host_toggle,
            subtitle: t.interconnect_leaderboard_link_host_toggle_desc,
            icon: FushiIcons.profiles,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectLeaderboardLinkHost,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).interconnectLeaderboardLinkHost = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setInterconnectLeaderboardLinkHostEnabled(value);
            },
          ),
          // 互联「来源共享」host 侧总闸（拍板台 wOMR4_Er7s，默认开）：把本机用户自配的
          // 服务器来源（含账号密码 / API key）与已装插件包共享给标为「我的设备」的已配对
          // 设备。端点另有 HTTPS + 已配对 peer token 两道门；本开关关掉 = 403 disabled。
          SettingsSwitchItem(
            id: 'interconnect.source_share_host',
            title: t.sync_interconnect_source_share_host_toggle,
            subtitle: t.sync_interconnect_source_share_host_toggle_desc,
            icon: FushiIcons.share,
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectSourceShareHost,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).interconnectSourceShareHost = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setInterconnectSourceShareHostEnabled(value);
            },
          ),
          // 逐项勾选（默认一条都不共享）：只有勾上的来源连同凭据发给「我的设备」。
          SettingsNavigationItem(
            id: 'interconnect.source_share_items',
            title: t.sync_interconnect_source_share_items,
            subtitle: t.sync_interconnect_source_share_items_hint,
            icon: FushiIcons.share,
            visible: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectSourceShareHost,
            child: _buildSourceShareItemsPage,
          ),
          // 远程更新本机许可（反馈 Pp8XPyve0N）。默认关：让别的设备在本机下载安装
          // 可执行文件必须是主人的显式意愿。端点另有已配对 peer token + 一次性 nonce
          // 几道门（不按来源网络区分）。只在本机能应用内自更新的平台出现（平台门 =
          // PlatformUpdater.supportsInAppInstall，与 host 端点同一个判据）。
          SettingsSwitchItem(
            id: 'interconnect.remote_update_host',
            title: t.interconnect_host_update_host_toggle,
            subtitle: t.interconnect_host_update_host_toggle_desc,
            icon: FushiIcons.server,
            visible: (SettingsContext ctx) =>
                hostRemoteUpdatePlatformSupported(),
            value: (SettingsContext ctx) =>
                _syncSettings(ctx).interconnectRemoteUpdate,
            onChanged: (SettingsContext ctx, bool value) async {
              _syncSettings(ctx).interconnectRemoteUpdate = value;
              await SyncRepository(
                ctx.appModel.database,
              ).setInterconnectRemoteUpdateEnabled(value);
            },
          ),
        ],
      ),
    ],
  );
}

/// 远端占位卡开关。同步内容分类与 Fushi 互联分类共享同一份定义（单一真相源）：
/// 多端库联合视图（spec 2026-07-12 §2.1/§2.4），书架/视频页主网格是否把「远端有、
/// 本地无」的条目渲染成占位卡（云角标 + 远端封面，点击下载/流播）。纯显示偏好
/// （PreferencesRepository），默认开；关闭时占位卡全部不渲染。离线/未配对/后端不可达
/// 时占位卡本就不出现，与本开关正交。id 沿用 `sync.` 前缀（非持久化 key）。
SettingsItem buildShowRemoteEntriesItem() {
  return SettingsSwitchItem(
    id: 'sync.show_remote_entries',
    title: t.sync_show_remote_entries,
    subtitle: t.sync_show_remote_entries_warning,
    icon: FushiIcons.devices,
    value: (SettingsContext ctx) => ctx.appModel.prefsRepo.showRemoteEntries,
    onChanged: (SettingsContext ctx, bool value) async {
      await ctx.appModel.prefsRepo.setShowRemoteEntries(value);
    },
  );
}

/// 「已从本机移除的远端书」入口的副标题：有记录时带条数。条数与说明的拼法交给各语言
/// 的文案（BUG-3244：以前硬拼 `'$n · 说明'`，数字没有量词、语序也不能按语言调整）。
String hiddenRemoteBooksSubtitle(int n) => n == 0
    ? t.remote_hidden_books_hint
    : t.remote_hidden_books_hint_count(n: n);

/// 「已从本机移除的远端书」找回列表入口，副标题报条数。
SettingsItem buildHiddenRemoteBooksItem() {
  return SettingsNavigationItem(
    id: 'sync.hidden_remote_books',
    title: t.remote_hidden_books_title,
    subtitleBuilder: (SettingsContext ctx) => hiddenRemoteBooksSubtitle(
      ctx.appModel.prefsRepo.hiddenRemoteBooks.length,
    ),
    icon: FushiIcons.visibilityOff,
    onTap: (SettingsContext ctx) => pushSettingsPage(
      ctx,
      (_) => HiddenRemoteBooksPage(
        prefs: ctx.appModel.prefsRepo,
        // 只读核对：不在远端建同步根（BUG-3245）。
        remoteSourcesLoader: () async => (await resolveShelfRemoteBookSources(
          ctx.appModel.database,
          createRootFolder: false,
        )).sources,
        sourceHostResolver: (RemoteBookClient client) =>
            remoteBookSourceHost(ctx.appModel.database, client),
      ),
    ),
  );
}

// HBK-AUDIT-044: 同步设置的内存态由所有者 AppModel（持有 database）拥有，
// 而不是某个 widget。之前 _activeSyncState 的生命周期挂在 _BackendSelectorWidget
// 上（initState 创建、dispose 置 null），其它开关和 _LanDiscoveryWidget 却共享同一
// 全局；当选择器在 master-detail 宽布局或任意 rebuild 中被 dispose 后重建时，全局被
// 置 null 再用硬编码默认值（googleDrive/autoSync=false/syncStats=true/...）懒重建，
// 在异步 load() 落地前，开关会短暂读到默认值而非持久化值。
//
// 改为按 AppModel 身份缓存：只要数据库实例不变就复用已加载的状态，不再随 widget
// dispose 而失效，从根本上消除 "重建即回退默认值" 的竞态窗口。
_SyncSettingsState? _activeSyncState;
AppModel? _activeSyncOwner;

/// 测试钩子：丢掉按 AppModel 缓存的同步设置内存态，并解除它挂在
/// [SyncRepository.interconnectEnabledRevision] 上的全局监听。每个用例各建一份
/// AppModel + 内存库时，上一份状态的监听会在下一个用例的 setInterconnectEnabled
/// 广播里去读已关闭的库（生产里 AppModel 与库同寿命，不会触发）。
@visibleForTesting
void resetSyncSettingsStateForTest() {
  _activeSyncState?.dispose();
  _activeSyncState = null;
  _activeSyncOwner = null;
}

/// 云备份通道总开关（`sync.cloud_enabled`）开着。关着时云通道专属的配置 / 上传 /
/// 自动同步 / 资产传输行全部隐藏——它们在这台设备上已经不会生效。
bool _cloudSyncOn(SettingsContext ctx) => _syncSettings(ctx).cloudSyncEnabled;

/// 云备份 / 互联两页的 [SettingsDestination.prepare]：两页的行同步读
/// [_SyncSettingsState]，而它的首载是异步的；控制通道 / 伴屏建索引前等它载完。
Future<void> _prepareSyncSettings(SettingsContext ctx) =>
    _syncSettings(ctx).ensureLoaded();

_SyncSettingsState _syncSettings(SettingsContext ctx) {
  final AppModel owner = ctx.appModel;
  if (_activeSyncState == null || !identical(_activeSyncOwner, owner)) {
    // 换 owner 时先拆掉旧状态挂在 SyncRepository 上的全局监听，否则每换一次
    // AppModel（测试/多 Profile 重建）就永久多一个监听者（BUG-1560）。
    _activeSyncState?.dispose();
    _activeSyncOwner = owner;
    _activeSyncState = _SyncSettingsState(ctx)..ensureLoaded();
  }
  return _activeSyncState!;
}

void _showSnackBar(BuildContext context, String message) {
  showSyncMessage(context, message);
}

class _SyncSettingsState {
  _SyncSettingsState(this._settingsContext)
    : _repo = SyncRepository(_settingsContext.appModel.database) {
    // BUG-1560：互联总开关还有第二个写入口（库页来源视图的互联虚拟来源行）。
    // 本状态按 AppModel 缓存、[load] 一辈子只跑一次，不订阅就永远停在开页那一刻
    // 的值——开关本身和互联各 section 的显隐一起显示旧值，直到重启 app。
    SyncRepository.interconnectEnabledRevision.addListener(
      _onInterconnectEnabledChanged,
    );
  }

  final SettingsContext _settingsContext;
  final SyncRepository _repo;
  SyncBackendType backendType = SyncBackendType.googleDrive;

  /// 「与 Hoshi/ッツ 共享 Google Drive」开关（仅 Google Drive 后端有效）。

  /// 互联总开关（独立于 [backendType] 云备份后端选择）。为 true 时互联作为一条独立
  /// 通道运行，与云备份并存（不再是互斥的 backendType==fushiServer 单选）。
  bool interconnectEnabled = false;

  /// 云备份通道总开关（`sync.cloud_enabled`，默认开），与 [interconnectEnabled] 对称。
  bool cloudSyncEnabled = true;

  /// 云同步通道的自动同步（`sync.auto_sync`，默认关）。
  bool autoSync = false;

  /// 互联通道的自动同步（`interconnect.auto_sync`，默认开，反馈 5nWEirdCs2）。
  bool interconnectAutoSync = true;

  /// 复习数据的自动同步（`sync.srs_auto_sync`，默认开，反馈 VNz9dsLeIy）。
  bool srsAutoSync = true;
  bool syncStats = true;
  bool syncFavorites = true;
  bool syncWebHistory = false;

  /// 设备级「同步设置」（`sync.settings`，默认关，AWp-0BtDDv）。
  bool syncPortableSettings = false;

  /// 合并导入时包含可移植设置（`sync.backup_merge_settings`，默认关，AWp-0BtDDv）。
  bool backupMergeSettings = false;
  bool syncContent = false;
  bool syncMangaContent = false;
  bool syncAudioBookFiles = false;
  bool syncVideoFiles = false;
  // BUG-988：互联通道专属的「上传内容到对端」开关，独立于上面的云备份 sync* 开关。
  bool interconnectSyncContent = false;
  bool interconnectSyncMangaContent = false;
  bool interconnectSyncAudioBookFiles = false;
  bool interconnectSyncVideoFiles = false;
  // 互联专属的「共享统计 / 共享收藏夹」（双向合并，非上传）。默认 true = 拆开关前
  // 由云备份 syncStats 无条件代管时的既有行为。
  bool interconnectSyncStats = true;
  bool interconnectSyncFavorites = true;
  // apikey 同步设定重设计（2026-08-17）：service-config（host 的外部服务 API key）
  // 接收开关。默认 true = 既有行为；此前这条通道无 UI 无开关，用户不可见也关不掉。
  bool interconnectServiceConfigSync = true;

  /// client 侧：是否接收 host 共享的服务器来源与插件。默认 true。
  bool interconnectSourceShareSync = true;

  /// host 侧：是否把本机的服务器来源与插件共享给「我的设备」。默认 true。
  bool interconnectSourceShareHost = true;

  /// client 侧：是否也接收 host 共享的插件。默认 false。
  bool interconnectSourceSharePlugins = false;

  /// host 侧：是否允许已配对设备读写本机「配置文件」（Profile）。默认 false。
  bool interconnectProfileTransfer = false;

  /// host 侧：是否允许已配对设备跟随本机账户自动登录。默认 true。
  bool interconnectLeaderboardLinkHost = true;

  /// client 侧：本机无账户时是否跟随已配对设备自动登录。默认 true。
  bool leaderboardFollowPairedLogin = true;
  bool interconnectRemoteUpdate = false;
  bool _loaded = false;
  bool _loading = false;
  Future<void>? _loadFuture;

  /// 首次加载（[load] 一辈子只跑一次）的 Future。不经设置页读本状态的入口（控制
  /// 通道、伴屏）经两页的 [SettingsDestination.prepare]（[_prepareSyncSettings]）
  /// 在建索引前等它；基于已加载值做写入的入口（选择器的 [_selectSyncBackend]）
  /// 也先等它，否则还在路上的 load 会把刚写进内存态的值盖回旧值。
  Future<void> ensureLoaded() => _loadFuture ??= load();

  /// Bumped whenever the persisted Fushi *client* config (URLs / token) is
  /// mutated from outside the client-config widget (e.g. LAN pairing). The
  /// client-config widget listens and reloads — this is the single source of
  /// truth replacing the previous "loaded once in initState" stale state.
  final ValueNotifier<int> clientConfigRevision = ValueNotifier<int>(0);

  /// 主页「配对与设备」入口行的实时摘要（C2）：已配对对端数。随 [load] 读入，
  /// 配对/删除对端后经 [reloadClientConfig] 重读。
  int peerCount = 0;

  /// 主页「主机服务」入口行的实时摘要（C2）：服务端口。随 [load] 读入，改端口
  /// 时由 _ServerModeWidget 就地更新。
  int serverPort = 0;

  void reloadClientConfig() {
    clientConfigRevision.value++;
    unawaited(_reloadPeerCount());
  }

  Future<void> _reloadPeerCount() async {
    final int count = interconnectPeerRepresentatives(
      await _repo.getHostIdentityBook(),
    ).length;
    if (peerCount == count) return;
    peerCount = count;
    _settingsContext.refresh();
  }

  /// 设置页里互联两种角色的内存态：[serverEnabled]（主机开关）与 [hasClientConnection]（有没有
  /// 已配对的 host）。两种角色可以并存（拍板台 review-interconnect-role-single-source 选 B），
  /// 这里不再互相上锁；它们只驱动页内 widget 的局部状态（[roleRevision] 通知）。各区的显隐与
  /// 运行时读的是派生判据（`interconnect_role.dart`，从偏好缓存读同一批键），两份不会分叉：
  /// 写入口改完存值都会刷新可见性谓词。
  bool serverEnabled = false;
  bool hasClientConnection = false;
  final ValueNotifier<int> roleRevision = ValueNotifier<int>(0);

  void setServerEnabled(bool value) {
    if (serverEnabled == value) return;
    serverEnabled = value;
    roleRevision.value++;
    // Re-evaluate section/item visibility predicates (the manual-sync actions
    // follow the host role, BUG-084) so toggling the host role re-gates them
    // live, not just on the next page open.
    _settingsContext.refresh();
  }

  void setHasClientConnection(bool value) {
    if (hasClientConnection == value) return;
    hasClientConnection = value;
    roleRevision.value++;
    // 有没有已配对的 host 决定 client 角色：client 各区（共享 / 上传 / 使用主机的能力）跟着
    // 重新判显隐。
    _settingsContext.refresh();
  }

  /// 切换互联总开关并持久化，随后刷新可见性谓词（互联各 section 门控于此），让开关
  /// 即时生效而非等下次开页。关闭时不清空已配置的对端/host 设置（用户重新打开即恢复）。
  Future<void> setInterconnectEnabled(bool value) async {
    if (interconnectEnabled == value) return;
    interconnectEnabled = value;
    await _repo.setInterconnectEnabled(value);
    _settingsContext.refresh();
  }

  /// 切换云备份通道总开关并持久化，随后刷新可见性谓词（云通道专属各行门控于此）。
  /// 关闭只停用通道，不登出、不清后端选择与凭据。
  Future<void> setCloudSyncEnabled(bool value) async {
    if (cloudSyncEnabled == value) return;
    cloudSyncEnabled = value;
    await _repo.setCloudSyncEnabled(value);
    _settingsContext.refresh();
  }

  /// 别处（库页来源视图）改了互联总开关：回 preferences 读真值，不同就更新内存态
  /// 并刷新可见性谓词。**只信真值不信广播载荷**，故本页自己写的那次会在这里读到
  /// 相同值、直接 no-op（BUG-1560）。
  void _onInterconnectEnabledChanged() {
    unawaited(_reloadInterconnectEnabled());
  }

  Future<void> _reloadInterconnectEnabled() async {
    final bool value = await _repo.isInterconnectEnabled();
    if (interconnectEnabled == value) return;
    interconnectEnabled = value;
    _settingsContext.refresh();
  }

  /// 解除全局监听。缓存被换 owner 顶掉时调用；两个 ValueNotifier 仍有 widget 在
  /// 监听（它们各自在 State.dispose 里摘钩），故这里**不**dispose 它们。
  void dispose() {
    SyncRepository.interconnectEnabledRevision.removeListener(
      _onInterconnectEnabledChanged,
    );
  }

  Future<void> load() async {
    if (_loaded || _loading) return;

    _loading = true;
    try {
      backendType = await _repo.getBackendType();
      interconnectEnabled = await _repo.isInterconnectEnabled();
      cloudSyncEnabled = await _repo.isCloudSyncEnabled();
      autoSync = await _repo.isAutoSyncEnabled();
      interconnectAutoSync = await _repo.isInterconnectAutoSyncEnabled();
      srsAutoSync = await _repo.isSrsAutoSyncEnabled();
      syncStats = await _repo.isSyncStatsEnabled();
      syncFavorites = await _repo.isSyncFavoritesEnabled();
      syncWebHistory = await _repo.isWebHistorySyncEnabled();
      syncPortableSettings = await _repo.isSettingsSyncEnabled();
      backupMergeSettings = await _repo.isBackupMergeSettingsEnabled();
      syncContent = await _repo.isSyncContentEnabled();
      syncMangaContent = await _repo.isSyncMangaContentEnabled();
      syncAudioBookFiles = await _repo.isSyncAudioBookFilesEnabled();
      syncVideoFiles = await _repo.isSyncVideoFilesEnabled();
      interconnectSyncContent = await _repo.isInterconnectSyncContentEnabled();
      interconnectSyncMangaContent = await _repo
          .isInterconnectSyncMangaContentEnabled();
      interconnectSyncAudioBookFiles = await _repo
          .isInterconnectSyncAudioBookFilesEnabled();
      interconnectSyncVideoFiles = await _repo
          .isInterconnectSyncVideoFilesEnabled();
      interconnectSyncStats = await _repo.isInterconnectSyncStatsEnabled();
      interconnectSyncFavorites = await _repo
          .isInterconnectSyncFavoritesEnabled();
      interconnectServiceConfigSync = await _repo
          .isInterconnectServiceConfigSyncEnabled();
      interconnectProfileTransfer = await _repo
          .isInterconnectProfileTransferEnabled();
      interconnectSourceShareSync = await _repo
          .isInterconnectSourceShareEnabled();
      interconnectSourceShareHost = await _repo
          .isInterconnectSourceShareHostEnabled();
      interconnectSourceSharePlugins = await _repo
          .isInterconnectSourceSharePluginsEnabled();
      interconnectLeaderboardLinkHost = await _repo
          .isInterconnectLeaderboardLinkHostEnabled();
      leaderboardFollowPairedLogin = await _repo
          .isLeaderboardFollowPairedLoginEnabled();
      interconnectRemoteUpdate = await _repo
          .isInterconnectRemoteUpdateEnabled();
      serverEnabled = await _repo.isServerEnabled();
      serverPort = await _repo.getServerPort();
      final HostIdentityBook<FushiClientUrl> book = await _repo
          .getHostIdentityBook();
      hasClientConnection = book.rows.isNotEmpty;
      peerCount = interconnectPeerRepresentatives(book).length;
      _loaded = true;
      _settingsContext.refresh();
    } finally {
      _loading = false;
    }
  }
}

/// 「保存到」用到的 AppModel 能力（选择器不直接 import AppModel，见 [MineToServerTargetAccess]）。
MineToServerTargetAccess _mineTargetAccess(AppModel appModel) =>
    MineToServerTargetAccess(
      targets: () => appModel.prefsRepo.mineToServerTargets,
      labels: () => appModel.prefsRepo.mineToServerTargetLabels,
      askHost: () =>
          appModel.syncHost.createRemoteMiningClient().miningTargets(),
      save: appModel.prefsRepo.setMineToServerTarget,
    );
