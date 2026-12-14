import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/utils/components/content_language_picker.dart';

/// 翻阅的「词典组」（spec §4.7、待决 D2 先派生）：查词此刻可见的词典（与
/// `DictionarySelection` 同源的可见性 + 顺序）里，词头语言 = 所选语言的那些；不建分组实体。
///
/// 语言默认取顺序里第一本可见词典的词头语言；页脚的「日语 · 9 本 ▾」可在已装词典的语言
/// 之间换（会话内记住，不落偏好）。词典是否可翻阅由引擎的 `headwordStates` 判：不能
/// 按 `formatKey` 认 MDX——本机导入（MDX / DSL / Yomitan 一律走 native 导入器）都以
/// `formatKey: 'yomichan'` 落库。引擎对 Yomitan 这类非简单词典回 `unsupported`，
/// [resolve] 把这些名字排除，组里就只剩可翻阅 / 建索引中的。
class DictBrowseGroups {
  DictBrowseGroups({required this.dictionaries, required this.selection});

  /// 此刻查词生效的那份词典（`AppModel.lookupViewDictionaries`）。
  final List<Dictionary> Function() dictionaries;

  /// 此刻查词的可见性与顺序（`AppModel.lookupSelection`）。
  final DictionarySelection Function() selection;

  /// 用户在页脚选的语言；null = 跟默认。`''` = 全部词典（不分语言）。
  String? chosenLanguage;

  static const String allLanguages = '';

  /// 引擎说不能翻阅的词典（`HeadwordIndexState.unsupported`）：最近一次 [resolve] 的结果。
  Set<String> _unsupported = const <String>{};
  Set<String> get unsupported => _unsupported;

  /// 按刚读到的索引状态（[termDictionaryNames] 全部词典的）定下哪些不能翻阅，返回此刻的
  /// 词典组。状态里没有的词典按不能翻阅算。由控制器每次重读成功后调（读失败不调，组
  /// 保持上一次）。
  List<DictBrowseDictionary> resolve(Map<String, HeadwordIndexState> states) {
    _unsupported = <String>{
      for (final String n in termDictionaryNames())
        if ((states[n] ?? HeadwordIndexState.unsupported) ==
            HeadwordIndexState.unsupported)
          n,
    };
    return group();
  }

  /// 查词此刻可见的全部词条词典名（会话据此一次问齐引擎状态）。
  List<String> termDictionaryNames() => <String>[
    for (final Dictionary d in _visible(includeUnsupported: true)) d.name,
  ];

  /// 可见的本机词条词典（去掉引擎说不能翻阅的），按查词顺序。
  List<Dictionary> _visible({bool includeUnsupported = false}) {
    final DictionarySelection sel = selection();
    final Map<String, Dictionary> byName = <String, Dictionary>{
      for (final Dictionary d in dictionaries())
        if (d.type == DictionaryType.term &&
            !sel.hiddenDictionaryNames.contains(d.name) &&
            (includeUnsupported || !_unsupported.contains(d.name)))
          d.name: d,
    };
    final List<Dictionary> ordered = <Dictionary>[
      for (final String name in sel.termDictionaryOrder)
        if (byName.remove(name) case final Dictionary d) d,
    ];
    ordered.addAll(byName.values);
    return ordered;
  }

  static String _languageOf(Dictionary d) => d.effectiveSourceLanguage ?? '';

  /// 已装可见词典里出现过的词头语言（按首次出现顺序；未声明语言的不列）。
  List<String> languages() {
    final List<String> out = <String>[];
    for (final Dictionary d in _visible()) {
      final String lang = _languageOf(d);
      if (lang.isNotEmpty && !out.contains(lang)) out.add(lang);
    }
    return out;
  }

  /// 生效的语言：用户选的（仍存在时），否则第一本可见词典的词头语言；都没有 = 全部。
  String get language {
    final List<String> langs = languages();
    final String? chosen = chosenLanguage;
    if (chosen != null && (chosen == allLanguages || langs.contains(chosen))) {
      return chosen;
    }
    return langs.isEmpty ? allLanguages : langs.first;
  }

  List<DictBrowseDictionary> group() {
    final String lang = language;
    return <DictBrowseDictionary>[
      for (final Dictionary d in _visible())
        if (lang == allLanguages ||
            _languageOf(d) == lang ||
            _languageOf(d).isEmpty)
          DictBrowseDictionary(
            name: d.name,
            displayName: d.effectiveDisplayName,
            language: d.effectiveSourceLanguage,
          ),
    ];
  }

  /// 全部可见的本机词条词典（不分语言）：查词结果里的翻阅桥用（卡片属于哪本就在哪本
  /// 里翻，与页脚选了哪种语言无关）。
  List<DictBrowseDictionary> allVisible() => <DictBrowseDictionary>[
    for (final Dictionary d in _visible())
      DictBrowseDictionary(
        name: d.name,
        displayName: d.effectiveDisplayName,
        language: d.effectiveSourceLanguage,
      ),
  ];

  static String languageLabel(String tag) => tag == allLanguages
      ? t.dict_browse_group_all
      : contentLanguageLabelOf(tag);

  /// 页脚文案：「日语 · 9 本」（[browseable] = 组里可翻阅 / 建索引中的本数）。
  String label(int browseable) => t.dict_browse_group_label(
    language: languageLabel(language),
    count: browseable,
  );
}
