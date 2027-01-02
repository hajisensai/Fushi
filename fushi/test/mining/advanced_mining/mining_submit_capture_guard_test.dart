// tests-for-changes: fushi/lib/src/**
// 守卫：每个能开「高级制卡」的宿主都在按下「制卡」那一刻冻结输入。
//
// 高级制卡可以提交后马上关窗（#5991），弹窗把字段送回宿主之前还隔着查重与取音；其间锁定、
// 解锁、换词都会改草稿。宿主若等字段到了才读草稿，第一张卡就会写成后来的句子。
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/dart_decl_ast.dart';
import '../../helpers/source_corpus.dart';

/// 能开「高级制卡」的宿主：混入 `DictionaryPageMixin` 或继承 `BaseSourcePageState` 的类
/// （类名 → 所在文件）。新宿主自动在内，不用登记。
final Map<String, String> _hosts = <String, String>{
  for (final SourceFile f in dartSourcesUnder('lib/src'))
    if (f.masked.contains('DictionaryPageMixin') ||
        f.masked.contains('BaseSourcePageState'))
      for (final ClassDeclaration c in DartSource(
        f.text,
      ).unit.declarations.whereType<ClassDeclaration>())
        if (_opensAdvancedMining(c)) c.namePart.typeName.lexeme: f.path,
};

bool _opensAdvancedMining(ClassDeclaration c) =>
    c.extendsClause?.superclass.name.lexeme == 'BaseSourcePageState' ||
    (c.withClause?.mixinTypes.any(
          (NamedType m) => m.name.lexeme == 'DictionaryPageMixin',
        ) ??
        false);

/// 持有草稿的文件 → 它的库。
const Map<String, String> _draftHosts = <String, String>{
  'lib/src/pages/implementations/reader_fushi/controllers/reader_mining_controller.dart':
      'lib/src/pages/implementations/reader_fushi_page.dart',
  'lib/src/pages/implementations/video_fushi_page.dart':
      'lib/src/pages/implementations/video_fushi_page.dart',
  'lib/src/pages/implementations/music/music_lyrics_page.dart':
      'lib/src/pages/implementations/music/music_lyrics_page.dart',
  'lib/src/pages/implementations/home_dictionary_page.dart':
      'lib/src/pages/implementations/home_dictionary_page.dart',
  'lib/src/pages/implementations/texthooker_page.dart':
      'lib/src/pages/implementations/texthooker_page.dart',
  'lib/src/pages/implementations/reader_pdf_page.dart':
      'lib/src/pages/implementations/reader_pdf_page.dart',
  'lib/src/pages/implementations/web_video_fushi_page.dart':
      'lib/src/pages/implementations/web_video_fushi_page.dart',
};

void main() {
  test('持有句子草稿的界面都登记在表里', () {
    final RegExp creates = RegExp(r'=\s*MiningSentenceDraft\(\)');
    expect(
      <String>{
        for (final SourceFile f in dartSourcesUnder('lib/src/pages'))
          if (creates.hasMatch(f.masked)) f.path,
      },
      _draftHosts.keys.toSet(),
      reason: '草稿的宿主要在 createMiningHandoff 的 capture 里连草稿一起冻结，再登记到这里',
    );
  });

  // 「制卡」之后窗口可以先关、词可以先换；等弹窗把字段送回来再读宿主，就写成了后来那句。
  test('每个能开高级制卡的宿主都在提交那一刻冻结输入', () {
    expect(_hosts.length, greaterThan(10), reason: '${_hosts.keys}');
    final List<String> missing = <String>[
      for (final MapEntry<String, String> host in _hosts.entries)
        if (DartSource.library(
              host.value,
            ).functionsNamed('createMiningHandoff', owner: host.key)
            case final List<AstNode> found
            when found.isEmpty ||
                namedArgumentNodes(found.single, 'capture').isEmpty)
          '${host.key}  ${host.value}',
    ];
    expect(
      missing,
      isEmpty,
      reason:
          '覆写 createMiningHandoff 给出 capture，制卡时先取 AdvancedMineFields.inputsOf',
    );
  });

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
