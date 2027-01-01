import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/updates/release_model.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';
import 'package:fushi_engine/utils/misc/download_plan.dart';
import 'package:fushi_engine/utils/misc/resumable_downloader.dart';

void main() {
  group('DownloadPlan.forConnections（自更新与推荐包共用的分片规划）', () {
    test('小文件（< 2*minPartBytes）→ 单片（多线程无收益）', () {
      final DownloadPlan plan = DownloadPlan.forConnections(
        urls: const <String>['https://example.com/a'],
        totalBytes: 3 * 1024 * 1024,
        connectionCount: 4,
        minPartBytes: 4 * 1024 * 1024,
      );
      expect(plan.isSinglePart, isTrue);
      expect(plan.parts.single.length, 3 * 1024 * 1024);
    });

    test('connectionCount 被 clamp 到 1..kMaxConnections', () {
      expect(
        DownloadPlan.partCountForConnections(
          totalBytes: 100 * 1024 * 1024,
          connectionCount: 0,
        ),
        1,
      );
      expect(
        DownloadPlan.partCountForConnections(
          totalBytes: 800 * 1024 * 1024,
          connectionCount: 99,
        ),
        DownloadPlan.kMaxConnections,
      );
    });

    test('正常切分：恰好铺满整文件、片数 = 连接数', () {
      final DownloadPlan plan = DownloadPlan.forConnections(
        urls: const <String>['https://example.com/a'],
        totalBytes: 100,
        connectionCount: 4,
        minPartBytes: 10,
      );
      expect(plan.parts, hasLength(4));
      expect(plan.parts.first.offset, 0);
      expect(plan.parts.last.end, 100);
    });

    test('片数受 minPartBytes 约束：不会切出比它还小的片', () {
      expect(
        DownloadPlan.partCountForConnections(
          totalBytes: 10 * 1024 * 1024,
          connectionCount: 4,
          minPartBytes: 4 * 1024 * 1024,
        ),
        lessThanOrEqualTo(2),
      );
    });
  });

  group('downloadUpdateAsset 多线程分片', () {
    late Directory updatesDir;

    setUp(() async {
      updatesDir = await Directory.systemTemp.createTemp('fushi-update-seg');
    });

    tearDown(() async {
      if (updatesDir.existsSync()) {
        await _deleteDirectoryWithRetry(updatesDir);
      }
    });

    test('总大小足够时并发多段 206 → 正确 Range 头 + concat 正确 + promote', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);

      final List<String> rangeHeaders = <String>[];
      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url],
        connectionCount: 4,
        partsPerConnection: 1,
        minSegmentBytes: _minSeg,
        openUrl: (Uri _, Map<String, String> headers) async {
          final String? range = headers[HttpHeaders.rangeHeader];
          rangeHeaders.add(range ?? '<none>');
          return _rangeResponse(payload, range);
        },
      );

      // 4 段 → 4 个 Range 请求（外加探针复用首段，不额外请求）
      expect(rangeHeaders.length, greaterThanOrEqualTo(4));
      // 每个请求都带 Range 头（分段必须显式 Range）
      expect(
        rangeHeaders.where((String r) => r.startsWith('bytes=')).length,
        greaterThanOrEqualTo(4),
      );
      // concat 正确 = 整文件按字节序还原
      expect(await file.readAsBytes(), payload);
      expect(
        file.path,
        UpdateDownloadPaths.forAsset(updatesDir, asset).file.path,
      );
    });

    test('默认 8 条连接、切 16 片：先下完的连接接着领片', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      final Set<String> ranges = <String>{};
      final Completer<void> eightOpen = Completer<void>();
      int inFlight = 0;
      int maxInFlight = 0;

      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url],
        minSegmentBytes: _minSeg,
        openUrl: (Uri _, Map<String, String> headers) async {
          final String? range = headers[HttpHeaders.rangeHeader];
          if (range == 'bytes=0-0') return _rangeResponse(payload, range);
          ranges.add(range!);
          inFlight += 1;
          if (inFlight > maxInFlight) maxInFlight = inFlight;
          if (inFlight == 8 && !eightOpen.isCompleted) eightOpen.complete();
          await eightOpen.future;
          inFlight -= 1;
          return _rangeResponse(payload, range);
        },
      );

      expect(await file.readAsBytes(), payload);
      expect(ranges, hasLength(16));
      expect(maxInFlight, 8);
    });

    test('分片引擎随机写单个预分配文件，完成后不留分片半截 / 进度 / 旧式分段文件', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url],
        connectionCount: 4,
        partsPerConnection: 1,
        minSegmentBytes: _minSeg,
        openUrl: (Uri _, Map<String, String> headers) async =>
            _rangeResponse(payload, headers[HttpHeaders.rangeHeader]),
      );
      expect(await file.readAsBytes(), payload);
      // staging 根下不应残留 .part.<i> 分段文件
      final UpdateDownloadPaths paths = UpdateDownloadPaths.forAsset(
        updatesDir,
        asset,
      );
      if (paths.stagingRoot.existsSync()) {
        final List<String> leftover = paths.stagingRoot
            .listSync(recursive: true)
            .whereType<File>()
            .map((File f) => f.path)
            .where(
              (String p) =>
                  RegExp(r'\.part\.\d+$').hasMatch(p) ||
                  p.contains('.segments'),
            )
            .toList();
        expect(leftover, isEmpty, reason: '分片半截与进度必须在 promote 后清理');
      }
    });

    test('progress 单调升至 1.0，diagnostics.receivedBytes 汇总各段', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      final List<double> progressValues = <double>[];
      final List<UpdateDownloadDiagnostics> diagnostics =
          <UpdateDownloadDiagnostics>[];

      await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url],
        connectionCount: 4,
        partsPerConnection: 1,
        minSegmentBytes: _minSeg,
        openUrl: (Uri _, Map<String, String> headers) async =>
            _rangeResponse(payload, headers[HttpHeaders.rangeHeader]),
        onProgress: progressValues.add,
        onDiagnostics: diagnostics.add,
      );

      expect(progressValues, isNotEmpty);
      expect(progressValues.last, closeTo(1.0, 1e-9));
      // 单调不减
      for (int i = 1; i < progressValues.length; i++) {
        expect(
          progressValues[i],
          greaterThanOrEqualTo(progressValues[i - 1]),
          reason: '进度不应回退',
        );
      }
      // 最终 diagnostics 的 receivedBytes 应等于整文件大小（Σ各段）
      expect(diagnostics.last.receivedBytes, payload.length);
      expect(diagnostics.last.totalBytes, payload.length);
    });

    test('首段探针返 200（源不支持 Range）→ 退化单线程，仍下完整文件', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      var requestCount = 0;

      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url],
        connectionCount: 4,
        partsPerConnection: 1,
        minSegmentBytes: _minSeg,
        openUrl: (Uri _, Map<String, String> headers) async {
          requestCount += 1;
          // 服务器忽略 Range，始终返回 200 整文件
          return UpdateDownloadResponse(
            statusCode: HttpStatus.ok,
            headers: <String, String>{
              HttpHeaders.contentLengthHeader: '${payload.length}',
            },
            stream: Stream<List<int>>.value(payload),
          );
        },
      );

      expect(await file.readAsBytes(), payload);
      // 退化单线程不应发起 4 段并发；最多 探针(1) + 单线程(1) = 2 次
      expect(requestCount, lessThanOrEqualTo(2));
    });

    test('来源拒绝取某段（403）→ 退化单线程 → 仍成功，并如实报「从头重下」', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      var segmentedMode = true;
      final List<DownloadResumeOutcome> outcomes = <DownloadResumeOutcome>[];

      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url],
        connectionCount: 4,
        partsPerConnection: 1,
        minSegmentBytes: _minSeg,
        openUrl: (Uri _, Map<String, String> headers) async {
          final String? range = headers[HttpHeaders.rangeHeader];
          // 分段阶段：探针成功（让它判定可分段），但非首段一律被拒绝。
          if (segmentedMode && range != null && range.startsWith('bytes=')) {
            final int start = int.parse(
              RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!,
            );
            if (start > 0) {
              // 首段写完才答复，保证此刻确有会被作废的分片进度。
              await Future<void>.delayed(const Duration(milliseconds: 100));
              return UpdateDownloadResponse.bytes(
                statusCode: HttpStatus.forbidden,
                body: const <int>[],
              );
            }
            return _rangeResponse(payload, range);
          }
          // 退化后单线程从零整文件
          segmentedMode = false;
          return UpdateDownloadResponse(
            statusCode: HttpStatus.ok,
            headers: <String, String>{
              HttpHeaders.contentLengthHeader: '${payload.length}',
            },
            stream: Stream<List<int>>.value(payload),
          );
        },
        onDiagnostics: (UpdateDownloadDiagnostics d) =>
            outcomes.add(d.resumeOutcome),
      );

      // 整体退化单线程后仍拿到完整正确文件（无半成品 promote）
      expect(await file.readAsBytes(), payload);
      expect(outcomes.last, DownloadResumeOutcome.restartedFromZero);
    });

    test('下到一半断网 → 报失败但保留已下的片，绝不退单流从零重下（BUG-7087）', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);

      Future<File> run(
        Future<UpdateDownloadResponse> Function(String? range) respond, {
        void Function(double)? onProgress,
      }) => downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url],
        connectionCount: 4,
        partsPerConnection: 1,
        minSegmentBytes: _minSeg,
        onProgress: onProgress,
        openUrl: (Uri _, Map<String, String> headers) =>
            respond(headers[HttpHeaders.rangeHeader]),
      );
      bool isSingleStream(String? range) =>
          range == null || range.endsWith('-');

      // 第一次：首片下完，其余片一直连不上。
      final List<String?> firstRun = <String?>[];
      await expectLater(
        run((String? range) async {
          firstRun.add(range);
          if (range == 'bytes=0-0' || range == 'bytes=0-7') {
            return _rangeResponse(payload, range);
          }
          throw const SocketException('network unreachable');
        }),
        throwsA(isA<SocketException>()),
      );
      expect(firstRun.where(isSingleStream), isEmpty);

      // 第二次：网还没好，连探针都不通。进度仍要留着。
      final List<String?> secondRun = <String?>[];
      await expectLater(
        run((String? range) async {
          secondRun.add(range);
          throw const SocketException('network unreachable');
        }),
        throwsA(isA<SocketException>()),
      );
      expect(secondRun.where(isSingleStream), isEmpty);

      // 第三次：网好了，从 25% 续上，只补没下完的片。
      final List<String?> thirdRun = <String?>[];
      final List<double> progress = <double>[];
      final File file = await run((String? range) async {
        thirdRun.add(range);
        return _rangeResponse(payload, range);
      }, onProgress: progress.add);
      expect(await file.readAsBytes(), payload);
      expect(thirdRun, isNot(contains('bytes=0-7')));
      expect(progress.first, closeTo(8 / 32, 1e-9));
    });

    test('分段间 ETag 不一致（镜像共享 IP 轮换后端）→ 整体放弃分段回退单线程', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      var probeServed = false;
      var fellBackToSingle = false;

      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url],
        connectionCount: 4,
        partsPerConnection: 1,
        minSegmentBytes: _minSeg,
        openUrl: (Uri _, Map<String, String> headers) async {
          final String? range = headers[HttpHeaders.rangeHeader];
          if (range != null && range.startsWith('bytes=')) {
            final int start = int.parse(
              RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!,
            );
            if (start == 0 && !probeServed) {
              probeServed = true;
              // 探针段返回 etag "v1"
              return _rangeResponse(payload, range, etag: '"server-v1"');
            }
            // 后续段：If-Range 不再匹配（后端换了），服务器返回 200 整文件
            // = If-Range 语义下 ETag 变更的表现，必须触发整体作废重切/退单线程。
            return UpdateDownloadResponse(
              statusCode: HttpStatus.ok,
              headers: <String, String>{
                HttpHeaders.contentLengthHeader: '${payload.length}',
                HttpHeaders.etagHeader: '"server-v2"',
              },
              stream: Stream<List<int>>.value(payload),
            );
          }
          // 退化单线程整文件
          fellBackToSingle = true;
          return UpdateDownloadResponse(
            statusCode: HttpStatus.ok,
            headers: <String, String>{
              HttpHeaders.contentLengthHeader: '${payload.length}',
              HttpHeaders.etagHeader: '"server-v2"',
            },
            stream: Stream<List<int>>.value(payload),
          );
        },
      );

      // concat 后 sha256 一致（因为退单线程重下整文件），最终文件正确
      expect(await file.readAsBytes(), payload);
      expect(fellBackToSingle, isTrue, reason: 'ETag 不一致必须放弃并发分段、退回单线程整体重下');
    });

    test('某片被截断 → 当传输失败重试 / 退单流，绝不 promote 截断的包', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);

      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url],
        connectionCount: 4,
        partsPerConnection: 1,
        minSegmentBytes: _minSeg,
        openUrl: (Uri _, Map<String, String> headers) async {
          final String? range = headers[HttpHeaders.rangeHeader];
          // 每段都少返 1 字节；单流（无 Range）正常。
          if (range != null &&
              range.startsWith('bytes=') &&
              range != 'bytes=0-0') {
            final UpdateDownloadResponse full = _rangeResponse(payload, range);
            return UpdateDownloadResponse(
              statusCode: full.statusCode,
              headers: full.headers,
              stream: full.stream.map(
                (List<int> b) => b.isEmpty ? b : b.sublist(0, b.length - 1),
              ),
            );
          }
          return _rangeResponse(payload, range);
        },
      );
      expect(await file.readAsBytes(), payload);
    });

    test('内容与公布的 sha256 不符 → 抛完整性错、不 promote', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      final List<int> corrupted = <int>[...payload]..[5] ^= 0xFF;

      await expectLater(
        downloadUpdateAsset(
          asset: asset,
          version: '1.2.0',
          updatesDir: updatesDir,
          candidateUrls: <String>[asset.url],
          connectionCount: 4,
          partsPerConnection: 1,
          minSegmentBytes: _minSeg,
          openUrl: (Uri _, Map<String, String> headers) async =>
              _rangeResponse(corrupted, headers[HttpHeaders.rangeHeader]),
        ),
        throwsA(isA<Exception>()),
      );
      final UpdateDownloadPaths paths = UpdateDownloadPaths.forAsset(
        updatesDir,
        asset,
      );
      expect(paths.file.existsSync(), isFalse);
    });

    test('取消后重来：分片进度跨次续传，只补没下完的片', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      final UpdateDownloadCancellation cancellation =
          UpdateDownloadCancellation();
      // 首片（bytes=0-7）立即给；其余片等首片写完、取消生效后才吐字节，取消点确定。
      final Completer<void> firstPartWritten = Completer<void>();

      await expectLater(
        downloadUpdateAsset(
          asset: asset,
          version: '1.2.0',
          updatesDir: updatesDir,
          candidateUrls: <String>[asset.url],
          connectionCount: 4,
          partsPerConnection: 1,
          minSegmentBytes: _minSeg,
          cancellation: cancellation,
          onProgress: (double value) {
            if (value >= 8 / 32 && !firstPartWritten.isCompleted) {
              cancellation.cancel();
              firstPartWritten.complete();
            }
          },
          openUrl: (Uri _, Map<String, String> headers) async {
            final String? range = headers[HttpHeaders.rangeHeader];
            final UpdateDownloadResponse response = _rangeResponse(
              payload,
              range,
            );
            if (range == null || range == 'bytes=0-0' || range == 'bytes=0-7') {
              return response;
            }
            return UpdateDownloadResponse(
              statusCode: response.statusCode,
              headers: response.headers,
              stream: Stream<void>.fromFuture(
                firstPartWritten.future,
              ).asyncExpand((_) => response.stream),
            );
          },
        ),
        throwsA(isA<UpdateDownloadCancelledException>()),
      );

      final List<String> secondRunRanges = <String>[];
      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url],
        connectionCount: 4,
        partsPerConnection: 1,
        minSegmentBytes: _minSeg,
        openUrl: (Uri _, Map<String, String> headers) async {
          final String? range = headers[HttpHeaders.rangeHeader];
          if (range != null && range != 'bytes=0-0') secondRunRanges.add(range);
          return _rangeResponse(payload, range);
        },
      );
      expect(await file.readAsBytes(), payload);
      expect(
        secondRunRanges,
        isNot(contains('bytes=0-7')),
        reason: '第一次已下完的首片不应重下',
      );
    });

    test('单线程默认路径不受影响：未传 connectionCount 时小文件走老逻辑', () async {
      // 小 payload（< 2*minSeg 默认值），即使隐式开多线程也门控退化单线程。
      final List<int> payload = <int>[0x4D, 0x5A, 1, 2, 3, 4, 5, 6, 7, 8];
      final UpdateAsset asset = _asset(payload);
      final List<Map<String, String>> requests = <Map<String, String>>[];
      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url],
        openUrl: (Uri _, Map<String, String> headers) async {
          requests.add(headers);
          return UpdateDownloadResponse.bytes(
            statusCode: HttpStatus.ok,
            body: payload,
            headers: <String, String>{
              HttpHeaders.contentLengthHeader: '${payload.length}',
            },
          );
        },
      );
      expect(await file.readAsBytes(), payload);
      // 小文件单连接：恰好 1 次请求，无 Range（与原单线程行为一致）
      expect(requests, hasLength(1));
      expect(requests.single, isNot(contains(HttpHeaders.rangeHeader)));
    });
  });

  group('分片下载进度记账（TODO-628/650：重试不超 100%、不回跳）', () {
    late Directory updatesDir;

    setUp(() async {
      updatesDir = await Directory.systemTemp.createTemp('fushi-update-prog');
    });

    tearDown(() async {
      if (updatesDir.existsSync()) {
        await _deleteDirectoryWithRetry(updatesDir);
      }
    });

    test(
      '某段先吐部分字节再抛 SocketException 重试成功：onProgress 全程 ≤1.0 单调非减、末值==1.0',
      () async {
        // 直击 TODO-596 加减不对称：首次 attempt 已加 delta，回退却减 segWritten(=0)，
        // 删段后重下整段又加一遍 → 重复计 → receivedTotal/total >1.0(135%) + 回跳闪烁。
        final List<int> payload = _largePayload();
        final UpdateAsset asset = _asset(payload);
        final List<double> progressValues = <double>[];
        // 每个非探针请求按片（终点）计数，让「第二段第一次」中途抛错、第二次（从断点续）成功。
        final Map<int, int> attemptByEnd = <int, int>{};
        var probeServed = false;

        final File file = await downloadUpdateAsset(
          asset: asset,
          version: '1.2.0',
          updatesDir: updatesDir,
          candidateUrls: <String>[asset.url],
          connectionCount: 4,
          partsPerConnection: 1,
          minSegmentBytes: _minSeg,
          onProgress: progressValues.add,
          openUrl: (Uri _, Map<String, String> headers) async {
            final String? range = headers[HttpHeaders.rangeHeader];
            if (range == null || !range.startsWith('bytes=')) {
              return _rangeResponse(payload, range);
            }
            final RegExpMatch m = RegExp(
              r'bytes=(\d+)-(\d*)',
            ).firstMatch(range)!;
            final int start = int.parse(m.group(1)!);
            // 第一个 bytes=0- 是探针（drain 丢弃），放行真实 206。
            if (start == 0 && !probeServed) {
              probeServed = true;
              return _rangeResponse(payload, range);
            }
            final int end = int.parse(m.group(2)!);
            final int attempt = (attemptByEnd[end] ?? 0) + 1;
            attemptByEnd[end] = attempt;
            // 选一个非首段：首次 attempt 先吐若干字节，再抛 SocketException。
            if (start > 0 && attempt == 1) {
              return _failMidStreamResponse(payload, start, m.group(2)!);
            }
            // 其它（含重试的第二次）正常完整返回该段。
            return _rangeResponse(payload, range);
          },
        );

        expect(await file.readAsBytes(), payload, reason: '重试后仍还原整文件');
        expect(progressValues, isNotEmpty);
        // 核心断言 1：全程绝不 >1.0（直击 135% 溢出）。
        for (final double p in progressValues) {
          expect(
            p,
            lessThanOrEqualTo(1.0 + 1e-9),
            reason: '进度永不超过 100%（TODO-628 溢出 135%）',
          );
          expect(p, greaterThanOrEqualTo(0.0));
        }
        // 核心断言 2：单调非减（直击重试回退导致的向下跳变闪烁）。
        for (int i = 1; i < progressValues.length; i++) {
          expect(
            progressValues[i],
            greaterThanOrEqualTo(progressValues[i - 1]),
            reason: 'TODO-650：进度不应回跳（闪烁）',
          );
        }
        // 核心断言 3：末值收尾到 1.0。
        expect(progressValues.last, closeTo(1.0, 1e-9));
      },
    );

    test('多段各重试一次：receivedTotal/total 永不 >1.0（直击 135%）', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      final List<double> progressValues = <double>[];
      final Map<int, int> attemptByEnd = <int, int>{};
      var probeServed = false;

      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url],
        connectionCount: 4,
        partsPerConnection: 1,
        minSegmentBytes: _minSeg,
        onProgress: progressValues.add,
        openUrl: (Uri _, Map<String, String> headers) async {
          final String? range = headers[HttpHeaders.rangeHeader];
          if (range == null || !range.startsWith('bytes=')) {
            return _rangeResponse(payload, range);
          }
          final RegExpMatch m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range)!;
          final int start = int.parse(m.group(1)!);
          if (start == 0 && !probeServed) {
            probeServed = true;
            return _rangeResponse(payload, range);
          }
          final int end = int.parse(m.group(2)!);
          final int attempt = (attemptByEnd[end] ?? 0) + 1;
          attemptByEnd[end] = attempt;
          // 每一段（含首段正式下载）第一次都中途失败一次，第二次成功。
          if (attempt == 1) {
            return _failMidStreamResponse(payload, start, m.group(2)!);
          }
          return _rangeResponse(payload, range);
        },
      );

      expect(await file.readAsBytes(), payload);
      expect(progressValues, isNotEmpty);
      for (final double p in progressValues) {
        expect(p, lessThanOrEqualTo(1.0 + 1e-9), reason: '多段各重试一次仍不溢出 100%');
      }
      for (int i = 1; i < progressValues.length; i++) {
        expect(progressValues[i], greaterThanOrEqualTo(progressValues[i - 1]));
      }
      expect(progressValues.last, closeTo(1.0, 1e-9));
    });
  });
}

// minSegment 用很小的值，让小 payload 也能真正切成多段做测试。
const int _minSeg = 2;

UpdateAsset _asset(List<int> payload) => UpdateAsset(
  name: 'hibiki-1.2.0-windows-setup.exe',
  url:
      'https://github.com/hajisensai/hibiki/releases/download/v1.2.0/hibiki-1.2.0-windows-setup.exe',
  sizeBytes: payload.length,
  sha256Digest: _sha256Hex(payload),
);

// 32 字节 payload，配合 _minSeg=2 可切成 4+ 段。
List<int> _largePayload() =>
    List<int>.generate(32, (int i) => (i * 7 + 0x4D) & 0xFF, growable: false);

/// 模拟 S3 风格 Range 服务器：解析 `bytes=start-` 或 `bytes=start-end`，返回 206 +
/// Content-Range + 对应字节片段。无 Range → 200 整文件。
UpdateDownloadResponse _rangeResponse(
  List<int> payload,
  String? range, {
  String etag = '"payload-v1"',
}) {
  if (range == null || !range.startsWith('bytes=')) {
    return UpdateDownloadResponse(
      statusCode: HttpStatus.ok,
      headers: <String, String>{
        HttpHeaders.contentLengthHeader: '${payload.length}',
        HttpHeaders.etagHeader: etag,
      },
      stream: Stream<List<int>>.value(payload),
    );
  }
  final RegExpMatch m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range)!;
  final int start = int.parse(m.group(1)!);
  final int end = m.group(2)!.isEmpty
      ? payload.length - 1
      : int.parse(m.group(2)!);
  final List<int> slice = payload.sublist(start, end + 1);
  return UpdateDownloadResponse(
    statusCode: HttpStatus.partialContent,
    headers: <String, String>{
      HttpHeaders.contentRangeHeader: 'bytes $start-$end/${payload.length}',
      HttpHeaders.contentLengthHeader: '${slice.length}',
      HttpHeaders.etagHeader: etag,
    },
    stream: Stream<List<int>>.value(slice),
  );
}

String _sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

Future<void> _deleteDirectoryWithRetry(Directory directory) async {
  for (var attempt = 0; attempt < 5; attempt += 1) {
    try {
      if (directory.existsSync()) {
        await directory.delete(recursive: true);
      }
      return;
    } on FileSystemException {
      if (attempt == 4) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}

/// 模拟「某段先吐若干字节再断流」的 206 响应：取该段一半字节后 addError，
/// 触发 [_runSegmentRequest] 流抛错 → downloadOneSegment 重试。
UpdateDownloadResponse _failMidStreamResponse(
  List<int> payload,
  int start,
  String endGroup,
) {
  final int end = endGroup.isEmpty ? payload.length - 1 : int.parse(endGroup);
  final List<int> slice = payload.sublist(start, end + 1);
  final int half = slice.length > 1 ? slice.length ~/ 2 : 0;
  final StreamController<List<int>> controller = StreamController<List<int>>();
  // 先吐前半段（让 onChunk 累加进度），再断流抛错（让重试回退路径生效）。
  scheduleMicrotask(() {
    if (half > 0) controller.add(slice.sublist(0, half));
    controller.addError(const SocketException('mid-stream reset'));
    controller.close();
  });
  return UpdateDownloadResponse(
    statusCode: HttpStatus.partialContent,
    headers: <String, String>{
      HttpHeaders.contentRangeHeader: 'bytes $start-$end/${payload.length}',
      HttpHeaders.contentLengthHeader: '${slice.length}',
      HttpHeaders.etagHeader: '"payload-v1"',
    },
    stream: controller.stream,
  );
}
