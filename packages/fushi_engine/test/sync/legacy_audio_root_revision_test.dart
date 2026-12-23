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
/// The revision signs the stored (logical) audio paths in order (plus subtitle and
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
        db,
        audiobook: null,
        srtBook: legacy,
      );
      final AudiobookContentState reference = await audiobookContentState(
        db,
        audiobook: null,
        srtBook: listed,
      );
      expect(repaired.hasAudio, isTrue);
      expect(repaired.revision, reference.revision);

      // Running the repair again is a no-op and the revision stays put.
      expect((await materializeLegacyAudioRoots(db)).filled, 0);
      expect(
        (await audiobookContentState(
          db,
          audiobook: null,
          srtBook: (await db.getSrtBookByUid('legacy'))!,
        )).revision,
        repaired.revision,
      );
    },
  );

  // iOS 升级换容器、用户搬数据根：库里的逻辑路径不变，解析出的绝对路径全变。内容版本
  // 不能跟着变，否则整个有声书库会被判成改过、重新推拉一遍（BUG-6374）。
  test('moving the managed root keeps the content revision', () async {
    final Directory tmp = Directory.systemTemp.createTempSync('fushi_move_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    addTearDown(rootRegistry.reset);
    Directory at(String name) => Directory(p.join(tmp.path, name));
    void use(String name) => rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{
        StorageRootId.documents: at(name).path,
      }),
    );
    at('container-1').createSync();
    use('container-1');
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final String audio = p.join(at('container-1').path, 'a.mp3');
    final String srt = p.join(at('container-1').path, 'a.srt');
    for (final String path in <String>[audio, srt]) {
      File(path).writeAsStringSync(path);
    }
    await db.upsertSrtBook(
      SrtBooksCompanion.insert(
        uid: 'solo',
        title: 'solo',
        srtPath: rootRegistry.toStored(srt),
        importedAt: 1,
        audioPathsJson: Value<List<StoredPathElement>?>(
          rootRegistry.toStoredAll(<String>[audio]),
        ),
      ),
    );
    Future<AudiobookContentState> state() async => audiobookContentState(
      db,
      audiobook: null,
      srtBook: (await db.getSrtBookByUid('solo'))!,
    );
    final AudiobookContentState before = await state();
    expect(before.hasAudio, isTrue);

    at('container-1').renameSync(at('container-2').path);
    use('container-2');
    final AudiobookContentState after = await state();
    expect(after.hasAudio, isTrue);
    expect(after.revision, before.revision);
  });
}
