import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi_audio/fushi_audio.dart';

import '../../helpers/epub_zip_reader.dart';

// ── helpers ──────────────────────────────────────────────────────────────────

/// Creates a minimal [AudioCue] for testing.
AudioCue _cue({
  required int idx,
  required int startMs,
  required int endMs,
  required String text,
  String bookKey = 'test-book',
}) {
  return AudioCue()
    ..bookKey = bookKey
    ..chapterHref = 'srt://default'
    ..sentenceIndex = idx
    ..textFragmentId = 'srt://$idx'
    ..text = text
    ..startMs = startMs
    ..endMs = endMs
    ..audioFileIndex = 0;
}

/// Generates an EPUB in [dir] and returns the decoded [EpubZipReader].
Future<EpubZipReader> _generateAndRead(
  Directory dir, {
  required List<AudioCue> cues,
  String title = 'テスト',
  String? author,
  String? language = 'ja',
  List<AudioFileChapterSource> audioFiles = const <AudioFileChapterSource>[],
}) async {
  final String path = '${dir.path}/out.epub';
  await CuesToEpub.convert(
    title: title,
    author: author,
    cues: cues,
    audioFiles: audioFiles,
    outputPath: path,
    language: language,
  );
  return EpubZipReader(File(path).readAsBytesSync());
}

// ── tests ─────────────────────────────────────────────────────────────────────

void main() {
  late Directory tmpDir;

  setUp(() {
    tmpDir = Directory.systemTemp.createTempSync('cues_to_epub_test_');
  });

  tearDown(() {
    tmpDir.deleteSync(recursive: true);
  });

  // ── File structure ─────────────────────────────────────────────────────────

  group('EPUB file structure', () {
    test('必須ファイルが全て存在する', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [_cue(idx: 0, startMs: 0, endMs: 1000, text: 'こんにちは。')],
      );
      expect(zip.names, contains('mimetype'));
      expect(zip.names, contains('META-INF/container.xml'));
      expect(zip.names, contains('OEBPS/content.opf'));
      expect(zip.names, contains('OEBPS/toc.ncx'));
      expect(zip.names, contains('OEBPS/nav.xhtml'));
      expect(zip.names, contains('OEBPS/chapter-1.xhtml'));
    });

    test('mimetype が最初のエントリで内容が正しい', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [_cue(idx: 0, startMs: 0, endMs: 1000, text: 'テスト')],
      );
      expect(zip.firstEntry, 'mimetype');
      expect(zip['mimetype'], 'application/epub+zip');
    });

    test('container.xml が OPF を正しく参照する', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [_cue(idx: 0, startMs: 0, endMs: 1000, text: 'テスト')],
      );
      expect(
        zip['META-INF/container.xml'],
        contains('full-path="OEBPS/content.opf"'),
      );
    });

    test('出力ファイルが実際に作成される', () async {
      final path = '${tmpDir.path}/my_book.epub';
      final file = await CuesToEpub.convert(
        title: 'My Book',
        cues: [_cue(idx: 0, startMs: 0, endMs: 1000, text: 'テスト')],
        audioFiles: const <AudioFileChapterSource>[],
        outputPath: path,
        language: 'ja',
      );
      expect(file.existsSync(), isTrue);
      expect(file.lengthSync(), greaterThan(0));
    });
  });

  // ── OPF metadata ───────────────────────────────────────────────────────────

  group('content.opf', () {
    test('タイトルと著者が埋め込まれる', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [_cue(idx: 0, startMs: 0, endMs: 1000, text: 'テスト')],
        title: '猫の本',
        author: '夏目漱石',
      );
      expect(zip['OEBPS/content.opf'], contains('<dc:title>猫の本</dc:title>'));
      expect(
        zip['OEBPS/content.opf'],
        contains('<dc:creator>夏目漱石</dc:creator>'),
      );
    });

    test('著者省略時は dc:creator タグがない', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [_cue(idx: 0, startMs: 0, endMs: 1000, text: 'テスト')],
        title: '本',
        // author: null is the default — omit it
      );
      expect(zip['OEBPS/content.opf'], isNot(contains('dc:creator')));
    });

    test('spine に chapter-1 が含まれる', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [_cue(idx: 0, startMs: 0, endMs: 1000, text: 'テスト')],
      );
      expect(zip['OEBPS/content.opf'], contains('idref="chapter-1"'));
    });

    test('3 章なら spine に chapter-1〜3 が含まれる', () async {
      final cues = List.generate(
        1001,
        (i) => _cue(idx: i, startMs: i * 100, endMs: i * 100 + 50, text: 'A'),
      );
      final zip = await _generateAndRead(tmpDir, cues: cues);
      expect(zip['OEBPS/content.opf'], contains('idref="chapter-1"'));
      expect(zip['OEBPS/content.opf'], contains('idref="chapter-2"'));
      expect(zip['OEBPS/content.opf'], contains('idref="chapter-3"'));
    });
  });

  // ── Chapter XHTML content ──────────────────────────────────────────────────

  group('chapter XHTML', () {
    test('cue テキストが data 属性付き span に含まれる', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [
          _cue(idx: 0, startMs: 1000, endMs: 4230, text: '吾輩は猫である。'),
          _cue(idx: 1, startMs: 4500, endMs: 8100, text: '名前はまだない。'),
        ],
      );
      final xhtml = zip['OEBPS/chapter-1.xhtml']!;
      expect(xhtml, contains('data-cue-id="0"'));
      expect(xhtml, contains('data-start="1.000"'));
      expect(xhtml, contains('data-end="4.230"'));
      expect(xhtml, contains('吾輩は猫である。'));
      expect(xhtml, contains('data-cue-id="1"'));
      expect(xhtml, contains('名前はまだない。'));
    });

    // BUG-6229：言語は呼び出し側が渡した値そのもの（日本語の決め打ちはしない）。
    for (final String language in <String>['ja', 'zh-Hans', 'en']) {
      test('言語 $language が OPF dc:language・章・nav の xml:lang / lang に入る'
          '（text/html 下発では xml:lang が効かない）', () async {
        final zip = await _generateAndRead(
          tmpDir,
          cues: [_cue(idx: 0, startMs: 0, endMs: 1000, text: '猫')],
          language: language,
        );
        final String attrs = 'xml:lang="$language" lang="$language"';
        expect(zip['OEBPS/chapter-1.xhtml'], contains(attrs));
        expect(zip['OEBPS/nav.xhtml'], contains(attrs));
        expect(
          zip['OEBPS/content.opf'],
          contains('<dc:language>$language</dc:language>'),
        );
        expect(
          zip['OEBPS/content.opf'],
          contains('unique-identifier="uid" xml:lang="$language">'),
        );
      });
    }

    test('言語不明（null）は dc:language=und、文書には lang を付けない', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [_cue(idx: 0, startMs: 0, endMs: 1000, text: '猫')],
        language: null,
      );
      expect(
        zip['OEBPS/content.opf'],
        contains('<dc:language>und</dc:language>'),
      );
      expect(zip['OEBPS/content.opf'], isNot(contains('xml:lang')));
      for (final String name in <String>[
        'OEBPS/chapter-1.xhtml',
        'OEBPS/nav.xhtml',
      ]) {
        expect(zip[name], isNot(contains('lang=')), reason: name);
      }
    });

    test('cue なしでも chapter-1.xhtml が生成される', () async {
      final zip = await _generateAndRead(tmpDir, cues: []);
      expect(zip['OEBPS/chapter-1.xhtml'], isNotNull);
    });
  });

  // ── Paragraph grouping ─────────────────────────────────────────────────────

  group('段落分割', () {
    test('ギャップ < 2s → 同じ <p> に入る', () async {
      // gap = 400ms < 2000ms
      final zip = await _generateAndRead(
        tmpDir,
        cues: [
          _cue(idx: 0, startMs: 0, endMs: 1000, text: 'A'),
          _cue(idx: 1, startMs: 1400, endMs: 2000, text: 'B'),
        ],
      );
      final xhtml = zip['OEBPS/chapter-1.xhtml']!;
      expect(RegExp('<p>').allMatches(xhtml).length, 1);
    });

    test('ギャップ > 2s → 別の <p> に分かれる', () async {
      // gap = 3000ms > 2000ms
      final zip = await _generateAndRead(
        tmpDir,
        cues: [
          _cue(idx: 0, startMs: 0, endMs: 1000, text: 'A'),
          _cue(idx: 1, startMs: 4000, endMs: 5000, text: 'B'),
        ],
      );
      final xhtml = zip['OEBPS/chapter-1.xhtml']!;
      expect(RegExp('<p>').allMatches(xhtml).length, 2);
    });

    test('ちょうど 2000ms のギャップ → 同じ <p>（境界値）', () async {
      // gap = 2000ms is NOT > kParagraphGapMs, so same paragraph
      final zip = await _generateAndRead(
        tmpDir,
        cues: [
          _cue(idx: 0, startMs: 0, endMs: 1000, text: 'A'),
          _cue(idx: 1, startMs: 3000, endMs: 4000, text: 'B'),
        ],
      );
      final xhtml = zip['OEBPS/chapter-1.xhtml']!;
      expect(RegExp('<p>').allMatches(xhtml).length, 1);
    });
  });

  // ── Chapter splitting ──────────────────────────────────────────────────────

  group('チャプター分割', () {
    test('500 cue → 1 章', () async {
      final cues = List.generate(
        500,
        (i) => _cue(idx: i, startMs: i * 100, endMs: i * 100 + 50, text: 'X'),
      );
      final zip = await _generateAndRead(tmpDir, cues: cues);
      expect(zip['OEBPS/chapter-1.xhtml'], isNotNull);
      expect(zip.names, isNot(contains('OEBPS/chapter-2.xhtml')));
    });

    test('501 cue → 2 章', () async {
      final cues = List.generate(
        501,
        (i) => _cue(idx: i, startMs: i * 100, endMs: i * 100 + 50, text: 'X'),
      );
      final zip = await _generateAndRead(tmpDir, cues: cues);
      expect(zip['OEBPS/chapter-1.xhtml'], isNotNull);
      expect(zip['OEBPS/chapter-2.xhtml'], isNotNull);
      expect(zip.names, isNot(contains('OEBPS/chapter-3.xhtml')));
    });

    test('10 分超で章境界', () async {
      const tenMinMs = CuesToEpub.kMaxChapterDurationMs;
      final cues = [
        _cue(idx: 0, startMs: 0, endMs: tenMinMs - 1000, text: 'A'),
        _cue(
          idx: 1,
          startMs: tenMinMs + 1000,
          endMs: tenMinMs + 2000,
          text: 'B',
        ),
      ];
      final zip = await _generateAndRead(tmpDir, cues: cues);
      expect(zip['OEBPS/chapter-2.xhtml'], isNotNull);
    });

    test('空 cue リストでも chapter-1 が生成される', () async {
      final zip = await _generateAndRead(tmpDir, cues: []);
      expect(zip['OEBPS/chapter-1.xhtml'], isNotNull);
      expect(zip.names, isNot(contains('OEBPS/chapter-2.xhtml')));
    });
  });

  // ── XML escaping ───────────────────────────────────────────────────────────

  group('XML エスケープ', () {
    test("& < > \" ' がエスケープされる", () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [
          _cue(
            idx: 0,
            startMs: 0,
            endMs: 1000,
            text: "A&B <tag> \"quote\" 'apos'",
          ),
        ],
      );
      final xhtml = zip['OEBPS/chapter-1.xhtml']!;
      expect(xhtml, contains('A&amp;B'));
      expect(xhtml, contains('&lt;tag&gt;'));
      expect(xhtml, contains('&quot;quote&quot;'));
      expect(xhtml, contains('&apos;apos&apos;'));
    });

    test('タイトルの特殊文字も OPF でエスケープ', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [_cue(idx: 0, startMs: 0, endMs: 1000, text: 'テスト')],
        title: 'A & B',
      );
      expect(
        zip['OEBPS/content.opf'],
        contains('<dc:title>A &amp; B</dc:title>'),
      );
    });
  });

  // ── Timestamp precision ────────────────────────────────────────────────────

  group('タイムスタンプ精度', () {
    test('ミリ秒が 3 桁小数で出力される', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [_cue(idx: 0, startMs: 1234, endMs: 5678, text: 'テスト')],
      );
      final xhtml = zip['OEBPS/chapter-1.xhtml']!;
      expect(xhtml, contains('data-start="1.234"'));
      expect(xhtml, contains('data-end="5.678"'));
    });

    test('ちょうど 1 秒 (1000ms) は 1.000 になる', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [_cue(idx: 0, startMs: 1000, endMs: 2000, text: 'テスト')],
      );
      final xhtml = zip['OEBPS/chapter-1.xhtml']!;
      expect(xhtml, contains('data-start="1.000"'));
      expect(xhtml, contains('data-end="2.000"'));
    });
  });

  // #I2PeHK2ztE：转录书竖排时半角 ! ? 横躺。日文后的 1–2 个半角 ! ? 包成縦中横 span，
  // 文本本身不改（不转全角）。
  group('半角 ! ? の縦中横', () {
    test('日本語の直後の ! ? / !? は tcy span、文字は変えない', () {
      expect(CuesToEpub.typesetCueText('断る!'), '断る<span class="tcy">!</span>');
      expect(
        CuesToEpub.typesetCueText('何を? 知るかよ!'),
        '何を<span class="tcy">?</span> 知るかよ<span class="tcy">!</span>',
      );
      expect(
        CuesToEpub.typesetCueText('マジで!?」'),
        'マジで<span class="tcy">!?</span>」',
      );
      expect(
        CuesToEpub.typesetCueText('「えっ」!'),
        '「えっ」<span class="tcy">!</span>',
      );
    });

    test('英文・3 連以上・全角はそのまま（エスケープだけ）', () {
      expect(CuesToEpub.typesetCueText('Hello! OK?'), 'Hello! OK?');
      expect(CuesToEpub.typesetCueText('やった!!!'), 'やった!!!');
      expect(CuesToEpub.typesetCueText('断る！'), '断る！');
      expect(CuesToEpub.typesetCueText('A&B<!>'), 'A&amp;B&lt;!&gt;');
    });

    test('生成 XHTML に tcy の CSS と span が入る', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [_cue(idx: 0, startMs: 0, endMs: 1000, text: '断る!')],
      );
      final xhtml = zip['OEBPS/chapter-1.xhtml']!;
      expect(
        xhtml,
        contains(
          '.tcy{-webkit-text-combine:horizontal;text-combine-upright:all;}',
        ),
      );
      expect(xhtml, contains('>断る<span class="tcy">!</span></span>'));
    });
  });

  // ── chapters from the audio's own structure (proposal 8) ──────────────────

  group('chapters from embedded markers / file boundaries', () {
    test('marker titles reach headings, nav.xhtml and toc.ncx', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [
          _cue(idx: 0, startMs: 1000, endMs: 2000, text: '一'),
          _cue(idx: 1, startMs: 70000, endMs: 71000, text: '二'),
        ],
        audioFiles: const <AudioFileChapterSource>[
          AudioFileChapterSource(
            fileName: 'tale.m4b',
            markers: <AudioChapterMarker>[
              AudioChapterMarker(startMs: 0, title: 'Dawn & Dusk'),
              AudioChapterMarker(startMs: 60000, title: 'Night'),
            ],
          ),
        ],
      );
      expect(
        zip['OEBPS/chapter-1.xhtml'],
        contains('<h1>Dawn &amp; Dusk</h1>'),
      );
      expect(zip['OEBPS/chapter-2.xhtml'], contains('<h1>Night</h1>'));
      expect(zip['OEBPS/nav.xhtml'], contains('>Dawn &amp; Dusk</a>'));
      expect(zip['OEBPS/toc.ncx'], contains('<text>Night</text>'));
    });

    test('several files: one chapter per file', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [
          _cue(idx: 0, startMs: 0, endMs: 1000, text: 'a'),
          _cue(idx: 1, startMs: 0, endMs: 1000, text: 'b')..audioFileIndex = 1,
        ],
        audioFiles: const <AudioFileChapterSource>[
          AudioFileChapterSource(fileName: 'Part One.mp3'),
          AudioFileChapterSource(fileName: 'Part Two.mp3'),
        ],
      );
      expect(zip['OEBPS/chapter-1.xhtml'], contains('<h1>Part One</h1>'));
      expect(zip['OEBPS/chapter-2.xhtml'], contains('<h1>Part Two</h1>'));
    });

    test('untitled fallback keeps the historical labels', () async {
      final zip = await _generateAndRead(
        tmpDir,
        cues: [_cue(idx: 0, startMs: 0, endMs: 1000, text: 'a')],
        title: 'Only Book',
      );
      expect(zip['OEBPS/chapter-1.xhtml'], contains('<h1>Only Book</h1>'));
      expect(zip['OEBPS/nav.xhtml'], contains('>Chapter 1</a>'));
    });

    test(
      'the body gives back exactly the planned cue → chapter mapping',
      () async {
        final List<AudioCue> cues = <AudioCue>[
          for (int i = 0; i < 6; i++)
            _cue(
              idx: i,
              startMs: i * 30000,
              endMs: i * 30000 + 2000,
              text: 'x$i',
            )..audioFileIndex = i < 4 ? 0 : 1,
        ];
        const List<AudioFileChapterSource> audio = <AudioFileChapterSource>[
          AudioFileChapterSource(
            fileName: 'a.m4b',
            markers: <AudioChapterMarker>[
              AudioChapterMarker(startMs: 0, title: 'A1'),
              AudioChapterMarker(startMs: 50000, title: 'A2'),
            ],
          ),
          AudioFileChapterSource(fileName: 'b.m4b'),
        ];
        final zip = await _generateAndRead(
          tmpDir,
          cues: cues,
          audioFiles: audio,
        );
        final List<CueChapter> planned = planCueChapters(cues, audio).chapters;
        final GeneratedBodyCueChapters body =
            GeneratedBodyCueChapters.fromChapterXhtmls(<String?>[
              for (int i = 1; i <= planned.length; i++)
                zip['OEBPS/chapter-$i.xhtml'],
            ]);
        expect(zip['OEBPS/chapter-${planned.length + 1}.xhtml'], isNull);
        expect(body.chapterOfCue, <int, int>{
          for (int ch = 0; ch < planned.length; ch++)
            for (final AudioCue c in planned[ch].cues) c.sentenceIndex: ch,
        });
        expect(body.ranges, hasLength(3));
      },
    );
  });
}
