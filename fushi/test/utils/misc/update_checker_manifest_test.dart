import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fushi_engine/updates/release_model.dart';
import 'package:fushi_engine/utils/misc/resumable_downloader.dart'
    show ResumableDownloadIntegrityException;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/platform_updater.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';

/// TODO-705: beta/debug channels read the CI-published mirror manifest on the
/// update-manifest orphan branch (latest-<channel>.json), rebuilt into an
/// API-isomorphic release map fed back into the existing asset-selection chain.
String _manifestJson({
  int schemaVersion = 1,
  String tag = 'v0.10.1-beta.162',
  String version = '0.10.1-beta.162',
  String channel = 'beta',
  bool prerelease = true,
  String notes = 'Beta build notes',
  int? releaseSequence,
  List<Map<String, dynamic>>? assets,
}) {
  return jsonEncode(<String, dynamic>{
    'schemaVersion': schemaVersion,
    'version': version,
    'tag': tag,
    'channel': channel,
    'prerelease': prerelease,
    'notes': notes,
    if (releaseSequence != null) 'releaseSequence': releaseSequence,
    'assets':
        assets ??
        <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'fushi-0.10.1-arm64-v8a.apk',
            'browser_download_url':
                'https://github.com/hajisensai/fushi/releases/download/$tag/fushi-0.10.1-arm64-v8a.apk',
          },
          <String, dynamic>{
            'name': 'fushi-0.10.1-windows-setup.exe',
            'browser_download_url':
                'https://github.com/hajisensai/fushi/releases/download/$tag/fushi-0.10.1-windows-setup.exe',
          },
        ],
  });
}

void main() {
  group('manifestUrlForChannel (pure)', () {
    test('beta/debug return their raw.githubusercontent manifest URLs', () {
      expect(kGitHubRepo, 'hajisensai/fushi');
      expect(kLegacyGitHubRepo, 'hajisensai/hibiki');
      expect(kGitHubRepoFallbacks, <String>[
        'hajisensai/fushi',
        'hajisensai/hibiki',
      ]);
      expect(manifestUrlForChannel(UpdateChannel.beta), kBetaManifestUrl);
      expect(manifestUrlForChannel(UpdateChannel.debug), kDebugManifestUrl);
      expect(
        kBetaManifestUrl,
        'https://raw.githubusercontent.com/hajisensai/fushi/update-manifest/latest-beta-fushi.json',
      );
      expect(
        kDebugManifestUrl,
        'https://raw.githubusercontent.com/hajisensai/fushi/update-manifest/latest-debug-fushi.json',
      );
      expect(manifestUrlsForChannel(UpdateChannel.beta), const <String, String>{
        'hajisensai/fushi':
            'https://raw.githubusercontent.com/hajisensai/fushi/update-manifest/latest-beta-fushi.json',
        'hajisensai/hibiki':
            'https://raw.githubusercontent.com/hajisensai/hibiki/update-manifest/latest-beta-fushi.json',
      });
      expect(manifestUrlsForChannel(UpdateChannel.debug), const <
        String,
        String
      >{
        'hajisensai/fushi':
            'https://raw.githubusercontent.com/hajisensai/fushi/update-manifest/latest-debug-fushi.json',
        'hajisensai/hibiki':
            'https://raw.githubusercontent.com/hajisensai/hibiki/update-manifest/latest-debug-fushi.json',
      });
    });

    test('stable now uses latest-stable.json manifest (BUG-846 谁后用谁)', () {
      // BUG-846：stable 也读 manifest 拿正式版 releaseSequence（跨轨序号比较用）；读不到
      // 才回退 302。故 manifestUrlForChannel(stable) 不再返 null。
      expect(manifestUrlForChannel(UpdateChannel.stable), kStableManifestUrl);
      expect(
        kStableManifestUrl,
        'https://raw.githubusercontent.com/hajisensai/fushi/update-manifest/latest-stable-fushi.json',
      );
      expect(manifestUrlsForChannel(UpdateChannel.stable), const <
        String,
        String
      >{
        'hajisensai/fushi':
            'https://raw.githubusercontent.com/hajisensai/fushi/update-manifest/latest-stable-fushi.json',
        'hajisensai/hibiki':
            'https://raw.githubusercontent.com/hajisensai/hibiki/update-manifest/latest-stable-fushi.json',
      });
    });
  });

  group('buildReleaseFromManifest (manifest to API-isomorphic release map)', () {
    test('valid beta manifest rebuilds tag/prerelease/body/assets', () {
      final Map<String, dynamic>? release = buildReleaseFromManifest(
        _manifestJson(),
      );
      expect(release, isNotNull);
      expect(release!['tag_name'], 'v0.10.1-beta.162');
      expect(release['prerelease'], isTrue);
      expect(release['draft'], isFalse);
      expect(release['body'], 'Beta build notes');
      expect(release['html_url'], contains('/releases/tag/v0.10.1-beta.162'));

      final List<dynamic> assets = release['assets'] as List<dynamic>;
      expect(assets.length, 2);
      final Map<String, dynamic> apk = assets
          .cast<Map<String, dynamic>>()
          .firstWhere(
            (Map<String, dynamic> a) => (a['name'] as String).endsWith('.apk'),
          );
      // downstream UpdateAsset.fromReleaseAsset reads browser_download_url
      // (and, TODO-1205, the per-asset `version` stamp when present).
      expect(
        apk['browser_download_url'],
        'https://github.com/hajisensai/fushi/releases/download/v0.10.1-beta.162/fushi-0.10.1-arm64-v8a.apk',
      );
    });

    test('rebuilt release matches the beta channel', () {
      final Map<String, dynamic> release = buildReleaseFromManifest(
        _manifestJson(),
      )!;
      expect(releaseMatchesUpdateChannel(release, UpdateChannel.beta), isTrue);
    });

    test('BUG-846: top-level releaseSequence is surfaced for 谁后用谁', () {
      // stable manifest（tag 无预发布串带不了 seq）靠顶层 releaseSequence 提供跨轨比较序号。
      final Map<String, dynamic> release = buildReleaseFromManifest(
        _manifestJson(
          tag: 'v1.2.0',
          version: '1.2.0',
          channel: 'formal',
          prerelease: false,
          releaseSequence: 7850,
          assets: <Map<String, dynamic>>[
            <String, dynamic>{
              'name': 'fushi-1.2.0-arm64-v8a.apk',
              'browser_download_url':
                  'https://github.com/hajisensai/fushi/releases/download/v1.2.0/fushi-1.2.0-arm64-v8a.apk',
            },
          ],
        ),
      )!;
      expect(release['releaseSequence'], 7850);
      expect(
        releaseMatchesUpdateChannel(release, UpdateChannel.stable),
        isTrue,
      );
    });

    test('BUG-846: absent releaseSequence leaves the key unset (302 保守)', () {
      final Map<String, dynamic> release = buildReleaseFromManifest(
        _manifestJson(),
      )!;
      expect(release.containsKey('releaseSequence'), isFalse);
    });

    // BUG-5579：调试版清单顶层 tag 是版本印记，包全挂在滚动 release 上。按印记拼
    // 发布页是 404（iOS 切到调试通道点更新就打开它），发布页要跟着包的真实 release 走。
    test(
      'BUG-5579: release page follows the rolling release the assets live on',
      () {
        const String tag = 'v3.4.0-debug.32865+8e2fbbf';
        const String base =
            'https://github.com/hajisensai/Fushi/releases/download/fushi-debug-rolling';
        final Map<String, dynamic> release = buildReleaseFromManifest(
          _manifestJson(
            tag: tag,
            version: '3.4.0-debug.32865',
            channel: 'debug',
            assets: <Map<String, dynamic>>[
              // 同一份清单里还留着旧滚动 release 上的旧包（另一个 release tag）。
              <String, dynamic>{
                'name': 'fushi-1.3.3-debug.9114-ios.ipa',
                'tag': 'v1.3.3-debug.9114+d684e6d',
                'browser_download_url':
                    'https://github.com/hajisensai/Fushi/releases/download/debug-rolling/fushi-1.3.3-debug.9114-ios.ipa',
              },
              <String, dynamic>{
                'name': 'fushi-3.4.0-debug.32865-ios.ipa',
                'tag': tag,
                'browser_download_url': '$base/fushi-3.4.0-debug.32865-ios.ipa',
              },
            ],
          ),
        )!;
        expect(release['tag_name'], tag);
        expect(
          release['html_url'],
          'https://github.com/$kGitHubRepo/releases/tag/fushi-debug-rolling',
        );
      },
    );

    test('BUG-5579: release page tag falls back to the manifest tag', () {
      expect(
        manifestReleasePageTag('v1.0.0', <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'a.apk',
            'browser_download_url': 'https://example.com/a.apk',
          },
        ]),
        'v1.0.0',
      );
      // 没有同版印记的包时取任意一个能解析的包。
      expect(
        manifestReleasePageTag('v1.0.0', <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'a.apk',
            'browser_download_url':
                'https://github.com/o/r/releases/download/v1.0.0-rc/a.apk',
          },
        ]),
        'v1.0.0-rc',
      );
    });

    test('legacy manifest source keeps legacy release page fallback', () {
      final Map<String, dynamic> release = buildReleaseFromManifest(
        _manifestJson(),
        repo: kLegacyGitHubRepo,
      )!;
      expect(
        release['html_url'],
        // 传 legacy 源就该拿 legacy 仓的发布页——这条用例断的正是「不把回退源
        // 的链接硬拗成主仓」，故期望值随 kLegacyGitHubRepo 走旧名。
        'https://github.com/hajisensai/hibiki/releases/tag/v0.10.1-beta.162',
      );
    });

    test('Android updater picks apk by ABI from rebuilt release', () async {
      final Map<String, dynamic> release = buildReleaseFromManifest(
        _manifestJson(),
      )!;
      final List<Map<String, dynamic>> assets =
          (release['assets'] as List<dynamic>).cast<Map<String, dynamic>>();
      final UpdateAsset? asset = await AndroidUpdater(
        abiProvider: () async => <String>['arm64-v8a'],
      ).selectAsset(assets, channel: UpdateChannel.beta);
      expect(
        asset?.url,
        'https://github.com/hajisensai/fushi/releases/download/v0.10.1-beta.162/fushi-0.10.1-arm64-v8a.apk',
      );
    });

    test('debug manifest (prerelease true, debug tag) rebuilds and matches', () {
      final Map<String, dynamic> release = buildReleaseFromManifest(
        _manifestJson(
          tag: 'v0.10.1-debug.162+abc1234',
          version: '0.10.1-debug.162',
          channel: 'debug',
          assets: <Map<String, dynamic>>[
            <String, dynamic>{
              'name': 'fushi-0.10.1-abc1234-debug.apk',
              'browser_download_url':
                  'https://github.com/hajisensai/fushi/releases/download/v0.10.1-debug.162+abc1234/fushi-0.10.1-abc1234-debug.apk',
            },
          ],
        ),
      )!;
      expect(release['tag_name'], 'v0.10.1-debug.162+abc1234');
      expect(releaseMatchesUpdateChannel(release, UpdateChannel.debug), isTrue);
    });

    // BUG-6455：清单的 sha256 / size 丢在重建这一步，走清单的更新包就没有哈希可比。
    group('清单里的 sha256 / size 一路传到下载校验', () {
      const String name = 'fushi-0.10.2-windows-setup.exe';
      final List<int> published = <int>[0x4D, 0x5A, 1, 2, 3, 4, 5, 6];
      final String digest = sha256.convert(published).toString();

      Future<UpdateAsset> selectFromManifest({bool trusted = true}) async {
        final UpdateReleaseSelection?
        selection = await selectUpdateReleaseForCurrentPlatform(
          <Map<String, dynamic>>[
            admitFetchedRelease(
              buildReleaseFromManifest(
                _manifestJson(
                  tag: 'v0.10.2',
                  version: '0.10.2',
                  channel: 'formal',
                  prerelease: false,
                  assets: <Map<String, dynamic>>[
                    <String, dynamic>{
                      'name': name,
                      'browser_download_url':
                          'https://github.com/hajisensai/fushi/releases/download/v0.10.2/$name',
                      'size': published.length,
                      'sha256': digest,
                    },
                  ],
                ),
              )!,
              trusted: trusted,
            ),
          ],
          currentVersion: '0.10.1',
          channel: UpdateChannel.stable,
          updater: WindowsUpdater(),
        );
        return selection!.asset!;
      }

      Future<File> download(List<int> served, {bool trusted = true}) async {
        final UpdateAsset asset = await selectFromManifest(trusted: trusted);
        final Directory dir = await Directory.systemTemp.createTemp(
          'fushi_manifest_digest_',
        );
        addTearDown(() => dir.delete(recursive: true));
        return downloadUpdateAsset(
          asset: asset,
          version: '0.10.2',
          updatesDir: dir,
          candidateUrls: <String>[asset.url],
          openUrl: (_, __) async => UpdateDownloadResponse.bytes(
            statusCode: HttpStatus.ok,
            body: served,
            headers: <String, String>{
              HttpHeaders.contentLengthHeader: '${served.length}',
            },
          ),
        );
      }

      test('选出的资产带哈希与大小', () async {
        final UpdateAsset asset = await selectFromManifest();
        expect(asset.sha256Digest, digest);
        expect(asset.sizeBytes, published.length);
      });

      test('内容相符的包登记为已验证（Windows 提权安装只认它）', () async {
        final File file = await download(published);
        expect(UpdateDownloadTrust.verifiedSha256For(file), digest);
      });

      test('第三方镜像转述的哈希照样校验下载，但不登记为提权凭据（BUG-6474）', () async {
        final File file = await download(published, trusted: false);
        expect(UpdateDownloadTrust.verifiedSha256For(file), isNull);
        await expectLater(
          download(<int>[...published.take(7), 0xFF], trusted: false),
          throwsA(isA<ResumableDownloadIntegrityException>()),
        );
      });

      test('大小相同、内容被换的包拒收', () async {
        await expectLater(
          download(<int>[...published.take(7), 0xFF]),
          throwsA(isA<ResumableDownloadIntegrityException>()),
        );
      });

      test('清单没有这两个字段时照旧没有哈希', () {
        final Map<String, dynamic> asset =
            (buildReleaseFromManifest(_manifestJson())!['assets']
                    as List<dynamic>)
                .cast<Map<String, dynamic>>()
                .first;
        expect(asset.containsKey('sha256'), isFalse);
        expect(asset.containsKey('size'), isFalse);
      });
    });

    test('unrecognized schemaVersion (future) safely returns null', () {
      expect(buildReleaseFromManifest(_manifestJson(schemaVersion: 2)), isNull);
    });

    test('missing tag field safely returns null', () {
      final String body = jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'prerelease': true,
        'assets': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'x.apk',
            'browser_download_url': 'https://example.com/x.apk',
          },
        ],
      });
      expect(buildReleaseFromManifest(body), isNull);
    });

    test('empty assets or no valid browser_download_url returns null', () {
      expect(
        buildReleaseFromManifest(
          _manifestJson(assets: const <Map<String, dynamic>>[]),
        ),
        isNull,
      );
      final String missingUrl = jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'tag': 'v0.10.1-beta.162',
        'prerelease': true,
        'assets': <Map<String, dynamic>>[
          <String, dynamic>{'name': 'x.apk'},
        ],
      });
      expect(buildReleaseFromManifest(missingUrl), isNull);
    });

    test('malformed JSON or non-object top-level safely returns null', () {
      expect(buildReleaseFromManifest('not json {{{'), isNull);
      expect(buildReleaseFromManifest('[1,2,3]'), isNull);
      expect(buildReleaseFromManifest('NOTOBJ'), isNull);
    });

    test('missing notes degrades body to empty string (no throw)', () {
      final String body = jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'tag': 'v0.10.1-beta.162',
        'prerelease': true,
        'assets': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'x.apk',
            'browser_download_url': 'https://example.com/x.apk',
          },
        ],
      });
      expect(buildReleaseFromManifest(body)!['body'], '');
    });
  });

  group('manifest candidate fallback (direct-first + mirror prefixes)', () {
    test(
      'beta manifest URL candidates: direct, fushi.moe, then gh proxy prefixes',
      () {
        final List<String> urls = updateCheckUrls(
          manifestUrlForChannel(UpdateChannel.beta)!,
        );
        expect(
          urls.first,
          kBetaManifestUrl,
          reason: 'direct raw must be first',
        );
        expect(urls[1], officialManifestUrl(kBetaManifestUrl));
        for (final String u in urls.skip(2)) {
          expect(
            u.endsWith(kBetaManifestUrl),
            isTrue,
            reason: 'mirror candidate must wrap the direct URL: $u',
          );
          expect(u, isNot(kBetaManifestUrl));
        }
        expect(urls.length, greaterThan(1));
      },
    );

    test('direct-first failure: concurrent race still obtains manifest body '
        'from a mirror (TODO-821)', () async {
      final List<String> attempted = <String>[];
      final List<String> urls = updateCheckUrls(
        manifestUrlForChannel(UpdateChannel.beta)!,
      );
      final String json = _manifestJson();
      final UpdateCheckResponse? body = await fetchFirstSuccessfulBody(
        urls,
        fetch: (String u) async {
          attempted.add(u);
          if (u == urls.first) return null;
          return json;
        },
      );
      expect(body?.body, json);
      // TODO-821：串行逐个尝试改并发竞速 → 全部候选并发发起（含失败的直连），
      // 不多不少（串行只会 attempt 到第 2 个，unorderedEquals 直接转红）。
      expect(attempted, unorderedEquals(urls), reason: '并发竞速对所有候选并发发起 fetch');
      // 直连失败 → 镜像合法成功胜出，仍能拿到并重建 manifest。
      expect(buildReleaseFromManifest(body!.body), isNotNull);
    });

    test(
      'all candidates fail returns null (upper layer falls back to API)',
      () async {
        final List<String> urls = updateCheckUrls(
          manifestUrlForChannel(UpdateChannel.debug)!,
        );
        final UpdateCheckResponse? body = await fetchFirstSuccessfulBody(
          urls,
          fetch: (String _) async => null,
        );
        expect(body, isNull);
      },
    );
  });
}
