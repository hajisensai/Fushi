import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_continue_card_row.dart'
    show coverColorSchemeCache;
import 'package:fushi/src/utils/cover_image.dart';
import 'package:fushi/src/utils/cover_provider_epoch.dart';
import 'package:fushi/src/utils/misc/backdrop_subject.dart';
import 'package:fushi/src/utils/misc/image_analysis_cache.dart';
import 'package:fushi/src/utils/misc/image_provider_rgba.dart'
    show ImageLoadFailure;
import 'package:material_ui/material_ui.dart';

MemoryImage _image(int id) => MemoryImage(Uint8List.fromList(<int>[id]));

void main() {
  tearDown(CoverProviderEpoch.clear);

  test('同一张图只算一次（含并发请求）；没有结论也记住', () async {
    final Map<ImageProvider, int> calls = <ImageProvider, int>{};
    final MemoryImage a = _image(1);
    final MemoryImage b = _image(2);
    final ImageAnalysisCache<String> cache = ImageAnalysisCache<String>(
      name: 'test',
      analyze: (ImageProvider image, Duration? _) async {
        calls.update(image, (int n) => n + 1, ifAbsent: () => 1);
        return image == a ? 'a' : null;
      },
    );
    expect(cache.isResolved(a), isFalse);
    expect(
      await Future.wait(<Future<String?>>[cache.resolve(a), cache.resolve(a)]),
      <String?>['a', 'a'],
    );
    expect(await cache.resolve(b), isNull);
    expect(await cache.resolve(b), isNull);
    expect(calls, <ImageProvider, int>{a: 1, b: 1});
    expect(cache.isResolved(b), isTrue);
    expect(cache.peek(a), 'a');
  });

  test('图加载不出来：记 null、不重试、不上报', () async {
    int calls = 0;
    final List<Object> reported = <Object>[];
    final ImageAnalysisCache<String> cache = ImageAnalysisCache<String>(
      name: 'test',
      analyze: (ImageProvider _, Duration? __) async {
        calls++;
        throw const ImageLoadFailure('decode failed');
      },
      reportError: (String _, Object error, StackTrace __) =>
          reported.add(error),
    );
    final MemoryImage a = _image(1);
    expect(await cache.resolve(a), isNull);
    expect(await cache.resolve(a), isNull);
    expect(calls, 1);
    expect(cache.isResolved(a), isTrue);
    expect(cache.hasFailed(a), isFalse);
    expect(reported, isEmpty);
  });

  test('分析实现出错：上报一次（带缓存名与栈）、单独标记、不当成「没有结论」', () async {
    int calls = 0;
    final List<(String, Object, StackTrace)> reported =
        <(String, Object, StackTrace)>[];
    final MemoryImage broken = _image(1);
    final MemoryImage empty = _image(2);
    final ImageAnalysisCache<String> cache = ImageAnalysisCache<String>(
      name: 'probe',
      analyze: (ImageProvider image, Duration? _) async {
        calls++;
        if (image == broken) throw StateError('bug in the analysis');
        return null;
      },
      reportError: (String cache, Object error, StackTrace stack) =>
          reported.add((cache, error, stack)),
    );
    expect(
      await Future.wait(<Future<String?>>[
        cache.resolve(broken),
        cache.resolve(broken),
      ]),
      <String?>[null, null],
    );
    expect(await cache.resolve(broken), isNull);
    expect(await cache.resolve(empty), isNull);
    expect(calls, 2, reason: '出错的那张本次运行内不重算');
    expect(reported, hasLength(1));
    expect(reported.single.$1, 'probe');
    expect(reported.single.$2, isStateError);
    expect(cache.hasFailed(broken), isTrue);
    expect(cache.hasFailed(empty), isFalse);
    expect(cache.peek(broken), isNull);

    // 换图后那条标记跟着清掉，新图重新算。
    CoverProviderEpoch.bump(broken);
    ImageAnalysisCache.evictEverywhere(broken);
    expect(cache.hasFailed(broken), isFalse);
    expect(cache.isResolved(broken), isFalse);
  });

  test('超过上限按最近使用淘汰', () async {
    final ImageAnalysisCache<String> cache = ImageAnalysisCache<String>(
      name: 'test',
      capacity: 2,
      analyze: (ImageProvider _, Duration? __) async => 'x',
    );
    final List<MemoryImage> images = <MemoryImage>[
      for (int i = 0; i < 3; i++) _image(i),
    ];
    await cache.resolve(images[0]);
    await cache.resolve(images[1]);
    cache.peek(images[0]); // 0 变成最近使用，1 最旧。
    await cache.resolve(images[2]);
    expect(cache.length, 2);
    expect(cache.isResolved(images[0]), isTrue);
    expect(cache.isResolved(images[1]), isFalse);
    expect(cache.isResolved(images[2]), isTrue);
  });

  test('evictEverywhere：每个实例都丢掉该图的结果，下次重算', () async {
    int calls = 0;
    final MemoryImage a = _image(1);
    final MemoryImage other = _image(2);
    final List<ImageAnalysisCache<String>> caches =
        <ImageAnalysisCache<String>>[
          for (int i = 0; i < 2; i++)
            ImageAnalysisCache<String>(
              name: 'test',
              analyze: (ImageProvider _, Duration? __) async => 'v${calls++}',
            ),
        ];
    for (final ImageAnalysisCache<String> c in caches) {
      await c.resolve(a);
      await c.resolve(other);
    }
    CoverProviderEpoch.bump(a);
    ImageAnalysisCache.evictEverywhere(a);
    for (final ImageAnalysisCache<String> c in caches) {
      expect(c.isResolved(a), isFalse);
      expect(c.isResolved(other), isTrue);
    }
    final String? again = await caches.first.resolve(a);
    expect(again, isNotNull);
    expect(caches.first.peek(a), again);
  });

  test('换图时正在算的旧结果作废：等它的调用方拿到新图的结果', () async {
    final List<Completer<String?>> runs = <Completer<String?>>[];
    final ImageAnalysisCache<String> cache = ImageAnalysisCache<String>(
      name: 'test',
      analyze: (ImageProvider _, Duration? __) {
        runs.add(Completer<String?>());
        return runs.last.future;
      },
    );
    final MemoryImage a = _image(1);
    final Future<String?> inFlight = cache.resolve(a);
    CoverProviderEpoch.bump(a);
    ImageAnalysisCache.evictEverywhere(a);
    runs.single.complete('old picture');
    await pumpEventQueue();
    expect(cache.isResolved(a), isFalse, reason: '旧图的结果不进缓存');
    expect(runs, hasLength(2), reason: '接着算新图');
    runs.last.complete('new picture');
    expect(await inFlight, 'new picture');
    expect(cache.peek(a), 'new picture');
  });

  test('换图后、驱逐前到的新请求不搭旧图那一趟', () async {
    final List<Completer<String?>> runs = <Completer<String?>>[];
    final ImageAnalysisCache<String> cache = ImageAnalysisCache<String>(
      name: 'test',
      analyze: (ImageProvider _, Duration? __) {
        runs.add(Completer<String?>());
        return runs.last.future;
      },
    );
    final MemoryImage a = _image(1);
    final Future<String?> old = cache.resolve(a);
    // 只推进代际号、还没驱逐（evictLocalCoverCache 的几步之间隔着 await）。
    CoverProviderEpoch.bump(a);
    final Future<String?> fresh = cache.resolve(a);
    expect(runs, hasLength(2));
    runs.last.complete('new picture');
    expect(await fresh, 'new picture');
    runs.first.complete('old picture');
    expect(await old, 'new picture');
    expect(cache.peek(a), 'new picture');
    expect(runs, hasLength(2));
  });

  test('旧图上出的错不上报、不标记', () async {
    final List<Object> reported = <Object>[];
    final List<Completer<String?>> runs = <Completer<String?>>[];
    final ImageAnalysisCache<String> cache = ImageAnalysisCache<String>(
      name: 'test',
      analyze: (ImageProvider _, Duration? __) {
        runs.add(Completer<String?>());
        return runs.last.future;
      },
      reportError: (String _, Object error, StackTrace __) =>
          reported.add(error),
    );
    final MemoryImage a = _image(1);
    final Future<String?> inFlight = cache.resolve(a);
    CoverProviderEpoch.bump(a);
    ImageAnalysisCache.evictEverywhere(a);
    runs.single.completeError(StateError('old picture'));
    await pumpEventQueue();
    runs.last.complete('new picture');
    expect(await inFlight, 'new picture');
    expect(reported, isEmpty);
    expect(cache.hasFailed(a), isFalse);
  });

  testWidgets('evictLocalCoverCache 清掉取色与背景图主体两个缓存', (
    WidgetTester tester,
  ) async {
    final String path = '${Directory.systemTemp.path}/fushi_evict_probe.jpg';
    final ImageProvider image = resizedFileImage(File(path));
    coverColorSchemeCache.debugStoreSeed(image, 0xFF336699);
    backdropSubjectCache.store(
      image,
      const BackdropSubject(center: 0.5, start: 0.4, end: 0.6),
    );
    expect(backdropSubjectCache.isResolved(image), isTrue);
    expect(coverColorSchemeCache.peek(image, Brightness.light), isNotNull);

    await tester.runAsync(() => evictLocalCoverCache(path));

    expect(backdropSubjectCache.isResolved(image), isFalse);
    expect(coverColorSchemeCache.peek(image, Brightness.light), isNull);
  });
}
