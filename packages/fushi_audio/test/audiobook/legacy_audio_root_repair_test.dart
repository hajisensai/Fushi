import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Legacy folder-mode rows store only `audioRoot`; their play order used to be
/// enumerated by file name on every read, so adding or removing one file in
/// that folder silently moved every later file onto another cue. The repair
/// writes the folder's current list into `audioPathsJson` once, and every read
/// path uses only the stored list from then on.
void main() {
  late Directory tmp;
  late FushiDatabase db;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_legacy_root_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  Directory folder(String name, List<String> files) {
    final Directory dir = Directory(p.join(tmp.path, name))
      ..createSync(recursive: true);
    for (final String f in files) {
      File(p.join(dir.path, f)).writeAsStringSync(f);
    }
    return dir;
  }

  Future<void> srtRow(String uid, {String? root, List<String>? paths}) =>
      db.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: uid,
          title: uid,
          srtPath: p.join(tmp.path, '$uid.srt'),
          importedAt: 1,
          audioRoot: Value<String?>(root),
          audioPathsJson: Value<String?>(
            paths == null ? null : jsonEncode(paths),
          ),
        ),
      );

  Future<void> audiobookRow(String bookKey, {String? root}) =>
      db.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: bookKey,
          alignmentFormat: 'srt',
          alignmentPath: p.join(tmp.path, '$bookKey.srt'),
          audioRoot: Value<String?>(root),
        ),
      );

  List<String>? storedSrt(SrtBookRow row) => row.audioPathsJson == null
      ? null
      : (jsonDecode(row.audioPathsJson!) as List<Object?>).cast<String>();

  test('fills both tables in natural name order, direct audio children only, '
      'and keeps audioRoot as the folder-scan marker', () async {
    final Directory dir = folder('book', <String>[
      '10.mp3',
      '2.MP3',
      '1.m4b',
      'cover.jpg',
    ]);
    File(p.join(dir.path, 'sub', '0.mp3'))
      ..createSync(recursive: true)
      ..writeAsStringSync('nested');
    await srtRow('srt-1', root: dir.path);
    await audiobookRow('ab-1', root: dir.path);

    final LegacyAudioRootRepairResult result =
        await materializeLegacyAudioRoots(db);

    expect(result.filled, 2);
    final List<String> expected = <String>[
      p.join(dir.path, '1.m4b'),
      p.join(dir.path, '2.MP3'),
      p.join(dir.path, '10.mp3'),
    ];
    final SrtBookRow srt = (await db.getSrtBookByUid('srt-1'))!;
    expect(storedSrt(srt), expected);
    expect(srt.audioRoot, dir.path);
    final AudiobookRow ab = (await db.getAudiobookByBookKey('ab-1'))!;
    expect(jsonDecode(ab.audioPathsJson!), expected);
    expect(ab.audioRoot, dir.path);
  });

  test('after the repair a file added to the folder does not shift the book '
      '(the read path uses the stored list only)', () async {
    final Directory dir = folder('stable', <String>['02.mp3', '03.mp3']);
    await srtRow('srt-1', root: dir.path);
    await materializeLegacyAudioRoots(db);

    // A file sorting before every registered one appears later.
    File(p.join(dir.path, '01.mp3')).writeAsStringSync('new');
    final SrtBook book = (await SrtBookRepository(db).findByUid('srt-1'))!;
    final AudiobookPlaybackFiles files = await resolveAudiobookPlaybackFiles(
      audioPaths: book.audioPaths,
    );
    expect(files.paths.map(p.basename).toList(), <String>['02.mp3', '03.mp3']);
    expect(files.isComplete, isTrue);
  });

  test('a missing folder or a folder without audio leaves the row untouched; '
      'it fills once the folder is back', () async {
    final String gone = p.join(tmp.path, 'not-yet-plugged-in');
    final Directory empty = folder('empty', <String>['notes.txt']);
    await srtRow('gone', root: gone);
    await srtRow('empty', root: empty.path);

    final LegacyAudioRootRepairResult first = await materializeLegacyAudioRoots(
      db,
    );
    expect(first, (filled: 0, skipped: 2));
    expect((await db.getSrtBookByUid('gone'))!.audioPathsJson, isNull);
    expect((await db.getSrtBookByUid('empty'))!.audioPathsJson, isNull);
    expect(
      (await resolveAudiobookPlaybackFiles(audioPaths: null)).hasLocalAudio,
      isFalse,
      reason: 'an unfilled row is no local audio, never a folder scan',
    );

    folder('not-yet-plugged-in', <String>['01.mp3']);
    expect((await materializeLegacyAudioRoots(db)).filled, 1);
    expect(storedSrt((await db.getSrtBookByUid('gone'))!), <String>[
      p.join(gone, '01.mp3'),
    ]);
  });

  test('idempotent; rows that already have a list (or no folder) are never '
      'touched', () async {
    final Directory dir = folder('book', <String>['a.mp3', 'b.mp3']);
    await srtRow('legacy', root: dir.path);
    // A files-mode row that happens to carry a root too: the stored list wins.
    await srtRow(
      'listed',
      root: dir.path,
      paths: <String>[p.join(dir.path, 'b.mp3')],
    );
    await srtRow('plain');

    expect((await materializeLegacyAudioRoots(db)).filled, 1);
    expect(await materializeLegacyAudioRoots(db), (
      filled: 0,
      skipped: 0,
    ), reason: 'second run: nothing left to do');
    expect(storedSrt((await db.getSrtBookByUid('listed'))!), <String>[
      p.join(dir.path, 'b.mp3'),
    ]);
    expect((await db.getSrtBookByUid('plain'))!.audioPathsJson, isNull);
  });

  test('the write is conditional: a row re-imported in the meantime keeps '
      'its new list', () async {
    final Directory dir = folder('book', <String>['a.mp3']);
    await srtRow('raced', root: dir.path);
    // The row was changed (e.g. relocated) after the repair read it.
    await db.updateSrtBookPaths(
      'raced',
      audioPathsJson: jsonEncode(<String>['/elsewhere/x.mp3']),
    );
    expect(
      await db.fillLegacySrtBookAudioPaths(
        'raced',
        audioRoot: dir.path,
        audioPathsJson: jsonEncode(<String>[p.join(dir.path, 'a.mp3')]),
      ),
      isFalse,
    );
    expect(storedSrt((await db.getSrtBookByUid('raced'))!), <String>[
      '/elsewhere/x.mp3',
    ]);
  });

  test('the shelf path check runs the repair and reports the rows it '
      'changed', () async {
    final Directory dir = folder('book', <String>['01.mp3']);
    await srtRow('srt-1', root: dir.path);

    final AudiobookPathHealth health = await SrtBookRepository(
      db,
    ).healPaths(audiobooksRoot: p.join(tmp.path, 'audiobooks'));

    expect(health.rowsChanged, 1);
    expect(health.missingAudioUids, isEmpty);
    expect(storedSrt((await db.getSrtBookByUid('srt-1'))!), <String>[
      p.join(dir.path, '01.mp3'),
    ]);
  });
}
