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

  Future<void> srtRow(
    String uid, {
    String? root,
    List<String>? paths,
    List<String>? detached,
    String bookKey = '',
  }) => db.upsertSrtBook(
    SrtBooksCompanion.insert(
      uid: uid,
      title: uid,
      srtPath: rootRegistry.toStored(p.join(tmp.path, '$uid.srt')),
      importedAt: 1,
      bookKey: Value<String>(bookKey),
      audioRoot: Value<StoredPath?>(rootRegistry.toStoredNullable(root)),
      audioPathsJson: Value<List<StoredPathElement>?>(
        paths == null ? null : rootRegistry.toStoredAll(paths),
      ),
      detachedAudioPathsJson: Value<List<StoredPathElement>?>(
        detached == null ? null : rootRegistry.toStoredAll(detached),
      ),
    ),
  );

  Future<void> audiobookRow(String bookKey, {String? root}) =>
      db.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: bookKey,
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored(
            p.join(tmp.path, '$bookKey.srt'),
          ),
          audioRoot: Value<StoredPath?>(rootRegistry.toStoredNullable(root)),
        ),
      );

  /// 库里登记的清单在本机的路径（与播放同一个视图）。
  List<String>? stored(List<StoredPathElement>? paths) =>
      paths == null ? null : rootRegistry.localPathsOrEmpty(paths);

  /// [paths] 按写入边界存下去再读回本机的样子（根外路径存规范形）。
  List<String> local(List<String> paths) =>
      rootRegistry.localPathsOrEmpty(rootRegistry.toStoredAll(paths));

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
    expect(stored(srt.audioPathsJson), local(expected));
    expect(srt.audioRoot, rootRegistry.toStored(dir.path));
    final AudiobookRow ab = (await db.getAudiobookByBookKey('ab-1'))!;
    expect(stored(ab.audioPathsJson), local(expected));
    expect(ab.audioRoot, rootRegistry.toStored(dir.path));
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
    expect(
      stored((await db.getSrtBookByUid('gone'))!.audioPathsJson),
      local(<String>[p.join(gone, '01.mp3')]),
    );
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
    expect(
      stored((await db.getSrtBookByUid('listed'))!.audioPathsJson),
      local(<String>[p.join(dir.path, 'b.mp3')]),
    );
    expect((await db.getSrtBookByUid('plain'))!.audioPathsJson, isNull);
  });

  test('a book converted to subtitle-only (stashed audio) is never refilled '
      'from its folder, nor is its paired audiobooks row', () async {
    final Directory dir = folder('book', <String>['01.mp3', '02.mp3']);
    await srtRow(
      'srtbook_epub_paired',
      root: dir.path,
      bookKey: 'paired',
      detached: <String>[
        p.join(dir.path, '01.mp3'),
        p.join(dir.path, '02.mp3'),
      ],
    );
    await audiobookRow('paired', root: dir.path);
    final SrtBookRow srt = (await db.getSrtBookByUid('srtbook_epub_paired'))!;
    expect(srt.audiobookId, isNotEmpty, reason: 'identity bound by trigger');
    final AudiobookRow ab = (await db.getAudiobookByBookKey('paired'))!;
    expect(ab.audiobookId, srt.audiobookId);

    expect((await materializeLegacyAudioRoots(db)).filled, 0);
    expect(
      (await db.getSrtBookByUid('srtbook_epub_paired'))!.audioPathsJson,
      isNull,
    );
    expect((await db.getAudiobookByBookKey('paired'))!.audioPathsJson, isNull);
  });

  test('the shelf missing-audio probe runs the repair first, so a filled row '
      'joins the broken-link check', () async {
    final Directory dir = folder('book', <String>['01.mp3', '02.mp3']);
    await srtRow('srt-1', root: dir.path);
    await materializeLegacyAudioRoots(db);
    await srtRow('srt-2', root: folder('late', <String>['01.mp3']).path);

    final Set<String> missing = await SrtBookRepository(
      db,
    ).probeMissingAudioUids();

    expect(missing, isEmpty);
    expect(
      stored((await db.getSrtBookByUid('srt-2'))!.audioPathsJson),
      local(<String>[p.join(tmp.path, 'late', '01.mp3')]),
    );
  });
}
