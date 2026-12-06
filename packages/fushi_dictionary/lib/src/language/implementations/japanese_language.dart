import 'dart:async';
import 'dart:collection';

import 'package:material_ui/material_ui.dart';
import 'package:kana_kit/kana_kit.dart';
import 'package:fushi_dictionary/src/language/ruby_text.dart';

import '../../lookup/tokenization_service.dart';
import '../../formats/yomichan_dictionary_format.dart';
import '../../models/dictionary_entry.dart';
import '../language_base.dart';
import '../learning_language.dart';
import '../language_utils.dart';

/// Language implementation of the Japanese language.
class JapaneseLanguage extends Language {
  JapaneseLanguage._privateConstructor()
    : super(
        languageName: '日本語',
        languageCode: kJapaneseLanguageCode,
        countryCode: 'JP',
        threeLetterCode: 'jpn',
        preferVerticalReading: true,
        textDirection: TextDirection.ltr,
        isSpaceDelimited: false,
        textBaseline: TextBaseline.ideographic,
        helloWorld: 'こんにちは世界',
        standardFormat: YomichanFormat.instance,
        defaultFontFamily: 'NotoSansJP',
      );

  /// Get the singleton instance of this language.
  static JapaneseLanguage get instance => _instance;

  static final JapaneseLanguage _instance =
      JapaneseLanguage._privateConstructor();

  /// Used for processing Japanese characters from Kana to Romaji and so on.
  static KanaKit kanaKit = const KanaKit();

  /// Used to cache furigana segments for already generated [DictionaryEntry]
  /// items.
  static const int _maxSegmentsCacheSize = 500;
  final LinkedHashMap<DictionaryEntry, List<RubyTextData>?> segmentsCache =
      LinkedHashMap<DictionaryEntry, List<RubyTextData>?>();

  @override
  Future<void> prepareResources() async {}

  /// 最长匹配分词（[TokenizationService.words]：引擎 isolate 里一次原生调用切完
  /// 整段，结果按句缓存）。
  @override
  Future<List<String>> textToWords(String text) =>
      TokenizationService.words(text);

  /// [textToWords] 的同一次切分，外加每段的读音，批量——浏览器扩展 yomitan
  /// `tokenize` 端点用（[TokenizationService.wordsWithReadings]）。
  Future<List<List<({String text, String reading})>>> textsToWordsWithReadings(
    List<String> texts,
  ) => TokenizationService.wordsWithReadings(texts);

  @override
  Future<String> wordFromIndex({required String text, required int index}) =>
      TokenizationService.wordAt(text: text, index: index);

  @override
  Widget getTermReadingOverrideWidget({
    required BuildContext context,
    required double dictionaryFontSize,
    required DictionaryEntry entry,
    required Function(String) onSearch,
  }) {
    TextStyle indexStyle(int index, String character) {
      if (kanaKit.isKanji(character)) {
        return const TextStyle(
          decoration: TextDecoration.underline,
          decorationStyle: TextDecorationStyle.dotted,
        );
      } else {
        return const TextStyle();
      }
    }

    void indexAction(int index, String character) {
      if (kanaKit.isKanji(character)) {
        onSearch(character);
      }
    }

    if (entry.reading.isEmpty) {
      return RubyText(
        [RubyTextData(entry.word)],
        style: Theme.of(
          context,
        ).textTheme.titleLarge!.copyWith(fontWeight: FontWeight.bold),
        rubyStyle: Theme.of(context).textTheme.labelSmall,
        indexAction: indexAction,
        indexStyle: indexStyle,
      );
    }

    List<RubyTextData>? segments = fetchFurigana(entry: entry);
    return RubyText(
      segments ?? [RubyTextData(entry.word, ruby: entry.reading)],
      style: Theme.of(
        context,
      ).textTheme.titleLarge!.copyWith(fontWeight: FontWeight.bold),
      rubyStyle: Theme.of(context).textTheme.labelSmall,
      indexAction: indexAction,
      indexStyle: indexStyle,
    );
  }

  List<RubyTextData>? fetchFurigana({required DictionaryEntry entry}) {
    final cached = segmentsCache.remove(entry);
    if (cached != null) {
      segmentsCache[entry] = cached;
      return cached;
    }
    List<RubyTextData> furigana = LanguageUtils.distributeFurigana(
      entry: entry,
    );

    segmentsCache[entry] = furigana;
    while (segmentsCache.length > _maxSegmentsCacheSize) {
      segmentsCache.remove(segmentsCache.keys.first);
    }

    return furigana;
  }

  @override
  Widget getPitchWidget({
    required double dictionaryFontSize,
    required BuildContext context,
    required String reading,
    required int downstep,
  }) {
    List<Widget> listWidgets = [];

    Color color = Theme.of(context).brightness == Brightness.dark
        ? Colors.white
        : Colors.black;

    Widget getAccentTop(String text) {
      return Container(
        padding: const EdgeInsets.only(top: 1),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: color)),
        ),
        child: Text(
          text,
          style: TextStyle(color: color, fontSize: dictionaryFontSize),
        ),
      );
    }

    Widget getAccentEnd(String text) {
      return Container(
        padding: const EdgeInsets.only(top: 1),
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: color),
            right: BorderSide(color: color),
          ),
        ),
        child: Text(
          text,
          style: TextStyle(color: color, fontSize: dictionaryFontSize),
        ),
      );
    }

    Widget getAccentNone(String text) {
      return Container(
        padding: const EdgeInsets.only(top: 1),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: Colors.transparent)),
        ),
        child: Text(
          text,
          style: TextStyle(color: color, fontSize: dictionaryFontSize),
        ),
      );
    }

    List<String> moras = [];
    for (int i = 0; i < reading.length; i++) {
      String current = reading[i];
      String? next;
      if (i + 1 < reading.length) {
        next = reading[i + 1];
      }

      if (next != null && 'ゃゅょぁぃぅぇぉャュョァィゥェォ'.contains(next)) {
        moras.add(current + next);
        i += 1;
        continue;
      } else {
        moras.add(current);
      }
    }

    if (downstep == 0) {
      for (int i = 0; i < moras.length; i++) {
        if (i == 0) {
          listWidgets.add(getAccentNone(moras[i]));
        } else {
          listWidgets.add(getAccentTop(moras[i]));
        }
      }
    } else {
      for (int i = 0; i < moras.length; i++) {
        if (i == 0 && i != downstep - 1) {
          listWidgets.add(getAccentNone(moras[i]));
        } else if (i < downstep - 1) {
          listWidgets.add(getAccentTop(moras[i]));
        } else if (i == downstep - 1) {
          listWidgets.add(getAccentEnd(moras[i]));
        } else {
          listWidgets.add(getAccentNone(moras[i]));
        }
      }
    }

    listWidgets.add(
      Text(
        ' [$downstep]  ',
        style: TextStyle(color: color, fontSize: dictionaryFontSize),
      ),
    );

    Widget widget = Wrap(
      crossAxisAlignment: WrapCrossAlignment.end,
      children: listWidgets,
    );

    return widget;
  }
}
