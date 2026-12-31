import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// 远端没有本机视频路径，字幕菜单仍能打开，选轨也不能写入本机库。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  test('远端模式在字幕菜单不被 videoPath==null 早返回卡死，直接开设置面板「字幕」分类', () {
    final BlockFunctionBody body =
        page.body('_showSubtitleSourceMenu') as BlockFunctionBody;
    expect(
      countExpressions(body, '!_driver.hasDeviceVideoFile'),
      greaterThan(0),
    );
    final Expression settings = callsNamed(body, '_showPlayerSettings').single;
    expect(
      namedArgumentOf(settings, 'initialCategory')?.toSource(),
      "'subtitle'",
    );
    expect(settings.parent?.parent, same(body.block));
    expect(
      nodesOf<ReturnStatement>(
        body,
      ).where((ReturnStatement r) => r.offset < settings.offset),
      isEmpty,
    );
    expect(
      callsNamed(body, '_subtitleSourcesForMenu'),
      isEmpty,
      reason: 'BUG-939：控制条按钮不应再自行枚举字幕源',
    );
  });

  test('字幕轨切换区远端分支提供 关闭 / host 字幕 / 本地导入', () {
    expect(
      page.declarationCode('_buildSubtitleTrackRows'),
      contains('Widget _buildSubtitleTrackRows('),
    );
    const String route = '_RemoteSubtitleRoute';
    expect(
      callsNamed(
        page.body('turnOffPrimary', owner: route),
        '_clearRemoteSubtitle',
      ),
      isNotEmpty,
    );
    expect(
      callsNamed(
        page.body('pickAndImportPrimary', owner: route),
        '_pickAndImportRemoteSubtitle',
      ),
      isNotEmpty,
    );
    expect(
      countExpressions(
        page.body('_remoteDefaultSubtitleTitle'),
        't.video_subtitle_remote_host',
      ),
      1,
    );
    expect(
      countExpressions(
        page.body('_remoteSubtitleFileRows'),
        '_episode.remoteSubtitlePath',
      ),
      1,
    );
  });

  test(
    'remote menu enumerates embedded text tracks from streamurl and downloads by stream index',
    () {
      expect(
        hasAssignment(
          page.body('_loadRemoteStream'),
          'seq.state.remoteEmbeddedSubtitleTracks',
          'urls.embeddedSubtitleTracks',
        ),
        isTrue,
      );
      final FunctionBody rows = page.body('_remotePrimarySubtitleRows');
      expect(
        countExpressions(rows, '_episode.remoteEmbeddedSubtitleTracks'),
        greaterThan(0),
      );
      expect(
        countExpressions(rows, 'track.isText'),
        greaterThan(0),
        reason:
            'graphic tracks must be filtered or disabled, never faked as text',
      );
      expect(callsNamed(rows, '_applyRemoteEmbeddedSubtitle'), isNotEmpty);
      final Expression extract = callsNamed(
        page.body('_applyRemoteEmbeddedSubtitle'),
        'extractEmbeddedTrack',
      ).single;
      expect(
        namedArgumentOf(extract, 'streamIndex')?.toSource(),
        'track.streamIndex',
      );
      final DartSource provider = DartSource.file(
        'lib/src/media/video/backend/video_subtitle_source_provider.dart',
      );
      final Expression request = callsNamed(
        provider.body('extractEmbeddedTrack'),
        'getRemoteVideoSubtitle',
      ).single;
      expect(
        namedArgumentOf(request, 'embeddedStreamIndex')?.toSource(),
        'streamIndex',
      );
    },
  );

  test('远端字幕应用路径仅内存（不写本地 VideoBookRepository 持久化）', () {
    final Set<String> names = identifiersIn(page.body('_applyRemoteSubtitle'));
    expect(names, isNot(contains('saveSubtitleSelection')));
    expect(names, isNot(contains('updateSubtitleSource')));
  });

  test('sidecar 和外挂字幕加载按扩展名路由到 async parser', () {
    for (final (String method, String path) in const <(String, String)>[
      ('_detectSidecar', 'sidecarPath'),
      ('_loadExternalSubtitleCues', 'path'),
    ]) {
      final FunctionBody body = page.body(method);
      expect(
        countExpressions(body, 'subtitleFormatForPath($path)'),
        greaterThan(0),
      );
      expect(
        callsNamed(body, 'parseSubtitleContentAsync').single.parent,
        isA<AwaitExpression>(),
      );
      expect(callsNamed(body, 'parseSubtitleContent'), isEmpty);
      expect(
        callsNamed(body, 'endsWith').map(
          (Expression e) => (e as MethodInvocation).argumentList.toSource(),
        ),
        isNot(contains("('.ass')")),
      );
    }
  });
}
