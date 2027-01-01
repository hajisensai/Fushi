import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/utils/misc/download_plan.dart';
import 'package:fushi_engine/utils/misc/resumable_downloader.dart';
import 'package:fushi_engine/utils/misc/segmented_downloader.dart';

/// 虚拟网络时间：让「一家快一家慢」不再靠真睡出来。
///
/// 每块数据在 `开流时刻 + 该来源延迟` 的**虚拟**时刻到达；到达顺序只由时间戳（同刻按
/// 登记先后）决定，由测试显式 [fireNext] 推进，与 CI runner 忙不忙、写盘快不快无关。
/// 下载器经 `monotonicClock` 读 [now]，于是它量到的每片耗时就是精确已知的虚拟延迟。
class _VirtualNetwork {
  Duration now = Duration.zero;

  final List<_Arrival> _pending = <_Arrival>[];

  /// 累计登记过的到达数（含已触发的）。
  int registered = 0;

  Completer<void> _changed = Completer<void>();

  /// 登记一块在 [delay] 后（虚拟时间）到达的数据，返回到达时完成的 future。
  Future<void> arriveAfter(Duration delay) {
    final Completer<void> arrival = Completer<void>();
    _pending.add(_Arrival(now + delay, registered, arrival));
    registered += 1;
    poke();
    return arrival.future;
  }

  bool get hasPending => _pending.isNotEmpty;

  /// 把虚拟时钟推进到最早的那次到达并放行它。
  void fireNext() {
    _pending.sort((_Arrival a, _Arrival b) {
      final int byTime = a.at.compareTo(b.at);
      return byTime != 0 ? byTime : a.seq.compareTo(b.seq);
    });
    final _Arrival next = _pending.removeAt(0);
    if (next.at > now) now = next.at;
    next.gate.complete();
  }

  /// 等下一次状态变化（新到达登记，或外部 [poke]）。
  Future<void> changed() async {
    await _changed.future;
    _changed = Completer<void>();
  }

  void poke() {
    if (!_changed.isCompleted) _changed.complete();
  }
}

class _Arrival {
  _Arrival(this.at, this.seq, this.gate);
  final Duration at;
  final int seq;
  final Completer<void> gate;
}

/// 假服务器：按 URL 路由资源，支持 Range，可注入「忽略 Range」「超发字节」「404」
/// 「首字节后断流」等真实世界里会遇到的坏行为。
class _FakeHost {
  _FakeHost();

  final Map<String, Uint8List> resources = <String, Uint8List>{};

  /// 这些 URL 一律 404（模拟镜像挂掉）。
  final Set<String> dead = <String>{};

  /// 这些 URL 忽略 Range，永远从第 0 字节回 200。
  final Set<String> ignoresRange = <String>{};

  /// 这些 URL 回 206 但多发字节（发到资源结尾），考验「取够就断」。
  final Set<String> overSends = <String>{};

  /// 这些 URL 回 206 但不带 Content-Range（畸形响应）。
  final Set<String> omitsContentRange = <String>{};

  /// 这些 URL 每块投递前先等一会儿——用来做出「一家快一家慢」的差距。
  /// 设了 [network] 时等的是**虚拟**时间（每块都经它排队，未列出的 URL 延迟 0），
  /// 否则是真实 `Future.delayed`。
  final Map<String, Duration> slowUrls = <String, Duration>{};

  /// 非空时所有数据块按虚拟网络时间投递，见 [_VirtualNetwork]。
  _VirtualNetwork? network;

  /// 每个 URL 收到的 Range 头，按序记录。
  final List<MapEntry<String, String?>> requests =
      <MapEntry<String, String?>>[];

  String etag = '"v1"';

  /// 按 URL 覆盖 [etag]：不同镜像各有各的 ETag（CF 与 GitHub 的对象存储就是这样）。
  final Map<String, String> etagByUrl = <String, String>{};

  String etagOf(String url) => etagByUrl[url] ?? etag;

  int chunkSize = 7;

  /// 已开始但被调用方主动取消的响应数——用来证明「整包 body 没有被读完」。
  int cancelledStreams = 0;

  /// 实际投递出去的字节总数。若下载器不在取够时断连，忽略 range-end 的服务器会让
  /// **每一片**都把整包读完，这个数会翻成 N 倍——这是分片下载最贵的失效方式。
  int deliveredBytes = 0;

  Future<ResumableDownloadResponse> open(
    Uri uri,
    Map<String, String> headers,
  ) async {
    final String url = uri.toString();
    final String? range = headers['range'] ?? headers['Range'];
    requests.add(MapEntry<String, String?>(url, range));

    if (dead.contains(url)) {
      return ResumableDownloadResponse.bytes(
        statusCode: 404,
        body: const <int>[],
      );
    }
    final Uint8List? body = resources[url];
    if (body == null) {
      return ResumableDownloadResponse.bytes(
        statusCode: 404,
        body: const <int>[],
      );
    }

    // If-Range 与当前 ETag 对不上 = 服务端换包了：按 RFC 9110 回整包 200。
    final String? ifRange = headers['if-range'] ?? headers['If-Range'];
    final bool ifRangeMismatch = ifRange != null && ifRange != etagOf(url);
    if (range == null || ignoresRange.contains(url) || ifRangeMismatch) {
      return ResumableDownloadResponse(
        statusCode: 200,
        headers: <String, String>{
          'etag': etagOf(url),
          'content-length': '${body.length}',
        },
        stream: _chunked(body, 0, body.length, delay: slowUrls[url]),
      );
    }

    final RegExpMatch match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range)!;
    final int start = int.parse(match.group(1)!);
    final int end = match.group(2)!.isEmpty
        ? body.length - 1
        : math.min(int.parse(match.group(2)!), body.length - 1);
    final int sendEnd = overSends.contains(url) ? body.length - 1 : end;
    return ResumableDownloadResponse(
      statusCode: 206,
      headers: <String, String>{
        'etag': etagOf(url),
        if (!omitsContentRange.contains(url))
          'content-range': 'bytes $start-$end/${body.length}',
      },
      stream: _chunked(body, start, sendEnd + 1, delay: slowUrls[url]),
    );
  }

  /// 分块投递，**遵守背压**：订阅被 pause（`await for` 的循环体正在跑）时停止投递，
  /// resume 后继续，cancel 后彻底停。真实 HTTP 流就是这样——消费端不读，服务端就
  /// 不会继续往下发。假服务器若无脑往缓冲区猛塞，[deliveredBytes] 量到的是生产者
  /// 而不是真实网络消耗，「取够就断」这类带宽断言会变成空的。
  Stream<List<int>> _chunked(
    Uint8List body,
    int start,
    int endExclusive, {
    Duration? delay,
  }) {
    final StreamController<List<int>> controller =
        StreamController<List<int>>();
    bool cancelled = false;
    Completer<void>? paused;

    controller.onPause = () => paused ??= Completer<void>();
    controller.onResume = () {
      paused?.complete();
      paused = null;
    };
    controller.onCancel = () {
      if (!cancelled) {
        cancelled = true;
        cancelledStreams += 1;
      }
      paused?.complete();
      paused = null;
    };
    controller.onListen = () async {
      int at = start;
      while (at < endExclusive && !cancelled) {
        final Completer<void>? gate = paused;
        if (gate != null) {
          await gate.future;
          continue;
        }
        final _VirtualNetwork? net = network;
        if (net != null) {
          await net.arriveAfter(delay ?? Duration.zero);
          if (cancelled) break;
        } else if (delay != null && delay > Duration.zero) {
          await Future<void>.delayed(delay);
          if (cancelled) break;
        }
        final int stop = math.min(at + chunkSize, endExclusive);
        controller.add(body.sublist(at, stop));
        deliveredBytes += stop - at;
        at = stop;
        // 让出事件循环，使取消/暂停/并发调度有机会发生。
        await Future<void>.delayed(Duration.zero);
      }
      if (!cancelled) await controller.close();
    };
    return controller.stream;
  }
}

Uint8List _payload(int length) {
  final Uint8List bytes = Uint8List(length);
  for (int i = 0; i < length; i++) {
    bytes[i] = (i * 31 + 7) & 0xff;
  }
  return bytes;
}

String _sha256Of(List<int> bytes) => sha256.convert(bytes).toString();

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('segmented_dl_test');
  });

  tearDown(() {
    try {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上偶发占用，不影响断言。
    }
  });

  File dest() => File('${tmp.path}/pack.zip');
  File part() => File('${tmp.path}/pack.zip.mpart');
  File progress() => File('${tmp.path}/pack.zip.mpart.json');

  SegmentedDownloader build(
    DownloadPlan plan,
    _FakeHost host, {
    int concurrency = 4,
    bool Function()? isCancelled,
    int maxAttemptsPerPart = 3,
    Duration Function(int attempt)? retryBackoff,
    Duration Function()? monotonicClock,
  }) => SegmentedDownloader(
    plan: plan,
    destination: dest(),
    partFile: part(),
    progressFile: progress(),
    open: host.open,
    concurrency: concurrency,
    maxAttemptsPerPart: maxAttemptsPerPart,
    isCancelled: isCancelled,
    flushInterval: 64,
    // 单测不空等真实退避。
    retryBackoff: retryBackoff ?? (int _) => Duration.zero,
    monotonicClock: monotonicClock,
  );

  group('平台前提', () {
    test('FileMode.append + setPosition 必须是随机写，不是强制追加', () async {
      // 分片并发写盘的**全部正确性**都压在这条语义上：`write` 会截断已下内容，只有
      // `append` 既不截断又能 setPosition 随机写。某个平台若按 O_APPEND 语义把写
      // 强行落到文件末尾，9.5 GB 会被写成乱序垃圾、且只有最后 sha256 才发现。
      // 这条守卫让那种平台在 CI 上当场红。
      final File f = File('${tmp.path}/probe.bin');
      RandomAccessFile raf = await f.open(mode: FileMode.write);
      await raf.writeFrom(List<int>.filled(16, 0x41));
      await raf.close();

      raf = await f.open(mode: FileMode.append);
      await raf.setPosition(4);
      await raf.writeFrom(List<int>.filled(4, 0x42));
      await raf.close();

      final List<int> bytes = f.readAsBytesSync();
      expect(bytes.length, 16, reason: 'append 不该改变文件长度');
      expect(bytes.sublist(4, 8), <int>[
        0x42,
        0x42,
        0x42,
        0x42,
      ], reason: 'setPosition 指定的偏移必须被真正写到');
      expect(bytes.sublist(8), List<int>.filled(8, 0x41), reason: '不得越界覆盖后续字节');
    });

    test('truncate 能把新文件预分配到指定大小', () async {
      final File f = File('${tmp.path}/prealloc.bin');
      final RandomAccessFile raf = await f.open(mode: FileMode.write);
      await raf.truncate(4096);
      await raf.close();
      expect(f.lengthSync(), 4096);
    });
  });

  group('多来源择快', () {
    test('快的那家承担更多片，而不是和慢的对半分', () async {
      // 这条用例钉的是「哪个快用哪个」。选源以前是 `(片序号 + 重试次数) % 来源数`
      // ——片和源静态绑定，12 片两家就是雷打不动的 6 : 6，整包时长被慢的那家决定。
      // 改成按实测吞吐派活之后，快的那家必须明显多干。
      //
      // 快慢差距走虚拟网络时间，不走真实墙钟：以前慢源真睡 25ms → 120ms，下载器用
      // 真 Stopwatch 量，CI runner 一忙，快源每片的写盘 / 落进度耗时就和慢源的网络
      // 延迟混成同一量级，派活退化成 6 : 6（develop@a0c71341、@9ed8bd9d 两次实测）。
      // 现在每片耗时精确已知（快 1ms、慢 120ms），到达顺序由测试逐个放行，结果不随
      // 调度漂移。
      const int partSize = 4096;
      const int partCount = 12;
      const int concurrency = 4;
      final Uint8List body = _payload(partSize * partCount);
      const String fast = 'https://fast/pack.zip';
      const String slow = 'https://slow/pack.zip';
      final _VirtualNetwork net = _VirtualNetwork();
      final _FakeHost host = _FakeHost()
        ..network = net
        // 一片一块：每个请求恰好一次到达。
        ..chunkSize = partSize
        ..resources[fast] = body
        ..resources[slow] = body
        ..slowUrls[fast] = const Duration(milliseconds: 1)
        ..slowUrls[slow] = const Duration(milliseconds: 120);

      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>[fast, slow],
        totalBytes: body.length,
        partSize: partSize,
        sha256: _sha256Of(body),
      );
      expect(plan.parts.length, partCount);

      bool finished = false;
      final SegmentedDownloader downloader = build(
        plan,
        host,
        concurrency: concurrency,
        monotonicClock: () => net.now,
      );
      final Future<File> job = downloader.download().whenComplete(() {
        finished = true;
        net.poke();
      });

      // 每放行一块（= 一片下完），都先等空出来的那个 worker 把下一片的请求登记上，
      // 再放行下一块。于是「谁先完成、完成时账本里是什么」完全由虚拟时间决定。
      int fired = 0;
      while (!finished) {
        final int expected = math.min(partCount, fired + concurrency);
        if (net.registered < expected || !net.hasPending) {
          await net.changed();
          continue;
        }
        net.fireNext();
        fired += 1;
      }
      final File out = await job;
      expect(out.readAsBytesSync(), body, reason: '择快不能以下错字节为代价');

      int served(String url) => host.requests
          .where((MapEntry<String, String?> r) => r.key == url)
          .length;
      expect(served(fast) + served(slow), partCount, reason: '无失败重试');
      expect(
        served(fast),
        greaterThan(served(slow)),
        reason: '静态轮换会给出 6 : 6；按吞吐派活必须偏向快的那家',
      );
      expect(
        served(fast),
        greaterThanOrEqualTo(2 * served(slow)),
        reason: '快源每片 1ms、慢源 120ms：快的那家至少要干慢的两倍',
      );
      expect(
        served(slow),
        greaterThan(0),
        reason: '慢的那家仍要分到片：多源并拉的总吞吐是各家之和，不该被掐掉',
      );
    }, timeout: const Timeout(Duration(seconds: 60)));
  });

  group('并发分片下载', () {
    test('多片并发下完的字节与原文件逐字节一致', () async {
      final Uint8List body = _payload(1000);
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = body;
      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>['https://a/pack.zip'],
        totalBytes: body.length,
        partSize: 100,
        sha256: _sha256Of(body),
      );
      expect(plan.parts.length, 10);

      final File out = await build(plan, host).download();

      expect(out.readAsBytesSync(), body);
      expect(part().existsSync(), isFalse, reason: '半截文件应已改名');
      expect(progress().existsSync(), isFalse, reason: '进度文件应随完成删除');
    });

    test('并发度不超过片数，且每片只请求自己的区间', () async {
      final Uint8List body = _payload(300);
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = body;
      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>['https://a/pack.zip'],
        totalBytes: body.length,
        partSize: 100,
      );

      await build(plan, host, concurrency: 8).download();

      expect(host.requests.length, 3);
      final Set<String?> ranges = host.requests
          .map((MapEntry<String, String?> e) => e.value)
          .toSet();
      expect(ranges, <String>{'bytes=0-99', 'bytes=100-199', 'bytes=200-299'});
    });

    test('进度回调单调递增并终于总字节', () async {
      final Uint8List body = _payload(500);
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = body;
      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>['https://a/pack.zip'],
        totalBytes: body.length,
        partSize: 125,
      );
      final List<int> seen = <int>[];
      await SegmentedDownloader(
        plan: plan,
        destination: dest(),
        partFile: part(),
        progressFile: progress(),
        open: host.open,
        onProgress: (int received, int total) {
          expect(total, body.length);
          seen.add(received);
        },
      ).download();

      expect(seen, isNotEmpty);
      expect(seen.last, body.length);
      for (int i = 1; i < seen.length; i++) {
        expect(seen[i], greaterThanOrEqualTo(seen[i - 1]));
      }
    });
  });

  group('镜像与坏服务器', () {
    test('镜像 404 时自动轮换到下一个来源', () async {
      final Uint8List body = _payload(200);
      final _FakeHost host = _FakeHost()
        ..resources['https://good/pack.zip'] = body
        ..dead.add('https://dead/pack.zip');
      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>['https://dead/pack.zip', 'https://good/pack.zip'],
        totalBytes: body.length,
        partSize: 100,
      );

      final File out = await build(plan, host).download();

      expect(out.readAsBytesSync(), body);
      expect(
        host.requests.any(
          (MapEntry<String, String?> e) => e.key == 'https://dead/pack.zip',
        ),
        isTrue,
        reason: '首选来源应被试过',
      );
    });

    group('黑洞来源（连接永不返回）只付一次首字节超时（BUG-5673 复审）', () {
      const String blackhole = 'https://blackhole/pack.zip';
      const String relay = 'https://relay/pack.zip';
      const Duration firstByte = Duration(milliseconds: 40);

      ResumableDownloadOpen withBlackhole(_FakeHost host) =>
          (Uri uri, Map<String, String> headers) {
            if (uri.toString() == blackhole) {
              host.requests.add(
                MapEntry<String, String?>(
                  blackhole,
                  headers['range'] ?? headers['Range'],
                ),
              );
              return Completer<ResumableDownloadResponse>().future;
            }
            return host.open(uri, headers);
          };

      int hits(_FakeHost host, String url) => host.requests
          .where((MapEntry<String, String?> e) => e.key == url)
          .length;

      test('探针逐档并发：首选档黑洞时一起付一次超时，再探中转档', () async {
        final Uint8List body = _payload(400);
        final _FakeHost host = _FakeHost()..resources[relay] = body;
        final Stopwatch watch = Stopwatch()..start();

        final DownloadSourceProbeReport report = await probeDownloadSources(
          open: withBlackhole(host),
          urls: const <String>[blackhole, 'https://dead/pack.zip', relay],
          sourcePreference: const <String, int>{
            blackhole: 1,
            'https://dead/pack.zip': 1,
            relay: 2,
          },
          firstByteTimeout: firstByte,
        );

        expect(report.unreachable, <String>{
          blackhole,
          'https://dead/pack.zip',
        });
        expect(report.ranged.keys, <String>[relay]);
        expect(report.ranged[relay]!.totalBytes, 400);
        expect(report.firstRangedIn(<String>[blackhole, relay]), relay);
        expect(report.reachableFirst(<String>[blackhole, relay]), <String>[
          relay,
          blackhole,
        ]);
        expect(
          watch.elapsed,
          lessThan(firstByte * 4),
          reason: '同档并发探，不是逐个串行等超时',
        );
      });

      test('首选档有可分片来源时不惊动更差的档', () async {
        final Uint8List body = _payload(400);
        final _FakeHost host = _FakeHost()
          ..resources['https://a/pack.zip'] = body
          ..resources[relay] = body;

        final DownloadSourceProbeReport report = await probeDownloadSources(
          open: host.open,
          urls: const <String>['https://a/pack.zip', relay],
          sourcePreference: const <String, int>{relay: 2},
        );

        expect(report.ranged.keys, <String>['https://a/pack.zip']);
        expect(hits(host, relay), 0);
      });

      test('探针判死的来源分片阶段一片都不派', () async {
        final Uint8List body = _payload(400);
        final _FakeHost host = _FakeHost()..resources[relay] = body;
        final ResumableDownloadOpen open = withBlackhole(host);
        const Map<String, int> preference = <String, int>{
          blackhole: 1,
          relay: 2,
        };
        final DownloadSourceProbeReport report = await probeDownloadSources(
          open: open,
          urls: const <String>[blackhole, relay],
          sourcePreference: preference,
          firstByteTimeout: firstByte,
        );
        final DownloadPlan plan = DownloadPlan.ranged(
          urls: const <String>[blackhole, relay],
          totalBytes: body.length,
          partSize: 50,
          sourcePreference: preference,
        );

        final File out = await SegmentedDownloader(
          plan: plan,
          destination: dest(),
          partFile: part(),
          progressFile: progress(),
          open: open,
          sourceProbe: report,
          firstByteTimeout: firstByte,
          retryBackoff: (int _) => Duration.zero,
        ).download();

        expect(out.readAsBytesSync(), body);
        expect(hits(host, blackhole), 1, reason: '只有探针那一次');
      });

      test('分片阶段才发现的黑洞也只等一次：之后的片全派给中转', () async {
        final Uint8List body = _payload(400);
        final _FakeHost host = _FakeHost()..resources[relay] = body;
        final DownloadPlan plan = DownloadPlan.ranged(
          urls: const <String>[blackhole, relay],
          totalBytes: body.length,
          partSize: 50,
          sourcePreference: const <String, int>{blackhole: 1, relay: 2},
        );

        final File out = await SegmentedDownloader(
          plan: plan,
          destination: dest(),
          partFile: part(),
          progressFile: progress(),
          open: withBlackhole(host),
          concurrency: 1,
          firstByteTimeout: firstByte,
          retryBackoff: (int _) => Duration.zero,
        ).download();

        expect(out.readAsBytesSync(), body);
        expect(hits(host, blackhole), 1, reason: '连不上是本次下载降档，不是短冷却到期再撞一轮');
        expect(hits(host, relay), plan.parts.length);
      });
    });

    test('多源时首轮就摊到所有来源，而不是全压首选源', () async {
      // 「GitHub 放切片、CF 放整包」要真的并拉，前提是并发的各片**首轮**就分散到
      // 不同来源。只按 attempt 取模会让首轮全部打 sources[0]，第二个源沦为纯故障
      // 转移——带宽只吃一家、另一家永远闲着。这条断言钉死那个退化。
      final Uint8List body = _payload(400);
      final _FakeHost host = _FakeHost()
        ..resources['https://cf/pack.zip'] = body
        ..resources['https://gh/pack.zip'] = body;
      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>['https://cf/pack.zip', 'https://gh/pack.zip'],
        totalBytes: body.length,
        partSize: 100,
      );

      final File out = await build(plan, host).download();

      expect(out.readAsBytesSync(), body);
      int hits(String url) => host.requests
          .where((MapEntry<String, String?> e) => e.key == url)
          .length;
      // 两个源都活着，4 片应当各取一次、零重试；否则下面的分布断言就失去意义。
      expect(host.requests.length, 4, reason: '不该出现失败重试');
      expect(hits('https://cf/pack.zip'), 2);
      expect(
        hits('https://gh/pack.zip'),
        2,
        reason: '第二个来源必须真的分到片，而不是只在故障时才顶上',
      );
    });
    test('切片来源忽略 Range（回 200）时按整片重写，结果仍正确', () async {
      // 物理切片：URL 指向的就是这一片，200 回的整个 body 正好是本片内容。
      final Uint8List body = _payload(240);
      final _FakeHost host = _FakeHost()
        ..resources['https://s/part-0'] = Uint8List.sublistView(body, 0, 120)
        ..resources['https://s/part-1'] = Uint8List.sublistView(body, 120, 240)
        ..ignoresRange.addAll(<String>['https://s/part-0', 'https://s/part-1']);
      final DownloadPlan plan = DownloadPlan(
        totalBytes: 240,
        parts: const <DownloadPart>[
          DownloadPart(
            index: 0,
            offset: 0,
            length: 120,
            sources: <DownloadSource>[DownloadSource(url: 'https://s/part-0')],
          ),
          DownloadPart(
            index: 1,
            offset: 120,
            length: 120,
            sources: <DownloadSource>[DownloadSource(url: 'https://s/part-1')],
          ),
        ],
      );

      final File out = await build(plan, host).download();
      expect(out.readAsBytesSync(), body);
    });

    test('整包来源忽略 Range 时必须断连换源，绝不消费整包', () async {
      // 这是最贵的坏行为：整包来源回 200 意味着 body 是整个 9.5 GB。若照单全收，
      // 每一片都会把整包下一遍。要求：立刻断连（cancelledStreams 增加）并换源。
      final Uint8List body = _payload(300);
      final _FakeHost host = _FakeHost()
        ..resources['https://bad/pack.zip'] = body
        ..resources['https://good/pack.zip'] = body
        ..ignoresRange.add('https://bad/pack.zip');
      final DownloadPlan plan = DownloadPlan(
        totalBytes: 300,
        parts: const <DownloadPart>[
          // 只造一片且偏移 > 0，好让「整包来源」的判定生效。
          DownloadPart(
            index: 0,
            offset: 0,
            length: 100,
            sources: <DownloadSource>[
              DownloadSource(url: 'https://good/pack.zip', remoteOffset: 0),
            ],
          ),
          DownloadPart(
            index: 1,
            offset: 100,
            length: 200,
            sources: <DownloadSource>[
              DownloadSource(url: 'https://bad/pack.zip', remoteOffset: 100),
              DownloadSource(url: 'https://good/pack.zip', remoteOffset: 100),
            ],
          ),
        ],
      );

      final File out = await build(plan, host).download();

      expect(out.readAsBytesSync(), body, reason: '换源后内容必须正确');
      expect(
        host.cancelledStreams,
        greaterThan(0),
        reason: '忽略 Range 的整包响应必须被断连，而不是读完',
      );
    });

    test('206 缺 Content-Range 视为畸形响应，换源而不是照写', () async {
      final Uint8List body = _payload(200);
      final _FakeHost host = _FakeHost()
        ..resources['https://weird/pack.zip'] = body
        ..resources['https://good/pack.zip'] = body
        ..omitsContentRange.add('https://weird/pack.zip');
      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>['https://weird/pack.zip', 'https://good/pack.zip'],
        totalBytes: body.length,
        partSize: 100,
      );

      final File out = await build(plan, host).download();
      expect(out.readAsBytesSync(), body);
    });

    test('服务器忽略 range-end 时取够即断，不让每片都把整包读完', () async {
      // 最贵的失效方式：服务器认 range 起点但一路发到 EOF。若不在取够时断连，
      // 3 片会各自读到文件尾 = 600 字节（9.5 GB 的包就是每片下整包）。
      final Uint8List body = _payload(300);
      final _FakeHost host = _FakeHost()
        ..resources['https://over/pack.zip'] = body
        ..overSends.add('https://over/pack.zip');
      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>['https://over/pack.zip'],
        totalBytes: body.length,
        partSize: 100,
      );

      final File out = await build(plan, host).download();

      expect(out.readAsBytesSync(), body);
      expect(out.lengthSync(), 300, reason: '超发不得把文件撑大');
      expect(
        host.deliveredBytes,
        lessThan(400),
        reason: '取够就该断连；读满 600 说明每片都把整包读完了',
      );
    });

    test('切片源比声明的片长时不得写过界（末片超发会把文件撑大）', () async {
      // 切片资源自身比清单声明的 length 长（上传错版本 / 服务端拼接错）。写过界
      // 会把预分配好的目标文件撑大，成品就不再是原文件。
      final Uint8List body = _payload(200);
      final Uint8List longTail = Uint8List(80)
        ..setRange(0, 50, body.sublist(150, 200))
        ..fillRange(50, 80, 0xee);
      final _FakeHost host = _FakeHost()
        ..resources['https://s/part-0'] = Uint8List.sublistView(body, 0, 150)
        ..resources['https://s/part-1'] = longTail
        // 切片源忽略 Range（回 200 整个资源）——只有这样才会真的超发；老实响应
        // Range 的切片源永远只发被要的那段，测不到写过界。
        ..ignoresRange.add('https://s/part-1');
      final DownloadPlan plan = DownloadPlan(
        totalBytes: 200,
        parts: const <DownloadPart>[
          DownloadPart(
            index: 0,
            offset: 0,
            length: 150,
            sources: <DownloadSource>[DownloadSource(url: 'https://s/part-0')],
          ),
          DownloadPart(
            index: 1,
            offset: 150,
            length: 50,
            sources: <DownloadSource>[DownloadSource(url: 'https://s/part-1')],
          ),
        ],
      );

      final File out = await build(plan, host).download();

      expect(out.lengthSync(), 200, reason: '成品长度必须等于计划总长');
      expect(out.readAsBytesSync(), body);
    });

    test('换源之间按 attempt 退避，最后一次失败后不再空等', () async {
      // 背靠背重试三次在抖动的移动网络上基本是三次一起失败；退避得真的被调用，
      // 且不该在「已经没有下一次」之后还等一轮。
      final _FakeHost host = _FakeHost()..dead.add('https://dead/pack.zip');
      final List<int> attempts = <int>[];
      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>['https://dead/pack.zip'],
        totalBytes: 100,
        partSize: 100,
      );

      await expectLater(
        build(
          plan,
          host,
          maxAttemptsPerPart: 3,
          retryBackoff: (int attempt) {
            attempts.add(attempt);
            return Duration.zero;
          },
        ).download(),
        throwsA(isA<SegmentedDownloadPartException>()),
      );

      expect(attempts, <int>[0, 1], reason: '3 次尝试之间只有 2 段等待，末次失败后直接报错');
    });

    test('所有来源都挂时抛 SegmentedDownloadPartException 且不产出成品', () async {
      final _FakeHost host = _FakeHost()..dead.add('https://dead/pack.zip');
      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>['https://dead/pack.zip'],
        totalBytes: 200,
        partSize: 100,
      );

      await expectLater(
        build(plan, host).download(),
        throwsA(isA<SegmentedDownloadPartException>()),
      );
      expect(dest().existsSync(), isFalse);
    });

    group('慢连接重连', () {
      // 每片 1000 字节。[bytesPerSecond] 按「片起点, 第几次连接」给速度；每秒到一块，
      // 时间是虚拟的。返回每片收到的 Range，按序。
      Future<List<String>> run({
        required int partCount,
        required int Function(int part, int connection) bytesPerSecond,
      }) async {
        final Uint8List body = _payload(partCount * 1000);
        final List<String> ranges = <String>[];
        final Map<int, int> connections = <int, int>{};
        Duration now = Duration.zero;

        Stream<List<int>> stream(int start, int end, int speed) async* {
          int at = start;
          while (at <= end) {
            now += const Duration(seconds: 1);
            final int to = math.min(at + speed, end + 1);
            yield body.sublist(at, to);
            at = to;
          }
        }

        final File out = await SegmentedDownloader(
          plan: DownloadPlan.ranged(
            urls: const <String>['https://a/pack.zip'],
            totalBytes: body.length,
            partSize: 1000,
          ),
          destination: dest(),
          partFile: part(),
          progressFile: progress(),
          concurrency: 1,
          maxAttemptsPerPart: 1,
          retryBackoff: (int _) => Duration.zero,
          monotonicClock: () => now,
          open: (Uri _, Map<String, String> headers) async {
            final String range = headers['range']!;
            ranges.add(range);
            final RegExpMatch m = RegExp(
              r'bytes=(\d+)-(\d+)',
            ).firstMatch(range)!;
            final int start = int.parse(m.group(1)!);
            final int end = int.parse(m.group(2)!);
            final int index = start ~/ 1000;
            final int connection = connections[index] =
                (connections[index] ?? 0) + 1;
            return ResumableDownloadResponse(
              statusCode: 206,
              headers: <String, String>{
                'content-range': 'bytes $start-$end/${body.length}',
              },
              stream: stream(start, end, bytesPerSecond(index, connection)),
            );
          },
        ).download();
        expect(out.readAsBytesSync(), body);
        return ranges;
      }

      test('收尾只剩一条慢连接：断开重连，从断点续，不占失败次数', () async {
        final List<String> ranges = await run(
          partCount: 3,
          bytesPerSecond: (int part, int connection) =>
              part == 2 && connection == 1 ? 5 : 100,
        );
        expect(ranges, <String>[
          'bytes=0-999',
          'bytes=1000-1999',
          'bytes=2000-2999',
          'bytes=2050-2999',
        ]);
      });

      test('整体都慢：不重连', () async {
        final List<String> ranges = await run(
          partCount: 3,
          bytesPerSecond: (int _, int _) => 5,
        );
        expect(ranges, hasLength(3));
      });

      test('重连后仍慢：最多重连 3 次，之后照常下完', () async {
        final List<String> ranges = await run(
          partCount: 3,
          bytesPerSecond: (int part, int _) => part == 2 ? 5 : 100,
        );
        expect(ranges, hasLength(3 + 3));
      });

      test('马上就下完的慢连接不断', () async {
        final List<String> ranges = await run(
          partCount: 3,
          // 每秒 24 字节（低于 100 的 1/4）需要 42 秒；前几次重连用完后不再断，
          // 且任何一次重连时剩余都超过一个窗口的量。
          bytesPerSecond: (int part, int _) => part == 2 ? 24 : 100,
        );
        final Iterable<int> starts = ranges
            .where((String r) => r.endsWith('-2999'))
            .map((String r) => int.parse(r.substring(6, r.indexOf('-'))));
        for (final int start in starts.skip(1)) {
          expect(3000 - start, greaterThan(24 * 10));
        }
      });

      test('多条同时在下：只断明显落后的那条', () async {
        final Uint8List body = _payload(6000);
        final Map<String, StreamController<List<int>>> open =
            <String, StreamController<List<int>>>{};
        final List<String> ranges = <String>[];
        Duration now = Duration.zero;
        Completer<void> advanced = Completer<void>();
        final Completer<void> reconnected = Completer<void>();

        final Future<File> job = SegmentedDownloader(
          plan: DownloadPlan.ranged(
            urls: const <String>['https://a/pack.zip'],
            totalBytes: 6000,
            partSize: 2000,
          ),
          destination: dest(),
          partFile: part(),
          progressFile: progress(),
          concurrency: 3,
          monotonicClock: () => now,
          onProgress: (int received, int _) {
            if (received > 0 && !advanced.isCompleted) advanced.complete();
          },
          open: (Uri _, Map<String, String> headers) async {
            final String range = headers['range']!;
            ranges.add(range);
            final StreamController<List<int>> c = StreamController<List<int>>();
            open[range] = c;
            if (ranges.length == 4) reconnected.complete();
            return ResumableDownloadResponse(
              statusCode: 206,
              headers: <String, String>{
                'content-range': '${range.replaceFirst('=', ' ')}/6000',
              },
              stream: c.stream,
            );
          },
        ).download();

        Future<void> send(String range, int from, int to) async {
          advanced = Completer<void>();
          open[range]!.add(body.sublist(from, to));
          await advanced.future;
        }

        while (open.length < 3) {
          await Future<void>.delayed(Duration.zero);
        }
        // 先各送一块，确认三条都已开始计时，再推进时钟。
        await send('bytes=0-1999', 0, 10);
        await send('bytes=2000-3999', 2000, 2010);
        await send('bytes=4000-5999', 4000, 4001);
        now += const Duration(seconds: 10);
        await send('bytes=0-1999', 10, 1000);
        await send('bytes=2000-3999', 2010, 3000);
        await send('bytes=4000-5999', 4001, 4010);
        await reconnected.future;
        expect(ranges.last, 'bytes=4010-5999');

        open['bytes=0-1999']!.add(body.sublist(1000, 2000));
        open['bytes=2000-3999']!.add(body.sublist(3000, 4000));
        open['bytes=4010-5999']!.add(body.sublist(4010, 6000));
        expect((await job).readAsBytesSync(), body);
        expect(ranges, hasLength(4));
      });
    });

    test('整包还在前进时，一片连续超时只排回队尾，不判整包失败（BUG-7087）', () async {
      final Uint8List body = _payload(100);
      final StreamController<List<int>> part0 = StreamController<List<int>>();
      Completer<void> advanced = Completer<void>();
      int part1Opens = 0;
      const String url = 'https://a/pack.zip';
      ResumableDownloadResponse ranged(
        int start,
        int end,
        Stream<List<int>> s,
      ) => ResumableDownloadResponse(
        statusCode: 206,
        headers: <String, String>{'content-range': 'bytes $start-$end/100'},
        stream: s,
      );

      final File out = await SegmentedDownloader(
        plan: DownloadPlan.ranged(
          urls: const <String>[url],
          totalBytes: 100,
          partSize: 50,
        ),
        destination: dest(),
        partFile: part(),
        progressFile: progress(),
        concurrency: 2,
        maxAttemptsPerPart: 1,
        retryBackoff: (int _) => Duration.zero,
        onProgress: (int received, int _) {
          if (received > 0 && !advanced.isCompleted) advanced.complete();
        },
        open: (Uri _, Map<String, String> headers) async {
          if (headers['range'] == 'bytes=0-49') {
            return ranged(0, 49, part0.stream);
          }
          part1Opens += 1;
          if (part1Opens <= 4) {
            // 第 0 片确实收到 10 字节之后，第 1 片才超时。
            final int from = (part1Opens - 1) * 10;
            advanced = Completer<void>();
            part0.add(body.sublist(from, from + 10));
            await advanced.future;
            throw TimeoutException('no response');
          }
          part0.add(body.sublist(40, 50));
          return ranged(50, 99, Stream<List<int>>.value(body.sublist(50)));
        },
      ).download();

      expect(out.readAsBytesSync(), body);
      expect(part1Opens, 5);
    });

    test('失败要分清「来源分不了片」与「网络不通」（BUG-7087）', () async {
      Future<SegmentedDownloadPartException> failWith(
        Future<ResumableDownloadResponse> Function() respond,
      ) async {
        try {
          await SegmentedDownloader(
            plan: DownloadPlan.single(
              urls: const <String>['https://a/pack.zip'],
              totalBytes: 100,
            ),
            destination: dest(),
            partFile: part(),
            progressFile: progress(),
            retryBackoff: (int _) => Duration.zero,
            open: (Uri _, Map<String, String> _) => respond(),
          ).download();
        } on SegmentedDownloadPartException catch (e) {
          return e;
        }
        fail('应当失败');
      }

      Future<ResumableDownloadResponse> status(int code) async =>
          ResumableDownloadResponse.bytes(
            statusCode: code,
            body: const <int>[],
          );

      expect((await failWith(() => status(403))).sourcesUnusable, isTrue);
      expect((await failWith(() => status(429))).sourcesUnusable, isFalse);
      expect((await failWith(() => status(503))).sourcesUnusable, isFalse);
      expect(
        (await failWith(
          () async => throw TimeoutException('no response'),
        )).sourcesUnusable,
        isFalse,
      );
    });

    test('一片判死整包后，其余片收到下一块就退出，不再下完（BUG-7087）', () async {
      final StreamController<List<int>> part0 = StreamController<List<int>>();
      bool part0Cancelled = false;
      part0.onCancel = () => part0Cancelled = true;

      final Future<File> job = SegmentedDownloader(
        plan: DownloadPlan.ranged(
          urls: const <String>['https://a/pack.zip'],
          totalBytes: 100,
          partSize: 50,
        ),
        destination: dest(),
        partFile: part(),
        progressFile: progress(),
        concurrency: 2,
        maxAttemptsPerPart: 1,
        retryBackoff: (int _) => Duration.zero,
        open: (Uri _, Map<String, String> headers) async {
          if (headers['range'] == 'bytes=0-49') {
            return ResumableDownloadResponse(
              statusCode: 206,
              headers: const <String, String>{
                'content-range': 'bytes 0-49/100',
              },
              stream: part0.stream,
            );
          }
          // 第 1 片被拒绝（403）；过一会儿第 0 片才来下一块，之后再也不来。
          Timer(
            const Duration(milliseconds: 50),
            () => part0.add(List<int>.filled(10, 1)),
          );
          return ResumableDownloadResponse.bytes(
            statusCode: 403,
            body: const <int>[],
          );
        },
      ).download();

      await expectLater(
        job.timeout(const Duration(seconds: 10)),
        throwsA(
          isA<SegmentedDownloadPartException>().having(
            (SegmentedDownloadPartException e) => e.partIndex,
            'partIndex',
            1,
          ),
        ),
      );
      expect(part0Cancelled, isTrue);
    });

    test('Error（原生库加载失败 / 程序错误）不换源重试，原样抛出（BUG-5813）', () async {
      final Error fatal = StateError('simulated native load failure');
      int opened = 0;
      final List<int> backoffs = <int>[];
      await expectLater(
        SegmentedDownloader(
          plan: DownloadPlan.ranged(
            urls: const <String>['https://a/pack.zip', 'https://b/pack.zip'],
            totalBytes: 200,
            partSize: 100,
          ),
          destination: dest(),
          partFile: part(),
          progressFile: progress(),
          concurrency: 1,
          retryBackoff: (int attempt) {
            backoffs.add(attempt);
            return Duration.zero;
          },
          open: (Uri uri, Map<String, String> headers) {
            opened++;
            throw fatal;
          },
        ).download(),
        throwsA(same(fatal)),
      );
      expect(opened, 1);
      expect(backoffs, isEmpty);
      expect(dest().existsSync(), isFalse);
    });
  });

  group('断点续传', () {
    test('中断后重跑只补未完成的片', () async {
      final Uint8List body = _payload(400);
      final _FakeHost first = _FakeHost()
        ..resources['https://a/pack.zip'] = body
        // 后两片的来源挂掉，前两片能下完。
        ..dead.add('https://b/pack.zip');
      final DownloadPlan plan = DownloadPlan(
        totalBytes: 400,
        version: 'v1',
        parts: const <DownloadPart>[
          DownloadPart(
            index: 0,
            offset: 0,
            length: 100,
            sources: <DownloadSource>[
              DownloadSource(url: 'https://a/pack.zip', remoteOffset: 0),
            ],
          ),
          DownloadPart(
            index: 1,
            offset: 100,
            length: 100,
            sources: <DownloadSource>[
              DownloadSource(url: 'https://a/pack.zip', remoteOffset: 100),
            ],
          ),
          DownloadPart(
            index: 2,
            offset: 200,
            length: 100,
            sources: <DownloadSource>[
              DownloadSource(url: 'https://b/pack.zip', remoteOffset: 200),
            ],
          ),
          DownloadPart(
            index: 3,
            offset: 300,
            length: 100,
            sources: <DownloadSource>[
              DownloadSource(url: 'https://b/pack.zip', remoteOffset: 300),
            ],
          ),
        ],
      );

      await expectLater(
        build(plan, first, concurrency: 1).download(),
        throwsA(isA<SegmentedDownloadPartException>()),
      );
      expect(progress().existsSync(), isTrue, reason: '进度必须留下供续传');
      expect(part().lengthSync(), 400, reason: '半截文件是预分配的完整大小');

      // 第二轮：全部来源健康。
      final _FakeHost second = _FakeHost()
        ..resources['https://a/pack.zip'] = body
        ..resources['https://b/pack.zip'] = body;
      final DownloadPlan plan2 = DownloadPlan(
        totalBytes: 400,
        version: 'v1',
        parts: plan.parts,
      );

      final File out = await build(plan2, second, concurrency: 1).download();

      expect(out.readAsBytesSync(), body);
      final Set<String?> retried = second.requests
          .map((MapEntry<String, String?> e) => e.value)
          .toSet();
      expect(
        retried.contains('bytes=0-99'),
        isFalse,
        reason: '第 0 片上一轮已完成，不该重下',
      );
      expect(
        retried.contains('bytes=100-199'),
        isFalse,
        reason: '第 1 片上一轮已完成，不该重下',
      );
    });

    test('计划版本变了（服务端换包）时进度整份作废', () async {
      final Uint8List body = _payload(200);
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = body;
      // 预置一份「旧包」的进度。
      progress().writeAsStringSync(
        json.encode(<String, Object?>{
          'version': 1,
          'totalBytes': 200,
          'planVersion': 'OLD',
          'sha256': null,
          'parts': <String, int>{'0': 100},
        }),
      );

      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>['https://a/pack.zip'],
        totalBytes: 200,
        partSize: 100,
        version: 'NEW',
      );
      final File out = await build(plan, host).download();

      expect(out.readAsBytesSync(), body);
      final Set<String?> ranges = host.requests
          .map((MapEntry<String, String?> e) => e.value)
          .toSet();
      expect(
        ranges.contains('bytes=0-99'),
        isTrue,
        reason: '换包后第 0 片必须重下，不能把旧包字节当断点',
      );
    });
  });

  group('完整性', () {
    test('单片 sha256 不符时清零该片并最终失败，不产出成品', () async {
      final Uint8List body = _payload(200);
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = body;
      final DownloadPlan plan = DownloadPlan(
        totalBytes: 200,
        parts: <DownloadPart>[
          DownloadPart(
            index: 0,
            offset: 0,
            length: 100,
            sha256: _sha256Of(body.sublist(0, 100)),
            sources: const <DownloadSource>[
              DownloadSource(url: 'https://a/pack.zip', remoteOffset: 0),
            ],
          ),
          DownloadPart(
            index: 1,
            offset: 100,
            length: 100,
            // 故意写错的摘要。
            sha256: 'f' * 64,
            sources: const <DownloadSource>[
              DownloadSource(url: 'https://a/pack.zip', remoteOffset: 100),
            ],
          ),
        ],
      );

      await expectLater(
        build(plan, host).download(),
        throwsA(isA<SegmentedDownloadPartException>()),
      );
      expect(dest().existsSync(), isFalse);
    });

    test('整包 sha256 不符时删档并抛完整性异常', () async {
      final Uint8List body = _payload(200);
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = body;
      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>['https://a/pack.zip'],
        totalBytes: 200,
        partSize: 100,
        sha256: 'a' * 64,
      );

      await expectLater(
        build(plan, host).download(),
        throwsA(isA<ResumableDownloadIntegrityException>()),
      );
      expect(dest().existsSync(), isFalse);
      expect(part().existsSync(), isFalse, reason: '坏包不留');
      expect(progress().existsSync(), isFalse);
    });

    test('每片都带摘要时跳过整包重读（逐片校验已更强）', () async {
      final Uint8List body = _payload(200);
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = body;
      final DownloadPlan plan = DownloadPlan(
        totalBytes: 200,
        // 整包摘要故意写错：逐片摘要全对时不该再读一遍 9.5 GB 去核它。
        sha256: 'b' * 64,
        parts: <DownloadPart>[
          DownloadPart(
            index: 0,
            offset: 0,
            length: 100,
            sha256: _sha256Of(body.sublist(0, 100)),
            sources: const <DownloadSource>[
              DownloadSource(url: 'https://a/pack.zip', remoteOffset: 0),
            ],
          ),
          DownloadPart(
            index: 1,
            offset: 100,
            length: 100,
            sha256: _sha256Of(body.sublist(100, 200)),
            sources: const <DownloadSource>[
              DownloadSource(url: 'https://a/pack.zip', remoteOffset: 100),
            ],
          ),
        ],
      );

      final File out = await build(plan, host).download();
      expect(out.readAsBytesSync(), body);
    });
  });

  group('取消', () {
    test('取消时抛取消异常、保留半截与进度、不产出成品', () async {
      final Uint8List body = _payload(1000);
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = body;
      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>['https://a/pack.zip'],
        totalBytes: body.length,
        partSize: 100,
      );
      // 第一片收到一部分之后才取消。以前是「真睡 5ms 再置位」：机器快时 5ms 内
      // 10 片可能已下完（不抛取消），机器慢时可能一个字节都没收——都与被测语义无关。
      // 改成按已投递字节触发，取消点确定地落在第一片中途。
      final Future<File> future = build(
        plan,
        host,
        concurrency: 1,
        isCancelled: () => host.deliveredBytes >= 50,
      ).download();

      await expectLater(
        future,
        throwsA(isA<SegmentedDownloadCancelledException>()),
      );
      expect(dest().existsSync(), isFalse);
      expect(part().existsSync(), isTrue, reason: '半截保留供下次续传');
    });
  });

  group('已完成', () {
    test('成品已存在时直接返回，不发任何请求', () async {
      final Uint8List body = _payload(100);
      dest().writeAsBytesSync(body);
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = body;
      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>['https://a/pack.zip'],
        totalBytes: body.length,
        partSize: 50,
      );

      final File out = await build(plan, host).download();

      expect(out.path, dest().path);
      expect(host.requests, isEmpty);
    });
  });

  group('校验子按来源分开、换包整份作废', () {
    DownloadPlan onePlan(int partSize) => DownloadPlan.ranged(
      urls: const <String>['https://a/pack.zip'],
      totalBytes: 200,
      partSize: partSize,
      version: 'v1',
    );

    test('两个镜像 ETag 不同：各认各的校验子，不被当成换包', () async {
      final Uint8List body = _payload(400);
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = body
        ..resources['https://b/pack.zip'] = body
        ..etagByUrl['https://a/pack.zip'] = '"cf-1"'
        ..etagByUrl['https://b/pack.zip'] = '"gh-1"';
      final DownloadPlan plan = DownloadPlan.ranged(
        urls: const <String>['https://a/pack.zip', 'https://b/pack.zip'],
        totalBytes: 400,
        partSize: 50,
        version: 'v1',
      );

      final File out = await build(plan, host).download();

      expect(out.readAsBytesSync(), body);
      final Set<String> used = host.requests
          .map((MapEntry<String, String?> e) => e.key)
          .toSet();
      expect(
        used,
        containsAll(<String>['https://a/pack.zip', 'https://b/pack.zip']),
      );
    });

    test('If-Range 对不上（服务端换包）→ 抛换包异常，半截与进度都删掉', () async {
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = _payload(200);

      await expectLater(
        SegmentedDownloader(
          plan: onePlan(50),
          destination: dest(),
          partFile: part(),
          progressFile: progress(),
          open: host.open,
          sourceProbe: const DownloadSourceProbeReport(
            ranged: <String, RangedDownloadProbe>{
              'https://a/pack.zip': RangedDownloadProbe(
                totalBytes: 200,
                validator: '"old"',
              ),
            },
          ),
          retryBackoff: (int _) => Duration.zero,
        ).download(),
        throwsA(isA<SegmentedDownloadResourceChangedException>()),
      );
      expect(part().existsSync(), isFalse);
      expect(progress().existsSync(), isFalse);
      expect(dest().existsSync(), isFalse);
    });

    test('上次记下的校验子与这次探到的不同 → 旧进度作废、整包重下', () async {
      final Uint8List body = _payload(200);
      final DownloadPlan plan = onePlan(50);
      part().writeAsBytesSync(Uint8List(200));
      progress().writeAsStringSync(
        json.encode(<String, Object?>{
          'version': 1,
          'totalBytes': 200,
          'planVersion': 'v1',
          'sha256': null,
          'layout': plan.layoutSignature,
          'validators': <String, String>{'https://a/pack.zip': '"old"'},
          'parts': <String, int>{'0': 50, '1': 50},
        }),
      );
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = body;

      final File out = await SegmentedDownloader(
        plan: plan,
        destination: dest(),
        partFile: part(),
        progressFile: progress(),
        open: host.open,
        sourceProbe: const DownloadSourceProbeReport(
          ranged: <String, RangedDownloadProbe>{
            'https://a/pack.zip': RangedDownloadProbe(
              totalBytes: 200,
              validator: '"v1"',
            ),
          },
        ),
        retryBackoff: (int _) => Duration.zero,
      ).download();

      expect(out.readAsBytesSync(), body, reason: '旧包的字节不能拼进新包');
      expect(
        host.requests.map((MapEntry<String, String?> e) => e.value),
        contains('bytes=0-49'),
      );
    });

    test('旧版进度的单个 validator 迁成首个来源的条目：续传首轮照样带 If-Range', () async {
      final DownloadPlan plan = onePlan(50);
      part().writeAsBytesSync(Uint8List(200));
      progress().writeAsStringSync(
        json.encode(<String, Object?>{
          'version': 1,
          'totalBytes': 200,
          'planVersion': 'v1',
          'sha256': null,
          'layout': plan.layoutSignature,
          'validator': '"old"',
          'parts': <String, int>{'0': 50, '1': 50},
        }),
      );
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = _payload(200);

      await expectLater(
        SegmentedDownloader(
          plan: plan,
          destination: dest(),
          partFile: part(),
          progressFile: progress(),
          open: host.open,
          retryBackoff: (int _) => Duration.zero,
        ).download(),
        throwsA(isA<SegmentedDownloadResourceChangedException>()),
        reason: '迁过来的旧校验子与服务端当前版本不符 = 换包，旧半截不能拼进新包',
      );
    });

    test('切法变了（片表签名不同）→ 按片序号记的进度作废', () async {
      final Uint8List body = _payload(200);
      final DownloadPlan oldPlan = onePlan(100);
      final DownloadPlan newPlan = onePlan(50);
      expect(oldPlan.layoutSignature, isNot(newPlan.layoutSignature));
      part().writeAsBytesSync(Uint8List(200));
      progress().writeAsStringSync(
        json.encode(<String, Object?>{
          'version': 1,
          'totalBytes': 200,
          'planVersion': 'v1',
          'sha256': null,
          'layout': oldPlan.layoutSignature,
          'parts': <String, int>{'0': 100},
        }),
      );
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = body;

      final File out = await build(newPlan, host).download();

      expect(out.readAsBytesSync(), body);
    });

    test(
      '断网时各片同时落进度：进度文件完整，记下每一片（BUG-7087-update-segment-timeout-drops-progress）',
      () async {
        const int count = 16;
        const int partBytes = 1000;
        final Uint8List body = _payload(count * partBytes);
        final _FakeHost host = _FakeHost()
          ..resources['https://a/pack.zip'] = body;
        final List<StreamController<List<int>>> live =
            <StreamController<List<int>>>[];
        await expectLater(
          SegmentedDownloader(
            plan: DownloadPlan.ranged(
              urls: const <String>['https://a/pack.zip'],
              totalBytes: body.length,
              partSize: partBytes,
              version: 'v1',
            ),
            destination: dest(),
            partFile: part(),
            progressFile: progress(),
            concurrency: count,
            maxAttemptsPerPart: 1,
            retryBackoff: (int _) => Duration.zero,
            open: (Uri uri, Map<String, String> headers) async {
              final ResumableDownloadResponse r = await host.open(uri, headers);
              unawaited(r.stream.drain<void>());
              final int index = live.length;
              if (index >= count) throw const SocketException('offline');
              final StreamController<List<int>> c =
                  StreamController<List<int>>();
              live.add(c);
              // 位数各不相同，叠写出来的 JSON 必然是坏的。
              c.add(body.sublist(0, 1 + index * index));
              if (live.length == count) {
                Timer(const Duration(milliseconds: 50), () {
                  for (final StreamController<List<int>> s in live) {
                    s.addError(const SocketException('offline'));
                    unawaited(s.close());
                  }
                });
              }
              return ResumableDownloadResponse(
                statusCode: r.statusCode,
                headers: r.headers,
                stream: c.stream,
              );
            },
          ).download(),
          throwsA(isA<SegmentedDownloadPartException>()),
        );
        expect(await SegmentedDownloader.hasSavedProgress(progress()), isTrue);
        final Map<String, dynamic> saved =
            json.decode(await progress().readAsString())
                as Map<String, dynamic>;
        expect(saved['parts'], hasLength(count));
      },
    );

    test('续不上的旧进度当场删掉，不被当成已收过字节', () async {
      await progress().writeAsString(
        json.encode(<String, Object?>{
          'version': 1,
          'totalBytes': 200,
          'planVersion': 'old',
          'parts': <String, int>{'0': 50},
        }),
      );
      expect(await SegmentedDownloader.hasSavedProgress(progress()), isTrue);
      await expectLater(
        SegmentedDownloader(
          plan: onePlan(100),
          destination: dest(),
          partFile: part(),
          progressFile: progress(),
          concurrency: 1,
          maxAttemptsPerPart: 1,
          retryBackoff: (int _) => Duration.zero,
          open: (Uri _, Map<String, String> _) async =>
              throw const SocketException('offline'),
        ).download(),
        throwsA(isA<SegmentedDownloadPartException>()),
      );
      expect(await SegmentedDownloader.hasSavedProgress(progress()), isFalse);
    });

    test('正文中途断流：已写前缀记成已收，重试从断点续，进度不超过总长', () async {
      final Uint8List body = _payload(200);
      final _FakeHost host = _FakeHost()
        ..resources['https://a/pack.zip'] = body;
      bool failedOnce = false;
      final List<int> received = <int>[];

      final File out = await SegmentedDownloader(
        plan: onePlan(100),
        destination: dest(),
        partFile: part(),
        progressFile: progress(),
        concurrency: 1,
        retryBackoff: (int _) => Duration.zero,
        onProgress: (int got, int _) => received.add(got),
        open: (Uri uri, Map<String, String> headers) async {
          final ResumableDownloadResponse r = await host.open(uri, headers);
          final String? range = headers['range'] ?? headers['Range'];
          if (!failedOnce && range == 'bytes=100-199') {
            failedOnce = true;
            final StreamController<List<int>> c = StreamController<List<int>>();
            scheduleMicrotask(() {
              c.add(body.sublist(100, 130));
              c.addError(const SocketException('mid-stream reset'));
              c.close();
            });
            unawaited(r.stream.drain<void>());
            return ResumableDownloadResponse(
              statusCode: r.statusCode,
              headers: r.headers,
              stream: c.stream,
            );
          }
          return r;
        },
      ).download();

      expect(out.readAsBytesSync(), body);
      expect(received.every((int v) => v <= 200), isTrue);
      expect(
        host.requests.map((MapEntry<String, String?> e) => e.value),
        contains('bytes=130-199'),
        reason: '断流前已写的 30 字节不重下',
      );
    });
  });

  group('DownloadPlan.forConnections', () {
    test('切成连接数片、恰好铺满、单片判定', () {
      final DownloadPlan plan = DownloadPlan.forConnections(
        urls: const <String>['https://a/pack.zip'],
        totalBytes: 10,
        connectionCount: 4,
        minPartBytes: 2,
      );
      expect(plan.parts, hasLength(4));
      expect(plan.parts.last.end, 10);
      expect(
        DownloadPlan.forConnections(
          urls: const <String>['https://a/pack.zip'],
          totalBytes: 3,
          connectionCount: 4,
          minPartBytes: 2,
        ).isSinglePart,
        isTrue,
      );
    });
  });
}
