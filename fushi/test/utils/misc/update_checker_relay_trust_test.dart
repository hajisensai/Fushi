import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:fushi/src/utils/misc/platform_updater.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';
import 'package:fushi_engine/updates/release_model.dart';
import 'package:fushi_engine/updates/update_manifest_signature.dart';
import 'package:material_ui/material_ui.dart';

// BUG-6474：可信来源（GitHub 直连、官网）都取不到时才用第三方镜像，它给的更新信息只够提示「有新版」——地址必须指向本仓库
// release、不自动安装、不当提权哈希的依据，包也不再经镜像下载。启用之后见
// update_checker_signed_manifest_test.dart。

const String _name = 'fushi-9.0.0-windows-setup.exe';
const String _url =
    'https://github.com/hajisensai/Fushi/releases/download/v9.0.0/$_name';
final String _digest = 'ab' * 32;

Map<String, dynamic> _asset({String name = _name, String url = _url}) =>
    <String, dynamic>{
      'name': name,
      'browser_download_url': url,
      'sha256': _digest,
      // 响应自带的来源印记不算数。
      kAssetMetadataTrustedKey: true,
    };

String _manifest([
  List<Map<String, dynamic>>? assets,
  String version = '9.0.0',
]) => jsonEncode(<String, dynamic>{
  'schemaVersion': kUpdateManifestSchemaVersion,
  'version': version,
  'tag': 'v$version',
  'prerelease': false,
  'notes': '',
  'assets': assets ?? <Map<String, dynamic>>[_asset()],
});

String _apiRelease({String? page}) => jsonEncode(<String, dynamic>{
  'tag_name': 'v9.0.0',
  'prerelease': false,
  'draft': false,
  'body': '',
  'html_url': page ?? 'https://github.com/hajisensai/Fushi/releases/tag/v9.0.0',
  'assets': <Map<String, dynamic>>[
    _asset(),
    _asset(url: 'https://evil.example/$_name'),
  ],
});

const String api = 'https://api.github.com/repos/$kGitHubRepo/releases/latest';
const String latest = kStableReleasesLatestUrl;

void main() {
  /// 直连按 [direct] 应答，每个镜像前缀都按 [mirror] 应答，官网按 [official] 应答（键都是
  /// GitHub 直链），各自等 [directDelay] / [officialDelay]；返回 Windows 选中的包。
  Future<({List<Map<String, dynamic>> releases, UpdateAsset? asset})> check({
    Map<String, String> direct = const <String, String>{},
    Map<String, String> mirror = const <String, String>{},
    Map<String, String> official = const <String, String>{},
    Duration directDelay = Duration.zero,
    Duration officialDelay = Duration.zero,
    String current = '1.0.0',
    void Function(String url)? onRequest,
  }) async {
    final Map<String, String> site = <String, String>{
      for (final MapEntry<String, String> e in official.entries)
        officialManifestUrl(e.key)!: e.value,
    };
    final List<Map<String, dynamic>> releases =
        await UpdateChecker.fetchReleasesForChannelForTest(
          _FakeHttpClient((String url) async {
            onRequest?.call(url);
            if (Uri.parse(url).host == 'fushi.moe') {
              await Future<void>.delayed(officialDelay);
              return site[url];
            }
            for (final String prefix in updateCheckProxyPrefixes) {
              if (url.startsWith(prefix)) {
                return mirror[url.substring(prefix.length)];
              }
            }
            await Future<void>.delayed(directDelay);
            return direct[url];
          }),
          UpdateChannel.stable,
          publicKeys: const <String>[],
        );
    final UpdateReleaseSelection? selection =
        await selectUpdateReleaseForCurrentPlatform(
          releases,
          currentVersion: current,
          channel: UpdateChannel.stable,
          updater: WindowsUpdater(),
        );
    return (releases: releases, asset: selection?.asset);
  }

  const String redirect = '302 https://x/releases/tag/v9.0.0';

  test('直连给的清单 / API / 302 可信，镜像给的都不可信，印记不能自带', () async {
    for (final String source in <String>[kStableManifestUrl, api, latest]) {
      final Map<String, String> answer = <String, String>{
        source: switch (source) {
          api => _apiRelease(),
          latest => redirect,
          _ => _manifest(),
        },
      };
      final UpdateAsset? viaDirect = (await check(direct: answer)).asset;
      expect(viaDirect!.metadataTrusted, isTrue, reason: source);
      final UpdateAsset? viaMirror = (await check(mirror: answer)).asset;
      expect(viaMirror!.url, viaDirect.url, reason: source);
      expect(viaMirror.metadataTrusted, isFalse, reason: source);
    }
  });

  group('官网（fushi.moe）给的清单', () {
    const String site = kStableManifestUrl;

    test('GitHub 连不上、官网可用：按可信处理，可自动安装、包可走镜像', () async {
      final UpdateAsset asset = (await check(
        official: <String, String>{site: _manifest()},
      )).asset!;
      expect(asset.metadataTrusted, isTrue);
      expect(asset.sha256Digest, _digest);
      expect(mayDownloadViaRelay(asset, WindowsUpdater()), isTrue);
    });

    test('第三方镜像更快，官网也可用：等官网，不退化成只提示', () async {
      final UpdateAsset asset = (await check(
        official: <String, String>{site: _manifest()},
        officialDelay: const Duration(milliseconds: 60),
        mirror: <String, String>{site: _manifest()},
      )).asset!;
      expect(asset.metadataTrusted, isTrue);
    });

    test('只有第三方镜像可用：仍只提示', () async {
      final UpdateAsset asset = (await check(
        mirror: <String, String>{site: _manifest()},
      )).asset!;
      expect(asset.metadataTrusted, isFalse);
    });

    test('官网把请求转去别的主机：不算官网，不跟过去', () async {
      final List<String> asked = <String>[];
      final result = await check(
        official: <String, String>{
          site: '302 https://evil.example/latest.json',
        },
        direct: <String, String>{
          'https://evil.example/latest.json': _manifest(),
        },
        onRequest: asked.add,
      );
      expect(result.releases, isEmpty);
      expect(asked, contains(officialManifestUrl(site)));
      expect(asked, isNot(contains('https://evil.example/latest.json')));
    });

    test('官网清单比 GitHub 旧：两边都通用 GitHub 的；只剩官网时不降级', () async {
      final Map<String, String> stale = <String, String>{
        site: _manifest(null, '8.0.0'),
      };
      final result = await check(
        direct: <String, String>{site: _manifest()},
        directDelay: const Duration(milliseconds: 60),
        official: stale,
      );
      expect(result.releases.single['tag_name'], 'v9.0.0');
      expect((await check(official: stale, current: '9.0.0')).asset, isNull);
    });

    test('只收本体三个通道的清单与签名版；测试版的包不去官网下', () {
      expect(
        officialManifestUrl(kDebugManifestUrl),
        'https://fushi.moe/releases/v/update-manifest/'
        'latest-debug-fushi.json?src=r2',
      );
      expect(
        officialManifestUrl(signedManifestUrl(kStableManifestUrl)),
        'https://fushi.moe/releases/v/update-manifest/'
        'latest-stable-fushi.signed.json?src=r2',
      );
      expect(officialManifestUrl(kDebugPulseUrl), isNull);
      expect(officialManifestUrl(kLegacyStableManifestUrl), isNull);
      expect(
        updateDownloadUrls(
          'https://github.com/hajisensai/Fushi/releases/download/'
          'fushi-debug-rolling/fushi-9.0.0-debug.5-windows-setup.exe',
        ).where((String u) => UpdateOrigin.of(u) == UpdateOrigin.official),
        isEmpty,
      );
    });
  });

  test('来源按协议与主机精确匹配，认不出的一律不可信', () {
    for (final String url in <String>[
      kStableManifestUrl,
      api,
      latest,
      officialManifestUrl(kStableManifestUrl)!,
    ]) {
      expect(UpdateOrigin.of(url).trusted, isTrue, reason: url);
    }
    for (final String url in <String>[
      for (final String prefix in updateCheckProxyPrefixes)
        '$prefix$kStableManifestUrl',
      'http://fushi.moe/a.json',
      'https://fushi.moe:8443/a.json',
      'https://fushi.moe@evil.example/a.json',
      'https://fushi.moe.evil.example/a.json',
      'https://www.fushi.moe/a.json',
      'https://evilfushi.moe/a.json',
      'https://raw.githubusercontent.com.evil.example/a.json',
      'a',
    ]) {
      expect(UpdateOrigin.of(url).trusted, isFalse, reason: url);
    }
  });

  test('下载地址不在本仓库 release 的资产丢掉；整份都不是就不用这份清单', () async {
    for (final String url in <String>[
      'https://evil.example/hajisensai/Fushi/releases/download/v9.0.0/$_name',
      'http://github.com/hajisensai/Fushi/releases/download/v9.0.0/$_name',
      'https://github.com/someone/Fushi/releases/download/v9.0.0/$_name',
      'https://github.com@evil.example/hajisensai/Fushi/releases/download/v9.0.0/$_name',
      'https://github.com:8443/hajisensai/Fushi/releases/download/v9.0.0/$_name',
      'https://github.com/hajisensai/Fushi/releases/download/v9.0.0/other.exe',
      'https://github.com/hajisensai/Fushi/raw/develop/v9.0.0/$_name',
      'https://ghfast.top/$_url',
      'file:///C:/$_name',
    ]) {
      final result = await check(
        direct: <String, String>{
          kStableManifestUrl: _manifest(<Map<String, dynamic>>[
            _asset(url: url),
          ]),
        },
      );
      expect(result.releases, isEmpty, reason: url);
    }
    expect(isOwnReleaseAssetUrl(_name, _url), isTrue);
    expect(
      isOwnReleaseAssetUrl(
        _name,
        'https://github.com/$kLegacyGitHubRepo/releases/download/v9.0.0/$_name',
      ),
      isTrue,
    );
  });

  test('API 响应里外站的资产与发布页同样不认', () async {
    final result = await check(
      mirror: <String, String>{
        api: _apiRelease(page: 'https://evil.example/releases/'),
      },
    );
    expect(result.releases.single['assets'], hasLength(1));
    expect(
      result.releases.single['html_url'],
      'https://github.com/$kGitHubRepo/releases/tag/v9.0.0',
    );
  });

  test('只有可信哈希、或系统自己验签的平台，包才经第三方镜像下载', () {
    UpdateAsset asset({required bool trusted, String? digest}) => UpdateAsset(
      name: _name,
      url: _url,
      sha256Digest: digest,
      metadataTrusted: trusted,
    );
    final WindowsUpdater windows = WindowsUpdater();
    expect(
      mayDownloadViaRelay(asset(trusted: true, digest: _digest), windows),
      isTrue,
    );
    expect(mayDownloadViaRelay(asset(trusted: true), windows), isFalse);
    expect(
      mayDownloadViaRelay(asset(trusted: false, digest: _digest), MacUpdater()),
      isFalse,
    );
    expect(
      mayDownloadViaRelay(asset(trusted: false), AndroidUpdater()),
      isTrue,
    );
  });

  test('下载 404 重取：可信的包不换成镜像说的包', () async {
    Future<bool> retries({required bool from, required bool to}) async {
      UpdateDownloadTarget target(String url, bool trusted) => (
        version: '9.0.0',
        asset: UpdateAsset(name: _name, url: url, metadataTrusted: trusted),
      );
      try {
        await UpdateChecker.downloadAssetWithStaleRetry(
          target: target('old', from),
          download: (UpdateDownloadTarget t) async => t.asset.url == 'old'
              ? throw const HttpException('download failed (404): old')
              : File('new'),
          reResolveAsset: () async => target('new', to),
        );
        return true;
      } on HttpException {
        return false;
      }
    }

    expect(await retries(from: true, to: false), isFalse);
    expect(await retries(from: true, to: true), isTrue);
    expect(await retries(from: false, to: false), isTrue);
  });

  test('没有本机确认的安装入口拒绝镜像说的包', () {
    expect(
      () => HeadlessUpdateFlow.downloadAndApply(
        asset: const UpdateAsset(name: _name, url: _url),
        version: '9.0.0',
        updater: _FakeUpdater(),
        onProgress: (_) {},
        onInstalling: (_) {},
      ),
      throwsA(isA<UpdateNeedsLocalConfirmation>()),
    );
    expect(HeadlessUpdateFlow.isActive('9.0.0'), isFalse);
  });

  for (final bool trusted in <bool>[true, false]) {
    testWidgets('开着自动安装：${trusted ? '可信的更新直接下载' : '镜像说的更新只弹对话框'}', (
      WidgetTester tester,
    ) async {
      late BuildContext context;
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            builder: (BuildContext _, Widget? navigator) =>
                LegacyDesignCompatibility(child: navigator!),
            home: Scaffold(
              body: Builder(
                builder: (BuildContext c) {
                  context = c;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      final _FakeUpdater updater = _FakeUpdater();
      await tester.runAsync(
        () => UpdateChecker.checkForTest(
          context,
          currentVersion: '1.0.0',
          autoInstall: true,
          updater: updater,
          releases: <Map<String, dynamic>>[
            admitFetchedRelease(
              buildReleaseFromManifest(_manifest())!,
              trusted: trusted,
            ),
          ],
        ),
      );
      await tester.pump();
      expect(
        find.byType(UpdateAvailableDialog),
        trusted ? findsNothing : findsOneWidget,
      );
      expect(updater.staged, trusted ? <String>['9.0.0'] : isEmpty);
      if (!trusted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      await tester.pumpAndSettle();
    });
  }
}

/// 只记录有没有被要求安装，不碰网络与磁盘。
class _FakeUpdater extends PackageManagedUpdater {
  final List<String> staged = <String>[];

  @override
  bool get restartsAfterInstall => true;

  @override
  AppStorageArea get updateDownloadsArea => AppStorageArea.updateDownloadsCache;

  @override
  bool get supportsUpdateCheck => true;

  @override
  bool get supportsInAppInstall => true;

  @override
  Future<UpdateAsset?> selectAsset(
    List<Map<String, dynamic>> assets, {
    UpdateChannel channel = UpdateChannel.stable,
  }) async => UpdateAsset.fromReleaseAsset(assets.single);

  @override
  Future<void> stage(
    String version, {
    required void Function(double progress) onProgress,
    UpdateDownloadCancellation? cancellation,
  }) async {
    staged.add(version);
    throw const UpdateDownloadCancelledException();
  }

  @override
  Future<void> restartIntoStagedUpdate(String version) async {}
}

/// 只实现检查用到的 GET：[answer] 返回正文，`302 <地址>` 表示重定向，null 表示 404。
class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this.answer);

  final Future<String?> Function(String url) answer;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _FakeRequest(this, await answer(url.toString()));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this.client, this.answer);

  final _FakeHttpClient client;
  final String? answer;

  @override
  final HttpHeaders headers = _FakeHeaders(null);

  @override
  bool followRedirects = true;

  /// 与真 [HttpClient] 一样，[followRedirects] 开着时跟到重定向的目标。
  @override
  Future<HttpClientResponse> close() async {
    final String? to = answer;
    return to != null && to.startsWith('302 ') && followRedirects
        ? (await client.getUrl(Uri.parse(to.substring(4)))).close()
        : _FakeResponse(to);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  _FakeResponse(this.answer);

  final String? answer;

  bool get _redirects => answer?.startsWith('302 ') ?? false;

  @override
  int get statusCode => answer == null
      ? HttpStatus.notFound
      : _redirects
      ? HttpStatus.found
      : HttpStatus.ok;

  @override
  HttpHeaders get headers =>
      _FakeHeaders(_redirects ? answer!.substring(4) : null);

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(utf8.encode(answer ?? '')).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHeaders implements HttpHeaders {
  _FakeHeaders(this.location);

  final String? location;

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  String? value(String name) => location;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
