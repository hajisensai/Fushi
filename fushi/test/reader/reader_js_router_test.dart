import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_js_event.dart';
import 'package:fushi/src/reader/reader_js_router.dart';

/// [ReaderJsRouter]：阅读器 WebView → Dart 事件的唯一落地点。
///
/// * 文档身份：只放行当前文档（信封 doc）的事件；被替换的文档晚到的事件丢弃，同一文档内
///   导航（信封 gen 变、doc 不变）的事件照常放行。
/// * 悬停查词背压：页面处理完悬停查词后（成功 / 失败 / 异常）由 router 对发出它的 WebView
///   释放 `__fushiHoverLookupSettled(seq)`，正文与歌词同一份。
void main() {
  Map<String, Object> env(int doc, int gen) => <String, Object>{
    'doc': doc,
    'gen': gen,
  };

  String hoverPayload({required bool fromHover, Object? seq = 3}) =>
      jsonEncode(<String, Object?>{
        'text': '猫',
        'sentence': '吾輩は猫である。',
        'fromHover': fromHover,
        if (seq != null) 'selectedSeq': seq,
      });

  ({ReaderJsRouter router, List<ReaderJsEvent> events, List<String> evals})
  harness({
    ReaderJsSurface surface = ReaderJsSurface.body,
    FutureOr<Object?> Function(ReaderJsEvent event)? onEvent,
  }) {
    final List<ReaderJsEvent> events = <ReaderJsEvent>[];
    final List<String> evals = <String>[];
    final ReaderJsRouter router = ReaderJsRouter(
      surface,
      onEvent: (ReaderJsEvent event) {
        events.add(event);
        return onEvent?.call(event);
      },
    );
    return (router: router, events: events, evals: evals);
  }

  Future<Object?> send(
    ReaderJsRouter router,
    List<String> evals,
    String name,
    List<dynamic> args,
  ) async => router.dispatch(
    name,
    args,
    evaluate: (String source) async => evals.add(source),
  );

  group('文档身份', () {
    test('当前文档的事件放行；被替换的文档晚到的事件丢弃', () async {
      final h = harness();
      final int first = h.router.beginDocument();
      await send(h.router, h.evals, 'onReaderScroll', <dynamic>[env(first, 1)]);
      expect(h.events, hasLength(1));
      expect(h.events.single, isA<ReaderScrolled>());

      final int second = h.router.beginDocument();
      expect(second, isNot(first));
      // 旧文档晚到的回执 / 手势：结构上进不来。
      await send(h.router, h.evals, 'onRestoreComplete', <dynamic>[
        null,
        1,
        env(first, 1),
      ]);
      await send(h.router, h.evals, 'onBoundarySwipe', <dynamic>[
        'forward',
        env(first, 1),
      ]);
      expect(h.events, hasLength(1));

      await send(h.router, h.evals, 'onRestoreComplete', <dynamic>[
        null,
        2,
        env(second, 2),
      ]);
      expect(h.events, hasLength(2));
      final ReaderRestoreComplete receipt =
          h.events.last as ReaderRestoreComplete;
      expect(receipt.generation, 2, reason: '代次取自信封');
    });

    test('同一文档内导航（gen 变、doc 不变）的事件不丢', () async {
      final h = harness();
      final int doc = h.router.beginDocument();
      await send(h.router, h.evals, 'onSeamlessChapterActivated', <dynamic>[
        4,
        3,
        1,
        env(doc, 10),
      ]);
      // 无缝换章 ack 之后引擎用新代次上报：同一 doc，照常放行。
      await send(h.router, h.evals, 'onReaderScroll', <dynamic>[env(doc, 11)]);
      await send(h.router, h.evals, 'onRestoreFailed', <dynamic>[
        'boom',
        11,
        env(doc, 11),
      ]);
      expect(h.events.map((ReaderJsEvent e) => e.runtimeType), <Type>[
        ReaderSeamlessChapterActivated,
        ReaderScrolled,
        ReaderRestoreFailed,
      ]);
      expect((h.events.last as ReaderRestoreFailed).generation, 11);
    });

    test('退役后一律丢弃，直到下一份文档', () async {
      final h = harness(surface: ReaderJsSurface.lyrics);
      final int doc = h.router.beginDocument();
      h.router.retireDocument();
      expect(h.router.currentDocument, isNull);
      await send(h.router, h.evals, 'onLyricsVisible', <dynamic>[env(doc, 1)]);
      expect(h.events, isEmpty);
      final int next = h.router.beginDocument();
      await send(h.router, h.evals, 'onLyricsVisible', <dynamic>[env(next, 1)]);
      expect(h.events.single, isA<LyricsVisible>());
    });

    test('没有信封 / 信封不合法的消息丢弃', () async {
      final h = harness();
      final int doc = h.router.beginDocument();
      await send(h.router, h.evals, 'onReaderScroll', <dynamic>[]);
      await send(h.router, h.evals, 'onSwipe', <dynamic>['left']);
      await send(h.router, h.evals, 'onSwipe', <dynamic>[
        'left',
        <String, Object>{'doc': doc},
      ]);
      expect(h.events, isEmpty);
    });

    test('参数不合法的事件丢弃，不交给页面', () async {
      final h = harness();
      final int doc = h.router.beginDocument();
      await send(h.router, h.evals, 'onSwipe', <dynamic>[env(doc, 1)]);
      await send(h.router, h.evals, 'onTextSelected', <dynamic>[
        'not json',
        env(doc, 1),
      ]);
      expect(h.events, isEmpty);
    });

    test('返回值原样交回 JS（鼠标按住连发靠它停）', () async {
      final h = harness(onEvent: (ReaderJsEvent e) => false);
      final int doc = h.router.beginDocument();
      expect(
        await send(h.router, h.evals, 'onReaderMouseHoldRepeat', <dynamic>[
          1,
          env(doc, 1),
        ]),
        isFalse,
      );
    });
  });

  group('悬停查词背压（正文与歌词同一份）', () {
    for (final ReaderJsSurface surface in ReaderJsSurface.values) {
      test('${surface.name}：页面处理完悬停查词后按序号释放', () async {
        final Completer<void> lookup = Completer<void>();
        final h = harness(
          surface: surface,
          onEvent: (ReaderJsEvent e) => lookup.future,
        );
        final int doc = h.router.beginDocument();
        final Future<Object?> done = send(
          h.router,
          h.evals,
          'onTextSelected',
          <dynamic>[hoverPayload(fromHover: true, seq: 3), env(doc, 1)],
        );
        await Future<void>.delayed(Duration.zero);
        expect(h.evals, isEmpty, reason: '查词还没处理完，不能提前释放');
        lookup.complete();
        await done;
        await Future<void>.delayed(Duration.zero);
        expect(h.evals, <String>[ReaderJsRouter.hoverLookupSettledScript(3)]);
        final ReaderTextSelected event = h.events.single as ReaderTextSelected;
        expect(event.hoverSeq, 3);
        expect(event.selection.text, '猫');
      });
    }

    test('页面处理抛错也释放', () async {
      final h = harness(
        onEvent: (ReaderJsEvent e) async => throw StateError('lookup failed'),
      );
      final int doc = h.router.beginDocument();
      await send(h.router, h.evals, 'onTextSelected', <dynamic>[
        hoverPayload(fromHover: true, seq: 8),
        env(doc, 1),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(h.evals, <String>[ReaderJsRouter.hoverLookupSettledScript(8)]);
    });

    test('点按查词 / 没有合法序号不释放', () async {
      final h = harness();
      final int doc = h.router.beginDocument();
      for (final String payload in <String>[
        hoverPayload(fromHover: false, seq: 3),
        hoverPayload(fromHover: true, seq: null),
        hoverPayload(fromHover: true, seq: 0),
        hoverPayload(fromHover: true, seq: 1.5),
        hoverPayload(fromHover: true, seq: '3'),
      ]) {
        await send(h.router, h.evals, 'onTextSelected', <dynamic>[
          payload,
          env(doc, 1),
        ]);
      }
      await Future<void>.delayed(Duration.zero);
      expect(h.events, hasLength(5));
      expect(h.evals, isEmpty);
    });

    test('过期文档的悬停查词不交给页面也不释放（那份文档已被替换）', () async {
      final h = harness();
      final int stale = h.router.beginDocument();
      h.router.beginDocument();
      await send(h.router, h.evals, 'onTextSelected', <dynamic>[
        hoverPayload(fromHover: true),
        env(stale, 1),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(h.events, isEmpty);
      expect(h.evals, isEmpty);
    });
  });

  group('登记表', () {
    test('wire 名唯一；每个表面只注册属于它的事件', () {
      final List<String> names = ReaderJsEvent.specs
          .map((ReaderJsEventSpec s) => s.name)
          .toList();
      expect(names.toSet(), hasLength(names.length));
      expect(
        ReaderJsEvent.specsFor(
          ReaderJsSurface.lyrics,
        ).map((ReaderJsEventSpec s) => s.name).toSet(),
        <String>{
          'onTextSelected',
          'onSelectionMenu',
          'onShiftHover',
          'onTapEmpty',
          'onReaderMouseHoldRepeat',
          'onLyricsTapEmpty',
          'onLyricsPointerSeek',
          'onLyricsFollowResume',
          'onLyricsKey',
          'onLyricsCueTap',
          'onLyricsReady',
          'onLyricsEdge',
          'onLyricsBrowse',
          'onLyricsVisible',
          'onLyricsBrowseDiag',
        },
      );
      expect(ReaderJsEvent.specsFor(ReaderJsSurface.body), hasLength(33));
    });

    test('onTextMapMismatch 解出四个总数（期望 / 遍历各两个）与遍历名', () async {
      final h = harness();
      final int doc = h.router.beginDocument();
      await send(h.router, h.evals, 'onTextMapMismatch', <dynamic>[
        6,
        5,
        8,
        9,
        'vn-source',
        env(doc, 1),
      ]);
      final ReaderTextMapMismatch event =
          h.events.single as ReaderTextMapMismatch;
      expect(event.traversal, 'vn-source');
      expect(event.expectedStudyUnits, 6);
      expect(event.actualStudyUnits, 5);
      expect(event.expectedMatchableLength, 8);
      expect(event.actualMatchableLength, 9);
    });

    test('另一个表面的事件在这个表面上不存在', () async {
      final h = harness();
      final int doc = h.router.beginDocument();
      expect(
        await send(h.router, h.evals, 'onLyricsVisible', <dynamic>[
          env(doc, 1),
        ]),
        isNull,
      );
      expect(h.events, isEmpty);
    });
  });
}
