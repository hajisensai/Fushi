import 'package:drift/native.dart';
import 'package:fushi_audio/src/audiobook/audiobook_model.dart';
import 'package:fushi_audio/src/audiobook/srt_book_model.dart';
import 'package:fushi_audio/src/audiobook/srt_book_repository.dart';
import 'package:fushi_audio/src/parsers/srt_parser.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 拍板台 pr4882b：`srt_books.cues_not_split_files_json` 是这组 cue 的属性，唯一写口
/// [SrtBookRepository.saveCues] 随 cue 整组重写——换了 cue 不会留下上一组的结论；配对行
/// （健康度在 `audiobooks`）恒为 NULL。
void main() {
  late FushiDatabase db;
  late SrtBookRepository repo;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = SrtBookRepository(db);
  });

  tearDown(() async => db.close());

  AudioCue cue(String bookKey) => AudioCue()
    ..bookKey = bookKey
    ..chapterHref = SrtParser.defaultChapter
    ..sentenceIndex = 0
    ..textFragmentId = 's0'
    ..text = 't0'
    ..startMs = 0
    ..endMs = 1000
    ..audioFileIndex = 0;

  Future<String?> rawColumn(String uid) async =>
      (await db.getSrtBookByUid(uid))!.cuesNotSplitFilesJson;

  test('独立字幕书：结论随 cue 写下、读成模型字段；下一组 cue 不带结论就清掉', () async {
    await repo.save(
      SrtBook()
        ..uid = 'srtbook_1'
        ..title = 'Demo'
        ..srtPath = ''
        ..importedAt = 1,
    );
    expect((await repo.findByUid('srtbook_1'))!.cuesNotSplitFiles, isNull);

    await repo.saveCues(
      uid: 'srtbook_1',
      cues: <AudioCue>[cue('srtbook_1')],
      cuesNotSplitFiles: const <String>['02.mp3', '03.mp3'],
    );
    expect((await repo.findByUid('srtbook_1'))!.cuesNotSplitFiles, <String>[
      '02.mp3',
      '03.mp3',
    ]);
    expect(await repo.cuesFor('srtbook_1'), hasLength(1));

    await repo.saveCues(uid: 'srtbook_1', cues: <AudioCue>[cue('srtbook_1')]);
    expect(await rawColumn('srtbook_1'), isNull);
    expect((await repo.findByUid('srtbook_1'))!.cuesNotSplitFiles, isNull);

    // 空清单与没传同义（结论只在真有探不出时长的文件时成立）。
    await repo.saveCues(
      uid: 'srtbook_1',
      cues: const <AudioCue>[],
      cuesNotSplitFiles: const <String>[],
    );
    expect(await rawColumn('srtbook_1'), isNull);
  });

  test('配对行：cue 落在正文 bookKey 下，这一列恒为 NULL', () async {
    await repo.save(
      SrtBook()
        ..uid = 'srtbook_epub_ttu-1'
        ..title = 'Paired'
        ..srtPath = ''
        ..importedAt = 1
        ..bookKey = 'ttu-1',
    );
    expect(await repo.stateKeyOf('srtbook_epub_ttu-1'), 'ttu-1');
    await repo.saveCues(
      uid: 'srtbook_epub_ttu-1',
      cues: <AudioCue>[cue('ttu-1')],
      cuesNotSplitFiles: const <String>['02.mp3'],
    );
    expect(await rawColumn('srtbook_epub_ttu-1'), isNull);
  });

  test('编解码：NULL / 空 / 坏 JSON / 非数组都读成 null，只收非空字符串', () {
    expect(encodeCuesNotSplitFiles(null), isNull);
    expect(encodeCuesNotSplitFiles(const <String>[]), isNull);
    expect(
      decodeCuesNotSplitFiles(encodeCuesNotSplitFiles(const <String>['a.mp3'])),
      <String>['a.mp3'],
    );
    expect(decodeCuesNotSplitFiles(null), isNull);
    expect(decodeCuesNotSplitFiles(''), isNull);
    expect(decodeCuesNotSplitFiles('not json'), isNull);
    expect(decodeCuesNotSplitFiles('{"a":1}'), isNull);
    expect(decodeCuesNotSplitFiles('[]'), isNull);
    expect(decodeCuesNotSplitFiles('[1, "", "b.mp3"]'), <String>['b.mp3']);
  });
}
