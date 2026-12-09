import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/privacy/media_privacy.dart';

/// D4（Discord 动态，拍板 pr4659「私密是所有种类都有的」）：字幕书 / 有声书与音乐补上
/// 「私密」一级。[MediaPrivacySnapshot] 必须和其它宿主同口径判它们：自身被标、（字幕书）
/// 所在合集被标、（音乐曲目）所在专辑被标或来自隐私音乐来源，上锁蕴含私密；字幕书按
/// bookKey 问也认，按 bookKey 问「书」时同一本书也认；年度总结的活动域判定同口径。
void main() {
  late FushiDatabase db;

  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> srt(String uid, {String bookKey = ''}) => db.upsertSrtBook(
    SrtBooksCompanion.insert(
      uid: uid,
      title: uid,
      srtPath: rootRegistry.toStored('/s/$uid.srt'),
      importedAt: 0,
      bookKey: Value<String>(bookKey),
    ),
  );

  Future<int> collection(String name, {bool locked = false}) async {
    final int id = await db.createMediaCollection(name);
    if (locked) {
      await db.setMediaLocked(
        TagHostKind.collection,
        collectionTagEntryKey(id),
        true,
      );
    } else {
      await db.setMediaPrivate(
        TagHostKind.collection,
        collectionTagEntryKey(id),
        true,
      );
    }
    return id;
  }

  test('空库：字幕书 / 专辑都不私密，快照为空', () async {
    final MediaPrivacySnapshot snap = await MediaPrivacySnapshot.load(db);
    expect(snap.isEmpty, isTrue);
    expect(snap.isSrtBookPrivate('s1'), isFalse);
    expect(snap.isMusicAlbumPrivate('a1'), isFalse);
    expect(MediaPrivacySnapshot.none.isSrtBookPrivate('s1'), isFalse);
    expect(MediaPrivacySnapshot.none.isMusicAlbumPrivate('a1'), isFalse);
  });

  test('字幕书自身被标私密：按 uid 与 bookKey 都认；取消后回到公开', () async {
    await srt('s1', bookKey: 'hoshi://book/s1');
    await srt('s2');
    await db.setMediaPrivate(TagHostKind.srt, 's1', true);

    MediaPrivacySnapshot snap = await MediaPrivacySnapshot.load(db);
    expect(snap.isEmpty, isFalse);
    expect(snap.isSrtBookPrivate('s1'), isTrue);
    expect(snap.isSrtBookPrivate('hoshi://book/s1'), isTrue);
    expect(snap.isSrtBookPrivate('s2'), isFalse);
    // 字幕书的标记不串到别的宿主种类。
    expect(snap.isBookPrivate('s1'), isFalse);

    await db.setMediaPrivate(TagHostKind.srt, 's1', false);
    snap = await MediaPrivacySnapshot.load(db);
    expect(snap.isSrtBookPrivate('s1'), isFalse);
    expect(snap.isEmpty, isTrue);
  });

  test('字幕书在私密合集里 → 私密（uid 与 bookKey）；公开合集不算', () async {
    await srt('s1', bookKey: 'hoshi://book/s1');
    await srt('s2');
    final int secret = await collection('秘');
    final int open = await db.createMediaCollection('开');
    await db.addToCollection(secret, MediaKind.srt, 's1');
    await db.addToCollection(open, MediaKind.srt, 's2');

    final MediaPrivacySnapshot snap = await MediaPrivacySnapshot.load(db);
    expect(snap.isSrtBookPrivate('s1'), isTrue);
    expect(snap.isSrtBookPrivate('hoshi://book/s1'), isTrue);
    expect(snap.isSrtBookPrivate('s2'), isFalse);
  });

  test('字幕书自身上锁或在上锁合集里 → 私密（上锁蕴含私密）', () async {
    await srt('own', bookKey: 'hoshi://book/own');
    await srt('member');
    await db.setMediaLocked(TagHostKind.srt, 'own', true);
    final int vault = await collection('锁柜', locked: true);
    await db.addToCollection(vault, MediaKind.srt, 'member');

    final MediaPrivacySnapshot snap = await MediaPrivacySnapshot.load(db);
    expect(snap.isSrtBookPrivate('own'), isTrue);
    expect(snap.isSrtBookPrivate('hoshi://book/own'), isTrue);
    expect(snap.isSrtBookPrivate('member'), isTrue);
  });

  test('音乐专辑自身被标私密 → 私密；别的专辑不受影响', () async {
    await db.setMediaPrivate(TagHostKind.musicAlbum, 'album-1', true);

    final MediaPrivacySnapshot snap = await MediaPrivacySnapshot.load(db);
    expect(snap.isEmpty, isFalse);
    expect(snap.isMusicAlbumPrivate('album-1'), isTrue);
    expect(snap.isMusicAlbumPrivate('album-2'), isFalse);
  });

  test('音乐专辑上锁 → 私密（上锁蕴含私密）', () async {
    await db.setMediaLocked(TagHostKind.musicAlbum, 'album-1', true);

    final MediaPrivacySnapshot snap = await MediaPrivacySnapshot.load(db);
    expect(snap.isMusicAlbumPrivate('album-1'), isTrue);
  });

  Future<int> musicSource({bool private = false}) async {
    final int id = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Music',
        mediaKind: SourceLibraryKind.music.dbValue,
        rootPath: '/srv/music',
        createdAt: 1000,
      ),
    );
    if (private) await db.updateMediaSourcePrivate(id, true);
    return id;
  }

  Future<void> track(String uid, {String? album, int? sourceId}) => db
      .into(db.musicTracks)
      .insert(
        MusicTracksCompanion.insert(
          trackUid: uid,
          albumUid: Value<String?>(album),
          sourceId: Value<int?>(sourceId),
          path: rootRegistry.toStored('/srv/music/$uid.flac'),
          title: uid,
          fileMtimeAt: 1,
          fileSize: 1,
          addedAt: 1,
        ),
      );

  test('私密字幕书按 bookKey 问「书」也私密（同一本书），按 uid 问书不串', () async {
    await srt('own', bookKey: 'hoshi://book/own');
    await srt('member', bookKey: 'hoshi://book/member');
    await db.setMediaPrivate(TagHostKind.srt, 'own', true);
    final int secret = await collection('秘');
    await db.addToCollection(secret, MediaKind.srt, 'member');

    final MediaPrivacySnapshot snap = await MediaPrivacySnapshot.load(db);
    expect(snap.isBookPrivate('hoshi://book/own'), isTrue);
    expect(snap.isBookPrivate('hoshi://book/member'), isTrue);
    expect(snap.isBookPrivate('own'), isFalse);
    expect(
      snap.isActivityMediaPrivate(ActivityMediaKind.book, 'hoshi://book/own'),
      isTrue,
    );
  });

  test('音乐曲目：所在专辑私密 / 上锁 → 私密；年度总结的活动域按曲目判', () async {
    await track('t1', album: 'secret');
    await track('t2', album: 'vault');
    await track('t3', album: 'open');
    await track('loose');
    await db.setMediaPrivate(TagHostKind.musicAlbum, 'secret', true);
    await db.setMediaLocked(TagHostKind.musicAlbum, 'vault', true);

    final MediaPrivacySnapshot snap = await MediaPrivacySnapshot.load(db);
    expect(snap.isMusicTrackPrivate('t1'), isTrue);
    expect(snap.isMusicTrackPrivate('t2'), isTrue);
    expect(snap.isMusicTrackPrivate('t3'), isFalse);
    expect(snap.isMusicTrackPrivate('loose'), isFalse);
    expect(snap.isActivityMediaPrivate(ActivityMediaKind.music, 't1'), isTrue);
    expect(snap.isActivityMediaPrivate(ActivityMediaKind.music, 't3'), isFalse);
  });

  test('隐私音乐来源：曲目（含散曲）私密，专辑继承私密下限', () async {
    final int secret = await musicSource(private: true);
    final int open = await musicSource();
    await track('s-album', album: 'a1', sourceId: secret);
    await track('s-loose', sourceId: secret);
    await track('o-album', album: 'a2', sourceId: open);

    final MediaPrivacySnapshot snap = await MediaPrivacySnapshot.load(db);
    expect(snap.isMusicTrackPrivate('s-album'), isTrue);
    expect(snap.isMusicTrackPrivate('s-loose'), isTrue);
    expect(snap.isMusicTrackPrivate('o-album'), isFalse);
    expect(
      (await privateSourceLibraryContaining(
        db,
        TagHostKind.musicAlbum,
        'a1',
      ))?.id,
      secret,
    );
    expect(
      await privateSourceLibraryContaining(db, TagHostKind.musicAlbum, 'a2'),
      isNull,
    );
  });

  test('移除隐私音乐来源：曲目所在专辑补上作品级私密', () async {
    final int secret = await musicSource(private: true);
    await track('t1', album: 'a1', sourceId: secret);
    await track('loose', sourceId: secret);

    await db.deleteMediaSource(secret);

    expect(await db.isMediaPrivate(TagHostKind.musicAlbum, 'a1'), isTrue);
    final MediaPrivacySnapshot snap = await MediaPrivacySnapshot.load(db);
    expect(snap.isMusicTrackPrivate('t1'), isTrue);
  });
}
