import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 统一合集 Phase 6 守卫：锁死「Jellyfin 式统一合集」架构的四条不变量（源码守卫）。
///
/// 书籍 + 视频共用 MediaCollections/MediaCollectionItems 引用表；播放列表 = 合集（本地多
/// 集导入即拆成独立 VideoBooks 行 + 一个 playlist 合集）。撤任一接线即转红，防日后回退到
/// 旧 Series 系统或 playlistJson 整本模型。
void main() {
  final File mergeEngine = File(
    'lib/src/sync/backup_merge/backup_merge_engine.dart',
  );
  final File importDialog = File(
    'lib/src/media/video/video_import_dialog.dart',
  );
  final File homeVideo = File(
    'lib/src/pages/implementations/home_video_page.dart',
  );
  final File historyPage = File(
    'lib/src/pages/implementations/reader_fushi_history_page.dart',
  );

  late String mergeSrc;
  late String importSrc;
  late String homeSrc;
  late String historySrc;

  setUpAll(() {
    for (final File f in <File>[
      mergeEngine,
      importDialog,
      homeVideo,
      historyPage,
    ]) {
      expect(f.existsSync(), isTrue, reason: '缺失 ${f.path}');
    }
    mergeSrc = mergeEngine.readAsStringSync();
    importSrc = importDialog.readAsStringSync();
    homeSrc = homeVideo.readAsStringSync();
    historySrc = historyPage.readAsStringSync();
  });

  // （原「v38 先拆播放列表再迁 series」的迁移顺序守卫已随最低 schema 门槛 v75
  // 删除：v38 台阶本身不在了，低于门槛的库直接拒绝打开。）

  test('备份合并携带 media_collections（Phase 5a：合集随备份存活）', () {
    String bodyOf(String signature) {
      final int start = mergeSrc.indexOf(signature);
      expect(start, isNonNegative, reason: '找不到 $signature');
      final int end = mergeSrc.indexOf('\n  }', start);
      expect(end, isNonNegative);
      return mergeSrc.substring(start, end);
    }

    // merge() = 主库事务（_mergeMainDatabase）。复习数据（新代 srs4.db，另一个文件）不在这里并，由调用方在主库
    // 事务提交之后另走 mergeSrsIntoLocal（复习换代 G11-4）。
    expect(
      bodyOf('Future<void> merge() async {').contains('_mergeMainDatabase('),
      isTrue,
      reason: 'merge() 必须执行主库合并 _mergeMainDatabase()',
    );
    expect(
      bodyOf(
        'Future<void> _mergeMainDatabase(',
      ).contains('await _applyKernelKinds('),
      isTrue,
      reason: '主库合并必须落地清单类种类（合集在其中），否则备份恢复后分组全丢',
    );
    // 合集与在线同步走同一个内核（架构重构 B7）：按自然键（名 + 类型）对齐的清单「只并集」
    // 合并，经同一个应用器落地——不按自增 id 直搬、不另写 SQL（结构保证：引擎只拿门面
    // BackupMergeTarget，写不到合集表；fushi_lints 规则 fushi_backup_merge_database_handle
    // 守引擎里没有数据库句柄、只 import 白名单点名的库）。成员按复合主键去重由
    // test/sync/backup_merge_kernel_test.dart 的对拍用例钉住，pinned 取或（一侧 pinned、
    // 另一侧没有的同一成员，两个方向）由同文件的「pinned 取或经应用器落地」钉住。
    expect(
      bodyOf(
        'Future<void> _applyKernelKinds(',
      ).contains('await _applyCollections('),
      isTrue,
      reason: '清单类种类里必须落地合集',
    );
    final String collections = bodyOf('Future<void> _applyCollections(');
    expect(
      collections.contains('CollectionSyncEngine.mergeUnionOnly(') &&
          collections.contains('await _target.applyCollectionChanges('),
      isTrue,
      reason: '合集必须经同步内核的只并集合并与应用器落地',
    );
  });

  test('视频播放列表导入走 admitSplitPlaylist（拆集），不再写整本 playlistJson', () {
    expect(
      importSrc.contains('admitSplitPlaylist('),
      isTrue,
      reason: '播放列表导入必须拆成独立行 + 合集（单一真相源 admitSplitPlaylist）',
    );
    // 导入对话框绝不再往 VideoBooks 写 playlistJson 整本列（拆集后该列恒 NULL）。
    expect(
      importSrc.contains('playlistJson: Value'),
      isFalse,
      reason: '拆集模型下导入不得再写 playlistJson 整本列',
    );
  });

  test('库/书架主网格用 groupByCollections 折叠（合集是展示真相源）', () {
    expect(
      homeSrc.contains('groupByCollections'),
      isTrue,
      reason: '视频库主网格必须按合集折叠',
    );
    expect(
      historySrc.contains('groupByCollections'),
      isTrue,
      reason: '书架主网格必须按合集折叠',
    );
    // 折叠归属来自主合集映射（最小 collectionId），不再靠 seriesId。视频页经
    // loadVideoLibraryMembership（getPrimaryCollectionMembershipOfKind，BUG-5595）。
    expect(homeSrc.contains('loadVideoLibraryMembership('), isTrue);
    expect(historySrc.contains('getPrimaryCollectionIdByEntry'), isTrue);
  });

  test(
    '合集渲染形态：书架合集格子（SeriesShelfCard）+ 视频封面卡（用户拍板 2026-07-22 / 2026-10-13）',
    () {
      // 书架：合集折成网格里的一个叠层格子（2026-10-13 用户拍板移除「整行展开」横排
      // 行，反馈 #TgkCgTGy81）；视频侧用户拍板封面卡形态（「一进去就是封面，跟小说
      // 那种一样」）：合集渲染成封面卡混入媒体库墙。互退即转红。
      expect(
        historySrc.contains('_buildShelfCollectionCard'),
        isTrue,
        reason: '书架合集必须渲染成网格里的一个格子',
      );
      expect(
        historySrc.contains('CollectionShelfRow'),
        isFalse,
        reason: '书架不得回退到全宽横排行（整行展开已移除；横排行只剩游戏库用）',
      );
      expect(
        homeSrc.contains('_buildCollectionCoverCard'),
        isTrue,
        reason: '视频库合集必须渲染成封面卡（一合集一封面）',
      );
      expect(
        homeSrc.contains('CollectionShelfRow('),
        isFalse,
        reason: '视频库不得回退到全宽横排行（用户拍板封面卡）',
      );
      // 点某集从该集进播放器（带剧集面板/连播）的能力经详情页保留。
      expect(
        homeSrc.contains('playlistCollectionId: collection.id'),
        isTrue,
        reason: '视频合集详情页开集必须带 playlistCollectionId 直接换集',
      );
    },
  );

  test('视频首页形态：首屏主卡 + 横滚行 + 分区化媒体库墙（TODO-2486 → 2026-10 重设计）', () {
    // TODO-2486 用户拍板设计稿（2026-08-01）：hero →「继续观看」/「最近添加」横滚行
    // → 分区化媒体库墙。hero 轮播已随 #792 dashboard 化删除（2026-10-04）。
    // 2026-10 首页重设计：继续观看第一项提成首屏主卡，「下一集」并入继续观看；
    // 行卡统一 2:3 竖封面。2026-10-28 用户选定方案 F：首屏换成
    // VideoContinueSpotlight（剧照主卡 + 16:9 小卡），它就是全部的继续观看，
    // 下面不再另起「继续观看」行。撤任一接线即转红。
    // 2026-10-31 起首屏换成各库页共用的 FushiContinueSpotlight（剧照 / 竖海报
    // 按封面方向选主卡皮）。
    expect(
      homeSrc.contains('FushiContinueSpotlight('),
      isTrue,
      reason: '首屏继续观看区（主卡 + 封面行）',
    );
    final String spotlightSrc = File(
      'lib/src/utils/components/fushi_continue_hero.dart',
    ).readAsStringSync();
    expect(
      spotlightSrc.contains('HorizontalDragScrollable('),
      isTrue,
      reason: '首屏小卡横滑区也要能鼠标横拖（用户实报「好像不能横向拖动」）',
    );
    expect(
      homeSrc.contains('_buildNextEpisodeRow'),
      isFalse,
      reason: '「下一集」行已并入继续观看（每部作品只出现一次），不得长回独立行',
    );
    expect(
      homeSrc.contains('videoHomePosterCardWidth('),
      isTrue,
      reason: '首页行卡统一 2:3 竖封面，卡宽走 videoHomePosterCardWidth',
    );
    // 刮削展示映射收在 [VideoLibraryScrapeMaps]（整表与增量刷新共用）。
    expect(
      homeSrc.contains('VideoLibraryScrapeMaps.load(') &&
          homeSrc.contains('_collectionScrapeMetaById') &&
          File(
            'lib/src/media/video/video_library_scrape_maps.dart',
          ).readAsStringSync().contains('getAllCollectionScrapeMeta'),
      isTrue,
      reason: '视频首页必须消费合集刮削资料（作品名 / 年份筛选）',
    );
    expect(
      homeSrc.contains('_buildContinueRow'),
      isFalse,
      reason: '继续观看全在首屏，不得再长回一行（用户「这不就重复了吗」）',
    );
    expect(
      homeSrc.contains('_buildRecentlyAddedRow'),
      isTrue,
      reason: '必须有「最近添加」横滚行',
    );
    // 横滚行放开鼠标拖拽（桌面默认 dragDevices 不含鼠标）。
    expect(
      homeSrc.contains('HorizontalDragScrollable('),
      isTrue,
      reason: '横滚行必须包 HorizontalDragScrollable（桌面鼠标拖拽）',
    );
    // BUG-1536：横滚行**不得**再包滚轮投轴桥——它会把整页纵向滚动吃掉（用户
    // 实报「不然会把上下滚动行为抢走」）。Shift + 滚轮的横滚由 Flutter 内建
    // 翻轴提供，不需要自有代码；行为守卫见
    // test/pages/collection_relations_section_test.dart。
    expect(
      homeSrc.contains('WheelToHorizontalScroll('),
      isFalse,
      reason:
          '视频首页横滚行不得包 WheelToHorizontalScroll（会抢走整页纵滚，'
          'BUG-1536）；Shift+滚轮横滚由 Flutter 内建提供',
    );
    // 系列墙：行高固定、宽随封面朝向的流式换行（Wrap）。全部视频则固定为
    // 16:9 等宽网格，避免横竖卡混排在宽屏留下大洞（BUG-1989）。
    expect(
      homeSrc.contains('_buildVideoWallSliver'),
      isTrue,
      reason: '系列墙必须保留 _buildVideoWallSliver（Wrap 流式混排）',
    );
    // 「CoverOrientationBuilder 探测卡片朝向」一条已删（2026-10 重设计）：它在
    // 本页唯一的调用方是横滚行卡；系列墙早已恒竖卡、全部视频恒 16:9，行卡改为
    // 统一竖封面后本页不再探测朝向，旧断言只会逼着留一处无意义的探测。
    expect(
      homeSrc.contains('_buildAllVideoGridSliver'),
      isTrue,
      reason: '全部视频必须走独立的 16:9 等宽网格',
    );
    expect(
      homeSrc.contains('SliverGrid.builder('),
      isTrue,
      reason: '全部视频必须用 SliverGrid 等分整行，不能回退到左对齐 Wrap',
    );
    // 年份 / 看完状态筛选（本地即筛，纯函数测试同源）。
    expect(
      homeSrc.contains('VideoYearFilter'),
      isTrue,
      reason: '筛选条必须有年份下拉（airDate 派生，未知桶不消失）',
    );
    expect(
      homeSrc.contains('LibraryFilterChoiceSection<VideoWatchStatusFilter>('),
      isTrue,
      reason: '筛选条必须有看完状态下拉（completedAt/lastPositionMs 三档）',
    );
    // 判定归筛选控制器（#5556）：本地与远端两条都要过看完状态，页面两处都要接上。
    for (final String call in <String>[
      '_filters.matchesLocal(',
      '_filters.matchesRemote(',
    ]) {
      expect(homeSrc.contains(call), isTrue, reason: '库页必须经控制器筛条目：$call');
    }
    final String filterSrc = File(
      'lib/src/media/video/video_library_filter_controller.dart',
    ).readAsStringSync();
    expect(
      'matchesVideoWatchStatus('.allMatches(filterSrc).length,
      2,
      reason: '本地与远端条目都必须按看完状态三档判定',
    );
  });

  test('UI v2：整理排序页已按用户拍板整体砍掉——零残留 + 能力不回退', () {
    // 用户：「编辑排序这个页面整个砍掉，做的太烂了」。整理排序页 + 入口按钮全删；
    // 恢复任一残留即转红。
    expect(
      File(
        'lib/src/pages/implementations/shelf_reorder_page.dart',
      ).existsSync(),
      isFalse,
      reason: '整理排序页必须保持删除',
    );
    // 共享 2D 拖拽网格当年随整理页删除（零消费者）；现书籍合集详情页重新需要它做
    // 网格内拖排（有消费者），且新实现消缩放（浮层渲染在组件自身 Stack、指针
    // globalToLocal 消祖先 Transform.scale，非 SDK/pub 的 Overlay 平移代理，BUG-778）。
    // 断言按新现实：文件必须存在、含 globalToLocal（消缩放核心），且详情页真在用。
    final File reorderGrid = File(
      'lib/src/utils/components/fushi_reorderable_grid.dart',
    );
    expect(
      reorderGrid.existsSync(),
      isTrue,
      reason: '书籍合集详情页网格拖排依赖消缩放 2D 组件 FushiReorderableGrid',
    );
    expect(
      reorderGrid.readAsStringSync().contains('globalToLocal'),
      isTrue,
      reason: '消缩放核心：所有指针坐标必经根 Stack 的 globalToLocal 转本地（消祖先缩放）',
    );
    final String gridPageSrc = File(
      'lib/src/pages/implementations/media_collection_grid_detail_page.dart',
    ).readAsStringSync();
    expect(
      gridPageSrc.contains('FushiReorderableGrid'),
      isTrue,
      reason: '书籍合集详情页必须用消缩放 2D 拖排网格（不得裸用 SDK/pub Reorderable 网格）',
    );
    for (final String banned in <String>[
      'ReorderableListView.builder(',
      'ReorderableListView(',
      'ReorderableGridView',
      'ReorderableDelayedDragStartListener(',
      'ReorderableDragStartListener(',
    ]) {
      expect(
        gridPageSrc.contains(banned),
        isFalse,
        reason: 'SDK/pub Reorderable 在 UI 缩放下拖动漂移（BUG-778），详情页不得回潮（$banned）',
      );
    }
    for (final String banned in <String>['ShelfReorderPage', 'onOrganize:']) {
      expect(
        homeSrc.contains(banned),
        isFalse,
        reason: '视频库不得残留整理页接线（$banned）',
      );
      expect(
        historySrc.contains(banned),
        isFalse,
        reason: '书架不得残留整理页接线（$banned）',
      );
    }
    // series 死模型同样不得回潮。
    expect(historySrc.contains('updateSeriesSortOrder'), isFalse);
    expect(historySrc.contains('getAllSeries'), isFalse);
    expect(historySrc.contains('groupAndSortShelfEntries'), isFalse);
    // 能力不回退：合集成员移出改走详情页（书=网格详情页，视频=剧集详情页）。
    final String gridDetailSrc = File(
      'lib/src/pages/implementations/media_collection_grid_detail_page.dart',
    ).readAsStringSync();
    final String videoDetailSrc = File(
      'lib/src/pages/implementations/media_collection_detail_page.dart',
    ).readAsStringSync();
    expect(
      gridDetailSrc.contains('removeFromCollection'),
      isTrue,
      reason: '书籍合集详情页必须保留成员移出',
    );
    expect(
      videoDetailSrc.contains('removeFromCollection'),
      isTrue,
      reason: '视频合集详情页必须提供逐集移出（整理页删除后的唯一入口）',
    );
  });

  test('每集独立视频各自有封面：后台补齐 + playlist 详情页渲染每集缩略图', () {
    // 拆集/迁移拆出的非首集 cover_path 为空 → 入库后增强队列的封面 handler 逐集抽帧补齐
    // （app 与服务端各自的 worker 都消费它，不挂页面）。
    final String enrichmentSrc = File(
      '../packages/fushi_engine/lib/media/library_enrichment/video_cover_enrichment.dart',
    ).readAsStringSync();
    expect(
      enrichmentSrc.contains("v.cover_path IS NULL OR v.cover_path = ''"),
      isTrue,
      reason: '必须后台给缺封面的各集抽帧补封面（每集独立视频应各有封面）',
    );
    expect(
      enrichmentSrc.contains('extractVideoCover('),
      isTrue,
      reason: '补封面走单视频抽帧 extractVideoCover（非整本 playlist 封面）',
    );
    // playlist 合集详情页每集渲染各自封面缩略图（对齐 Jellyfin 剧集列表）。
    final File detail = File(
      'lib/src/pages/implementations/media_collection_detail_page.dart',
    );
    expect(detail.existsSync(), isTrue);
    final String detailSrc = detail.readAsStringSync();
    // 集缩略图的视觉住在共享布局 `collectionEpisodeThumb`（本地系列 + 媒体服务器
    // 详情页同一套）；页面只负责把**该集自己**的封面喂进去。
    expect(
      containsCodeLine(detailSrc, 'collectionEpisodeThumb('),
      isTrue,
      reason: 'playlist 详情页剧集行必须带每集封面缩略图',
    );
    // 锚点锁的是**契约**（缩略图取该集自己的 coverPath、无封面退占位），不是某种
    // 具体渲染写法。旧判据 `contains('Image.file')` 把实现写法当契约：BUG-1299 把
    // `_episodeThumb` 从裸 `Image.file(...) + BoxFit.cover` 改成
    // `resolveMediaCoverImage(...)` + `PortraitCoverImage(landscapeSlot: true)`
    // 后（语义等价、仍是文件背书的 ImageProvider），锚点凭空消失、守卫误报红。
    // 锚只到方法名：TODO-2491 集卡改版给 _episodeThumb 加了可选宽高参数，签名
    // 被 dart format 折行，带参数的单行锚会凭空失配（同上「写法当契约」教训）。
    // BUG-1704 把成员抽象成 CollectionEpisodeSlot（本地行 + 只在对端的集同槽），
    // 封面解析随之从 _episodeThumb 内联挪进 _episodeCover。契约一点没变——缩略图
    // 仍必须取**该集自己**的封面；锚点跟着契约多走一层间接，判据本身不放宽。
    // 视觉搬进共享布局后，「按该集自身解析封面」的契约锁在页面的调用点：喂给
    // collectionEpisodeThumb 的 provider 必须来自 _episodeCover(该集)。
    // 拍板 GLMHiavo0y：_episodeCover 是该集的候选序首张（手动封面 > 该集剧照 >
    // 该集截图），三者都只取这一集自己的图；dart format 会把调用折行，按空白容忍匹配。
    expect(
      RegExp(
        r'collectionEpisodeThumb\(\s*context,\s*_episodeCover\(',
      ).hasMatch(maskComments(detailSrc)),
      isTrue,
      reason: '缩略图必须按该集自身解析封面（_episodeCover），不得直接吃合集封面',
    );
    final String layoutSrc = File(
      'lib/src/media/collections/collection_detail_layout.dart',
    ).readAsStringSync();
    final String thumbBody = methodBody(
      layoutSrc,
      'Widget collectionEpisodeThumb(',
    );
    expect(
      containsCodeLine(thumbBody, 'collectionEpisodeThumbPlaceholder('),
      isTrue,
      reason: '无封面 / 读取失败必须退占位图，不得留空或抛',
    );
    final String candidatesBody = methodBody(
      detailSrc,
      'List<ImageProvider> _episodeThumbCandidates(',
    );
    expect(
      containsCodeLine(candidatesBody, '_episodeOwnCover(slot)'),
      isTrue,
      reason: '集缩略图候选必须含该集自己的封面（_episodeOwnCover）',
    );
    final String coverBody = methodBody(
      detailSrc,
      'ImageProvider? _episodeOwnCover(',
    );
    expect(
      containsCodeLine(coverBody, 'slot.coverPath'),
      isTrue,
      reason:
          '每集封面必须取该集自身的 coverPath（每集独立视频各有封面），'
          '不得回退成整个合集共用一张封面',
    );
  });

  test('排序交互重设计：死权重零读取 + 排序菜单 + 成员序单一真相源 + 详情页就地排序', () {
    // 层次 A：旧手动权重（ShelfEntries.sortOrder / MediaCollections.sortOrder）
    // 已废弃（用户拍板，spec 2026-07-12）——两库页不得再读；卡片间序只能由
    // 排序模式（compareShelfSortKeys）推导。恢复任一读取点即转红。
    for (final String banned in <String>[
      'getAllShelfEntries',
      '_videoOrder',
      '_shelfOrder',
      'itemSortOrder',
      'groupSortOrder',
    ]) {
      expect(
        homeSrc.contains(banned),
        isFalse,
        reason: '视频库不得再读已废弃的手动权重（$banned）',
      );
      expect(
        historySrc.contains(banned),
        isFalse,
        reason: '书架不得再读已废弃的手动权重（$banned）',
      );
    }
    for (final String required in <String>[
      'compareShelfSortKeys',
      'onSortModeChanged',
      // 层次 C：组内序读 MediaCollectionItems.sortIndex（与详情页/播放器
      // getCollectionItems 同源，一处落盘三处同序）。
      'memberSortIndex',
    ]) {
      expect(
        homeSrc.contains(required),
        isTrue,
        reason: '视频库必须接线排序模式/成员序真相源（$required）',
      );
      expect(
        historySrc.contains(required),
        isTrue,
        reason: '书架必须接线排序模式/成员序真相源（$required）',
      );
    }
    // 层次 B：视频详情页拖拽精修 + 两详情页一键排序，均写穿 reorderCollectionItems。
    final String videoDetailSrc = File(
      'lib/src/pages/implementations/media_collection_detail_page.dart',
    ).readAsStringSync();
    final String gridDetailSrc = File(
      'lib/src/pages/implementations/media_collection_grid_detail_page.dart',
    ).readAsStringSync();
    // BUG-778：SDK ReorderableListView 的拖拽代理不认祖先 Transform.scale
    // （界面大小缩放下拖动漂移），详情页拖拽必须用自实现的
    // FushiReorderableColumn（本地坐标消缩放）；裸 SDK 组件回潮即转红。
    expect(
      videoDetailSrc.contains('FushiReorderableColumn'),
      isTrue,
      reason: '视频合集详情页必须支持拖拽排集（消缩放组件，手动排序的唯一形态）',
    );
    // 盯真实使用 token（注释里提及组件名做解释是允许的）。
    for (final String banned in <String>[
      'ReorderableListView.builder(',
      'ReorderableListView(',
      'ReorderableDelayedDragStartListener(',
      'ReorderableDragStartListener(',
    ]) {
      expect(
        videoDetailSrc.contains(banned),
        isFalse,
        reason: 'SDK Reorderable 组件在 UI 缩放下拖动漂移（BUG-778），不得回潮（$banned）',
      );
    }
    expect(
      videoDetailSrc.contains('reorderCollectionItems'),
      isTrue,
      reason: '视频详情页排序必须写穿 sortIndex（层次 C 真相源）',
    );
    expect(
      gridDetailSrc.contains('reorderCollectionItems'),
      isTrue,
      reason: '书籍合集详情页一键排序必须写穿 sortIndex',
    );
  });

  test('去碎片方案A（已拍板）：合集区集中+散卡单一展示区，交错组装不回潮', () {
    // 旧保序交错的 flushLoose 分段组装每个合集行都切碎散卡区（一两本书占
    // 一行，用户实报）；分区后散卡恒渲染成一个连续展示区（书架=网格，视频=
    // TODO-2486 混排墙，合集卡在前散卡在后）。恢复交错即转红。
    expect(
      homeSrc.contains('flushLoose'),
      isFalse,
      reason: '视频库不得回到交错分段组装（散卡必须单一展示区）',
    );
    expect(
      historySrc.contains('flushLoose'),
      isFalse,
      reason: '书架不得回到交错分段组装（散卡必须单一网格）',
    );
  });

  test('多端库联合视图（spec §2.1/§2.4）：远端占位卡混排主网格 + 撤独立远端分区零残留', () {
    final String remotePartSrc = File(
      'lib/src/pages/implementations/reader_history/remote.part.dart',
    ).readAsStringSync();

    // ① 撤独立远端分区：两页主文件与远端 part 都不得再有 _buildRemoteBookSection /
    // _buildRemoteVideoSection（方法定义 + 调用点全删），亦不得残留仅服务于旧分区
    // 的 RemoteVideoSectionHeader widget。恢复任一即转红（回退到独立远端分区）。
    for (final String banned in <String>[
      '_buildRemoteBookSection',
      '_buildRemoteVideoSection',
      'RemoteVideoSectionHeader',
    ]) {
      expect(
        historySrc.contains(banned),
        isFalse,
        reason: '书架不得残留独立远端分区接线（$banned）',
      );
      expect(
        remotePartSrc.contains(banned),
        isFalse,
        reason: '书架远端 part 不得残留独立远端分区（$banned）',
      );
      expect(
        homeSrc.contains(banned),
        isFalse,
        reason: '视频库不得残留独立远端分区接线（$banned）',
      );
    }

    // ② 占位卡混排进主网格：远端卡渲染入口从主散卡路径调用（书=_ShelfBookSlot.remote
    // → _buildRemoteBookCard；视频=_VideoSlot union 混入 _groupVideos → _buildRemoteVideoCard），
    // 且带「☁ 未下载」（2026-10-25 起在封面下的副行，不再压封面角标）。
    expect(
      historySrc.contains('slot.remote'),
      isTrue,
      reason: '书架散卡槽须承载远端占位（_ShelfBookSlot.remote）',
    );
    expect(remotePartSrc.contains('_buildRemoteBookCard'), isTrue);
    expect(
      remotePartSrc.contains('_cloud_badge_') &&
          remotePartSrc.contains('icon: FushiIcons.cloud,') &&
          remotePartSrc.contains('shelf_card_meta_not_downloaded'),
      isTrue,
      reason: '远端书占位卡必须标出「☁ 未下载」',
    );
    // 断言的是「同一次分组调用同时吃本地与远端两路」，不是某一串写法：形参名与
    // 换行都可能随重构变（曾写死 `_groupVideos(books, remoteVideos` 整串，一次
    // 改名 + dart format 换行就假红）。守的是 union 折叠这件事本身。
    final int groupCallAt = homeSrc.indexOf('_groupVideos(');
    expect(
      groupCallAt,
      greaterThanOrEqualTo(0),
      reason: '视频库必须有 _groupVideos 调用（union 折叠入口）',
    );
    final String groupCallArgs = homeSrc.substring(
      groupCallAt,
      (groupCallAt + 240).clamp(0, homeSrc.length),
    );
    expect(
      groupCallArgs.contains('books'),
      isTrue,
      reason: '_groupVideos 必须吃本地视频',
    );
    expect(
      RegExp(r'[Rr]emoteVideos').hasMatch(groupCallArgs),
      isTrue,
      reason: '远端视频占位须混入 _groupVideos（union 折叠 + 排序模式统一排序）',
    );
    expect(homeSrc.contains('_buildRemoteVideoCard'), isTrue);
    expect(
      homeSrc.contains('remote_video_cloud_badge'),
      isTrue,
      reason: '远端视频占位卡必须带云角标 ☁',
    );

    // ③ 「显示远端条目」开关 + 离线语义门控：两页混排前都读 showRemoteEntries；
    // 远端目录拉取失败（failed）门控占位卡不出现（离线=只剩本地）。
    expect(
      historySrc.contains('showRemoteEntries'),
      isTrue,
      reason: '书架混排远端占位前须读「显示远端条目」开关',
    );
    expect(
      homeSrc.contains('showRemoteEntries'),
      isTrue,
      reason: '视频库混排远端占位前须读「显示远端条目」开关',
    );
    expect(
      homeSrc.contains('state.failed'),
      isTrue,
      reason: '视频库须按远端拉取失败门控（离线不显示远端占位）',
    );
  });

  test('BUG-777：书架 recency 读 reader_positions.updatedAt，假名次不回潮', () {
    final String sourceSrc = File(
      'lib/src/media/sources/reader_fushi_source.dart',
    ).readAsStringSync();
    // 唯一 recency 真相源（批量 DAO + provider）。
    expect(
      sourceSrc.contains('bookLastReadAtProvider'),
      isTrue,
      reason: 'recency 必须有唯一真相源 provider',
    );
    // 第 3 批起漫画章状态进了专用表，recency 合并（reader_positions.updated_at 与
    // manga_chapter_states 的 viewed_at / read_at 取大，BUG-5332）下沉成库里一条聚合
    // 查询 getBookLastReadAt，provider 只调它一次。
    expect(
      sourceSrc.contains('load: db.getBookLastReadAt,'),
      isTrue,
      reason: 'recency 映射必须一次批量查询 reader_positions',
    );
    final String dbSrc = File(
      '../packages/fushi_core/lib/src/database/database_content_misc.part.dart',
    ).readAsStringSync();
    final String recencyBody = methodBody(
      dbSrc,
      'Future<Map<String, int>> getBookLastReadAt()',
    );
    expect(
      recencyBody.contains(
        'SELECT book_uid, updated_at AS at FROM reader_positions',
      ),
      isTrue,
      reason: 'recency 必须读 reader_positions.updated_at（BUG-777）',
    );
    expect(
      recencyBody.contains('FROM manga_chapter_states'),
      isTrue,
      reason: '只标记已读的漫画章也算最近阅读（BUG-5332）',
    );
    // 关书与书列表同点失效，否则 hero/「最近阅读」陈旧到重启。方法体终点锚定
    // 下一个 override（`\n  }` 会先撞上参数表的 `}) async {`，不能用）。
    final int exitFn = sourceSrc.indexOf('Future<void> onSourceExit(');
    expect(exitFn, isNonNegative);
    final int exitEnd = sourceSrc.indexOf('onSearchBarTap', exitFn);
    expect(exitEnd, isNonNegative);
    final String exitBody = sourceSrc.substring(exitFn, exitEnd);
    expect(
      exitBody.contains('ref.invalidate(bookLastReadAtProvider)'),
      isTrue,
      reason: '关书必须同点失效 recency 映射（BUG-777 刷新语义）',
    );
    // 书架页「最近阅读」排序读同一 recency 映射、没读过退 importedAt；provider
    // 下标假名次（实为导入序）不得回潮。（v49：继续阅读 hero/概览热力图已从书架页
    // 移到新首页 HomeDashboardPage，此处只守卫书架页仍在用的「最近阅读」排序语义。）
    // v82/v83：recency 表键 = 书稳定 uid，页面身份 bookKey 经 _epubUidByKey 换算
    // 一跳再查；没读过仍退 importedAt。退回裸 bookKey 直查（丢换算）即红。
    // BUG-2904：hero 与排序都必须走同一个换算 helper；hero 曾拿裸 bookKey 直查
    // uid 键表恒查空、退化成「最近导入」——任何 `_lastReadAtByBookKey[` 直接下标
    // 访问都算回潮。
    expect(
      RegExp(
        r'lastReadAtForBookKey\(\s*_lastReadAtByBookKey,\s*_epubUidByKey,',
      ).allMatches(historySrc).length,
      greaterThanOrEqualTo(2),
      reason:
          '「最近阅读」排序与继续阅读 hero 都按 uid 键查'
          '（bookKey 经换算表一跳），没读过按导入时间融入',
    );
    expect(
      historySrc.contains('_lastReadAtByBookKey['),
      isFalse,
      reason: 'recency 表键是 uid，裸下标访问会绕过 bookKey→uid 换算（BUG-2904）',
    );
    expect(
      historySrc.contains('payload.seq'),
      isFalse,
      reason: '列表下标假名次已删（provider 序 = importedAt 倒序，不是访问序）',
    );
  });

  test('多端库联合视图 §2.2/§2.6：云视频占位必经 CloudRemoteVideoClient（不自造清单解析）', () {
    // 云后端分支必须经 CloudRemoteVideoClient（唯一清单解析入口）而非在页面里自己
    // ensureNamespace/读 videos.json/构造 RemoteVideoManifest——把解析散进页面即转红。
    expect(
      homeSrc.contains('CloudRemoteVideoClient'),
      isTrue,
      reason: '云视频目录/下载必须经 CloudRemoteVideoClient',
    );
    // 来源规则（互联 / 云盘回退 + Jellyfin 混入，反馈 k5Ey2AglAf）收在共享解析器里，
    // 视频库页与「同一作品」卡片的远端海报共用；页面只经 resolveRemoteVideoSources
    // 取来源。
    expect(
      homeSrc.contains('resolveRemoteVideoSources('),
      isTrue,
      reason: '页面经共享解析器取远端视频来源（链顺序只写一处）',
    );
    final String resolverSrc = File(
      'lib/src/media/video/remote_video_source_resolver.dart',
    ).readAsStringSync();
    expect(
      resolverSrc.contains('resolveSyncBackend(') &&
          resolverSrc.contains('CloudRemoteVideoClient(backend:'),
      isTrue,
      reason: '云后端分支：resolveSyncBackend 产物包进 CloudRemoteVideoClient',
    );
    // TODO-2119：清单→RemoteVideoInfo 的适配已从页面搬进 CloudRemoteVideoClient
    // （原 `_cloudManifestToRemoteVideoInfo`）。页面现在只认 RemoteVideoSource 契约，
    // 连 RemoteVideoManifestEntry 这个类型都不该出现——给 RemoteVideoInfo 加字段时
    // 不必再回来改页面，漏改导致「云侧该字段永远为空」的坑就此消失。
    expect(
      homeSrc.contains('_cloudManifestToRemoteVideoInfo'),
      isFalse,
      reason: '清单→DTO 适配必须在 CloudRemoteVideoClient 里，不得回流页面',
    );
    expect(
      homeSrc.contains('RemoteVideoManifestEntry'),
      isFalse,
      reason: '页面不得再感知清单条目类型（收敛到 CloudRemoteVideoClient）',
    );
    // 页面不得自造清单解析（RemoteVideoManifest.fromJson 只应在 client 里）。
    expect(
      homeSrc.contains('RemoteVideoManifest.fromJson'),
      isFalse,
      reason: '页面不得自己解析 videos.json 清单（收敛到 CloudRemoteVideoClient）',
    );
    expect(
      homeSrc.contains('kSyncVideosManifestName'),
      isFalse,
      reason: '页面不得直接触碰清单资产名（收敛到 CloudRemoteVideoClient）',
    );
    // 下载统一走 RemoteVideoSource.downloadRemoteVideo：云盘实现内部委托给
    // getRemoteVideo 拉整文件（无 Range 续传），互联走 host live 引擎。页面不再按
    // 后端类型分派下载路径。
    expect(
      homeSrc.contains('source.downloadRemoteVideo('),
      isTrue,
      reason: '远端下载必须经 RemoteVideoSource.downloadRemoteVideo 统一入口',
    );
    expect(
      homeSrc.contains('_registerDownloadedCloudVideo'),
      isTrue,
      reason: '云视频下载后必须建 VideoBooks 行（勿双重导入）',
    );
    // 两个互斥 nullable client 字段已收成一个 source（TODO-2119）：能力差异由类型
    // 系统表达（source is RemoteVideoClient），不再靠「哪个字段非空」判后端。
    expect(
      homeSrc.contains('CloudRemoteVideoClient? _cloudRemoteVideoClient;'),
      isFalse,
      reason: '不得恢复「互联 client + 云 client」两个互斥字段（TODO-2119 回归）',
    );
    // 远端来源可以多个并存（反馈 k5Ey2AglAf）：来源列表是单一真相字段，每条远端视频
    // 的归属只经 _remoteSourceOf 查（不得退回「页面当前只有一个来源」的单值字段）。
    expect(
      homeSrc.contains('List<RemoteVideoSource> _remoteVideoSources'),
      isTrue,
      reason: '当前远端视频来源必须是单一真相字段（来源列表）',
    );
    expect(
      homeSrc.contains('RemoteVideoSource? _remoteSourceOf(String id)'),
      isTrue,
      reason: '远端视频按条目找回自己的来源',
    );
    expect(
      homeSrc.contains('RemoteVideoSource? _remoteVideoSource;'),
      isFalse,
      reason: '不得退回单一来源字段（三选一会让开了 Jellyfin 混排的云盘视频消失）',
    );
  });

  test('多端库联合视图 §2.3 任务10：远端占位的合集归属在目录加载时原子收养，渲染只读本地裁决', () {
    // PR #1456（BUG-2524）：不再在渲染期按 (name, type) 解析本地合集 id、解析不到就
    // 散卡降级——那条路线让在线漫画与下载入库的占位各造一份身份。现在两页在目录
    // 加载时经 RemoteCollectionAdoptionService 把 DTO 的主合集归属写进本地合集表
    // （DAO 在事务里裁决墓碑 / 自然键 / 排序），渲染只读 _primaryCollectionByEntry。
    // 退回渲染期解析（撤收养、或重新出现 _resolveLocalCollectionId）即转红。
    expect(
      homeSrc.contains('adoption.adoptVideo(video)'),
      isTrue,
      reason: '视频远端占位的合集归属须在目录加载时持久化收养',
    );
    // 书架的远端清单加载在 reader_history/remote.part.dart（主体的 part）。
    final String historyRemoteSrc = File(
      'lib/src/pages/implementations/reader_history/remote.part.dart',
    ).readAsStringSync();
    expect(
      historyRemoteSrc.contains('adoption.adoptBooks('),
      isTrue,
      reason: '书远端占位的合集归属须在目录加载时持久化收养（整份清单一次）',
    );
    for (final String src in <String>[homeSrc, historySrc]) {
      expect(
        src.contains('_resolveLocalCollectionId('),
        isFalse,
        reason: '渲染期按 (name, type) 解析本地合集 id 的路线已废，归属只认 DAO 裁决',
      );
    }
    // 视频侧用 _VideoSlot union 把远端占位与本地成员折进同一合集行。
    expect(
      homeSrc.contains('_VideoSlot'),
      isTrue,
      reason: '视频远端占位须经 _VideoSlot union 折进合集行',
    );
    // 书侧远端占位给真实 mediaType（epub），不再用私有 remote-book 伪类型（否则永不折叠）。
    expect(
      historySrc.contains("mediaType: 'remote-book'"),
      isFalse,
      reason: '远端书占位须给真实 mediaType（epub）才能与本地成员共键折叠',
    );
  });

  test('BUG-790：视频合集卡集数 = 全部成员数（本地+远端占位同源），全云端合集不再显示「0 集」', () {
    // 根因：旧口径 localCount = group.items.where(local != null).length 只数本地成员，
    // 全为远端剧集的合集明明可见却显示「0 集」，与眼前所见割裂（用户实报）。
    // 封面卡形态下同一口径：集数角标必须喂 group.items.length（memberCount），
    // 回退到「只数本地」即转红。
    // 卡片本体在 Inner 里（外层只包作品角标），集数口径要查本体。
    final int cardFn = homeSrc.indexOf(
      'Widget _buildCollectionCoverCardInner(',
    );
    expect(cardFn, isNonNegative, reason: '缺 _buildCollectionCoverCardInner');
    final int cardEnd = homeSrc.indexOf('\n  /// ', cardFn + 1);
    final String cardSrc = homeSrc.substring(
      cardFn,
      cardEnd < 0 ? homeSrc.length : cardEnd,
    );

    // ① 集数不得再用「只数本地成员」的过滤式。
    expect(
      cardSrc.contains('.where((it) => it.payload.local != null).length'),
      isFalse,
      reason: 'BUG-790：不得再用「只数本地」过滤统计合集集数（localCount）',
    );
    expect(
      RegExp(r'_buildPlaylistBadge\(\s*\w*[Ll]ocal').hasMatch(cardSrc),
      isFalse,
      reason: 'BUG-790：集数角标不得喂 localCount，须与成员总数同源',
    );

    // ② 集数角标必须喂 group.items.length 派生的 memberCount。
    expect(
      cardSrc.contains('final int memberCount = group.items.length;'),
      isTrue,
      reason: 'BUG-790：memberCount 必须 = group.items.length（本地+远端占位同源）',
    );
    // 2026-10-25 材质定版后封面上没有集数角标了：成员数进副行（「继续看 第n集
    // · N 集」/「已看完 x/N」，N = [_collectionProgress] 的 group.items.length）
    // 与进度条分母（memberCount）。
    expect(
      cardSrc.contains('progress.completed / memberCount'),
      isTrue,
      reason: 'BUG-790：合集进度分母必须是 memberCount（本地 + 远端占位）',
    );
    // 签名换行由 dart format 决定（返回类型长短会让参数单行 / 折行），只认
    // 「_collectionProgress(」后紧跟 CollectionGroup 参数的那一处定义。
    final int progressFn =
        RegExp(
          r'\s_collectionProgress\(\s*CollectionGroup',
        ).firstMatch(homeSrc)?.start ??
        -1;
    expect(progressFn, isNonNegative);
    expect(
      homeSrc
          .substring(progressFn, progressFn + 400)
          .contains('final int total = group.items.length;'),
      isTrue,
      reason: 'BUG-790：副行里的集数必须 = group.items.length',
    );
  });
}
