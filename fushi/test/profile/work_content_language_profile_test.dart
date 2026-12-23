import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/reader/page/manga_profile_resolver.dart';
import 'package:fushi/src/profile/book_profile_context.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/fake_anki_repository.dart';

/// 反馈 b-dEyxLcFh：打开单集时「按语言绑定自动切配置方案」要吃到作品级继承值。
void main() {
  late FushiDatabase db;
  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  test('视频：没设语言的集按作品语言命中语言绑定；设过的集按自己的', () async {
    for (final (String uid, String? language) in <(String, String?)>[
      ('e1', null),
      ('e2', 'en'),
    ]) {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: uid,
          title: uid,
          videoPath: rootRegistry.toStored('/$uid.mkv'),
          language: Value<String?>(language),
        ),
      );
    }
    final int ja = await db.createMediaCollection('S');
    final int ko = await db.createMediaCollection('S2');
    for (final int id in <int>[ja, ko]) {
      await db.addToCollection(id, MediaKind.video, 'e1');
    }
    await db.addToCollection(ja, MediaKind.video, 'e2');
    // 只在对端的一集：本机没有视频行，成员行照样在合集里。
    await db.addToCollection(ja, MediaKind.video, 'remote-only');
    await db.updateMediaCollectionContentLanguage(ja, 'ja-JP');
    await db.updateMediaCollectionContentLanguage(ko, 'ko');

    final ProfileRepository repo = ProfileRepository(db, FakeAnkiRepository());
    await repo.ensureDefaultProfile();
    final int japanese = await repo.createProfile('Japanese');
    await repo.setLanguageBinding('ja', japanese);

    Future<int?> profileOf(String uid, {int? collectionId}) async {
      final ({ProfileMediaKind mediaType, String? languageTag}) work =
          await resolveVideoProfileContext(db, uid, collectionId: collectionId);
      return repo.resolveProfileId(
        bookUid: uid,
        languageTag: work.languageTag,
        mediaType: work.mediaType,
      );
    }

    expect(await profileOf('e1'), japanese);
    expect(await profileOf('e1', collectionId: ko), isNot(japanese));
    expect(await profileOf('e2'), isNot(japanese));
    expect(await profileOf('remote-only'), japanese);
    expect((await resolveWorkProfileContext(db, 'e1')).languageTag, 'ja-JP');
  });

  test('书与漫画：没有自己语言时继承，EPUB 自己声明的优先', () async {
    for (final (String key, String? language) in <(String, String?)>[
      ('b1', null),
      ('b2', 'en'),
    ]) {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: key,
          title: key,
          epubPath: '/$key.epub',
          extractDir: rootRegistry.toStored('/$key'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
          language: Value<String?>(language),
        ),
      );
    }
    final int cid = await db.createMediaCollection('S');
    await db.addToCollection(cid, MediaKind.epub, 'b1');
    await db.addToCollection(cid, MediaKind.epub, 'b2');
    await db.updateMediaCollectionContentLanguage(cid, 'ja');
    expect((await resolveBookProfileContext(db, 'b1')).languageTag, 'ja');
    expect((await resolveBookProfileContext(db, 'b2')).languageTag, 'en');

    String? entered;
    await MangaProfileResolver(
      database: db,
      bookKey: 'b1',
      enterWorkSession: (String? tag) async => entered = tag,
    ).resolveAndApply();
    expect(entered, 'ja');
  });
}
