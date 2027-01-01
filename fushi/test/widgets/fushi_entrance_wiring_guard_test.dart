import 'dart:io';

import 'package:test/test.dart';

/// 2026-10 动效重做的接入面守卫：PR #1905 只给书架散书网格接了错峰进场，
/// 用户实测「视频那块手感还是之前那样、设置页也要做」（2026-10-04）。这里钉住
/// 视频库（墙格 / 全部视频网格 / 首页横滚行）与设置（分类列表 / 详情分组）都在
/// [FushiEntranceScope] 下用 [FushiStaggeredEntrance] 包卡，防止重构时静默丢掉。
void main() {
  String read(String path) => File(path).readAsStringSync();

  test('视频库三种卡片容器都接入错峰进场，切分区重开窗口', () {
    final String src = read(
      'lib/src/pages/implementations/home_video_page.dart',
    );
    expect(src, contains('FushiEntranceScope('));
    expect(
      src,
      contains('replayKey: (widget.section, firstPaintPending)'),
      reason:
          '三个分区共用一个 State，切分区必须重开进场窗口；首屏骨架换成真墙'
          '也要重开（BUG-3235），否则映射晚于窗口到达时真卡没有进场',
    );
    // PR #2922（桌面直拖重排）起格子先包 [LibraryReorderCell]（经
    // `_videoDragReorderCell`）再进场：进场包装仍在最外层，重排单元在其内。
    // 折掉换行/缩进后比对，免得 dart format 的换行位置成为守卫的隐形前提。
    final String flat = src.replaceAll(RegExp(r'\s+'), ' ');
    for (final String orientation in <String>['portrait', 'landscape']) {
      expect(
        flat,
        contains(
          'FushiStaggeredEntrance( index: index, '
          'child: _videoDragReorderCell( dragReorderKeys, index, '
          'cells[index].build(VideoCardOrientation.$orientation, null), ), ),',
        ),
        reason: '$orientation 网格格子应包在 FushiStaggeredEntrance 里',
      );
    }
    // PR #3397：库页布局为拼贴 / 规整色块时墙改走 [SliverFushiCoverBlocks]，
    // 逐格错峰进场由该组件统一包（同一个 FushiEntranceScope 窗口）。
    expect(
      flat,
      contains(
        'SliverFushiCoverBlocks( layout: layout, itemCount: cells.length,',
      ),
      reason: '色块布局的墙必须走 SliverFushiCoverBlocks（自带逐格进场）',
    );
    expect(
      read(
        'lib/src/utils/components/fushi_cover_block_layout.dart',
      ).replaceAll(RegExp(r'\s+'), ' '),
      contains('FushiStaggeredEntrance(index: index, child: child)'),
      reason: 'SliverFushiCoverBlocks 的每格必须包 FushiStaggeredEntrance',
    );
    // 横滚行版式本体 [_buildHorizontalRowFrame]（真实行与首屏骨架行共用）。
    expect(src, contains('child: itemBuilder(i)'));
    expect(
      RegExp(r'FushiStaggeredEntrance\(').allMatches(src).length,
      greaterThanOrEqualTo(3),
    );
  });

  test('设置分类列表与详情分组都接入错峰进场', () {
    final String src = read('lib/src/settings/material_settings_renderer.dart');
    expect(
      RegExp(r'FushiEntranceScope\(').allMatches(src).length,
      greaterThanOrEqualTo(3),
      reason: '分类列表 / shrinkWrap 详情 / 自滚动详情三处各一个窗口',
    );
    expect(
      RegExp(r'FushiStaggeredEntrance\(').allMatches(src).length,
      greaterThanOrEqualTo(2),
    );
  });

  // 2026-10-04 用户追加「所有功能全部都要做」：其余库页 / 浏览页网格同样接入。
  // 每个文件都要同时有窗口（scope）与逐项包装，缺 scope 时窗口常开、懒加载
  // 滚出的每一格都会淡入（拖影）。
  test('其余库页与浏览页网格都在进场窗口内错峰进场', () {
    for (final String path in <String>[
      'lib/src/pages/implementations/games_library_page.dart',
      'lib/src/pages/implementations/game_stream_library_page.dart',
      'lib/src/pages/implementations/history_reader_page.dart',
      'lib/src/pages/implementations/media_server/media_server_grid_view.dart',
      // 2026-10 媒体服务器整块重做：服务器列表 / 详情集列表同样接入（首页经共享
      // 横滚行接入，见下面单独一条）。
      'lib/src/pages/implementations/media_server/media_server_server_list_view.dart',
      'lib/src/pages/implementations/media_server/media_server_detail_view.dart',
      // 书库 Audiobookshelf 标签页：封面网格 + 「继续收听」行与条目 / 播客单集详情。
      'lib/src/pages/implementations/audiobookshelf/audiobookshelf_library_view.dart',
      'lib/src/pages/implementations/audiobookshelf/audiobookshelf_item_page.dart',
      'lib/src/media/online/online_source_browse_page.dart',
      'lib/src/media/manga/discovery/manga_discovery_page.dart',
      'lib/src/media/manga/interconnect/interconnect_manga_browse_page.dart',
      'lib/src/pages/implementations/kavita/kavita_browse_page.dart',
      'lib/src/pages/implementations/kavita/kavita_books_view.dart',
      'lib/src/pages/implementations/kavita/kavita_book_series_page.dart',
      'lib/src/media/manga/online/mokuro_moe_catalog_view.dart',
      // 2026-10 漫画阅读器重做：「全部页面」缩略图网格。
      'lib/src/media/manga/reader/manga_reader_page_grid.dart',
      // 合集详情（视频剧集列表 / 书与游戏成员网格）与首页仪表盘分区 + 横滚行。
      'lib/src/pages/implementations/media_collection_detail_page.dart',
      'lib/src/pages/implementations/media_collection_grid_detail_page.dart',
      'lib/src/pages/implementations/home_dashboard_page.dart',
      // 2026-10 查词模块重做：查词页历史 / 最近搜索与词典管理列表。
      'lib/src/pages/implementations/home_dictionary_page.dart',
      'lib/src/pages/implementations/dictionary_dialog_page.dart',
      // 2026-10 字体库重做：样张卡网格 / 列表（含拖拽重排两种形态）。
      'lib/src/pages/implementations/custom_fonts_page.dart',
      // 2026-10-09 排行榜精简：总字数卡 / 筛选 / 榜单行与大西瓜的球。
      'lib/src/pages/implementations/leaderboard/leaderboard_tab.dart',
      'lib/src/pages/implementations/leaderboard/leaderboard_watermelon_page.dart',
      // 2026-10-12 手机字幕遥控器 M3E 重做：字幕列表 / 收藏列表 / 整页脚手架。
      'lib/src/pages/implementations/video_remote/video_remote_transcript_view.dart',
      'lib/src/pages/implementations/video_remote/video_remote_favorites_view.dart',
      'lib/src/pages/implementations/video_remote/video_remote_scaffold.dart',
      // 2026-10-14 复习模块（Fushi 内置 SRS）：牌组列表 / 浏览 / 编辑 / 牌组设置 /
      // 同步冲突 / 复习完成页。
      'lib/src/pages/implementations/srs/srs_deck_list_page.dart',
      'lib/src/pages/implementations/srs/srs_browse_page.dart',
      // 2026-11-04 卡片浏览器重设计：检查器（编辑 / 历史页签）、表格 / 出处视图。
      'lib/src/pages/implementations/srs/srs_browse_inspector.dart',
      'lib/src/pages/implementations/srs/srs_browse_views.dart',
      // 表单类页面（笔记编辑 / 更改笔记类型 / 笔记类型编辑…）共用的分栏正文
      // SrsAdaptiveSections：窗口与逐项包装都在这里，页面经它接入（见下一条）。
      'lib/src/pages/implementations/srs/srs_ui.dart',
      'lib/src/pages/implementations/srs/srs_conflicts_page.dart',
      'lib/src/pages/implementations/srs/srs_review_page.dart',
      // 2026-10-19 视频日语字幕管线：生成面板（单集 / 整季）与专名表编辑页。
      'lib/src/media/video/subtitle/video_subtitle_generate_sheet.dart',
      'lib/src/media/video/subtitle/video_subtitle_glossary_page.dart',
      'lib/src/media/video/subtitle/remote_video_subtitle_sheet.dart',
      // 2026-10-25 条目长按 / 右键菜单重设计：抽屉宫格 / 双栏分组列表 / 右键菜单行。
      'lib/src/pages/implementations/media_item_dialog_page.dart',
      // 2026-10-27 用户 BT 站设置区：站点卡列表。
      'lib/src/pages/implementations/bt_site_settings_section.dart',
      // 2026-10-27 发现作品详情页「获取途径」面板：渠道组 / 组内命中。
      'lib/src/pages/implementations/discovery/video_work_acquisition_section.dart',
      // 2026-10-31 AI 助手多会话：会话列表（整页侧栏 / 弹出列表共用）。
      'lib/src/pages/implementations/ai_agent_sessions.dart',
    ]) {
      final String src = read(path);
      expect(src, contains('FushiEntranceScope('), reason: path);
      expect(
        src.contains('FushiStaggeredEntrance(') ||
            src.contains('fushiStaggeredItemBuilder('),
        isTrue,
        reason: path,
      );
    }
  });

  test('媒体服务器首页经共享横滚行错峰进场', () {
    const String root = 'lib/src/pages/implementations/media_server';
    final String home = read('$root/media_server_home_view.dart');
    expect(home, contains('FushiEntranceScope('));
    expect(home, contains('MediaServerRow('));
    final String shared = read('$root/media_server_widgets.dart');
    final int row = shared.indexOf('class MediaServerRow ');
    expect(row, isNonNegative);
    expect(
      'FushiStaggeredEntrance('.allMatches(
        shared.substring(row, shared.indexOf('\nclass ', row)),
      ),
      hasLength(greaterThanOrEqualTo(2)),
      reason: '行标题与行内每张卡都要逐项错峰',
    );
  });

  test('视频发现页的海报经共享海报排 / 网格错峰进场', () {
    // 页面给进场窗口，逐项包装在共享的 DiscoveryPosterRow / DiscoveryPosterGrid 里。
    const String root = 'lib/src/pages/implementations';
    final String page = read('$root/video_discovery_page.dart');
    expect(page, contains('FushiEntranceScope('));
    expect(page, contains('DiscoveryPosterRow('));
    expect(page, contains('DiscoveryPosterGrid('));
    final String shared = read('$root/discovery/discovery_poster_card.dart');
    expect(
      'FushiStaggeredEntrance('.allMatches(shared),
      hasLength(greaterThanOrEqualTo(2)),
      reason: '海报排与海报网格都要逐项错峰',
    );
  });

  test('书、漫画与在线作品详情页经共享版式接入错峰进场', () {
    // 逐项包装都在 BookDetailLayout 与各区块里；页面给进场窗口、用这套版式。
    for (final String path in <String>[
      'lib/src/pages/implementations/book_detail_page.dart',
      'lib/src/media/manga/library/manga_series_page.dart',
      'lib/src/media/novel/online/lnreader_novel_detail_page.dart',
      'lib/src/media/video/online/anime_source_detail_page.dart',
    ]) {
      final String src = read(path);
      expect(src, contains('FushiEntranceScope('), reason: path);
      expect(src, contains('BookDetailLayout('), reason: path);
    }
    for (final String path in <String>[
      'lib/src/media/detail/book_detail_layout.dart',
      'lib/src/media/detail/book_detail_sections.dart',
      'lib/src/media/detail/work_detail_sections.dart',
    ]) {
      expect(read(path), contains('FushiStaggeredEntrance('), reason: path);
    }
  });

  test('复习表单页（笔记编辑 / 牌组设置）经共享分栏正文接入错峰进场', () {
    // 页面本身不再直接持有 scope：正文交给 SrsAdaptiveSections（上一条钉住它
    // 同时有窗口与逐项包装）。改回自己画列表时必须自己接入。
    for (final String path in <String>[
      'lib/src/pages/implementations/srs/srs_note_editor_page.dart',
      'lib/src/pages/implementations/srs/srs_deck_settings_page.dart',
    ]) {
      final String src = read(path);
      expect(
        src.contains('SrsAdaptiveSections(') ||
            src.contains('FushiEntranceScope('),
        isTrue,
        reason: path,
      );
    }
  });
}
