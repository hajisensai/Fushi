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

/// [item] 的 [keys] 答完了（[open] = false）/ 又收回了（true，撤销「判断完了」）。
typedef AiPendingListener =
    void Function(AiPendingItem item, Set<String> keys, {required bool open});

/// 一次写回答掉了 [AiPendingItem.keys] 里的哪几项。
typedef AiAnsweredBy =
    Iterable<String> Function(String op, Map<String, Object?> args);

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

  /// 答掉 [answered]（null = 整份）。返回这一次真正新答掉的键；整份没有键的回空。
  Set<String> _answer(Iterable<String>? answered) {
    if (_answered) return const <String>{};
    final Set<String> now = answered == null
        ? <String>{..._open}
        : answered.where(_open.contains).toSet();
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
  _Entry(this.n, this.item, this.questionId, this.encoded);

  final int n;
  final AiPendingItem item;
  final String questionId;

  /// [AiPendingItem._body] 的 JSON：算字节与去重。
  final String encoded;

  /// 是外部 AI 明说答完的：留着，撤销时放得回去。写回答完的直接移除。
  bool kept = false;
}

/// 一次调用（连同它里面的组合调用）攒下的 [AiPendingItem]。
final class AiPendingLog {
  AiPendingLog({this.maxItems = 1000, this.maxBytes = 8 * 1024 * 1024});

  /// 还能按 id 续读的那些（第一次有东西时登记）。
  static final ProcessLocalTable<AiPendingLog> _logs =
      ProcessLocalTable<AiPendingLog>(
        'ai-pending',
        capacity: 32,
        maxAge: const Duration(hours: 24),
      );

  static AiPendingLog? byId(String id) => _logs[id];

  /// 最多留多少条、多少字节的正文与提示词；超出的只计数（[notKept]）。
  final int maxItems;
  final int maxBytes;

  ProcessLocalId? _id;
  int _sequence = 0;
  int _bytes = 0;
  final List<_Entry> _entries = <_Entry>[];
  final Map<String, String> _questionIds = <String, String>{};

  /// 超出上限没留下正文的份数，以及它们问的键：条数照报，编排器照样按没做完处理。
  int _notKept = 0;
  final Set<String> _notKeptKeys = <String>{};

  final List<AiPendingListener> _listeners = <AiPendingListener>[];

  /// 还没答完、正文还在的。
  List<AiPendingItem> get items => <AiPendingItem>[
    for (final _Entry e in _entries)
      if (!e.item.isAnswered) e.item,
  ];

  bool get isEmpty => total == 0;

  /// 还没答完的总数，含没留下正文的。
  int get total => _open.length + _notKept;

  int get notKept => _notKept;

  List<_Entry> get _open => <_Entry>[
    for (final _Entry e in _entries)
      if (!e.item.isAnswered) e,
  ];

  /// [feature] 的 [key] 是不是还有一问没答（含没留下正文的）。
  bool isWaitingFor(String feature, String key) =>
      _notKeptKeys.contains(_scoped(feature, key)) ||
      _entries.any(
        (_Entry e) =>
            e.item.feature == feature && e.item.openKeys.contains(key),
      );

  static String _scoped(String feature, String key) => '$feature\u0000$key';

  /// 有几项答完 / 收回时调；与本份同生命周期。
  void listen(AiPendingListener listener) => _listeners.add(listener);

  /// 只经 [AiCallContext.handOver] 进来：写回操作在那里按宿主过滤。
  void _add(AiPendingItem item) {
    final String encoded = jsonEncode(
      item._body(),
      toEncodable: (Object? value) => '$value',
    );
    final String? known = _questionIds[item.question];
    // 同一问又问一遍（重试、两个阶段看到同一项）：已经有一份等着答了。
    if (known != null &&
        _open.any(
          (_Entry e) => e.questionId == known && e.encoded == encoded,
        )) {
      return;
    }
    final int size =
        utf8.encode(encoded).length +
        (known == null ? utf8.encode(item.question).length : 0);
    _id ??= _logs.put(this);
    if (_open.length >= maxItems || _bytes + size > maxBytes) {
      _notKept++;
      _notKeptKeys.addAll(<String>[
        for (final String key in item.keys) _scoped(item.feature, key),
      ]);
      return;
    }
    _bytes += size;
    _entries.add(
      _Entry(++_sequence, item, known ?? _newQuestionId(item), encoded),
    );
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

  /// 一次写回成功：答掉它对得上的那些。
  void _answeredBy(String op, Map<String, Object?> args) {
    for (final _Entry e in _open) {
      final Iterable<String>? hit = e.item.answeredBy?.call(op, args);
      if (hit != null && hit.isNotEmpty) _answer(e, hit);
    }
    _entries.removeWhere((_Entry e) {
      if (!e.item.isAnswered || e.kept) return false;
      _bytes -= utf8.encode(e.encoded).length;
      return true;
    });
  }

  /// 外部 AI 明说判断完了：第 [n] 份整份，或只其中 [keys]。返回这次答掉的键；没有这一份
  /// （编号不对、已经答完）回 null。
  Set<String>? done(int n, {Iterable<String>? keys}) {
    for (final _Entry e in _open) {
      if (e.n == n) {
        e.kept = true;
        return _answer(e, keys);
      }
    }
    return null;
  }

  /// 撤销一次 [done]；那一份已经不在返回 false。
  bool reopen(int n, Iterable<String> keys) {
    for (final _Entry e in _entries) {
      if (e.n != n) continue;
      e.item._reopen(keys);
      _notify(e.item, keys.toSet(), open: true);
      return true;
    }
    return false;
  }

  Set<String> _answer(_Entry e, Iterable<String>? keys) {
    final Set<String> now = e.item._answer(keys);
    if (now.isNotEmpty) _notify(e.item, now, open: false);
    return now;
  }

  void _notify(AiPendingItem item, Set<String> keys, {required bool open}) {
    for (final AiPendingListener listener in _listeners) {
      listener(item, keys, open: open);
    }
  }

  /// 编号在 [after] 之后的一页（编号不随移除变，边答边翻也不漏）：不超过 [limit] 份、
  /// [pageBytes] 字节，至少给一份。
  Map<String, Object?> page({
    int after = 0,
    int limit = 50,
    int pageBytes = 64 * 1024,
  }) {
    final List<_Entry> open = _open;
    final List<Map<String, Object?>> items = <Map<String, Object?>>[];
    final Map<String, String> questions = <String, String>{};
    final Map<String, String> textOf = <String, String>{
      for (final MapEntry<String, String> e in _questionIds.entries)
        e.value: e.key,
    };
    int bytes = 0;
    int last = after;
    bool more = false;
    for (final _Entry e in open) {
      if (e.n <= after) continue;
      final int size =
          utf8.encode(e.encoded).length +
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
        if (_notKept > 0) 'notKept': _notKept,
        'questions': questions,
      },
    };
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

/// 一次写回操作成功了：把各份里它答掉的移除。只试跑的不算。
void aiPendingAnswered(String op, Map<String, Object?> args) {
  if (args['dryRun'] == true || args['dryRun'] == 'true') return;
  for (final AiPendingLog log in AiPendingLog._logs.values.toList()) {
    log._answeredBy(op, args);
  }
}
