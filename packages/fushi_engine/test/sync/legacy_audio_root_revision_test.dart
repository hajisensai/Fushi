import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio_core.dart'
    show materializeLegacyAudioRoots;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/audiobook_content_revision.dart'
    show AudiobookContentState, audiobookContentState;
import 'package:fushi_engine/sync/sync_asset_package_service.dart'
    show resolvePlayableAudiobookAudioPaths;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// The startup repair writes a legacy folder-mode row's file list into
/// `audioPathsJson`. Peers keep the content revision they downloaded and treat
/// a different value as "the host changed this book" (offer to download it
/// again), so the repair must not change the revision.
///
/// The revision signs the resolved audio paths in order (plus subtitle and
/// alignment files), not the columns they came from. Before this change a
/// folder row resolved by enumerating its folder in name order; the repair
/// stores exactly that list. So "folder row after the repair" must sign the
/// same as "files-mode row with the name-order list", which is what the old
/// folder enumeration signed.
void main() {
  late Directory tmp;
  late FushiDatabase db;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_legacy_rev_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  test(
    'the repair does not change the content revision (no re-download)',
    () async {
      final Directory dir = Directory(p.join(tmp.path, 'folder'))
        ..createSync(recursive: true);
      for (final String name in <String>['10.mp3', '2.mp3', '1.mp3']) {
        File(p.join(dir.path, name)).writeAsStringSync(name);
      }
      final String srtPath = p.join(tmp.path, 'book.srt');
      File(srtPath).writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nx\n');
      final List<String> nameOrder = <String>[
        p.join(dir.path, '1.mp3'),
        p.join(dir.path, '2.mp3'),
        p.join(dir.path, '10.mp3'),
      ];

      await db.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'legacy',
          title: 'legacy',
          srtPath: rootRegistry.toStored(srtPath),
          importedAt: 1,
          audioRoot: Value<StoredPath?>(rootRegistry.toStored(dir.path)),
        ),
      );
      await db.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'listed',
          title: 'listed',
          srtPath: rootRegistry.toStored(srtPath),
          importedAt: 1,
          audioPathsJson: Value<List<StoredPathElement>?>(
            rootRegistry.toStoredAll(nameOrder),
          ),
        ),
      );

      expect((await materializeLegacyAudioRoots(db)).filled, 1);

      final SrtBookRow legacy = (await db.getSrtBookByUid('legacy'))!;
      final SrtBookRow listed = (await db.getSrtBookByUid('listed'))!;
      expect(
        await resolvePlayableAudiobookAudioPaths(
          legacy.audioPathsJson,
          rootRegistry.tryResolveNullable(legacy.audioRoot),
        ),
        rootRegistry.localPathsOrEmpty(rootRegistry.toStoredAll(nameOrder)),
        reason: 'the stored list is the old name-order enumeration',
      );
      final AudiobookContentState repaired = await audiobookContentState(
        audiobook: null,
        srtBook: legacy,
      );
      final AudiobookContentState reference = await audiobookContentState(
        audiobook: null,
        srtBook: listed,
      );
      expect(repaired.hasAudio, isTrue);
      expect(repaired.revision, reference.revision);

      // Running the repair again is a no-op and the revision stays put.
      expect((await materializeLegacyAudioRoots(db)).filled, 0);
      expect(
        (await audiobookContentState(
          audiobook: null,
          srtBook: (await db.getSrtBookByUid('legacy'))!,
        )).revision,
        repaired.revision,
      );
    },
  );
}
