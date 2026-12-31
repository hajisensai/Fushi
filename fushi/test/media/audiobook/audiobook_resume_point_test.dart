import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_launcher.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:analyzer/dart/ast/ast.dart';

import '../../pages/reader_fushi_page_source_corpus.dart';
import '../../helpers/audiobook_launch.dart';
import '../../helpers/memory_prefs.dart';
import '../../../../packages/fushi_core/test/support/audiobook_state_seams.dart';
import '../../helpers/dart_decl_ast.dart';

/// BUG-3430（取代 BUG-2390 的「开书时音频位置为主」，对齐 Hoshi）：普通开书时阅读
/// 存档是恢复主位置；音频 cue 只在没有阅读存档时定起点，有声书位置改由首次按播放
/// 时的跟读把正文带过去。恢复锚在首个 WebView 文档之前决定，程序化跨过的正文不进入
/// 读字账本。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // 来源偏好（覆盖书名等）只读写接了库的 PrefsCore：整份文件接一份装载好的内存库。
  declareMemoryMediaSourceDb();

  group('AudiobookSessionLauncher source selection', () {
    late FushiDatabase db;
    late Directory audioDir;

    setUp(() {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      audioDir = Directory.systemTemp.createTempSync('fushi_resume_point_');
    });

    tearDown(() async {
      await db.close();
      if (audioDir.existsSync()) audioDir.deleteSync(recursive: true);
    });

    File audioFile(String name) =>
        File('${audioDir.path}/$name')..writeAsBytesSync(const <int>[0]);

    test(
      'book without playable audiobook or SRT source resolves null',
      () async {
        expect(
          (await AudiobookSessionLauncher(db).resolve('none')).readyRequest,
          isNull,
        );
      },
    );

    test('audiobook row restores the position keyed by bookKey', () async {
      const String bookKey = 'epub-A';
      final AudiobookRepository repo = AudiobookRepository(db);
      await repo.ensureAudiobook(bookKey);
      await repo.replaceAudio(
        bookKey: bookKey,
        audioPaths: <String>[audioFile('row-a.mp3').path],
      );
      await db.seedAudiobookPosition(bookKey, 4200);
      final AudiobookSessionStartRequest? request =
          (await AudiobookSessionLauncher(db).resolve(bookKey)).readyRequest;
      expect(request, isNotNull);
      expect(request!.prefs.positionMs, 4200);
      expect(request.isSrtBookSource, isFalse);
    });

    // v183 I1（方案 ①）：绑定在正文书上的有声书只有一个命名空间（正文 bookKey）。
    // 只剩配对行时也按正文书身份起播，取配对行登记的那组音频；uid 命名空间里的进度是
    // v182 的残留，升级时已搬到 bookKey（i1 段 `_unifyBookBoundNamespaces`）。
    test(
      'only a paired SRT row: plays its audio under the bookKey namespace',
      () async {
        const String bookKey = 'epub-B';
        final SrtBook book = SrtBook()
          ..uid = 'srtbook_epub_$bookKey'
          ..title = 'Paired'
          ..srtPath = '/src/paired.srt'
          ..importedAt = 1
          ..bookKey = bookKey
          ..audioPaths = <String>[audioFile('paired-b.mp3').path];
        await SrtBookRepository(db).save(book);
        await db.seedAudiobookPosition(book.uid, 777);
        await db.seedAudiobookPosition(bookKey, 999);
        final AudiobookSessionStartRequest? request =
            (await AudiobookSessionLauncher(db).resolve(bookKey)).readyRequest;
        expect(request, isNotNull);
        expect(request!.prefs.positionMs, 999, reason: '同一本书的进度只在正文 bookKey 上');
        expect(request.isSrtBookSource, isFalse);
        // 根外路径存规范形（BUG-5878）：读回的是同一文件的规范写法。
        expect(request.audioFiles.map((File f) => f.path).toList(), <String>[
          canonicalExternalPath(audioFile('paired-b.mp3').path),
        ]);
      },
    );

    test(
      'playable audiobook row wins source selection over paired SRT',
      () async {
        const String bookKey = 'epub-C';
        final AudiobookRepository abRepo = AudiobookRepository(db);
        await abRepo.ensureAudiobook(bookKey);
        await abRepo.replaceAudio(
          bookKey: bookKey,
          audioPaths: <String>[audioFile('both-c.mp3').path],
        );
        final SrtBook book = SrtBook()
          ..uid = 'srtbook_epub_$bookKey'
          ..title = 'Paired'
          ..srtPath = '/src/paired.srt'
          ..importedAt = 1
          ..bookKey = bookKey
          ..audioPaths = <String>[audioFile('both-c-srt.mp3').path];
        await SrtBookRepository(db).save(book);
        await db.seedAudiobookPosition(bookKey, 10);
        await db.seedAudiobookPosition(book.uid, 20);
        final AudiobookSessionStartRequest? request =
            (await AudiobookSessionLauncher(db).resolve(bookKey)).readyRequest;
        expect(request, isNotNull);
        expect(request!.prefs.positionMs, 10);
        expect(request.isSrtBookSource, isFalse);
      },
    );
  });

  group('reader open-position arbitration (source guard)', () {
    final DartSource reader = DartSource.files(readerFushiPageFiles());
    final String source = readReaderPageSource();
    final FunctionBody init = reader.body('_initBookInner');
    final IfStatement restore = nodesOf<IfStatement>(init).singleWhere(
      (IfStatement s) =>
          normalizeCode(s.expression.toSource()).startsWith('bm!=null&&'),
    );

    test(
      'normal open restores the reader save; audio cue only without one',
      () {
        final Statement fallback = restore.elseStatement!;
        final String block = reader.code(fallback);
        expect(block, contains('[ReaderFushi] restore lookup: '));
        expect(
          restore.end,
          lessThan(
            singleStatement(init, "_openTrace.mark('position');").offset,
          ),
        );
        expect(
          block,
          isNot(contains('audiobookResumeWinsOverReader(')),
          reason:
              'reader/audio timestamps no longer arbitrate product position',
        );
        expect(block, isNot(contains('audioPositionAtFuture')));
        // 音频槽失败不能把整本书开失败：await 必须在 try 里。
        final Statement awaitSlot = singleStatement(
          fallback,
          'await audioSlotFuture;',
        );
        expect(
          nodesOf<TryStatement>(fallback).any(
            (TryStatement t) =>
                t.catchClauses.isNotEmpty &&
                t.body.offset < awaitSlot.offset &&
                t.body.end > awaitSlot.end,
          ),
          isTrue,
          reason: 'audio slot failure must still open the book',
        );
        final int restoreSaved = nodesOf<IfStatement>(fallback)
            .singleWhere(
              (IfStatement s) =>
                  sameCode(s.expression.toSource(), 'saved != null'),
            )
            .offset;
        final int restoreAudio = singleStatement(
          fallback,
          'restored = await _restoreFromCurrentAudioCue();',
        ).offset;
        expect(awaitSlot.end, lessThan(restoreSaved));
        expect(
          restoreSaved,
          lessThan(restoreAudio),
          reason:
              'BUG-3430: the live player position must never override a '
              'reader save (it reads 0 until the restore seek lands)',
        );
        expect(
          block,
          isNot(contains('_readLedger.')),
          reason:
              'initial restore only establishes the first ledger unit; '
              'it must never credit or settle skipped text',
        );
        expect(
          source,
          contains(
            'if (!_audioCues.slotResolved ||\n'
            '        _session.book == null ||',
          ),
          reason:
              'the WebView body must not exist before the audio slot and '
              'audio-first anchor have settled',
        );
      },
    );

    test('every open-resume branch writes the anchor set through the single '
        '_setOpenResumePoint entry (a stale charOffset can never leak)', () {
      final String body = reader.bodyCode('_setOpenResumePoint');
      // 章号 / 恢复目标 / 可信位置由阅读位置机一次写齐（ResumePointChosen；行为测在
      // fushi_engine reading_position_machine_test.dart「起点一次写齐」），这里钉
      // 写入口把四项都交过去。
      expect(body, contains('ResumePointChosen('));
      for (final String field in <String>[
        'section: chapter,',
        'progress: progress,',
        'charOffset: charOffset,',
        'charOffsetEnd: charOffsetEnd,',
      ]) {
        expect(body, contains(field));
      }
      expect('ResumePointChosen('.allMatches(source).length, 1);
      // 起点字段只允许从这一处写：书签 / 存档 / 三条 cue 反查路径都走它。
      final Statement bookmark = singleStatement(
        init,
        'final Bookmark? bm = widget.initialBookmarkJump;',
      );
      final Statement position = singleStatement(
        init,
        "_openTrace.mark('position');",
      );
      expect(bookmark.end, lessThan(restore.offset));
      final String restoreBlock = statementsAfter(bookmark)
          .takeWhile((Statement s) => s.offset < position.offset)
          .map(reader.code)
          .join('\n');
      expect(
        restoreBlock,
        isNot(contains('_dispatchPosition(')),
        reason:
            'restore branches must not hand anchors to the machine directly',
      );
      expect(
        '_setOpenResumePoint('.allMatches(source).length,
        greaterThanOrEqualTo(6),
        reason: 'definition + bookmark + saved + 3 audio cue paths',
      );
    });
  });

  group('AudiobookRepository.updatePositionMs stamp semantics', () {
    late FushiDatabase db;

    setUp(() {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
    });

    test('an unchanged position does not create false sync progress', () async {
      const String key = 'epub-D';
      final AudiobookRepository repo = AudiobookRepository(db);
      await repo.updatePositionMs(bookKey: key, positionMs: 5000);
      final int first = await repo.readPositionUpdatedAtMs(key);
      expect(first, greaterThan(0));
      // 让墙钟至少走 1ms，再以相同位置 flush（关书 / 退后台 / stop 路径都会这么做）。
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await repo.updatePositionMs(bookKey: key, positionMs: 5000);
      expect(
        await repo.readPositionUpdatedAtMs(key),
        first,
        reason: 'same position → stamp untouched',
      );
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await repo.updatePositionMs(bookKey: key, positionMs: 6000);
      expect(await repo.readPositionMs(key), 6000);
      expect(
        await repo.readPositionUpdatedAtMs(key),
        greaterThan(first),
        reason: 'position moved → stamp advances',
      );
    });

    test('legacy row without a stamp stays unstamped while the position is '
        'unchanged', () async {
      const String key = 'epub-E';
      await db.seedAudiobookPosition(key, 4000);
      final AudiobookRepository repo = AudiobookRepository(db);
      await repo.updatePositionMs(bookKey: key, positionMs: 4000);
      expect(await repo.readPositionUpdatedAtMs(key), 0);
    });
  });
}
