// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_audio/lib/**
// tests-for-changes: packages/fushi_core/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';

const String _core = '../packages/fushi_core/lib/src/database';
const String _engine = '../packages/fushi_engine/lib';
const String _audio = '../packages/fushi_audio/lib/src/audiobook';

/// 「先提交、再动库外文件」的函数，以及函数里动文件的那一步：之前必须有落盘屏障。
const List<({String file, String function, String step})> _sites =
    <({String file, String function, String step})>[
      (
        file: '$_engine/foundation/managed_file_keeper.dart',
        function: '_reclaimPage',
        step: '_reclaimOneLocked(',
      ),
      (
        file: '$_engine/foundation/host_steps.dart',
        function: '_runOne',
        step: 'step.finish()',
      ),
      (
        file: '$_engine/sync/local_audio_library_store.dart',
        function: 'reclaimLocalAudioCopies',
        step: 'await delete(',
      ),
      (
        file: '$_engine/sync/local_library_host_service/videos.part.dart',
        function: '_deleteUploadedVideoCopy',
        step: 'owned.delete(',
      ),
      (
        file: '$_engine/media/item_scrape/item_scrape_store.dart',
        function: 'restoreImageIfCurrent',
        step: 'file.delete()',
      ),
      (
        file: '$_engine/media/audiobook/audiobook_alignment_service.dart',
        function: 'discardPersistedSubtitleCopy',
        step: 'old.delete()',
      ),
      (
        file: '$_engine/anki_sync/pending_mine_store.dart',
        function: 'discardAll',
        step: '_deletePayloadFile(',
      ),
      (
        file: '$_engine/anki_sync/pending_mine_store.dart',
        function: 'remove',
        step: '_deletePayloadFile(',
      ),
      (
        file: '$_engine/mining/metadata/galgame_scrape_snapshot.dart',
        function: 'revertGalgameScrape',
        step: 'await quietDelete(',
      ),
      (
        file: '$_engine/media/video/metadata/video_work_claim_snapshot.dart',
        function: 'revertVideoWorkClaim',
        step: 'journal.commit()',
      ),
      (
        file: '$_audio/audiobook_storage.dart',
        function: '_syncAudioFiles',
        step: '_markRetiredCommitted(',
      ),
      (
        file: 'lib/src/pages/implementations/custom_fonts_page.dart',
        function: 'deleteCustomFontFileIfUnreferenced',
        step: 'file.delete()',
      ),
      (
        file: 'lib/src/models/theme_notifier.dart',
        function: '_sweepUnreferencedPageBackdropImages',
        step: 'file.delete()',
      ),
      (
        file: 'lib/src/storage/android_stray_library_merge.dart',
        function: 'run',
        step: ').rename(',
      ),
      (
        file: 'lib/src/media/video/metadata/video_scrape_cleanup_service.dart',
        function: 'clearAll',
        step: 'removeAllWhereOrigin(',
      ),
      (
        file: 'lib/src/mining/video_mine_queue.dart',
        function: '_deleteBundle',
        step: 'dir.delete(',
      ),
      (
        file: 'lib/src/media/metadata/book_art_store.dart',
        function: '_migrateLegacyBanners',
        step: 'legacy.delete(',
      ),
      (
        file: 'lib/src/media/audiobook/tts/tts_voice_removal.dart',
        function: 'removeTtsVoices',
        step: 'file.delete()',
      ),
      (
        file: 'lib/src/media/manga/audio/manga_audio_package_import.dart',
        function: 'revertMangaAudioPackageImport',
        step: 'dir.delete(',
      ),
      (
        file: 'lib/src/media/audiobook/package/audiobook_package_import.dart',
        function: '_revert',
        step: 'undo.delete(',
      ),
    ];

/// 共用的「按清单删文件」原语：任何函数调它，同一函数里它前面都要有落盘屏障。
const Set<String> _deletePrimitives = <String>{
  'deleteLocalFiles',
  'deleteLocalVideoFiles',
  'deleteAudiobookLocalFiles',
  'deleteDictionaryDirectory',
  'deleteMusicServerDownloadFiles',
  'deleteDownloadedBookDirectory',
};

/// 不需要屏障的调用者 → 理由。只许减。
const Map<String, String> _exempt = <String, String>{
  'deleteLocalVideoFiles': '原语自己的一层转发，调用方负责',
  'deleteAudiobookLocalFiles': '原语自己的一层转发，调用方负责',
  'archiveVideoBooks': '先删文件、后写库，断电后可重做',
  'deleteCompletedInterconnectDownloadFiles': '删的是没有库行引用的孤儿下载文件',
  'complete': '删的是刚落地、没写进库的文件',
  'importDictionaryArchive': '导入覆盖：先换目录、后写库，断电后可重做',
};

/// 主库以 `synchronous=NORMAL` 打开：提交成功不等于已落盘。库里先放手、随后删掉旧文件的
/// 地方不先落盘，断电后库会退回仍引用那个文件的状态，文件却已经没了。落盘只有
/// `FushiDatabase.flushCommitsToDisk` 一个入口，这里钉死「入口唯一」和「该调的地方都调了」。
void main() {
  final List<SourceFile> sources = <SourceFile>[
    ...dartSourcesUnder('lib'),
    ...dartSourcesUnder('../packages/fushi_engine/lib'),
    ...dartSourcesUnder('../packages/fushi_server/lib'),
    ...dartSourcesUnder('../packages/fushi_core/lib'),
    ...dartSourcesUnder('../packages/fushi_audio/lib'),
  ];

  test('扫描规模', () {
    expectScanScale(
      sources.length,
      what:
          'fushi/lib + fushi_engine / fushi_server / fushi_core / fushi_audio 的 lib',
      atLeast: 3800,
      measured: 4711,
    );
  });

  test('synchronous 只在主库开库 PRAGMA 里设一次', () {
    final RegExp pragma = RegExp(
      r'PRAGMA\s+(?:\w+\.)?synchronous',
      caseSensitive: false,
    );
    final List<String> hits = <String>[
      for (final SourceFile f in sources)
        for (final RegExpMatch _ in pragma.allMatches(f.masked)) f.path,
    ];
    expect(
      hits,
      <String>['$_core/database.dart'],
      reason: '要落盘就调 FushiDatabase.flushCommitsToDisk，不要手写 PRAGMA synchronous',
    );
    expect(
      DartSource.file('$_core/database.dart').bodyCode('_applyOpenPragmas'),
      contains("db.execute('PRAGMA synchronous=NORMAL')"),
    );
  });

  for (final ({String file, String function, String step}) s in _sites) {
    test('${s.file.split('/').last} ${s.function} 动文件之前先落盘', () {
      final String body = DartSource.file(s.file).bodyCode(s.function);
      final int flush = body.indexOf('flushCommitsToDisk()');
      final int step = body.indexOf(s.step);
      expect(step, greaterThanOrEqualTo(0), reason: '找不到 `${s.step}`');
      expect(flush, inInclusiveRange(0, step), reason: '${s.file} 缺落盘屏障');
    });
  }

  test('下载根搬家提交后、接着删旧目录之前都先落盘', () {
    final DartSource source = DartSource.file(
      'lib/src/storage/download_root_migrator.dart',
    );
    for (final String function in <String>['move', 'recoverInterruptedMove']) {
      final String body = source.bodyCode(function);
      expect(
        body.indexOf('flushCommitsToDisk()'),
        inInclusiveRange(0, body.indexOf('_deleteSource(')),
        reason: function,
      );
    }
  });

  test('调用共用删文件原语的函数都先落盘，或写明理由', () {
    final Set<String> seen = <String>{};
    final Set<String> usedExemptions = <String>{};
    final List<String> missing = <String>[];
    for (final SourceFile f in sources) {
      if (!_deletePrimitives.any(f.masked.contains)) continue;
      final String text = f.masked.replaceAll('\r\n', '\n');
      final CompilationUnit unit = DartSource(text).unit;
      for (final MethodInvocation call in nodesOf<MethodInvocation>(unit)) {
        if (!_deletePrimitives.contains(call.methodName.name)) continue;
        final AstNode function = call.thisOrAncestorMatching(
          (AstNode n) =>
              n is MethodDeclaration ||
              (n is FunctionDeclaration && n.parent is CompilationUnit),
        )!;
        final String name = declarationName(function)!;
        seen.add(call.methodName.name);
        if (_exempt.containsKey(name)) {
          usedExemptions.add(name);
          continue;
        }
        final String before = text.substring(function.offset, call.offset);
        if (!before.contains('flushCommitsToDisk()')) {
          missing.add('${f.path} $name → ${call.methodName.name}');
        }
      }
    }
    expect(seen, _deletePrimitives, reason: '扫描器自检：每个原语都要认得出调用者');
    expect(missing, isEmpty);
    expect(usedExemptions, _exempt.keys.toSet(), reason: '不再命中的豁免删掉');
  });
}
