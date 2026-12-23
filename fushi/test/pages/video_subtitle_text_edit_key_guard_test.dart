// BUG-4821：手改字幕必须存到那一句自己的「视频 + 字幕源」名下。输入框开着、改动排着队的
// 时候字幕源可能被换掉（整轨转文字 / ASR 恰好完成并换源）；写库那一刻再取键，这条改动就存到
// 新源名下——原来那条字幕没改成，新源里多一条对不上的覆盖。
//
// 归属与排队的行为在 `test/media/video/subtitle_cue_editor_test.dart` 里实测
// （[SubtitleCueLayer] / [SubtitleCueEditor]）。编辑流程挂在整页 State 的 part 上，起整页要带
// 播放器与库，这里钉住页面的接线：只有 SubtitleCueEditor 一个写入口，键只经归属登记进去，
// 登记点没有漏。
//
// tests-for-changes: fushi/lib/**
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show Expression, FunctionBody;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/control_dependence_scan.dart';
import '../helpers/dart_decl_ast.dart' show namedArgumentNodes;
import '../helpers/source_guard.dart';

const String _editorPath = 'lib/src/media/video/subtitle_cue_editor.dart';
const String _partPath =
    'lib/src/pages/implementations/video_fushi/subtitle_text_edit.part.dart';
const String _pagePath = 'lib/src/pages/implementations/video_fushi_page.dart';

String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('lib 里写覆盖层的只有 SubtitleCueEditor', () {
    final List<String> writers = <String>[
      for (final FileSystemEntity f in Directory(
        'lib',
      ).listSync(recursive: true))
        if (f is File && f.path.endsWith('.dart'))
          if (maskComments(_read(f.path)) case final String code
              when code.contains('upsertVideoSubtitleTextOverride(') ||
                  code.contains('deleteVideoSubtitleTextOverride('))
            f.path.replaceAll('\\', '/'),
    ];
    expect(writers, <String>[_editorPath]);
  });

  test('字幕源指针写入、播放器换上新 cue 时都登记归属；登记先于重读覆盖', () {
    final String page = maskComments(_read(_pagePath));
    final String setter = methodBody(
      page,
      'set _currentSubtitleSource(String? value)',
    );
    final int bind = setter.indexOf('_bindSubtitleCueLayer();');
    expect(bind, isNonNegative);
    expect(
      setter.indexOf('_currentSubtitleSourceValue = value;'),
      lessThan(bind),
      reason: '登记的是新写的源',
    );
    expect(bind, lessThan(setter.indexOf('_reloadSubtitleCueOverrides()')));
    expect(
      compactCode(page),
      contains(
        'controller.onCuesReplaced=(List<AudioCue>cues){'
        '_bindSubtitleCueLayer(controller);'
        'unawaited(_reloadSubtitleCueOverrides());};',
      ),
    );
  });

  test('行菜单与工作台的改动不自己取键：part 里读「当前层」的只有登记、重读与写后判断', () {
    final String part = _read(_partPath);
    for (final String signature in <String>[
      'Future<void> _editCueText(AudioCue cue)',
      'Future<void> _setCueEndToPlayhead(AudioCue cue)',
      'Future<void> _restoreCueEnd(AudioCue cue)',
      'Future<void> _restoreCueText(AudioCue cue)',
    ]) {
      final String body = methodBody(part, signature);
      expect(containsIdentifier(body, '_cueEditor'), isTrue, reason: signature);
      for (final String key in <String>[
        '_subtitleTextOverrideKeys',
        '_subtitleTextOverrideVideoKey',
        '_subtitleTextOverrideSourceKey',
        '_currentSubtitleSource',
      ]) {
        expect(
          containsIdentifier(body, key),
          isFalse,
          reason: '$signature 读了 $key',
        );
      }
    }
  });

  test('写完只在「写的那一层 == 播放器此刻用的那一层」时重读', () {
    final FunctionBody body = functionBodyNamed(
      parseDartUnit(_read(_partPath)),
      '_onSubtitleCueWritten',
    )!;
    expect(
      compactCode(body.toSource()),
      contains(
        'if(!mounted||keys!=_subtitleTextOverrideKeys)return;'
        'await_reloadSubtitleCueOverrides();',
      ),
    );
    expect(invocationsNamed(body, '_reloadSubtitleCueOverrides'), hasLength(1));
  });

  test('工作台的改动与还原不经 guarded：换了集 / 换了控制器也要写回原来的字幕', () {
    final String studio = _read(
      'lib/src/pages/implementations/video_fushi/subtitle.part.dart',
    );
    final FunctionBody body = functionBodyNamed(
      parseDartUnit(studio),
      '_openSubtitleStudio',
    )!;
    List<String> argument(String name) => namedArgumentNodes(
      body,
      name,
    ).map((Expression e) => e.toSource()).toList();
    expect(argument('editCue'), <String>['_cueEditor.edit']);
    expect(argument('restoreCue'), <String>['_restoreCue']);
  });
}
