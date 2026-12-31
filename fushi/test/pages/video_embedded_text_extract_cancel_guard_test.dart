// tests-for-changes: fushi/lib/src/pages/implementations/video_fushi/**
// BUG-4838：内封文本字幕整轨抽取要读完整个容器，慢盘上可以跑几分钟。退页 / 换集后
// 不能让它在后台继续把旧文件读完——取消信号必须接到播放页与播放器的生命周期上
// （与图形字幕整轨抽取 `_cancelGraphicSubtitleOcr` / `_cancelGraphicTimingFetch` 同一机制）。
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

  group('播放页', () {
    test('换了视频源时撤掉旧视频的抽取（保留新当前集那份）', () {
      expect(
        hasStatement(
          state('_applyLoad'),
          'if (clipExportSourceChanged) _cancelEmbeddedSubtitleExtracts(videoPath);',
        ),
        isTrue,
      );
    });

    test('退页时全撤', () {
      final String dispose = state('dispose').toSource();
      expect(dispose, contains('_cancelEmbeddedSubtitleExtracts();'));
    });

    test('预热（当前集 + 下一集）、主 / 副字幕切换、恢复路径都带取消信号', () {
      for (final (String method, String path) in [
        ('_applyLoad', 'videoPath'),
        ('_prewarmNextEpisodeSubtitleCache', 'path'),
      ]) {
        final MethodInvocation call =
            callsNamed(state(method), 'prewarmEmbeddedSubtitleCache').single
                as MethodInvocation;
        expect(
          namedArgumentNodes(call, 'cancel').single.toSource(),
          '_embeddedSubtitleExtractCancelFor($path)',
        );
        expect(call.argumentList.arguments.first.toSource(), path);
      }
      for (final String method in [
        '_selectSubtitleSource',
        '_selectSecondarySubtitleSource',
      ]) {
        final MethodInvocation call =
            callsNamed(subtitle(method), 'loadSubtitleCueResult')
                .whereType<MethodInvocation>()
                .where((c) => namedArgumentNodes(c, 'cancel').isNotEmpty)
                .single;
        expect(call.argumentList.arguments.take(3).map((a) => a.toSource()), [
          'source',
          'videoPath',
          'bookUid',
        ]);
        expect(
          namedArgumentNodes(call, 'cancel').single.toSource(),
          '_embeddedSubtitleExtractCancelFor(videoPath)',
        );
      }
      // 恢复路径两处解析都经载入链 helper；helper 的内嵌分支带取消信号（外挂档
      // 只读一个文件，无需取消）。
      // 恢复本行选择（导入字幕捷径 + 精确匹配的源）与沿用兄弟集选择共用
      // _loadChosenSubtitleForLoad 加载选定的源（BUG-5464）。
      final String restore = state('_restorePersistedSubtitle').toSource();
      final String chosen = state('_loadChosenSubtitleForLoad').toSource();
      expect('_loadCuesForSourceInLoad('.allMatches(restore).length, 1);
      expect('_loadChosenSubtitleForLoad('.allMatches(restore).length, 1);
      expect('_loadCuesForSourceInLoad('.allMatches(chosen).length, 1);
      final String inherit = state('_restoreInheritedSubtitle').toSource();
      expect('_loadChosenSubtitleForLoad('.allMatches(inherit).length, 1);
      for (final String body in <String>[restore, chosen, inherit]) {
        expect(body, isNot(contains('loadCuesForSource(')));
      }
      final String inLoad = state('_loadCuesForSourceInLoad').toSource();
      expect(
        inLoad,
        contains('cancel: _embeddedSubtitleExtractCancelFor(videoPath)'),
      );
    });

    test('撤销时完成 Completer 并从表里移除', () {
      final String cancelAll = subtitle(
        '_cancelEmbeddedSubtitleExtracts',
      ).toSource();
      expect(cancelAll, contains('_cancelEmbeddedSubtitleExtractFor(path)'));
      final String cancel = subtitle(
        '_cancelEmbeddedSubtitleExtractFor',
      ).toSource();
      expect(cancel, contains('cancel.complete()'));
      expect(cancel, contains('_embeddedSubtitleExtractCancels.remove('));
    });
  });

  group('播放器控制器', () {
    test('每次 load 轮换取消信号（换片撤掉上一片的自动抽取）', () {
      final FunctionBody load = player('load');
      final Statement cancel = statementsMatching(
        load,
        '_cancelEmbeddedTextExtract();',
      ).single;
      final Statement renew = statementsMatching(
        load,
        '_embeddedTextExtractCancel = Completer<void>();',
      ).single;
      final Statement reset = statementsMatching(
        load,
        '_audioOutputRecovery.reset();',
      ).single;
      expect(cancel.offset, lessThan(renew.offset));
      expect(renew.offset, lessThan(reset.offset));
    });

    test('dispose 与释放媒体句柄都撤销', () {
      final String dispose = player('dispose').toSource();
      expect(dispose, contains('_cancelEmbeddedTextExtract();'));
      final String release = player('_releaseMediaHandles').toSource();
      expect(release, contains('_cancelEmbeddedTextExtract();'));
    });

    test('自动抽取把取消信号交给加载协调器', () {
      final String auto = player('_loadEmbeddedSubtitleIfNeeded').toSource();
      expect(auto, contains('cancel: _embeddedTextExtractCancel?.future'));
      expect(
        auto.contains('parsed 0 cues'),
        isFalse,
        reason: '日志按真实失败原因写，不再一律说「解析出 0 条」',
      );
      expect(auto, contains('result.cueFailure?.name'));
    });
  });
}
