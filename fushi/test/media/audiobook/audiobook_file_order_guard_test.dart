// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../helpers/source_corpus.dart';
import '../../helpers/source_guard.dart';

/// BUG-5841 守卫：一组新进来的音频只由 `orderAudiobookFiles` 定播放顺序，选多个音频
/// 的入口都把这个顺序画给用户看。
///
/// 此前每个入口各排各的：选择器用 `compareAudioFilePath`，拖放干脆不排（系统拖拽
/// 顺序），下载配对与素材匹配用 code-unit `sort()`（`Part 10` 在 `Part 2` 前），服务端
/// CLI 用另一个自然序。同一批文件从不同入口进来就是不同的播放顺序，字幕挂错音频。
void main() {
  final Directory repoRoot = Directory.current.parent;

  /// 产品代码（fushi/lib 与各包；packages/*/test 与生成物不算），取自共享语料，
  /// [rel] 是相对仓库根的路径。
  List<({String rel, String text})> dartSources() =>
      <({String rel, String text})>[
        for (final SourceFile f in <SourceFile>[
          ...dartSourcesUnder('lib'),
          ...dartSourcesUnder('../packages'),
        ])
          if (f.path
              .split('/')
              .every((String s) => s != 'test' && s != '.dart_tool'))
            (
              rel: f.path.startsWith('../')
                  ? f.path.substring(3)
                  : 'fushi/${f.path}',
              text: f.text,
            ),
      ];

  test('compareAudioFilePath is only used where an existing order is '
      're-derived (ratchet: shrink only)', () {
    // 每一项都是「从磁盘目录 / 已存文件名重新推顺序」的老路径，不是新文件的入口。
    // 它们属于提案 6 后半（自定义顺序）要拆掉的重排，只许减少，不许新增。
    const Map<String, String> allowed = <String, String>{
      'packages/fushi_audio/lib/src/audiobook/audio_file_sort.dart':
          'definition + orderAudiobookFiles',
      'packages/fushi_audio/lib/src/audiobook/legacy_audio_root_repair.dart':
          'one-time repair writing the name order of legacy folder-mode rows '
          'into audioPathsJson (no read path enumerates a folder any more)',
      'packages/fushi_engine/lib/epub/opened_epub_book.dart':
          'broken-EPUB fallback orders HTML chapter files (not audio)',
    };
    final Set<String> users = <String>{
      for (final ({String rel, String text}) f in dartSources())
        if (containsIdentifier(f.text, 'compareAudioFilePath')) f.rel,
    };
    expect(
      users.difference(allowed.keys.toSet()),
      isEmpty,
      reason:
          'New audio intake must order files with orderAudiobookFiles, '
          'not its own sort (BUG-5841).',
    );
    expect(
      allowed.keys.toSet().difference(users),
      isEmpty,
      reason:
          'A file stopped using compareAudioFilePath: drop it from the list.',
    );
  });

  test('every multi-audio picker orders with orderAudiobookFiles and shows '
      'the order', () {
    final List<String> pickers = <String>[
      for (final ({String rel, String text}) f in dartSources())
        if (f.rel.startsWith('fushi/lib/') &&
            containsIdentifierCall(f.text, 'pickRealFilePaths') &&
            f.text.contains('AudiobookStorage.audioExtension'))
          f.rel,
    ];
    // 防守卫自己塌掉：四个已知入口都得被扫到。
    expect(
      pickers,
      containsAll(<String>[
        'fushi/lib/src/media/audiobook/audiobook_import_dialog.dart',
        'fushi/lib/src/media/audiobook/book_import_dialog.dart',
        'fushi/lib/src/media/audiobook/srt_book_reimport_dialog.dart',
        'fushi/lib/src/pages/implementations/reader_history/books.part.dart',
      ]),
    );
    for (final String path in pickers) {
      final String src = File(p.join(repoRoot.path, path)).readAsStringSync();
      expect(
        containsIdentifierCall(src, 'orderAudiobookFiles'),
        isTrue,
        reason:
            '$path picks audio files but does not order them with '
            'orderAudiobookFiles',
      );
      expect(
        containsIdentifier(src, 'AudiobookFileOrderSection') ||
            containsIdentifierCall(src, 'confirmAudiobookFileOrder'),
        isTrue,
        reason:
            '$path picks several audio files but never shows their play '
            'order (AudiobookFileOrderSection / confirmAudiobookFileOrder)',
      );
    }
  });

  test('drops, downloads and material matching order through the resolver', () {
    const List<String> intakes = <String>[
      'fushi/lib/src/media/drag_drop/drop_classification.dart',
      'fushi/lib/src/pages/implementations/browse_page.dart',
      'fushi/lib/src/media/audiobook/audiobook_material_service.dart',
      'packages/fushi_engine/lib/media/import/sidecar_finder.dart',
      'packages/fushi_engine/lib/media/discovery/import/discovery_import_plan.dart',
      'packages/fushi_server/lib/src/commands/audiobook_commands.dart',
    ];
    for (final String path in intakes) {
      final String src = File(p.join(repoRoot.path, path)).readAsStringSync();
      expect(
        containsIdentifierCall(src, 'orderAudiobookFiles'),
        isTrue,
        reason: '$path takes in audio files without orderAudiobookFiles',
      );
    }
  });

  test('intakes that hand over a folder tree order it as one', () {
    // 下载任务的文件、种子 / 解出的压缩包、书库目录配对都是一棵目录树：分碟目录
    // （CD1/ CD2/）是顺序的一部分，只按文件名排会把各碟交错。
    const List<String> trees = <String>[
      'fushi/lib/src/pages/implementations/browse_page.dart',
      'packages/fushi_engine/lib/media/discovery/import/discovery_import_plan.dart',
      'packages/fushi_engine/lib/media/audiobook/book_audiobook_pairing.dart',
    ];
    for (final String path in trees) {
      final String src = File(p.join(repoRoot.path, path)).readAsStringSync();
      expect(
        containsIdentifierCall(src, 'orderAudiobookFiles') &&
            src.contains('AudioIntakeLayout.folderTree'),
        isTrue,
        reason:
            '$path takes in a folder tree without '
            'orderAudiobookFiles(layout: AudioIntakeLayout.folderTree)',
      );
    }
  });
}
