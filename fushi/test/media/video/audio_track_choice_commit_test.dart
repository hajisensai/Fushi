import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/audio_track_choice_commit.dart';

void main() {
  late AudioTrackChoiceCommit commit;
  late List<String> saved;
  late List<Object> failures;

  setUp(() {
    commit = AudioTrackChoiceCommit();
    saved = <String>[];
    failures = <Object>[];
  });

  Future<AudioTrackChoiceOutcome> choose(
    String id,
    Completer<void> native, {
    String? current,
    bool Function()? episodeCurrent,
    bool outcomeKnown = true,
  }) => commit.choose(
    trackId: id,
    current: current,
    isEpisodeCurrent: episodeCurrent ?? () => true,
    apply: () => native.future,
    persist: () async => saved.add(id),
    outcomeKnown: () => outcomeKnown,
    onFailure: (Object error, StackTrace _) => failures.add(error),
  );

  test('切上了才落库；失败不落库并退回原来那条', () async {
    final Completer<void> ok = Completer<void>();
    final Future<AudioTrackChoiceOutcome> first = choose('a', ok);
    await pumpEventQueue();
    expect(saved, isEmpty);
    ok.complete();
    expect(await first, (applied: true, effectiveTrackId: 'a'));
    expect(saved, <String>['a']);

    final Completer<void> bad = Completer<void>()..completeError('no');
    expect(await choose('b', bad, current: 'a'), (
      applied: false,
      effectiveTrackId: 'a',
    ));
    expect(saved, <String>['a']);
    expect(failures, <Object>['no']);
  });

  test('连选两条：前一条切上、后一条失败，退回并记住前一条', () async {
    final Completer<void> a = Completer<void>();
    final Completer<void> b = Completer<void>();
    final Future<AudioTrackChoiceOutcome> first = choose('a', a, current: '0');
    final Future<AudioTrackChoiceOutcome> second = choose('b', b, current: 'a');
    a.complete();
    await first;
    expect(saved, isEmpty, reason: '已经被顶掉，等后一条的结果');
    b.completeError('no');
    expect(await second, (applied: false, effectiveTrackId: 'a'));
    expect(saved, <String>['a']);
  });

  test('连选两条都失败：退回最初那条，不落库', () async {
    final Completer<void> a = Completer<void>();
    final Completer<void> b = Completer<void>();
    final Future<AudioTrackChoiceOutcome> first = choose('a', a, current: '0');
    final Future<AudioTrackChoiceOutcome> second = choose('b', b, current: 'a');
    a.completeError('no');
    await first;
    b.completeError('no');
    expect(await second, (applied: false, effectiveTrackId: '0'));
    expect(saved, isEmpty);
  });

  test('换了集：上一集在途的选择自己落库，不参与这一集的退回', () async {
    bool firstCurrent = true;
    final Completer<void> a = Completer<void>();
    final Completer<void> b = Completer<void>();
    final Future<AudioTrackChoiceOutcome> first = choose(
      'a',
      a,
      current: '0',
      episodeCurrent: () => firstCurrent,
    );
    firstCurrent = false;
    final Future<AudioTrackChoiceOutcome> second = choose('b', b, current: '9');
    a.complete();
    await first;
    expect(saved, <String>['a']);
    b.completeError('no');
    expect(await second, (applied: false, effectiveTrackId: '9'));
  });

  test('播放器已被换掉时的抛错不算失败：选择照记', () async {
    final Completer<void> a = Completer<void>()..completeError('disposed');
    final AudioTrackChoiceOutcome outcome = await choose(
      'a',
      a,
      outcomeKnown: false,
    );
    expect(outcome.applied, isTrue);
    expect(saved, <String>['a']);
    expect(failures, isEmpty);
  });

  test('退出时记下最后一次在途的选择，之后到的结果不再改', () async {
    final Completer<void> a = Completer<void>();
    final Completer<void> b = Completer<void>();
    final Future<AudioTrackChoiceOutcome> first = choose('a', a);
    final Future<AudioTrackChoiceOutcome> second = choose('b', b, current: 'a');
    expect(commit.isChoosing, isTrue);
    await commit.flush();
    expect(saved, <String>['b']);
    a.complete();
    b.complete();
    await (first, second).wait;
    expect(saved, <String>['b']);
    expect(commit.isChoosing, isFalse);
  });
}
