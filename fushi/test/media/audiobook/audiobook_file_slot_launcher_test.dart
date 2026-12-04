import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_launcher.dart';
import 'package:fushi/src/media/audiobook/audiobook_storage_platform.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import '../../helpers/memory_prefs.dart';

/// BUG-5842: a multi-file audiobook's play order is positional
/// (`AudioCue.audioFileIndex` points into the stored list). The session used to
/// be built from "the registered files that still exist", so one missing file
/// in the middle moved every later file down one index and every later cue
/// played over the wrong audio. A session must either get every registered
/// file at its own index or not start at all.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  declareMemoryMediaSourceDb();

  late Directory docsDir;
  late FushiDatabase db;

  setUp(() async {
    docsDir = await Directory.systemTemp.createTemp('fushi_file_slot_');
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

  /// Three registered files `01.mp3`, `02.mp3`, `03.mp3` in [dir]; every file
  /// whose index is in [missing] is not written to disk.
  List<String> threeFiles(Directory dir, {Set<int> missing = const <int>{}}) {
    dir.createSync(recursive: true);
    return <String>[
      for (int i = 0; i < 3; i++)
        () {
          final File f = File(p.join(dir.path, '0${i + 1}.mp3'));
          if (!missing.contains(i)) f.writeAsStringSync('audio $i');
          return f.path;
        }(),
    ];
  }

  Future<void> saveEpubAudiobook(String bookKey, List<String> paths) async {
    final File alignment = File(p.join(docsDir.path, '$bookKey.srt'))
      ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nLine\n');
    final AudiobookRepository repo = AudiobookRepository(db);
    await repo.replaceAlignment(
      bookKey: bookKey,
      format: 'srt',
      path: alignment.path,
    );
    await repo.replaceAudio(bookKey: bookKey, audioPaths: paths);
  }

  Future<void> saveStandaloneSrtBook(String bookKey, List<String> paths) async {
    final SrtBook book = SrtBook()
      ..uid = 'standalone-$bookKey'
      ..title = 'Invented Title'
      ..srtPath = p.join(docsDir.path, '$bookKey.srt')
      ..importedAt = 1
      ..bookKey = bookKey
      ..audioPaths = paths;
    await SrtBookRepository(db).save(book);
  }

  group('EPUB audiobook row', () {
    test('every registered file present: the session gets them in stored '
        'order, index for index', () async {
      final List<String> paths = threeFiles(
        Directory(p.join(docsDir.path, 'complete')),
      );
      await saveEpubAudiobook('book-complete', paths);

      final AudiobookSessionStartRequest? request =
          await AudiobookSessionLauncher(db).resolve('book-complete');

      expect(request, isNotNull);
      expect(<String>[for (final File f in request!.audioFiles) f.path], paths);
    });

    test('a missing middle file does not shift later files onto earlier '
        'indices: the session does not start', () async {
      final List<String> paths = threeFiles(
        Directory(p.join(docsDir.path, 'gap')),
        missing: <int>{1},
      );
      await saveEpubAudiobook('book-gap', paths);

      final AudiobookSessionStartRequest? request =
          await AudiobookSessionLauncher(db).resolve('book-gap');

      // Before the fix the session started with [01, 03]: index 1 (the cues
      // of 02.mp3) played 03.mp3 and index 2 was out of range.
      expect(
        request?.audioFiles.map((File f) => p.basename(f.path)).toList(),
        isNull,
        reason: 'a session with a gap would play cues over the wrong file',
      );
    });
  });

  group('standalone subtitle book row', () {
    test('a missing middle file: the session does not start', () async {
      final List<String> paths = threeFiles(
        Directory(p.join(docsDir.path, 'srt-gap')),
        missing: <int>{0},
      );
      await saveStandaloneSrtBook('srt-gap', paths);

      final AudiobookSessionStartRequest? request =
          await AudiobookSessionLauncher(db).resolve('srt-gap');

      expect(
        request?.audioFiles.map((File f) => p.basename(f.path)).toList(),
        isNull,
      );
    });

    test('every registered file present: stored order', () async {
      final List<String> paths = threeFiles(
        Directory(p.join(docsDir.path, 'srt-complete')),
      );
      await saveStandaloneSrtBook('srt-complete', paths);

      final AudiobookSessionStartRequest? request =
          await AudiobookSessionLauncher(db).resolve('srt-complete');

      expect(request, isNotNull);
      expect(<String>[for (final File f in request!.audioFiles) f.path], paths);
    });
  });
}
