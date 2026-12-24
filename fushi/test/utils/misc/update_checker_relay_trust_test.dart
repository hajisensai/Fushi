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
import 'package:material_ui/material_ui.dart';

// BUG-6474：清单签名启用之前，第三方镜像给的更新信息只够提示「有新版」——地址必须指向本仓库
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

String _manifest([List<Map<String, dynamic>>? assets]) =>
    jsonEncode(<String, dynamic>{
      'schemaVersion': kUpdateManifestSchemaVersion,
      'version': '9.0.0',
      'tag': 'v9.0.0',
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

void main() {
  /// 直连按 [direct] 应答，每个镜像前缀都按 [mirror] 应答；返回 Windows 选中的包。
  Future<({List<Map<String, dynamic>> releases, UpdateAsset? asset})> check({
    Map<String, String> direct = const <String, String>{},
    Map<String, String> mirror = const <String, String>{},
  }) async {
    final List<Map<String, dynamic>> releases =
        await UpdateChecker.fetchReleasesForChannelForTest(
          _FakeHttpClient((String url) {
            for (final String prefix in updateCheckProxyPrefixes) {
              if (url.startsWith(prefix)) {
                return mirror[url.substring(prefix.length)];
              }
            }
            return direct[url];
          }),
          UpdateChannel.stable,
          publicKeys: const <String>[],
        );
    final UpdateReleaseSelection? selection =
        await selectUpdateReleaseForCurrentPlatform(
          releases,
          currentVersion: '1.0.0',
          channel: UpdateChannel.stable,
          updater: WindowsUpdater(),
        );
    return (releases: releases, asset: selection?.asset);
  }

  const String api =
      'https://api.github.com/repos/$kGitHubRepo/releases/latest';
  const String latest = kStableReleasesLatestUrl;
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

  final String? Function(String url) answer;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _FakeRequest(answer(url.toString()));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this.answer);

  final String? answer;

  @override
  final HttpHeaders headers = _FakeHeaders(null);

  @override
  bool followRedirects = true;

  @override
  Future<HttpClientResponse> close() async => _FakeResponse(answer);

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
