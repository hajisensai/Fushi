// 作品级默认内容语言（反馈 b-dEyxLcFh）：单集自己的值 > 作品 > 其余；继承只在读取时算，
// 不写成员行；戳只推不退；合并 / 拆分把语言带过去。
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

void main() {
  late FushiDatabase db;
  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> addVideo(String uid, {String? language}) => db.upsertVideoBook(
    VideoBooksCompanion.insert(
      bookUid: uid,
      title: uid,
      videoPath: rootRegistry.toStored('/v/$uid.mkv'),
      language: Value<String?>(language),
    ),
  );

  Future<String?> declared(String uid, {int? collectionId}) async =>
      declaredContentLanguage(
        db,
        MediaKind.video,
        uid,
        own: (await db.getVideoBookByBookUid(uid))?.language,
        preferredCollectionId: collectionId,
      );

  test('未设置的集继承，用户设过的集保留；改 / 清作品语言立刻生效，后加的集也继承', () async {
    await addVideo('e1');
    await addVideo('e2', language: 'en');
    await addVideo('e3');
    final int cid = await db.createMediaCollection('S');
    await db.addToCollection(cid, MediaKind.video, 'e1');
    await db.addToCollection(cid, MediaKind.video, 'e2');
    expect(await declared('e1'), isNull);

    await db.updateMediaCollectionContentLanguage(cid, 'ja');
    expect(await declared('e1'), 'ja');
    expect(await declared('e2'), 'en');
    expect(await declared('e3'), isNull);
    // 只写合集行。
    expect((await db.getVideoBookByBookUid('e1'))!.language, isNull);
    expect((await db.getVideoBookByBookUid('e2'))!.language, 'en');

    await db.addToCollection(cid, MediaKind.video, 'e3');
    expect(await declared('e3'), 'ja');
    await db.updateVideoBookLanguage('e2', null);
    expect(await declared('e2'), 'ja', reason: '单集恢复自动后继承');

    await db.updateMediaCollectionContentLanguage(cid, null);
    expect(await declared('e1'), isNull);
  });

  test('同在几个合集：正以哪个打开用哪个，否则取 id 最小且设过语言的', () async {
    await addVideo('e1');
    final int bare = await db.createMediaCollection('A');
    final int ja = await db.createMediaCollection('B');
    final int ko = await db.createMediaCollection('C');
    for (final int id in <int>[bare, ja, ko]) {
      await db.addToCollection(id, MediaKind.video, 'e1');
    }
    await db.updateMediaCollectionContentLanguage(ko, 'ko');
    await db.updateMediaCollectionContentLanguage(ja, 'ja');
    expect(await declared('e1'), 'ja');
    expect(await declared('e1', collectionId: ko), 'ko');
    expect(await declared('e1', collectionId: bare), 'ja');
    // 整库读一次与逐条读结论一致。
    final WorkContentLanguages all = await WorkContentLanguages.load(
      db,
      MediaKind.video,
    );
    expect(all.entryKeys, <String>['e1']);
    expect(all.inheritedFor('e1', preferredCollectionId: ko), 'ko');
  });

  test('书按 book_key 问（成员表存 uid）；有声书卡以字幕书身份进合集，正文书也继承', () async {
    for (final String key in <String>['b1', 'b2']) {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: key,
          title: key,
          epubPath: '/$key.epub',
          extractDir: rootRegistry.toStored('/$key'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
        ),
      );
    }
    final int cid = await db.createMediaCollection('S');
    await db.addToCollection(cid, MediaKind.epub, 'b1');
    await db.updateMediaCollectionContentLanguage(cid, 'zh-Hant');
    expect(await declaredBookContentLanguage(db, 'b1'), 'zh-Hant');
    expect(await declaredBookContentLanguage(db, 'b2'), isNull);

    await db
        .into(db.srtBooks)
        .insert(
          SrtBooksCompanion.insert(
            uid: 's2',
            title: 's2',
            srtPath: rootRegistry.toStored('/s2.srt'),
            importedAt: 1,
            bookKey: const Value<String>('b2'),
          ),
        );
    await db.addToCollection(cid, MediaKind.srt, 's2');
    expect(await declaredBookContentLanguage(db, 'b2'), 'zh-Hant');
    expect(await declaredSrtBookContentLanguage(db, 's2'), 'zh-Hant');
    await db.updateEpubBookLanguage('b2', 'ja');
    expect(await declaredBookContentLanguage(db, 'b2'), 'ja');
  });

  test('戳只推不退；清除也推进；毒戳被下一次改动盖掉', () async {
    final int cid = await db.createMediaCollection('S');
    Future<MediaCollectionRow> row() async =>
        (await db.getMediaCollectionById(cid))!;
    expect((await row()).contentLanguageUpdatedAt, isNull);
    await db.updateMediaCollectionContentLanguage(cid, 'ja', nowMs: 1000);
    await db.updateMediaCollectionContentLanguage(cid, null, nowMs: 1000);
    expect((await row()).contentLanguage, isNull);
    expect((await row()).contentLanguageUpdatedAt, 1001);
    await db.setMediaCollectionContentLanguageState(
      cid,
      language: 'ko',
      updatedAtMs: 1 << 50,
    );
    await db.updateMediaCollectionContentLanguage(cid, 'ja', nowMs: 2000);
    expect((await row()).contentLanguageUpdatedAt, 2000);
  });

  test('合并 / 拆分带过去：目标没设过才带，设过又清掉的不动', () async {
    final int from = await db.createMediaCollection('from');
    final int fresh = await db.createMediaCollection('fresh');
    final int cleared = await db.createMediaCollection('cleared');
    await db.updateMediaCollectionContentLanguage(from, 'ja', nowMs: 10);
    await db.updateMediaCollectionContentLanguage(cleared, null, nowMs: 5);
    final MediaCollectionRow source = (await db.getMediaCollectionById(from))!;
    for (final int id in <int>[fresh, cleared]) {
      await db.carryCollectionContentLanguage(targetId: id, source: source);
    }
    final MediaCollectionRow f = (await db.getMediaCollectionById(fresh))!;
    expect(f.contentLanguage, 'ja');
    expect(f.contentLanguageUpdatedAt, 10);
    expect((await db.getMediaCollectionById(cleared))!.contentLanguage, isNull);
  });
}
