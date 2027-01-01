import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/audiobook/standalone_subtitle_book.dart';
import 'package:fushi_engine/media/audiobook/subtitle_body_anchor_remap.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// BUG-7063：同一本字幕书的两趟重建并发时，书内锚点只按各自看到的旧正文搬一次。
/// 走真实生成、落盘与迁移。
List<AudioCue> _cues(List<String> texts) => <AudioCue>[
  for (int i = 0; i < texts.length; i++)
    AudioCue()
      ..bookKey = 'b'
      ..chapterHref = 'srt://default'
      ..sentenceIndex = i
      ..textFragmentId = 'srt://$i'
      ..text = texts[i]
      ..startMs = i * 10000
      ..endMs = i * 10000 + 5000
      ..audioFileIndex = 0,
];

const List<String> _old = <String>[
  '吾輩は猫である。',
  '名前はまだ無い。',
  'どこで生れたかとんと見当がつかぬ。',
  '何でも薄暗いじめじめした所で泣いていた。',
  '吾輩はここで始めて人間というものを見た。',
  'しかもあとで聞くとそれは書生という種族であった。',
];

void main() {
  test('同一本书并发重建两次：阅读位置仍在原来那句', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    final Directory root = Directory.systemTemp.createTempSync('srt_serial_');
    EpubStorage.debugBaseDirectoryOverride = root.path;
    addTearDown(() async {
      EpubStorage.debugBaseDirectoryOverride = null;
      await db.close();
      root.deleteSync(recursive: true);
    });
    final String dir = p.join(root.path, 'body');
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'b',
        title: 'テスト',
        epubPath: 'b.epub',
        extractDir: rootRegistry.toStored(dir),
        chapterCount: 0,
        chaptersJson: '[]',
        importedAt: 1,
      ),
    );
    Future<bool> rebuild(List<String> texts) async =>
        rebuildGeneratedSubtitleBody(
          db: db,
          row: (await db.getEpubBook('b'))!,
          uid: 'srtbook_1',
          title: 'テスト',
          cues: _cues(texts),
          audioPaths: const <String>[],
        );
    BodyCue sentence(GeneratedBodyLayout layout, int id) => layout.chapters
        .expand((BodyChapter c) => c.cues)
        .firstWhere((BodyCue c) => c.cueId == id);

    expect(await rebuild(_old), isTrue);
    final GeneratedBodyLayout before = (await readGeneratedBodyLayout(dir))!;
    final String uid = (await db.getEpubBook('b'))!.uid;
    final ReaderProgressStore store = ReaderProgressStore(db);
    await store.commit(
      LocalProgressWrite(
        bookUid: uid,
        sectionIndex: 0,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.exact(sentence(before, 2).studyStart + 1),
      ),
    );

    // 新字幕在最前面多两句：每一趟迁移都把锚点往后推。
    final List<String> updated = <String>[
      'これは新しい前置きである。',
      'もう一つの前置き。',
      ..._old,
    ];
    expect(
      await Future.wait(<Future<bool>>[rebuild(updated), rebuild(updated)]),
      <bool>[true, true],
    );
    final GeneratedBodyLayout after = (await readGeneratedBodyLayout(dir))!;
    final ReaderPosition pos = (await store.findByBookUid(uid))!;
    expect(pos.sectionIndex, 0);
    expect(pos.charOffset, sentence(after, 4).studyStart + 1);
  });
}
