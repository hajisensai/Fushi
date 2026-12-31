import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// 源码守卫：切换内嵌字幕时，抽取期间必须有加载遮罩（BUG-104）。
///
/// 根因：内嵌字幕要从容器里 ffmpeg demux 抽取；27GB BluRay REMUX 这类大文件首次
/// 抽取可达 ~20s。原实现 `_selectSubtitleSource` 直接 `await loadCuesForSource`，
/// 底栏菜单一关、画面字幕没变、整段无任何反馈 → 用户读作「点了没切换过去」。
/// 修复：抽取前后包一层不可关的加载遮罩，并把抽取改为单趟全轨缓存（同视频后续切换
/// 瞬时命中）。
///
/// 反馈 ZTDA2WQJj4 之后：内封文本轨的整轨抽取在慢盘上一分钟以上，锁住整个菜单等于把
/// 用户关在里面。内封分支改成不锁菜单——借播放器解码即时出字，面板顶部挂一行「正在
/// 读取完整字幕」+ 停止按钮；外挂文件解析很快，仍用置灰面板的加载状态。「抽取期间必须
/// 有反馈、任何路径都要收起」这条不变。
///
/// 用源码扫描守卫：media_kit 在 headless test 跑不起来真视频 widget（与
/// [video_lookup_resume_static_test] / [video_mobile_controls_static_test] 同理），
/// 故断言源码层的遮罩配对与 try/finally 包裹结构。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  test('加载遮罩的 show/hide 配对更新同一个状态位', () {
    expect(
      hasAssignment(
        page.body('_showSubtitleLoadingOverlay'),
        '_subtitleLoadingShown',
        'true',
      ),
      isTrue,
    );
    expect(
      hasAssignment(
        page.body('_hideSubtitleLoadingOverlay'),
        '_subtitleLoadingShown',
        'false',
      ),
      isTrue,
    );
  });

  test('加载时禁用字幕行，并保留面板进度条和内封读取进度圈', () {
    final FunctionBody rows = page.body('_buildPlayerSubtitleTrackRows');
    expect(
      namedArgumentNodes(rows, 'enabled').map((Expression e) => e.toSource()),
      contains('!_subtitleLoadingShown'),
    );
    expect(callsNamed(rows, 'FushiLinearProgressIndicator'), isNotEmpty);
    expect(
      callsNamed(
        page.body('_embeddedTextFullLoadTile'),
        'FushiCircularProgressIndicator',
      ),
      isNotEmpty,
    );
  });

  for (final (String method, String field, String origin)
      in <(String, String, String)>[
        ('_selectSubtitleSource', '_primaryEmbeddedFullLoad', 'origin'),
        (
          '_selectSecondarySubtitleSource',
          '_secondaryEmbeddedFullLoad',
          'VideoSubtitlePickOrigin.player',
        ),
      ]) {
    test('$method：内封抽取显示可停止的读取行，外挂才锁面板，两者都在 finally 收起', () {
      final FunctionBody body = page.body(method);
      final List<Expression> loads = callsNamed(body, 'loadSubtitleCueResult');
      expect(loads, hasLength(2));
      final Expression embedded = loads.first;
      expect(
        normalizeCode(embedded.toSource()),
        startsWith('loadSubtitleCueResult(source,videoPath,bookUid,cancel:'),
      );
      final Expression started = namedArgumentOf(
        embedded,
        'onExtractionStarted',
      )!;
      final AssignmentExpression row = nodesOf<AssignmentExpression>(started)
          .singleWhere(
            (AssignmentExpression e) => e.leftHandSide.toSource() == field,
          );
      expect(row.operator.lexeme, '=');
      expect(
        row.rightHandSide.toSource(),
        startsWith('_EmbeddedTextFullLoad('),
      );
      final TryStatement extract = embedded
          .thisOrAncestorOfType<TryStatement>()!;
      expect(extract.body.end, greaterThan(embedded.end));
      expect(
        hasAssignment(extract.finallyBlock!, field, 'null'),
        isTrue,
        reason: '内封抽取退出时必须撤下对应的读取行',
      );

      final Expression show = callsNamed(
        body,
        '_showSubtitleLoadingOverlay',
      ).single;
      expect(namedArgumentOf(show, 'origin')?.toSource(), origin);
      expect(show.offset, greaterThan(extract.end), reason: '内封抽取期间不得锁菜单');
      final Expression external = loads.last;
      expect(
        sameCode(
          external.toSource(),
          'loadSubtitleCueResult(source,videoPath,bookUid)',
        ),
        isTrue,
      );
      final TryStatement parse = external.thisOrAncestorOfType<TryStatement>()!;
      expect(parse.offset, greaterThan(show.end));
      expect(parse.body.end, greaterThan(external.end));
      expect(
        hasStatement(parse.finallyBlock!, '_hideSubtitleLoadingOverlay();'),
        isTrue,
      );
    });
  }

  test('防重复弹出/错误 pop 的状态位', () {
    expect(
      page.declarationCode('_subtitleLoadingShown'),
      contains('bool _subtitleLoadingShown'),
    );
  });

  test('_applyLoad 成功打开视频后后台预抽文本内封字幕缓存（TODO-011）', () {
    final FunctionBody load = page.body('_applyLoad');
    final Statement seed = singleStatement(load, '_seedWarmPopup();');
    final Statement watch = singleStatement(
      load,
      '_ensureWatchTracker(controller, title);',
    );
    final Expression warm = callsNamed(
      load,
      'prewarmEmbeddedSubtitleCache',
    ).single;
    final IfStatement gate = warm.thisOrAncestorOfType<IfStatement>()!;
    expect(
      sameCode(
        gate.expression.toSource(),
        'videoPath != null && !controller.isBlurayNavigationSession',
      ),
      isTrue,
    );
    expect(gate.offset, greaterThan(seed.end));
    expect(gate.end, lessThan(watch.offset));
    expect(
      hasStatement(
        gate.thenStatement,
        'unawaited(prewarmEmbeddedSubtitleCache(videoPath, cancel: _embeddedSubtitleExtractCancelFor(videoPath)));',
      ),
      isTrue,
    );
    expect(
      hasStatement(
        page.body('_ensureWatchTracker'),
        'final (String uid, int episodeIndex) = _watchStatsIdentity;',
      ),
      isTrue,
    );
  });

  test('TODO-572: controller 内封字幕首载经协调器做就绪后重试，不退回弱判据/单次', () {
    final DartSource controller = DartSource.library(
      'lib/src/media/video/video_player_controller.dart',
    );
    final FunctionBody load = controller.body(
      'load',
      owner: 'VideoPlayerController',
    );
    final Expression after = callsNamed(
      load,
      '_afterLoadPlaybackStarted',
    ).single;
    expect(namedArgumentOf(after, 'player')?.toSource(), 'player');
    expect(namedArgumentOf(after, 'loadToken')?.toSource(), 'loadToken');
    final FunctionBody started = controller.body('_afterLoadPlaybackStarted');
    final Expression start = callsNamed(
      started,
      '_loadEmbeddedSubtitleIfNeeded',
    ).single;
    expect(namedArgumentOf(start, 'player')?.toSource(), 'player');
    expect(namedArgumentOf(start, 'loadToken')?.toSource(), 'loadToken');
    expect(hasStatement(started, 'unawaited(${start.toSource()});'), isTrue);
    final FunctionBody body = controller.body('_loadEmbeddedSubtitleIfNeeded');
    // 加载器可替换（用例注入），产品默认就是带就绪重试的那个。
    expect(
      controller
          .initializer(
            'embeddedSubtitleAutoLoader',
            owner: 'VideoPlayerController',
          )
          .toSource(),
      'loadDefaultTextEmbeddedSubtitleCuesWithReadinessRetry',
    );
    final Expression retry = callsNamed(
      body,
      'embeddedSubtitleAutoLoader',
    ).single;
    expect(
      namedArgumentOf(retry, 'waitForReady')?.toSource(),
      '() => _waitUntilSubtitleTracksReady(player)',
    );
    expect(
      namedArgumentOf(retry, 'isStillCurrent')?.toSource(),
      '() => _isCurrentLoad(player, loadToken)',
    );
    expect(callsNamed(body, 'loadDefaultTextEmbeddedSubtitleCues'), isEmpty);
  });
}
