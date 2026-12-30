// 交给外部 AI 判断的项（`aiPending`）：攒在哪里、怎么一页页给出去、什么时候算答完
// （`docs/specs/2026-12-30-ai-agent-route-choice-design.md` §5）。
//
// 一次调用一份 [AiPendingLog]，条数与字节都有上限。结果里只带第一页，其余按 id 用
// `ai.pending.list` 续读；同一段提示词只存一份、每页只给一份。写回成功（[aiPendingAnswered]，
// 由路由的唯一入口调）的项随即移除；写不写都判断完了的由外部 AI 用 `ai.pending.done` 说一声。
// 只在内存里：重启后没答完的由各流程自己的进度重新交出来。
part of 'op_ai_route.dart';

/// 结果里交给外部 AI 判断的项（第一页）。
const String kAiPendingKey = 'aiPending';

/// 与 [kAiPendingKey] 并列：总数、怎么续读、提示词。
const String kAiPendingInfoKey = 'aiPendingInfo';

/// 一次跑成了的写操作，判断它答掉了哪几项用：参数是请求，真正写下了什么只看 [result]。
final class AiWriteBack {
  const AiWriteBack({
    required this.op,
    required this.args,
    this.result = const <String, Object?>{},
  });

  final String op;
  final Map<String, Object?> args;

  /// 操作的结果；不是 JSON 对象的为空。
  final Map<String, Object?> result;

  List<Map<String, Object?>> rows(String key) => <Map<String, Object?>>[
    if (result[key] case final List<Object?> list)
      for (final Object? row in list)
        if (row is Map) row.cast<String, Object?>(),
  ];

  Iterable<String> refs(Object? list) => <String>[
    if (list is List)
      for (final Object? ref in list) '$ref',
  ];
}

/// 一次写回答掉了 [AiPendingItem.keys] 里的哪几项。批量操作逐条跳过时照样是一次成功，
/// 所以要看 [AiWriteBack.result] 里真正生效的条目，不能只看参数。
typedef AiAnsweredBy = Iterable<String> Function(AiWriteBack write);

/// 一项待判断的事怎么了结的。
enum AiSettlement {
  /// 写回了。
  written,

  /// 外部 AI 判断完了、不用写（`ai.pending.done`）：等同「AI 没认出来 / 保持原样」。
  kept,

  /// 撤销了一次 [kept]。
  reopened,
}

/// [keys] 了结时，提问的流程把结论落成与自己问 AI 得到同样结论时一样的状态。
///
/// [AiSettlement.reopened] 收不回去（那个结论已经被用掉）时返回 false；其余返回 true。
typedef AiSettle = FutureOr<bool> Function(Set<String> keys, AiSettlement how);

final Object _settleZoneKey = Object();

/// [body] 里交给外部 AI 的每一问，了结时都告诉 [settle]。可以套着用，由里到外依次调。
T withAiSettle<T>(AiSettle settle, T Function() body) => runZoned<T>(
  body,
  zoneValues: <Object, Object?>{
    _settleZoneKey: <AiSettle>[settle, ..._currentSettles()],
  },
);

List<AiSettle> _currentSettles() => switch (Zone.current[_settleZoneKey]) {
  final List<AiSettle> settles => settles,
  _ => const <AiSettle>[],
};

/// `ai.pending.done` 点名了这一份里没有的键。
class AiPendingUnknownKeys implements Exception {
  const AiPendingUnknownKeys(this.unknown, this.known);

  final List<String> unknown;
  final List<String> known;
}

/// 一项交给外部 AI 判断的工作：规则判不出来、原本要问提供商的。
class AiPendingItem {
  AiPendingItem({
    required this.feature,
    required this.question,
    required this.input,
    required this.writeBack,
    this.note,
    this.keys = const <String>{},
    this.answeredBy,
  });

  final String feature;

  /// 要判断什么（给提供商的那段提示词）。
  final String question;

  /// 判断所需的输入，与原本发给提供商的内容同源。
  final Map<String, Object?> input;

  /// 用哪个操作写回：`{op, args}`，args 里已知的填好、要判断的写成 `<...>`。
  final List<Map<String, Object?>> writeBack;

  /// 写回操作之外要说明的（这个宿主写不回去的理由、不经操作的命令）。
  final String? note;

  /// 这一份问的是哪几项（作品 id、条目键、端点对）：全部答完，这一份才算答完。空 = 只能由
  /// 外部 AI 明说答完。
  final Set<String> keys;

  /// 哪次写回答掉了哪几项；null = 看不出来，只能由外部 AI 明说答完。
  final AiAnsweredBy? answeredBy;

  late final Set<String> _open = <String>{...keys};
  bool _answered = false;

  bool get isAnswered => _answered;

  /// 还没答的 [keys]。
  Set<String> get openKeys => _answered ? const <String>{} : _open;

  /// [answered]（null = 整份）里此刻还没答的键。
  Set<String> _stillOpen(Iterable<String>? answered) => _answered
      ? const <String>{}
      : answered == null
      ? <String>{..._open}
      : answered.where(_open.contains).toSet();

  /// 答掉 [answered]（null = 整份）。返回这一次真正新答掉的键；整份没有键的回空。
  Set<String> _answer(Iterable<String>? answered) {
    if (_answered) return const <String>{};
    final Set<String> now = _stillOpen(answered);
    _open.removeAll(now);
    if (answered == null || (now.isNotEmpty && _open.isEmpty)) _answered = true;
    return now;
  }

  AiPendingItem _withWriteBack(
    List<Map<String, Object?>> writeBack, {
    required String? note,
  }) => AiPendingItem(
    feature: feature,
    question: question,
    input: input,
    writeBack: writeBack,
    note: note,
    keys: keys,
    answeredBy: answeredBy,
  );

  /// 只留「问的是哪几项、谁来答」，不留正文。
  AiPendingItem _withoutBody() => AiPendingItem(
    feature: feature,
    question: '',
    input: const <String, Object?>{},
    writeBack: const <Map<String, Object?>>[],
    keys: keys,
    answeredBy: answeredBy,
  );

  /// 收回一次「判断完了」（撤销）。
  void _reopen(Iterable<String> keys) {
    _open.addAll(keys.where(this.keys.contains));
    _answered = false;
  }

  Map<String, Object?> _body() => <String, Object?>{
    'feature': feature,
    'input': input,
    'writeBack': writeBack,
    'note': ?note,
  };
}

final class _Entry {
  _Entry(
    this.n,
    this.item,
    this.questionId,
    this.hash, {
    required this.size,
    required this.settles,
    required this.hasBody,
  });

  final int n;
  final AiPendingItem item;
  final String questionId;

  /// 提示词与正文的摘要：同一问又问一遍时认得出来。
  final String hash;

  /// 正文的字节数；[hasBody] 为假时是 0。
  final int size;

  /// 超出上限的不留正文：照常计数、照常能被写回答掉，只是给不出内容。
  final bool hasBody;
  final List<AiSettle> settles;

  /// 有键是外部 AI 明说答完的：留着，撤销时放得回去。写回答完的直接移除。
  bool kept = false;

  Future<bool> settle(Set<String> keys, AiSettlement how) async {
    bool all = true;
    for (final AiSettle settle in settles) {
      all = await settle(keys, how) && all;
    }
    return all;
  }
}

/// 一次调用（连同它里面的组合调用）攒下的 [AiPendingItem]。
final class AiPendingLog {
  AiPendingLog({this.maxItems = 1000, this.maxBytes = 8 * 1024 * 1024});

  /// 还能按 id 续读的那些（第一次有东西时登记）。有任务的状态操作拿着的
  /// （[AiPendingShelf]）不淘汰：否则之后的写回数不到它头上，它就再也答不完。
  static final ProcessLocalTable<AiPendingLog> _logs =
      ProcessLocalTable<AiPendingLog>(
        'ai-pending',
        capacity: 32,
        maxAge: const Duration(hours: 24),
        evictable: (AiPendingLog log) => log._holders == 0,
      );

  static AiPendingLog? byId(String id) => _logs[id];

  /// 最多留多少条、多少字节的正文与提示词；超出的只计数（[notKept]）。
  final int maxItems;
  final int maxBytes;

  int _holders = 0;
  ProcessLocalId? _id;
  int _sequence = 0;

  /// 没答完的正文与提示词，和明说答完、留着给撤销用的正文，各占各的上限。
  int _bytes = 0;
  int _keptBytes = 0;
  final List<_Entry> _entries = <_Entry>[];
  final Map<String, String> _questionIds = <String, String>{};

  /// 还没答完、正文还在的。
  List<AiPendingItem> get items => <AiPendingItem>[
    for (final _Entry e in _open)
      if (e.hasBody) e.item,
  ];

  bool get isEmpty => total == 0;

  /// 还没答完的总数，含没留下正文的。
  int get total => _open.length;

  /// 还没答完、又因为超出上限没留下正文的份数。
  int get notKept => _open.where((_Entry e) => !e.hasBody).length;

  List<_Entry> get _open => <_Entry>[
    for (final _Entry e in _entries)
      if (!e.item.isAnswered) e,
  ];

  /// 只经 [AiCallContext.handOver] 进来：写回操作在那里按宿主过滤。
  void _add(AiPendingItem item, {List<AiSettle> settles = const <AiSettle>[]}) {
    final String encoded = jsonEncode(
      item._body(),
      toEncodable: (Object? value) => '$value',
    );
    final String hash = _hashOf('${item.question}\u0000$encoded');
    // 同一问又问一遍（重试、两个阶段看到同一项）：已经有一份等着答了，没留下正文的也算。
    if (_open.any((_Entry e) => e.hash == hash)) return;
    final String? known = _questionIds[item.question];
    final int size = utf8.encode(encoded).length;
    final int questionSize = known == null
        ? utf8.encode(item.question).length
        : 0;
    _id ??= _logs.put(this);
    final bool hasBody =
        items.length < maxItems && _bytes + size + questionSize <= maxBytes;
    if (hasBody) _bytes += size + questionSize;
    _entries.add(
      _Entry(
        ++_sequence,
        hasBody ? item : item._withoutBody(),
        hasBody ? known ?? _newQuestionId(item) : '',
        hash,
        size: hasBody ? size : 0,
        settles: settles,
        hasBody: hasBody,
      ),
    );
  }

  /// 64 位 FNV-1a 加长度：只用来在一次调用里认出同一问，不为此添依赖。
  static String _hashOf(String text) {
    final List<int> bytes = utf8.encode(text);
    int hash = 0xcbf29ce484222325;
    for (final int byte in bytes) {
      hash = (hash ^ byte) * 0x100000001b3;
    }
    return '$hash:${bytes.length}';
  }

  String _newQuestionId(AiPendingItem item) {
    final int same = _questionIds.values
        .where(
          (String id) =>
              id == item.feature || id.startsWith('${item.feature}#'),
        )
        .length;
    return _questionIds[item.question] = same == 0
        ? item.feature
        : '${item.feature}#${same + 1}';
  }

  /// 一次写回成功：答掉它对得上的那些。返回落账（[AiSettle]）要做的事。
  List<Future<void> Function()> _answeredBy(AiWriteBack write) {
    final List<Future<void> Function()> settling = <Future<void> Function()>[];
    for (final _Entry e in _open) {
      final Iterable<String>? hit = e.item.answeredBy?.call(write);
      if (hit == null || hit.isEmpty) continue;
      final Set<String> now = e.item._answer(hit);
      if (now.isEmpty) continue;
      if (e.item.isAnswered) _closed(e);
      settling.add(() => e.settle(now, AiSettlement.written));
    }
    return settling;
  }

  /// [e] 刚全部答完。
  void _closed(_Entry e) {
    _bytes -= e.size;
    if (!e.kept) {
      _entries.remove(e);
      return;
    }
    _keptBytes += e.size;
    // 留着给撤销用的也有上限：最早的先丢，那一份之后就撤销不了。
    while (_keptBytes > maxBytes) {
      final _Entry oldest = _entries.firstWhere(
        (_Entry e) => e.item.isAnswered,
      );
      _keptBytes -= oldest.size;
      _entries.remove(oldest);
    }
  }

  /// 外部 AI 明说判断完了：第 [n] 份整份，或只其中 [keys]。先落账再算答完，落账失败的
  /// 照抛、这一份还在。返回这次答掉的键；没有这一份（编号不对、已经答完）回 null；点名了
  /// 这一份没有的键抛 [AiPendingUnknownKeys]。
  Future<Set<String>?> done(int n, {Iterable<String>? keys}) async {
    final _Entry? e = _open.where((_Entry e) => e.n == n).firstOrNull;
    if (e == null) return null;
    final List<String> unknown = <String>[
      for (final String key in keys ?? const <String>[])
        if (!e.item.keys.contains(key)) key,
    ];
    if (unknown.isNotEmpty) {
      throw AiPendingUnknownKeys(unknown, e.item.openKeys.toList());
    }
    final Set<String> asked = e.item._stillOpen(keys);
    if (asked.isNotEmpty) await e.settle(asked, AiSettlement.kept);
    // 落账期间可能有别的写回答掉了它。
    if (e.item.isAnswered) return const <String>{};
    e.kept = true;
    final Set<String> now = e.item._answer(keys == null ? null : asked);
    if (e.item.isAnswered) _closed(e);
    return now;
  }

  /// 撤销一次 [done]；那一份已经不在、或结论已经被用掉（收不回去）返回 false。
  Future<bool> reopen(int n, Iterable<String> keys) async {
    final _Entry? e = _entries.where((_Entry e) => e.n == n).firstOrNull;
    if (e == null || !e.kept) return false;
    final Set<String> back = keys.where(e.item.keys.contains).toSet();
    if (back.isNotEmpty && !await e.settle(back, AiSettlement.reopened)) {
      return false;
    }
    if (!_entries.contains(e)) return false;
    if (e.item.isAnswered) {
      _keptBytes -= e.size;
      _bytes += e.size;
    }
    e.item._reopen(back);
    return true;
  }

  /// 编号在 [after] 之后的一页（编号不随移除变，边答边翻也不漏）：不超过 [limit] 份、
  /// [pageBytes] 字节，至少给一份。
  Map<String, Object?> page({
    int after = 0,
    int limit = 50,
    int pageBytes = 64 * 1024,
  }) {
    final List<Map<String, Object?>> items = <Map<String, Object?>>[];
    final Map<String, String> questions = <String, String>{};
    final Map<String, String> textOf = <String, String>{
      for (final MapEntry<String, String> e in _questionIds.entries)
        e.value: e.key,
    };
    int bytes = 0;
    int last = after;
    bool more = false;
    for (final _Entry e in _open) {
      if (e.n <= after || !e.hasBody) continue;
      final int size =
          e.size +
          (questions.containsKey(e.questionId)
              ? 0
              : utf8.encode(textOf[e.questionId]!).length);
      if (items.length >= limit ||
          (items.isNotEmpty && bytes + size > pageBytes)) {
        more = true;
        break;
      }
      bytes += size;
      last = e.n;
      questions[e.questionId] = textOf[e.questionId]!;
      items.add(<String, Object?>{
        'n': e.n,
        'question': e.questionId,
        ...e.item._body(),
        // 问好几项的：还没答的是哪几项（`ai.pending.done` 只答其中几项时用这些键）。
        if (e.item.keys.length > 1) 'keys': e.item.openKeys.toList(),
      });
    }
    return <String, Object?>{
      kAiPendingKey: items,
      kAiPendingInfoKey: <String, Object?>{
        'id': _id?.value,
        'total': total,
        'returned': items.length,
        // 续读：`ai.pending.list` 带 id 与这个 after。
        if (more) 'nextAfter': last,
        // 没留下正文的：先答完手上的再跑一次同一个操作，它们会重新交出来。
        if (notKept > 0) 'notKept': notKept,
        'questions': questions,
      },
    };
  }
}

/// 一个任务（或一族任务）的状态操作手上最近几份 [AiPendingLog]，旧的在前。在这里的不会被
/// [AiPendingLog._logs] 淘汰。
final class AiPendingShelf {
  AiPendingShelf({this.capacity = 5});

  final int capacity;
  final List<AiPendingLog> _kept = <AiPendingLog>[];

  Iterable<AiPendingLog> get logs => _kept;

  void keep(AiPendingLog log) {
    if (_kept.any((AiPendingLog kept) => identical(kept, log))) return;
    log._holders++;
    _kept.add(log);
    while (_kept.length > capacity) {
      _kept.removeAt(0)._holders--;
    }
    AiPendingLog._logs.prune();
  }
}

/// 跑完就退出的命令行：之后没有进程可以续读，一次给全（条数与字节仍受 [AiPendingLog]
/// 自己的上限）。没有待判断项时为空。
Map<String, Object?> aiPendingWhole(AiPendingLog log) {
  if (log.isEmpty) return const <String, Object?>{};
  final Map<String, Object?> page = log.page(
    limit: log.maxItems,
    pageBytes: log.maxBytes,
  );
  return <String, Object?>{
    ...page,
    kAiPendingInfoKey: <String, Object?>{
      ...page[kAiPendingInfoKey]! as Map<String, Object?>,
    }..remove('id'),
  };
}

/// 后台任务的状态操作里带的那一份：[logs]（旧的在前）里最近的、还有没答完的第一页；
/// 更早的只给 id 与条数，按 id 续读。都答完了为空。
Map<String, Object?> aiPendingPageOf(Iterable<AiPendingLog> logs) {
  final List<AiPendingLog> open = <AiPendingLog>[
    for (final AiPendingLog log in logs)
      if (!log.isEmpty) log,
  ];
  if (open.isEmpty) return const <String, Object?>{};
  final Map<String, Object?> page = open.last.page();
  return <String, Object?>{
    ...page,
    if (open.length > 1)
      kAiPendingInfoKey: <String, Object?>{
        ...page[kAiPendingInfoKey]! as Map<String, Object?>,
        'earlier': <Map<String, Object?>>[
          for (final AiPendingLog log in open.take(open.length - 1))
            <String, Object?>{'id': log._id?.value, 'total': log.total},
        ],
      },
  };
}

/// 一次写操作跑成了：把各份里它答掉的移除，并让提问的流程落账。只试跑的不算；结果自己说
/// 没写成的（`ok: false`）不算。落账失败只记到 [onSettleError]：写回已经生效，不能因此报成
/// 失败。
Future<void> aiPendingAnswered(
  AiWriteBack write, {
  void Function(Object error, StackTrace stack)? onSettleError,
}) async {
  final Object? dryRun = write.args['dryRun'];
  if (dryRun == true || dryRun == 'true' || write.result['ok'] == false) return;
  final List<Future<void> Function()> settling = <Future<void> Function()>[
    for (final AiPendingLog log in AiPendingLog._logs.values.toList())
      ...log._answeredBy(write),
  ];
  for (final Future<void> Function() settle in settling) {
    try {
      await settle();
    } on Object catch (error, stack) {
      onSettleError?.call(error, stack);
    }
  }
}
