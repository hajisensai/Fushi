/// Anki 卡组新卡按词频重排——**纯函数层**（无 I/O、无引擎依赖，可直接单测）。
///
/// 数据流：卡组新卡 → 每张卡所属 note 的表达式 / 读音 / 词频字段 → rank →
/// 稳定排序 → 连续位置。I/O（取卡、查引擎、快照、写回）在
/// `anki_deck_reposition_runner.dart`。
library;

import 'package:fushi_compute/fushi_compute.dart' show katakanaToHiragana;
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

/// 查引擎：一个表达式 → 引擎返回的全部词条（各自带全部已装载词典的词频）。
/// 只读词条的 reading 与 frequencies，所以生产实现是只取词频的
/// `FushiDicts.queryFrequencies`（一条引擎命令取整批，不解压释义）；测试注入假表。
typedef AnkiFrequencyLookup = List<FushiTermResult> Function(String expression);

/// 重排的词频取值选项。
class AnkiRepositionRankOptions {
  const AnkiRepositionRankOptions({
    this.source = AnkiRepositionSource.dictionaries,
    this.dictionaries = const <String>{},
    this.aggregate = FrequencyAggregate.harmonic,
    this.rareFirst = false,
  });

  factory AnkiRepositionRankOptions.fromSettings(AnkiSettings settings) =>
      AnkiRepositionRankOptions(
        source: settings.repositionSource,
        dictionaries: settings.repositionDictionaries.toSet(),
        aggregate: FrequencyAggregate.fromName(settings.repositionAggregate),
        rareFirst: settings.repositionRareFirst,
      );

  final AnkiRepositionSource source;

  /// 勾选的词频词典名；**空 = 引擎里全部**。
  final Set<String> dictionaries;
  final FrequencyAggregate aggregate;

  /// 罕见词优先（默认常见词优先）。
  final bool rareFirst;

  AnkiRepositionRankOptions copyWith({
    AnkiRepositionSource? source,
    Set<String>? dictionaries,
    FrequencyAggregate? aggregate,
    bool? rareFirst,
  }) => AnkiRepositionRankOptions(
    source: source ?? this.source,
    dictionaries: dictionaries ?? this.dictionaries,
    aggregate: aggregate ?? this.aggregate,
    rareFirst: rareFirst ?? this.rareFirst,
  );

  bool acceptsDictionary(String dictName) =>
      dictionaries.isEmpty || dictionaries.contains(dictName);
}

/// 一个笔记类型里三种角色各落在哪个字段（找不到为 null）。
class AnkiNoteFieldRoles {
  const AnkiNoteFieldRoles({this.expression, this.reading, this.rank});

  final String? expression;
  final String? reading;

  /// 映射为 `{frequency-harmonic-rank}` 的字段（Lapis 的 FreqSort）。
  final String? rank;
}

const String _kExpressionToken = '{expression}';
const String _kReadingToken = '{reading}';
const String _kRankToken = '{frequency-harmonic-rank}';

/// 解析 [modelName] 这个笔记类型里各角色对应的字段名。
///
/// 优先级：当前制卡笔记类型的用户映射（[AnkiSettings.fieldMappings]）→ Lapis
/// 出厂映射（字段名对得上就用）→ 常见字段名 → 第一个字段当表达式。
/// 卡组里往往混着别的笔记类型（Yomitan 制的、手写的），逐级兜底是为了尽量
/// 多给出表达式而不是整批判「无词频」。
AnkiNoteFieldRoles resolveNoteFieldRoles({
  required String modelName,
  required Iterable<String> fieldNames,
  required AnkiSettings settings,
}) {
  final List<String> names = fieldNames.toList();
  if (names.isEmpty) return const AnkiNoteFieldRoles();
  final Set<String> nameSet = names.toSet();

  String? byToken(Map<String, String> mappings, String token) {
    for (final MapEntry<String, String> e in mappings.entries) {
      if (nameSet.contains(e.key) && e.value.contains(token)) return e.key;
    }
    return null;
  }

  String? expression;
  String? reading;
  String? rank;
  if (modelName.isNotEmpty && modelName == settings.selectedNoteTypeName) {
    expression = byToken(settings.fieldMappings, _kExpressionToken);
    reading = byToken(settings.fieldMappings, _kReadingToken);
    rank = byToken(settings.fieldMappings, _kRankToken);
  }
  expression ??= byToken(LapisNoteType.defaultFieldMappings, _kExpressionToken);
  reading ??= byToken(LapisNoteType.defaultFieldMappings, _kReadingToken);
  rank ??= byToken(LapisNoteType.defaultFieldMappings, _kRankToken);

  String? firstNamed(List<String> candidates) {
    for (final String c in candidates) {
      for (final String n in names) {
        if (n.toLowerCase() == c) return n;
      }
    }
    return null;
  }

  expression ??=
      firstNamed(const <String>[
        'expression',
        'word',
        'term',
        'vocab',
        'vocabulary',
        'front',
        'target word',
      ]) ??
      names.first;
  reading ??= firstNamed(const <String>[
    'reading',
    'expressionreading',
    'kana',
  ]);
  rank ??= firstNamed(const <String>['freqsort', 'frequencysort', 'freq']);
  return AnkiNoteFieldRoles(
    expression: expression,
    reading: reading,
    rank: rank,
  );
}

/// 把 Anki 字段 HTML 折成纯文本：去 ruby 注音（`<rt>` 内容整段丢）、去标签、
/// 解实体、折叠空白。
String ankiFieldPlainText(String html) {
  String s = html.replaceAll(RegExp(r'<rt>.*?</rt>', dotAll: true), '');
  s = s.replaceAll(RegExp(r'<rp>.*?</rp>', dotAll: true), '');
  s = s.replaceAll(RegExp(r'<[^>]+>'), '');
  s = s
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&');
  return s.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// 片假名折成平假名，供读音比对。
String _foldKana(String s) =>
    String.fromCharCodes(s.runes.map<int>((int cp) => katakanaToHiragana(cp)));

/// 从 `{frequency-harmonic-rank}` 字段值里取正整数 rank（前导数字）。
int? parseFieldRank(String raw) {
  final String text = ankiFieldPlainText(raw);
  return frequencyRankOf(0, text);
}

/// 按词典查一张卡的复合 rank。
///
/// [reading] 非空且有读音相同的词条时只看那些词条（同形异读各有各的词频），
/// 否则看全部命中。每本勾选词典在这些词条里取最小值，再按 [options.aggregate]
/// 复合；一本都没值返回 null。
int? dictionaryRankFor({
  required String expression,
  required String reading,
  required AnkiRepositionRankOptions options,
  required AnkiFrequencyLookup lookup,
}) {
  if (expression.isEmpty) return null;
  List<FushiTermResult> results = lookup(expression);
  if (results.isEmpty) return null;
  if (reading.isNotEmpty) {
    final String want = _foldKana(reading);
    final List<FushiTermResult> sameReading = <FushiTermResult>[
      for (final FushiTermResult r in results)
        if (_foldKana(r.reading) == want) r,
    ];
    if (sameReading.isNotEmpty) results = sameReading;
  }
  final Map<String, int> perDict = <String, int>{};
  for (final FushiTermResult r in results) {
    for (final FushiFrequencyEntry f in r.frequencies) {
      if (!options.acceptsDictionary(f.dictName)) continue;
      final int? rank = dictionaryFrequencyRank(f.frequencies);
      if (rank == null) continue;
      final int? prev = perDict[f.dictName];
      if (prev == null || rank < prev) perDict[f.dictName] = rank;
    }
  }
  return aggregateFrequencyRanks(perDict.values.toList(), options.aggregate);
}

/// 一张待排的卡：原始信息 + 算出来的 rank + 给预览看的表达式。
class AnkiRepositionCard {
  const AnkiRepositionCard({
    required this.card,
    required this.expression,
    required this.rank,
  });

  final AnkiCardInfo card;
  final String expression;

  /// null = 无词频（排到末尾，保持原相对顺序）。
  final int? rank;
}

/// 一次重排的计划：排好序的卡 + 要写回的位置。
class AnkiRepositionPlan {
  const AnkiRepositionPlan({
    required this.deckName,
    required this.ordered,
    required this.updates,
    required this.previous,
    this.writableCardIds,
  });

  final String deckName;
  final List<AnkiRepositionCard> ordered;

  /// 允许写的卡；null = 牌组里任何新卡都可以写（手动重排：用户看过预览、点了确认）。
  ///
  /// 非 null 时不在集合里的卡**永远不写**，哪怕算出来的位置变了。自动重排只给
  /// 「本机这一批刚制的卡」开写权限（反馈 aA3fKlAm45）：改写一张卡的位置会刷新它的
  /// 修改时间，而 Anki 同步按修改时间裁决卡片冲突——已有新卡可能已在另一台设备上
  /// 学过、只是还没同步过来，本机把它当新卡改位置，同步后另一台设备上的学习进度就被
  /// 本机这份旧状态覆盖。刚制的卡只存在于本机，改它不会和任何设备冲突。
  final Set<int>? writableCardIds;

  /// 新位置（与 [ordered] 同序）。
  final List<AnkiCardDueUpdate> updates;

  /// 写回前的旧位置（撤销用）。
  final List<AnkiCardDueUpdate> previous;

  int get total => ordered.length;
  int get ranked =>
      ordered.where((AnkiRepositionCard c) => c.rank != null).length;
  int get unranked => total - ranked;

  /// 第 [i] 张卡要不要写：位置变了，或者它的旧位置根本没落过库
  /// （[AnkiCardInfo.hasStoredPosition] 为 false，旧值只是临时编号）。
  /// 不在 [writableCardIds] 里的卡一律不写。
  bool needsWrite(int i) {
    final Set<int>? writable = writableCardIds;
    if (writable != null && !writable.contains(updates[i].cardId)) {
      return false;
    }
    return updates[i].due != previous[i].due ||
        !ordered[i].card.hasStoredPosition;
  }

  /// 要写的卡数（0 = 没必要写）。写回只发这些卡，不重发没动的。
  int get changed {
    int n = 0;
    for (int i = 0; i < updates.length; i++) {
      if (needsWrite(i)) n++;
    }
    return n;
  }
}

/// 给已按目标顺序排好的卡分配位置（与入参同序、严格递增）。生产实现是
/// `BaseAnkiRepository.assignNewCardPositions`（后端决定连续编号还是稀疏最少移动）。
typedef AnkiPositionAssigner = List<int> Function(List<AnkiCardInfo> ordered);

/// 给 [cards] 排位置（纯函数）。
///
/// 排序键：有 rank 的在前（rank 升序；[rareFirst] 时降序）→ 同 note 的多张卡
/// 相邻（按 note 首次出现顺序）→ 同 note 内按模板序号。无 rank 的整体排末尾，
/// 保持传入的相对顺序。位置默认从 [startPosition] 起连续编号；给了
/// [assignPositions] 就由它按排好的顺序分配（必须与入参同序、严格递增）。
///
/// 稳定：同 rank 的 note 按传入顺序（调用方按旧 `due` 升序传入，于是同频词
/// 保持用户原有次序，重排不会无谓打乱）。
AnkiRepositionPlan planCardPositions(
  String deckName,
  List<AnkiRepositionCard> cards, {
  bool rareFirst = false,
  int startPosition = 1,
  AnkiPositionAssigner? assignPositions,
}) {
  final List<AnkiRepositionCard> ordered = _orderByRank(cards, rareFirst);
  final List<int>? assigned = assignPositions?.call(<AnkiCardInfo>[
    for (final AnkiRepositionCard c in ordered) c.card,
  ]);
  if (assigned != null && assigned.length != ordered.length) {
    throw StateError(
      'assignPositions returned ${assigned.length} positions '
      'for ${ordered.length} cards',
    );
  }
  final List<AnkiCardDueUpdate> updates = <AnkiCardDueUpdate>[];
  final List<AnkiCardDueUpdate> previous = <AnkiCardDueUpdate>[];
  for (int i = 0; i < ordered.length; i++) {
    final AnkiCardInfo card = ordered[i].card;
    updates.add(
      AnkiCardDueUpdate(
        cardId: card.cardId,
        due: assigned?[i] ?? startPosition + i,
      ),
    );
    previous.add(AnkiCardDueUpdate(cardId: card.cardId, due: card.due));
  }
  return AnkiRepositionPlan(
    deckName: deckName,
    ordered: ordered,
    updates: updates,
    previous: previous,
  );
}

/// 只给 [freshNoteIds] 的卡（本机这一批刚制的卡）在现有新卡队列里找位置，其余卡
/// 一张都不动（纯函数；自动重排用，见 [AnkiRepositionPlan.writableCardIds]）。
///
/// 排序与 [planCardPositions] 完全一样（整组按词频排出目标顺序），区别只在位置：
/// 不在 [freshNoteIds] 里的卡是**锚点**，位置原样保留；每一段夹在两个锚点之间的新制卡
/// 落在这两个锚点的现有位置之间：
/// * 现有位置已经在区间里、且段内严格递增 → 不动（例如词频最低、本来就排在末尾的卡）；
/// * 区间里放得下 → 均匀落在开区间里；
/// * 放不下（锚点位置连续，如 Anki「重新定位」后的 1..N）→ 与相邻锚点**同位**。Anki
///   对同位新卡的先后不作保证，所以这时新卡排在应在位置的前后一位以内——为了不改写
///   任何已有卡（那会刷新它的修改时间、在同步里覆盖别的设备的学习进度），这一位误差
///   是有意接受的代价；
/// * 前后锚点的现有位置互相矛盾（已有卡本身不是按词频排的）→ 与前一个锚点同位。
///
/// 第一个锚点之前的段以 0 为下界，位置始终 ≥ 1。没有任何锚点（牌组里只有新制卡）时
/// 新制卡在它们自己现有的那批位置里按目标顺序重新分配。
AnkiRepositionPlan planFreshCardInsertions(
  String deckName,
  List<AnkiRepositionCard> cards, {
  required Set<int> freshNoteIds,
  bool rareFirst = false,
}) {
  final List<AnkiRepositionCard> ordered = _orderByRank(cards, rareFirst);
  final int n = ordered.length;
  final List<int> positions = <int>[
    for (final AnkiRepositionCard c in ordered) c.card.due,
  ];
  bool isFresh(int i) => freshNoteIds.contains(ordered[i].card.noteId);

  final bool hasAnchor = ordered.any(
    (AnkiRepositionCard c) => !freshNoteIds.contains(c.card.noteId),
  );
  if (!hasAnchor) {
    final List<int> own = List<int>.of(positions)..sort();
    for (int i = 0; i < n; i++) {
      positions[i] = own[i];
    }
  } else {
    int i = 0;
    int? prevDue;
    while (i < n) {
      if (!isFresh(i)) {
        prevDue = ordered[i].card.due;
        i++;
        continue;
      }
      final int start = i;
      while (i < n && isFresh(i)) {
        i++;
      }
      final int? nextDue = i < n ? ordered[i].card.due : null;
      final List<int> run = _placeFreshRun(
        current: <int>[for (int j = start; j < i; j++) ordered[j].card.due],
        prevDue: prevDue,
        nextDue: nextDue,
      );
      for (int j = 0; j < run.length; j++) {
        positions[start + j] = run[j];
      }
    }
  }

  final Set<int> writable = <int>{
    for (int i = 0; i < n; i++)
      if (isFresh(i)) ordered[i].card.cardId,
  };
  return AnkiRepositionPlan(
    deckName: deckName,
    ordered: ordered,
    updates: <AnkiCardDueUpdate>[
      for (int i = 0; i < n; i++)
        AnkiCardDueUpdate(cardId: ordered[i].card.cardId, due: positions[i]),
    ],
    previous: <AnkiCardDueUpdate>[
      for (final AnkiRepositionCard c in ordered)
        AnkiCardDueUpdate(cardId: c.card.cardId, due: c.card.due),
    ],
    writableCardIds: writable,
  );
}

/// 一段连续的新制卡（目标顺序）落在前锚点 [prevDue] 与后锚点 [nextDue] 之间的位置
/// （null = 那一侧没有锚点）。规则见 [planFreshCardInsertions]。
List<int> _placeFreshRun({
  required List<int> current,
  required int? prevDue,
  required int? nextDue,
}) {
  final int m = current.length;
  // 现有位置已经在区间里且严格递增：不动。
  bool alreadyFits = true;
  for (int j = 0; j < m; j++) {
    final int due = current[j];
    if ((prevDue != null && due <= prevDue) ||
        (nextDue != null && due >= nextDue) ||
        (due < 1) ||
        (j > 0 && due <= current[j - 1])) {
      alreadyFits = false;
      break;
    }
  }
  if (alreadyFits) return List<int>.of(current);

  if (nextDue == null) {
    // 最后一个锚点之后：依次追加（负数锚点视作 0 下界，确保新位置始终 ≥ 1）。
    final int base = prevDue! < 0 ? 0 : prevDue;
    return <int>[for (int j = 0; j < m; j++) base + 1 + j];
  }
  final int lower = prevDue == null || prevDue < 0 ? 0 : prevDue;
  if (lower >= nextDue) {
    // 锚点本身次序矛盾：跟在前一个锚点后面（同位）。
    final int at = prevDue ?? nextDue;
    return List<int>.filled(m, at < 1 ? 1 : at);
  }
  final int room = nextDue - lower;
  if (room > m) {
    // 开区间 (lower, nextDue) 里放得下 m 张：均匀、严格递增。
    return <int>[
      for (int j = 0; j < m; j++) lower + ((j + 1) * room) ~/ (m + 1),
    ];
  }
  // 放不下：能往前错开的错开，其余与后锚点同位（不改写任何已有卡）。
  return <int>[
    for (int j = 0; j < m; j++)
      (lower + 1 + j) < nextDue ? lower + 1 + j : nextDue,
  ];
}

/// 目标出卡顺序：有 rank 的在前（rank 升序；[rareFirst] 时降序）→ 同 note 的多张卡
/// 相邻（按 note 首次出现顺序）→ 同 note 内按模板序号。无 rank 的整体排末尾，保持
/// 传入的相对顺序。
List<AnkiRepositionCard> _orderByRank(
  List<AnkiRepositionCard> cards,
  bool rareFirst,
) {
  final Map<int, int> noteOrder = <int, int>{};
  for (final AnkiRepositionCard c in cards) {
    noteOrder.putIfAbsent(c.card.noteId, () => noteOrder.length);
  }
  final List<AnkiRepositionCard> ordered = List<AnkiRepositionCard>.of(cards);
  // Dart 的 List.sort 不保证稳定；(rank, note 首现序, ord) 是完整键，没有
  // 两张卡比出 0，于是结果与稳定排序等价。
  ordered.sort((AnkiRepositionCard a, AnkiRepositionCard b) {
    final int primary = _compareRank(a.rank, b.rank, rareFirst);
    if (primary != 0) return primary;
    final int byNote = noteOrder[a.card.noteId]!.compareTo(
      noteOrder[b.card.noteId]!,
    );
    if (byNote != 0) return byNote;
    return a.card.ord.compareTo(b.card.ord);
  });
  return ordered;
}

int _compareRank(int? a, int? b, bool rareFirst) {
  if (a == null && b == null) return 0;
  if (a == null) return 1;
  if (b == null) return -1;
  return rareFirst ? b.compareTo(a) : a.compareTo(b);
}
