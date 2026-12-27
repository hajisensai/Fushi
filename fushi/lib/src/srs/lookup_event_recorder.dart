/// 查词事件的唯一记录入口（docs/specs/2026-12-11-srs-rwkv-content-lookup.md「实现契约 B」）。
///
/// 每个把词典结果画给用户看的表面（app 内弹窗栈 [DictionaryPopupController]、应用外覆盖窗
/// `GlobalLookupController`、首页查词结果区、串流查词面板……）都不自己拼事件：它们只告诉这里「此刻屏上
/// 有哪些查词结果」（[LookupEventSessionSet.sync]），打开 / 换词 / 关闭 / 停留 / 制卡关联由这里统一推导，
/// 关闭那一刻写一条 [SrsLookupEvent]。哪些表面必须接到这里由源码守卫
/// `fushi/test/build/lookup_event_recorder_guard_test.dart` 钉住。
///
/// 事件内容的判据也只在这里：
/// - 词键（[lookupEventKeyFor]）：用户制卡的那个词条，否则排第一的词条；再规范到 JMdict 系词典（JMdict /
///   Jitendex）的词条：同词头、读音相同（平片假名不计）或本机词条没写读音时取 JMdict 那条的词头 + 读音
///   （`key_src = jmdict`），结果里没有对得上的 JMdict 词条就记本机词典的结果（`key_src = local`）；其余不同的
///   词键进候选。
/// - 没有词条的结果（查不到、只有汉字卡）不记。
/// - 停留 = 打开到关闭的单调时钟差，原值不截断（训练时再截）。
/// - 制卡关联：弹窗里收下的第一张卡（制卡回包的整数句柄；后台写入的等它落地）。句柄换成复习卡 UUID 由写入端
///   （[LookupEventSink]，能读复习库的那一边）做——卡落进 Anki 时复习库里没有这张卡，关联自然为空。
///
/// 本文件不碰 Flutter 与复习库，纯 Dart 可测；写到哪由装配处 [LookupEventRecorder.attachSink] 决定（主进程本地写，
/// 只读打开复习库的辅助进程转交主进程，见 `srs_write_relay.dart`）。
library;

import 'dart:async';

import 'package:fushi_compute/fushi_compute.dart' show katakanaToHiragana;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';
import 'package:fushi_srs/fushi_srs.dart' show uuidV7;

/// 内核对一条事件候选数的上限（`lookups.rs`）。
const int kLookupEventMaxCandidates = 256;

/// 把一条查词事件写进复习库。[minedNoteHandle] 是这次弹窗里收下的那张卡的制卡回包句柄
/// （`SrsIds.ankiNumericId(笔记 id)` / AnkiConnect 的笔记 id），写入端按复习库把它换成卡 UUID 填进
/// [SrsLookupEvent.cardId]（换不出来就留空）。失败抛出（由 [LookupEventRecorder] 记错误日志）。
typedef LookupEventSink =
    Future<void> Function(SrsLookupEvent event, {int? minedNoteHandle});

/// 记录失败的出口（错误日志）。
typedef LookupEventErrorReporter =
    void Function(String where, Object error, StackTrace stack);

/// 两个时钟：墙钟给事件时刻，单调时钟给停留（墙钟会被系统改时间拨动）。
abstract interface class LookupEventClock {
  int wallMs();
  int monotonicMs();
}

final class _SystemLookupEventClock implements LookupEventClock {
  _SystemLookupEventClock();

  final Stopwatch _mono = Stopwatch()..start();

  @override
  int wallMs() => DateTime.now().millisecondsSinceEpoch;

  @override
  int monotonicMs() => _mono.elapsedMilliseconds;
}

/// 词典名是不是 JMdict 系（JMdict 各语种版 / JMdict Extra / Jitendex——Jitendex 是 JMdict 的再编排，词头与读音
/// 与 JMdict 词条一一相同）。
bool isJmdictFamilyDictionary(String dictionaryName) {
  final String n = dictionaryName.trim().toLowerCase();
  return n.startsWith('jmdict') || n.contains('jitendex');
}

/// 一次查词的词键。
typedef LookupEventKey = ({
  String headword,
  String reading,
  SrsLookupKeySource keySource,
  List<SrsLookupKey> candidates,
});

/// [result] 的词键（判据见文件头）。[minedHeadword] / [minedReading]：这次弹窗里制卡的那个词条（制卡字段的
/// `expression` / `reading`）；为 null 时取排第一的词条。结果没有词条时为 null（不记事件）。
LookupEventKey? lookupEventKeyFor(
  DictionarySearchResult result, {
  String? minedHeadword,
  String? minedReading,
}) {
  final List<DictionaryEntry> entries = result.entries;
  DictionaryEntry? chosen;
  final String mined = minedHeadword?.trim() ?? '';
  if (mined.isNotEmpty) {
    final String reading = minedReading?.trim() ?? '';
    for (final DictionaryEntry e in entries) {
      if (e.word == mined && e.reading == reading) {
        chosen = e;
        break;
      }
    }
    chosen ??= entries
        .where((DictionaryEntry e) => e.word == mined)
        .firstOrNull;
  }
  final String headword;
  final String reading;
  if (chosen != null) {
    headword = chosen.word;
    reading = chosen.reading;
  } else if (mined.isNotEmpty) {
    // 制卡时用户改过词头（制卡器里编辑）：记他实际制卡的那个键。
    headword = mined;
    reading = minedReading?.trim() ?? '';
  } else {
    final DictionaryEntry? first = entries
        .where((DictionaryEntry e) => e.word.trim().isNotEmpty)
        .firstOrNull;
    if (first == null) return null;
    headword = first.word;
    reading = first.reading;
  }
  if (headword.trim().isEmpty) return null;
  final DictionaryEntry? jmdict = _jmdictEntryFor(entries, headword, reading);
  final SrsLookupKey key = jmdict == null
      ? (headword: headword, reading: reading)
      : (headword: jmdict.word, reading: jmdict.reading);
  final List<SrsLookupKey> candidates = <SrsLookupKey>[];
  final Set<SrsLookupKey> seen = <SrsLookupKey>{key};
  for (final DictionaryEntry e in entries) {
    if (candidates.length >= kLookupEventMaxCandidates) break;
    if (e.word.trim().isEmpty) continue;
    // 候选同样规范到 JMdict：本机词典里同一个词的另一种写法（片假名读音 / 没写读音）不算另一个候选。
    final DictionaryEntry canonical =
        _jmdictEntryFor(entries, e.word, e.reading) ?? e;
    final SrsLookupKey candidate = (
      headword: canonical.word,
      reading: canonical.reading,
    );
    if (seen.add(candidate)) candidates.add(candidate);
  }
  return (
    headword: key.headword,
    reading: key.reading,
    keySource: jmdict == null
        ? SrsLookupKeySource.local
        : SrsLookupKeySource.jmdict,
    candidates: candidates,
  );
}

/// [entries] 里与本机词键（[headword] + [reading]）对得上的 JMdict 系词条：同词头，且读音相同（片假名按平假名
/// 比）或本机词条没写读音（多数单语 / 专有名词词典的假名词条不写读音）。对不上为 null。
DictionaryEntry? _jmdictEntryFor(
  List<DictionaryEntry> entries,
  String headword,
  String reading,
) {
  final String want = _foldKana(reading);
  DictionaryEntry? anyReading;
  for (final DictionaryEntry e in entries) {
    if (e.word != headword || !isJmdictFamilyDictionary(e.dictionaryName)) {
      continue;
    }
    if (_foldKana(e.reading) == want) return e;
    anyReading ??= e;
  }
  return want.isEmpty ? anyReading : null;
}

/// 片假名折成平假名（ァ..ヶ → ぁ..ゖ），其余原样：读音比较不计平片假名之差。
String _foldKana(String s) =>
    String.fromCharCodes(s.trim().runes.map(katakanaToHiragana));

/// 一条原句最多多少 UTF-16 码元：更长的不是「一句话」（整段粘贴、没断句的网页），不记。
const int kLookupEventMaxSentence = 1000;

/// 宿主此刻知道的查词语境：查的是哪一句、这段文字出现了多久。
typedef LookupSentence = ({String sentence, int? shownMs});

/// 把宿主给的语境 [from] 配到这次查词 [query]（交给引擎的那串，从点中处起、可能一直取到句尾之后）上。宿主的「当前句」
/// 可能与这次查词无关（在搜索框里另输的词）：[query] 在句里对不上就不记。[matchedLength] 是引擎在 [query] 开头命中的
/// 长度（[DictionarySearchResult.bestLength]）：越过句尾的查询串，句里剩下的部分要装得下整个命中的词才算从这句取的
/// ——只重合句尾一两个字是另一个词。
SrsLookupContext? lookupEventContextFor(
  LookupSentence? from,
  String query, {
  required int matchedLength,
}) {
  final String sentence = from?.sentence.trim() ?? '';
  final String term = query.trim();
  if (sentence.isEmpty ||
      term.isEmpty ||
      sentence.length > kLookupEventMaxSentence) {
    return null;
  }
  final List<int> hits = <int>[];
  for (int at = 0; at < sentence.length && hits.length < 2; at++) {
    final String rest = sentence.substring(at);
    final bool pastEnd =
        matchedLength > 0 &&
        rest.length >= matchedLength &&
        term.startsWith(rest);
    if (pastEnd || rest.startsWith(term)) hits.add(at);
  }
  if (hits.isEmpty) return null;
  final int? shownMs = from!.shownMs;
  return SrsLookupContext(
    sentence: sentence,
    offset: hits.length == 1 ? hits.single : null,
    shownMs: shownMs == null || shownMs < 0 ? null : shownMs,
  );
}

/// 弹窗里收下的一张卡：制卡回包的整数句柄（同步落卡），或后台写入落地后才有的句柄。
final class LookupMinedCard {
  const LookupMinedCard({
    required this.headword,
    required this.reading,
    this.noteHandle,
    this.landedNoteHandle,
  });

  /// 制卡字段里的词头（`expression`）。
  final String headword;

  /// 制卡字段里的读音（`reading`）。
  final String reading;

  /// 已落卡：回包里的笔记句柄。
  final int? noteHandle;

  /// 进了后台写入：落地后的笔记句柄（落地失败 / 重复为 null）。
  final Future<int?>? landedNoteHandle;
}

/// 查词事件记录器：进程内一个（[instance]），写入端由装配处接上。
final class LookupEventRecorder {
  LookupEventRecorder({
    LookupEventClock? clock,
    String Function(int nowMs)? newId,
    LookupEventErrorReporter? onError,
  }) : _clock = clock ?? _SystemLookupEventClock(),
       _newId = newId ?? ((int nowMs) => uuidV7(nowMs: nowMs)),
       _onError = onError;

  /// 本进程的记录器（各查词表面默认用它）。
  static final LookupEventRecorder instance = LookupEventRecorder();

  final LookupEventClock _clock;
  final String Function(int nowMs) _newId;
  LookupEventErrorReporter? _onError;
  LookupEventSink? _sink;

  /// 接上写入端（每个开复习库的进程启动时接一次）；null = 断开（之后结束的查词不写）。
  void attachSink(LookupEventSink? sink, {LookupEventErrorReporter? onError}) {
    _sink = sink;
    if (onError != null) _onError = onError;
  }

  /// 是否接着写入端。
  bool get hasSink => _sink != null;

  /// 开始一次查词：[result] 此刻画在屏上。没有词条的结果不开（返回 null）。
  LookupEventSession? begin({
    required SrsLookupSource source,
    required DictionarySearchResult result,
    LookupSentence? Function()? sentence,
  }) {
    if (lookupEventKeyFor(result) == null) return null;
    final int at = _clock.wallMs();
    return LookupEventSession._(
      recorder: this,
      id: _newId(at),
      source: source,
      atMs: at < 0 ? 0 : at,
      openedMono: _clock.monotonicMs(),
      result: result,
      context: lookupEventContextFor(
        sentence?.call(),
        result.searchTerm,
        matchedLength: result.bestLength,
      ),
    );
  }

  /// 一次没有弹窗生命周期的查词（互联对端请求记一条查词历史：对端的弹窗开多久这边不知道），停留记 0。
  Future<void> recordInstant({
    required SrsLookupSource source,
    required DictionarySearchResult result,
  }) async {
    final LookupEventSession? session = begin(source: source, result: result);
    if (session == null) return;
    await session._finish(dwellMs: 0);
  }

  Future<void> _write(SrsLookupEvent event, int? handle) async {
    final LookupEventSink? sink = _sink;
    if (sink == null) return;
    try {
      await sink(event, minedNoteHandle: handle);
    } catch (e, stack) {
      _onError?.call('LookupEventRecorder.write', e, stack);
    }
  }
}

/// 一次查词（一个弹窗页）：打开 → [end]。
final class LookupEventSession {
  LookupEventSession._({
    required LookupEventRecorder recorder,
    required this.id,
    required this.source,
    required this.atMs,
    required int openedMono,
    required DictionarySearchResult result,
    required this.context,
  }) : _recorder = recorder,
       _openedMono = openedMono,
       _result = result;

  final LookupEventRecorder _recorder;

  /// 事件 UUID。
  final String id;
  final SrsLookupSource source;

  /// 打开时刻（墙钟毫秒）。
  final int atMs;
  final int _openedMono;

  /// 打开那一刻的原句（之后宿主换句不影响它）。
  final SrsLookupContext? context;
  DictionarySearchResult _result;
  LookupMinedCard? _mined;
  Future<void>? _ended;

  /// 已结束（之后的 [updateResult] / [noteMined] 无效）。
  bool get isEnded => _ended != null;

  /// 当前结果（「加载更多」会换成更长的同一查询结果）。
  DictionarySearchResult get result => _result;

  /// 收下的卡（没有为 null）。
  LookupMinedCard? get minedCard => _mined;

  /// 同一次查词的结果变长了（分页加载更多）：候选按最新结果算。
  void updateResult(DictionarySearchResult result) {
    if (isEnded) return;
    _result = result;
  }

  /// 这一页里收下了一张卡。只认第一张（一次查词关联一张卡）。
  void noteMined(LookupMinedCard card) {
    if (isEnded || _mined != null) return;
    _mined = card;
  }

  /// 结束：算停留、写一条（等后台制卡落地拿到句柄再写）。幂等。
  Future<void> end() {
    final Future<void>? ended = _ended;
    if (ended != null) return ended;
    final int dwell = _recorder._clock.monotonicMs() - _openedMono;
    return _finish(dwellMs: dwell < 0 ? 0 : dwell);
  }

  Future<void> _finish({required int dwellMs}) =>
      _ended ??= _write(dwellMs: dwellMs);

  Future<void> _write({required int dwellMs}) async {
    final LookupMinedCard? mined = _mined;
    final LookupEventKey? key = lookupEventKeyFor(
      _result,
      minedHeadword: mined?.headword,
      minedReading: mined?.reading,
    );
    if (key == null) return;
    int? handle = mined?.noteHandle;
    final Future<int?>? landed = mined?.landedNoteHandle;
    if (handle == null && landed != null) {
      try {
        handle = await landed;
      } catch (e, stack) {
        // 后台写卡失败：卡不存在，关联为空；失败本身由制卡那条路报给用户，这里只留痕。
        _recorder._onError?.call('LookupEventSession.landed', e, stack);
      }
    }
    await _recorder._write(
      SrsLookupEvent(
        id: id,
        atMs: atMs,
        headword: key.headword,
        reading: key.reading,
        keySource: key.keySource,
        source: source,
        dwellMs: dwellMs,
        candidates: key.candidates,
        context: context,
      ),
      handle,
    );
  }
}

/// 一个表面此刻画在屏上的一页查词结果。[key] 标识「同一次查词」：同一个键前后两次 [LookupEventSessionSet.sync]
/// 之间是同一个弹窗页（结果可能因加载更多变长）；换词 / 原地跳转 / 热槽复用要换键。
typedef LookupEventSurface<K> = ({
  K key,
  SrsLookupSource source,
  DictionarySearchResult result,

  /// 查的词出自的那一句，开始查词时问一次；从释义正文里点出来的词、没有句子的表面给 null。
  LookupSentence? Function()? sentence,
});

/// 一个表面的全部在屏查词（弹窗栈各层、覆盖窗各卡）。表面在每次状态变化后把「此刻在屏的页」交给 [sync]：
/// 新出现的键开一次查词，消失的键结束（写事件），还在的键更新结果。表面不必在每条关栈 / 换词路径上各记一笔——
/// 新增的关栈路径只要状态变了、调到 [sync] 就自动正确。
final class LookupEventSessionSet<K extends Object> {
  LookupEventSessionSet({LookupEventRecorder? recorder})
    : _recorder = recorder ?? LookupEventRecorder.instance;

  final LookupEventRecorder _recorder;
  final Map<K, LookupEventSession> _sessions = <K, LookupEventSession>{};

  /// 「没有词条」而没开查词的键：同一个键之后结果变长（不会）或原地换成有词条的结果前不再反复尝试。
  final Map<K, DictionarySearchResult> _skipped = <K, DictionarySearchResult>{};

  /// 正在进行的查词（测试与诊断用）。
  Iterable<LookupEventSession> get sessions => _sessions.values;

  /// [key] 这一页正在进行的查词。
  LookupEventSession? sessionFor(K key) => _sessions[key];

  /// 对齐到「此刻在屏的页」[surfaces]。
  void sync(Iterable<LookupEventSurface<K>> surfaces) {
    final Map<K, LookupEventSurface<K>> live = <K, LookupEventSurface<K>>{
      for (final LookupEventSurface<K> s in surfaces) s.key: s,
    };
    final List<K> gone = <K>[
      for (final K k in _sessions.keys)
        if (!live.containsKey(k)) k,
    ];
    for (final K k in gone) {
      unawaited(_sessions.remove(k)!.end());
    }
    _skipped.removeWhere((K k, _) => !live.containsKey(k));
    for (final LookupEventSurface<K> s in live.values) {
      final LookupEventSession? open = _sessions[s.key];
      if (open != null) {
        if (!identical(open.result, s.result)) open.updateResult(s.result);
        continue;
      }
      if (identical(_skipped[s.key], s.result)) continue;
      final LookupEventSession? started = _recorder.begin(
        source: s.source,
        result: s.result,
        sentence: s.sentence,
      );
      if (started == null) {
        _skipped[s.key] = s.result;
      } else {
        _skipped.remove(s.key);
        _sessions[s.key] = started;
      }
    }
  }

  /// [key] 这一页收下了一张卡（这一页没有进行中的查词时无效）。
  void noteMined(K key, LookupMinedCard card) =>
      _sessions[key]?.noteMined(card);

  /// 全部结束（表面关掉 / 销毁）。
  void endAll() => sync(const <Never>[]);
}
