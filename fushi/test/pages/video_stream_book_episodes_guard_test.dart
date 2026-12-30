import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// 源码守卫（拍板台 zGXhhMAglH）：有列表上下文的流媒体书（合集里的流媒体书 / 从 YouTube
/// 播放列表打开）接进选集面板后，**每集是一本独立的书、换集是换页**。
///
/// 数据层（列表拉取 / 映射）由 `stream_book_episodes_test.dart` 行为测试覆盖；这里钉住
/// 播放页里三条不变量，它们一旦被改回去不会有编译错误，只会悄悄坏掉用户数据：
/// * 远端键不随选集下标变：本页只播它自己那本书，`_currentEpisode` 只是它在列表里的位置，
///   拿它当远端集下标会把断点 / 字幕 / 调轴写到 `(book, 7)` 这种别的键上；
/// * 换集走换页，不走「同一远端换 episodeIndex」——流客户端只认它自己那一条 URL；
/// * 取流完成不能用取流下标（恒 0）覆盖列表维护的当前集（列表可能在取流途中才到）。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  test('远端键：每集一本书的列表交给后端按本书自己的 (bookUid, 0) 定', () {
    final Expression identity = variableInitializerIn(
      page.body('_openRemoteEpisode'),
      'identity',
    );
    expect(
      sameCode(
        identity.toSource(),
        'remote.episodeIdentity(index, bookUid: _activeBookUid, streamBookEpisodes: _streamBookEpisodes)',
      ),
      isTrue,
    );
  });

  test('换集：每集一本书的列表不走远端原地换流，按本地合集换页', () {
    final FunctionBody body = page.body('_switchEpisode');
    final Statement inPage = singleStatement(
      body,
      'if (await _driver.switchEpisodeInPage(index, intent: intent)) return;',
    );
    expect(
      hasStatement(
        page.body('switchEpisodeInPage', owner: '_RemoteStreamPlayerDriver'),
        'if (_state._streamBookEpisodes) return false;',
      ),
      isTrue,
    );
    final AwaitExpression target = nodesOf<AwaitExpression>(body).singleWhere(
      (AwaitExpression e) =>
          sameCode(e.toSource(), 'await _episodeTargetBookUid(index)'),
    );
    expect(target.offset, greaterThan(inPage.end));
    final Expression nextPage = callsNamed(body, 'VideoFushiPage').single;
    expect(nextPage.offset, greaterThan(target.end));
    expect(
      namedArgumentOf(nextPage, 'youtubePlaylistId')?.toSource(),
      '_streamBookYoutubePlaylistId',
      reason: '列表上下文随集交给下一页',
    );
  });

  test('取流完成不覆盖列表维护的当前集', () {
    expect(
      hasStatement(
        page.body('_loadRemoteStream'),
        'if (!_streamBookEpisodes) _currentEpisode = index;',
      ),
      isTrue,
    );
  });

  test('「换没换集」按书 + 播放集下标判，不按选集列表位置判', () {
    // 列表晚到或刷新重排会改变选集位置，不能使排队的制卡或重试失效。
    expect(
      page.arrowExpression('_playingEpisodeIndex').toSource(),
      '_streamBookEpisodes ? 0 : _currentEpisode',
    );
    expect(
      page.arrowExpression('_playingEpisodeScope').toSource(),
      r"'$_activeBookUid#$_playingEpisodeIndex'",
    );
    for (final CompilationUnit unit in page.units) {
      final String code = page.code(unit);
      expect(
        code,
        isNot(
          matches(
            RegExp(
              r'_currentEpisode\s*!=\s*(queuedEpisode|request\.|episode\b)',
            ),
          ),
        ),
        reason: '制卡排队 / 覆盖 / 重试的换集判据走 _playingEpisodeScope',
      );
      expect(code, isNot(contains(r"'$_activeBookUid#$_currentEpisode'")));
    }
    final FunctionBody reload = page.body('_reloadRemoteEpisode');
    expect(
      callsNamed(
        reload,
        'reload',
      ).map((Expression e) => receiverOf(e)?.toSource()),
      contains('_episodeSlot'),
    );
    expect(identifiersIn(reload), isNot(contains('_currentEpisode')));
  });

  test('列表在网页档 / 内置网页播放器 / 内核播放分流之前建', () {
    final FunctionBody init = page.body('_initVideo');
    final Statement load = singleStatement(
      init,
      'await _loadStreamBookEpisodes();',
    );
    final Expression split = callsNamed(
      init,
      'shouldOpenInWebVideoPlayer',
    ).single;
    expect(
      sameCode(
        split.toSource(),
        'shouldOpenInWebVideoPlayer(rootRegistry.localPathOrEmpty(row.videoPath))',
      ),
      isTrue,
    );
    expect(split.offset, greaterThan(load.end));
  });
}
