import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_engine.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

/// 翻阅测试用的内存引擎：每本词典一张按 rank 排好的键表，记录 = `<p>键</p>`。
/// 隐藏前缀按引擎同一口径生效（检索 / 窗口 / 定位都跳过），记录查询不受影响。
class FakeDictBrowseEngine implements DictBrowseEngine {
  FakeDictBrowseEngine(
    this.keys, {
    Map<String, HeadwordIndexState>? states,
    this.specials = const <String, List<SpecialKeyGroup>>{},
    this.descriptions = const <String, String>{},
  }) : _states = states ?? const <String, HeadwordIndexState>{};

  /// 词典 → 键表（下标 = rank）。
  final Map<String, List<String>> keys;
  final Map<String, HeadwordIndexState> _states;
  final Map<String, List<SpecialKeyGroup>> specials;
  final Map<String, String> descriptions;

  final List<String> log = <String>[];
  final List<int> cancelled = <int>[];
  final List<Map<String, List<String>>> searchHidden =
      <Map<String, List<String>>>[];

  bool _hidden(String key, List<String> prefixes) =>
      prefixes.any((String p) => p.isNotEmpty && key.startsWith(p));

  @override
  Future<Map<String, HeadwordIndexState>> states(
    List<String> dictionaries,
  ) async => <String, HeadwordIndexState>{
    for (final String d in dictionaries)
      d:
          _states[d] ??
          (keys.containsKey(d)
              ? HeadwordIndexState.ready
              : HeadwordIndexState.unsupported),
  };

  HeadwordRow _row(int rank, String key) => HeadwordRow(
    key: key,
    rank: rank,
    canonicalRank: rank,
    recordCount: 1,
    isAlias: false,
    foldFallback: false,
    viaAlias: null,
  );

  @override
  Future<HeadwordSearchResult> search(
    String query, {
    required List<String> dictionaries,
    required HeadwordMatch match,
    required int rowsPerDictionary,
    required Map<String, List<String>> hiddenKeyPrefixes,
    int? channel,
  }) async {
    log.add('search:$query:${match.name}:${dictionaries.join(",")}');
    searchHidden.add(hiddenKeyPrefixes);
    final List<HeadwordGroup> groups = <HeadwordGroup>[];
    for (final String d in dictionaries) {
      final List<String> table = keys[d] ?? const <String>[];
      final List<String> hidden = hiddenKeyPrefixes[d] ?? const <String>[];
      final List<HeadwordRow> hits = <HeadwordRow>[
        for (int i = 0; i < table.length; i++)
          if (!_hidden(table[i], hidden) &&
              (match == HeadwordMatch.exact
                  ? table[i] == query
                  : table[i].startsWith(query)))
            _row(i, table[i]),
      ];
      if (hits.isEmpty) continue;
      groups.add(
        HeadwordGroup(
          dictionaryName: d,
          total: hits.length,
          totalCapped: false,
          rows: hits.take(rowsPerDictionary).toList(),
        ),
      );
    }
    return HeadwordSearchResult(groups: groups, superseded: false);
  }

  @override
  void cancel(int channel) => cancelled.add(channel);

  @override
  Future<List<HeadwordRow>> window(
    String dictionary,
    int rank, {
    required int before,
    required int after,
    required List<String> hiddenKeyPrefixes,
  }) async {
    final List<String> table = keys[dictionary] ?? const <String>[];
    final List<int> visible = <int>[
      for (int i = 0; i < table.length; i++)
        if (!_hidden(table[i], hiddenKeyPrefixes)) i,
    ];
    final int center = visible.indexWhere((int r) => r >= rank);
    if (center < 0) return const <HeadwordRow>[];
    final int from = (center - before).clamp(0, visible.length);
    final int to = (center + after + 1).clamp(0, visible.length);
    return <HeadwordRow>[
      for (final int r in visible.sublist(from, to)) _row(r, table[r]),
    ];
  }

  @override
  Future<int?> locate(
    String dictionary,
    String key, {
    required List<String> hiddenKeyPrefixes,
  }) async {
    final int i = (keys[dictionary] ?? const <String>[]).indexOf(key);
    return i < 0 ? null : i;
  }

  @override
  Future<List<HeadwordSection>> sections(
    String dictionary, {
    required List<String> hiddenKeyPrefixes,
  }) async {
    final List<String> table = keys[dictionary] ?? const <String>[];
    return <HeadwordSection>[
      if (table.isNotEmpty)
        HeadwordSection(bucket: 'あ', startRank: 0, count: table.length),
    ];
  }

  @override
  Future<List<SpecialKeyGroup>> specialKeys(
    String dictionary, {
    required List<String> hiddenKeyPrefixes,
  }) async => specials[dictionary] ?? const <SpecialKeyGroup>[];

  @override
  Future<List<String>> records(String dictionary, String key) async {
    log.add('records:$dictionary:$key');
    final bool special = (specials[dictionary] ?? const <SpecialKeyGroup>[])
        .any((SpecialKeyGroup g) => g.pages.any((p) => p.key == key));
    if (special) return <String>['<p>$key</p>'];
    return (keys[dictionary] ?? const <String>[]).contains(key)
        ? <String>['<p>$key</p>']
        : const <String>[];
  }

  @override
  Future<String?> description(String dictionary) async =>
      descriptions[dictionary];
}
