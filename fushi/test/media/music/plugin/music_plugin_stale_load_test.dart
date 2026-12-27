import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugin_stale_load.dart';

/// 插件页「先给上次的、再换新的」：缓存先到先给、新结果随后经 onFresh 交回；新结果失败时保留
/// 缓存并报告；没有缓存 / 缓存读失败时等新结果，新结果的失败照常抛出；新结果先到时不再用缓存。
void main() {
  test('缓存先到：先给缓存，新结果经 onFresh 交回', () async {
    final Completer<String> fresh = Completer<String>();
    final List<String> got = <String>[];
    bool shown = false;
    final Future<String> first = musicPluginStaleThenFresh<String>(
      cached: Future<String?>.value('old'),
      fresh: fresh.future,
      onFresh: got.add,
      onFreshError: (Object e) => fail('不该报错：$e'),
      onCachedShown: () => shown = true,
    );
    expect(await first, 'old');
    expect(shown, isTrue);
    fresh.complete('new');
    await pumpEventQueue();
    expect(got, <String>['new']);
  });

  test('缓存先到、新结果失败：保留缓存并报告', () async {
    final Completer<String> fresh = Completer<String>();
    final List<Object> errors = <Object>[];
    final Future<String> first = musicPluginStaleThenFresh<String>(
      cached: Future<String?>.value('old'),
      fresh: fresh.future,
      onFresh: (String _) => fail('不该交回新结果'),
      onFreshError: errors.add,
    );
    expect(await first, 'old');
    fresh.completeError(StateError('net'));
    await pumpEventQueue();
    expect(errors.single, isA<StateError>());
  });

  test('没有缓存：等新结果；新结果失败照常抛出', () async {
    expect(
      await musicPluginStaleThenFresh<String>(
        cached: Future<String?>.value(),
        fresh: Future<String>.value('new'),
        onFresh: (String _) => fail('只有一份，不该再交回'),
        onFreshError: (Object e) => fail('不该报错：$e'),
      ),
      'new',
    );
    await expectLater(
      musicPluginStaleThenFresh<String>(
        cached: Future<String?>.value(),
        fresh: Future<String>.error(StateError('net')),
        onFresh: (String _) {},
        onFreshError: (Object e) => fail('没给缓存时不走 onFreshError'),
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('缓存读失败按没有缓存处理，并报告给 onCacheError', () async {
    final List<Object> cacheErrors = <Object>[];
    expect(
      await musicPluginStaleThenFresh<String>(
        cached: Future<String?>.error(const FormatException('bad')),
        fresh: Future<String>.value('new'),
        onFresh: (String _) => fail('只有一份'),
        onFreshError: (Object e) => fail('不该报错：$e'),
        onCacheError: cacheErrors.add,
      ),
      'new',
    );
    expect(cacheErrors.single, isA<FormatException>());
  });

  test('新结果先到：用新结果，晚到的缓存不再用', () async {
    final Completer<String?> cached = Completer<String?>();
    bool shown = false;
    final Future<String> first = musicPluginStaleThenFresh<String>(
      cached: cached.future,
      fresh: Future<String>.value('new'),
      onFresh: (String _) => fail('新结果就是第一份'),
      onFreshError: (Object e) => fail('不该报错：$e'),
      onCachedShown: () => shown = true,
    );
    expect(await first, 'new');
    cached.complete('old');
    await pumpEventQueue();
    expect(shown, isFalse);
  });
}
