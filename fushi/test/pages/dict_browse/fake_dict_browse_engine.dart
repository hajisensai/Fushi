import 'dart:async';

import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_engine.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

/// 翻阅测试用的内存引擎：每本词典一张按 rank 排好的键表，记录 = `<p>键</p>`。
/// 隐藏前缀按引擎同一口径生效（检索 / 窗口 / 定位都跳过），记录查询不受影响。
///
/// 时序与出错可注入（审查要求的测试缺口）：
/// - [hold]：某个调用（id 见 [_id] 各处，如 `search:きく`、`records:D:きく`）挂起到测试
///   [release] 为止——用来造延迟与乱序返回；
/// - 检索按通道领票（同真引擎）：同一通道后发的检索、或 [cancel] 之后，先发的那次返回
///   `superseded`；
/// - [fail]：返回 true 的调用 id 抛 [StateError]。
class FakeDictBrowseEngine implements DictBrowseEngine {
  FakeDictBrowseEngine(
    this.keys, {
    Map<String, HeadwordIndexState>? states,
    this.specials = const <String, List<SpecialKeyGroup>>{},
    this.descriptions = const <String, String>{},
    this.html = const <String, String>{},
  }) : stateOverrides = <String, HeadwordIndexState>{...?states};

  /// 词典 → 键表（下标 = rank）。可变：测试里删词典 / 加词典。
  final Map<String, List<String>> keys;

  /// 覆盖某本的状态（没写的：有键表 = ready，否则 unsupported）。可变。
  final Map<String, HeadwordIndexState> stateOverrides;
  final Map<String, List<SpecialKeyGroup>> specials;
  final Map<String, String> descriptions;

  /// 键 → 正文（没写的按键表给一句占位）。
  final Map<String, String> html;

  final List<String> log = <String>[];
  final List<int> cancelled = <int>[];
  final List<Map<String, List<String>>> searchHidden =
      <Map<String, List<String>>>[];

  /// 返回 true 的调用抛错。
  bool Function(String id)? fail;

  final Map<String, Completer<void>> _holds = <String, Completer<void>>{};
  final Map<int, int> _channelTickets = <int, int>{};

  /// 让 [id] 的下一次（及之后的）调用挂起，直到 [release]。
  void hold(String id) => _holds[id] = Completer<void>();

  /// 放行 [id]（之后同 id 的调用不再挂起）。
  void release(String id) => _holds.remove(id)?.complete();

  Future<void> _enter(String id, {bool record = true}) async {
    if (record) log.add(id);
    final Completer<void>? gate = _holds[id];
    if (gate != null) await gate.future;
    if (fail?.call(id) ?? false) throw StateError('fake engine failure: $id');
  }

  bool _hidden(String key, List<String> prefixes) =>
      prefixes.any((String p) => p.isNotEmpty && key.startsWith(p));

  /// [states] 被调了几次（会话一次重读只该问一次引擎）。
  int statesCalls = 0;

  @override
  Future<Map<String, HeadwordIndexState>> states(
    List<String> dictionaries,
  ) async {
    statesCalls++;
    await _enter('states');
    return <String, HeadwordIndexState>{
      for (final String d in dictionaries)
        d:
            stateOverrides[d] ??
            (keys.containsKey(d)
                ? HeadwordIndexState.ready
                : HeadwordIndexState.unsupported),
    };
  }

  /// 词典 → 声明的特征（没写的 = 只有词头、横排）。
  final Map<String, HeadwordTraits> traitsBy = <String, HeadwordTraits>{};

  /// 词典 → 某一栏的行：（短语 / 例句, 所属词头, 锚点）。
  final Map<String, Map<HeadwordScope, List<(String, String, String?)>>>
  scopeRows = <String, Map<HeadwordScope, List<(String, String, String?)>>>{};

  @override
  Future<Map<String, HeadwordTraits>> traits(List<String> dictionaries) async {
    await _enter('traits', record: false);
    return <String, HeadwordTraits>{
      for (final String d in dictionaries)
        d: traitsBy[d] ?? HeadwordTraits.none,
    };
  }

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
    HeadwordScope scope = HeadwordScope.headword,
    required HeadwordMatch match,
    required int rowsPerDictionary,
    required Map<String, List<String>> hiddenKeyPrefixes,
    int? channel,
  }) async {
    final int? ticket = channel == null
        ? null
        : (_channelTickets[channel] = (_channelTickets[channel] ?? 0) + 1);
    searchHidden.add(hiddenKeyPrefixes);
    log.add(
      'search:$query:${match.name}:${dictionaries.join(",")}'
      '${scope == HeadwordScope.headword ? '' : ':${scope.name}'}',
    );
    await _enter('search:$query', record: false);
    if (channel != null && _channelTickets[channel] != ticket) {
      return const HeadwordSearchResult(
        groups: <HeadwordGroup>[],
        superseded: true,
      );
    }
    final List<HeadwordGroup> groups = <HeadwordGroup>[];
    for (final String d in dictionaries) {
      final List<String> table = keys[d] ?? const <String>[];
      final List<String> hidden = hiddenKeyPrefixes[d] ?? const <String>[];
      final List<HeadwordRow> hits = scope != HeadwordScope.headword
          ? <HeadwordRow>[
              for (final (String text, String key, String? anchor)
                  in scopeRows[d]?[scope] ??
                      const <(String, String, String?)>[])
                if (text.contains(query))
                  HeadwordRow(
                    key: key,
                    rank: table.indexOf(key),
                    canonicalRank: table.indexOf(key),
                    recordCount: 1,
                    isAlias: false,
                    foldFallback: false,
                    viaAlias: null,
                    text: text,
                    anchor: anchor,
                  ),
            ]
          : <HeadwordRow>[
              for (int i = 0; i < table.length; i++)
                if (!_hidden(table[i], hidden) &&
                    switch (match) {
                      HeadwordMatch.exact => table[i] == query,
                      HeadwordMatch.suffix => table[i].endsWith(query),
                      HeadwordMatch.contains => table[i].contains(query),
                      HeadwordMatch.prefix ||
                      HeadwordMatch.pattern => table[i].startsWith(query),
                    })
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
  void cancel(int channel) {
    cancelled.add(channel);
    _channelTickets[channel] = (_channelTickets[channel] ?? 0) + 1;
  }

  @override
  Future<List<HeadwordRow>> window(
    String dictionary,
    int rank, {
    required int before,
    required int after,
    required List<String> hiddenKeyPrefixes,
  }) async {
    await _enter('window:$dictionary');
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
    await _enter('locate:$dictionary:$key');
    final int i = (keys[dictionary] ?? const <String>[]).indexOf(key);
    return i < 0 ? null : i;
  }

  /// 指定某本词典的首字分段；没指定就整本一桶。
  final Map<String, List<HeadwordSection>> sectionsOf =
      <String, List<HeadwordSection>>{};

  @override
  Future<List<HeadwordSection>> sections(
    String dictionary, {
    required List<String> hiddenKeyPrefixes,
  }) async {
    await _enter('sections:$dictionary');
    final List<String> table = keys[dictionary] ?? const <String>[];
    final List<HeadwordSection>? fixed = sectionsOf[dictionary];
    if (fixed != null) return fixed;
    return <HeadwordSection>[
      if (table.isNotEmpty)
        HeadwordSection(bucket: 'あ', startRank: 0, count: table.length),
    ];
  }

  @override
  Future<List<SpecialKeyGroup>> specialKeys(
    String dictionary, {
    required List<String> hiddenKeyPrefixes,
  }) async {
    await _enter('specialKeys:$dictionary');
    return specials[dictionary] ?? const <SpecialKeyGroup>[];
  }

  @override
  Future<List<String>> records(String dictionary, String key) async {
    log.add('records:$dictionary:$key');
    final Completer<void>? gate = _holds['records:$dictionary:$key'];
    if (gate != null) await gate.future;
    if (fail?.call('records:$dictionary:$key') ?? false) {
      throw StateError('fake engine failure: records:$dictionary:$key');
    }
    if (html[key] case final String body) return <String>[body];
    final bool special = (specials[dictionary] ?? const <SpecialKeyGroup>[])
        .any((SpecialKeyGroup g) => g.pages.any((p) => p.key == key));
    if (special) return <String>['<p>$key</p>'];
    return (keys[dictionary] ?? const <String>[]).contains(key)
        ? <String>['<p>$key</p>']
        : const <String>[];
  }

  @override
  Future<String?> description(String dictionary) async {
    await _enter('description:$dictionary');
    return descriptions[dictionary];
  }
}
