import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/tts/tts_audio_cache.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'tts_test_helpers.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('tts_cache_test_');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  List<String> names() =>
      root.listSync().map((FileSystemEntity e) => p.basename(e.path)).toList()
        ..sort();

  Future<TtsResult> Function(String) writer(
    List<int> bytes, {
    List<TtsBoundary> boundaries = const <TtsBoundary>[],
  }) => (String path) async {
    await File(path).writeAsBytes(bytes);
    return TtsResult(format: TtsAudioFormat.wav, boundaries: boundaries);
  };

  group('keyFor', () {
    test('stable, order-independent, sensitive to text and identity', () {
      final String a = TtsAudioCache.keyFor(<String, Object?>{
        'provider': 'edge',
        'voice': 'v1',
        'revision': 0,
      }, '今日は');
      final String b = TtsAudioCache.keyFor(<String, Object?>{
        'revision': 0,
        'voice': 'v1',
        'provider': 'edge',
      }, '今日は');
      expect(a, b);
      expect(a, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(
        TtsAudioCache.keyFor(<String, Object?>{
          'provider': 'edge',
          'voice': 'v1',
          'revision': 0,
        }, '今晩は'),
        isNot(a),
      );
      expect(
        TtsAudioCache.keyFor(<String, Object?>{
          'provider': 'edge',
          'voice': 'v2',
          'revision': 0,
        }, '今日は'),
        isNot(a),
      );
      expect(
        TtsAudioCache.keyFor(<String, Object?>{
          'provider': 'edge',
          'voice': 'v1',
          'revision': 1,
        }, '今日は'),
        isNot(a),
      );
    });
  });

  test('obtain publishes audio + meta, lookup hits afterwards', () async {
    final TtsAudioCache cache = TtsAudioCache(root: root);
    const String key = 'k1';
    expect(await cache.lookup(key), isNull);
    int synthCalls = 0;
    final TtsCachedAudio audio = await cache.obtain(key, (String path) async {
      synthCalls++;
      expect(p.basename(path), endsWith('.part'));
      return writer(
        buildWav(dataBytes: 8000),
        boundaries: const <TtsBoundary>[
          TtsBoundary(
            textOffset: 0,
            textLength: 2,
            offsetMs: 10,
            durationMs: 90,
          ),
        ],
      )(path);
    });
    expect(audio.key, key);
    expect(audio.format, TtsAudioFormat.wav);
    expect(audio.durationMs, 500);
    expect(audio.path, cache.audioPathFor(key));
    expect(names(), <String>['k1.json', 'k1.wav']);

    final TtsCachedAudio? hit = await cache.lookup(key);
    expect(hit, isNotNull);
    expect(hit!.durationMs, 500);
    expect(hit.path, cache.audioPathFor(key));
    expect(hit.boundaries, hasLength(1));
    expect(hit.boundaries.single.offsetMs, 10);

    final TtsCachedAudio again = await cache.obtain(key, (String path) async {
      synthCalls++;
      return writer(buildWav())(path);
    });
    expect(again.durationMs, 500);
    expect(synthCalls, 1);
  });

  test(
    'concurrent obtain of the same key reuses the first published file',
    () async {
      final TtsAudioCache cache = TtsAudioCache(root: root);
      const String key = 'dup';
      final Completer<void> releaseSecond = Completer<void>();
      final Future<TtsCachedAudio> first = cache.obtain(
        key,
        writer(buildWav(dataBytes: 8000)),
      );
      final Future<TtsCachedAudio> second = cache.obtain(key, (
        String path,
      ) async {
        await releaseSecond.future;
        return writer(buildWav(dataBytes: 16000))(path);
      });
      final TtsCachedAudio a = await first;
      // 第一份已发布，模拟播放器已打开它：记下它的身份。
      final File published = File(a.path);
      final DateTime publishedAt = await published.lastModified();
      final int publishedLength = await published.length();
      releaseSecond.complete();
      final TtsCachedAudio b = await second;
      expect(b.path, a.path);
      expect(b.durationMs, a.durationMs);
      expect(await published.length(), publishedLength);
      expect(await published.lastModified(), publishedAt);
      expect(names(), <String>['dup.json', 'dup.wav']);
    },
  );

  group('文件名带真实容器的扩展名（BUG-6831：AVPlayer 按扩展名拒收 .audio）', () {
    Future<TtsResult> Function(String) mp3Writer(List<int> bytes) =>
        (String path) async {
          await File(path).writeAsBytes(bytes);
          return const TtsResult(format: TtsAudioFormat.mp3);
        };

    /// 把已发布的条目改回旧版本留下的样子。
    Future<File> makeLegacy(TtsCachedAudio audio, String key) =>
        File(audio.path).rename(p.join(root.path, '$key.audio'));

    test('每种容器各用自己的扩展名，不出现播放器不认识的名字', () async {
      final TtsAudioCache cache = TtsAudioCache(root: root);
      final TtsCachedAudio wav = await cache.obtain('w', writer(buildWav()));
      final TtsCachedAudio mp3 = await cache.obtain(
        'm',
        mp3Writer(buildMp3(frames: 20)),
      );
      expect(p.basename(wav.path), 'w.wav');
      expect(p.basename(mp3.path), 'm.mp3');
      expect(cache.audioPathFor('m'), mp3.path);
      expect(names(), <String>['m.json', 'm.mp3', 'w.json', 'w.wav']);
    });

    test('引擎报的格式与内容不符时按内容命名', () async {
      final TtsAudioCache cache = TtsAudioCache(root: root);
      final TtsCachedAudio audio = await cache.obtain(
        'k',
        writer(buildMp3(frames: 20)),
      );
      expect(audio.format, TtsAudioFormat.mp3);
      expect(p.basename(audio.path), 'k.mp3');
    });

    test('旧版本留下的 .audio 命中后改成真名，不重新合成', () async {
      final TtsAudioCache cache = TtsAudioCache(root: root);
      await makeLegacy(
        await cache.obtain('k', mp3Writer(buildMp3(frames: 20))),
        'k',
      );
      expect(names(), <String>['k.audio', 'k.json']);
      final TtsCachedAudio audio = await cache.obtain(
        'k',
        (String _) async => fail('旧缓存还在，不该重新合成'),
      );
      expect(p.basename(audio.path), 'k.mp3');
      expect(names(), <String>['k.json', 'k.mp3']);
    });

    test('同一条旧缓存被几处同时命中，都拿到真名', () async {
      final TtsAudioCache cache = TtsAudioCache(root: root);
      await makeLegacy(await cache.obtain('k', writer(buildWav())), 'k');
      final List<TtsCachedAudio?> hits = await Future.wait(
        <Future<TtsCachedAudio?>>[
          for (int i = 0; i < 8; i++) cache.lookup('k'),
        ],
      );
      expect(
        <String?>{for (final TtsCachedAudio? h in hits) h?.path},
        <String>{p.join(root.path, 'k.wav')},
      );
    });

    test('旧文件正被占着改不了名：照旧能用，放开后再改', () async {
      final TtsAudioCache cache = TtsAudioCache(root: root);
      final File legacy = await makeLegacy(
        await cache.obtain('k', writer(buildWav())),
        'k',
      );
      final RandomAccessFile held = await legacy.open();
      try {
        expect((await cache.lookup('k'))?.path, legacy.path);
        expect(cache.audioPathFor('k'), legacy.path);
      } finally {
        await held.close();
      }
      expect(p.basename((await cache.lookup('k'))!.path), 'k.wav');
    }, testOn: 'windows');

    test('重新合成换了容器：旧容器的残留一并删掉；remove 也不留', () async {
      final TtsAudioCache cache = TtsAudioCache(root: root);
      await cache.obtain('k', writer(buildWav()));
      await File(p.join(root.path, 'k.json')).delete();
      await cache.obtain('k', mp3Writer(buildMp3(frames: 20)));
      expect(names(), <String>['k.json', 'k.mp3']);
      expect(await cache.remove('k'), isTrue);
      expect(names(), isEmpty);
    });
  });

  test('lookup misses when audio size mismatches or meta corrupt', () async {
    final TtsAudioCache cache = TtsAudioCache(root: root);
    await cache.obtain('k', writer(buildWav()));
    await File(cache.audioPathFor('k')).writeAsBytes(<int>[1, 2, 3]);
    expect(await cache.lookup('k'), isNull);
    await File(p.join(root.path, 'k.json')).writeAsString('{oops');
    expect(await cache.lookup('k'), isNull);
  });

  test('invalid audio throws badResponse and leaves no .part', () async {
    final TtsAudioCache cache = TtsAudioCache(root: root);
    await expectLater(
      cache.obtain('bad', writer('<html>error</html>'.codeUnits)),
      throwsA(
        isA<TtsFailure>().having(
          (TtsFailure f) => f.code,
          'code',
          TtsFailureCode.badResponse,
        ),
      ),
    );
    await expectLater(
      cache.obtain('empty', writer(buildWav(dataBytes: 0))),
      throwsA(isA<TtsFailure>()),
    );
    expect(names(), isEmpty);
    expect(await cache.lookup('bad'), isNull);
  });

  test('synth failure propagates and leaves no .part', () async {
    final TtsAudioCache cache = TtsAudioCache(root: root);
    await expectLater(
      cache.obtain('x', (String path) async {
        await File(path).writeAsBytes(<int>[1, 2, 3]);
        throw const TtsFailure(TtsFailureCode.network);
      }),
      throwsA(
        isA<TtsFailure>().having(
          (TtsFailure f) => f.code,
          'code',
          TtsFailureCode.network,
        ),
      ),
    );
    expect(names().where((String n) => n.endsWith('.part')), isEmpty);
  });

  group('eviction', () {
    // 一条缓存 ≈ 1644 字节 WAV + ~80 字节元数据。
    final List<int> wav = buildWav(dataBytes: 1600);

    Future<void> age(String key, int minutesAgo) async {
      final DateTime t = DateTime.now().subtract(Duration(minutes: minutesAgo));
      await File(p.join(root.path, '$key.json')).setLastModified(t);
      await File(p.join(root.path, '$key.wav')).setLastModified(t);
    }

    test('evicts least recently used beyond maxBytes', () async {
      final TtsAudioCache cache = TtsAudioCache(root: root, maxBytes: 4000);
      await cache.obtain('a', writer(wav));
      await age('a', 30);
      await cache.obtain('b', writer(wav));
      await age('b', 20);
      expect(names(), hasLength(4));
      await cache.obtain('c', writer(wav));
      expect(names(), <String>['b.json', 'b.wav', 'c.json', 'c.wav']);
      expect(await cache.sizeBytes(), lessThanOrEqualTo(4000));
    });

    test('skips pinned keys and always keeps the new key', () async {
      final TtsAudioCache cache = TtsAudioCache(root: root, maxBytes: 2000);
      await cache.obtain('a', writer(wav));
      await age('a', 30);
      cache.pin('a');
      cache.pin('a');
      expect(cache.isPinned('a'), isTrue);
      await cache.obtain('b', writer(wav));
      // 超额但 a 被 pin、b 是新写入 → 都保留
      expect(names(), <String>['a.json', 'a.wav', 'b.json', 'b.wav']);
      cache.unpin('a');
      expect(cache.isPinned('a'), isTrue);
      cache.unpin('a');
      expect(cache.isPinned('a'), isFalse);
      await age('b', 20);
      await cache.obtain('c', writer(wav));
      expect(names(), <String>['c.json', 'c.wav']);
    });
  });

  test('clear keeps pinned keys and in-progress .part files', () async {
    final TtsAudioCache cache = TtsAudioCache(root: root);
    await cache.obtain('a', writer(buildWav()));
    await cache.obtain('b', writer(buildWav()));
    await File(p.join(root.path, 'c.123.part')).writeAsBytes(<int>[0]);
    cache.pin('a');
    await cache.clear();
    expect(names(), <String>['a.json', 'a.wav', 'c.123.part']);
    expect(await cache.lookup('a'), isNotNull);
    expect(await cache.lookup('b'), isNull);
  });

  group('batch scratch', () {
    Directory orphan() =>
        Directory(p.join(root.path, TtsAudioCache.batchScratchDirName, 'm0'));
    void leaveOrphan() {
      orphan().createSync(recursive: true);
      File(p.join(orphan().path, 'x.wav')).writeAsBytesSync(<int>[0]);
    }

    test(
      'clear removes orphans of a crashed run, keeps live scratch',
      () async {
        final TtsAudioCache cache = TtsAudioCache(root: root);
        final Directory live = await cache.createBatchScratch();
        leaveOrphan();
        await cache.clear();
        expect(orphan().existsSync(), isFalse);
        expect(live.existsSync(), isTrue);
        await cache.releaseBatchScratch(live);
        expect(live.existsSync(), isFalse);
      },
    );

    test('opening a scratch sweeps orphans; names are unique', () async {
      leaveOrphan();
      final TtsAudioCache cache = TtsAudioCache(root: root);
      final Directory a = await cache.createBatchScratch();
      final Directory b = await cache.createBatchScratch();
      expect(orphan().existsSync(), isFalse);
      expect(a.path, isNot(b.path));
      expect(a.existsSync() && b.existsSync(), isTrue);
    });
  });

  test('sizeBytes and clear on missing root', () async {
    final TtsAudioCache cache = TtsAudioCache(
      root: Directory(p.join(root.path, 'missing')),
    );
    expect(await cache.sizeBytes(), 0);
    await cache.clear();
  });

  group('pin notifications', () {
    test('notify only when hasPins flips', () {
      final TtsAudioCache cache = TtsAudioCache(root: root);
      int notified = 0;
      cache.addListener(() => notified++);
      cache.pin('a');
      expect(notified, 1);
      cache.pin('a');
      cache.pin('b');
      expect(notified, 1, reason: 'still pinned, nothing changed');
      cache.unpin('a');
      cache.unpin('b');
      expect(notified, 1, reason: 'a is still pinned once');
      cache.unpin('a');
      expect(cache.hasPins, false);
      expect(notified, 2);
      cache.unpin('a');
      expect(notified, 2, reason: 'unpinning nothing changes nothing');
    });
  });
}
