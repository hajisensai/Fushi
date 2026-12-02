import 'package:drift/native.dart';
import 'package:fushi_audio/src/audiobook/audiobook_repository.dart';
import 'package:fushi_audio/src/audiobook/srt_book_model.dart';
import 'package:fushi_audio/src/audiobook/srt_book_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// v183 I1 复审第 5 轮：库操作的 `book:<bookKey>` 入口判「这本正文是不是独立字幕书由 cue
/// 生成的正文」只经 [AudiobookRepository.standaloneSrtForGeneratedBody]（按身份绑定），
/// 与 `srt:<uid>` 入口按 `SrtBook.textBookKey` 判的是同一件事。
void main() {
  late FushiDatabase db;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> seedStandalone(String uid, String bodyKey) =>
      SrtBookRepository(db).save(
        SrtBook()
          ..uid = uid
          ..title = uid
          ..srtPath = '/src/$uid.srt'
          ..importedAt = 1
          ..bookKey = bodyKey,
      );

  test('独立字幕书的生成正文换算回那本字幕书', () async {
    await seedStandalone('srtbook_1', 'body_1');
    final SrtBook? owner = await AudiobookRepository(
      db,
    ).standaloneSrtForGeneratedBody('body_1');
    expect(owner?.uid, 'srtbook_1');
    expect(owner?.textBookKey, isNull);
  });

  test('正文书（有 bk: 身份）不算生成正文；没有任何有声书的正文也不算', () async {
    final AudiobookRepository repo = AudiobookRepository(db);
    await repo.ensureAudiobook('book_2');
    expect(await repo.standaloneSrtForGeneratedBody('book_2'), isNull);
    expect(await repo.standaloneSrtForGeneratedBody('book_3'), isNull);
    expect(await repo.standaloneSrtForGeneratedBody(''), isNull);
  });

  test('正文名下既有 bk: 身份又有指向它的独立字幕书：按 bk: 算正文书', () async {
    final AudiobookRepository repo = AudiobookRepository(db);
    await seedStandalone('srtbook_4', 'book_4');
    await repo.ensureAudiobook('book_4');
    expect(await repo.standaloneSrtForGeneratedBody('book_4'), isNull);
  });
}
