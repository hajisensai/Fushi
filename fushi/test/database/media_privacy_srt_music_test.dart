import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/privacy/media_privacy.dart';

/// D4（Discord 动态）：字幕书 / 有声书与音乐专辑补上「私密」一级。Discord 动态是它们
/// 第一条出站路径，[MediaPrivacySnapshot] 必须和其它宿主同口径判它们：自身被标、
/// （字幕书）所在合集被标，上锁蕴含私密；字幕书按 bookKey 问也认。
void main() {
  late FushiDatabase db;

  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> srt(String uid, {String bookKey = ''}) => db.upsertSrtBook(
    SrtBooksCompanion.insert(
      uid: uid,
      title: uid,
      srtPath: '/s/$uid.srt',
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
}
