import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/utils/components/content_language_picker.dart';

/// 翻阅的词典分类（物書堂式的顶部分类条）：查词此刻可见的词典（与 `DictionarySelection`
/// 同源的可见性 + 顺序）按 [categoryOf] 归到「日语 / 英语・日语 / 汉字 / 语法 …」，不建分组
/// 实体、不落偏好。只列有词典的分类；默认是第一本可见词典所在的那一类。
///
/// 词典是否可翻阅由引擎的 `headwordStates` 判：不能按 `formatKey` 认 MDX——本机导入
/// （MDX / DSL / Yomitan 一律走 native 导入器）都以 `formatKey: 'yomichan'` 落库。引擎对
/// Yomitan 词典、没有词条记录的词典回 `unsupported`，[resolve] 把这些名字排除。
class DictBrowseGroups {
  DictBrowseGroups({required this.dictionaries, required this.selection});

  /// 此刻查词生效的那份词典（`AppModel.lookupViewDictionaries`）。
  final List<Dictionary> Function() dictionaries;

  /// 此刻查词的可见性与顺序（`AppModel.lookupSelection`）。
  final DictionarySelection Function() selection;

  /// 用户选的分类；null = 跟默认。本次运行内记住。
  String? chosenCategory;

  static const String all = 'all';
  static const String other = 'other';

  /// 语言类的分类 id 前缀：`lang:ja`、`lang:en-ja`（两种语言按字母序，不分方向）。
  static const String _languagePrefix = 'lang:';

  /// 专门辞书按书名认：元数据里没有这一项。命中不止一类的（合订本）按语言归。
  static final Map<String, RegExp> _kinds = <String, RegExp>{
    'kanji': RegExp('漢和|漢字|汉字|字典|漢検|字源|漢語林|漢辞海'),
    'classical': RegExp('古語|古语'),
    'pronunciation': RegExp(
      r'アクセント|発音|发音|\bpitch\b|pronunciation',
      caseSensitive: false,
    ),
    'grammar': RegExp(r'文法|文型|语法|\bgrammar\b|\busage\b', caseSensitive: false),
    'thesaurus': RegExp(
      r'類語|類義|类义|シソーラス|コロケーション|連語|thesaurus|collocation',
      caseSensitive: false,
    ),
    'idioms': RegExp(
      r'ことわざ|慣用句|四字熟語|成句|\bidioms?\b|phrasal verb',
      caseSensitive: false,
    ),
  };

  /// 没有语言元数据时按书名认语言，先到先得。
  static final List<(RegExp, List<String>)>
  _titleLanguages = <(RegExp, List<String>)>[
    (RegExp('英和|和英'), <String>['en', 'ja']),
    (RegExp('日中|中日|日汉|汉日|日漢|漢日'), <String>['ja', 'zh']),
    (RegExp('日韓|韓日|日韩|韩日|朝鮮語|韓国語'), <String>['ja', 'ko']),
    (RegExp('英汉|汉英|英漢|漢英|英中|中英'), <String>['en', 'zh']),
    (RegExp('英英'), <String>['en']),
    (RegExp('漢語|汉语|现代中文|現代中文'), <String>['zh']),
    (RegExp('[\u3041-\u30ff]|国語|日本|日语|辞林|辞苑|辞泉|辞典|事典|明解'), <String>['ja']),
    (
      RegExp(
        r'\benglish\b|\boxford\b|\blongman\b|\bcambridge\b|webster|\bcollins\b',
        caseSensitive: false,
      ),
      <String>['en'],
    ),
  ];

  static String categoryOf(Dictionary d) {
    final String title = '${d.name}\n${d.effectiveDisplayName}';
    final List<String> kinds = <String>[
      for (final MapEntry<String, RegExp> k in _kinds.entries)
        if (k.value.hasMatch(title)) k.key,
    ];
    if (kinds.length == 1) return kinds.single;
    final Set<String> languages = <String>{
      ?_primarySubtag(d.effectiveSourceLanguage),
      ?_primarySubtag(d.effectiveTargetLanguage),
    };
    if (d.effectiveSourceLanguage == null) {
      for (final (RegExp pattern, List<String> langs) in _titleLanguages) {
        if (pattern.hasMatch(title)) {
          languages.addAll(langs);
          break;
        }
      }
    }
    if (languages.isEmpty) return other;
    return '$_languagePrefix${(languages.toList()..sort()).join('-')}';
  }

  static String? _primarySubtag(String? tag) {
    final String primary = (tag ?? '').split(RegExp('[-_]')).first;
    return primary.isEmpty ? null : primary.toLowerCase();
  }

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

  /// 此刻有词典的分类：「全部」在最前，其余按各自第一本词典的顺序，「其他」垫底。只有一类
  /// 时就那一类。
  List<String> categories() {
    final Set<String> found = <String>{
      for (final Dictionary d in _visible()) categoryOf(d),
    };
    if (found.length <= 1) return found.toList();
    final bool hasOther = found.remove(other);
    return <String>[all, ...found, if (hasOther) other];
  }

  /// 生效的分类：用户选的（仍有词典时），否则第一本可见词典的那一类。
  String get category {
    final String? chosen = chosenCategory;
    if (chosen != null && categories().contains(chosen)) return chosen;
    final List<Dictionary> visible = _visible();
    return visible.isEmpty ? all : categoryOf(visible.first);
  }

  List<DictBrowseDictionary> group() {
    final String current = category;
    return <DictBrowseDictionary>[
      for (final Dictionary d in _visible())
        if (current == all || categoryOf(d) == current) _entryOf(d),
    ];
  }

  /// [dictionary] 所在的分类；不可见时为 null。
  String? categoryOfName(String dictionary) {
    for (final Dictionary d in _visible(includeUnsupported: true)) {
      if (d.name == dictionary) return categoryOf(d);
    }
    return null;
  }

  /// 全部可见的本机词条词典（不分类）：查词结果里的翻阅桥用（卡片属于哪本就在哪本里翻，
  /// 与选了哪个分类无关）。
  List<DictBrowseDictionary> allVisible() => <DictBrowseDictionary>[
    for (final Dictionary d in _visible()) _entryOf(d),
  ];

  static DictBrowseDictionary _entryOf(Dictionary d) => DictBrowseDictionary(
    name: d.name,
    displayName: d.effectiveDisplayName,
    language: d.effectiveSourceLanguage,
  );

  static String labelOf(String category) => switch (category) {
    all => t.dict_browse_category_all,
    'kanji' => t.dict_browse_category_kanji,
    'classical' => t.dict_browse_category_classical,
    'grammar' => t.dict_browse_category_grammar,
    'pronunciation' => t.dict_browse_category_pronunciation,
    'thesaurus' => t.dict_browse_category_thesaurus,
    'idioms' => t.dict_browse_category_idioms,
    _ when category.startsWith(_languagePrefix) => _languagesLabel(
      category.substring(_languagePrefix.length).split('-'),
    ),
    _ => t.dict_browse_category_other,
  };

  static String _languagesLabel(List<String> languages) => languages.length < 2
      ? contentLanguageLabelOf(languages.first)
      : t.dict_browse_category_pair(
          first: contentLanguageLabelOf(languages[0]),
          second: contentLanguageLabelOf(languages[1]),
        );
}
