import 'package:drift/native.dart';
import 'package:fushi_audio/src/audiobook/audiobook_repository.dart';
import 'package:fushi_audio/src/audiobook/srt_book_model.dart';
import 'package:fushi_audio/src/audiobook/srt_book_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// v183 I1 复审第 5 轮：库操作的 `book:<bookKey>` 入口判「这本正文是不是独立字幕书由 cue
/// 生成的正文」只经 [AudiobookRepository.standaloneSrtForGeneratedBody]（按身份绑定），
/// 与 `srt:<uid>` 入口按 `SrtBook.textBookKey` 判的是同一件事。
///
/// 第 6 轮：判据收进建行入口 [AudiobookRepository.ensureAudiobook]
/// （[AudiobookRepository.requireBodyBook]），换音频 / 换字幕 / 回写健康度都经它，服务端
/// CLI `audiobook align`、TTS 渲染、导入对话框、扫描器等上层入口绕不开。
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
    // v182 留下的形态（那时往生成正文上挂有声书不拦）：直接建行，不经仓库入口。
    await db.ensureAudiobookRow('book_4');
    expect(await repo.standaloneSrtForGeneratedBody('book_4'), isNull);
    // 已有 bk: 身份的正文照常能换字幕 / 音频。
    await repo.requireBodyBook('book_4');
    await repo.replaceAudio(bookKey: 'book_4', audioPaths: <String>['/a.mp3']);
  });

  test('往生成正文上挂有声书：建行入口拒绝，不造第二个身份', () async {
    final AudiobookRepository repo = AudiobookRepository(db);
    await seedStandalone('srtbook_5', 'body_5');
    final Matcher refused = throwsA(
      isA<AudiobookOnGeneratedBodyException>()
          .having(
            (AudiobookOnGeneratedBodyException e) => e.bookKey,
            'bookKey',
            'body_5',
          )
          .having(
            (AudiobookOnGeneratedBodyException e) => e.srtBook.uid,
            'srtBook.uid',
            'srtbook_5',
          ),
    );
    await expectLater(repo.requireBodyBook('body_5'), refused);
    await expectLater(repo.ensureAudiobook('body_5'), refused);
    await expectLater(
      repo.replaceAudio(bookKey: 'body_5', audioPaths: <String>['/a.mp3']),
      refused,
    );
    await expectLater(
      repo.replaceAlignment(
        bookKey: 'body_5',
        format: 'srt',
        path: StoredPath.external('/sub.srt'),
      ),
      refused,
    );
    expect(await db.getAudiobookByBookKey('body_5'), isNull);
    expect(
      (await repo.standaloneSrtForGeneratedBody('body_5'))?.uid,
      'srtbook_5',
    );
    // 没有任何有声书的普通正文照常放行。
    await repo.requireBodyBook('book_6');
  });
}
