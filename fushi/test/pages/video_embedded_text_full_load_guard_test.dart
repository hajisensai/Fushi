// tests-for-changes: fushi/lib/src/pages/implementations/video_fushi/**
// 本地视频内封文本轨的整轨抽取（慢盘上一分钟以上，反馈 ZTDA2WQJj4）期间的播放页接线：
//  - 抽取期间先借播放器解码出字（桥），抽完换成完整列表；
//  - 不再用锁住整个字幕菜单的加载状态；用户可以停止读取、直接改选 / 关字幕；
//  - 慢的旧选择结束时按选择世代作废，不覆盖新选择；
//  - 下一集预热排在当前集读盘之后。
// 控制器侧的换装契约见 test/media/video/embedded_text_bridge_test.dart，引擎侧的排队见
// test/media/video/embedded_subtitle_disk_queue_test.dart；这里只钉页面接线（页面 State
// 起不了 libmpv，真 app 行为由 integration_test/video_embedded_text_subtitle_slow_extract_itest.dart 覆盖）。
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  final DartSource controller = DartSource.library(
    'lib/src/media/video/video_player_controller.dart',
  );
  FunctionBody state(String name) =>
      page.body(name, owner: '_VideoFushiPageState');
  FunctionBody subtitle(String name) =>
      page.body(name, owner: '_VideoSubtitle');
  FunctionBody player(String name) =>
      controller.body(name, owner: 'VideoPlayerController');

  group('主字幕手选内封文本轨', () {
    late String body;
    late FunctionBody selection;
    setUp(() {
      selection = subtitle('_selectSubtitleSource');
      body = selection.toSource();
    });

    test('抽取开始时装桥，抽完换装完整列表', () {
      final Expression started = namedArgumentNodes(
        selection,
        'onExtractionStarted',
      ).single;
      final Expression bridge = callsNamed(
        started,
        'beginEmbeddedTextBridge',
      ).single;
      final Expression complete = callsNamed(
        selection,
        'completeEmbeddedTextBridge',
      ).single;
      expect(complete.offset, greaterThan(bridge.offset));
    });

    test('内封分支不再上锁菜单的加载状态（只有外挂分支还用）', () {
      final int embeddedLoad = body.indexOf('onExtractionStarted:');
      final int overlay = body.indexOf('_showSubtitleLoadingOverlay(');
      expect(
        overlay,
        greaterThan(embeddedLoad),
        reason: '加载遮罩只能出现在内封分支之后的外挂分支里',
      );
      expect('_showSubtitleLoadingOverlay('.allMatches(body).length, 1);
    });

    test('选择世代：每次选择 +1，结束时世代变了就作废', () {
      expect(body, contains('chooseTrack(VideoTrackLine.primarySubtitle)'));
      expect(body, contains('selectSeq.isCurrent'));
      final int seqCheck = body.indexOf('? !stillChosen()');
      final int apply = body.indexOf('completeEmbeddedTextBridge(');
      expect(seqCheck, isNonNegative);
      expect(apply, greaterThan(seqCheck), reason: '先判世代再应用结果');
    });

    test('完整列表失败但桥在：保留播放器解码的字幕，不报「加载失败」', () {
      final int failure = body.indexOf('if (result.isFailure) {');
      final int live = body.indexOf('video_subtitle_full_load_failed_live');
      final int error = body.indexOf('_subtitleFailureMessage(failure');
      expect(failure, isNonNegative);
      expect(live, greaterThan(failure));
      expect(error, greaterThan(live), reason: '有桥时先走保留分支');
    });
  });

  group('关字幕 / 删档 / 副字幕', () {
    test('关字幕与删档推进主字幕世代、撤下读取行', () {
      for (final String sig in <String>[
        '_selectSubtitleOff',
        '_forgetDeletedSubtitleSelection',
      ]) {
        final String body = subtitle(sig).toSource();
        expect(
          body,
          contains('chooseTrack(VideoTrackLine.primarySubtitle)'),
          reason: sig,
        );
        expect(body, contains('_primaryEmbeddedFullLoad = null'), reason: sig);
      }
    });

    test('副字幕内封轨：不锁菜单、按世代作废、停止不当失败', () {
      final String body = subtitle('_selectSecondarySubtitleSource').toSource();
      expect(body, contains('chooseTrack(VideoTrackLine.secondarySubtitle)'));
      final int embeddedLoad = body.indexOf('onExtractionStarted:');
      final int overlay = body.indexOf('_showSubtitleLoadingOverlay(');
      expect(embeddedLoad, isNonNegative);
      expect(overlay, greaterThan(embeddedLoad));
      expect(body, contains('SubtitleCueLoadFailure.extractionCancelled'));
      final String off = subtitle('_selectSecondarySubtitleOff').toSource();
      expect(off, contains('chooseTrack(VideoTrackLine.secondarySubtitle)'));
    });
  });

  group('停止读取', () {
    test('撤掉页面与播放器自动加载对这个视频的全部等待', () {
      final String body = subtitle('_cancelEmbeddedTextFullLoad').toSource();
      expect(body, contains('_cancelEmbeddedSubtitleExtractFor(videoPath)'));
      expect(body, contains('cancelEmbeddedTextAutoLoadExtract()'));
    });

    test('读取行带停止按钮，挂在字幕分类顶部', () {
      expect(
        countExpressions(
          subtitle('_buildSubtitleTrackRows'),
          '_driver.subtitleTrackRows(context, controller)',
        ),
        1,
      );
      expect(
        countExpressions(
          page.body('subtitleTrackRows', owner: '_PlayerVideoPlaybackDriver'),
          '_state._buildPlayerSubtitleTrackRows(context, controller)',
        ),
        1,
      );
      final FunctionBody rows = subtitle('_buildPlayerSubtitleTrackRows');
      for (final bool secondary in [false, true]) {
        expect(
          countExpressions(
            rows,
            '_embeddedTextFullLoadTile(load, secondary: $secondary)',
          ),
          1,
        );
      }
      final String tile = subtitle('_embeddedTextFullLoadTile').toSource();
      expect(tile, contains('onPressed: _cancelEmbeddedTextFullLoad'));
    });

    test('换集撤掉旧视频的读取行与排队的预热记号', () {
      final String body = subtitle(
        '_cancelEmbeddedSubtitleExtractFor',
      ).toSource();
      expect(body, contains('_lastPrewarmedEpisodePath = null'));
      final String all = subtitle('_cancelEmbeddedSubtitleExtracts').toSource();
      expect(all, contains('_primaryEmbeddedFullLoad = null'));
      expect(all, contains('_secondaryEmbeddedFullLoad = null'));
    });
  });

  group('自动加载与预热', () {
    test('控制器自动加载：抽取开始装桥并通知页面，期间换过源则作废', () {
      final String auto = player('_loadEmbeddedSubtitleIfNeeded').toSource();
      expect(auto, contains('beginEmbeddedTextBridge('));
      expect(auto, contains('onEmbeddedSubtitleAutoLoadPending?.call('));
      expect(auto, contains('turn.superseded'));
      expect(auto, contains('isEmbeddedTextBridgeLive(bridgeToken)'));
      expect(auto, contains('completeEmbeddedTextBridge('));
    });

    test('按文件夹匹配：找到了才领选择票，没找到不作废自动字幕', () {
      final FunctionBody match = subtitle('_applySubtitleFolderMatch');
      expect(callsNamed(match, 'chooseTrack'), isEmpty);
      final int mark = callsNamed(match, 'choiceMark').first.offset;
      final int scan = callsNamed(match, '_matchSubtitleFolder').single.offset;
      expect(mark, lessThan(scan));
      expect(callsNamed(match, 'choiceMark'), hasLength(2));
    });

    test('音轨：占槽先于切轨，切上了才记忆（经 AudioTrackChoiceCommit）', () {
      final FunctionBody select = page.body(
        '_selectAudioTrack',
        owner: '_VideoAudioTrack',
      );
      expect(
        callsNamed(select, 'land').single.offset,
        lessThan(callsNamed(select, 'selectAudioTrack').single.offset),
      );
      final int commit = callsNamed(select, 'choose').single.offset;
      for (final String call in <String>[
        'selectAudioTrack',
        'rememberAudioTrack',
      ]) {
        expect(callsNamed(select, call).single.offset, greaterThan(commit));
      }
    });

    test('页面接上自动加载的读取通知', () {
      expect(
        hasAssignment(
          state('_applyLoad'),
          'controller.onEmbeddedSubtitleAutoLoadPending',
          '_handleEmbeddedSubtitleAutoLoadPending',
        ),
        isTrue,
      );
      expect(
        hasAssignment(
          state('_applyLoad'),
          'controller.onEmbeddedSubtitleAutoLoadLive',
          '_handleEmbeddedSubtitleAutoLoadLive',
        ),
        isTrue,
      );
      // 还在等轨表时没有东西在显示：标记只在真显示之后写。
      expect(
        state('_handleEmbeddedSubtitleAutoLoadPending').toSource(),
        isNot(contains('_currentSubtitleSource')),
      );
      expect(
        state('_handleEmbeddedSubtitleAutoLoadLive').toSource(),
        contains('_currentSubtitleSource = source.toPersistedValue()'),
      );
    });

    test('下一集预热走后台排队', () {
      final String body = state('_prewarmNextEpisodeSubtitleCache').toSource();
      expect(body, contains('background: true'));
    });
  });
}
