// tests-for-changes: fushi/lib/src/pages/**
// 守卫：句子草稿所在的每个宿主都在按下「制卡」那一刻冻结输入。
//
// 高级制卡可以提交后马上关窗（#5991），弹窗把字段送回宿主之前还隔着查重与取音；其间锁定、
// 解锁、换词都会改草稿。宿主若等字段到了才读草稿，第一张卡就会写成后来的句子。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/dart_decl_ast.dart';

/// 持有草稿的文件 → 覆写 createMiningHandoff 的库。
const Map<String, String> _hosts = <String, String>{
  'lib/src/pages/implementations/reader_fushi/controllers/reader_mining_controller.dart':
      'lib/src/pages/implementations/reader_fushi_page.dart',
  'lib/src/pages/implementations/video_fushi_page.dart':
      'lib/src/pages/implementations/video_fushi_page.dart',
  'lib/src/pages/implementations/music/music_lyrics_page.dart':
      'lib/src/pages/implementations/music/music_lyrics_page.dart',
  'lib/src/pages/implementations/home_dictionary_page.dart':
      'lib/src/pages/implementations/home_dictionary_page.dart',
};

void main() {
  test('持有句子草稿的界面都登记在表里', () {
    final RegExp creates = RegExp(r'=\s*MiningSentenceDraft\(\)');
    expect(
      <String>{
        for (final FileSystemEntity e in Directory(
          'lib/src/pages',
        ).listSync(recursive: true))
          if (e is File &&
              e.path.endsWith('.dart') &&
              creates.hasMatch(e.readAsStringSync()))
            e.path.replaceAll(r'\', '/'),
      },
      _hosts.keys.toSet(),
      reason: '新宿主也要覆写 createMiningHandoff 并给出 capture，再登记到这里',
    );
  });

  for (final String library in _hosts.values.toSet()) {
    test('$library 在提交那一刻冻结输入', () {
      final DartSource source = DartSource.library(library);
      namedArgumentIn(source.body('createMiningHandoff'), 'capture');
    });
  }

  // 「语音识别字幕」标签跟着句子走：送字段时才读，换词后会按后来那句打标签。
  test('句子来源（是不是语音识别生成的）只在冻结输入时读', () {
    final DartSource video = DartSource.library(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    expect(
      callsNamed(
        video.body('_captureMiningInputs'),
        '_lookupTextSpeechSubtitle',
      ),
      hasLength(1),
    );
    for (final String entry in <String>[
      '_mineFromPlayerMedia',
      '_updateFromPlayerMedia',
      '_onQueueOverwriteImpl',
      '_onWebMineEntry',
    ]) {
      expect(
        namedArgumentNodes(
          video.body(entry),
          'speechSubtitle',
        ).map((Expression e) => e.toSource()),
        <String>['inputs.speechSubtitle'],
        reason: entry,
      );
    }
    final DartSource music = DartSource.library(
      'lib/src/pages/implementations/music/music_lyrics_page.dart',
    );
    expect(
      identifiersIn(music.body('_captureMiningInputs')),
      contains('MusicLyricsSource'),
    );
    expect(
      identifiersIn(music.body('_mineFromPopup')),
      isNot(contains('MusicLyricsSource')),
    );
  });
}
