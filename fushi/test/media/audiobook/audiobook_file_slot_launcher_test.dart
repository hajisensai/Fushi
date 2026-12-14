import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_launch_refusal.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_launcher.dart';
import 'package:fushi/src/media/audiobook/audiobook_storage_platform.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import '../../helpers/memory_prefs.dart';

/// BUG-6019: a multi-file audiobook's play order is positional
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
      path: rootRegistry.toStored(alignment.path),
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

  /// [paths] as the launcher reads them back: stored through the write boundary
  /// (paths outside every root are kept in canonical form) and resolved again.
  List<String> readBack(List<String> paths) =>
      rootRegistry.localPathsOrEmpty(rootRegistry.toStoredAll(paths));

  /// The refusal for [bookKey], failing the test on any other outcome.
  Future<AudiobookLaunchAudioIncomplete> refusalFor(String bookKey) async {
    final AudiobookLaunchResult result = await AudiobookSessionLauncher(
      db,
    ).resolve(bookKey);
    expect(result, isA<AudiobookLaunchAudioIncomplete>());
    return result as AudiobookLaunchAudioIncomplete;
  }

  List<String> missingNames(AudiobookLaunchAudioIncomplete refusal) => <String>[
    for (final AudiobookMissingFile f in refusal.missing)
      '${f.position}:${f.fileName}',
  ];

  group('EPUB audiobook row', () {
    test('every registered file present: the session gets them in stored '
        'order, index for index', () async {
      final List<String> paths = threeFiles(
        Directory(p.join(docsDir.path, 'complete')),
      );
      await saveEpubAudiobook('book-complete', paths);

      final AudiobookLaunchResult result = await AudiobookSessionLauncher(
        db,
      ).resolve('book-complete');

      expect(result, isA<AudiobookLaunchReady>());
      final AudiobookSessionStartRequest request =
          (result as AudiobookLaunchReady).request;
      expect(<String>[
        for (final File f in request.audioFiles) f.path,
      ], readBack(paths));
    });

    test('a missing middle file does not shift later files onto earlier '
        'indices: no session, and the refusal names file 2 of 3', () async {
      final List<String> paths = threeFiles(
        Directory(p.join(docsDir.path, 'gap')),
        missing: <int>{1},
      );
      await saveEpubAudiobook('book-gap', paths);

      // Before BUG-6019 the session started with [01, 03]: index 1 (the cues
      // of 02.mp3) played 03.mp3 and index 2 was out of range. Before the
      // refusal carried its reason, the reader opened silently.
      final AudiobookLaunchAudioIncomplete refusal = await refusalFor(
        'book-gap',
      );
      expect(missingNames(refusal), <String>['2:02.mp3']);
      expect(refusal.total, 3);
      expect(refusal.missing.single.index, 1);
      // No subtitle-book row registers these files, so the shelf has no
      // "Relocate file" for this book: the message must not point there.
      expect(refusal.relocatableFromShelf, isFalse);
    });

    test('a missing trailing file is refused too (the last cues would have '
        'had no file)', () async {
      final List<String> paths = threeFiles(
        Directory(p.join(docsDir.path, 'tail')),
        missing: <int>{2},
      );
      await saveEpubAudiobook('book-tail', paths);

      final AudiobookLaunchAudioIncomplete refusal = await refusalFor(
        'book-tail',
      );
      expect(missingNames(refusal), <String>['3:03.mp3']);
      expect(refusal.total, 3);
    });

    test('every registered file missing: still a refusal naming them all, '
        'not "no audiobook"', () async {
      final List<String> paths = threeFiles(
        Directory(p.join(docsDir.path, 'none')),
        missing: <int>{0, 1, 2},
      );
      await saveEpubAudiobook('book-none', paths);

      final AudiobookLaunchAudioIncomplete refusal = await refusalFor(
        'book-none',
      );
      expect(missingNames(refusal), <String>[
        '1:01.mp3',
        '2:02.mp3',
        '3:03.mp3',
      ]);
    });

    test('no audiobook at all: no audio', () async {
      expect(
        await AudiobookSessionLauncher(db).resolve('never-imported'),
        isA<AudiobookLaunchNoAudio>(),
      );
    });
  });

  group('standalone subtitle book row', () {
    test('a missing first file: no session; the shelf card offers Relocate, '
        'so the refusal says so', () async {
      final List<String> paths = threeFiles(
        Directory(p.join(docsDir.path, 'srt-gap')),
        missing: <int>{0},
      );
      await saveStandaloneSrtBook('srt-gap', paths);

      final AudiobookLaunchAudioIncomplete refusal = await refusalFor(
        'srt-gap',
      );
      expect(missingNames(refusal), <String>['1:01.mp3']);
      expect(refusal.relocatableFromShelf, isTrue);
    });

    test('two missing files: both listed in order', () async {
      final List<String> paths = threeFiles(
        Directory(p.join(docsDir.path, 'srt-two')),
        missing: <int>{0, 2},
      );
      await saveStandaloneSrtBook('srt-two', paths);

      final AudiobookLaunchAudioIncomplete refusal = await refusalFor(
        'srt-two',
      );
      expect(missingNames(refusal), <String>['1:01.mp3', '3:03.mp3']);
    });

    test('every registered file present: stored order', () async {
      final List<String> paths = threeFiles(
        Directory(p.join(docsDir.path, 'srt-complete')),
      );
      await saveStandaloneSrtBook('srt-complete', paths);

      final AudiobookLaunchResult result = await AudiobookSessionLauncher(
        db,
      ).resolve('srt-complete');

      expect(result, isA<AudiobookLaunchReady>());
      expect(<String>[
        for (final File f
            in (result as AudiobookLaunchReady).request.audioFiles)
          f.path,
      ], readBack(paths));
    });
  });

  group('refusal message (shared by every launcher caller)', () {
    test('one missing file: names it and its position, points at the shelf '
        'action when there is one', () {
      const AudiobookLaunchAudioIncomplete refusal =
          AudiobookLaunchAudioIncomplete(
            missing: <AudiobookMissingFile>[
              AudiobookMissingFile(index: 3, path: '/books/a/04.mp3'),
            ],
            total: 7,
            relocatableFromShelf: true,
          );
      final String message = audiobookAudioIncompleteMessage(refusal);
      expect(message, contains('04.mp3'));
      expect(message, contains('4 of 7'));
      expect(message, contains(t.audiobook_relocate));
    });

    test('several missing files: count + first one; no shelf action → '
        're-import hint', () {
      const AudiobookLaunchAudioIncomplete refusal =
          AudiobookLaunchAudioIncomplete(
            missing: <AudiobookMissingFile>[
              AudiobookMissingFile(index: 1, path: '/books/a/02.mp3'),
              AudiobookMissingFile(index: 4, path: '/books/a/05.mp3'),
            ],
            total: 7,
            relocatableFromShelf: false,
          );
      final String message = audiobookAudioIncompleteMessage(refusal);
      expect(message, contains('2 of 7'));
      expect(message, contains('02.mp3'));
      expect(message, isNot(contains(t.audiobook_relocate)));
      expect(message, contains(t.audiobook_launch_missing_fix_reimport));
    });
  });
}
