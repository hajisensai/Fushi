import 'dart:async';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/srs/lookup_event_recorder.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';

/// 查词事件记录器（spec 2026-12-11「实现契约 B」）：停留、制卡关联、来源、空结果不记、词键规范化、
/// 以及弹窗栈 controller 这个收口按栈变化推导打开 / 换词 / 关闭。
final class _FakeClock implements LookupEventClock {
  int wall = 1_700_000_000_000;
  int mono = 0;

  void advance(int ms) {
    wall += ms;
    mono += ms;
  }

  @override
  int wallMs() => wall;

  @override
  int monotonicMs() => mono;
}

typedef _Written = ({SrsLookupEvent event, int? handle});

DictionaryEntry _entry(String dict, String word, String reading) =>
    DictionaryEntry(dictionaryName: dict, word: word, reading: reading);

DictionarySearchResult _result(String term, List<DictionaryEntry> entries) =>
    DictionarySearchResult(searchTerm: term, entries: entries);

void main() {
  late _FakeClock clock;
  late List<_Written> written;
  late List<Object> errors;
  late LookupEventRecorder recorder;
  int ids = 0;

  setUp(() {
    clock = _FakeClock();
    written = <_Written>[];
    errors = <Object>[];
    recorder =
        LookupEventRecorder(
          clock: clock,
          newId: (int nowMs) => 'id-${ids++}',
          onError: (String where, Object error, StackTrace stack) =>
              errors.add(error),
        )..attachSink((SrsLookupEvent event, {int? minedNoteHandle}) async {
          written.add((event: event, handle: minedNoteHandle));
        });
  });

  final DictionarySearchResult taberu = _result('食べる', <DictionaryEntry>[
    _entry('大辞林', '食べる', 'たべる'),
    _entry('JMdict (English)', '食べる', 'たべる'),
    _entry('大辞林', '食べる', 'くべる'),
  ]);

  group('LookupEventRecorder / LookupEventSession', () {
    test('打开到关闭的单调时钟差是停留；时刻取打开时的墙钟；来源原样', () async {
      final int openedAt = clock.wall;
      final LookupEventSession s = recorder.begin(
        source: SrsLookupSource.video,
        result: taberu,
      )!;
      clock.advance(1234);
      await s.end();
      expect(written, hasLength(1));
      final SrsLookupEvent e = written.single.event;
      expect(e.dwellMs, 1234);
      expect(e.atMs, openedAt);
      expect(e.source, SrsLookupSource.video);
      expect(e.id, 'id-0');
      expect(e.cardId, isNull);
      expect(written.single.handle, isNull);
    });

    test('end 幂等：只写一条', () async {
      final LookupEventSession s = recorder.begin(
        source: SrsLookupSource.reader,
        result: taberu,
      )!;
      await s.end();
      await s.end();
      expect(written, hasLength(1));
    });

    test('没有词条的结果不开查词、不写', () async {
      expect(
        recorder.begin(
          source: SrsLookupSource.reader,
          result: _result('ｘ', const <DictionaryEntry>[]),
        ),
        isNull,
      );
      expect(
        recorder.begin(
          source: SrsLookupSource.reader,
          result: _result('ｘ', <DictionaryEntry>[_entry('d', '  ', 'x')]),
        ),
        isNull,
        reason: '只有空词头的词条也不算查到',
      );
      await recorder.recordInstant(
        source: SrsLookupSource.other,
        result: _result('ｘ', const <DictionaryEntry>[]),
      );
      expect(written, isEmpty);
    });

    test('同步制卡：回包句柄随事件交给写入端；只认第一张卡；词键取制卡的那个词条', () async {
      final LookupEventSession s = recorder.begin(
        source: SrsLookupSource.reader,
        result: taberu,
      )!;
      s.noteMined(
        const LookupMinedCard(headword: '食べる', reading: 'くべる', noteHandle: 42),
      );
      s.noteMined(
        const LookupMinedCard(headword: '食べる', reading: 'たべる', noteHandle: 43),
      );
      await s.end();
      expect(written.single.handle, 42);
      expect(written.single.event.headword, '食べる');
      expect(written.single.event.reading, 'くべる');
      expect(
        written.single.event.keySource,
        SrsLookupKeySource.local,
        reason: 'くべる 在结果里没有 JMdict 词条',
      );
      expect(written.single.event.candidates, <SrsLookupKey>[
        (headword: '食べる', reading: 'たべる'),
      ]);
    });

    test('后台制卡：等落地拿句柄再写；落地失败不关联、错误留痕', () async {
      final Completer<int?> landed = Completer<int?>();
      final LookupEventSession s = recorder.begin(
        source: SrsLookupSource.galgame,
        result: taberu,
      )!;
      s.noteMined(
        LookupMinedCard(
          headword: '食べる',
          reading: 'たべる',
          landedNoteHandle: landed.future,
        ),
      );
      clock.advance(500);
      final Future<void> ending = s.end();
      await Future<void>.delayed(Duration.zero);
      expect(written, isEmpty, reason: '落地前不写');
      clock.advance(10_000);
      landed.complete(77);
      await ending;
      expect(written.single.handle, 77);
      expect(written.single.event.dwellMs, 500, reason: '停留按关闭那一刻算，不含等落地');

      final LookupEventSession failed = recorder.begin(
        source: SrsLookupSource.galgame,
        result: taberu,
      )!;
      failed.noteMined(
        LookupMinedCard(
          headword: '食べる',
          reading: 'たべる',
          landedNoteHandle: Future<int?>.error(StateError('disk full')),
        ),
      );
      await failed.end();
      expect(written.last.handle, isNull);
      expect(errors.single, isA<StateError>());
    });

    test('写入端失败只记错误，不抛给查词表面', () async {
      recorder.attachSink((SrsLookupEvent event, {int? minedNoteHandle}) {
        throw StateError('locked');
      });
      await recorder
          .begin(source: SrsLookupSource.global, result: taberu)!
          .end();
      expect(errors.single, isA<StateError>());
    });

    test('没接写入端时不写也不报错', () async {
      recorder.attachSink(null);
      await recorder
          .begin(source: SrsLookupSource.global, result: taberu)!
          .end();
      expect(written, isEmpty);
      expect(errors, isEmpty);
    });

    test('recordInstant：停留 0', () async {
      await recorder.recordInstant(
        source: SrsLookupSource.other,
        result: taberu,
      );
      expect(written.single.event.dwellMs, 0);
      expect(written.single.event.source, SrsLookupSource.other);
    });
  });

  group('lookupEventKeyFor：词键规范到 JMdict', () {
    test('排第一的本机词条与 JMdict 同词头同读音 → jmdict，其余进候选', () {
      final LookupEventKey key = lookupEventKeyFor(taberu)!;
      expect(key.headword, '食べる');
      expect(key.reading, 'たべる');
      expect(key.keySource, SrsLookupKeySource.jmdict);
      expect(key.candidates, <SrsLookupKey>[(headword: '食べる', reading: 'くべる')]);
    });

    test('读音平片假名不同 / 本机词条没写读音：取 JMdict 那条的读音', () {
      final LookupEventKey kata = lookupEventKeyFor(
        _result('ねこ', <DictionaryEntry>[
          _entry('local', '猫', 'ネコ'),
          _entry('Jitendex', '猫', 'ねこ'),
        ]),
      )!;
      expect((kata.headword, kata.reading), ('猫', 'ねこ'));
      expect(kata.keySource, SrsLookupKeySource.jmdict);
      expect(kata.candidates, isEmpty);

      final LookupEventKey bare = lookupEventKeyFor(
        _result('すし', <DictionaryEntry>[
          _entry('local', 'すし', ''),
          _entry('JMdict', 'すし', 'すし'),
        ]),
      )!;
      expect((bare.headword, bare.reading), ('すし', 'すし'));
      expect(bare.keySource, SrsLookupKeySource.jmdict);
    });

    test('没有 JMdict 词条 → local，记本机结果', () {
      final LookupEventKey key = lookupEventKeyFor(
        _result('x', <DictionaryEntry>[_entry('大辞林', '行く', 'いく')]),
      )!;
      expect(key.keySource, SrsLookupKeySource.local);
      expect((key.headword, key.reading), ('行く', 'いく'));
    });

    test('候选去重并封顶 $kLookupEventMaxCandidates', () {
      final LookupEventKey key = lookupEventKeyFor(
        _result('x', <DictionaryEntry>[
          for (int i = 0; i < 600; i++) _entry('d', 'w${i ~/ 2}', 'r'),
        ]),
      )!;
      expect(key.candidates, hasLength(kLookupEventMaxCandidates));
      expect(key.candidates.toSet(), hasLength(kLookupEventMaxCandidates));
      expect(key.candidates.first, (headword: 'w1', reading: 'r'));
    });
  });

  group('lookupEventContextFor', () {
    LookupSentence from(String s, [int? ms]) => (sentence: s, shownMs: ms);

    test('查词串从点中处起，可能取到句尾之后：起点能定出来', () {
      expect(
        lookupEventContextFor(from('鯨を食べた。', 900), '食べた。次の文', matchedLength: 3),
        const SrsLookupContext(sentence: '鯨を食べた。', offset: 2, shownMs: 900),
      );
    });

    test('只重合句尾几个字、装不下命中的词：是另输的词，不记', () {
      expect(lookupEventContextFor(from('犬だ'), 'だれ', matchedLength: 2), isNull);
      expect(
        lookupEventContextFor(from('犬だ'), 'だれ', matchedLength: 1),
        const SrsLookupContext(sentence: '犬だ', offset: 1),
        reason: '命中的词整个在句里，后面的字是句外多取的',
      );
      expect(
        lookupEventContextFor(from('犬だ'), 'だれ', matchedLength: 0),
        isNull,
        reason: '不知道命中多长就不认越过句尾的',
      );
    });

    test('句里不止一处：不猜起点', () {
      expect(
        lookupEventContextFor(from('犬と犬'), '犬', matchedLength: 1),
        const SrsLookupContext(sentence: '犬と犬'),
      );
    });

    test('对不上的句子（另输的词）、过长的文本、没有句子：不记', () {
      expect(
        lookupEventContextFor(from('鯨を見た'), '猫', matchedLength: 1),
        isNull,
      );
      expect(
        lookupEventContextFor(
          from('猫' * (kLookupEventMaxSentence + 1)),
          '猫',
          matchedLength: 1,
        ),
        isNull,
      );
      expect(lookupEventContextFor(null, '猫', matchedLength: 1), isNull);
    });
  });

  group('LookupEventSessionSet', () {
    test('新键开、消失的键结束、同键换结果是同一次查词（加载更多）', () async {
      final LookupEventSessionSet<int> set = LookupEventSessionSet<int>(
        recorder: recorder,
      );
      set.sync(<LookupEventSurface<int>>[
        (
          key: 1,
          source: SrsLookupSource.reader,
          result: taberu,
          sentence: null,
        ),
      ]);
      clock.advance(100);
      final DictionarySearchResult more = _result('食べる', <DictionaryEntry>[
        ...taberu.entries,
        _entry('大辞林', '食む', 'はむ'),
      ]);
      set.sync(<LookupEventSurface<int>>[
        (key: 1, source: SrsLookupSource.reader, result: more, sentence: null),
      ]);
      expect(set.sessions, hasLength(1));
      clock.advance(100);
      set.sync(const <LookupEventSurface<int>>[]);
      await Future<void>.delayed(Duration.zero);
      expect(written, hasLength(1));
      expect(written.single.event.dwellMs, 200);
      expect(
        written.single.event.candidates,
        contains((headword: '食む', reading: 'はむ')),
        reason: '候选按最新结果算',
      );
    });

    test('原句按打开那一刻记：之后宿主换句、换结果都不改它', () async {
      final LookupEventSessionSet<int> set = LookupEventSessionSet<int>(
        recorder: recorder,
      );
      String current = '魚を${taberu.searchTerm}';
      void sync() => set.sync(<LookupEventSurface<int>>[
        (
          key: 1,
          source: SrsLookupSource.video,
          result: taberu,
          sentence: () => (sentence: current, shownMs: 1500),
        ),
      ]);
      sync();
      final String opened = current;
      current = '次の句';
      sync();
      set.endAll();
      await Future<void>.delayed(Duration.zero);
      expect(
        written.single.event.context,
        SrsLookupContext(sentence: opened, offset: 2, shownMs: 1500),
      );
    });

    test('空结果的键不开查词，之后换成有词条的结果再开', () async {
      final LookupEventSessionSet<int> set = LookupEventSessionSet<int>(
        recorder: recorder,
      );
      final DictionarySearchResult empty = _result(
        'x',
        const <DictionaryEntry>[],
      );
      set.sync(<LookupEventSurface<int>>[
        (key: 1, source: SrsLookupSource.reader, result: empty, sentence: null),
      ]);
      expect(set.sessions, isEmpty);
      set.sync(<LookupEventSurface<int>>[
        (
          key: 1,
          source: SrsLookupSource.reader,
          result: taberu,
          sentence: null,
        ),
      ]);
      expect(set.sessions, hasLength(1));
      set.noteMined(
        1,
        const LookupMinedCard(headword: '食べる', reading: 'たべる', noteHandle: 9),
      );
      set.endAll();
      await Future<void>.delayed(Duration.zero);
      expect(written.single.handle, 9);
    });
  });

  group('DictionaryPopupController 收口', () {
    DictionaryPopupEntry open(DictionaryPopupController c, String term) =>
        c.beginTop(
          term: term,
          rect: Rect.zero,
          reuseWarmSlot: false,
          replaceStack: false,
          visible: true,
        );

    test('填结果开查词；原地跳转换词 = 关旧开新；关栈写事件；来源取 controller', () async {
      final DictionaryPopupController c = DictionaryPopupController(
        lowMemory: false,
        lookupSource: SrsLookupSource.srsReview,
        lookupRecorder: recorder,
      );
      final DictionaryPopupEntry e = open(c, '食べる');
      expect(c.debugLookupSessions, isEmpty, reason: '搜索中没有结果');
      c.fillResult(e, result: taberu, allLoaded: true);
      expect(c.debugLookupSessions, hasLength(1));
      clock.advance(300);
      final DictionaryPopupLookup firstLookup = c.lookupOf(e);
      c.noteLookupMined(
        firstLookup,
        const LookupMinedCard(headword: '食べる', reading: 'たべる', noteHandle: 5),
      );
      expect(
        c.navigateInPlace(
          e,
          term: '猫',
          result: _result('猫', <DictionaryEntry>[_entry('d', '猫', 'ねこ')]),
          allLoaded: true,
          scrollTop: 0,
        ),
        isTrue,
      );
      await Future<void>.delayed(Duration.zero);
      expect(written, hasLength(1), reason: '换词结束上一次查词');
      expect(written.single.event.headword, '食べる');
      expect(written.single.event.source, SrsLookupSource.srsReview);
      expect(written.single.event.dwellMs, 300);
      expect(written.single.handle, 5);
      expect(c.debugLookupSessions, hasLength(1));

      // 换词之后才落地的卡属于上一次查词，不能记到同一层的新词头上。
      c.noteLookupMined(
        firstLookup,
        const LookupMinedCard(headword: '食べる', reading: 'たべる', noteHandle: 6),
      );
      expect(c.debugLookupSessions.single.minedCard, isNull);

      clock.advance(50);
      c.dismissAt(0);
      await Future<void>.delayed(Duration.zero);
      expect(written, hasLength(2));
      expect(written.last.event.headword, '猫');
      expect(written.last.event.dwellMs, 50);
      expect(written.last.handle, isNull, reason: '制卡只关联到制卡那一页');
      c.dispose();
    });

    test('宿主销毁时还开着的查词写事件；不给来源的 controller 不记', () async {
      final DictionaryPopupController c = DictionaryPopupController(
        lowMemory: false,
        lookupSource: SrsLookupSource.reader,
        lookupRecorder: recorder,
      );
      c.fillResult(open(c, '食べる'), result: taberu, allLoaded: true);
      c.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(written, hasLength(1));

      final DictionaryPopupController silent = DictionaryPopupController(
        lowMemory: false,
        lookupRecorder: recorder,
      );
      silent.fillResult(open(silent, '食べる'), result: taberu, allLoaded: true);
      expect(silent.debugLookupSessions, isEmpty);
      silent.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(written, hasLength(1));
    });
  });
}
