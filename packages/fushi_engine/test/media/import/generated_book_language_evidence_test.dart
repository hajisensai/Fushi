// BUG-6335：生成的书判语言时，取样只看读者看得到的正文；文字判定只代表书写系统，
// 与它同一书写系统的语言标签要保留。
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:fushi_engine/epub/ttu_book_rebuild.dart';
import 'package:fushi_engine/media/audiobook/text_to_epub.dart';
import 'package:fushi_engine/media/import/generated_book_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence.dart';
import 'package:test/test.dart';

const String _ja = '吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。';
const String _zh = '我们今天去图书馆看书，然后一起吃晚饭。这本书很有意思。';
const String _hi =
    'आज हम पुस्तकालय जाकर किताब पढ़ेंगे और फिर साथ में खाना खाएंगे।';
const String _uk =
    'Одного разу лисиця побачила виноград і захотіла його скуштувати.';
const String _fa = 'روزی روباهی انگورها را دید و خواست آنها را بخورد.';
const String _en = 'Once upon a time there was a fox who wanted the grapes.';

String _languageOf(Uint8List epub) {
  final ArchiveFile opf = ZipDecoder()
      .decodeBytes(epub)
      .files
      .singleWhere((ArchiveFile f) => f.name.endsWith('content.opf'));
  return RegExp(
    r'<dc:language>([^<]*)</dc:language>',
  ).firstMatch(utf8.decode(opf.content as List<int>))![1]!;
}

String _convert(String content, {String extension = 'html'}) => _languageOf(
  TextToEpub.convertText(
    content: content,
    title: 'Book',
    language: BookLanguageEvidence.none,
    chapterRule: TextChapterRule.automatic,
    extension: extension,
  ),
);

String? _fromFile(String name, String text) => resolveGeneratedBookLanguage(
  BookLanguageEvidence(sourceFileName: name),
  sampleText: <String>[text],
);

void main() {
  // 比取样上限（2 万字）长得多的样式 / 脚本。
  final String css = 'body .paragraph { color: red; margin: 0 }\n' * 2000;
  final String js = 'window.analytics = window.analytics || [];\n' * 2000;

  group('HTML import samples the parsed body', () {
    for (final (String text, String tag) in <(String, String)>[
      (_ja, 'ja'),
      (_zh, 'zh'),
      (_hi, 'hi'),
    ]) {
      test('$tag page with a large head (well-formed)', () {
        expect(
          _convert(
            '<html><head><title>Page</title><style>$css</style>'
            '<script>$js</script></head><body><p>$text</p></body></html>',
          ),
          tag,
        );
      });

      test('$tag page with a large head and body scripts (tag soup)', () {
        expect(
          _convert(
            '<!DOCTYPE html><html><head><meta charset="utf-8">'
            '<style>$css</style><body><script>$js</script>'
            '<style>$css</style><p>$text<br></body>',
          ),
          tag,
        );
      });
    }

    test('indentation does not use up the sample', () {
      expect(
        _convert('<html><body>${' \n' * 20000}<p>$_zh</p></body></html>'),
        'zh',
      );
      expect(_convert('${' ' * 40000}$_zh', extension: 'txt'), 'zh');
    });
  });

  test('a ッツ section with an inline stylesheet is judged by its text', () {
    final TtuRebuiltBook book = rebuildTtuBookAsEpub(
      TtuBookData(
        title: 'Book',
        styleSheet: '',
        elementHtml:
            '<div id="ttu-c1"><div class="ttu-book-html-wrapper">'
            '<div class="ttu-book-body-wrapper"><style>$css</style>'
            '<p>$_zh</p></div></div></div>',
        sections: <TtuBookSection>[
          TtuBookSection(reference: 'ttu-c1', charactersWeight: _zh.length),
        ],
        blobs: const <String, Uint8List>{},
      ),
      identifier: 'fushi-ttu-test',
      language: BookLanguageEvidence.none,
    );
    expect(_languageOf(book.epub), 'zh');
  });

  group('text only tells the writing system', () {
    test('a file-name tag in the same writing system is kept', () {
      expect(_fromFile('book.uk.txt', _uk), 'uk');
      expect(_fromFile('book.ukr.srt', _uk), 'uk');
      expect(_fromFile('book.bg.txt', _uk), 'bg');
      expect(_fromFile('book.sr-Cyrl.txt', _uk), 'sr-Cyrl');
      expect(_fromFile('book.fa.txt', _fa), 'fa');
      expect(_fromFile('book.fr.txt', _en), 'fr');
      expect(_fromFile('book.zh-Hant.txt', _zh), 'zh-Hant');
      expect(_fromFile('book.hi-Deva.txt', _hi), 'hi-Deva');
      expect(_fromFile('book.hin.srt', _hi), 'hi');
      expect(_fromFile('Show [hi-Deva].srt', _hi), 'hi-Deva');
      expect(_fromFile('Show [zh-Hans].hi.srt', _zh), 'zh-Hans');
      expect(_fromFile('Show [en].hi.srt', _en), 'en');
      expect(_fromFile('Show (English).hi.srt', _en), 'en');
      expect(_fromFile('Show.S01E01.English.hi.srt', _en), 'en');
      expect(_fromFile('Show.S01E01.nl.hi.srt', _en), 'nl');
      expect(_fromFile('Show.S01E01.sv.hi.srt', _en), 'sv');
      expect(_fromFile('Show.S01E01.ms.hi.srt', _en), 'ms');
      expect(_fromFile('Show.S01E01.en.1080p.HI.srt', _en), 'en');
      expect(_fromFile('Show.S01E01.en.2.hi.srt', _en), 'en');
      expect(_fromFile('No.Game.No.Life.hi.srt', _hi), 'hi');
      expect(_fromFile('It.2017.hi.srt', _hi), 'hi');
    });

    test('English words and channel tags in file names are not languages', () {
      for (final String name in const <String>[
        'Say.No.srt',
        'What.Is.srt',
        'Oh.My.srt',
        'To.Be.txt',
        'Dear.Ms.txt',
        'The.Cat.srt',
        'First.of.May.txt',
        'The.Big.Mac.srt',
        '[BS] Show.srt',
        'Story (My).txt',
        'Show.tv.srt',
        'The.English-Patient.txt',
      ]) {
        expect(fileNameLanguageTag(name), isNull, reason: name);
      }
    });

    test('file name tags keep only real subtags of the leading language', () {
      const Map<String, String> cases = <String, String>{
        'book.zh-Hans.srt': 'zh-Hans',
        'book.pt-BR.txt': 'pt-BR',
        'book.CHS_JPN.srt': 'zh',
        'book.ENG-JPN.srt': 'en',
        'book.en-sdh.srt': 'en',
        'book.English-SDH.srt': 'en',
        'book.Swedish.srt': 'sv',
        'book.jpn.ass': 'ja',
        'book.fr.txt': 'fr',
      };
      cases.forEach((String name, String want) {
        expect(fileNameLanguageTag(name), want, reason: name);
      });
      expect(languageTagFromName('Malayalam'), 'ml');
      expect(languageTagFromName('Cantonese'), 'yue');
      expect(languageTagFromName('Chinese (Cantonese)'), 'zh');
    });

    test(
      'HI / Hi-Fi / Hi-Def / invalid hi-* filenames stay untagged on Latin text',
      () {
        for (final String name in const <String>[
          'ep01.hi-sdh.srt',
          'ep01.hi-cc.srt',
          'ep01.hi-forced.srt',
          'Show [HI-EN].srt',
          'ep01.hi-en.srt',
          'Movie.Hi-Fi.srt',
          'Show [Hi-Fi].srt',
          'Movie.Hi-Def.srt',
          'Movie.2024.1080p.WEB-DL.HI.srt',
        ]) {
          expect(_fromFile(name, _en), isNull, reason: name);
        }
      },
    );

    test('a tag in another writing system loses to the text', () {
      expect(_fromFile('book.uk.txt', _ja), 'ja');
      expect(_fromFile('book.ja.txt', _zh), 'zh');
      expect(_fromFile('book.en.txt', _hi), 'hi');
      expect(_fromFile('book.hi.txt', _ja), 'ja');
      expect(_fromFile('book.fa.txt', _uk), 'ru');
      expect(_fromFile('book.sr-Latn.txt', _uk), 'ru');
    });

    test('subtitle evidence follows the same rule', () {
      String? resolve(String? tagged, String? detected) =>
          resolveSubtitleEvidenceLanguage(tagged: tagged, detected: detected);
      expect(resolve('uk', 'ru'), 'uk');
      expect(resolve('fa', 'ar'), 'fa');
      expect(resolve('mr', 'hi'), 'mr');
      expect(resolve('ne', 'hi'), 'ne');
      expect(resolve('hi-Deva', 'hi'), 'hi-Deva');
      expect(resolve('hi-Latn', 'en'), 'hi-Latn');
      expect(resolve('en', 'hi'), 'hi');
      expect(resolve('sr', 'en'), 'sr');
      expect(resolve('sr', 'ru'), 'sr');
      expect(resolve('ja-JP', 'en'), 'en');
      expect(resolve('el', 'en'), 'en');
      expect(resolve('fr', 'ru'), 'ru');
      expect(resolve(null, 'ru'), 'ru');
      expect(resolve('uk', null), 'uk');
    });
  });
}
