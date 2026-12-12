import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_launcher.dart';
import 'package:fushi/src/media/audiobook/audiobook_storage_platform.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import '../../helpers/audiobook_launch.dart';
import '../../helpers/memory_prefs.dart';

/// TODO-1032 PR2 regression: pins down "re-imported audio is wrong" at the
/// read path. A legacy shelf audioOnly import left a dirty Audiobook row
/// (old/wrong audio) for the same bookKey, so resolve kept returning the stale
/// audio even after the user re-imported the correct audio onto the SrtBook.
/// v183 I1: the session resolves through the single audiobook identity; the
/// paired row and the Audiobook row are two registrations of the same audio
/// and are written together (no more deleting the dirty row, which also wiped
/// the bookKey cues).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // 来源偏好（覆盖书名等）只读写接了库的 PrefsCore：整份文件接一份装载好的内存库。
  declareMemoryMediaSourceDb();

  late Directory docsDir;
  late FushiDatabase db;

  setUp(() async {
    docsDir = await Directory.systemTemp.createTemp('fushi_launcher_heal_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (MethodCall call) async {
            if (call.method == 'getApplicationDocumentsDirectory') {
              return docsDir.path;
            }
            return null;
          },
        );
    // 平台兜底（getApplicationDocumentsDirectory → 上面的 mock）现在由重文件装配。
    installAudiobookStoragePlatform();
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    AudiobookStorage.documentsRootResolver = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    if (docsDir.existsSync()) docsDir.deleteSync(recursive: true);
  });

  test('re-importing audio onto the paired SrtBook rewrites the dirty '
      'Audiobook row too, so resolve(bookKey) plays the new audio', () async {
    const String bookKey = 'A';
    final SrtBookRepository srtRepo = SrtBookRepository(db);

    // EPUB-paired SRT book (no audio yet) the user will re-import audio onto.
    final SrtBook book = SrtBook()
      ..uid = 'srtbook_epub_$bookKey'
      ..title = 'Paired'
      ..srtPath = '/src/paired.srt'
      ..importedAt = 1
      ..bookKey = bookKey;
    await srtRepo.save(book);

    // Dirty Audiobook row (legacy audioOnly import): same bookKey, no
    // alignment, pointing at a real-but-stale audio file.
    final Directory staleDir = Directory(p.join(docsDir.path, 'stale'))
      ..createSync(recursive: true);
    final File staleAudio = File(p.join(staleDir.path, 'old.mp3'))
      ..writeAsStringSync('STALE');
    // 「脏行」= 有音频、没对齐字幕。窄写入下这件事只能这么表达：ensure 建行
    // （alignment 两列留空串），再单独写音频——想给它加上对齐都得多调一个方法。
    final AudiobookRepository dirtyRepo = AudiobookRepository(db);
    await dirtyRepo.ensureAudiobook(bookKey);
    await dirtyRepo.replaceAudio(
      bookKey: bookKey,
      audioPaths: <String>[staleAudio.path],
    );

    final AudiobookSessionLauncher launcher = AudiobookSessionLauncher(db);
    final AudiobookSessionStartRequest? before = (await launcher.resolve(
      bookKey,
    )).readyRequest;
    expect(before, isNotNull);
    expect(before!.audioFiles.single.path, staleAudio.path);

    // User re-imports the correct audio onto the SrtBook.
    final Directory srcDir = Directory(p.join(docsDir.path, 'src'))
      ..createSync(recursive: true);
    final File correct = File(p.join(srcDir.path, 'correct.mp3'))
      ..writeAsStringSync('CORRECT');
    await srtRepo.replaceAudio(
      uid: 'srtbook_epub_$bookKey',
      pickedPaths: <String>[correct.path],
    );

    // v183 I1：两份登记同一事务一起写，不删行（删行会连带删掉 bookKey 下的 cue）。
    final AudiobookRow? row = await db.getAudiobookByBookKey(bookKey);
    expect(row, isNotNull);
    final AudiobookSessionStartRequest? after = (await launcher.resolve(
      bookKey,
    )).readyRequest;
    expect(after, isNotNull);
    expect(after!.isSrtBookSource, isFalse);
    expect(after.audioFiles, hasLength(1));
    expect(
      p.basename(after.audioFiles.single.path),
      'correct.mp3',
      reason:
          'the session reads the identity audiobooks row: it must carry '
          'the re-imported audio, not the stale audio',
    );
  });

  test('resolve marks an EPUB Audiobook row as audiobook source even when '
      'its alignment format is srt', () async {
    const String bookKey = 'epub-audio';
    final Directory srcDir = Directory(p.join(docsDir.path, 'epub_audio'))
      ..createSync(recursive: true);
    final File audio = File(p.join(srcDir.path, 'audio.mp3'))
      ..writeAsStringSync('AUDIO');
    final File alignment = File(p.join(srcDir.path, 'align.srt'))
      ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nHello\n');

    final AudiobookRepository realRepo = AudiobookRepository(db);
    await realRepo.replaceAlignment(
      bookKey: bookKey,
      format: 'srt',
      path: rootRegistry.toStored(alignment.path),
    );
    await realRepo.replaceAudio(
      bookKey: bookKey,
      audioPaths: <String>[audio.path],
    );

    final AudiobookSessionLauncher launcher = AudiobookSessionLauncher(db);
    final AudiobookSessionStartRequest? request = (await launcher.resolve(
      bookKey,
    )).readyRequest;

    expect(request, isNotNull);
    expect(
      request!.isSrtBookSource,
      isFalse,
      reason:
          'SRT is an alignment format here; the row still came from '
          'Audiobooks and reader cue loading must use AudiobookRepository.',
    );
  });

  test(
    'a paired-only SRT row resolves under the body bookKey identity',
    () async {
      const String bookKey = 'epub-paired';
      const String uid = 'srtbook_epub_$bookKey';
      final Directory srcDir = Directory(p.join(docsDir.path, 'srt_book'))
        ..createSync(recursive: true);
      final File audio = File(p.join(srcDir.path, 'audio.mp3'))
        ..writeAsStringSync('AUDIO');
      final File srt = File(p.join(srcDir.path, 'book.srt'))
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nHello\n');

      final SrtBook book = SrtBook()
        ..uid = uid
        ..title = 'Paired SRT'
        ..srtPath = srt.path
        ..audioPaths = <String>[audio.path]
        ..importedAt = 1
        ..bookKey = bookKey;
      await SrtBookRepository(db).save(book);

      final AudiobookSessionStartRequest? request =
          (await AudiobookSessionLauncher(db).resolve(bookKey)).readyRequest;

      expect(request, isNotNull);
      expect(request!.isSrtBookSource, isFalse);
      expect(request.info.bookKey, bookKey);
    },
  );

  test(
    'a standalone SRT book with a generated body resolves under its uid',
    () async {
      const String bodyKey = 'generated-body';
      const String uid = 'srtbook_standalone_1';
      final Directory srcDir = Directory(p.join(docsDir.path, 'standalone'))
        ..createSync(recursive: true);
      final File audio = File(p.join(srcDir.path, 'audio.mp3'))
        ..writeAsStringSync('AUDIO');
      final File srt = File(p.join(srcDir.path, 'book.srt'))
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nHello\n');

      await SrtBookRepository(db).save(
        SrtBook()
          ..uid = uid
          ..title = 'Standalone'
          ..srtPath = srt.path
          ..audioPaths = <String>[audio.path]
          ..importedAt = 1
          ..bookKey = bodyKey,
      );

      final AudiobookSessionStartRequest? request =
          (await AudiobookSessionLauncher(db).resolve(bodyKey)).readyRequest;

      expect(request, isNotNull);
      expect(request!.isSrtBookSource, isTrue);
      expect(request.info.bookKey, uid);
    },
  );
}
