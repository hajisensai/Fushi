import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/module_id.dart' show ModuleId;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_schema_card_creation.dart';
import 'package:fushi/src/settings/settings_schema_lookup.dart'
    show buildLookupDestination;
import 'package:fushi/src/settings/settings_schema_storage.dart';
import 'package:fushi/src/settings/settings_schema_system.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart';
import 'package:fushi/src/sync/mine_to_server_gate.dart'
    show kMineToServerApplicability;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('isOAuthSyncBackend', () {
    test('true only for cloud OAuth backends (account/sign-in row)', () {
      expect(isOAuthSyncBackend(SyncBackendType.googleDrive), isTrue);
      expect(isOAuthSyncBackend(SyncBackendType.oneDrive), isTrue);
      expect(isOAuthSyncBackend(SyncBackendType.dropbox), isTrue);
      expect(isOAuthSyncBackend(SyncBackendType.webDav), isFalse);
      expect(isOAuthSyncBackend(SyncBackendType.ftp), isFalse);
      expect(isOAuthSyncBackend(SyncBackendType.sftp), isFalse);
      expect(isOAuthSyncBackend(SyncBackendType.fushiServer), isFalse);
    });

    test('covers every backend type (no orphan after enum changes)', () {
      for (final SyncBackendType t in SyncBackendType.values) {
        // Must not throw for any value; pure total function.
        isOAuthSyncBackend(t);
      }
    });
  });

  group('buildSyncBackupDestination structure', () {
    late SettingsDestination dest;
    setUpAll(() => dest = buildSyncBackupDestination());

    List<String> idsOf(SettingsSection s) =>
        s.items.map((SettingsItem i) => i.id).toList();

    test('regroups into six intent-based sections', () {
      // 互联（client 配置 / LAN 发现 / host 模式）已拆到独立的
      // buildInterconnectDestination（见下方 group），「数据存储位置」已挪到
      // 「存储」大类展示（buildDataStorageLocationSection，见下方 group），
      // 同步分类剩：method / what / remote entries / when / assets / backup
      // （C1：开关、时机、动作各自成节，不再混排；远端占位卡是显示偏好、不是
      // 「同步什么」，单独成节）。
      expect(dest.sections.map((SettingsSection s) => s.id), <String>[
        'sync.method.section',
        'sync.content.section',
        'sync.section.remote_entries',
        'sync.when.section',
        'sync.assets.section',
        'sync.backup.section',
      ]);
      expect(
        dest.sections
            .expand((SettingsSection s) => s.items)
            .where((SettingsItem i) => i.id == 'sync.data_storage_location'),
        isEmpty,
        reason: '数据存储位置不再挂在同步备份大类',
      );
    });

    test('group 1 (sync method) holds selector + scoped account/config', () {
      // BUG-1088：互联回到「同步方式」选择器；选中时显示一行指引（连接配置在
      // 「Fushi 互联」分类）。C1：WebDAV/FTP/SFTP 三套凭据表单挪进子页「服务器
      // 设置」，主页只留一行入口（凭据式后端才显示）。
      expect(idsOf(dest.sections[0]), <String>[
        // 云备份通道总开关（与互联总开关对称），排在最前，其余云通道配置行都门控于它。
        'sync.cloud_enabled',
        'sync.mode',
        'sync.account_status',
        'sync.server_settings',
        'sync.interconnect_config_note',
      ]);
    });

    test(
      'server settings sub-page carries the three credential forms verbatim',
      () {
        final SettingsNavigationItem entry = dest.sections[0].items
            .whereType<SettingsNavigationItem>()
            .singleWhere((SettingsItem i) => i.id == 'sync.server_settings');
        expect(entry.child, isNotNull, reason: '入口必须是子 schema 页，不是 builder 页');
        expect(entry.visible, isNotNull, reason: '只有凭据式后端才显示入口');
        final SettingsDestination sub = entry.child!();
        expect(sub.id, dest.id, reason: '子页共用父分类 id');
        expect(
          sub.sections.expand(
            (SettingsSection s) => s.items.map((SettingsItem i) => i.id),
          ),
          <String>['sync.webdav_config', 'sync.ftp_config', 'sync.sftp_config'],
        );
        for (final SettingsItem item in sub.sections.single.items) {
          expect(item.visible, isNotNull, reason: '${item.id} 只在对应后端下显示');
        }
        expect(hasServerSettings(SyncBackendType.webDav), isTrue);
        expect(hasServerSettings(SyncBackendType.ftp), isTrue);
        expect(hasServerSettings(SyncBackendType.sftp), isTrue);
        expect(hasServerSettings(SyncBackendType.googleDrive), isFalse);
        expect(hasServerSettings(SyncBackendType.fushiServer), isFalse);
      },
    );

    test('cloud switch is unconditional; selector and account config are gated '
        'on it', () {
      final SettingsSection method = dest.sections[0];
      SettingsItem byId(String id) =>
          method.items.firstWhere((SettingsItem i) => i.id == id);
      // 云通道关掉后用户必须还能把它打开：总开关本身永不隐藏。
      expect(byId('sync.cloud_enabled').visible, isNull);
      expect(byId('sync.mode').visible, isNotNull);
      expect(byId('sync.account_status').visible, isNotNull);
      // 资产传输只走云通道，整节随总开关隐藏。
      expect(
        dest.sections
            .singleWhere((SettingsSection s) => s.id == 'sync.assets.section')
            .visible,
        isNotNull,
      );
    });

    test(
      'what / remote entries / when / assets / backup groups remain global',
      () {
        // C1：§2 只放同形态的「同步什么」开关；§3 是远端占位卡的显示偏好；§4 是
        // 时机（自动 + 手动）；§5 是显式动作行。
        expect(idsOf(dest.sections[1]), <String>[
          'sync.statistics',
          // 「同步设置」（反馈 AWp-0BtDDv，默认关）：可移植偏好设置跨设备 LWW，
          // 云与互联共用、不设 visible 门控。
          'sync.settings',
          // 设备级「同步浏览历史」（默认关，3fdceb86fa / PR #2500）：云备份与互联
          // 共用、不设 visible 门控，所以同样是全局项。
          'sync.web_history',
          'sync.content',
          'sync.manga_content',
          'sync.video_files',
          'sync.audiobook_files',
        ]);
        expect(idsOf(dest.sections[2]), <String>[
          // 多端库联合视图（spec §2.1）：「显示远端条目」占位卡混排开关（纯显示偏好）。
          'sync.show_remote_entries',
          // 「仅从本机移除」的远端书找回列表（反馈 nvlhtczbro）。
          'sync.hidden_remote_books',
        ]);
        expect(idsOf(dest.sections[3]), <String>[
          'sync.auto_sync',
          // 复习数据的自动同步：云通道与互联通道都读它，摆在恒显示的这一区。
          'sync.srs_auto_sync',
          'sync.server_mode_note',
          'sync.sync_now',
          'sync.compare',
        ]);
        expect(idsOf(dest.sections[4]), <String>[
          // 升级前开着那两个自动同步开关的存量库才占位的一次性告知（确认后消失）。
          'sync.asset_legacy_notice',
          // 词典与本地音频源数据库不是开关，而是一类一行的显式动作，方向在行尾菜单选。
          'sync.dictionary_transfer',
          'sync.local_audio_transfer',
          // 字体文件 + 字体配置的显式传输（同步备份带字体，2026-10-09）。
          'sync.fonts_transfer',
        ]);
        expect(idsOf(dest.sections[5]), <String>[
          'sync.backup_export',
          'sync.backup_import',
          // 合并导入时是否带可移植设置（反馈 AWp-0BtDDv，默认关），紧跟导入动作行。
          'sync.backup_merge_settings',
          // 第三方阅读器（Hoshi Reader）书库备份导入：五端都有。
          'sync.hoshi_import',
        ]);
      },
    );

    test(
      'auto-sync and upload switches are gated; content-scope switches are not',
      () {
        // Auto-sync、三个「上传X文件」开关、以及词典/本地音频两个传输动作行都带可见性
        // 谓词（见下方 source guard 对谓词内容的锁定）；只有统计是 content-scope，恒显。
        //
        // 两个动作行归到「gated」这一侧，是因为它们**只在云备份通道上跑**（互联对端
        // 的内容上传由互联页自己那组 opt-in 管，见 runManualAssetTransfer 里对互联通道
        // 的显式跳过）。同步方式被选成互联时那条通道没有出站语义，留着就是死按钮。
        SettingsItem byId(String id) => dest.sections
            .expand((SettingsSection s) => s.items)
            .firstWhere((SettingsItem i) => i.id == id);
        expect(
          byId('sync.auto_sync').visible,
          isNotNull,
          reason: 'auto-sync hides when the sync method itself has no outbound',
        );
        expect(
          byId('sync.statistics').visible,
          isNull,
          reason:
              'sync.statistics is a content-scope setting, global to every backend',
        );
        expect(
          byId('sync.web_history').visible,
          isNull,
          reason:
              'sync.web_history gates both cloud backup and interconnect, so it '
              'stays visible for every sync method',
        );
        for (final String id in <String>[
          'sync.content',
          'sync.manga_content',
          'sync.audiobook_files',
          'sync.video_files',
          'sync.dictionary_transfer',
          'sync.local_audio_transfer',
          'sync.fonts_transfer',
        ]) {
          expect(
            byId(id).visible,
            isNotNull,
            reason: '$id only acts on the cloud channel, gated on backend',
          );
        }
      },
    );

    test('upload switches hide only when the sync method is the interconnect '
        '(BUG-1088)', () {
      // Source guard: BUG-988 起互联通道读互联专属上传开关（互联分类里那四个），
      // 共享 sync.* 上传开关只管云通道——它们唯一的死区是「同步方式=互联」（该通道
      // 按互联专属开关走）。绝不能再按 _isHostingInterconnect 隐藏：host 身份不影响
      // 云后端出站，旧门控把 host 设备上 Google Drive 的上传开关整排藏掉（BUG-1088）。
      final String src = File(
        'lib/src/sync/sync_settings_schema.dart',
      ).readAsStringSync();
      for (final String id in <String>[
        'sync.content',
        'sync.manga_content',
        'sync.audiobook_files',
        'sync.video_files',
        // 词典/本地音频两个传输动作行同理：它们只在云备份通道上跑（互联对端的
        // 内容上传归互联页那组 opt-in），方法选成互联时同样是死按钮。
        'sync.dictionary_transfer',
        'sync.local_audio_transfer',
        'sync.fonts_transfer',
      ]) {
        final int at = src.indexOf("id: '$id'");
        expect(at, greaterThanOrEqualTo(0));
        final String block = src.substring(at, at + 500);
        expect(
          block,
          contains('!= SyncBackendType.fushiServer'),
          reason: '$id governs the cloud channel; dead when method=互联',
        );
        expect(
          block,
          isNot(contains('_isHostingInterconnect')),
          reason: '$id must not hide on host identity (BUG-1088)',
        );
      }
    });

    test('auto-sync gate keys off cloud-outbound availability (BUG-1088)', () {
      // Source guard: auto_sync must hide via !_cloudOutboundUnavailable — the
      // combined "method is interconnect AND hosting" predicate shared with
      // sync_now / compare. Host identity alone (cloud backend selected) must
      // NOT hide it: the cloud channel keeps its outbound while hosting.
      final String src = File(
        'lib/src/sync/sync_settings_schema.dart',
      ).readAsStringSync();
      final int autoSyncAt = src.indexOf("id: 'sync.auto_sync'");
      expect(autoSyncAt, greaterThanOrEqualTo(0));
      final String autoSyncBlock = src.substring(autoSyncAt, autoSyncAt + 900);
      expect(
        autoSyncBlock,
        contains('!_cloudOutboundUnavailable('),
        reason: 'auto-sync hides only when the cloud channel has no outbound',
      );
    });

    test('manual-sync actions are gated on server mode (BUG-084)', () {
      // A pure Fushi host has no outbound sync, so "sync now" / "compare" must
      // be hidden in server mode and an explanatory note shown instead — every
      // one of the three carries a visibility predicate (none is unconditional).
      final SettingsSection actions = dest.sections[3];
      SettingsItem byId(String id) =>
          actions.items.firstWhere((SettingsItem i) => i.id == id);
      expect(
        byId('sync.sync_now').visible,
        isNotNull,
        reason: 'sync_now must be hidden when hosting as a server',
      );
      expect(
        byId('sync.compare').visible,
        isNotNull,
        reason: 'compare must be hidden when hosting as a server',
      );
      expect(
        byId('sync.server_mode_note').visible,
        isNotNull,
        reason: 'the server-mode note shows only while hosting',
      );
    });

    test('the action gates key off cloud-outbound availability '
        '(BUG-084 / BUG-1088)', () {
      // Source guard: the gates must branch on _cloudOutboundUnavailable, which
      // requires the sync method to BE the interconnect AND the hosting role —
      // so neither a stale serverEnabled flag nor genuine hosting can hide
      // sync-now on a cloud backend (a host still uploads to Google Drive).
      final String src = File(
        'lib/src/sync/sync_settings_schema.dart',
      ).readAsStringSync();
      final int noteAt = src.indexOf("id: 'sync.server_mode_note'");
      final int nowAt = src.indexOf("id: 'sync.sync_now'");
      final int compareAt = src.indexOf("id: 'sync.compare'");
      expect(noteAt, greaterThanOrEqualTo(0));
      for (final int at in <int>[noteAt, nowAt, compareAt]) {
        // 截到下一项的 id 为止：只看本项自己的定义，不受文案 key 长短影响。
        final int next = src.indexOf("id: '", at + 1);
        expect(
          src.substring(at, next),
          contains('_cloudOutboundUnavailable'),
          reason: 'manual-sync gate must use cloud-outbound availability',
        );
      }
      // 谓词链自身必须同时咬住三个条件：backendType==fushiServer（同步方式是互联）
      // + serverEnabled + interconnectEnabled（_isHostingInterconnect 的两条件，
      // BUG-084 的 stale serverEnabled 防线保持不变）。
      final int helperAt = src.indexOf('bool _cloudOutboundUnavailable(');
      expect(helperAt, greaterThanOrEqualTo(0));
      final String helper = src.substring(helperAt, helperAt + 300);
      expect(
        helper,
        contains('== SyncBackendType.fushiServer'),
        reason: 'outbound only vanishes when the method itself is 互联',
      );
      expect(
        helper,
        contains('_isHostingInterconnect'),
        reason: 'and only while actually hosting',
      );
      final int hostingAt = src.indexOf('bool _isHostingInterconnect(');
      expect(hostingAt, greaterThanOrEqualTo(0));
      final String hosting = src.substring(hostingAt, hostingAt + 200);
      expect(hosting, contains('serverEnabled'));
      expect(
        hosting,
        contains('interconnectEnabled'),
        reason: 'hosting role must also require interconnect to be enabled',
      );
    });

    test('server-mode / interconnect notes are first-class status rows', () {
      // C1：两条指路/状态行走框架的 SettingsStatusItem，不再各自手拼
      // AdaptiveSettingsRow（那是 C0 消掉的特殊情况）。
      final SettingsItem note = dest.sections[3].items.firstWhere(
        (SettingsItem i) => i.id == 'sync.server_mode_note',
      );
      expect(note, isA<SettingsStatusItem>());
      final SettingsItem moved = dest.sections[0].items.firstWhere(
        (SettingsItem i) => i.id == 'sync.interconnect_config_note',
      );
      expect(moved, isA<SettingsStatusItem>());
      final String src = File(
        'lib/src/sync/sync_settings_schema.dart',
      ).readAsStringSync();
      final int noteAt = src.indexOf("id: 'sync.server_mode_note'");
      final int syncNowAt = src.indexOf("id: 'sync.sync_now'");
      expect(noteAt, greaterThanOrEqualTo(0));
      expect(syncNowAt, greaterThan(noteAt));
      expect(
        src.substring(noteAt, syncNowAt),
        isNot(contains('AdaptiveSettingsRow(')),
        reason: '状态行不再手拼',
      );
    });

    test('the fake SMB config option is gone', () {
      final allIds = dest.sections
          .expand((SettingsSection s) => s.items)
          .map((SettingsItem i) => i.id)
          .toList();
      expect(allIds, isNot(contains('sync.smb_config')));
    });

    test('the backend picker lists the interconnect again (BUG-1088)', () {
      // Source guard: _isBackendSelectable 对 fushiServer 必须 return true。
      // 解耦时它被从选择器摘掉，唯一补偿入口（互联页「设为备份后端」按钮）又被
      // host 门控藏住，host 设备上「备份写到已配对设备」入口彻底消失。
      final String src = File(
        'lib/src/sync/sync_settings_schema/backend_config.part.dart',
      ).readAsStringSync();
      final int fnAt = src.indexOf('bool _isBackendSelectable(');
      expect(fnAt, greaterThanOrEqualTo(0));
      final String fn = src.substring(fnAt, src.indexOf('\n}', fnAt));
      final int caseAt = fn.indexOf('case SyncBackendType.fushiServer:');
      expect(caseAt, greaterThanOrEqualTo(0));
      final String afterCase = fn.substring(caseAt, caseAt + 80);
      expect(
        afterCase,
        contains('return true'),
        reason: 'fushiServer must be selectable as a sync method',
      );
    });

    test('selecting the interconnect as sync method enables interconnect '
        '(BUG-1088)', () {
      // Source guard: _selectBackend 选中 fushiServer 时必须顺手
      // setInterconnectEnabled(true)——不开互联总开关，连接配置区不显示、通道认证
      // 也过不去，选完就是个死后端。
      final String src = File(
        'lib/src/sync/sync_settings_schema/backend_config.part.dart',
      ).readAsStringSync();
      final int fnAt = src.indexOf('Future<void> _selectBackend(');
      expect(fnAt, greaterThanOrEqualTo(0));
      final String fn = src.substring(fnAt, fnAt + 1200);
      expect(
        fn,
        contains('setInterconnectEnabled(true)'),
        reason: 'picking 互联 must flip the interconnect master toggle on',
      );
    });
  });

  group('buildDataStorageLocationSection placement', () {
    test('the data-storage section now lives in the storage destination', () {
      // 用户拍板：数据根是设备级存储配置，与备份无关（2026-07-26 从同步备份挪到
      // 「系统」），「存储」大类落地后再挪进「存储」（2026-08-22）——「数据放哪」
      // 与「占了多少」同页；item id 'sync.data_storage_location' 保持不变
      // （历史命名前缀，搜索/导航锚点）。
      final SettingsSection section = buildDataStorageLocationSection();
      expect(
        section.visible,
        isNotNull,
        reason: 'data-storage section must be desktop-only gated',
      );
      expect(section.items.map((SettingsItem i) => i.id), <String>[
        'sync.data_storage_location',
      ]);
      final SettingsDestination storage = buildStorageDestination();
      expect(
        storage.sections
            .expand((SettingsSection s) => s.items)
            .where((SettingsItem i) => i.id == 'sync.data_storage_location'),
        hasLength(1),
        reason: '存储大类必须恰好承载一份数据存储位置行',
      );
      // 系统大类不得再残留一份（两处都挂 = 搜索出双份、改一处另一处不动）。
      final SettingsDestination system = buildSystemDestination();
      expect(
        system.sections
            .expand((SettingsSection s) => s.items)
            .where((SettingsItem i) => i.id == 'sync.data_storage_location'),
        isEmpty,
        reason: '数据存储位置不再挂在系统大类',
      );
    });
  });

  group('buildInterconnectDestination structure', () {
    late SettingsDestination dest;
    setUpAll(() => dest = buildInterconnectDestination());

    List<String> idsOf(SettingsSection s) =>
        s.items.map((SettingsItem i) => i.id).toList();

    test('is its own top-level destination (not inside syncBackup)', () {
      expect(dest.id, SettingsDestinationId.interconnect);
      // 启用开关 + 设备（配对 / 主机服务两个子页入口）+ 互联功能（下载任务 / 串流）
      // + 与已配对设备共享（统计 / 收藏夹，双向、默认开）+ 上传到互联对端
      // （BUG-988）+ 远端内容指路 + 使用主机的能力（备份后端 / 服务配置等）。
      expect(dest.sections.map((SettingsSection s) => s.id), <String>[
        'interconnect.enabled.section',
        'interconnect.client.section',
        'interconnect.section.features',
        'interconnect.share.section',
        'interconnect.upload.section',
        'interconnect.related.section',
        'interconnect.delegate.section',
        // 限时远程调试（拍板台 Q-VhIhw-1v）：本机窗口开关 + 看别的设备日志的入口。
        'interconnect.remote_debug.section',
      ]);
      expect(idsOf(dest.sections[7]), <String>[
        'interconnect.remote_debug',
        'interconnect.remote_debug_viewer',
      ]);
      expect(dest.sections[7].visible, isNotNull, reason: '跟互联总开关走');
    });

    test(
      'enable toggle is unconditional; config sections gated on the toggle',
      () {
        // 互联总开关（独立于 backendType 云备份后端）常显、无门控；连接设备 / 上传到
        // 互联对端 / 本机服务器 三个配置区仅在互联启用（interconnectEnabled）时可见——
        // 取代解耦前的 backendType == fushiServer 门控。
        expect(idsOf(dest.sections[0]), <String>['interconnect.enabled']);
        expect(
          dest.sections[0].visible,
          isNull,
          reason: 'the enable toggle must always be visible',
        );
        // 角色模型用法说明（哪台开服务器、哪台连接配对、角色互斥）挂在总开关区
        // footer，是整页唯一一处讲清 client/host 分工的文案。只断 isNotNull 挡不住
        // 「换成任何别的字符串」，所以两层守：① 绑定到 interconnect_enable_footer
        // 这条 key（换成别的 key 或裸串即红）；② 断言语义锚点 server + pair（文案被
        // 换成不相干内容即红）。刻意不做整串字面量全匹配——润色措辞不该误红。
        final String? enableFooter = dest.sections[0].footer;
        expect(
          enableFooter,
          t.interconnect_enable_footer,
          reason: 'the enable section must keep the role-model usage note',
        );
        final String enableFooterText = (enableFooter ?? '').toLowerCase();
        expect(
          enableFooterText,
          contains('server'),
          reason: 'the note must say which device runs the sync server',
        );
        expect(
          enableFooterText,
          contains('pair'),
          reason: 'the note must say the other device pairs with that server',
        );
        // C2：对端列表 + LAN 发现（整页最高的两个 widget）挪进子页「配对与设备」，
        // host 模式开关与「已配对设备可以…」授权挪进子页「主机服务」；主页「设备」
        // 区只留两行带实时摘要的入口。
        expect(idsOf(dest.sections[1]), <String>[
          'interconnect.devices',
          'interconnect.host',
        ]);
        expect(dest.sections[1].visible, isNotNull);
        final SettingsNavigationItem devices =
            dest.sections[1].items.first as SettingsNavigationItem;
        expect(devices.child, isNotNull, reason: '入口必须是子 schema 页');
        expect(devices.subtitleBuilder, isNotNull, reason: '入口行带实时摘要');
        final SettingsDestination devicesPage = devices.child!();
        expect(devicesPage.id, dest.id, reason: '子页共用父分类 id');
        expect(
          devicesPage.sections.expand(
            (SettingsSection s) => s.items.map((SettingsItem i) => i.id),
          ),
          <String>['sync.fushi_server_config', 'sync.lan_devices'],
        );
        // 「互联功能」是用互联能做的事而不是连接配置：「互联下载」任务页入口
        // （_sZllpFQWm：iOS 没有浏览模块，互联下载又不是商店受限能力）与「加入
        // 游戏串流」（PR #1611，每个平台都能当接收端），两行都不带平台门控。
        expect(idsOf(dest.sections[2]), <String>[
          'interconnect.download_tasks',
          'interconnect.game_stream',
        ]);
        expect(dest.sections[2].visible, isNotNull);
        expect(
          dest.sections[2].items[0].visible,
          isNull,
          reason: '互联下载不是商店受限能力，入口不该按平台藏起来',
        );
        expect(
          dest.sections[2].items[1].visible,
          isNull,
          reason: '串流接收端覆盖全部平台，入口不该再按平台藏起来',
        );
        // 与已配对设备共享：统计 / 收藏夹。刻意独立成区而不并进下面的上传区——那一区
        // 是纯 OUTBOUND 的重内容、脚注承诺「默认全部关闭」，这两项双向且默认开启。
        // 反馈 5nWEirdCs2（方案 A）：两项只在「一轮同步」里合并——互联通道自己的
        // 自动同步开关（默认开）与它们同区，「双向合并、默认开启」才成立。它是真开关，
        // 不是指向同步分类的指路行：同步分类那个从此只管云通道。
        expect(idsOf(dest.sections[3]), <String>[
          'interconnect.share_statistics',
          'interconnect.share_favorites',
          'interconnect.auto_sync',
        ]);
        // 反馈 VNz9dsLeIy（BUG-3824）：复习数据自己的自动同步开关对云通道与互联通道都起作用，
        // 不能摆在互联关着 / 本机当主机就藏起来的这一区（拍板台
        // review-setting-visible-vs-effective）：放在同步分类恒显示的「何时同步」里，只挂复习模块。
        final SettingsSection whenSection = buildSyncBackupDestination()
            .sections
            .firstWhere((SettingsSection s) => s.id == 'sync.when.section');
        final SettingsItem srsAutoSync = whenSection.items.firstWhere(
          (SettingsItem i) => i.id == 'sync.srs_auto_sync',
        );
        expect(whenSection.visible, isNull);
        expect(srsAutoSync.visible, isNull);
        expect(srsAutoSync.requiresModules, <ModuleId>[ModuleId.srs]);
        final SettingsItem interconnectAutoSync = dest.sections[3].items
            .firstWhere((SettingsItem i) => i.id == 'interconnect.auto_sync');
        expect(interconnectAutoSync, isA<SettingsSwitchItem>());
        expect(interconnectAutoSync.subtitle, t.interconnect_auto_sync_hint);
        final SettingsItem cloudAutoSync = buildSyncBackupDestination().sections
            .expand((SettingsSection s) => s.items)
            .firstWhere((SettingsItem i) => i.id == 'sync.auto_sync');
        expect(
          cloudAutoSync.subtitle,
          t.sync_auto_sync_cloud_hint,
          reason: '同步分类的旧开关必须说清它只管云同步',
        );
        expect(dest.sections[3].visible, isNotNull);
        expect(
          dest.sections[3].footer,
          isNotNull,
          reason: '双向 + 默认开启这件事必须在 UI 上说清楚',
        );
        // BUG-988：互联专属上传分项开关，与云备份/连接开关解耦，默认全关；仅互联启用时
        // 可见（host 无 outbound 时进一步隐藏）。四个上传开关在前，其后是三行显式
        // 传输动作。
        // BUG-2494：一行互联通道专属的词典显式传输动作（上传 / 下载）。
        // BUG-2762：它是本区唯一的词典行——旧的「上传词典」自动同步开关曾与它
        // 并排成两个「词典」，已删除。
        expect(idsOf(dest.sections[4]), <String>[
          'interconnect.upload_content',
          'interconnect.upload_manga_content',
          'interconnect.upload_audiobook_files',
          'interconnect.upload_video_files',
          'interconnect.dictionary_transfer',
          'interconnect.local_audio_transfer',
          'interconnect.fonts_transfer',
        ]);
        expect(dest.sections[4].visible, isNotNull);
        // 使用主机的能力：用互联做备份后端 + 从 host 同步外部服务配置（BUG-1693 的
        // apikey 同步开关）+ 配置文件（Profile）双向搬运的两个一次性动作。「制卡到
        // 已配对设备」是制卡的去向，住在制卡分类（见下方 mine-to-server 测试）。
        expect(idsOf(dest.sections[6]), <String>[
          'interconnect.backup_backend',
          'interconnect.service_config_sync',
          // 来源共享（拍板台 wOMR4_Er7s）：接收开关 + 「也接收插件」（默认关）。
          'interconnect.source_share_sync',
          'interconnect.source_share_plugins',
          // 跟随已配对设备自动登录 Fushi 账户（client 侧开关，默认开）。
          'interconnect.leaderboard_follow_login',
          'interconnect.profile_upload',
          'interconnect.profile_download',
          // 主机版本 / 更新主机（反馈 Pp8XPyve0N）：也是「交给已配对设备」的一次性动作。
          'interconnect.host_update',
        ]);
        expect(dest.sections[6].visible, isNotNull);
        // 本机作为服务器：host 模式开关 + 「已配对设备可以…」授权——C2 整块住在子页
        // 「主机服务」，主页只留一行带运行状态（端口）摘要的入口。
        final SettingsNavigationItem host = dest.sections[1].items
            .whereType<SettingsNavigationItem>()
            .singleWhere((SettingsItem i) => i.id == 'interconnect.host');
        expect(host.child, isNotNull, reason: '入口必须是子 schema 页');
        expect(host.subtitleBuilder, isNotNull, reason: '入口行带运行状态摘要');
        final SettingsDestination hostPage = host.child!();
        expect(hostPage.id, dest.id, reason: '子页共用父分类 id');
        expect(hostPage.sections.map((SettingsSection s) => s.id), <String>[
          'interconnect.server_mode.section',
          'interconnect.section.host_permissions',
        ]);
        expect(
          hostPage.sections.expand(
            (SettingsSection s) => s.items.map((SettingsItem i) => i.id),
          ),
          <String>[
            'sync.server_mode',
            // 所有「允许已配对设备…」的授权集中在这一区，不再散在各功能页。
            // 弱网转码开关（host 按对端选的画质档切段转 HLS）：它是「本机作为服务器」
            // 的能力开关，不是对端侧偏好。
            'interconnect.transcode_host',
            // 允许已配对设备使用本机 AI（「互联主机」AI 提供商，反馈 M8KvhMTHVS）：
            // 花的是本机的 AI 额度，同样是主机主人的能力开关。
            'interconnect.ai_relay_host',
            // 允许已配对设备使用本机的 AI 助手（改本机库与设置）：定义来自
            // buildAiAgentForPeersItem，授权归口在这里。
            'ai.agent_for_peers',
            // 允许已配对设备远程启动本机游戏（PR #1616）：会在主机上拉起进程，
            // 必须是主机主人的显式意愿，所以同样是主机服务子页的能力开关。
            'interconnect.game_stream_remote_launch',
            'interconnect.profile_transfer_host',
            // 允许「我的设备」跟随本机 Fushi 账户自动登录（总闸，默认开）。
            'interconnect.leaderboard_link_host',
            // 来源共享 host 总闸 + 逐项勾选子页（默认一条都不共享）。
            'interconnect.source_share_host',
            'interconnect.source_share_items',
            // 允许已配对设备远程更新本机（反馈 Pp8XPyve0N）：会在本机下载安装
            // 可执行文件，同样是主人的显式意愿。
            'interconnect.remote_update_host',
          ],
        );
      },
    );

    test('peer address list keeps its title and empty-state guidance', () {
      // 对端地址列表的标题与空态引导是 _FushiServerConfigWidget 内的纯 widget
      // 文案，进不了 SettingsSection 树，只能源码扫描守：任一处被删即红。同样只断
      // key 引用 + 语义锚点，不做整串字面量匹配。
      final String source = File(
        'lib/src/sync/sync_settings_schema/interconnect.part.dart',
      ).readAsStringSync();
      expect(
        source,
        contains('t.interconnect_peer_list_title'),
        reason: 'the peer address list must keep its title',
      );
      expect(
        source,
        contains('t.interconnect_peer_list_empty'),
        reason: 'an empty peer address list must keep its guidance text',
      );
      final String emptyHint = t.interconnect_peer_list_empty.toLowerCase();
      expect(
        emptyHint,
        contains('peer'),
        reason: 'the empty-state text must name what the list holds',
      );
      expect(
        emptyHint,
        contains('pair'),
        reason: 'the empty-state text must point at how to get a peer in',
      );
    });

    test('mine-to-server lives exactly once, in card creation', () {
      // 「制卡到已配对设备」是卡片的去向，归制卡分类「卡片去向」分区
      // （card_creation.section.destination，经 buildMineToServerItems）。同一开关
      // 只能有一份：互联页再挂一份会搜出双份、改一处另一处不动；制卡分类内也不得
      // 再有 Anki 分组里的镜像行。前置条件（配对）由开关自身的 applicability 判据表达，
      // 互联关掉时它随之隐藏，不会成为死开关。
      final List<String> interconnectIds = dest.sections
          .expand((SettingsSection s) => s.items)
          .map((SettingsItem i) => i.id)
          .toList();
      expect(interconnectIds, isNot(contains('interconnect.mine_to_server')));
      expect(
        interconnectIds,
        isNot(contains('interconnect.mine_to_server_target')),
      );
      final SettingsDestination card = buildCardCreationDestination();
      final SettingsSection destination = card.sections.singleWhere(
        (SettingsSection s) => s.id == 'card_creation.section.destination',
      );
      expect(idsOf(destination), <String>[
        'interconnect.mine_to_server',
        'interconnect.mine_to_server_target',
      ]);
      final List<String> cardIds = card.sections
          .expand((SettingsSection s) => s.items)
          .map((SettingsItem i) => i.id)
          .toList();
      expect(
        cardIds.where((String id) => id == 'interconnect.mine_to_server'),
        hasLength(1),
      );
      // 显隐与转发同一个判据（kMineToServerApplicability）：藏起来时也不转发。
      expect(
        destination.items[0].applicability,
        same(kMineToServerApplicability),
        reason: '没有可用的已配对设备时开关必须藏起来，且藏起来时不起作用',
      );
      expect(
        destination.items[1].applicability,
        same(kMineToServerApplicability),
      );
      expect(destination.items[1].visible, isNotNull, reason: '「保存到」只在开关开着时显示');
    });

    test(
      'points at interconnect-related settings instead of mirroring them',
      () {
        // 远端词典查询/管理音频来源/远端占位卡在查词、同步分类各有其位。此前在互联
        // 分类镜像三行同一 builder；用户拍板（2026-09-06）改成一行指路——不再重复
        // 渲染开关，点进去落到查词分类并定位远端查词那一行。仅互联启用时可见。
        expect(idsOf(dest.sections[5]), <String>[
          'interconnect.related_settings',
        ]);
        expect(dest.sections[5].visible, isNotNull);
        final SettingsNavigationItem related =
            dest.sections[5].items.single as SettingsNavigationItem;
        expect(related.onTap, isNotNull, reason: '指路行必须能点进查词分类');
        // 三个被指的行仍各在其位（查词两行 / 同步一行），没有随镜像一起消失。
        final List<String> lookupIds = buildLookupDestination().sections
            .expand((SettingsSection s) => s.items)
            .map((SettingsItem i) => i.id)
            .toList();
        expect(
          lookupIds,
          containsAll(<String>['lookup.remote_lookup', 'lookup.audio_sources']),
        );
        final List<String> syncIds = buildSyncBackupDestination().sections
            .expand((SettingsSection s) => s.items)
            .map((SettingsItem i) => i.id)
            .toList();
        expect(syncIds, contains('sync.show_remote_entries'));
      },
    );

    test('host-server entry and permissions keep their explanations', () {
      // 主机服务入口行说清子页里有什么；授权区脚注说清「所有授权都在这一处」。
      final SettingsNavigationItem host = dest.sections
          .expand((SettingsSection s) => s.items)
          .whereType<SettingsNavigationItem>()
          .singleWhere((SettingsItem i) => i.id == 'interconnect.host');
      expect(host.subtitle, isNotNull);
      final SettingsSection permissions = host.child!().sections.singleWhere(
        (SettingsSection s) => s.id == 'interconnect.section.host_permissions',
      );
      expect(permissions.footer, isNotNull);
    });

    test('upload section carries an explicit dictionary transfer row scoped to '
        'the interconnect channel (BUG-2494)', () {
      // 互联页此前没有任何「把对端的词典拉下来」的入口：云备份页那行「词典 · 传输 ▾」
      // 在同步方式=互联时被藏掉，且 runManualAssetTransfer 显式跳过互联通道。这一行
      // 必须与上传开关同区、同门控（互联开启且非 host），并且跑在互联通道范围上——
      // 不能复用云通道的默认范围，否则点一下就把词典推上云盘而不是对端。
      final SettingsSection upload = dest.sections.firstWhere(
        (SettingsSection s) => s.id == 'interconnect.upload.section',
      );
      final List<String> ids = idsOf(upload);
      expect(ids, contains('interconnect.dictionary_transfer'));
      // BUG-2762：词典在这一区只能出现一次。旧的「上传词典」开关与本行并排，用户
      // 看到两个「词典」；开关已删，这里钉住它不回来。
      expect(
        ids,
        isNot(contains('interconnect.upload_dictionary')),
        reason: '互联页词典只留显式传输一行，不得再有自动同步开关',
      );
      expect(upload.visible, isNotNull, reason: '整区按互联开启 + 非 host 门控，动作行随区隐藏');

      final String src = File(
        'lib/src/sync/sync_settings_schema.dart',
      ).readAsStringSync();
      final int at = src.indexOf("id: 'interconnect.dictionary_transfer'");
      expect(at, greaterThanOrEqualTo(0));
      final String block = src.substring(at, at + 600);
      expect(
        block,
        contains('scope: SyncAssetChannelScope.interconnect'),
        reason: '互联页的传输行必须只跑互联通道',
      );
      expect(block, contains('kind: SyncAssetKind.dictionary'));

      // 反馈 #5mB56tqXHa：本地音频数据库同样要有互联专属的显式上传 / 下载入口。
      expect(ids, contains('interconnect.local_audio_transfer'));
      final int audioAt = src.indexOf(
        "id: 'interconnect.local_audio_transfer'",
      );
      expect(audioAt, greaterThanOrEqualTo(0));
      final String audioBlock = src.substring(audioAt, audioAt + 600);
      expect(audioBlock, contains('scope: SyncAssetChannelScope.interconnect'));
      expect(audioBlock, contains('kind: SyncAssetKind.localAudio'));
    });

    test('runManualAssetTransfer filters channels by scope instead of '
        'unconditionally skipping the interconnect (BUG-2494)', () {
      // 源码守卫：旧实现 `if (channel.isInterconnect) continue;` 让互联通道结构上
      // 永远跑不到资产传输——互联页不管加什么按钮都是死的。现在必须按 scope 二选一。
      final String src = File(
        'lib/src/sync/sync_auto_trigger.dart',
      ).readAsStringSync();
      final int head = src.indexOf(
        'Future<ManualSyncResult> runManualAssetTransfer(',
      );
      expect(head, greaterThanOrEqualTo(0));
      final int end = src.indexOf('\n}\n', head);
      final String body = src.substring(head, end);
      expect(
        body,
        contains('SyncAssetChannelScope scope = SyncAssetChannelScope.cloud'),
        reason: '云备份页的既有调用不传 scope 时仍只跑云通道',
      );
      expect(
        body,
        contains('channel.isInterconnect != wantInterconnect'),
        reason: '按 scope 过滤通道：云范围跳过互联，互联范围跳过云',
      );
      expect(
        body,
        isNot(contains('if (channel.isInterconnect) continue;')),
        reason: '无条件跳过互联通道的旧门必须移除',
      );
    });
  });
}
