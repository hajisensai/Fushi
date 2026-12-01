import 'package:fushi_engine/updates/release_model.dart';
import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';
import 'package:fushi/src/utils/net/github_mirrors.dart';

/// 更新包多来源下载（BUG-5673：候选全进一份分片计划，引擎按偏好档 + 实测吞吐派片）+
/// Step1 connecting 文案（TODO-683）。
void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  group('UpdateDownloadStatusController (Step1：connecting → downloading)', () {
    testWidgets('首信号前显 connecting、首个非零信号后翻 downloading', (
      WidgetTester tester,
    ) async {
      final ValueNotifier<String> status = ValueNotifier<String>(
        t.update_connecting,
      );
      addTearDown(status.dispose);
      final UpdateDownloadStatusController controller =
          UpdateDownloadStatusController(status);

      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<String>(
                valueListenable: status,
                builder: (_, String s, __) => Text(s),
              ),
            ),
          ),
        ),
      );

      // 首信号前：connecting 可见、downloading 不可见。
      expect(find.text(t.update_connecting), findsOneWidget);
      expect(find.text(t.update_downloading), findsNothing);
      expect(controller.switchedToDownloadingForTest, isFalse);

      // 首个真实字节信号到达 → 翻 downloading。
      controller.onFirstByte();
      await tester.pump();
      expect(find.text(t.update_downloading), findsOneWidget);
      expect(find.text(t.update_connecting), findsNothing);
      expect(controller.switchedToDownloadingForTest, isTrue);
    });

    testWidgets('onFirstByte 幂等：多次调用不重复 notify、文案稳定', (
      WidgetTester tester,
    ) async {
      final ValueNotifier<String> status = ValueNotifier<String>(
        t.update_connecting,
      );
      addTearDown(status.dispose);
      final UpdateDownloadStatusController controller =
          UpdateDownloadStatusController(status);
      var notifyCount = 0;
      status.addListener(() => notifyCount += 1);

      controller.onFirstByte();
      controller.onFirstByte();
      controller.onFirstByte();
      await tester.pump();

      expect(notifyCount, 1, reason: '幂等：只翻一次');
      expect(status.value, t.update_downloading);
    });

    test('markConnecting 显式回到 connecting 文案', () {
      final ValueNotifier<String> status = ValueNotifier<String>('x');
      addTearDown(status.dispose);
      UpdateDownloadStatusController(status).markConnecting();
      expect(status.value, t.update_connecting);
    });
  });

  group('downloadUpdateAsset 多来源：一份计划、引擎按偏好档 + 实测吞吐派片（BUG-5673）', () {
    late Directory updatesDir;

    setUp(() async {
      updatesDir = await Directory.systemTemp.createTemp(
        'fushi-update-sources',
      );
    });

    tearDown(() async {
      if (updatesDir.existsSync()) {
        await _deleteDirectoryWithRetry(updatesDir);
      }
    });

    test('多候选大文件：坏候选不拖垮，其余来源把包下完', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      final String direct = asset.url;
      final String other = 'https://fast.example/$direct';
      final String dead = 'https://dead.example/$direct';

      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[direct, other, dead],
        connectionCount: 4,
        minSegmentBytes: _minSeg,
        openUrl: (Uri uri, Map<String, String> headers) async {
          if (uri.host == 'dead.example') {
            throw const SocketException('dead mirror');
          }
          return _rangeResponse(payload, headers[HttpHeaders.rangeHeader]);
        },
      );

      expect(await file.readAsBytes(), payload);
    });

    test('首选来源中途 404：同一份计划里的其余候选接手，不退单流', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      const String r2 = 'https://fushi.moe/releases/v/v1.2.0/app.exe?src=r2';
      final List<String> segmentHosts = <String>[];
      final List<String?> ranges = <String?>[];

      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[r2, asset.url],
        connectionCount: 4,
        minSegmentBytes: _minSeg,
        openUrl: (Uri uri, Map<String, String> headers) async {
          final String? range = headers[HttpHeaders.rangeHeader];
          ranges.add(range);
          final bool isProbe = range == 'bytes=0-0';
          if (!isProbe) segmentHosts.add(uri.host);
          if (uri.host == 'fushi.moe' && !isProbe) {
            return UpdateDownloadResponse(
              statusCode: HttpStatus.notFound,
              headers: const <String, String>{},
              stream: const Stream<List<int>>.empty(),
            );
          }
          return _rangeResponse(payload, range);
        },
      );

      expect(await file.readAsBytes(), payload);
      expect(segmentHosts, contains('github.com'));
      expect(
        ranges,
        everyElement(isNotNull),
        reason: '全程分片请求（带 Range），没有退回单流整包',
      );
    });

    test('未钉源（自动）：首选来源健康时中转镜像不领片', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      final String relay = '${kGitHubMirrorPrefixes.first}${asset.url}';
      final String relayHost = Uri.parse(relay).host;
      final List<String> segmentHosts = <String>[];

      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url, relay],
        connectionCount: 4,
        minSegmentBytes: _minSeg,
        openUrl: (Uri uri, Map<String, String> headers) async {
          final String? range = headers[HttpHeaders.rangeHeader];
          if (range != 'bytes=0-0') segmentHosts.add(uri.host);
          return _rangeResponse(payload, range);
        },
      );

      expect(await file.readAsBytes(), payload);
      expect(segmentHosts.toSet(), <String>{
        'github.com',
      }, reason: '中转只在连不上 Cloudflare 与 GitHub 时才启用（用户 2026-10-18）');
      expect(segmentHosts, isNot(contains(relayHost)));
    });

    test('首选来源全挂：中转镜像接手', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      final String relay = '${kGitHubMirrorPrefixes.first}${asset.url}';
      final String relayHost = Uri.parse(relay).host;
      final List<String> segmentHosts = <String>[];

      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url, relay],
        connectionCount: 4,
        minSegmentBytes: _minSeg,
        openUrl: (Uri uri, Map<String, String> headers) async {
          final String? range = headers[HttpHeaders.rangeHeader];
          if (range != 'bytes=0-0') segmentHosts.add(uri.host);
          if (uri.host == 'github.com' && range != 'bytes=0-0') {
            throw const SocketException('github reset');
          }
          return _rangeResponse(payload, range);
        },
      );

      expect(await file.readAsBytes(), payload);
      expect(segmentHosts, contains(relayHost));
    });

    test('首选来源被黑洞（连接永不返回）：每家只等一次首字节超时，分片全派给中转', () async {
      debugUpdateDownloadTimeoutsOverride = const UpdateDownloadTimeouts(
        firstByte: Duration(milliseconds: 60),
        body: Duration(seconds: 5),
      );
      addTearDown(() => debugUpdateDownloadTimeoutsOverride = null);
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      final String cloudflare = 'https://dl.fushi.example/${asset.name}';
      final String relay = '${kGitHubMirrorPrefixes.first}${asset.url}';
      final String relayHost = Uri.parse(relay).host;
      final Map<String, int> opens = <String, int>{};
      final List<String> segmentHosts = <String>[];

      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[cloudflare, asset.url, relay],
        connectionCount: 4,
        minSegmentBytes: _minSeg,
        openUrl: (Uri uri, Map<String, String> headers) {
          opens.update(uri.host, (int n) => n + 1, ifAbsent: () => 1);
          final String? range = headers[HttpHeaders.rangeHeader];
          if (uri.host != relayHost) {
            return Completer<UpdateDownloadResponse>().future;
          }
          if (range != 'bytes=0-0') segmentHosts.add(uri.host);
          return Future<UpdateDownloadResponse>.value(
            _rangeResponse(payload, range),
          );
        },
      );

      expect(await file.readAsBytes(), payload);
      expect(opens['dl.fushi.example'], 1, reason: '只有探针那一次');
      expect(opens['github.com'], 1, reason: '只有探针那一次');
      expect(segmentHosts, isNotEmpty);
      expect(segmentHosts.toSet(), <String>{relayHost});
    });

    test('钉住所选源：探针与分段都先走所选源', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      final String other = 'https://fast.example/${asset.url}';
      final List<String> segmentHosts = <String>[];
      final List<String> allHosts = <String>[];

      final File file = await downloadUpdateAsset(
        asset: asset,
        version: '1.2.0',
        updatesDir: updatesDir,
        candidateUrls: <String>[asset.url, other],
        connectionCount: 4,
        minSegmentBytes: _minSeg,
        pinnedCandidateUrl: asset.url,
        openUrl: (Uri uri, Map<String, String> headers) async {
          final String? range = headers[HttpHeaders.rangeHeader];
          allHosts.add(uri.host);
          if (range != 'bytes=0-0') segmentHosts.add(uri.host);
          return _rangeResponse(payload, range);
        },
      );

      expect(await file.readAsBytes(), payload);
      expect(segmentHosts.toSet(), <String>{
        'github.com',
      }, reason: '显式选择优先于测速：所选源健康时只用它');
      expect(
        allHosts,
        isNot(contains('fast.example')),
        reason: '所选源能用时，其它候选连探针都不该发',
      );
    });

    test('全部来源失败 → failures 锚定直连（TODO-666 不破坏）', () async {
      final List<int> payload = _largePayload();
      final UpdateAsset asset = _asset(payload);
      final String direct = asset.url;
      final String mirror = 'https://ghproxy.homeboyc.cn/$direct';
      final Exception directError = Exception(
        'direct github unreachable (needs proxy)',
      );

      Object? thrown;
      try {
        await downloadUpdateAsset(
          asset: asset,
          version: '1.2.0',
          updatesDir: updatesDir,
          candidateUrls: <String>[direct, mirror],
          connectionCount: 4,
          minSegmentBytes: _minSeg,
          openUrl: (Uri uri, Map<String, String> headers) async {
            if (uri.host == 'github.com') throw directError;
            // 死镜像：DNS 失效式 host-lookup 失败（误导性错误，不该被当代表）。
            throw const SocketException(
              "Failed host lookup: 'ghproxy.homeboyc.cn'",
            );
          },
        );
      } catch (e) {
        thrown = e;
      }

      expect(thrown, same(directError), reason: '全部来源失败后，代表性错误仍锚定直连（不取末尾死镜像）');
    });
  });
}

// ---- helpers ----

const int _minSeg = 2;
UpdateAsset _asset(List<int> payload) => UpdateAsset(
  name: 'hibiki-1.2.0-windows-setup.exe',
  url:
      'https://github.com/hajisensai/hibiki/releases/download/v1.2.0/hibiki-1.2.0-windows-setup.exe',
  sizeBytes: payload.length,
  sha256Digest: _sha256Hex(payload),
);

List<int> _largePayload() =>
    List<int>.generate(32, (int i) => (i * 7 + 0x4D) & 0xFF, growable: false);

UpdateDownloadResponse _rangeResponse(List<int> payload, String? range) {
  if (range == null || !range.startsWith('bytes=')) {
    return UpdateDownloadResponse(
      statusCode: HttpStatus.ok,
      headers: <String, String>{
        HttpHeaders.contentLengthHeader: '${payload.length}',
        HttpHeaders.etagHeader: '"payload-v1"',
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
      HttpHeaders.etagHeader: '"payload-v1"',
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
