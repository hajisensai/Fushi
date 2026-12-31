import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/source_review_draft_store.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/mining/popup_mine_task.dart';
import 'package:fushi/src/anki/source_review_session.dart';
import 'package:fushi/src/pages/implementations/reader_fushi/controllers/reader_mining_controller.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_audio/fushi_audio.dart';

/// 回看会话只用到 isReview / continueReading / 监听；仓库不会被调用。
class _UnusedRepository implements BaseAnkiRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

FavoriteSentence _fav(String text, int section) => FavoriteSentence(
  text: text,
  bookTitle: 'book',
  createdAt: DateTime(2026),
  bookKey: 'book',
  sectionIndex: section,
);

SourceReviewSession _session() => SourceReviewSession(
  link: CardSourceLink(
    kind: CardSourceKind.book,
    uid: 'book-uid',
    sourceId: '00112233-4455-4677-8899-aabbccddeeff',
    chapterIndex: 1,
    charOffset: 3,
  ),
  repository: _UnusedRepository(),
  draftStore: SourceReviewDraftStore(Directory.systemTemp),
);

void main() {
  group('收藏句缓存', () {
    test('并发请求共用一次读库，之后走缓存；作废后重读', () async {
      int loads = 0;
      final Completer<List<FavoriteSentence>> gate =
          Completer<List<FavoriteSentence>>();
      final ReaderMiningController mining = ReaderMiningController(
        loadFavorites: () {
          loads++;
          return loads == 1
              ? gate.future
              : Future<List<FavoriteSentence>>.value(<FavoriteSentence>[]);
        },
      );
      final Future<List<FavoriteSentence>> a = mining.favoritesForBook();
      final Future<List<FavoriteSentence>> b = mining.favoritesForBook();
      gate.complete(<FavoriteSentence>[_fav('x', 0), _fav('y', 2)]);
      expect((await a).length, 2);
      expect((await b).length, 2);
      expect(loads, 1);
      expect((await mining.favoritesForBook()).length, 2);
      expect(loads, 1);

      mining.invalidateFavorites();
      expect(await mining.favoritesForBook(), isEmpty);
      expect(loads, 2);
    });

    test('按章过滤', () async {
      final ReaderMiningController mining = ReaderMiningController(
        loadFavorites: () async => <FavoriteSentence>[
          _fav('a', 0),
          _fav('b', 1),
          _fav('c', 1),
        ],
      );
      final List<FavoriteSentence> section1 = await mining.favoritesForSection(
        1,
      );
      expect(section1.map((FavoriteSentence s) => s.text), <String>['b', 'c']);
      expect(await mining.favoritesForSection(5), isEmpty);
    });

    test('读库失败不留下坏的在飞 Future，下次重试', () async {
      int loads = 0;
      final ReaderMiningController mining = ReaderMiningController(
        loadFavorites: () async {
          loads++;
          if (loads == 1) throw StateError('db');
          return <FavoriteSentence>[_fav('a', 0)];
        },
      );
      await expectLater(mining.favoritesForBook(), throwsStateError);
      expect((await mining.favoritesForBook()).length, 1);
    });
  });

  test('制卡串行队列：第二张等第一张完成', () async {
    final ReaderMiningController mining = ReaderMiningController(
      loadFavorites: () async => <FavoriteSentence>[],
    );
    final List<String> log = <String>[];
    final Completer<void> first = Completer<void>();
    final Future<int> a = mining.enqueueMining(() async {
      log.add('a-start');
      await first.future;
      log.add('a-end');
      return 1;
    });
    final Future<int> b = mining.enqueueMining(() async {
      log.add('b-start');
      return 2;
    });
    await Future<void>.delayed(Duration.zero);
    expect(log, <String>['a-start']);
    first.complete();
    expect(await a, 1);
    expect(await b, 2);
    expect(log, <String>['a-start', 'a-end', 'b-start']);
  });

  test('入队即接收，前一张仍在写入时关闭弹窗也保留两次的草稿、音频与媒体请求', () async {
    final ReaderMiningController mining = ReaderMiningController(
      loadFavorites: () async => <FavoriteSentence>[],
    );
    addTearDown(mining.dispose);
    final Completer<void> gate = Completer<void>();
    final Completer<void> firstStarted = Completer<void>();
    final List<int> accepted = <int>[];
    final List<int> media = <int>[];
    int generation = 0;
    Future<String> submit(int id) {
      generation = id;
      mining.draft.setContext(
        prev: <MiningDraftSentence>[
          MiningDraftSentence(
            sentence: 'before $id',
            audioRange: AudioPlaybackRange(
              audioFileIndex: id,
              startMs: id * 100,
              endMs: id * 100 + 30,
            ),
          ),
        ],
      );
      mining.draft.editSentence(
        slot: SentenceContextSlot.current,
        index: 0,
        text: 'edited $id',
      );
      return PopupMineTask.withBridge<String>(
        onOwned: () {},
        write: () async {
          media.add(id);
        },
        dispatch: () =>
            PopupMineTask(
              isCurrent: () => generation == id,
              onAccepted: () {
                accepted.add(id);
                mining.draft.clear();
              },
            ).run(() {
              final String sentence = mining.draft.composeText('original');
              final AudioPlaybackRange? range = mining.draft.composeAudioRange(
                AudioPlaybackRange(
                  audioFileIndex: id,
                  startMs: id * 100 + 40,
                  endMs: id * 100 + 70,
                ),
              );
              return mining.enqueueMining(() async {
                if (id == 1) {
                  firstStarted.complete();
                  await gate.future;
                }
                await PopupMineTask.mediaReady();
                return '$sentence ${range!.audioFileIndex}:${range.startMs}-${range.endMs}';
              }, onAccepted: PopupMineTask.accept);
            }),
      );
    }

    final Future<String> first = submit(1);
    expect(accepted, <int>[1]);
    await firstStarted.future;
    final Future<String> second = submit(2);
    expect(gate.isCompleted, isFalse);
    expect(accepted, <int>[1, 2]);
    expect(media, isEmpty);
    generation = 3;
    mining.draft.editSentence(
      slot: SentenceContextSlot.current,
      index: 0,
      text: 'third',
    );
    gate.complete();
    expect(await first, 'before 1\nedited 1 1:100-170');
    expect(await second, 'before 2\nedited 2 2:200-270');
    expect(accepted, <int>[1, 2]);
    expect(media, <int>[1, 2]);
    expect(mining.draft.composeText('original'), 'third');
  });

  group('卡片来源回看会话', () {
    test('没有会话：不生效、横幅不占位', () {
      final ReaderMiningController mining = ReaderMiningController(
        loadFavorites: () async => <FavoriteSentence>[],
      );
      mining.attachReview(null, onChanged: (bool _) => fail('不该通知'));
      expect(mining.review, isNull);
      expect(mining.reviewActive, isFalse);
      expect(mining.reviewBannerInset, 0);
      mining.dispose();
      expect(mining.reviewActive, isFalse);
    });

    test('回看转继续阅读时通知 ended，之后的变化不再算 ended', () {
      final SourceReviewSession session = _session();
      addTearDown(session.dispose);
      final ReaderMiningController mining = ReaderMiningController(
        loadFavorites: () async => <FavoriteSentence>[],
      );
      final List<bool> events = <bool>[];
      mining.attachReview(session, onChanged: events.add);
      expect(mining.reviewActive, isTrue);
      expect(mining.reviewBannerInset, SourceReviewBanner.regularContentHeight);

      session.continueReading();
      expect(mining.reviewActive, isFalse);
      expect(events, <bool>[true]);
      // 会话还在（横幅仍占位），只是不再是回看态。
      expect(mining.reviewBannerInset, SourceReviewBanner.regularContentHeight);

      mining.dispose();
      expect(mining.reviewActive, isFalse);
    });

    test('关页定格关闭那一刻的回看态，并脱开监听', () {
      final SourceReviewSession session = _session();
      addTearDown(session.dispose);
      final ReaderMiningController mining = ReaderMiningController(
        loadFavorites: () async => <FavoriteSentence>[],
      );
      final List<bool> events = <bool>[];
      mining.attachReview(session, onChanged: events.add);
      mining.dispose();
      session.continueReading();
      expect(events, isEmpty);
      expect(mining.reviewActive, isTrue, reason: '关页后迟到的写回仍按回看处理');
    });

    test('横幅高度变了才返回 true', () {
      final ReaderMiningController mining = ReaderMiningController(
        loadFavorites: () async => <FavoriteSentence>[],
      );
      expect(
        mining.adoptReviewBannerHeight(SourceReviewBanner.regularContentHeight),
        isFalse,
      );
      expect(mining.adoptReviewBannerHeight(48), isTrue);
      expect(mining.adoptReviewBannerHeight(48), isFalse);
      expect(mining.reviewBannerInset, 0, reason: '没有会话时横幅不占位');
    });
  });
}
