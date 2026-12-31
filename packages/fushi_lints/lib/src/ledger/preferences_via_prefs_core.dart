import 'ledger.dart';

/// `fushi_preferences_via_prefs_core` 的账。规则说明见
/// `lib/src/rules/preferences_via_prefs_core.dart`。
///
/// 豁免表是 2026-11-29 纳入 lint 时盘点的存量，按「文件 × kind」计数（棘轮：只减不增）。
/// 活连接上的读写已全部改走偏好入口；剩下的都不经过活连接的偏好缓存：迁移期（缓存还
/// 没装载）、另开的库文件（备份导出副本 / 恢复前的导入库 / 合并导入的源库 / 迁移导入），
/// 以及与具体表无关的通用表遍历。
abstract final class PreferencesViaPrefsCore {
  static const String ruleName = 'fushi_preferences_via_prefs_core';

  /// 解析到 drift 为 `preferences` 表生成的访问器（`db.preferences` / 库内裸
  /// `preferences` / `db.managers.preferences`）。
  static const String table = 'table';

  /// 交给 drift / sqlite3 执行原语的字符串，求值后的整串 SQL 以 `preferences` 为表
  /// （`FROM` / `JOIN` / `INTO` / `UPDATE` / `TABLE`，表名前可带 schema 限定）。
  static const String sql = 'sql';

  /// 通用表遍历（`allTables` / `allSchemaEntities`）：不点名也能碰到 `preferences`。
  static const String allTables = 'all-tables';

  /// `PrefsCore.seedRows`：不装载、直接把几行塞进连接缓存（测试夹具专用）。
  static const String seedRows = 'seed-rows';

  /// 装载状态（带 `@loadState` 的来源及其局部派生值）每被读成一个值、「靠异常问」（`try`
  /// 里做一次「没就绪就抛」的访问——按调用图跨库派生，含 `ProviderScope.containerOf`——
  /// 并有接得住那个失败的 `catch`）、按祖先探 riverpod 宿主在不在，各算一处：「还没就绪
  /// 走另一条路」的分支点。只有生命周期门（根组件的加载态、入站链接队列、关库期间不开新
  /// 工作……）有额度，理由里写明那道门；拿默认值冒充用户设置是 BUG-207 一类，没有额度。
  /// 错误边界也没有额度：接得住「没装载」的 catch-all 一律收窄为 `on Exception`
  /// （`PrefsNotLoadedError` 是 `StateError`，不再被吞，2026-11-30 拍板）。唯一的例外是初始化
  /// 总出口：fushi_core 的 `@failureOutlet`（`AppModel._recordInitFailure`）。catch 子句体只有一句对
  /// 失败出口的调用、`try` 又是终态（返回 `void` / `Future<void>` 的函数体最后一条语句，catch 之后
  /// 直接落到函数结束）时，这个 `try` 按调用方计一处（不按访问计），每个调用方各写一条落屏理由；
  /// 出口的声明不计（不用 `rethrow` 绕开计数）。
  static const String readyCheck = 'ready-check';

  /// 偏好的单一入口：`FushiDatabase` 的偏好读写 API（`getPref` / `getPrefsByPrefix` /
  /// `setPref` 系 / `putPrefRowUnstamped` / `deletePrefs` / `writePrefRowsDirect` /
  /// 变化信号 `watchPref*`）与 `PrefsCore` 的持久层适配都在这一个文件里。
  static const String entry =
      'packages/fushi_core/lib/src/database/database_prefs_media.part.dart';

  static const String _migration = '迁移期（偏好缓存还没装载），按 schema 台阶改表 / 搬行';
  static const String _copyDb = '另开的库文件（不是活连接），完事重启或发快照替换事件';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/migration/migration_importer.dart',
      sql,
      3,
      '迁移导入：drift 连接关闭后用 sqlite3 直写库文件，导入完成后重启',
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      sql,
      12,
      '合并导入：恢复期另开的连接（活连接已关）上与 ATTACH 的源库按行合并，完事重启',
    ),
    Allowance('fushi/lib/src/sync/backup_service.dart', table, 1, _copyDb),
    Allowance('fushi/lib/src/sync/backup_service.dart', sql, 6, _copyDb),
    Allowance(
      'fushi/lib/src/sync/backup_service/restore.part.dart',
      table,
      1,
      _copyDb,
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service/restore.part.dart',
      sql,
      3,
      _copyDb,
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database.dart',
      table,
      2,
      _migration,
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database.dart',
      sql,
      4,
      _migration,
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_check.dart',
      allTables,
      1,
      '库体检后通知全部表已变（只发信号，不读写行）',
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_collection_identity.part.dart',
      allTables,
      1,
      '按表名找合集身份迁移的目标表（只用于 updates 通知集合）',
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_favorite_sentences.part.dart',
      sql,
      2,
      _migration,
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_infra.part.dart',
      allTables,
      3,
      '开库形状对账（F8）：按生成的 schema 补缺表 / 缺列 / 已声明索引，只发 DDL，不读写行',
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_music_identity.part.dart',
      sql,
      2,
      _migration,
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_row_undo.part.dart',
      allTables,
      3,
      '行撤销：偏好表在 _rowUndoExcluded 里，既不记也不写回；外键父表不会是它',
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_row_undo.part.dart',
      table,
      1,
      '只取表名，用来把偏好表排除出行撤销',
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_statistics.part.dart',
      sql,
      2,
      _migration,
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/migrations/v183/i2_state.dart',
      sql,
      2,
      _migration,
    ),
    Allowance(
      'fushi/lib/app_main.dart',
      readyCheck,
      15,
      '主进程根组件的入站事件门：链接 / 快捷方式 / 小组件 / 外部打'
          '开的视频与书 / AnkiMobile 回跳在初始化完成前只入队，回'
          '到前台的补发等初始化，加载态',
    ),
    Allowance(
      'fushi/lib/popup_main.dart',
      readyCheck,
      2,
      '查词弹窗进程的根组件：初始化完成前只画加载态；热复用收到新词时还没初'
          '始化完就不刷新偏好（初始化本身读最新的）',
    ),
    Allowance(
      'fushi/lib/src/ai/agent/ai_agent_assistant_host.dart',
      readyCheck,
      1,
      'AI 助手的操作目录：库关着 / 没初始化完时不给操作',
    ),
    Allowance(
      'fushi/lib/src/ai/mcp/ai_mcp_ui.dart',
      readyCheck,
      1,
      'MCP 服务随时可能被外部调：没初始化完时回「未就绪」',
    ),
    Allowance(
      'fushi/lib/src/lookup/gal_hook_text_overlay_controller.dart',
      readyCheck,
      1,
      'galgame 会话落活动时长：关库（备份恢复 / 数据根迁移）期间'
          '不写库',
    ),
    Allowance(
      'fushi/lib/src/media/audiobook/audiobook_transcribe_tasks_section.dart',
      readyCheck,
      1,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/media/discovery/discovery_download_tasks_section.dart',
      readyCheck,
      1,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/media/download_tasks/manga_download_tasks_section.dart',
      readyCheck,
      1,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/media/music/server/music_servers.dart',
      readyCheck,
      2,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/models/app_model.dart',
      readyCheck,
      11,
      '初始化总出口的唯一调用方 _runInitialisation（三条初始化入口共用的失败边界：所在函数体最后一条语句的 '
          'try、catch-all 体只调失败出口 _recordInitFailure，函数返回 Future<void>）：主进程的失败落到专屏（数据根'
          '不可用 / 降级 / 库太老 / 库坏了）或「初始化失败」屏；:popup 进程与无界面复习写入宿主落 initError（查词弹窗'
          '画初始化失败、转交写入回失败不执行）。含原生库加载失败、初始化途中读了没装载的偏好这类编程错误，'
          '_isInitialised 保持 false，不拿默认值往下跑（1 处）；'
          'AppModel 自己的装载 / 关库流程：初始化幂等与串行（重复调 initialise* 直接返回、复习写入'
          '转交等初始化完成、第二块屏控制器初始化完再起）、dispose 只释放已装载的仓库（装载前退出也要释放）；库的生命周期门'
          '（换库窗口不开新的库工作、词典传输在库关着时不取连接）；存储只读判据（StorageReadonlyAuthority）的「初始化完成」'
          '一项：只读态从初始化完成起生效，初始化期间的开库 / 迁移 / 整理照常写（1 处）',
    ),
    Allowance(
      'fushi/lib/src/models/app_updates_host.dart',
      readyCheck,
      1,
      '库的生命周期门：系统通知点击落点在库关着时（换库窗口）不取连接',
    ),
    Allowance(
      'fushi/lib/src/models/audiobook_session_host.dart',
      readyCheck,
      1,
      '库的生命周期门：后台听书学习统计写入方的 database 闭包在库关着时（换库窗口）给 null，'
          '会话按「不记统计」降级、不取连接（随有声书会话域从 app_model 搬来）',
    ),
    Allowance(
      'fushi/lib/src/models/music_host.dart',
      readyCheck,
      9,
      '库的生命周期门：音乐会话 / 歌词 / 刮削 / 响度 / MV 匹配 / 插件收藏等绑库服务的 database 闭包'
          '在库关着时（换库窗口）给 null、启动断点续播不开新的库工作（随音乐域从 app_model 搬来）',
    ),
    Allowance(
      'fushi/lib/src/ops/op_routes.dart',
      readyCheck,
      1,
      '控制通道：没初始化完回 409',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/download_location_section.dart',
      readyCheck,
      1,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/home_page.dart',
      readyCheck,
      1,
      '关库那一帧首页不画（根组件随即换成迁移 / 恢复遮罩）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/music/music_album_page.dart',
      readyCheck,
      4,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/music/music_disc_actions.dart',
      readyCheck,
      1,
      '专辑菜单打开后可能开始关库，执行前复核连接生命周期',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/music/music_library_page.dart',
      readyCheck,
      7,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/music/music_local_playlist_actions.dart',
      readyCheck,
      1,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/music/music_local_playlist_page.dart',
      readyCheck,
      1,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/music/music_plugin_actions.dart',
      readyCheck,
      5,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/music/music_server_pages.dart',
      readyCheck,
      2,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/music/music_track_list.dart',
      readyCheck,
      3,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/srs/srs_history_page.dart',
      readyCheck,
      1,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/torrent_settings_section.dart',
      readyCheck,
      1,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/platform/home_widgets/apple_widgets_host.dart',
      readyCheck,
      1,
      'Apple 小组件回调宿主：初始化完成后才起',
    ),
    Allowance(
      'fushi/lib/src/platform/home_widgets/home_widget_live_activities.dart',
      readyCheck,
      1,
      '实时活动宿主：库关着时不取绑库的转录队列',
    ),
    Allowance(
      'fushi/lib/src/second_screen/companion/companion_main_services.dart',
      readyCheck,
      1,
      '伴屏服务：初始化完成后才起',
    ),
    Allowance(
      'fushi/lib/src/second_screen/panel/companion/companion_lookup_tab.dart',
      readyCheck,
      1,
      '副屏进程的查词页：初始化完成前显示占位',
    ),
    Allowance(
      'fushi/lib/src/second_screen/panel/companion_panel_app.dart',
      readyCheck,
      2,
      '副屏进程根组件：外观装载前只画底色；主进程改了偏好通知时还没初始化完'
          '就不重载',
    ),
    Allowance(
      'fushi/lib/src/second_screen/panel/game_stream_panel_app.dart',
      readyCheck,
      1,
      '游戏串流副屏根组件：初始化完成前用兜底外观、词典等',
    ),
    Allowance(
      'fushi/lib/src/srs/srs_app_runtime.dart',
      readyCheck,
      2,
      '复习后台同步：库关着（备份恢复 / 数据根迁移 / 退出）时不开新一轮、不联网',
    ),
    Allowance(
      'fushi/lib/src/srs/srs_gen4_migration_controller.dart',
      readyCheck,
      1,
      'SRS 第四代迁移：库关着时不跑',
    ),
    Allowance(
      'fushi/lib/src/srs/srs_retained_copy.dart',
      readyCheck,
      1,
      '保留副本命令：主库关着时没有库目录',
    ),
    Allowance(
      'fushi/lib/src/startup/root_app_view.dart',
      readyCheck,
      1,
      '根组件画不画正常界面（rootShowsAppShell）',
    ),
    Allowance(
      'fushi/lib/src/sync/sync_host_assembly.dart',
      readyCheck,
      1,
      '库的生命周期门：互联共享音乐库的 database 闭包在换库窗口给 null（对端请求不取已关的连接）',
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>[
      'fushi/lib/',
      'packages/fushi_core/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_server/lib/',
      'packages/fushi_server/bin/',
      'packages/fushi_audio/lib/',
    ],
    kinds: <String>{table, sql, allTables, seedRows, readyCheck},
    allowances: exemptions,
    uncounted: <String, List<String>>{
      table: <String>[entry],
      sql: <String>[entry],
    },
  );
}
