// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/lib/**
//
// BUG-6354：Fushi 自己生成的书（字幕书 / 有声书正文、TXT / 粘贴文本、在线小说、网页小说、
// ッツ 导出重建的书）标什么语言只有 [resolveGeneratedBookLanguage] 一个判据；生成器不许再写死语言。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/import/generated_book_language.dart';
import 'package:fushi_engine/models/content_language.dart';

import '../../helpers/source_corpus.dart';
import '../../helpers/source_mask.dart';

const String _ja = '吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。';
const String _zh = '我们今天去图书馆看书，然后一起吃晚饭。这本书很有意思。';
const String _hi =
    'आज हम पुस्तकालय जाकर किताब पढ़ेंगे और फिर साथ में खाना खाएंगे।';
const String _en = 'Once upon a time there was a fox who wanted the grapes.';

String? _resolve(BookLanguageEvidence evidence, [String text = '']) =>
    resolveGeneratedBookLanguage(evidence, sampleText: <String>[text]);

void main() {
  group('resolveGeneratedBookLanguage priority', () {
    test('picked > source metadata > file-name tag / text', () {
      expect(
        _resolve(
          const BookLanguageEvidence(
            picked: 'ko',
            sourceMetadata: 'zh',
            sourceFileName: 'book.en.srt',
          ),
          _ja,
        ),
        'ko',
      );
      expect(
        _resolve(
          const BookLanguageEvidence(
            sourceMetadata: 'Chinese',
            sourceFileName: 'book.en.srt',
          ),
          _ja,
        ),
        'zh',
      );
    });

    test('blank / und / unrecognised declarations fall through', () {
      expect(
        _resolve(
          const BookLanguageEvidence(picked: '  ', sourceMetadata: 'und'),
          _zh,
        ),
        'zh',
      );
      expect(
        _resolve(const BookLanguageEvidence(sourceMetadata: 'Klingon'), _ja),
        'ja',
      );
    });

    test('text detection: kana → ja, Han only → zh, Devanagari → hi', () {
      expect(_resolve(BookLanguageEvidence.none, _ja), 'ja');
      expect(_resolve(BookLanguageEvidence.none, _zh), 'zh');
      expect(_resolve(BookLanguageEvidence.none, _hi), 'hi');
    });

    test(
      'Devanagari text beats a wrong file-name tag and preserves hi-Deva',
      () {
        expect(
          _resolve(const BookLanguageEvidence(sourceFileName: 'x.en.srt'), _hi),
          'hi',
        );
        expect(
          _resolve(
            const BookLanguageEvidence(sourceFileName: 'x.hi-Deva.srt'),
            _hi,
          ),
          'hi-Deva',
        );
      },
    );

    test('CJK text beats a wrong file-name tag (fansub tags lie)', () {
      expect(
        _resolve(const BookLanguageEvidence(sourceFileName: 'x.ja.srt'), _zh),
        'zh',
      );
    });

    test('a tag that agrees with the text keeps its script subtag', () {
      expect(
        _resolve(
          const BookLanguageEvidence(sourceFileName: 'x.zh-Hant.srt'),
          _zh,
        ),
        'zh-Hant',
      );
    });

    test('Latin text: the tag names the language; untagged → unknown', () {
      expect(
        _resolve(const BookLanguageEvidence(sourceFileName: 'x.fr.txt'), _en),
        'fr',
      );
      expect(
        _resolve(
          const BookLanguageEvidence(sourceFileName: 'Show.S01E01.fr.hi.srt'),
          'Bonjour tout le monde, comment allez-vous aujourd hui ?',
        ),
        'fr',
      );
      expect(
        _resolve(const BookLanguageEvidence(sourceFileName: 'x.eng.srt'), _en),
        'en',
      );
      expect(_resolve(BookLanguageEvidence.none, _en), isNull);
    });

    test('nothing to go on → null (unknown, reader uses the default)', () {
      expect(_resolve(BookLanguageEvidence.none), isNull);
      expect(_resolve(BookLanguageEvidence.none, '猫'), isNull);
    });

    test('markup in the sample does not count as Latin text', () {
      final String html = List<String>.filled(
        20,
        '<p class="paragraph-style-long-name">我们看书。</p>',
      ).join();
      expect(_resolve(BookLanguageEvidence.none, html), 'zh');
    });
  });

  group('declaredLanguageTag', () {
    test('BCP 47 tags keep subtags; aliases / ISO 639-2 fold to 639-1', () {
      expect(declaredLanguageTag('zh-Hant-TW'), 'zh-Hant-TW');
      expect(declaredLanguageTag('ja_JP'), 'ja-JP');
      expect(declaredLanguageTag('jpn'), 'ja');
      expect(declaredLanguageTag('jp'), 'ja');
      expect(declaredLanguageTag('chi'), 'zh');
      expect(declaredLanguageTag('EN'), 'en');
    });

    test('language names (Audiobookshelf free text, plugin names)', () {
      expect(declaredLanguageTag('English'), 'en');
      expect(declaredLanguageTag('Japanese'), 'ja');
      expect(declaredLanguageTag('中文, 汉语'), 'zh');
      expect(declaredLanguageTag('Français'), 'fr');
      expect(declaredLanguageTag('Hindi'), 'hi');
      expect(declaredLanguageTag('हिन्दी'), 'hi');
      expect(declaredLanguageTag('हिंदी'), 'hi');
      expect(declaredLanguageTag('印地语'), 'hi');
      expect(declaredLanguageTag('hin'), 'hi');
      expect(declaredLanguageTag('hi-IN'), 'hi-IN');
    });

    test('empty / und / unknown → null', () {
      expect(declaredLanguageTag(null), isNull);
      expect(declaredLanguageTag(''), isNull);
      expect(declaredLanguageTag('und'), isNull);
      expect(declaredLanguageTag('Klingon'), isNull);
    });
  });

  group('fileNameLanguageTag', () {
    test('second-to-last dotted segment and bracket markers', () {
      expect(fileNameLanguageTag('/a/b/book.zh-Hans.srt'), 'zh-Hans');
      expect(fileNameLanguageTag('ep01.jpn.ass'), 'ja');
      expect(fileNameLanguageTag('Show [CHS].srt'), 'zh');
      expect(fileNameLanguageTag('book.hi.srt'), 'hi');
      expect(fileNameLanguageTag('book.hin.ass'), 'hi');
      expect(fileNameLanguageTag('book.hi-IN.txt'), 'hi-IN');
      expect(fileNameLanguageTag('Show [Hindi].srt'), 'hi');
      expect(fileNameLanguageTag('Hi Score Girl.srt'), isNull);
      expect(fileNameLanguageTag('Show.S01E01.en.hi.srt'), 'en');
      expect(fileNameLanguageTag('Show.S01E01.fr.hi.srt'), 'fr');
      expect(fileNameLanguageTag('Show.S01E01.nl.hi.srt'), 'nl');
      expect(fileNameLanguageTag('Show.S01E01.sv.hi.srt'), 'sv');
      expect(fileNameLanguageTag('Show.S01E01.ms.hi.srt'), 'ms');
      expect(fileNameLanguageTag('Show.S01E01.English.hi.srt'), 'en');
      expect(fileNameLanguageTag('Show.S01E01.en.forced.hi.srt'), 'en');
      expect(fileNameLanguageTag('Show.S01E01.en.1080p.HI.srt'), 'en');
      expect(fileNameLanguageTag('Show.S01E01.en.2.hi.srt'), 'en');
      expect(fileNameLanguageTag('Show [en].hi.srt'), 'en');
      expect(fileNameLanguageTag('Show (English).hi.srt'), 'en');
      expect(fileNameLanguageTag('Show [zh-Hans].hi.srt'), 'zh-Hans');
      expect(fileNameLanguageTag('Show [hi-Deva].srt'), 'hi-Deva');
      expect(fileNameLanguageTag('No.Game.No.Life.hi.srt'), 'hi');
      expect(fileNameLanguageTag('It.2017.hi.srt'), 'hi');
      for (final String nonHindi in const <String>[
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
        expect(fileNameLanguageTag(nonHindi), isNull, reason: nonHindi);
      }
    });

    test('short non-language segments are not tags', () {
      expect(fileNameLanguageTag('disc.cd.srt'), isNull);
      expect(fileNameLanguageTag('Fables.srt'), isNull);
    });
  });

  test('resolveContentLanguage treats und as unset', () {
    expect(resolveContentLanguage(explicit: 'und', globalDefault: 'zh'), 'zh');
  });

  // 按类守住：生成 / 组装书的代码里不许再出现写死的语言，语言只能来自上面的判据。
  group('no generator hard-codes a document language', () {
    test('the scan sees every way of writing one', () {
      for (final String source in <String>[
        """'<html xml:lang="ja" lang="ja">'""",
        """'<package version="3.0" xml:lang="ja">'""",
        "'<dc:language>ja</dc:language>'",
        "Uint8List build({String languageTag = 'ja'}) {}",
        "Uint8List build({\n  String? language =\n      'zh-Hans',\n}) {}",
        "EpubPackage(title: title, languageTag: 'ja')",
        'EpubBuilder.assemble(language: "en")',
        "languageTag: language ?? 'ja',",
      ]) {
        expect(_hardCodedLanguage(source), isNotEmpty, reason: source);
      }
      for (final String source in <String>[
        r"""'<html xml:lang="$tag" lang="$tag">'""",
        r"'<dc:language>${epubOpfLanguage(tag)}</dc:language>'",
        "// 以前写死 <dc:language>ja</dc:language>、languageTag: 'ja'",
        'EpubPackage(title: title, languageTag: language)',
        "status?.name ?? 'all'",
      ]) {
        expect(_hardCodedLanguage(source), isEmpty, reason: source);
      }
    });

    test('generators and their callers', () {
      final List<String> scanned = <String>[];
      final List<String> offenders = <String>[];
      final List<String> roots = <String>[
        'lib',
        for (final FileSystemEntity package in Directory(
          '../packages',
        ).listSync())
          if (package is Directory &&
              Directory('${package.path}/lib').existsSync())
            '${package.path}/lib',
      ];
      for (final SourceFile file in <SourceFile>[
        for (final String root in roots) ...dartSourcesUnder(root),
      ]) {
        // 只看生成书的代码与它们的调用方（TTS 的 SSML、刮削的图片语言等不是书）。
        if (!mentionsAny(file.masked, _kBookGeneratorMarks)) continue;
        scanned.add(file.path);
        for (final int offset in _hardCodedLanguage(file.text)) {
          final int line =
              '\n'.allMatches(file.text.substring(0, offset)).length + 1;
          offenders.add('${file.path}:$line');
        }
      }
      expect(
        scanned,
        containsAll(<String>[
          'lib/src/media/novel/online_book/lnreader_epub_assembler.dart',
          'lib/src/sync/external_reader_import/external_reader_import_service.dart',
          '../packages/fushi_audio/lib/src/matching/epub_builder.dart',
          '../packages/fushi_engine/lib/epub/ttu_book_rebuild.dart',
          '../packages/fushi_engine/lib/media/audiobook/text_to_epub.dart',
        ]),
      );
      expect(
        offenders,
        isEmpty,
        reason:
            'generated documents take their language from '
            'resolveGeneratedBookLanguage / EpubBuilder.languageAttributes',
      );
    });
  });
}

/// 出现其一 = 这个文件生成书，或调用了生成书的入口。
const List<String> _kBookGeneratorMarks = <String>[
  'http://www.w3.org/1999/xhtml',
  'dc:language',
  'EpubBuilder',
  'EpubPackage',
  'CuesToEpub',
  'TextToEpub',
  'LnReaderEpubAssembler',
  'LnReaderOnlineEpubRequest',
  'rebuildTtuBookAsEpub',
  'importStandaloneSubtitleBook',
  'importAudiobookshelfSubtitleBook',
  'GeneratedSubtitleBody',
];

/// 写死的书语言：文档 / OPF 里的字面量，以及语言形参的默认值、实参、`??` 兜底
/// （默认值不出现在生成的文档旁边，只查文档字面量拦不住它）。
final List<RegExp> _kHardCodedLanguage = <RegExp>[
  RegExp(r"""xml:lang=\\?["'][A-Za-z]"""),
  RegExp(r'<dc:language>[A-Za-z]'),
  RegExp(
    r"""\blanguage(?:Tag)?\s*(?:[:=]|\?\?)\s*(?:const\s+)?["'][A-Za-z]""",
    caseSensitive: false,
  ),
];

/// [source] 里（注释不算）写死语言的位置。
List<int> _hardCodedLanguage(String source) {
  final String code = maskComments(source);
  return <int>[
    for (final RegExp pattern in _kHardCodedLanguage)
      for (final RegExpMatch m in pattern.allMatches(code)) m.start,
  ];
}
