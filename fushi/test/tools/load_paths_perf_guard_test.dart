import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// 加载路径性能守卫（性能三轮优化第三轮）。这些都活在私有方法 / 启动序列上，
/// 无法用 widget 测试量时间，源码级是最强可落地层。
///
/// - 视频书库维护的封面路径自愈不再对每一行 stat（目录列一次成集合）。
/// - 视频页 / 首页 / 统计事实面的独立全表查询一次全部发出（Future.wait），
///   不再逐个串行 await。
/// - 三条字体链并发解析，WOFF/WOFF2 解码进后台 isolate。
/// - 批量加游戏的封面补取有界并行，不再无界 unawaited。
/// - 迁移归档 SHA-256 进后台 isolate。
void main() {
  String read(String rel) => File(rel).readAsStringSync();

  /// [signature] 起到该成员的收尾大括号；[topLevel] 的收尾在列 0。
  String methodBody(String src, String signature, {bool topLevel = false}) {
    final int start = src.indexOf(signature);
    expect(start, greaterThanOrEqualTo(0), reason: '找不到 $signature');
    final int end = src.indexOf(topLevel ? '\n}\n' : '\n  }\n', start);
    return src.substring(start, end < 0 ? src.length : end);
  }

  group('video shelf', () {
    final String maintenance = read(
      '../packages/fushi_engine/lib/media/video/library/video_library_maintenance.dart',
    );
    final String page = read(
      'lib/src/pages/implementations/home_video_page.dart',
    );

    test('repairMovedCoverPaths judges existence via one dir snapshot', () {
      final String body = methodBody(
        maintenance,
        'Future<int> repairMovedCoverPaths(',
      );
      expect(body.contains('_CoverDirSnapshot.take()'), isTrue);
      expect(
        body.contains('existsSync('),
        isFalse,
        reason: '每行一次同步 stat，书库大时整轮卡在网络盘上',
      );
      expect(maintenance.contains('class _CoverDirSnapshot'), isTrue);
    });

    test('returning from the player does not rerun the whole library load', () {
      final String open = methodBody(
        page,
        'Future<void> _open(VideoBookRow book, {int? playlistCollectionId}) async {',
      );
      expect(
        open.contains('_refreshAfterPlayback()'),
        isTrue,
        reason: '播放返回必须走窄刷新',
      );
      expect(
        open.contains('_refresh()'),
        isFalse,
        reason: '全量 _refresh 会重算 12 张与观看无关的表并拖起封面回填产线',
      );

      // 书库行（断点 / 完成时刻 / 字幕源 / 音轨）由读缓存按 uid 自己带到，窄刷新
      // 只剩「最近观看」那两张表。
      final int narrowAt = page.indexOf('void _refreshAfterPlayback()');
      expect(narrowAt, greaterThanOrEqualTo(0));
      final String narrow = page.substring(
        narrowAt,
        page.indexOf(';\n', narrowAt),
      );
      expect(
        narrow.contains('_loadWatchRecency()'),
        isTrue,
        reason: 'study_segments 驱动的「最近观看」会变',
      );
      expect(
        narrow.contains('_loadLibraryMaps('),
        isFalse,
        reason: '合集 / 刮削 / 元数据播放页一行都不写',
      );

      // 窄重载与全量重载必须给出同一份「最近观看」映射，否则排序随刷新来路漂移。
      final String recency = methodBody(
        page,
        'Future<void> _loadWatchRecency() async {',
      );
      expect(recency.contains('loadVideoWatchRecency('), isTrue);
      final String full = methodBody(
        page,
        'Future<void> _loadLibraryMapsInner(int requestGeneration)',
      );
      expect(full.contains('loadVideoWatchRecency('), isTrue);
      // 两条路径各记各的代，互不取消。
      expect(recency.contains('_watchRecencyRequestGeneration'), isTrue);
      expect(full.contains('_libraryMapsRequestGeneration'), isTrue);
    });

    test('_loadLibraryMapsInner issues its table reads concurrently', () {
      final String body = methodBody(
        page,
        'Future<void> _loadLibraryMapsInner(int requestGeneration)',
      );
      expect(body.contains('await Future.wait<Object?>('), isTrue);
      for (final String q in <String>[
        'db.getAllMediaCollections()',
        'db.getAllCollectionItems()',
        'db.getAllMediaImages()',
      ]) {
        expect(
          body.contains('await $q'),
          isFalse,
          reason: '$q 应先发出、后 await，不得串行 await 直接调用',
        );
      }
    });
  });

  group('dashboard / stat facts', () {
    test('loadStatFacts fans out its reads', () {
      final String src = read(
        '../packages/fushi_engine/lib/stats/stat_facts.dart',
      );
      // BUG-4960：读库 + 派生整体在后台 isolate 的 _loadStatFactsHere 里。
      final String body = methodBody(
        src,
        'Future<StatFacts> _loadStatFactsHere(',
        topLevel: true,
      );
      expect(body.contains('await Future.wait<Object?>('), isTrue);
      expect(body.contains('await db.getAllReadingStatistics()'), isFalse);
      expect(body.contains('await db.getStudySegments()'), isFalse);
    });

    test('_loadDashboardDataUnsafe fans out its reads', () {
      final String src = read(
        'lib/src/pages/implementations/home_dashboard_page.dart',
      );
      final String body = methodBody(
        src,
        'Future<void> _loadDashboardDataUnsafe(int generation) async {',
      );
      expect(body.contains('await Future.wait<Object?>('), isTrue);
      expect(body.contains('await db.getAllMediaImages()'), isFalse);
      expect(body.contains('await db.getAllCollectionItems()'), isFalse);
      // BUG-3034：合集归属只查本机条目（SQL 侧收窄），不再两次全表物化成员表。
      expect(body.contains('db.getLocalPrimaryCollectionMembership()'), isTrue);
      expect(body.contains('getPrimaryCollectionIdByEntry()'), isFalse);
      expect(body.contains('getAllCollectionItems()'), isFalse);
      // 游戏库与追踪状态与其余读同批并发发出（此前排在整批之后串行），
      // 且追踪状态只查一次（#3372 起追踪首页数据入口是 loadHomeSnapshot，
      // 取代旧的 loadStatus）。
      final String batch = body.substring(
        body.indexOf('await Future.wait<Object?>('),
        body.indexOf(']);', body.indexOf('await Future.wait<Object?>(')),
      );
      expect(batch.contains('gamesF'), isTrue);
      expect(batch.contains('trackingF'), isTrue);
      expect('loadHomeSnapshot()'.allMatches(body).length, 1);
      expect(body.contains('loadStatus()'), isFalse);
      // 重建首帧用上一轮快照（首页不保活，切回首页不再每次挂骨架等整批）。
      expect(body.contains('_snapshots[db] = snapshot;'), isTrue);
    });
  });

  group('startup', () {
    test('font targets resolve concurrently, web fonts decode off-thread', () {
      final String model = read('lib/src/models/app_model.dart');
      // 四条字体链（界面 / 字幕 / 游戏 / 复习卡片，BUG-3713 补上第四条）在同一个
      // Future.wait 里并发解析；按批次切片判，不依赖 dart format 把列表排成一行还是多行。
      const String waitHead = 'await Future.wait<Object?>(<Future<Object?>>[';
      final int waitAt = model.indexOf(waitHead);
      expect(waitAt, isNonNegative, reason: '字体链必须并发解析');
      final String batch = model.substring(
        waitAt,
        model.indexOf(']);', waitAt),
      );
      for (final String chain in <String>[
        'appFontsF',
        'subtitleFontF',
        'gameFontsF',
        'srsCardFontsF',
      ]) {
        expect(
          batch.contains(chain),
          isTrue,
          reason: '$chain 必须与其余字体链在同一批并发解析',
        );
      }
      final String loader = read('lib/src/models/app_font_loader.dart');
      expect(
        loader.contains('Future.wait<String?>('),
        isTrue,
        reason: '一条链内的条目并发解析',
      );
      expect(loader.contains('_inFlight'), isTrue, reason: '并发下同名家族只注册一次');
      expect(loader, contains('await FontFileHealth.loadSfnt('));
      final FunctionBody verify = DartSource.file(
        'lib/src/reader/font_file_health.dart',
      ).body('_loadVerified', owner: 'FontFileHealth');
      final List<MethodInvocation> decoders = nodesOf<MethodInvocation>(verify)
          .where(
            (MethodInvocation call) =>
                call.methodName.name == '_decodeAndCheck',
          )
          .toList();
      expect(decoders, isNotEmpty);
      for (final MethodInvocation decode in decoders) {
        final FunctionExpression? callback = decode
            .thisOrAncestorOfType<FunctionExpression>();
        expect(
          callback?.thisOrAncestorOfType<MethodInvocation>(),
          isA<MethodInvocation>().having(
            (MethodInvocation call) => call.methodName.name,
            'isolate runner',
            'runIsolateWithRoots',
          ),
          reason: 'WOFF/WOFF2 解码必须在后台 isolate 回调内执行',
        );
      }
    });

    test('main.dart runs the independent log/backend inits concurrently', () {
      final String main = read('lib/app_main.dart');
      // 按语法树取 _initialiseMain 里 `..parallel([...])` 的列表实参，
      // 不从原文抠（regex_declaration_body_guard_test）。
      final List<MethodInvocation> parallels = <MethodInvocation>[
        for (final MethodInvocation call in nodesOf<MethodInvocation>(
          DartSource.file('lib/app_main.dart').body('_initialiseMain'),
        ))
          if (call.methodName.name == 'parallel') call,
      ];
      expect(parallels, hasLength(1), reason: '_initialiseMain 里应只有一组并发初始化');
      final ListLiteral batch =
          parallels.single.argumentList.arguments.single as ListLiteral;
      final Set<String> tasks = <String>{
        for (final CollectionElement e in batch.elements)
          if (e is FunctionExpression && e.body is ExpressionFunctionBody)
            normalizeCode(
              (e.body as ExpressionFunctionBody).expression.toSource(),
            ),
      };
      for (final String task in <String>[
        'DebugLogService.instance.init()',
        'StudyDiagLog.instance.init()',
        'FushiDicts.preloadTransforms()',
        'ReaderEngineAssets.preload()',
        'foldNativeEvidence()',
      ]) {
        expect(
          tasks,
          contains(normalizeCode(task)),
          reason: '$task 没有进入同一组并发初始化',
        );
      }
      expect(main.contains('await DebugLogService.instance.init();'), isFalse);
      expect(main.contains('await foldNativeEvidence();'), isFalse);
    });
  });

  group('games / migration', () {
    test('batch game cover resolution is bounded', () {
      final String src = read('lib/src/mining/galgame_add_flow.dart');
      expect(src.contains('kGameCoverResolveConcurrency'), isTrue);
      final String body = methodBody(
        src,
        'Future<void> addGamesFromPaths(',
        topLevel: true,
      );
      expect(body.contains('unawaited(_autoCoverAllSilently('), isTrue);
      expect(
        body.contains(
          'for (final GalgameEntry entry in added) {\n'
          '    unawaited(_autoCoverSilently(',
        ),
        isFalse,
        reason: 'N 个无界 isolate 各抱一个 exe',
      );
    });

    test('archive sha256 runs in a background isolate', () {
      final String src = read('lib/src/migration/migration_manifest.dart');
      final String body = methodBody(
        src,
        'static Future<String> sha256OfFile(File file)',
      );
      expect(body.contains('runIsolateWithRoots('), isTrue);
    });
  });
}
