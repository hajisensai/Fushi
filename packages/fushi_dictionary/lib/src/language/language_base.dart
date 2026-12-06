/// [Language] 抽象类（依赖 material：TextDirection / Widget / DictionaryFormat）。
/// 原在 `language.dart`；那份文件改为零 Flutter（查词结果构建，供无头服务端复用），
/// 本类整体原样搬到这里，由 `fushi_dictionary.dart` 一并导出。
library;

import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:material_ui/material_ui.dart';

import '../formats/dictionary_format.dart';
import '../models/dictionary_entry.dart';
import '../models/dictionary_search_result.dart';
import 'language_utils.dart';
import '../models/fushi_text_selection.dart';

/// Defines common characteristics required for tuning locale and text
/// segmentation behaviour for different languages. Override the variables
/// and functions of this abstract class in order to implement a target
/// language.
abstract class Language {
  /// Initialise the language with the required details.
  Language({
    required this.languageName,
    required this.languageCode,
    required this.threeLetterCode,
    required this.countryCode,
    required this.textDirection,
    required this.preferVerticalReading,
    required this.isSpaceDelimited,
    required this.textBaseline,
    required this.helloWorld,
    required this.standardFormat,
    required this.defaultFontFamily,
  });

  /// The name of the language, as known to native speakers.
  ///
  /// For example, in the case of Japanese, this is '日本語'.
  /// In the case of American English, this is 'English (US)'.
  final String languageName;

  /// The ISO 639-1 code or the international standard language code.
  ///
  /// For example, in the case of Japanese, this is 'ja'.
  /// In the case of English, this is 'en'.
  final String languageCode;

  /// The ISO 639-3 code or the international standard language code.
  ///
  /// For example, in the case of Japanese, this is 'jpn'.
  /// In the case of English, this is 'eng'.
  final String threeLetterCode;

  /// The ISO 3166-1 code or the international standard name of country.
  ///
  /// For example, in the case of Japanese, this is 'JP'.
  /// In the case of (American) English, this is 'US'.
  final String countryCode;

  /// The reading direction of the language, for which reading should be
  /// given a specific format by default. For example, Arabic is RTL, while
  /// English is LTR.
  final TextDirection textDirection;

  /// Whether or not this language should prefer vertical reading.
  final bool preferVerticalReading;

  /// Whether or not this language essentially relies on spaces to  commonly
  /// separate and discern words.
  final bool isSpaceDelimited;

  /// If this language uses an alphabetic or ideographic text baseline.
  final TextBaseline textBaseline;

  /// Testing text for the language's basic use. This is useful for testing
  /// and pre-loading the database for use.
  final String helloWorld;

  /// A standard format that dictionaries of this language can be found in.
  /// This is only to set this as the default last selected format on first
  /// time setup.
  final DictionaryFormat standardFormat;

  /// Default font for a language.
  final String defaultFontFamily;

  /// Whether or not [initialise] has been called for the language.
  bool _initialised = false;

  /// This function is run at startup or when changing languages. It is not
  /// called again if already run.
  Future<void> initialise() async {
    if (_initialised) {
      return;
    } else {
      await prepareResources();
      _initialised = true;
    }
  }

  /// Extract a [Locale] from the language code and country code.
  Locale get locale => Locale(languageCode, countryCode);

  /// Prepare text segmentation tools and other dependencies necessary for this
  /// langauge to function.
  Future<void> prepareResources();

  /// Given paragraph text and an index, yield the part of the text such that
  /// the result is a sentence. Different languages may decide to use different
  /// delimiters.
  FushiTextSelection getSentenceFromParagraph({
    required String paragraph,
    required int index,
    required int startOffset,
    required int endOffset,
  }) {
    List<String> sentences = getSentences(paragraph);
    int currentIndex = 0;
    String sentenceToReturn = paragraph;

    int sentenceLength = 0;

    for (String sentence in sentences) {
      sentenceToReturn = sentence;
      sentenceLength = sentence.length;

      currentIndex += sentenceLength;
      if (currentIndex > index) {
        break;
      }
    }

    final int rawStart = sentenceLength - currentIndex + startOffset;
    final int rawEnd = sentenceLength - currentIndex + endOffset;
    TextRange range = TextRange(
      start: rawStart.clamp(0, sentenceToReturn.length),
      end: rawEnd.clamp(0, sentenceToReturn.length),
    );
    return FushiTextSelection(text: sentenceToReturn, range: range);
  }

  /// Returns a list of sentences for a block of text.
  List<String> getSentences(String text) {
    RegExp regex = RegExp(r'.{1,}?([。.?？!！]+|\n)');

    Iterable<Match> matches = regex.allMatches(text);

    if (matches.isEmpty) {
      return [text];
    }

    List<String> sentences = regex.allMatchesWithSep(text);

    return sentences;
  }

  /// The language and country code separated by a dash.
  String get languageCountryCode => '$languageCode-$countryCode';

  /// Given unsegmented [text], perform text segmentation particular to the
  /// language and return a list of parsed words (in order; joined back they
  /// equal [text]).
  ///
  /// For example, in the case of Japanese, '日本語は難しいです。', this should
  /// ideally return a list containing '日本語', 'は', '難しい', 'です', '。'.
  ///
  /// 异步：分词在词典引擎 isolate 里跑，宿主 isolate 上没有同步分词。要在 build
  /// 里用结果的调用方先用 `TokenizationService.peek` 看缓存、没有就显示未分词文本，
  /// 等这里的结果到了再补上。
  Future<List<String>> textToWords(String text);

  /// The word starting at [index] of [text] (the engine's longest match at that
  /// position; one code unit when nothing matches; '' when out of range).
  ///
  /// 例：'日本語は難しいです。'、index 0 → '日本語'。
  Future<String> wordFromIndex({required String text, required int index});

  /// Get final highlight length after a dictionary search.
  int getFinalHighlightLength({
    required DictionarySearchResult? result,
    required String searchTerm,
  }) {
    if (isSpaceDelimited) {
      RegExp regex = RegExp('[ ]');

      int numberOfWords =
          result?.entries.firstOrNull?.word.splitWithDelim(regex).length ?? 1;
      List<String> searchTermWords = searchTerm.splitWithDelim(regex);
      return searchTermWords.sublist(0, numberOfWords).join().length;
    } else {
      return max(1, result?.bestLength ?? 0);
    }
  }

  /// Some languages may want to display custom widgets rather than the built
  /// in word and reading text that is there by default. For example, Japanese
  /// may want to display a furigana widget instead.
  Widget getTermReadingOverrideWidget({
    required BuildContext context,
    required double dictionaryFontSize,
    required DictionaryEntry entry,
    required Function(String) onSearch,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          entry.word,
          style: Theme.of(
            context,
          ).textTheme.titleLarge!.copyWith(fontWeight: FontWeight.bold),
        ),
        Text(entry.reading, style: Theme.of(context).textTheme.titleMedium),
      ],
    );
  }

  /// Some languages may have custom widgets for generating pronunciation
  /// diagrams.
  Widget getPitchWidget({
    required double dictionaryFontSize,
    required BuildContext context,
    required String reading,
    required int downstep,
  }) {
    return const SizedBox.shrink();
  }
}
