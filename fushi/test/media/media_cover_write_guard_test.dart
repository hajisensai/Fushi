// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// 封面落盘收口守卫（审计 §1-A / BUG-1118 根因固化）。
//
// 「同路径覆盖写封面后必须双键驱逐解码缓存」这条不变量此前靠每个落盘点自觉补
// evictLocalCoverCache——BUG-1118 的三处刮削落盘正是漏补的教训。收口后该不变量
// 由 MediaCoverService.applyCoverFile / applyCoverBytes 结构性保证（写盘与驱逐
// 收在同一函数）。本守卫用源码扫描钉死两件事：
//
// ① evict 只许出现在收口链路里（定义处 / 服务 / 书 override 统一写入口）——
//    新代码不得再手写「写盘 + evict」对，只能改走服务；
// ② 出现「封面目的地派生 + 原始写盘调用」的 lib/ 文件必须引用
//    MediaCoverService.applyCover*（即经收口写盘），白名单外不得裸写封面路径。
//
// 豁免（记录在案）：
// - media_cover_service.dart：收口自身。
// - media/video/video_cover_extractor.dart：导入期首写产线（ffmpeg 子进程直写
//   目标路径），Dart 侧无字节可交给收口，见其库注释。
// - lib/src/sync/**：互联层远端封面（remote_cover_image / remote_cover_cache，
//   协议字段 coverUrl 冻结）是网络缓存，本轮不收编（见 MediaCoverService 类注释）。
//
// ③（BUG-1394 补的覆盖洞）**豁免是逐函数的，不是整文件的**。②/① 都是「同一个
//    文件里同时出现派生 + 裸写」才报，于是「派生点与写盘点跨文件」两边都逃：
//    当时的番剧下载导入器（已随旧 JSON 计划系统删除）派生了 videoCoverFileName 目的地但自己不写盘
//    （→ ② 的 rawWrite 不命中直接放行），真正的裸 writeAsBytes 在被整文件豁免的
//    video_cover_extractor.dart 里（→ ② 的白名单直接 continue）。结果是给「导入
//    期首写」开的豁免被三个**覆盖写**调用点（番剧下载重放、流媒体换封面、导入
//    弹窗重取）复用，同路径重下后 UI 命中旧解码缓存 = 显示旧图，守卫全绿。
//    这条把豁免收成「白名单文件里**哪些函数**可以裸写」的显式清单：新增裸写函数
//    或把已收口的函数改回裸写都会红。
//
// ④（TODO-2715 补的结构洞）**②/③ 都只在「白名单文件」内部收紧，跨文件那条路仍然
//    敞着**：任意新文件 A 派生封面目的地、交给任意文件 B 裸写，A 没有 rawWrite、
//    B 没有 destMarker，两边都不命中。静态扫描追不了跨文件的路径变量流，所以改守
//    **入口**：`kCoverPathDerivers` 是封面目的地派生点的封闭注册表，新增派生点直接
//    红，评审时必须回答「它把这个路径交给谁写」。每条登记还带一个可证伪的角色断言
//    （收口本体 / 经服务落盘 / 只派生不落盘），登记与实际不符同样红。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/source_guard.dart';
import '../helpers/scan_scale.dart';

/// 封面目的地派生标记：三岛目录/文件名的唯一派生入口。
final RegExp kCoverDestMarker = RegExp(
  r'videoCoverFileName\(|videoCoversDirectory\(|gameCoversDirectory\(|VideoStorage\.coversDir\(',
);

/// 原始写盘调用（对文件的写/拷/换名）。
final RegExp kRawWrite = RegExp(
  r'writeAsBytes\(|\.copy\(|\.rename\(|openWrite\(',
);

/// 「经收口落盘」的判据：app 的 `MediaCoverService.applyCover*`，或引擎的
/// writer 本体 `writeCoverBytesAtomically` / `copyCoverFileAtomically` /
/// `publishStagedCoverFile`（前者是后者的薄委派；写盘→驱逐的结构在 writer 里，见
/// cover_file_writer.dart；第三个是外部进程 staged 文件的发布口，BUG-2496）。
bool _viaCoverSink(String maskedSrc) =>
    maskedSrc.contains('MediaCoverService.applyCover') ||
    maskedSrc.contains('writeCoverBytesAtomically(') ||
    maskedSrc.contains('copyCoverFileAtomically(') ||
    maskedSrc.contains('publishStagedCoverFile(');

/// 一个「封面目的地派生点」文件在收口体系里的角色（TODO-2715 ③）。
enum CoverDeriverRole {
  /// 收口本体：`MediaCoverService` 自己，写盘与驱逐在同一函数里。
  sink,

  /// 派生目的地并**自己写**：必须经 `MediaCoverService.applyCover*`。
  writesViaService,

  /// 只派生路径不写盘（读取 / 展示 / 删除 / 交给收口去写）：文件内不得出现裸写。
  derivesPathOnly,

  /// 派生了封面目的地，但文件内的裸写属于**别的资产**（上传的视频本体、字幕
  /// sidecar 等），封面本身仍交给收口或别的文件去写。
  ///
  /// 为什么需要这一档：分类是**逐文件**的（「这个文件里有没有裸写」），而一个文件
  /// 完全可以既派生封面目录、又因为别的职责而搬运非封面文件——`derivesPathOnly` 对
  /// 它是假的，`writesViaService` 也是假的，硬塞进任一档都会把登记变成谎话。
  ///
  /// 这一档**不是**放行：它必须在 [kNonCoverRawWriters] 里逐函数列出允许裸写的函数
  /// 名，多一个少一个都红——与 BUG-1394 给白名单文件收的那份逐函数名单同一套判据。
  rawWritesNonCoverAssets,
}

/// [CoverDeriverRole.rawWritesNonCoverAssets] 各文件里**允许**裸写的函数全名单。
///
/// 语义与 BUG-1394 的 `allowedRawWriters` 一致：新增一个裸写函数、或把这些函数改
/// 去写封面，都会让登记与实际不符而转红。
const Map<String, Set<String>> kNonCoverRawWriters = <String, Set<String>>{
  // B4 拆分后视频域在 videos.part.dart：派生点（importVideo）与裸写点
  // （_moveFileInto，已提为该 part 的顶层 helper）都在这一个文件里。
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart':
      <String>{
        // 上传落地：搬的是视频本体（1 处）与外挂字幕（1 处），都不是封面。
        // 本文件的封面路只派生 coversDir 交给 CoverMetaStore/extractVideoCover。
        '_moveFileInto',
        // 清字幕 / 设默认字幕：把视频同目录的字幕 sidecar 改名成 `.fushi-bak` 备份或改回
        // （BUG-3756 起由 renameSync 改为 async rename，才进入 `.rename(` 判据），不碰封面。
        '_backUpSidecars',
        '_restoreSidecars',
        '_displaceSidecarsFor',
      },
  // 下载管线（#1427 起派生 coversDir 做新集提醒配图的来源准入）：三处裸写分别是
  // torrent metainfo 与两条字幕 sidecar 的落地，都不是封面。
  '../packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart':
      <String>{
        // 手动入队时把 .torrent 的 metainfo 字节落到任务目录。
        'enqueueManual',
        // 旧版暂存字幕搬到片子旁边（copy + rename）。
        '_installLegacyStagedSubtitles',
        // 新字幕 sidecar 的原子安装（临时文件 writeAsBytes + rename）。
        '_installSidecarAtTargetAtomically',
      },
  // 路径派生的定义处（videoCoversDirectory / gameCoversDirectory 在这里）。4w_veZGiQ7
  // 起多了一处裸写：启动期把旧版落在平台 Documents 根的诊断文件（error_log.txt、
  // 崩溃面包屑、activity_*.breadcrumb，按确切文件名白名单筛）rename / copy 进
  // 诊断目录——搬的是日志，不是封面；封面目录在本文件仍只派生不落盘。
  // iOS「文件」App 收件箱起又多一处：vacateLegacyIosDocuments 把旧版放在 Documents 里的
  // 整个书库（nested 的 `<容器>/data` 或 flat 白名单顶层项）整体 rename / 合并搬出
  // Documents——与数据根迁移同性质的整库搬家，不写任何封面字节、不改封面文件名。
  // Android 书库位置锚点起再多一处：writeAndroidLibraryAnchor 在支持目录里原子写
  // （临时文件 + rename）书库位置锚点 JSON，记的是书库根路径，与封面无关。
  'lib/src/storage/app_paths.dart': <String>{
    'migrateLegacyDiagnostics',
    'vacateLegacyIosDocuments',
    'writeAndroidLibraryAnchor',
  },
};

/// **封面目的地派生点的完整注册表**（TODO-2715 ③）。
///
/// 为什么需要它 —— 旧判据的结构性洞：②「派生 + 裸写」要求两者**在同一个文件**才算
/// 违规，于是把派生点和写盘点拆到两个文件，两边都不命中。BUG-1394 已经在**白名单
/// 文件内部**把豁免收成逐函数，但「任意新文件 A 派生目的地、交给任意文件 B 裸写」
/// 这条路径当时仍然是敞开的：A 没有 rawWrite，B 没有 destMarker。
///
/// 静态扫描追不了跨文件的路径变量流，所以这里改守**入口**：能派生封面目的地的文件
/// 是一个封闭集合，新增一个就红，评审时必须回答「它把这个路径交给谁写？」。
/// 每条登记同时是一条可证伪断言（见下面的三条角色断言），不是一句散文。
const Map<String, (CoverDeriverRole, String)>
kCoverPathDerivers = <String, (CoverDeriverRole, String)>{
  'lib/src/media/media_cover_service.dart': (
    CoverDeriverRole.writesViaService,
    'app 收口 API：applyCover* 薄委派到引擎 cover_file_writer（写盘 + 经 '
        'evictImageCacheForFile 钩子驱逐在同一函数里）；本文件自己不再裸写。',
  ),
  '../packages/fushi_engine/lib/foundation/engine_paths.dart': (
    CoverDeriverRole.derivesPathOnly,
    '引擎侧三根目录抽象的定义处（videoCoversDirectory 等），只定义不落盘。',
  ),
  'lib/src/media/video/online/anime_source_library.dart': (
    CoverDeriverRole.writesViaService,
    '在线视频源入库集（2026-09-27 浏览阶段 2b）：封面经扩展取回字节后，作品共用封面 / '
        '合集封面的目的地在这里派生（animeSourceWorkCoverFileName / videoCoverFileName / '
        'VideoStorage.coversDir），落盘一律经 MediaCoverService.applyCoverBytes，'
        '本文件不裸写。',
  ),
  'lib/src/media/video/scraper/cover_scraper_service.dart': (
    CoverDeriverRole.writesViaService,
    '本地 sidecar 封面复制走 applyCoverFile。',
  ),
  'lib/src/media/video/scraper/member_cover_cleanup.dart': (
    CoverDeriverRole.writesViaService,
    '成员封面清理/重取，重取那半走 applyCover*。',
  ),
  'lib/src/media/video/video_cover_meta_loader.dart': (
    CoverDeriverRole.derivesPathOnly,
    '封面来源表整表读取（合集选集页 media_collection_detail_page 与播放器选集面板共用，'
        '原先在合集详情页里的派生挪到这里）：派生 '
        'VideoStorage.coversDir 只为读 CoverMetaStore 判「手动封面排在剧照前」，'
        '不落盘、不把路径交给任何写手。',
  ),
  '../packages/fushi_engine/lib/media/video/library/auto_frame_cover_write.dart':
      (
        CoverDeriverRole.derivesPathOnly,
        '自动封面（抽帧 / 互联 host 下发）写入前后的来源准入：派生 VideoStorage.coversDir 只为'
            '构造 CoverMetaStore 读 / 提交来源标记，不落盘；封面字节由调用方（VideoCoverEnrichment、'
            '库页重新抽封面、互联下载落库）经收口写。',
      ),
  'lib/src/media/video/cover_ui/video_scrape_actions.dart': (
    CoverDeriverRole.derivesPathOnly,
    '运行时依赖组装层只派生 coversDir，并把封面目录注入 CoverMetaStore 与 '
        'CoverScraperService；实际 sidecar 图片由服务经 '
        'MediaCoverService.applyCoverFile 落盘。',
  ),
  '../packages/fushi_engine/lib/media/video/library/video_library_maintenance.dart':
      (
        CoverDeriverRole.derivesPathOnly,
        '库连接级后台维护（H5，从库页与书架读路径搬出）：派生 coversDir 做两件事——'
            '封面路径自愈只把 DB 指针改回当前根下的同名文件；缺封面回填用 '
            'CoverMetaStore 做自动抽帧准入，帧字节由 extractVideoCover 写（它自己按 '
            'writesViaService 登记）。本文件一个字节都不写。',
      ),
  '../packages/fushi_engine/lib/media/video/metadata/video_source_scrape_coordinator.dart':
      (
        CoverDeriverRole.writesViaService,
        '演职员头像落地（Shoko AutoDownloadStaffImages）：派生 <video_covers>/people/ '
            '目的地后经引擎 writeCoverBytesAtomically 收口写盘；作品图片 sidecar 走 '
            'SidecarWriter，本文件自己一个字节都不裸写。',
      ),
  '../packages/fushi_engine/lib/media/video/video_cover_extractor.dart': (
    CoverDeriverRole.writesViaService,
    'ffmpeg 子进程直写目标路径（Dart 侧无字节）；下载路已走 applyCoverBytes。'
        '本文件的裸写边界由下面第 ③ 条逐函数名单钉死。',
  ),
  'lib/src/media/video/web_video_sites.dart': (
    CoverDeriverRole.derivesPathOnly,
    '网页站点集的书（Netflix / YouTube 每集一本）补封面：派生 videoCoverFileName '
        '目的地后交给 downloadVideoCoverToPath（video_cover_extractor）落盘，'
        '本文件自己不写。',
  ),
  'lib/src/sync/online_library_items.dart': (
    CoverDeriverRole.derivesPathOnly,
    '书库在线源条目跨设备同步（mY5VWg1nD-）：对端建来的在线视频条目补封面，派生 '
        'videoCoverFileName 目的地后交给 downloadVideoCoverToPath（video_cover_extractor）'
        '或 backfillStreamVideoThumbnailCover 落盘，本文件自己不写。',
  ),
  'lib/src/media/video/bluray_disc_collection_artwork.dart': (
    CoverDeriverRole.writesViaService,
    '原盘盘面图（扫描 / 下载入库）：派生 <collection_covers>/<id>_disc[_cover].jpg 目的地'
        '（VideoStorage.collectionCoversDir + videoCoverFileName），字节经引擎 '
        'copyCoverFileAtomically 收口写盘（与 MediaCoverService.applyCoverFile 同一个 '
        'writer），本文件不裸写。从 MediaCoverService 挪出是为了不经它连到 AppModel。',
  ),
  'lib/src/media/video/video_import_dialog.dart': (
    CoverDeriverRole.writesViaService,
    '导入弹窗重取封面，字节走 applyCover*。',
  ),
  'lib/src/media/video/media_server/media_server_library.dart': (
    CoverDeriverRole.writesViaService,
    '媒体服务器（Jellyfin / Emby / Plex）作品加入媒体库（PR#2493）：派生 '
        '<video_covers>/media_server_<sha1>.jpg 作品共用封面与合集封面目的地'
        '（VideoStorage.coversDir / collectionCoversDir + videoCoverFileName），'
        '字节经 MediaCoverService.applyCoverBytes、合集副本经 applyCoverFile 落盘，'
        '本文件不裸写。',
  ),
  'lib/src/media/video/iptv_playlist_import.dart': (
    CoverDeriverRole.writesViaService,
    'IPTV 频道台标（tvg-logo）补封面：派生 <video_covers>/<uid> 目的地，字节经引擎 '
        'writeCoverBytesAtomically 收口写盘，本文件自己不裸写。',
  ),
  '../packages/fushi_engine/lib/media/video/stream_video_sync.dart': (
    CoverDeriverRole.derivesPathOnly,
    '互联同步来的流媒体书（拍板台 Z2OhxAjKVv）补 YouTube 缩略图：派生 '
        'videoCoverFileName 目的地后交给 downloadVideoCoverToPath（'
        'video_cover_extractor）收口落盘，本文件自己不写字节。',
  ),
  'lib/src/sync/sync_orchestrator/stream_videos.part.dart': (
    CoverDeriverRole.derivesPathOnly,
    '互联拉下来的流媒体书补封面：只派生 VideoStorage.coversDir 交给 '
        'backfillStreamVideoThumbnailCover（经 downloadVideoCoverToPath 收口落盘），'
        '本文件自己不写字节。',
  ),
  '../packages/fushi_engine/lib/media/video/video_storage.dart': (
    CoverDeriverRole.derivesPathOnly,
    '路径派生的定义处之一，自身不落盘。',
  ),
  'lib/src/mining/galgame_cover_resolver.dart': (
    CoverDeriverRole.writesViaService,
    'galgame 封面解析/落盘，字节走 applyCover*。',
  ),
  'lib/src/storage/app_paths.dart': (
    CoverDeriverRole.rawWritesNonCoverAssets,
    '目录派生的定义处，封面目录只派生不落盘。文件里唯一的裸写是 '
        'migrateLegacyDiagnostics 把旧版诊断文件搬进诊断目录（4w_veZGiQ7）、'
        'vacateLegacyIosDocuments 把旧版 iOS Documents 里的书库整库搬出，'
        'writeAndroidLibraryAnchor 原子写 Android 书库位置锚点，'
        '都与封面无关（逐函数名单见 kNonCoverRawWriters）。',
  ),
  'lib/src/media/video/external_video_ingest.dart': (
    CoverDeriverRole.derivesPathOnly,
    '外部打开视频 / 音乐本地 MV 建行时派生 coversDir 给 CoverMetaStore 做准入，'
        '由 extractVideoCover 落盘；本文件自己一个字节都不写。',
  ),
  // BUG-2569 起 `source_library_scanner.dart` **不再**在此列：扫描入库不碰封面了
  // （不派生 coversDir、不抽帧），封面统一由书架的补齐产线负责。它此前每个文件最坏
  // 两段 30s ffmpeg，串行 + 进程级排他锁 + UI isolate，把导入拖成几十分钟。
  'lib/src/media/video/metadata/video_scrape_cleanup_service.dart': (
    CoverDeriverRole.writesViaService,
    '「清理全部刮削记录」删封面：隔离/删除由本文件自己按 ledger SHA 校验后执行，'
        '删成功后的解码缓存驱逐走 MediaCoverService.applyCoverRemoval——删同样是'
        '「这条路径上的图变了」，不驱逐就会在清理后继续画一张已不存在的封面。',
  ),
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart':
      (
        CoverDeriverRole.rawWritesNonCoverAssets,
        '互联 host 收上传：派生 coversDir 只为 CoverMetaStore 的自动抽帧准入，封面字节'
            '由 extractVideoCover 写。文件里的裸写是 _moveFileInto 搬上传的视频本体与'
            '字幕，与封面无关（逐函数名单见 kNonCoverRawWriters）。',
      ),
  '../packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart':
      (
        CoverDeriverRole.rawWritesNonCoverAssets,
        '订阅新集提醒的配图：派生 coversDir 只为 CoverMetaStore 判「这本书的封面是不是'
            '自动抽帧来的、能不能覆盖」，真正的封面字节由 extractVideoCover 写（它自己'
            '按 writesViaService 登记）。文件里的裸写是 torrent metainfo 与字幕 sidecar，'
            '与封面无关（逐函数名单见 kNonCoverRawWriters）。',
      ),
};

/// [path] 里出现裸写调用的函数名集合（判据与 BUG-1394 的逐函数名单同一套：
/// 先等长掩码注释，再按「缩进 ≤2 的声明行」归属行到函数）。
Set<String> _rawWriteFunctionsIn(String path) {
  final RegExp declaration = RegExp(
    r'^ {0,2}(?:static )?(?:[\w<>?,]+ )+(\w+)\s*[({]',
  );
  final List<String> lines = maskComments(
    File(path).readAsStringSync(),
  ).split('\n');
  final Set<String> found = <String>{};
  String current = '<file-scope>';
  for (final String line in lines) {
    final RegExpMatch? decl = declaration.firstMatch(line);
    if (decl != null) current = decl.group(1)!;
    if (kRawWrite.hasMatch(line)) found.add(current);
  }
  return found;
}

void main() {
  // 封面写盘的两半现在跨两棵树：app `lib/`（收口 API、UI 派生点）与
  // `../packages/fushi_engine/lib`（writer 本体、ffmpeg 抽帧、库服务）。只扫一棵
  // 就会让另一棵上的登记全部「dead」、新裸写点全部漏网。
  final List<Directory> scanRoots = <Directory>[
    Directory('lib'),
    Directory('../packages/fushi_engine/lib'),
  ];

  List<File> dartFiles() => <File>[
    for (final Directory root in scanRoots)
      ...root
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith('.dart')),
  ]..sort((File a, File b) => a.path.compareTo(b.path));

  String norm(String path) => p.split(path).join('/');

  test('扫描规模哨兵：lib/ 与 fushi_engine/lib 确实被枚举到了', () {
    expectScanScale(
      dartFiles().length,
      what: 'lib/ + ../packages/fushi_engine/lib 下的 .dart',
      atLeast: 850,
      measured: 1058,
    );
    expect(
      dartFiles().any(
        (File f) => norm(
          f.path,
        ).endsWith('fushi_engine/lib/media/cover_file_writer.dart'),
      ),
      isTrue,
      reason: '引擎树没被枚举到：写盘本体在那边，漏扫等于守卫真空',
    );
  });

  test('evictLocalCoverCache 只许出现在收口链路（新落盘点必须改走 MediaCoverService）', () {
    // 定义处 + 服务 + 书 override 统一写入口（setOverrideThumbnail* 的历史收口，
    // MediaCoverService.applyBookCoverOverride 薄路由到它）。
    const Set<String> allowed = <String>{
      'lib/src/utils/cover_image.dart',
      'lib/src/media/media_cover_service.dart',
      'lib/src/media/media_source.dart',
      // 引擎 writer 的写后驱逐钩子在这里绑到 evictLocalCoverCache：它就是收口链路
      // 的 Flutter 半边，不是散点手补。
      'lib/src/engine_bindings.dart',
    };
    final List<String> offenders = <String>[];
    for (final File f in dartFiles()) {
      final String path = norm(f.path);
      if (allowed.contains(path)) continue;
      if (f.readAsStringSync().contains('evictLocalCoverCache(')) {
        offenders.add(path);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '这些文件手写了 evictLocalCoverCache——封面「写盘→驱逐」必须走 '
          'MediaCoverService.applyCoverFile/applyCoverBytes 收口，不得再散点手补：\n'
          '${offenders.join('\n')}',
    );
  });

  test('封面目的地派生点是封闭集合（跨文件「派生在 A、裸写在 B」的结构洞，TODO-2715）', () {
    final Map<String, String> actual = <String, String>{};
    for (final File f in dartFiles()) {
      final String path = norm(f.path);
      final String src = maskComments(f.readAsStringSync());
      if (!kCoverDestMarker.hasMatch(src)) continue;
      // 「经收口」= app 的 MediaCoverService.applyCover* 或引擎的 writer 本体
      // （前者只是后者的薄委派；引擎里的调用方没有 MediaCoverService 可用）。
      actual[path] = _viaCoverSink(src)
          ? 'viaService'
          : (kRawWrite.hasMatch(src) ? 'rawWrite' : 'pathOnly');
    }

    final List<String> unregistered = actual.keys
        .where((String p) => !kCoverPathDerivers.containsKey(p))
        .toList(growable: false);
    expect(
      unregistered,
      isEmpty,
      reason:
          '新的封面目的地派生点未登记。派生点是收口体系的入口：'
          '「派生在 A、裸写在 B」正是 BUG-1394 那类漏网形态，而逐文件的'
          '「派生 + 裸写同文件」判据对它零覆盖。请把它加进 kCoverPathDerivers '
          '并写清它把路径交给谁写：\n${unregistered.join('\n')}',
    );

    final List<String> dead = kCoverPathDerivers.keys
        .where((String p) => !actual.containsKey(p))
        .toList(growable: false);
    expect(
      dead,
      isEmpty,
      reason:
          '这些登记项已经不再派生封面目的地——理由与代码脱节的登记等于一张'
          '不会被审的通行证，删掉它：\n${dead.join('\n')}',
    );

    // 角色断言：每条登记都必须是可证伪的，而不是一句散文。
    final List<String> roleViolations = <String>[];
    kCoverPathDerivers.forEach((String path, (CoverDeriverRole, String) entry) {
      final String? state = actual[path];
      if (state == null) return; // 已由 dead 断言报出。
      switch (entry.$1) {
        case CoverDeriverRole.sink:
          if (state != 'rawWrite') {
            roleViolations.add('$path: 登记为收口本体，却不再自己写盘（实际 $state）');
          }
        case CoverDeriverRole.writesViaService:
          if (state != 'viaService') {
            roleViolations.add(
              '$path: 登记为「经 MediaCoverService 落盘」，实际 $state——'
              '要么它改回裸写了，要么它已经不写盘、该改登记为 derivesPathOnly',
            );
          }
        case CoverDeriverRole.derivesPathOnly:
          if (state != 'pathOnly') {
            roleViolations.add(
              '$path: 登记为「只派生路径不落盘」，实际 $state——'
              '它开始写盘了，必须经 MediaCoverService.applyCover*',
            );
          }
        case CoverDeriverRole.rawWritesNonCoverAssets:
          if (state != 'rawWrite') {
            roleViolations.add(
              '$path: 登记为「裸写的是非封面资产」，实际 $state——'
              '它已经不裸写了（该改 derivesPathOnly），或改走了收口（改 '
              'writesViaService）',
            );
          }
          // 逐函数名单：这一档的整个正当性建立在「裸写的那几个函数搬的不是封面」
          // 上，所以函数集合必须与登记完全一致，多一个少一个都红。
          final Set<String>? allowed = kNonCoverRawWriters[path];
          if (allowed == null) {
            roleViolations.add(
              '$path: 登记为 rawWritesNonCoverAssets 却没有在 '
              'kNonCoverRawWriters 里列出允许裸写的函数——没有名单的豁免等于'
              '整文件放行',
            );
          } else {
            final Set<String> found = _rawWriteFunctionsIn(path);
            if (found.length != allowed.length || !found.containsAll(allowed)) {
              roleViolations.add(
                '$path: 裸写函数与登记名单不符（实际=$found 登记=$allowed）——'
                '新增的裸写函数如果碰的是封面，必须改走 '
                'MediaCoverService.applyCover*',
              );
            }
          }
      }
    });
    expect(roleViolations, isEmpty, reason: roleViolations.join('\n'));
  });

  test('封面目的地写盘必须经 MediaCoverService.applyCover*（白名单外禁裸写）', () {
    final RegExp destMarker = kCoverDestMarker;
    final RegExp rawWrite = kRawWrite;
    // 注释（行注释 / doc / 块注释）里的提法不算调用：先做共享词法掩码再匹配，
    // 否则「见 VideoStorage.coversDir()」这类文档引用会误报。TODO-2477：旧写法是
    // 删除式 `replaceAll(RegExp(r'//.*$'), '')`，块注释与串里的 `//` 两个方向都错。
    const Set<String> allowed = <String>{
      // 收口自身。
      'lib/src/media/media_cover_service.dart',
      // 导入期首写产线（ffmpeg 子进程直写目标路径），见其库注释。缩略图下载路
      // 已收口，本条豁免的实际边界由下面第 ③ 条逐函数钉死（BUG-1394）。
      '../packages/fushi_engine/lib/media/video/video_cover_extractor.dart',
    };
    final List<String> offenders = <String>[];
    for (final File f in dartFiles()) {
      final String path = norm(f.path);
      if (allowed.contains(path)) continue;
      // rawWritesNonCoverAssets 档：这些文件确实派生了封面目的地，但裸写搬的是
      // 别的资产（上传的视频本体、字幕 sidecar、torrent metainfo）。它们的边界不是
      // 在这里整文件放行，而是由 kNonCoverRawWriters 的**逐函数**名单 + 上面的角色
      // 断言（实际裸写函数集合必须与登记完全一致）钉死——新增一个裸写函数就红。
      // 在这里再报一次，只会逼人把文件塞进上面那张没有函数粒度的 allowed，反而更松。
      if (kCoverPathDerivers[path]?.$1 ==
          CoverDeriverRole.rawWritesNonCoverAssets) {
        continue;
      }
      // 互联层远端封面本轮不收编（协议 coverUrl 冻结，W 系列另册处理）。
      if (path.startsWith('lib/src/sync/') ||
          path.startsWith('../packages/fushi_engine/lib/sync/')) {
        continue;
      }
      final String src = maskComments(f.readAsStringSync());
      if (!destMarker.hasMatch(src)) continue;
      if (!rawWrite.hasMatch(src)) continue;
      if (_viaCoverSink(src)) continue;
      offenders.add(path);
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '这些文件推导了封面目的地路径且有原始写盘调用，但没有经 '
          'MediaCoverService.applyCoverFile/applyCoverBytes 收口（BUG-1118 '
          '的「落盘后忘 evict」正是这么回归的）：\n${offenders.join('\n')}',
    );
  });

  test('白名单文件的裸写豁免逐函数登记（跨文件派生+写盘的覆盖洞，BUG-1394）', () {
    // 白名单文件里**允许**裸写封面的函数全名单。空 = 该文件已无裸写。
    // 新增裸写函数、或把已收口的函数改回裸 writeAsBytes，都会让本用例红。
    const Map<String, Set<String>> allowedRawWriters = <String, Set<String>>{
      // app 收口 API 已是薄委派，本文件不该再有任何裸写。
      'lib/src/media/media_cover_service.dart': <String>{},
      // 收口实现本体（.tmp 写 / copy + rename + 驱逐）在引擎 writer 里。
      '../packages/fushi_engine/lib/media/cover_file_writer.dart': <String>{
        'writeCoverBytesAtomically',
        'copyCoverFileAtomically',
        // BUG-2496：ffmpeg 写 staged 文件后由这里校验 + rename 发布 + 驱逐。
        'publishStagedCoverFile',
      },
      // ffmpeg 两条路由子进程写 staged 文件、经 publishStagedCoverFile 发布，
      // Dart 侧无字节；下载路已改走 MediaCoverService.applyCoverBytes，故本文件
      // 不该再有任何裸写。
      '../packages/fushi_engine/lib/media/video/video_cover_extractor.dart':
          <String>{},
    };
    final RegExp rawWrite = RegExp(
      r'writeAsBytes\(|\.copy\(|\.rename\(|openWrite\(',
    );
    // 顶层声明 / 类成员声明的行首标识（`static Future<void> applyCoverBytes({`、
    // `Future<String?> downloadVideoCoverToPath({` 等）：缩进 ≤2 且缩进之后**立刻**
    // 是标识符，取 `(` / `{` 前的最后一个标识符为函数名。缩进阈值把函数体里的
    // `if (...) {` / `} catch (_) {` 这类控制流挡在外面（它们缩进 ≥4，且行首不是
    // 「类型 空格 名字」的形状）。
    final RegExp declaration = RegExp(
      r'^ {0,2}(?:static )?(?:[\w<>?,]+ )+(\w+)\s*[({]',
    );

    allowedRawWriters.forEach((String path, Set<String> allowed) {
      // 先等长掩码再按行切：块注释与串里的 `//` 都掩得掉，且列宽与原文一致，
      // 所以 declaration 正则仍能在掩码行上正确匹配（代码本身原样保留）。
      final List<String> lines = maskComments(
        File(path).readAsStringSync(),
      ).split('\n');
      final Set<String> found = <String>{};
      String current = '<file-scope>';
      for (final String line in lines) {
        final RegExpMatch? decl = declaration.firstMatch(line);
        if (decl != null) current = decl.group(1)!;
        if (rawWrite.hasMatch(line)) {
          found.add(current);
        }
      }
      expect(
        found,
        allowed,
        reason:
            '$path 里的裸写封面函数与登记名单不符。豁免是逐函数的：'
            '「导入期首写」的理由只对 ffmpeg 子进程写盘成立，Dart 侧有字节的路'
            '（被覆盖写场景跨文件复用）必须走 MediaCoverService.applyCoverBytes。\n'
            '实际=$found 登记=$allowed',
      );
    });
  });

  test('收口方法本体存在且包含「写盘→驱逐」结构', () {
    final String service = maskComments(
      File('lib/src/media/media_cover_service.dart').readAsStringSync(),
    );
    expect(service.contains('applyCoverFile'), isTrue);
    expect(service.contains('applyCoverBytes'), isTrue);
    expect(service.contains('copyCoverFileAtomically('), isTrue);
    expect(service.contains('writeCoverBytesAtomically('), isTrue);
    // 写盘→驱逐的结构在引擎 writer：三个入口各自 rename 成功后必须驱逐 dest。
    final String writer = maskComments(
      File(
        '../packages/fushi_engine/lib/media/cover_file_writer.dart',
      ).readAsStringSync(),
    );
    expect(
      RegExp(
        r'await evictImageCacheForFile\(dest\);',
      ).allMatches(writer).length,
      3,
      reason:
          '引擎 writer 的三个入口都必须在 rename 之后驱逐 destPath 的解码缓存'
          '（BUG-1118 的不变量搬进引擎后就住在这里）',
    );
    // BUG-2496：「落盘的必须是完整可解码图片」的判据也只住在这三个入口——字节路查
    // isDecodableImageBytes，文件路（copy / staged 发布）查 isDecodableImageFile；
    // 判据放调用点各写一遍正是当年漏掉 ffmpeg 抽帧 / PDF / SRT 封面三处的形状。
    expect(
      RegExp(r'if \(!isDecodableImageBytes\(bytes\)\)').hasMatch(writer),
      isTrue,
      reason: 'writeCoverBytesAtomically 必须先拒收非图片/截断字节',
    );
    expect(
      RegExp(r'if \(!await isDecodableImageFile\(source\)\)').hasMatch(writer),
      isTrue,
      reason: 'copyCoverFileAtomically 必须先校验源文件是完整图片',
    );
    expect(
      RegExp(r'if \(!await isDecodableImageFile\(staged\)\)').hasMatch(writer),
      isTrue,
      reason: 'publishStagedCoverFile 必须先校验 staged 文件是完整图片',
    );
    // 钩子在 app 侧必须绑到双键 evict（不是整表 clear——那是删除路的锁释放提示）。
    final String bindings = maskComments(
      File('lib/src/engine_bindings.dart').readAsStringSync(),
    );
    expect(
      RegExp(
        r'evictImageCacheForFile:\s*const HostProvided<EngineImageCacheHook>\(\s*'
        r'_evictImageCacheForFile\b',
      ).hasMatch(bindings),
      isTrue,
    );
    expect(
      RegExp(
        r'_evictImageCacheForFile\(File file\) =>\s*evictLocalCoverCache\(file\.path\);',
      ).hasMatch(bindings),
      isTrue,
      reason: 'app 的写后驱逐钩子必须是 evictLocalCoverCache 的双键 evict',
    );
  });
}
