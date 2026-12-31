// BUG-3103：选中图形字幕后重开视频，图形字幕不能被库里残留的旧 cue 顶掉。
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_subtitle_restore_plan.dart';
import 'package:fushi_audio/fushi_audio.dart';

import '../../helpers/dart_decl_ast.dart';

AudioCue _cue(String text, int start) => AudioCue()
  ..bookKey = 'video/1'
  ..chapterHref = 'video://default'
  ..sentenceIndex = 0
  ..textFragmentId = ''
  ..text = text
  ..startMs = start
  ..endMs = start + 1000
  ..audioFileIndex = 0;

void main() {
  final List<AudioCue> stale = <AudioCue>[_cue('旧的文本字幕', 0)];

  test('重解析出图形轨：清掉库里的旧 cue，把图形轨序号交给播放器渲染', () {
    final SubtitleLoadPlan plan = mergeRestoredEmbeddedSubtitle(
      cachedCues: stale,
      persisted: 'embedded:1',
      restored: (
        persisted: 'embedded:1',
        cues: const <AudioCue>[],
        graphicStreamIndex: 1,
      ),
    );
    expect(plan.cues, isEmpty, reason: '旧文本 cue 不能盖在图形字幕上');
    expect(plan.graphicStreamIndex, 1);
    expect(plan.externalSubtitle, 'embedded:1');
  });

  test('重解析出文本轨：用重解析的 cue（带 ASS 样式）', () {
    final List<AudioCue> fresh = <AudioCue>[_cue('新', 0)];
    final SubtitleLoadPlan plan = mergeRestoredEmbeddedSubtitle(
      cachedCues: stale,
      persisted: 'embedded:0',
      restored: (
        persisted: 'embedded:0',
        cues: fresh,
        graphicStreamIndex: null,
      ),
    );
    expect(plan.cues, same(fresh));
    expect(plan.graphicStreamIndex, isNull);
  });

  test('重解析失败：保留库里的 cue（仅缺样式不缺内容）', () {
    final SubtitleLoadPlan plan = mergeRestoredEmbeddedSubtitle(
      cachedCues: stale,
      persisted: 'embedded:0',
      restored: null,
    );
    expect(plan.cues, same(stale));
    expect(plan.externalSubtitle, 'embedded:0');
    expect(plan.graphicStreamIndex, isNull);
  });

  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  test('视频页接线：重解析分支走 mergeRestoredEmbeddedSubtitle 并透传图形轨', () {
    final FunctionBody load = page.body('_loadSingle');
    expect(callsNamed(load, 'mergeRestoredEmbeddedSubtitle'), isNotEmpty);
    expect(
      hasAssignment(load, 'graphicStreamIndex', 'plan.graphicStreamIndex'),
      isTrue,
    );
    expect(
      nodesOf<IfStatement>(load).any(
        (IfStatement s) => sameCode(
          s.expression.toSource(),
          '!subtitleExplicitlyOff && cues.isEmpty && graphicStreamIndex == null',
        ),
      ),
      isTrue,
    );
  });

  test('选中图形轨：播放列表里的一集也清掉库里的 cue', () {
    final FunctionBody select = page.body('_selectSubtitleSource');
    final Statement graphic = nodesOf<IfStatement>(select)
        .singleWhere(
          (IfStatement s) =>
              s.expression.toSource() == 'source.isGraphicEmbedded',
        )
        .thenStatement;
    final Expression save = callsNamed(graphic, '_savePrimarySubtitle').single;
    expect(
      namedArgumentOf(save, 'replaceStoredCues')?.toSource(),
      'true',
      reason: '只写源指针会把旧 cue 留在库里，重开时顶掉图形字幕',
    );
    expect(
      save.end,
      lessThan(statementsMatching(graphic, 'return true;').first.offset),
    );
  });
}
