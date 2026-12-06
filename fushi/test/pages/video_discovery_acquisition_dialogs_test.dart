import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/media/video/acquisition/host_video_acquisition_assembly.dart'
    show videoDiscoveryIdentityKeys;
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/download/video_subtitle_registry.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi/src/pages/implementations/video_discovery_acquisition_dialogs.dart';
import 'package:fushi/src/utils/components/fushi_masthead_scaffold.dart'
    show FushiMastheadHeader;
import '../helpers/glass_unwrap.dart';

/// 一个「答了但没有匹配」的来源：successfulProviderCount=1、items 为空。
/// 与「一个来源都没有」必须是两种空态（BUG-1713）。
class _EmptyButLiveProvider implements VideoResourceProvider {
  @override
  String get id => 'torznab';

  @override
  Set<VideoDiscoveryCategory> get categories =>
      const <VideoDiscoveryCategory>{};

  @override
  int get priority => 10;

  @override
  Future<ProviderBatchResult<VideoResourceCandidate>> search(
    VideoResourceSearchRequest request,
  ) async => ProviderBatchResult<VideoResourceCandidate>.success(
    const <VideoResourceCandidate>[],
  );

  @override
  Future<TorrentAddPayload> resolve(VideoResourceCandidate candidate) async =>
      throw UnimplementedError();

  @override
  void close() {}
}

class _ResourceCandidate extends VideoResourceCandidate {
  _ResourceCandidate({
    required super.providerId,
    required super.providerInstanceId,
    required super.remoteId,
    required super.title,
    super.providerPriority = 10,
    super.resolution,
    super.releaseGroup,
    super.trusted,
  });
}

VideoMediaReference _reference() => VideoMediaReference(
  providerId: 'anilist',
  mediaId: '100',
  mediaKind: VideoMetadataMediaKind.tv,
  discoveryCategory: VideoDiscoveryCategory.anime,
  title: '测试动画',
  originalTitle: 'テストアニメ',
  aliases: const <String>['Test Anime'],
  year: 2026,
  anilistId: 100,
);

VideoDownloadJobRow _job({
  String lifecycle = VideoDownloadJobLifecycle.active,
  String stage = VideoDownloadJobStage.subtitle,
  String provider = 'anilist',
  String externalId = '100',
}) => VideoDownloadJobRow(
  jobId: 'job-1',
  resourceProvider: 'nyaa:default',
  selectedResourceId: 'release-1',
  magnetUri: null,
  resourceTitle: '[Group] 测试动画 - 03 [1080p]',
  torrentHash: null,
  metadataProvider: provider,
  externalId: externalId,
  mediaKind: 'tv',
  discoveryCategory: 'anime',
  title: '测试动画',
  year: 2026,
  season: 1,
  coverUrl: null,
  backendKind: 'embedded',
  backendTaskId: null,
  backendProfileId: null,
  fingerprint: 'embedded-test',
  category: 'fushi-video',
  targetSourceId: null,
  collectionId: null,
  organizationPolicy: 'library',
  subtitlePolicy: 'bestEffort',
  observedSavePath: null,
  targetRelativeRoot: null,
  lifecycle: lifecycle,
  stage: stage,
  stageProgress: 0.5,
  priority: 0,
  attemptCount: 0,
  maxAttempts: 3,
  nextAttemptAt: null,
  claimedBy: null,
  claimExpiresAt: null,
  lastError: null,
  createdAt: 1,
  updatedAt: 1,
  completedAt: null,
);

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  test('严格订阅规则锁定所选 release 且只锁定有证据的语言', () {
    final StrictVideoSubscriptionFilter? nyaa =
        deriveStrictVideoSubscriptionFilter(
          _ResourceCandidate(
            providerId: 'nyaa',
            providerInstanceId: 'nyaa',
            remoteId: '1',
            title: '[Group] Show - 03 [1080p]',
            releaseGroup: 'Group',
            resolution: '1080p',
            trusted: true,
          ),
        );

    expect(nyaa, isNotNull);
    expect(nyaa!.json, contains('"strict":true'));
    expect(nyaa.json, contains('"releaseGroup":"Group"'));
    expect(nyaa.json, contains('"resolution":"1080p"'));
    expect(nyaa.json, contains('"trusted":true'));
    expect(episodeNumberFromReleaseTitle('[Group] Show - 03 [1080p]'), 3);
    expect(
      deriveStrictVideoSubscriptionFilter(
        _ResourceCandidate(
          providerId: 'nyaa',
          providerInstanceId: 'nyaa',
          remoteId: '2',
          title: 'unknown release',
        ),
      ),
      isNull,
    );

    final StrictVideoSubscriptionFilter? torznab =
        deriveStrictVideoSubscriptionFilter(
          _ResourceCandidate(
            providerId: 'torznab',
            providerInstanceId: 'indexer',
            remoteId: '3',
            title: 'Show.S01E03.1080p.WEB-DL.Dual.Audio.HEVC-Group',
            releaseGroup: 'Group',
            resolution: '1080p',
          ),
        );
    expect(torznab, isNotNull);
    expect(torznab!.json, contains('"language":"Dual.Audio"'));

    final StrictVideoSubscriptionFilter? noLanguage =
        deriveStrictVideoSubscriptionFilter(
          _ResourceCandidate(
            providerId: 'torznab',
            providerInstanceId: 'indexer',
            remoteId: '4',
            title: 'Show.S01E03.1080p.WEB-DL.HEVC-Group',
            releaseGroup: 'Group',
            resolution: '1080p',
          ),
        );
    expect(noLanguage!.json, isNot(contains('language')));
  });

  test('下载资源自由搜索必须提供可精确刮削的 provider ID 与年份', () {
    expect(
      buildManualVideoMediaReference(
        providerId: 'manual',
        mediaId: '100',
        title: '测试动画',
        yearText: '2026',
        category: VideoDiscoveryCategory.anime,
        mediaKind: VideoMetadataMediaKind.tv,
      ),
      isNull,
    );
    expect(
      buildManualVideoMediaReference(
        providerId: 'anidb',
        mediaId: '',
        title: '测试动画',
        yearText: '2026',
        category: VideoDiscoveryCategory.anime,
        mediaKind: VideoMetadataMediaKind.tv,
      ),
      isNull,
    );
    expect(
      buildManualVideoMediaReference(
        providerId: 'bangumi',
        mediaId: '100',
        title: '测试动画',
        yearText: '2026',
        category: VideoDiscoveryCategory.anime,
        mediaKind: VideoMetadataMediaKind.tv,
      ),
      isNull,
    );
    final VideoMediaReference reference = buildManualVideoMediaReference(
      providerId: 'anidb',
      mediaId: '100',
      title: '测试动画',
      yearText: '2026',
      category: VideoDiscoveryCategory.anime,
      mediaKind: VideoMetadataMediaKind.tv,
    )!;
    expect(reference.providerId, 'anidb');
    expect(reference.mediaId, '100');
    expect(reference.anidbId, 100);
    expect(reference.year, 2026);
    expect(reference.mediaKind, VideoMetadataMediaKind.tv);

    final VideoMediaReference animeMovie = buildManualVideoMediaReference(
      providerId: 'anidb',
      mediaId: '200',
      title: '动画电影',
      yearText: '2026',
      category: VideoDiscoveryCategory.anime,
      mediaKind: VideoMetadataMediaKind.movie,
    )!;
    expect(animeMovie.discoveryCategory, VideoDiscoveryCategory.anime);
    expect(animeMovie.mediaKind, VideoMetadataMediaKind.movie);
  });

  test('活动任务字幕只接受强身份一致且未越过 subtitle 的任务', () {
    expect(isAttachableVideoDownloadJob(_job(), _reference()), isTrue);
    expect(
      isAttachableVideoDownloadJob(
        _job(lifecycle: VideoDownloadJobLifecycle.needsAttention),
        _reference(),
      ),
      isTrue,
    );
    expect(
      isAttachableVideoDownloadJob(
        _job(stage: VideoDownloadJobStage.import),
        _reference(),
      ),
      isFalse,
    );
    expect(
      isAttachableVideoDownloadJob(
        _job(lifecycle: VideoDownloadJobLifecycle.failed),
        _reference(),
      ),
      isFalse,
    );
    expect(
      isAttachableVideoDownloadJob(_job(externalId: 'different'), _reference()),
      isFalse,
    );
  });

  test('发现条目身份只有一份口径：查库的身份集与附加任务判据同源（BUG-5873）', () {
    final VideoMediaReference reference = VideoMediaReference(
      providerId: 'AniList',
      mediaId: ' 100 ',
      mediaKind: VideoMetadataMediaKind.tv,
      discoveryCategory: VideoDiscoveryCategory.anime,
      title: '测试动画',
      anilistId: 100,
      anidbId: 7,
      imdbId: 'TT0042',
      externalIds: const <String, String>{
        'anidb': '8',
        'tmdb': '99',
        'MAL': ' X ',
      },
    );
    expect(
      videoDiscoveryIdentityKeys(reference),
      <({String provider, String externalId})>{
        (provider: 'anilist', externalId: '100'),
        (provider: 'anidb', externalId: '7'),
        (provider: 'anidb', externalId: '8'),
        (provider: 'imdb', externalId: 'tt0042'),
        (provider: 'mal', externalId: 'x'),
      },
    );
    // 有专门字段的 tmdb 只认字段（这里为空），externalIds 里的同名条目不算。
    expect(
      isAttachableVideoDownloadJob(
        _job(provider: 'tmdb', externalId: '99'),
        reference,
      ),
      isFalse,
    );
    for (final (String provider, String id) in <(String, String)>[
      ('anidb', '7'),
      ('anidb', '8'),
      ('IMDB', 'tt0042'),
      ('mal', 'x'),
    ]) {
      expect(
        isAttachableVideoDownloadJob(
          _job(provider: provider, externalId: id),
          reference,
        ),
        isTrue,
        reason: '$provider:$id',
      );
    }
  });

  test('字幕安装遇到不同内容不覆盖并对相同内容保持幂等', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'subtitle-safe',
    );
    addTearDown(() => root.delete(recursive: true));
    final VideoSubtitleDownload first = VideoSubtitleDownload(
      bytes: Uint8List.fromList(<int>[1, 2, 3]),
      fileName: 'same.srt',
      language: 'zh',
    );
    final VideoSubtitleDownload second = VideoSubtitleDownload(
      bytes: Uint8List.fromList(<int>[4, 5, 6]),
      fileName: 'same.srt',
      language: 'zh',
    );

    final String firstPath = await installDiscoverySubtitle(
      download: first,
      target: SubtitleInstallTarget.directory,
      selectedPath: root.path,
    );
    final String samePath = await installDiscoverySubtitle(
      download: first,
      target: SubtitleInstallTarget.directory,
      selectedPath: root.path,
    );
    final String secondPath = await installDiscoverySubtitle(
      download: second,
      target: SubtitleInstallTarget.directory,
      selectedPath: root.path,
    );

    expect(samePath, firstPath);
    expect(firstPath, isNot(secondPath));
    expect(await File(firstPath).readAsBytes(), <int>[1, 2, 3]);
    expect(await File(secondPath).readAsBytes(), <int>[4, 5, 6]);
  });

  testWidgets('BUG-1482 资源对话框双下拉框在窄宽度不横向溢出', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(700, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: VideoDiscoveryResourceSearchDialog(
              item: VideoDiscoveryItem(reference: _reference()),
              registry: VideoResourceRegistry(const <VideoResourceProvider>[]),
              sources: const <MediaSourceRow>[
                MediaSourceRow(
                  videoGroupingMode: 'series',
                  isPrivate: false,
                  autoScan: false,
                  lastScanId: 0,
                  id: 1,
                  label: 'himoto',
                  mediaKind: 'video',
                  transport: 'local',
                  rootPath: r'D:\\media',
                  mediaCount: 0,
                  recursive: true,
                  sortOrder: 0,
                  createdAt: 1,
                ),
              ],
              defaultSourceId: 1,
              onSubmit: (VideoDiscoveryDownloadSelection selection) async {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('video-resource-source')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('video-resource-subtitle-policy')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('资源搜索使用独立页并默认展示罗马字和日文查询', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: VideoDiscoveryResourceSearchPage(
            item: VideoDiscoveryItem(reference: _reference()),
            registry: VideoResourceRegistry(const <VideoResourceProvider>[]),
            sources: const <MediaSourceRow>[
              MediaSourceRow(
                videoGroupingMode: 'series',
                isPrivate: false,
                autoScan: false,
                lastScanId: 0,
                id: 1,
                label: 'himoto',
                mediaKind: 'video',
                transport: 'local',
                rootPath: r'D:\\media',
                mediaCount: 0,
                recursive: true,
                sortOrder: 0,
                createdAt: 1,
              ),
            ],
            onSubmit: (VideoDiscoveryDownloadSelection selection) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final TextField query = tester.widget<TextField>(
      glassUnwrap<TextField>(
        find.byKey(const ValueKey<String>('video-resource-query')),
      ),
    );
    expect(query.controller!.text, 'Test Anime');
    expect(find.widgetWithText(ActionChip, 'Test Anime'), findsOneWidget);
    expect(find.widgetWithText(ActionChip, 'テストアニメ'), findsOneWidget);
    expect(find.byType(Scaffold), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('订阅使用与资源搜索相同的独立全屏页面', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: VideoDiscoverySubscriptionPage(
            item: VideoDiscoveryItem(reference: _reference()),
            registry: VideoResourceRegistry(const <VideoResourceProvider>[]),
            sources: const <MediaSourceRow>[
              MediaSourceRow(
                videoGroupingMode: 'series',
                isPrivate: false,
                autoScan: false,
                lastScanId: 0,
                id: 1,
                label: 'himoto',
                mediaKind: 'video',
                transport: 'local',
                rootPath: r'D:\\media',
                mediaCount: 0,
                recursive: true,
                sortOrder: 0,
                createdAt: 1,
              ),
            ],
            onSubmit: (VideoDiscoverySubscriptionSelection selection) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(Scaffold), findsOneWidget);
    expect(
      find.descendant(
        // 重设计外壳下页名画在二级页页头大字里（不再是旧的标题胶囊顶栏）。
        of: find.byType(FushiMastheadHeader),
        matching: find.text(t.video_discovery_subscribe),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('video-resource-query')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('video-subscription-submit')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  // BUG-1713：一个索引器都没配时，registry 是空扇出（0 成功 0 失败），结果与
  // 「来源都答了但没有匹配」同形。此前两者共用「没有匹配的作品」，用户只会一遍遍
  // 换搜索词，永远看不到「你还没配来源」。
  testWidgets('零可用来源时资源搜索给配置引导而不是没有匹配的作品', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: VideoDiscoveryResourceSearchPage(
            item: VideoDiscoveryItem(reference: _reference()),
            registry: VideoResourceRegistry(const <VideoResourceProvider>[]),
            sources: const <MediaSourceRow>[],
            onSubmit: (VideoDiscoveryDownloadSelection selection) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('video-resource-no-provider')),
      findsOneWidget,
    );
    expect(find.text(t.video_resource_no_provider_title), findsOneWidget);
    expect(find.text(t.bt_site_empty_hint), findsOneWidget);
    // Fushi 不内置 BT 站：空态直接给去添加 BT 站的入口。
    expect(
      find.byKey(const ValueKey<String>('video-resource-open-bt-sites')),
      findsOneWidget,
    );
    expect(find.text(t.video_discovery_empty), findsNothing);
  });

  testWidgets('来源答了但零结果仍然是没有匹配的作品', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: VideoDiscoveryResourceSearchPage(
            item: VideoDiscoveryItem(reference: _reference()),
            registry: VideoResourceRegistry(<VideoResourceProvider>[
              _EmptyButLiveProvider(),
            ]),
            sources: const <MediaSourceRow>[],
            onSubmit: (VideoDiscoveryDownloadSelection selection) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(t.video_discovery_empty), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('video-resource-no-provider')),
      findsNothing,
    );
  });

  // BUG-1714：这个选项以前拼的是播放器控件的串（「必选控制必须保留在播放器上。」）。
  testWidgets('必须有字幕的选项不复用播放器控件文案', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: VideoDiscoveryResourceSearchPage(
            item: VideoDiscoveryItem(reference: _reference()),
            registry: VideoResourceRegistry(const <VideoResourceProvider>[]),
            sources: const <MediaSourceRow>[],
            onSubmit: (VideoDiscoveryDownloadSelection selection) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey<String>('video-resource-subtitle-policy')),
    );
    await tester.pumpAndSettle();

    expect(find.text(t.anime_download_require_subs), findsWidgets);
    expect(find.textContaining(t.video_control_reject_required), findsNothing);
  });

  testWidgets('零可用字幕来源时给配置引导', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: VideoDiscoverySubtitleSearchPage(
            item: VideoDiscoveryItem(reference: _reference()),
            registry: VideoSubtitleRegistry(const <VideoSubtitleProvider>[]),
            pickVideo: (BuildContext context) async => null,
            pickDirectory: (BuildContext context) async => null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('video-subtitle-no-provider')),
      findsOneWidget,
    );
    expect(find.text(t.video_subtitle_no_provider_title), findsOneWidget);
  });

  testWidgets('字幕搜索使用独立页而不是居中对话框', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: VideoDiscoverySubtitleSearchPage(
            item: VideoDiscoveryItem(reference: _reference()),
            registry: VideoSubtitleRegistry(const <VideoSubtitleProvider>[]),
            pickVideo: (BuildContext context) async => null,
            pickDirectory: (BuildContext context) async => null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(Scaffold), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('video-subtitle-target')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
