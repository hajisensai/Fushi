import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

/// BUG-5955 同类（外部 PR #4880）：删掉有声书后，书架必须把原书卡还回来。
///
/// 书架顶替规则 [ReaderFushiSource.audiobookShadowedBookKeys] 按「有没有同 bookKey 的
/// srt_books 行」藏原书卡。旧版删除只删 `audiobooks` 半边，配对行留下来，原书卡永远回不来。
/// develop 的删除口一律按 I1 身份删全部行（[AudiobookRepository.deleteAudiobookIdentity]，
/// 行部分是 fushi_core 的 [FushiDatabase.deleteAudiobookIdentityRows]）；这里锁住删除弹窗
/// （`propagateDeletion: true`）与消费远端墓碑（`false`）两条调用形态的结果，以及从对端下载、
/// uid 保留对端键的配对行。存量修复见 fushi_core `migration_v187_test.dart` 段 5。
void main() {
  late FushiDatabase db;

  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> seedAudiobook(
    String bookKey, {
    required String pairedUid,
  }) async {
    await db
        .into(db.audiobooks)
        .insert(
          AudiobooksCompanion.insert(
            bookKey: bookKey,
            alignmentFormat: 'srt',
            alignmentPath: null,
          ),
        );
    await db
        .into(db.srtBooks)
        .insert(
          SrtBooksCompanion.insert(
            uid: pairedUid,
            title: 'Book',
            srtPath: null,
            importedAt: 1,
            bookKey: Value<String>(bookKey),
          ),
        );
  }

  Future<Set<String>> shadowed() async =>
      ReaderFushiSource.audiobookShadowedBookKeys(
        await SrtBookRepository(db).listAll(),
        formatOf: (String _) => BookFormat.epub,
      );

  for (final bool propagate in <bool>[true, false]) {
    test('deleteAudiobookIdentity(propagateDeletion: $propagate) gives the '
        'book card back', () async {
      await seedAudiobook('BK', pairedUid: 'srtbook_epub_BK');
      expect(await shadowed(), <String>{'BK'});

      await AudiobookRepository(db).deleteAudiobookIdentity(
        audiobookIdForBook('BK'),
        propagateDeletion: propagate,
      );

      expect(await db.getSrtBookByUid('srtbook_epub_BK'), isNull);
      expect(await db.getAudiobookByBookKey('BK'), isNull);
      expect(await shadowed(), isEmpty);
    });
  }

  test('a pair downloaded from a peer (uid keeps the peer key) is deleted '
      'with its audiobook', () async {
    await seedAudiobook('localKey', pairedUid: 'srtbook_epub_peerKey');
    expect(await shadowed(), <String>{'localKey'});

    await AudiobookRepository(
      db,
    ).deleteAudiobookIdentity(audiobookIdForBook('localKey'));

    expect(await db.getSrtBookByUid('srtbook_epub_peerKey'), isNull);
    expect(await shadowed(), isEmpty);
  });

  test('a subtitle-only book keeps shadowing its generated body', () async {
    await seedAudiobook('BK', pairedUid: 'srtbook_epub_BK');
    await db
        .into(db.srtBooks)
        .insert(
          SrtBooksCompanion.insert(
            uid: 'srtbook_1',
            title: 'Subtitle book',
            srtPath: null,
            importedAt: 1,
            bookKey: const Value<String>('generated-body'),
          ),
        );

    await AudiobookRepository(
      db,
    ).deleteAudiobookIdentity(audiobookIdForBook('BK'));

    expect(await shadowed(), <String>{'generated-body'});
  });
}
