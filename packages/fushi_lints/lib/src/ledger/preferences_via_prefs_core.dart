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
  static const String readyCheck = 'ready-check';

  /// 创建函数派生出「没就绪就抛」的 riverpod provider 变量缺 `@throwsUntilLoaded`（创建
  /// 函数由 `ref.watch` / `read` 在 riverpod 里执行，调用图看不到）：调用方接住它的 `try`
  /// 就认不出来。没有额度。
  static const String unmarkedThrower = 'unmarked-thrower';

  /// 偏好的单一入口：`FushiDatabase` 的偏好读写 API（`getPref` / `getPrefsByPrefix` /
  /// `setPref` 系 / `putPrefStateRow` / `deletePrefStateRows` / `writePrefRowsDirect` /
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
      'fushi/lib/src/sync/backup_merge_engine.dart',
      sql,
      16,
      '合并导入：恢复期另开的连接（活连接已关）上与 ATTACH 的源库按行合并，完事重启',
    ),
    Allowance('fushi/lib/src/sync/backup_service.dart', table, 1, _copyDb),
    Allowance('fushi/lib/src/sync/backup_service.dart', sql, 7, _copyDb),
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
      'packages/fushi_core/lib/src/database/database_music_identity.part.dart',
      sql,
      2,
      _migration,
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_statistics.part.dart',
      sql,
      2,
      _migration,
    ),
    Allowance(
      'fushi/lib/floating_dict_main.dart',
      readyCheck,
      1,
      '悬浮词典 engine 的根组件：初始化完成前只画加载态',
    ),
    Allowance(
      'fushi/lib/main.dart',
      readyCheck,
      17,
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
      'fushi/lib/src/media/downloads/manga_download_tasks_section.dart',
      readyCheck,
      1,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/media/favorites/favorite_batch_mining_runner.dart',
      readyCheck,
      1,
      '通用错误边界：任何未预期失败（含偏好没装载）都折成失败态 / 记日志，不给偏好默认值',
    ),
    Allowance(
      'fushi/lib/src/media/manga/reader/manga_fushi/kavita.part.dart',
      readyCheck,
      1,
      'Kavita 进度同步挂接的错误边界：挂接失败（含读服务器配置）只记日志、不同步',
    ),
    Allowance(
      'fushi/lib/src/media/manga/reader/manga_fushi_page.dart',
      readyCheck,
      1,
      '漫画制卡的错误边界：制卡失败（含读模糊开关）报错提示，不给默认值',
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
      34,
      'AppModel 自己的装载 / 关库流程：初始化幂等与串行、关库收尾、第二块屏控制器等'
          '初始化、dispose 释放（装载前退出也要释放）；初始化路径的错误边界（交出已装载'
          '仓库的断言、镜像登记、一次性迁移失败记 initError / 日志）；库的生命周期门（绑库'
          '服务的 database 闭包换库窗口给 null、换库窗口不开新的库工作、通知落点 / 互联 / '
          '词典传输在库关着时不取连接）；日界写入 / 远程查词的错误边界',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_data_routes.dart',
      readyCheck,
      1,
      '控制通道的下载中心：库关着时没有直链队列可看',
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
      'fushi/lib/src/pages/implementations/migration_page.dart',
      readyCheck,
      1,
      '迁移导出的错误边界：导出失败（含写只读标志）报错，不给默认值',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/music/music_album_page.dart',
      readyCheck,
      6,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/music/music_library_page.dart',
      readyCheck,
      8,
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
      'fushi/lib/src/pages/implementations/music/music_lyrics_page.dart',
      readyCheck,
      1,
      '歌词制卡的错误边界：制卡失败（含读模糊开关）报错提示，不给默认值',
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
      6,
      '库的生命周期门：关库（备份恢复 / 数据根迁移 / 重试初始化 / 退出）开始后仍挂着的页面不'
          '取已关的连接、不出绑库入口（兼作测试 seam 的另登记 BUG-5638）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi/kavita.part.dart',
      readyCheck,
      1,
      'Kavita 进度同步挂接的错误边界：挂接失败（含读服务器配置）只记日志、不同步',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_history/remote.part.dart',
      readyCheck,
      1,
      '远程书架加载的错误边界：加载失败（含读隐藏清单）显示失败态',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_pdf_page.dart',
      readyCheck,
      1,
      'PDF 制卡的错误边界：制卡失败（含读模糊开关）报错提示，不给默认值',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reading_statistics_page.dart',
      readyCheck,
      1,
      '阅读统计加载的错误边界：加载失败显示失败态',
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
      'fushi/lib/src/pages/implementations/web_video_fushi_page.dart',
      readyCheck,
      1,
      '网页视频初始化的错误边界（BUG-2230）：任何失败落进带 AppBar 的失败态并记日志',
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
      5,
      '复习后台同步：库关着（备份恢复 / 数据根迁移 / 退出）时不开新一'
          '轮；冲突提示的错误边界（读忽略清单 / 写偏好失败记日志，不给默认值）',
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
    kinds: <String>{
      table,
      sql,
      allTables,
      seedRows,
      readyCheck,
      unmarkedThrower,
    },
    allowances: exemptions,
    uncounted: <String, List<String>>{
      table: <String>[entry],
      sql: <String>[entry],
    },
  );
}
