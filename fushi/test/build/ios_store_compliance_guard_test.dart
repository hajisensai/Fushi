// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/store_compliance.dart';

import '../helpers/workflow_yaml.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// iOS 版按 App Store 审核指南剔除三类能力：内置外部发现源与各库页的发现视图、
/// 在线漫画源宿主（Mihon / mokuro.moe）、下载中心。
///
/// 用户自己填地址的服务器（OPDS / AList / Kavita / Audiobookshelf / 媒体服务器）
/// **不在**这条边界里（2026-10-27 用户拍板，`userConfiguredServersAvailableOn`）：
/// 守卫两头都钉——它们在 iOS 上可用，而内置源 / 扩展宿主 / 下载中心仍然受限。
///
/// 这组守卫钉的是**合规边界不会被悄悄改回来**。它比一般的行为测试更需要存在，
/// 因为这条边界的失效是**静默**的：漏掉任何一处，本地五个平台照样全绿、CI 照样
/// 全绿，代价要等到上架被拒才出现，而被拒的那一处从代码里根本看不出它本该属于
/// 这条边界。所以判据两侧都要断言——Dart 判据一侧（下面第一组），以及每个消费点
/// 确实问了那个判据（后面几组，源码扫描）。
///
/// iOS 原生侧单独一组：已移除的 Aidoku 的 iOS 宿主曾是**内嵌 Rust 静态库**（WASM
/// 解释器），光把 Dart 工厂关掉、二进制里仍然带着它，是最容易在审核里翻车的那种
/// 残留；Aidoku 现已从本仓整体移除，那组守卫钉住它不会被加回来。
void main() {
  String read(String relativeToFushi) {
    final File file = File(relativeToFushi);
    expect(
      file.existsSync(),
      isTrue,
      reason: 'expected file at ${file.absolute.path}',
    );
    return file.readAsStringSync();
  }

  group('合规判据本身', () {
    test('三类受限能力在 iOS 上一律缺席，其余平台一律存在', () {
      for (final StoreRestrictedCapability capability
          in StoreRestrictedCapability.values) {
        expect(
          capability.availableOn(isIOS: true),
          isFalse,
          reason: '${capability.name} 在 iOS 上必须不存在。',
        );
        expect(
          capability.availableOn(isIOS: false),
          isTrue,
          reason:
              '${capability.name} 只对 iOS 关闭，'
              '其余平台不走商店分发，不受这条边界约束。',
        );
      }
    });

    test('用户自配服务器在 iOS 上保留，且不是一类受限能力', () {
      expect(userConfiguredServersAvailableOn(isIOS: true), isTrue);
      expect(userConfiguredServersAvailableOn(isIOS: false), isTrue);
      expect(
        compactCode(read('lib/src/models/store_compliance.dart')),
        contains(
          'booluserConfiguredServersAvailableOn({requiredboolisIOS})=>true;',
        ),
        reason: '判据只写在 store_compliance.dart 这一处。',
      );
    });

    test('复习历史捐赠 iOS 不加，判据只写在 store_compliance.dart 一处', () {
      expect(srsDonationAvailableOn(isIOS: true), isFalse);
      expect(srsDonationAvailableOn(isIOS: false), isTrue);
      expect(
        compactCode(read('lib/src/models/store_compliance.dart')),
        contains('boolsrsDonationAvailableOn({requiredboolisIOS})=>!isIOS;'),
      );
      // 消费端只问判据，不自己判平台。
      for (final FileSystemEntity e in Directory(
        'lib/src/srs/donation',
      ).listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        expect(
          maskComments(e.readAsStringSync()),
          isNot(contains('isIOS')),
          reason: '${e.path} 不得自己判 iOS，问 srsDonationAvailable。',
        );
      }
    });

    test('内置源 / 扩展宿主 / 下载中心在 iOS 上仍然受限（放开用户服务器时不变）', () {
      // 逐个点名，而不是只靠上面「遍历全部枚举值」：有人把某个值从枚举里删掉、
      // 改成恒 true 的独立判据（照用户服务器那样「放开」）时，遍历测试照样绿。
      for (final StoreRestrictedCapability capability
          in <StoreRestrictedCapability>[
            StoreRestrictedCapability.externalDiscovery,
            StoreRestrictedCapability.onlineMangaSource,
            StoreRestrictedCapability.onlineVideoSource,
            StoreRestrictedCapability.onlineNovelSource,
            StoreRestrictedCapability.onlineMusicSource,
            StoreRestrictedCapability.trackingPlugins,
            StoreRestrictedCapability.downloads,
          ]) {
        expect(
          capability.availableOn(isIOS: true),
          isFalse,
          reason: '${capability.name} 必须在 iOS 上继续缺席。',
        );
      }
    });

    test('下载中心在 iOS 上不是一个可用模块', () {
      expect(
        ModuleId.browse.availableOn(
          isWindows: false,
          isDesktop: false,
          isIOS: true,
          isAndroid: false,
        ),
        isFalse,
      );
      expect(
        ModuleId.browse.availableOn(
          isWindows: false,
          isDesktop: false,
          isIOS: false,
          isAndroid: true,
        ),
        isTrue,
        reason:
            'Android 同为移动端，但不受商店限制——判据必须认 iOS 本身，'
            '不能退化成「非桌面」。',
      );
    });

    test('iOS 与 Android 的模块集合只差下载中心', () {
      for (final ModuleId module in ModuleId.values) {
        if (module == ModuleId.browse) continue;
        expect(
          module.availableOn(
            isWindows: false,
            isDesktop: false,
            isIOS: true,
            isAndroid: false,
          ),
          module.availableOn(
            isWindows: false,
            isDesktop: false,
            isIOS: false,
            isAndroid: true,
          ),
          reason: '${module.name} 的可用性不该随 iOS 与否改变。',
        );
      }
      // 串流接收（从自己的电脑串流游戏，同类如 Steam Link / Moonlight）不在
      // 合规边界里：iOS 与 Android 的 games 同为串流接收端。
      expect(
        GamesModuleForm.on(isWindows: false),
        GamesModuleForm.streamClient,
      );
    });

    test('可见集合在 iOS 上滤掉下载中心（用户把开关打开也一样）', () {
      final ModuleVisibility ios = ModuleVisibility.all(
        isWindows: false,
        isDesktop: false,
        isIOS: true,
        isAndroid: false,
      );
      expect(ios.isEnabled(ModuleId.browse), isFalse);
      expect(
        ios.isEnabled(ModuleId.manga),
        isTrue,
        reason: '漫画库本身保留：iOS 上关掉的是在线源，不是本地漫画阅读。',
      );

      final ModuleVisibility android = ModuleVisibility.all(
        isWindows: false,
        isDesktop: false,
        isIOS: false,
        isAndroid: true,
      );
      expect(android.isEnabled(ModuleId.browse), isTrue);
    });
  });

  group('发现入口全部过同一道门', () {
    test('库页的发现 / 来源 / 扩展子标签都挂在合规门后，浏览整模块过 downloads 门', () {
      // 2026-09-27 在线发现与来源 / 扩展搬进顶层「浏览」模块；2026-10-01 用户拍板
      // 浏览保留、同时把它们加回四个库页的子标签。库页里的每一个在线入口都必须
      // 自己过门——库模块本身在 iOS 上是开着的，漏门就是上架被拒。
      final String reader = compactCode(
        read('lib/src/pages/implementations/home_reader_page.dart'),
      );
      expect(
        reader,
        contains(
          'if(StoreRestrictedCapability.externalDiscovery.isAvailable||'
          'userServerDiscoverViewAvailable(appModel.discoveryHost.mediaDiscoveryService,'
          '_bookDiscoveryKinds,))'
          'MediaLibraryViewSpec(kind:MediaLibraryViewKind.discover,',
        ),
        reason:
            '书架「发现」视图必须挂在外部发现合规门后；iOS 上只为用户自配服务器'
            '（注册表此时只登记用户服务器源）出现。',
      );
      expect(
        reader,
        contains('finalboolonline=OnlineSourceKind.novel.isDomainAvailable;'),
        reason: '书架来源 / 扩展必须问小说在线源的合规 + 平台门。',
      );
      for (final String kind in <String>['onlineSources', 'extensions']) {
        expect(
          reader,
          contains(
            'if(online)MediaLibraryViewSpec(kind:MediaLibraryViewKind.$kind,',
          ),
          reason: '书架「$kind」视图必须挂在在线源门后。',
        );
      }

      final String manga = compactCode(
        read('lib/src/media/manga/manga_library_page.dart'),
      );
      expect(
        manga,
        contains(
          'finalboolbuiltInDiscover='
          'StoreRestrictedCapability.externalDiscovery.isAvailable;',
        ),
        reason: '漫画内置发现源只问外部发现合规门。',
      );
      expect(
        manga,
        contains(
          'if(builtInDiscover||userServerDiscover)'
          'MediaLibraryViewSpec(kind:MediaLibraryViewKind.discover,',
        ),
        reason: '漫画「发现」只有一个视图（BUG-1710），挂在合规门或用户服务器门后。',
      );
      expect(
        manga,
        contains(
          'builder:(BuildContextcontext,Widgetnavigation)=>'
          'builtInDiscover?Consumer(builder:(BuildContextcontext,WidgetRefref,Widget?_)=>'
          'mihonPagesFeature.required.mangaDiscovery(',
        ),
        reason: '漫画「发现」（AniList 榜单 / 来源热门 / mokuro.moe）只在合规门开时构建。',
      );
      expect(
        manga,
        contains(
          'finalbooluserServerDiscover='
          '!builtInDiscover&&ref.watch(appProvider.select((AppModelappModel)=>'
          'userServerDiscoverViewAvailable(appModel.discoveryHost.mediaDiscoveryService,'
          '_userServerKinds,),),);',
        ),
        reason: 'iOS 的漫画发现视图只在没有内置源时、为用户服务器出现。',
      );
      expect(
        manga,
        contains(':MediaDiscoveryPage(kinds:_userServerKinds,'),
        reason:
            'iOS 的漫画发现视图只能是统一发现页（只列注册表里的用户服务器源），'
            '不能是带 AniList 榜单 / Mihon 热门 / mokuro.moe 的 MangaDiscoveryPage。',
      );
      expect(
        compactCode(
          read('lib/src/media/discovery/user_server_discovery_view.dart'),
        ),
        contains('=>userConfiguredServersAvailable&&kinds.any('),
      );
      for (final String kind in <String>['onlineSources', 'extensions']) {
        expect(
          manga,
          contains(
            'if(OnlineSourceKind.manga.isDomainAvailable)'
            'MediaLibraryViewSpec(kind:MediaLibraryViewKind.$kind,',
          ),
          reason: '漫画「$kind」视图必须挂在在线漫画源合规门后。',
        );
      }

      final String video = compactCode(
        read('lib/src/pages/implementations/video_library_shell.dart'),
      );
      expect(
        video,
        contains(
          'if(StoreRestrictedCapability.externalDiscovery.isAvailable)'
          'LibrarySectionTab<VideoLibrarySection>('
          'value:VideoLibrarySection.discover,',
        ),
        reason: '视频「发现」（番剧发现 → 资源索引器 → 种子获取）必须挂在合规门后。',
      );
      expect(
        video,
        contains('finalboolonline=OnlineSourceKind.anime.isDomainAvailable;'),
      );
      expect(
        video,
        contains(
          'if(StoreRestrictedCapability.onlineVideoSource.isAvailable)'
          'LibrarySectionTab<VideoLibrarySection>('
          'value:VideoLibrarySection.subscriptions,',
        ),
        reason: '视频订阅必须挂在在线视频源合规门后。',
      );
      for (final String section in <String>['onlineSources', 'extensions']) {
        expect(
          video,
          contains(
            'if(online)LibrarySectionTab<VideoLibrarySection>('
            'value:VideoLibrarySection.$section,',
          ),
          reason: '视频「$section」分区必须挂在视频源合规门后。',
        );
      }

      // 游戏「发现」与其它库页同样自己过门，不靠「iOS 没有游戏模块」这条会变的前提。
      final String game = compactCode(
        read('lib/src/pages/implementations/game_shared.dart'),
      );
      expect(
        game,
        contains(
          'if(StoreRestrictedCapability.externalDiscovery.isAvailable)'
          'GameSection.discover,',
        ),
        reason: '游戏「发现」子区必须挂在外部发现合规门后。',
      );

      // 上面只证明「有一处带门的写法」；再钉死同一文件里没有第二处不带门的入口：
      // 每类入口的全部出现次数必须等于带门的出现次数。
      void expectAllGated(String source, String entry, String gate) {
        final int total = entry.allMatches(source).length;
        expect(total, greaterThan(0), reason: '找不到入口 $entry');
        expect(
          '$gate$entry'.allMatches(source).length,
          total,
          reason: '$entry 有不带合规门的出现',
        );
      }

      const String discoverGate =
          'if(StoreRestrictedCapability.externalDiscovery.isAvailable)';
      expectAllGated(game, 'GameSection.discover,', discoverGate);
      {
        const String entry =
            'MediaLibraryViewSpec(kind:MediaLibraryViewKind.discover,';
        expectAllGated(
          reader,
          entry,
          'if(StoreRestrictedCapability.externalDiscovery.isAvailable||'
          'userServerDiscoverViewAvailable(appModel.discoveryHost.mediaDiscoveryService,'
          '_bookDiscoveryKinds,))',
        );
        // 漫画：恰一处发现入口（BUG-1710），过内置发现门或用户服务器门。
        expect(entry.allMatches(manga).length, 1, reason: '漫画库页应恰有一处发现入口');
        expect(
          'if(builtInDiscover||userServerDiscover)$entry'
              .allMatches(manga)
              .length,
          1,
        );
      }
      expectAllGated(
        video,
        'LibrarySectionTab<VideoLibrarySection>('
        'value:VideoLibrarySection.discover,',
        discoverGate,
      );
      for (final String kind in <String>['onlineSources', 'extensions']) {
        expectAllGated(
          reader,
          'MediaLibraryViewSpec(kind:MediaLibraryViewKind.$kind,',
          'if(online)',
        );
        expectAllGated(
          manga,
          'MediaLibraryViewSpec(kind:MediaLibraryViewKind.$kind,',
          'if(OnlineSourceKind.manga.isDomainAvailable)',
        );
        expectAllGated(
          video,
          'LibrarySectionTab<VideoLibrarySection>('
              'value:VideoLibrarySection.$kind,',
          'if(online)',
        );
      }

      // 浏览模块的可用性委托给合规边界的唯一真相源，不自己写平台判断。
      expect(
        compactCode(read('lib/src/models/module_id.dart')),
        contains(
          'ModuleId.browse=>StoreRestrictedCapability.downloads.availableOn('
          'isIOS:isIOS,),',
        ),
      );
      final String browse = compactCode(
        read('lib/src/pages/implementations/browse_page.dart'),
      );
      expect(
        browse,
        contains('BrowseTab.discover=>_buildResourceHub(),'),
        reason: '发现页签就是资源发现 hub，只在浏览模块里构建。',
      );
      expect(
        browse,
        contains(
          'finalbooldiscover='
          'StoreRestrictedCapability.externalDiscovery.isAvailable&&',
        ),
        reason: '发现页签自己问 externalDiscovery，不只靠模块委托的 downloads 能力。',
      );
      expect(
        browse,
        isNot(contains('Platform.isIOS')),
        reason: '消费端不得各自写平台判断，只问 StoreRestrictedCapability。',
      );
    });

    test('发现源注册表在 iOS 上只登记用户自配服务器源，内置源一个都不登记', () {
      // 判据落在建注册表的那一处，而不是各个源自己判——源是列表字面量里的元素，
      // 逐个加判据只要漏掉一个就是漏掉一整个内容索引站。
      final String appModel = compactCode(
        read('lib/src/models/discovery_host.dart'),
      );
      expect(
        appModel,
        contains(
          'finalboolbuiltInSources='
          'StoreRestrictedCapability.externalDiscovery.isAvailable;'
          'finalbooluserServerSources='
          'userConfiguredServersAvailable;'
          'returnMediaDiscoveryService('
          'sources:<MediaDiscoverySource>['
          'if(builtInSources)...discoveryFeature.required.builtInSources('
          'prefs:_prefs,'
          'httpClientFactory:_context.createDownloadHttpClient,),'
          'if(userServerSources)..._userServerDiscoverySources(),],);',
        ),
        reason: '两类源分别过各自判据，且只在这一处组装。',
      );
      // 内置那半边的实现不进 iOS 二进制（ios_import_graph_guard_test），单独一个文件。
      final String builtIn = compactCode(
        DartSource.file(
          'lib/src/restricted/full/discovery_install.dart',
        ).bodyCode('builtInSources'),
      );
      final String userServers = compactCode(
        DartSource.file(
          'lib/src/models/discovery_host.dart',
        ).bodyCode('_userServerDiscoverySources'),
      );
      // 内置 / 预置源（含唯一的预置地址 erogame.space）与 BT 站只在内置那半边。
      for (final String needle in <String>[
        'CoreAudioDiscoverySource(',
        'nyaaDiscoverySourcesForBtSites(',
        "baseUrl:'https://alist.erogame.space'",
        'ShinnkuDiscoverySource(',
      ]) {
        expect(builtIn, contains(needle));
        expect(
          userServers,
          isNot(contains(needle)),
          reason: '$needle 是内置源 / 种子索引，不得进 iOS 也登记的用户服务器半边。',
        );
      }
      for (final String needle in <String>[
        'OpdsDiscoverySource(',
        'AListDiscoverySource.fromConfig(',
        'AudiobookshelfDiscoverySource(',
      ]) {
        expect(userServers, contains(needle));
        expect(builtIn, isNot(contains(needle)));
      }
      // 用户服务器半边不预填任何地址：源只从用户的偏好列表展开。
      expect(userServers, isNot(contains('https://')));
      expect(userServers, isNot(contains('http://')));
    });

    test('Kavita / Audiobookshelf 的下载到本机问用户服务器判据，不挂下载中心的门', () {
      expect(
        compactCode(
          read('lib/src/media/manga/download/online_manga_download_gate.dart'),
        ),
        contains(
          'OnlineMangaRuntimeKind.kavita=>isIOS==null?'
          'userConfiguredServersAvailable:'
          'userConfiguredServersAvailableOn(isIOS:isIOS),',
        ),
      );
      expect(
        compactCode(
          read(
            'lib/src/pages/implementations/kavita/kavita_book_series_page.dart',
          ),
        ),
        contains('finalboolcanDownload=userConfiguredServersAvailable;'),
      );
      final String abs = compactCode(
        read(
          'lib/src/pages/implementations/audiobookshelf/'
          'audiobookshelf_item_page.dart',
        ),
      );
      expect(abs, isNot(contains('StoreRestrictedCapability.downloads')));
      expect(
        'if(userConfiguredServersAvailable)'.allMatches(abs).length,
        2,
        reason: '整本下载与单集下载两个入口都问用户服务器判据。',
      );
      // 下载中心本体（控制通道入队）仍挂 downloads 门：控制通道的门在 op_gates 里按
      // 声明组合（OpGates.downloadCenter），下载中心各路由挂的就是它。
      expect(
        compactCode(read('lib/src/ops/op_gates.dart')),
        contains(
          'latefinalOpGatedownloadCenter=allGates(<OpGate>['
          'storeAllows(StoreRestrictedCapability.downloads,',
        ),
      );
    });

    test('视频域的发现 provider 过门，元数据 provider 不过门', () {
      // 发现服务 2026-09-30 起下沉到引擎（无头服务端也用），门变成 production 的
      // 必填参数：引擎里没有 app 的合规判据，每个 app 装配点必须显式把
      // externalDiscovery 传进去——漏传编译不过，传错由下面逐个装配点钉死。
      final String source = compactCode(
        read(
          '../packages/fushi_engine/lib/media/video/discovery/'
          'video_discovery_service.dart',
        ),
      );
      expect(source, contains('requiredbooldiscoveryAvailable,'));
      for (final String caller in <String>[
        'lib/src/pages/implementations/home_page.dart',
        'lib/src/media/video/acquisition/app_video_acquisition_assembly.dart',
      ]) {
        final String wiring = compactCode(read(caller));
        final int calls = 'VideoDiscoveryService.production('
            .allMatches(wiring)
            .length;
        final int gated =
            'discoveryAvailable:'
                    'StoreRestrictedCapability.externalDiscovery.isAvailable,'
                .allMatches(wiring)
                .length;
        expect(calls, greaterThan(0), reason: caller);
        expect(gated, calls, reason: '$caller 的每个发现服务装配点都要过门');
      }
      expect(
        source,
        contains('if(discoveryAvailable)AniListVideoDiscoveryProvider(),'),
      );
      // 刮削链路（给已入库文件补作品资料）与「站上有什么可看」不是一回事，
      // 两者共用本类只是因为查的是同一批 API。门错了会把刮削一起关掉。
      // 尾逗号由 `dart format` 按行宽决定加不加，不属于语义，用 `,?` 放过。
      expect(
        source,
        matches(
          RegExp(
            r'metadataProviders:<VideoMetadataProvider>\[\.\.\.catalog\.providers,anilist,?\],',
          ),
        ),
        reason: 'metadata provider 不受发现门约束。',
      );
    });

    test('「AI 下视频」入口 / 设置分类 / 功能指派行三处都过 downloads + '
        'externalDiscovery 两道门', () {
      // 对话页里说作品名 → 识别 → 下载或订阅：既是在线发现又是下载中心。三处消费
      // 点必须问同一对判据；其中功能指派行最容易漏——它不是入口也不是分类，只是
      // 设置页里一行文案，但那行写着「然后下载或订阅」，iOS 上留着等于把被拆掉
      // 的能力写在审核员眼前（PR #1592 审查补的就是这一处）。
      const String gates =
          'StoreRestrictedCapability.downloads.isAvailable&&'
          'StoreRestrictedCapability.externalDiscovery.isAvailable';

      // 首页入口：两道门（AI 未指派 / runtime 没起改在点击时引导，不再藏入口——藏了
      // 新用户就永远找不到它）。
      expect(
        compactCode(read('lib/src/pages/implementations/home_page.dart')),
        contains('boolget_canAiAcquire=>$gates;'),
      );

      // 设置分类：section 级 visible（合规两道门）+ 浏览模块归属，正文 / 主从详情 / 搜索
      // 索引三条路径共用。
      expect(
        compactCode(
          read('lib/src/settings/settings_schema_ai_video_download.dart'),
        ),
        contains(
          "id:'ai.video_download',title:t.ai_video_download_section,"
          'requiresModules:const<ModuleId>[ModuleId.browse],'
          'visible:(SettingsContextc)=>$gates,',
        ),
      );

      // 功能指派行：AiFeature.values 逐行渲染前过滤。
      final String section = compactCode(
        read('lib/src/pages/implementations/ai_provider_settings_section.dart'),
      );
      expect(
        section,
        contains(
          'for(finalAiFeaturefeatureinAiFeature.values)'
          'if(_featureAvailableOnThisStore(feature))_featureRow(feature),',
        ),
      );
      expect(
        section,
        contains(
          'staticbool_featureAvailableOnThisStore(AiFeaturefeature)=>'
          'feature!=AiFeature.acquire||($gates);',
        ),
      );
    });

    test('设置里的资源索引器分区在 iOS 上整节不渲染', () {
      expect(
        compactCode(read('lib/src/settings/settings_schema_services.dart')),
        contains(
          "id:'services.resources',title:t.section_services_resources,"
          'visible:(_)=>StoreRestrictedCapability.externalDiscovery.isAvailable,',
        ),
        reason:
            '用 section 级 visible：分类正文 / 主从详情 / 设置搜索索引 '
            '三条渲染路径共用它，逐项写会漏掉搜索索引。',
      );
    });

    test('用户自配服务器的设置页住常显的「媒体服务器」节，不在 iOS 隐藏的「资源」节', () {
      final DartSource schemaSrc = DartSource.file(
        'lib/src/settings/settings_schema_services.dart',
      );
      String sectionById(String sectionId) {
        final Expression call = callsNamed(schemaSrc.unit, 'SettingsSection')
            .singleWhere((Expression c) {
              final Expression? idArg = namedArgumentOf(c, 'id');
              return idArg is SimpleStringLiteral && idArg.value == sectionId;
            });
        return compactCode(schemaSrc.code(call));
      }

      final String resourcesSection = sectionById('services.resources');
      final String mediaSection = sectionById('services.media');
      for (final String id in <String>[
        'services.opds_servers',
        'services.alist_sites',
        'services.kavita_servers',
        'services.audiobookshelf_servers',
        // 音乐服务器曲库（OpenSubsonic 等用户自填地址的服务器）同理。
        'services.music_servers',
      ]) {
        expect(resourcesSection, isNot(contains("id:'$id'")), reason: id);
        expect(mediaSection, contains("id:'$id'"), reason: id);
      }
      // 内置发现来源开关仍在 iOS 隐藏的「资源」节。
      expect(resourcesSection, contains("id:'services.discovery_sources'"));
      // 控制通道入口（ops/settings_flow_ops.dart）登记在各自那一行之下，可见性
      // 随那一行所在的节：内置发现来源跟「资源」节一起在 iOS 隐藏，用户自配
      // 服务器跟「媒体服务器」节常显。
      final String registry = compactCode(
        read('lib/src/ops/settings_flow_ops.dart'),
      );
      for (final String entry in <String>[
        "'services.discovery_sources':discoverySourcesFlowOps,",
        "'services.opds_servers':opdsServerFlowOps,",
        "'services.alist_sites':alistSiteFlowOps,",
        "'services.audiobookshelf_servers':audiobookshelfServerFlowOps,",
      ]) {
        expect(registry, contains(entry), reason: entry);
      }
    });

    test('漫画在线源三节（浏览模块）由 onlineMangaSource 门控', () {
      // 2026-09-27 起漫画在线源从「来源」导入视图拆进 MangaOnlineSourcesView，
      // 只由「浏览」模块挂载；导入视图只剩本地来源。
      final String importPage = compactCode(
        read('lib/src/media/manga/manga_sources_page.dart'),
      );
      expect(importPage, isNot(contains('MihonExtensionsPage')));
      expect(importPage, isNot(contains('MihonInstalledSourcesSection')));
      final String source = compactCode(
        read('lib/src/media/manga/manga_online_sources_view.dart'),
      );
      expect(
        source,
        contains(
          'finalboolonlineSourcesAvailable='
          'StoreRestrictedCapability.onlineMangaSource.isAvailable;',
        ),
      );
      expect(source, contains('elseif(onlineSourcesAvailable)'));
      expect(
        source,
        contains('if(onlineSourcesAvailable&&manager!=null)'),
        reason: 'Mihon 扩展提供的源行也在这节里，不能只挡住标题。',
      );
      expect(
        compactCode(
          read('lib/src/pages/implementations/browse_online_sources_view.dart'),
        ),
        contains(
          'if(visibility.isEnabled(domain.module)&&domain.isDomainAvailable)',
        ),
        reason: '浏览页签是否出现某一域只问 OnlineSourceKind 的组合门。',
      );
      // 漫画域只问合规门、不再叠 Mihon 宿主门：内置 mokuro.moe 不需要扩展宿主，
      // Linux 上它的开关要有入口（PR #1707 审查）；没有宿主时扩展相关的节由
      // MangaOnlineSourcesView 自己换成「不可用」说明（上面几条断言钉的就是它）。
      // 2026-12 起这条语义收进 OnlineSourceKind：manga 带 hasHostlessSources，
      // noHost 时 isDomainAvailable 取它，storeRestricted 一律不出现。
      final String kind = compactCode(
        read('lib/src/media/online/host/online_source_kind.dart'),
      );
      expect(
        kind,
        contains(
          'capability:StoreRestrictedCapability.onlineMangaSource,'
          'module:ModuleId.manga,',
        ),
      );
      expect(
        RegExp(
          r'manga\(capability:StoreRestrictedCapability\.onlineMangaSource,'
          r'[^)]*hasHostlessSources:true,\)',
        ).hasMatch(kind),
        isTrue,
        reason: '漫画域没有宿主时靠内置 mokuro.moe 出现。',
      );
      expect(
        kind,
        contains('OnlineSourceAvailability.noHost=>hasHostlessSources,'),
      );
      expect(
        kind,
        contains('OnlineSourceAvailability.storeRestricted=>false,'),
        reason: '合规不允许时漫画域整个不出现。',
      );
    });

    test('网页漫画（浏览器上的「用 Fushi 阅读本章」）由 onlineMangaSource 门控，'
        '通用浏览器本身不过门', () {
      // 判据只写在 webComicReaderActionAvailable 一处；浏览器页与运行时适配器
      // 都只问它 / 同一道门，不写 Platform.isIOS。浏览器页的入口是「浏览器」模块
      // （五端都有），所以门必须落在页内的漫画动作上，而不是入口上。
      final String launch = compactCode(
        read('lib/src/media/manga/web/web_comic_reader_launch.dart'),
      );
      expect(
        launch,
        contains(
          'boolwebComicReaderActionAvailable()=>'
          'StoreRestrictedCapability.onlineMangaSource.isAvailable;',
        ),
      );
      // 浏览器的「阅读本章」是一个功能插件（WebComicFeature）：扫图执行器整条只在
      // 合规门开时建，插件的 available 由它是否为 null 决定，浏览页不装不可用的插件。
      final String comic = compactCode(
        read('lib/src/web_browser/tab_view/features/web_comic_feature.dart'),
      );
      expect(
        comic,
        contains(
          '_scanDriver=webComicReaderActionAvailable()?WebComicScanDriver():null',
        ),
        reason: '扫图执行器整条只在合规门开时装。',
      );
      expect(comic, contains('boolgetavailable=>_scanDriver!=null;'));
      expect(comic, isNot(contains('Platform.isIOS')));
      final String features = compactCode(
        read('lib/src/web_browser/features/web_browser_features.dart'),
      );
      expect(
        features,
        contains('WebComicFeature(ref:ref,pageContent:pageContent)'),
      );
      expect(
        features,
        contains(
          'siteComic:webComicReaderActionAvailable()'
          '?WebComicSiteComicDetector():null',
        ),
        reason: '漫画站点适配判定（随包站点规则）也只在同一道合规门开时装。',
      );
      expect(
        features,
        contains('.where((WebBrowserFeaturef)=>f.available)'),
        reason: '装配点只保留 available 的插件。',
      );
      final String browser = compactCode(
        read('lib/src/pages/implementations/fushi_web_browser_page.dart'),
      );
      expect(
        browser,
        contains('webBrowserSitesOf(appModel.prefsRepo.webBrowserSitesJson)'),
        reason: '浏览器不预置任何站点（含漫画站），iOS 上自然也没有漫画来源。',
      );
      expect(browser, isNot(contains('Platform.isIOS')));
      final String adapter = compactCode(
        read('lib/src/media/manga/web/web_comic_runtime_adapter.dart'),
      );
      expect(
        adapter,
        contains(
          'boolgetisSupportedOnThisPlatform=>'
          'StoreRestrictedCapability.onlineMangaSource.isAvailable;',
        ),
      );
      // 阅读器（manga_fushi_page）与下载服务直接调适配器取页，不经作品页的
      // isSupportedOnThisPlatform 判断；网页漫画书会随备份 / 同步落到 iOS，所以门
      // 必须落在适配器自己的每个联网入口上。
      expect(
        adapter,
        contains('void_ensureSupported(){if(isSupportedOnThisPlatform)return;'),
      );
      for (final String entry in <String>[
        'requiredOnlineMangaChapterchapter,})async{_ensureSupported();',
        'fetchChapterPage(OnlineMangaPageRefpage)async{_ensureSupported();',
        'Stringurl,)async{_ensureSupported();',
      ]) {
        expect(adapter, contains(entry), reason: '网页漫画适配器的联网入口必须先过合规门：$entry');
      }
    });

    test('网页小说（浏览器上的「用 Fushi 阅读（小说）」与追更）由 onlineNovelSource 门控，'
        '通用浏览器本身不过门', () {
      // 判据只写在 webNovelReaderActionAvailable 一处（web_novel_gate.dart）；浏览器页
      // 的动作、开书前补「下一章」占位、阅读器的按需取章都只问它，不写 Platform.isIOS。
      final String gate = compactCode(
        read('lib/src/media/novel/web/web_novel_gate.dart'),
      );
      expect(
        gate,
        contains(
          'boolwebNovelReaderActionAvailable()=>'
          'StoreRestrictedCapability.onlineNovelSource.isAvailable;',
        ),
      );
      // 浏览器上的小说动作是功能插件（WebNovelFeature），available 即合规门。
      final String novel = compactCode(
        read('lib/src/web_browser/tab_view/features/web_novel_feature.dart'),
      );
      expect(
        novel,
        contains('_novelAvailable=webNovelReaderActionAvailable();'),
        reason: '小说动作整条只在合规门开时装。',
      );
      expect(novel, contains('boolgetavailable=>_novelAvailable;'));
      expect(novel, contains('if(!_novelAvailable||'));
      expect(novel, isNot(contains('Platform.isIOS')));
      expect(
        compactCode(
          read('lib/src/web_browser/features/web_browser_features.dart'),
        ),
        contains('WebNovelFeature(ref:ref,pageContent:pageContent)'),
      );
      final String library = compactCode(
        read('lib/src/media/novel/web/web_novel_library.dart'),
      );
      expect(
        library,
        contains('if(row==null||!webNovelReaderActionAvailable())returnnull;'),
        reason: '快照会随备份恢复到 iOS：开书不得因此联网取下一章。',
      );
      expect(
        library,
        contains('if(!webNovelReaderActionAvailable())returnfalse;'),
        reason: '开书前补「下一章」占位同样过门。',
      );
      expect(library, isNot(contains('Platform.isIOS')));
    });

    test('视频在线源三段（Aniyomi，浏览模块）由 onlineVideoSource 门控', () {
      // 判据只写在 OnlineSourceKind.availability 一处（合规门 × 运行时平台门），
      // 浏览页只问它——这条边界失效是静默的（本地与 CI 全绿、上架才被拒）。
      final String gate = compactCode(
        read('lib/src/media/online/host/online_source_kind.dart'),
      );
      expect(
        gate,
        allOf(
          contains(
            'anime(capability:StoreRestrictedCapability.onlineVideoSource,',
          ),
          contains(
            'if(!capability.isAvailable){'
            'returnOnlineSourceAvailability.storeRestricted;}',
          ),
          contains(
            'OnlineSourceKind.manga||'
            'OnlineSourceKind.anime=>mihonFeature.orNull?.hostSupported??false,',
          ),
        ),
      );
      expect(
        compactCode(
          read('lib/src/pages/implementations/video_import_page.dart'),
        ),
        isNot(contains('animeMihonManager')),
        reason: '视频导入页只剩本地来源，不得再取 animeMihonManager。',
      );
      final String sources = compactCode(
        read('lib/src/pages/implementations/browse_online_sources_view.dart'),
      );
      expect(
        sources,
        contains(
          'MihonExtensionHost?get_animeManager=>'
          'OnlineSourceKind.anime.isAvailable?_appModel.onlineSourcesHost.animeMihonManager:null;',
        ),
        reason: '浏览页取 animeMihonManager（仓库 / 扩展 / 在线源）必须挂在这个门后。',
      );
      expect(
        sources,
        contains(
          'if(visibility.isEnabled(domain.module)&&domain.isDomainAvailable)',
        ),
        reason: '浏览页签是否出现视频域也问同一道门。',
      );
      expect(
        sources,
        contains('finalMihonExtensionHostmanager=>_videoSlivers(manager),'),
        reason: '三段的 sliver 只在拿到 manager 时才进树，门失效时整段不出现。',
      );
      expect(
        sources,
        isNot(contains('Platform.isIOS')),
        reason: '消费端不得各自写平台判断，只问 StoreRestrictedCapability。',
      );
    });

    test('播放页从媒体库重开在线源集时，取 animeMihonManager 挂在同一道门后', () {
      // 媒体库里的在线源行（anime-source://）会经备份 / 同步出现在任何平台上；播放页
      // 重开它时若在门外取 animeMihonManager，iOS 上就会起在线源宿主（Linux 上直接
      // 抛 UnsupportedError）。门不过时抛 AnimeSourceLaunchUnavailable，走原有的
      // 「扩展不可用」失败提示。
      final String page = compactCode(
        read('lib/src/pages/implementations/video_fushi_page.dart'),
      );
      const String gate =
          'if(!OnlineSourceKind.anime.isAvailable){'
          'throwconstAnimeSourceLaunchUnavailable(';
      const String use = 'host:appModel.onlineSourcesHost.animeMihonManager,';
      expect(page, contains(gate));
      expect(page, contains(use));
      expect(
        'animeMihonManager'.allMatches(page).length,
        1,
        reason: '播放页只许这一处取 animeMihonManager，且它在门后。',
      );
      final DartSource videoPageSrc = DartSource.file(
        'lib/src/pages/implementations/video_fushi_page.dart',
      );
      final TryStatement animeTry = nodesOf<TryStatement>(videoPageSrc.unit)
          .singleWhere(
            (TryStatement t) =>
                videoPageSrc.code(t.body).contains('animeMihonManager'),
          );
      final String tryBody = compactCode(videoPageSrc.code(animeTry.body));
      final int gateAt = tryBody.indexOf(gate);
      final int useAt = tryBody.indexOf(use);
      final int reopenAt = tryBody.indexOf(
        'launch=awaitmihonFeature.required.reopenAnimeBook(',
      );
      expect(gateAt, greaterThanOrEqualTo(0), reason: '门必须在同一个 try 块内');
      expect(useAt, greaterThan(gateAt), reason: '门必须先于取用。');
      expect(
        reopenAt,
        inInclusiveRange(gateAt, useAt),
        reason: '门与取用在同一个 try 里紧挨着：门不过就不会走到取用。',
      );
      final List<File> parts =
          Directory('lib/src/pages/implementations/video_fushi')
              .listSync()
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart'))
              .toList();
      expect(parts, isNotEmpty);
      for (final File part in parts) {
        expect(
          compactCode(part.readAsStringSync()),
          isNot(contains('animeMihonManager')),
          reason: '${part.path}：播放页的 part 不得绕开门取 animeMihonManager。',
        );
      }
    });

    test('收藏跳回在线源集时，重建客户端挂在同一道门后', () {
      // 在线源收藏（originSourceId = anime-source:…）经同步出现在任何平台上；收藏夹 /
      // 手机遥控跳回它时若在门外取扩展 manager，iOS 上就会起在线源宿主。真实来源只在
      // AppModel 装配一处，门的判据由 live 工厂接 OnlineSourceKind.anime.isAvailable，
      // 解析器先问门、门不过不碰 onlineEpisode。
      final String resolver = compactCode(
        read('lib/src/media/favorites/favorite_video_origin.dart'),
      );
      expect(
        resolver,
        contains('onlineSourcesAvailable:OnlineSourceKind.anime.isAvailable,'),
      );
      const String gate =
          'if(!sources.onlineSourcesAvailable){'
          'returnconstFavoriteVideoOriginResult.failed('
          'FavoriteVideoOriginFailure.onlineSourceUnsupported,);}';
      expect(resolver, contains(gate));
      expect(
        resolver.indexOf(gate),
        lessThan(resolver.indexOf('awaitsources.onlineEpisode(')),
        reason: '门必须先于重建在线集。',
      );
      expect(
        'animeMihonManager'.allMatches(resolver).length,
        0,
        reason: '解析器不自己取 manager，由调用方经 live 工厂的回调给。',
      );
    });

    test('小说源三段（LNReader，浏览模块）由 onlineNovelSource 门控', () {
      final String gate = compactCode(
        read('lib/src/media/online/host/online_source_kind.dart'),
      );
      expect(
        gate,
        allOf(
          contains(
            'novel(capability:StoreRestrictedCapability.onlineNovelSource,',
          ),
          contains('OnlineSourceKind.novel=>_lnReaderRuntimeSupported,'),
        ),
      );
      expect(
        gate,
        isNot(contains('Platform.isIOS')),
        reason: '运行时平台门只列真支持的平台，iOS 的缺席归合规门管。',
      );
      expect(
        compactCode(
          read('lib/src/pages/implementations/book_import_page.dart'),
        ),
        isNot(contains('novelSourceHost')),
        reason: '书导入页只剩本地来源，不得再取 novelSourceHost。',
      );
      final String sources = compactCode(
        read('lib/src/pages/implementations/browse_online_sources_view.dart'),
      );
      expect(
        sources,
        contains(
          'OnlineNovelHost?get_novelHost=>'
          'OnlineSourceKind.novel.isAvailable?_appModel.onlineSourcesHost.novelSourceHost:null;',
        ),
        reason: '浏览页取 novelSourceHost（仓库 / 扩展 / 在线源）必须挂在这个门后。',
      );
      expect(
        sources,
        contains('finalOnlineNovelHosthost=>_novelSlivers(host),'),
        reason: '三段的 sliver 只在拿到 manager 时才进树，门失效时整段不出现。',
      );
      // 在线小说书的描述符会随备份恢复到 iOS：阅读器开书建取章加载器（它会拉起
      // 小说宿主、联网刷仓库、跑插件）也必须挂在同一个门后。
      expect(
        compactCode(
          read('lib/src/pages/implementations/reader_fushi_page.dart'),
        ),
        contains(
          'finalOnlineNovelFeature?onlineNovel=OnlineSourceKind.novel.isAvailable'
          '?onlineNovelFeature.orNull:null;',
        ),
        reason: '阅读器只在在线小说门后取实现。',
      );
      final String onlineBook = compactCode(
        read('lib/src/media/novel/online/lnreader_online_book.dart'),
      );
      expect(
        onlineBook,
        contains(
          'if(!(onlineSourcesAvailable??OnlineSourceKind.novel.isAvailable))'
          '{returnnull;}',
        ),
        reason: '阅读器开在线书时取小说宿主必须先过在线小说门。',
      );
    });
  });

  group('音乐 YouTube 内置音源（onlineMusicSource，反馈 0tRY-D2JgG）', () {
    test('门只写在 youtube_music_gate.dart，装配 / 「来源」页 / 取流都只问它', () {
      final String gate = compactCode(
        read('lib/src/media/music/server/youtube_music_gate.dart'),
      );
      expect(
        gate,
        contains(
          'boolgetisYoutubeMusicSourceAvailable=>'
          'StoreRestrictedCapability.onlineMusicSource.isAvailable;',
        ),
      );
      expect(gate, isNot(contains('Platform.isIOS')));
      // 取流本身也过门：iOS 上即便队列里残留了 YouTube 曲目也取不到流。
      expect(
        gate,
        contains(
          'Future<MusicYoutubeStream>resolveMusicYoutubeStream(StringvideoId)'
          'async{if(!isYoutubeMusicSourceAvailable){',
        ),
      );
      expect(
        compactCode(read('lib/src/media/music/server/music_servers.dart')),
        contains(
          'if(isYoutubeMusicSourceAvailable&&app.prefsRepo.musicYoutubeEnabled)'
          '{out.add(youtubeMusicFeature.required.createBrowser());',
        ),
        reason: '在线来源清单里的 YouTube 浏览器只在门后建。',
      );
      expect(
        compactCode(
          read('lib/src/pages/implementations/music/music_sources_page.dart'),
        ),
        contains(
          'if(isYoutubeMusicSourceAvailable&&'
          '!sources.any((MusicOnlineSources)=>s.key==kYoutubeMusicSourceKey,))'
          '{sources.add(const_YoutubeOffSource());',
        ),
        reason: '「来源」页的 YouTube 占位开关行只在门后出现。',
      );
      expect(
        StoreRestrictedCapability.onlineMusicSource.availableOn(isIOS: true),
        isFalse,
      );
    });
  });

  group('音乐远程曲目入库 / 本地歌单（onlineMusicSource，v148，反馈 0tRY-D2JgG）', () {
    test('门只写在 music_remote_tracks.dart；入口、曲库与歌单显示都只问它', () {
      final String gate = compactCode(
        read('lib/src/media/music/music_remote_tracks.dart'),
      );
      expect(
        gate,
        contains(
          'boolgetmusicRemoteTracksAvailable=>'
          'StoreRestrictedCapability.onlineMusicSource.isAvailable;',
        ),
      );
      expect(gate, isNot(contains('Platform.isIOS')));
      final String actions = compactCode(
        read(
          'lib/src/pages/implementations/music/'
          'music_local_playlist_actions.dart',
        ),
      );
      expect(actions, isNot(contains('Platform.isIOS')));
      // 「加入音乐库 / 本地歌单」菜单项与搜索结果菜单都在门后。
      expect(
        actions,
        contains(
          'if(!musicRemoteTracksAvailable||!musicItemIsRemoteTrack(item)){'
          'returnconst<MusicMenuAction>[];}',
        ),
      );
      expect(
        actions,
        contains(
          'if(!musicRemoteTracksAvailable||!musicItemIsRemoteTrack(item)){'
          'returnnull;}',
        ),
      );
      // 曲库快照与歌单解析：都经 musicRemoteEntriesOf 按种类过门（v149 起服务器曲目不受
      // 这个门约束，YouTube / 插件仍只问它），门值缺省取真实平台。
      final String data = compactCode(
        read('lib/src/media/music/music_library_data.dart'),
      );
      // 快照先过门取远程条目（行读缓存里的原始行），再按隐私可见性筛掉隐藏的，remoteTracks
      // 只从过了门的那份来。
      expect(
        data,
        contains(
          'finalList<MusicRemoteEntry>remote=awaitmusicRemoteEntriesOf(rows.remoteTracks,'
          'online:remoteAvailable??musicRemoteTracksAvailable,',
        ),
      );
      expect(
        data,
        contains(
          'remoteTracks:<MusicRemoteEntry>[for(finalMusicRemoteEntryrinremote)',
        ),
      );
      // 读缓存里没过门的原始行只许在上面那一处用，不直接拿去列。
      expect('rows.remoteTracks'.allMatches(data), hasLength(1));
      expect(
        data,
        contains(
          'awaitmusicRemoteEntriesOf((awaitdb.listMusicRemoteTracks(uids)).values,'
          'online:remoteAvailable??musicRemoteTracksAvailable,',
        ),
      );
      expect(
        data,
        contains('whenmusicRemoteKindAvailable(k,online:online)'),
        reason: '条目只在这一种在本平台可用时列出',
      );
      // 种类判据：只有 YouTube / 插件受合规门约束（媒体服务器在 iOS 上照常可用；互联 host 曲目
      // 只问它自己的判据 interconnectMusicLibraryAvailable，design-imusic-q10）。
      expect(
        gate,
        contains(
          'MusicRemoteTrackKind.server=>true,'
          'MusicRemoteTrackKind.fushiHost=>interconnectMusicLibraryAvailable,'
          'MusicRemoteTrackKind.youtube||MusicRemoteTrackKind.plugin=>online,',
        ),
      );
    });
  });

  group('互联共享音乐库（design-imusic-q10）', () {
    test('判据单独一条写在 store_compliance.dart，消费端都只问它', () {
      expect(
        compactCode(read('lib/src/models/store_compliance.dart')),
        contains(
          'boolinterconnectMusicLibraryAvailableOn({requiredboolisIOS})=>true;',
        ),
      );
      expect(interconnectMusicLibraryAvailableOn(isIOS: true), isTrue);
      final String servers = compactCode(
        read('lib/src/media/music/server/music_servers.dart'),
      );
      expect(
        servers,
        contains('if(interconnectMusicLibraryAvailable&&hosts!=null)'),
      );
      expect(servers, isNot(contains('Platform.isIOS')));
      final String remote = compactCode(
        read('lib/src/media/music/music_remote_tracks.dart'),
      );
      expect(
        remote,
        contains(
          'MusicRemoteTrackKind.fushiHost=>interconnectMusicLibraryAvailable,',
        ),
      );
      final String client = read(
        'lib/src/media/music/server/interconnect_music_client.dart',
      );
      expect(client, isNot(contains('Platform.isIOS')));
      expect(client, isNot(contains('isIOS')));
    });
  });

  group('音乐在线音源插件（onlineMusicSource）', () {
    test('门只写在 music_plugin_gate.dart，消费端都只问它', () {
      final String gate = compactCode(
        read('lib/src/media/music/plugin_client/music_plugin_gate.dart'),
      );
      expect(
        gate,
        contains(
          'boolgetisMusicPluginSourcesAvailable=>'
          'StoreRestrictedCapability.onlineMusicSource.isAvailable&&'
          '(musicPluginFeature.orNull?.runtimeSupported??false);',
        ),
      );
      expect(gate, isNot(contains('Platform.isIOS')));
      // 插件中继（拍板台 wOMR4_Er7s 方案 b，维护者 2026-11-16「可以放行」）：本机跑不了插件时
      // 经互联用「我的设备」host 上的插件。判据在 store_compliance.dart 单独一条，不动
      // onlineMusicSource（iOS 依然不装插件宿主）；「能用插件」与「能装 / 管理插件」是两道门。
      expect(
        gate,
        contains(
          'boolgetisMusicPluginRelayClient=>'
          '!isMusicPluginSourcesAvailable&&interconnectPluginRelayAvailable;',
        ),
      );
      expect(
        gate,
        contains(
          'boolgetisMusicPluginSourcesUsable=>'
          'isMusicPluginSourcesAvailable||isMusicPluginRelayClient;',
        ),
      );
      expect(
        compactCode(read('lib/src/models/store_compliance.dart')),
        contains(
          'boolinterconnectPluginRelayAvailableOn({requiredboolisIOS})=>true;',
        ),
      );
      expect(interconnectPluginRelayAvailableOn(isIOS: true), isTrue);
      expect(
        StoreRestrictedCapability.onlineMusicSource.availableOn(isIOS: true),
        isFalse,
        reason: '中继放行不等于 iOS 能装插件：本机插件宿主仍在合规门后。',
      );
      // 设置 › 音乐：不再挂插件管理（来源管理只在曲库「来源」页，与其他媒体一致），
      // 歌词来源那行（含插件歌词来源）整行 visible 走「能用」门：经中继用 host 歌词插件的
      // iOS 也要能启停 / 排序；安装（拖放落点 + 安装按钮）仍只在本机能跑插件时出现。
      expect(
        compactCode(read('lib/src/settings/settings_schema_music.dart')),
        isNot(contains('managementBody')),
      );
      // 歌词来源行住在 设置 › 音乐 › 歌词 子页（settings_schema_music_lyrics.dart）。
      final String musicSettings = compactCode(
        read('lib/src/settings/settings_schema_music_lyrics.dart'),
      );
      expect(musicSettings, isNot(contains('managementBody')));
      expect(
        musicSettings,
        contains(
          "id:'music.lyrics_providers',title:t.music_lyrics_providers_title,"
          'subtitle:t.music_lyrics_providers_hint,icon:FushiIcons.lyrics,'
          'showIcon:true,visible:(_)=>isMusicPluginSourcesUsable,',
        ),
      );
      expect(
        musicSettings,
        contains(
          'body:(SettingsContextc)=>isMusicPluginSourcesAvailable'
          '?musicPluginUiFeature.required.dropTarget(',
        ),
      );
      expect(
        musicSettings,
        contains(
          ':MusicLyricsProvidersBody(appModel:c.appModel,canInstall:false,)',
        ),
      );
      // 「来源」页「添加」菜单里的插件管理入口：门没过时不出现（插件管理的设置入口
      // 已撤，入口只剩这里与服务器曲库页）。
      expect(
        compactCode(
          read('lib/src/pages/implementations/music/music_sources_page.dart'),
        ),
        contains(
          // compactCode 去掉了全部空白，期望串也不能带空格。
          "if(isMusicPluginSourcesAvailable)item('music_sources_add_plugin',",
        ),
      );
      // 音乐页的推荐 / 合并搜索 / 我的歌单 / 「来源」页：在线来源统一经
      // loadMusicOnlineSources 读取，插件列表只在门后读取。
      expect(
        compactCode(
          read('lib/src/pages/implementations/music/music_sources_page.dart'),
        ),
        contains(
          'if(isMusicPluginSourcesUsable){'
          'for(finalInstalledMusicPluginpinawaitapp.musicHost.musicPluginManager.list()){',
        ),
      );
      expect(
        compactCode(
          read('lib/src/pages/implementations/music/music_library_page.dart'),
        ),
        allOf(
          contains('awaitloadOrderedMusicOnlineSources(_app);'),
          isNot(contains('musicPluginManager.list()')),
        ),
      );
      // 插件曲目的播放项会随队列 / 历史恢复到 iOS：取流装配点与歌词来源都挂在门后，没装配时
      // resolveMusicPluginStream 按不可播放处理。
      final String music = compactCode(read('lib/src/models/music_host.dart'));
      final String app = compactCode(
        read('lib/src/sync/sync_host_assembly.dart'),
      );
      expect(
        music,
        contains('if(isMusicPluginSourcesUsable){musicPluginPlaybackHost='),
      );
      expect(music, contains('pluginLyrics:isMusicPluginSourcesUsable?'));
      // 中继只在本机跑不了插件时装配；替别人代跑只在本机自己能跑时接线。
      expect(
        music,
        contains('relay:_musicPluginRelay=isMusicPluginRelayClient?'),
      );
      expect(
        app,
        contains(
          'pluginRelayHost:HostProvided<InterconnectPluginRelayHost?Function()>('
          '()=>isMusicPluginSourcesAvailable?',
        ),
      );
      expect(
        compactCode(
          read('lib/src/media/music/plugin_client/music_plugins.dart'),
        ),
        contains(
          'if(ref==null||host==null){throwconstMusicPluginStreamUnavailable(',
        ),
      );
    });

    test('iOS 伞形静态库不编入插件运行时（JS 引擎）', () {
      expect(
        read('../native/fushi_ios_umbrella/Cargo.toml'),
        contains(
          'fushi_music = { path = "../fushi_music", default-features = false }',
        ),
      );
      final String crate = read('../native/fushi_music/Cargo.toml');
      expect(crate, contains('default = ["plugin"]'));
      expect(
        crate,
        contains(
          'rquickjs = { version = "0.14", default-features = false, '
          'features = ["parallel"], optional = true }',
        ),
        reason: 'JS 引擎只能经 plugin 特性带入。',
      );
    });
  });

  group('Tracking plugins (trackingPlugins)', () {
    test('the gate is only in tracking_plugin_gate.dart and the app model '
        'creates the manager behind it', () {
      final String gate = compactCode(
        read('lib/src/media/tracking/tracking_plugin_gate.dart'),
      );
      expect(
        gate,
        contains(
          'boolgetisTrackingPluginsAvailable=>'
          'StoreRestrictedCapability.trackingPlugins.isAvailable&&'
          '(trackingPluginFeature.orNull?.runtimeSupported??false);',
        ),
      );
      expect(gate, isNot(contains('Platform.isIOS')));
      expect(
        compactCode(read('lib/src/models/app_model.dart')),
        contains('if(!isTrackingPluginsAvailable)returnnull;'),
      );
    });

    test('which implementation serves Bangumi is decided once, next to the '
        'gate (bundled plugin where plugins run, built-in Dart elsewhere)', () {
      final String gate = compactCode(
        read('lib/src/media/tracking/tracking_plugin_gate.dart'),
      );
      expect(
        gate,
        contains('boolgetisBangumiServedByPlugin=>isTrackingPluginsAvailable;'),
      );
      // The app asks it once, where the tracking service is assembled: the
      // service then serves `bangumi` with the built-in Dart provider or
      // only with the bundled plugin, and every consumer follows the service.
      final String appModel = compactCode(
        read('lib/src/models/app_model.dart'),
      );
      expect(appModel, contains('builtInBangumi:!isBangumiServedByPlugin,'));
      final List<String> askers = <String>[
        for (final SourceFile entity in dartSourcesUnder('lib'))
          if (!entity.path.endsWith(
                'media/tracking/tracking_plugin_gate.dart',
              ) &&
              RegExp(
                r'^(?!\s*///).*\bisBangumiServedByPlugin\b',
                multiLine: true,
              ).hasMatch(entity.text))
            entity.path,
      ];
      expect(askers, <String>['lib/src/models/app_model.dart']);
      final List<String> offenders = <String>[
        for (final FileSystemEntity entity in Directory(
          'lib/src/media/tracking',
        ).listSync(recursive: true))
          if (entity is File &&
              entity.path.endsWith('.dart') &&
              entity.readAsStringSync().contains('Platform.isIOS'))
            entity.path,
      ];
      expect(offenders, isEmpty);
    });
  });

  group('Aidoku 已从本仓整体移除', () {
    test('Dart 功能层（运行时 / 仓库 / 安装包 / 源浏览）不再存在', () {
      expect(
        Directory('lib/src/media/manga/aidoku').existsSync(),
        isFalse,
        reason:
            'Aidoku 的 Dart 功能层已整体删除；目录回来就意味着有人在把「运行时加载 '
            '第三方 WASM 源」这条能力接回来，必须先过 onlineMangaSource 合规门。',
      );
      final List<String> offenders = <String>[
        for (final SourceFile entity in dartSourcesUnder('lib'))
          if (entity.text.contains('package:fushi/src/media/manga/aidoku/'))
            entity.path,
      ];
      expect(offenders, isEmpty);
      expect(
        Directory('../native/aidoku_runtime').existsSync(),
        isFalse,
        reason: 'Rust 宿主源码随 iOS / macOS 宿主一并移除。',
      );
    });

    test('iOS 原生侧不再构建 / 链接 / 桥接 Aidoku runtime', () {
      final String pbxproj = read('ios/Runner.xcodeproj/project.pbxproj');
      expect(
        pbxproj.toLowerCase(),
        isNot(contains('aidoku')),
        reason:
            'build phase、AIDOKU_RUNTIME_* 变量与链接输入必须一并消失；'
            '只删 build phase 会留下一个链不到东西的 archive 输入。',
      );

      expect(
        read('ios/Runner/AppDelegate.swift').toLowerCase(),
        isNot(contains('aidoku')),
      );
      expect(
        read('ios/Runner/Runner-Bridging-Header.h'),
        isNot(contains('fushi_aidoku')),
      );
      expect(
        File('ios/build_aidoku_runtime.sh').existsSync(),
        isFalse,
        reason:
            '构建脚本留着，下一个人只要在 pbxproj 里加回一条 build phase '
            '就能把解释器重新塞进包里。',
      );
    });

    // 一份 setup-fushi-native 同时包含 Windows 和 macOS 两条目标分支。
    // 按调用方给的 platform 和实际 runner 判断；构建产物必须核对 P2P 的 ABI。
    test('装配 Apple Rust target 的 job 必须链接 fushi_p2p，且全程不构建 Aidoku', () {
      const String setup = './.github/actions/setup-fushi-native';
      final List<YamlMap> native = actionDirectSteps(setup, null);
      final YamlMap plan = native.singleWhere(
        (YamlMap step) => step['id'] == 'plan',
      );
      expect(plan['env']['PLATFORM'], r'${{ inputs.platform }}');
      expect(plan['run'], contains(r'case "$RUNNER_OS/$PLATFORM" in'));
      expect(
        plan['run'],
        contains('macOS/macos) target=aarch64-apple-darwin ;;'),
      );
      expect(
        plan['run'],
        contains('Windows/windows) target=x86_64-pc-windows-msvc ;;'),
      );
      expect(
        native.singleWhere(
          (YamlMap s) => s['uses'] == './.github/actions/setup-fushi-rust',
        )['with']['targets'],
        r'${{ steps.plan.outputs.target }}',
      );

      for (final String file in [
        'build-multiplatform.yml',
        'release-desktop.yml',
      ]) {
        final YamlMap entry = workflowYaml(file);
        expect(
          entry.toString().toLowerCase(),
          isNot(contains('aidoku')),
          reason: file,
        );
        final Set<String> appleJobs = <String>{};
        for (final String job
            in (entry['jobs'] as YamlMap).keys.cast<String>()) {
          final YamlMap build = workflowJob(file, job);
          final List<YamlMap> steps = workflowSteps(file, job);
          final String scope = '$file/$job';
          expect(
            [build, ...steps].join('\n').toLowerCase(),
            isNot(contains('aidoku')),
            reason: scope,
          );
          final bool apple = steps.any((YamlMap step) {
            if (step['uses'] == setup) {
              expect(step['with']['platform'], job, reason: scope);
              return job == 'macos';
            }
            // 这一步的 target 已按 setup 的实参判定。其余步骤包含 Apple 三元组都要核对。
            if (identical(step, plan)) return false;
            return step.toString().contains(RegExp('apple-ios|apple-darwin'));
          });
          if (!apple) continue;
          appleJobs.add(job);
          expect(
            build['runs-on'],
            job == 'ios' ? equals('xcode-27') : startsWith('macos-'),
            reason: scope,
          );
          expect(
            workflowRuns(file, job),
            contains('native/fushi_p2p/verify_abi.sh'),
            reason: scope,
          );
        }
        expect(appleJobs, {'macos', 'ios'}, reason: file);
      }
    });

    test('macOS 侧的 Aidoku 宿主也已整条移除', () {
      // 曾是反向断言「不要顺手把 macOS 也删了」；macOS 宿主随后按同一口径移除，
      // 这里改钉新事实：两条 macOS workflow 不再打 runtime 进 bundle，发布包里
      // 不带 WASM 解释器。
      for (final String path in <String>[
        '../.github/workflows/build-multiplatform.yml',
        '../.github/workflows/release-desktop.yml',
      ]) {
        final String file = path.split('/').last;
        final String workflow = [
          workflowYaml(file),
          ...allWorkflowSteps(file),
        ].join('\n');
        expect(workflow, isNot(contains('tool/aidoku/')));
        expect(workflow, isNot(contains('aidoku_runtime')));
        // 这里曾禁 `apple-darwin`：当时 macOS Rust target 只为 Aidoku runtime 而装。
        // 现在 native/fushi_anki_sync（Anki 同步 helper）正当地需要 universal macOS
        // 构建，按 target 三元组禁会误伤它；改成直接禁任何 Aidoku 提及，边界不变。
        expect(
          workflow.toLowerCase(),
          isNot(contains('aidoku')),
          reason: '$path 又出现了 Aidoku 相关构建步骤；macOS / iOS 的 Aidoku 宿主已整条移除。',
        );
      }
      expect(Directory('../tool/aidoku').existsSync(), isFalse);
      expect(
        File('../native/aidoku_runtime/src/main.rs').existsSync(),
        isFalse,
      );
    });
  });

  group('外部打赏入口由 externalDonation 门控', () {
    test('设置页的 GitHub Sponsors / Ko-fi 两项都委托 externalDonation', () {
      final DartSource sysSchema = DartSource.file(
        'lib/src/settings/settings_schema_system.dart',
      );
      for (final String id in <String>[
        'system.github_sponsors',
        'system.ko_fi',
      ]) {
        final Expression itemExpr =
            callsNamed(sysSchema.unit, 'SettingsActionItem').singleWhere((
              Expression c,
            ) {
              final Expression? idArg = namedArgumentOf(c, 'id');
              return idArg is SimpleStringLiteral && idArg.value == id;
            });
        final Expression? visibleArg = namedArgumentOf(itemExpr, 'visible');
        expect(
          visibleArg != null ? compactCode(sysSchema.code(visibleArg)) : '',
          '(_)=>StoreRestrictedCapability.externalDonation.isAvailable',
          reason: '$id 在 iOS 上会触发 App Store 3.1.1 拒审（外部打赏）。',
        );
      }
    });

    test('外部打赏链接常量只在设置 schema 里被引用（新入口必须过同一道门）', () {
      final List<String> offenders = <String>[];
      for (final SourceFile e in dartSourcesUnder('lib')) {
        final String normalized = e.path;
        if (normalized.endsWith('lib/src/utils/misc/official_links.dart') ||
            normalized.endsWith(
              'lib/src/settings/settings_schema_system.dart',
            )) {
          continue;
        }
        final String src = e.text;
        if (src.contains('kGitHubSponsorsUrl') ||
            src.contains('kKoFiUrl') ||
            src.contains('ko-fi.com') ||
            src.contains('github.com/sponsors')) {
          offenders.add(normalized);
        }
      }
      expect(offenders, isEmpty);
    });
  });

  group('蓝光 AACS 解密由 aacsDecryption 门控', () {
    test('app 按合规判据交出解密实现，没装过装配的 isolate 一律不解密', () {
      expect(
        compactCode(read('lib/src/engine_bindings.dart')),
        contains(
          'StoreRestrictedCapability.aacsDecryption.isAvailable'
          '?discDecryptionFeature.orNull?.createStreamDecryption():null;',
        ),
      );
      final String bindings = compactCode(
        read(
          '../packages/fushi_engine/lib/foundation/engine_host_bindings.dart',
        ),
      );
      expect(bindings, contains('requiredthis.blurayStreamDecryption,'));
      expect(
        bindings,
        contains(
          'blurayStreamDecryption:constHostNotApplicable(_kUninstalled),',
        ),
        reason: '没装过装配的 isolate：不解密、不下载 KEYDB。',
      );
      expect(
        bindings,
        contains('blurayStreamDecryption=constHostNotApplicable('),
        reason: '转发给后台 isolate 的装配不带解密实现',
      );
      final String session = compactCode(
        read(
          '../packages/fushi_engine/lib/media/video/bluray/'
          'aacs_media_session.dart',
        ),
      );
      expect(
        session,
        contains(
          'if(decryption==null)throwBlurayEncryptedStreamException(path);',
        ),
        reason: '没有实现时如实报加密。',
      );
      // 密钥查找 / 下载只在受限实现里，会话自己碰不到。
      expect(session, isNot(contains('aacs_configuration.dart')));
    });
  });
}
