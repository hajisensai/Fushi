// 纯 Dart 引擎音乐扫描 / 光盘导入 / 刮削 / MV 服务迁移回归测试（#5551 Phase 3 Part 1）。
// 零 package:flutter / dart:ui 依赖，可在无头服务端同一纯 Dart 运行时直接跑通。
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/library_scan/source_file_system.dart';
import 'package:fushi_engine/media/links/theme_song/theme_song_detector.dart';
import 'package:fushi_engine/media/metadata/dlsite/dlsite_client.dart';
import 'package:fushi_engine/media/music/disc/music_disc.dart';
import 'package:fushi_engine/media/music/disc/music_disc_import.dart';
import 'package:fushi_engine/media/music/metadata/music_auxiliary_providers.dart';
import 'package:fushi_engine/media/music/metadata/music_dlsite_scraper.dart';
import 'package:fushi_engine/media/music/metadata/music_metadata_models.dart';
import 'package:fushi_engine/media/music/metadata/music_metadata_provider.dart';
import 'package:fushi_engine/media/music/metadata/music_metadata_resolver.dart';
import 'package:fushi_engine/media/music/metadata/music_release_videos.dart';
import 'package:fushi_engine/media/music/metadata/music_scrape_service.dart';
import 'package:fushi_engine/media/music/metadata/music_video_auto_match.dart';
import 'package:fushi_engine/media/music/metadata/music_video_service.dart';
import 'package:fushi_engine/media/music/music_library_scanner.dart';
import 'package:fushi_engine/media/music/music_track_path.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

MusicScannedTrack _scannedTrack({
  required String trackUid,
  required String path,
  required String title,
  String? artistCredit,
  String? albumUid,
  String? albumTitle,
  int? durationMs,
  int fileMtimeMs = 1000,
  int fileSize = 2000,
}) => MusicScannedTrack(
  path: path,
  trackUid: trackUid,
  cueStartMs: null,
  cueEndMs: null,
  durationMs: durationMs,
  codec: 'flac',
  sampleRate: 44100,
  bitDepth: 16,
  channels: 2,
  bitrateKbps: 900,
  isLossless: true,
  title: title,
  titleSort: null,
  artistCredit: artistCredit,
  albumTitle: albumTitle,
  albumTitleSort: null,
  albumArtist: artistCredit,
  albumUid: albumUid,
  discNo: 1,
  discTotal: 1,
  trackNo: 1,
  year: 2026,
  releaseDate: '2026-01-01',
  genre: null,
  catalogNo: null,
  rgTrackGain: null,
  rgTrackPeak: null,
  rgAlbumGain: null,
  rgAlbumPeak: null,
  mbRecordingId: null,
  mbWorkId: null,
  mbReleaseId: null,
  mbReleaseGroupId: null,
  fileMtimeMs: fileMtimeMs,
  fileSize: fileSize,
  hasEmbeddedCover: false,
  folderCoverPath: null,
  cueSheetPath: null,
  credits: const <MusicScanCredit>[],
);

class _MemoryByteReader implements SourceByteReader {
  _MemoryByteReader(this._files);

  final Map<String, Uint8List> _files;

  @override
  Future<Uint8List> readBytes(String path) async =>
      _files[path] ?? Uint8List(0);

  @override
  Future<Uint8List> readRange(String path, int offset, int length) async {
    final Uint8List data = _files[path] ?? Uint8List(0);
    if (offset >= data.length) return Uint8List(0);
    final int end = (offset + length).clamp(offset, data.length);
    return Uint8List.sublistView(data, offset, end);
  }
}

class _FakeMbProvider implements MusicRecordingProvider {
  static const MusicRecording _recording = MusicRecording(
    mbRecordingId: '79a8b80c-018d-4004-b3ff-cc10d21a3ddd',
    title: 'Engine Track',
    durationMs: 210000,
    artistCredit: <MusicArtistCredit>[
      MusicArtistCredit(name: 'Artist A', mbArtistId: 'artist-a'),
    ],
    releases: <MusicReleaseRef>[
      MusicReleaseRef(
        mbReleaseId: 'dad6dbbe-68a8-4b31-8c60-2fd287360d50',
        title: 'Engine Album',
        releaseGroupId: 'rg-engine',
        status: 'Official',
        primaryType: 'Album',
        date: '2026-01-01',
        discPosition: 1,
        trackPosition: 1,
      ),
    ],
  );

  @override
  MusicMetadataProviderKind get providerKind =>
      MusicMetadataProviderKind.musicbrainz;

  @override
  bool get isAvailable => true;

  @override
  String? get unavailableReason => null;

  @override
  void close() {}

  @override
  Future<List<MusicRecording>> searchRecordings(
    MusicRecordingSearchQuery query,
  ) async => const <MusicRecording>[_recording];

  @override
  Future<MusicRecording?> fetchRecording(String id) async =>
      id == _recording.mbRecordingId ? _recording : null;

  @override
  Future<MusicWork?> fetchWork(String mbWorkId) async => null;
}

class _FakeCoverProvider implements MusicCoverProvider {
  @override
  MusicMetadataProviderKind get providerKind =>
      MusicMetadataProviderKind.coverArtArchive;

  @override
  bool get isAvailable => true;

  @override
  String? get unavailableReason => null;

  @override
  void close() {}

  @override
  Future<List<MusicCoverImage>> fetchReleaseCovers(String mbReleaseId) async =>
      const <MusicCoverImage>[
        MusicCoverImage(
          imageUrl: 'https://example.invalid/front.jpg',
          thumbnails: <String, String>{
            '500': 'https://example.invalid/front-500.jpg',
          },
          types: <String>['Front'],
          front: true,
        ),
      ];

  @override
  Future<List<int>> download(String url) async => <int>[0xFF, 0xD8, 0xFF, 0xD9];
}

class _FakeDlsiteClient extends DlsiteClient {
  _FakeDlsiteClient({required this.productBody}) : super(locale: 'ja_JP');

  final String productBody;

  @override
  Future<String> fetchProductBody(DlsiteWorkId id) async => productBody;

  @override
  Future<String> fetchRatingBody(DlsiteWorkId id) async => '{}';
}

class _FakeDecoder implements ThemeSongAudioDecoder {
  int decodeCount = 0;

  @override
  Future<void> decodeToRawPcm({
    required String input,
    required String output,
    int? startMs,
    int? durationMs,
  }) async {
    decodeCount++;
    File(output).writeAsBytesSync(Uint8List.fromList(<int>[1, 2, 3, 4]));
  }
}

class _FakeFingerprintEngine implements ThemeSongFingerprintEngine {
  @override
  int get version => 1;

  @override
  Future<Uint32List> fingerprintRawPcm(String path) async =>
      Uint32List.fromList(<int>[10, 20, 30, 40]);

  @override
  Future<AudioFingerprintMatch?> align(
    Uint32List needle,
    Uint32List haystack,
  ) async => const AudioFingerprintMatch(
    offset: Duration(milliseconds: 1250),
    haystackStart: Duration(seconds: 2),
    haystackEnd: Duration(seconds: 42),
    needleStart: Duration.zero,
    needleEnd: Duration(seconds: 40),
    startAtNeedleEdge: true,
    endAtNeedleEdge: false,
    meanBitError: 0.05,
    confidence: 0.92,
    matchedItems: 300,
    runItems: 300,
  );
}

void main() {
  late Directory tempRoot;
  late FushiDatabase db;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('fushi_music_engine_test_');
    enginePaths = FixedEnginePaths(
      documents: Directory(p.join(tempRoot.path, 'docs')),
      support: Directory(p.join(tempRoot.path, 'support')),
      temp: Directory(p.join(tempRoot.path, 'tmp')),
    );
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  test('pure-Dart music path locality predicates', () {
    expect(
      isMusicRemoteSourceTrack(sourceId: 1, path: 'https://nas/a.flac'),
      isTrue,
    );
    expect(
      isMusicRemoteSourceTrack(sourceId: 1, path: 'sftp://nas/a.flac'),
      isTrue,
    );
    expect(
      isMusicRemoteSourceTrack(sourceId: null, path: 'https://nas/a.flac'),
      isFalse,
    );
    expect(isMusicLocalFilePath(p.join(tempRoot.path, 'track.flac')), isTrue);
    expect(isMusicLocalFilePath('https://nas/a.flac'), isFalse);
    expect(isMusicLocalFilePath('fushi-host-music:///h/t'), isFalse);
  });

  test(
    'engine MusicLibraryScanner scans local & remote tracks, caches cover via EnginePaths, and soft-deletes missing tracks',
    () async {
      final int sourceId = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Headless Music',
          mediaKind: SourceLibraryKind.music.dbValue,
          rootPath: p.join(tempRoot.path, 'music'),
          createdAt: 1000,
        ),
      );
      final String trackPath = p.join(tempRoot.path, 'music', '01.flac');
      int pass = 0;
      final MusicLibraryScanner scanner = MusicLibraryScanner(
        db,
        parserRevision: () => 7,
        discRegistrar: (_, {bool recursive = true}) async =>
            const <String, String>{},
        scanner:
            (
              String root, {
              bool recursive = true,
              Map<String, ({int mtimeMs, int size})> known =
                  const <String, ({int mtimeMs, int size})>{},
            }) async* {
              pass++;
              if (pass == 1) {
                yield MusicScanBatch(
                  done: true,
                  records: <MusicScanRecord>[
                    _scannedTrack(
                      trackUid: 'trk-1',
                      path: trackPath,
                      title: 'First Song',
                      albumUid: 'alb-1',
                      albumTitle: 'First Album',
                      durationMs: 180000,
                      fileMtimeMs: 1234,
                      fileSize: 5678,
                    ),
                  ],
                );
              } else {
                // Second scan: file disappeared → should soft-delete.
                yield const MusicScanBatch(
                  done: true,
                  records: <MusicScanRecord>[],
                );
              }
            },
      );

      final MusicScanSummary first = await scanner.scanSource(
        sourceId: sourceId,
        rootPath: p.join(tempRoot.path, 'music'),
      );
      expect(first.trackCount, 1);
      expect(first.parsedTrackCount, 1);
      expect(first.removedTrackCount, 0);
      expect(
        await db.getPref('$kMusicScanParserRevisionPrefKeyPrefix$sourceId'),
        '7',
      );

      final MusicScanSummary second = await scanner.scanSource(
        sourceId: sourceId,
        rootPath: p.join(tempRoot.path, 'music'),
      );
      expect(second.trackCount, 0);
      expect(second.removedTrackCount, 1);

      // Remote scan caches cover into EnginePaths.musicCoversDirectory().
      final int remoteSourceId = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Remote WebDAV Music',
          mediaKind: SourceLibraryKind.music.dbValue,
          rootPath: 'https://nas.local/music',
          transport: const Value<String>('webdav'),
          createdAt: 2000,
        ),
      );
      final Uint8List jpg = Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xD9]);
      final MusicLibraryScanner remoteScanner = MusicLibraryScanner(
        db,
        parserRevision: () => 7,
        listingScanner:
            ({
              required String root,
              required List<MusicListedFile> files,
              required Map<String, Uint8List> cueBytes,
              required MusicRangeFetcher fetch,
              Map<String, ({int mtimeMs, int size})> known =
                  const <String, ({int mtimeMs, int size})>{},
            }) async* {
              yield MusicScanBatch(
                done: true,
                records: <MusicScanRecord>[
                  MusicScanCover('https://nas.local/music/02.flac', jpg),
                  _scannedTrack(
                    trackUid: 'trk-remote',
                    path: 'https://nas.local/music/02.flac',
                    title: 'Remote Song',
                    albumUid: 'alb-remote',
                    albumTitle: 'Remote Album',
                    durationMs: 200000,
                    fileMtimeMs: 100,
                    fileSize: 200,
                  ),
                ],
              );
            },
      );
      final MusicScanSummary remote = await remoteScanner.scanRemoteSource(
        sourceId: remoteSourceId,
        rootPath: 'https://nas.local/music',
        entries: const <SourceFileEntry>[
          SourceFileEntry(
            name: '02.flac',
            path: 'https://nas.local/music/02.flac',
            isDirectory: false,
            sizeBytes: 200,
            modifiedAt: 100,
          ),
        ],
        bytes: _MemoryByteReader(const <String, Uint8List>{}),
      );
      expect(remote.trackCount, 1);
      final MusicAlbumRow? remoteAlbum = await db.getMusicAlbum('alb-remote');
      expect(remoteAlbum?.coverPath, isNotNull);
      final String cachedCover = rootRegistry.localPathOrEmpty(
        remoteAlbum!.coverPath!,
      );
      expect(File(cachedCover).existsSync(), isTrue);
      expect(
        p.isWithin(
          (await enginePaths.musicCoversDirectory()).path,
          cachedCover,
        ),
        isTrue,
      );
    },
  );

  test(
    'engine MusicDiscImportService registers disc album and imports chapters without Flutter',
    () async {
      final Directory discDir = Directory(p.join(tempRoot.path, 'LiveBD'))
        ..createSync(recursive: true);
      final File indexFile = File(p.join(discDir.path, 'BDMV', 'index.bdmv'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(<int>[1, 2, 3]);
      Directory(
        p.join(discDir.path, 'BDMV', 'PLAYLIST'),
      ).createSync(recursive: true);
      final MusicDiscInfo discInfo = MusicDiscInfo(
        kind: MusicDiscKind.bluray,
        rootPath: discDir.path,
        name: 'Live 2026',
        discId: 'disc-live-2026',
        identityFilePath: indexFile.path,
        titles: <MusicDiscTitle>[
          MusicDiscTitle(
            titlePath: p.join(discDir.path, 'BDMV', 'PLAYLIST', '00001.mpls'),
            number: 1,
            label: '00001',
            duration: const Duration(minutes: 6),
            isMainFeature: true,
            chapters: const <MusicDiscChapter>[
              MusicDiscChapter(
                number: 1,
                start: Duration.zero,
                end: Duration(minutes: 3),
              ),
              MusicDiscChapter(
                number: 2,
                start: Duration(minutes: 3),
                end: Duration(minutes: 6),
              ),
            ],
          ),
        ],
      );
      final MusicDiscImportService discService = MusicDiscImportService(
        db,
        reader: (String root) async => discInfo,
      );
      final Map<String, String> failures = await discService.registerDiscsUnder(
        tempRoot.path,
      );
      expect(failures, isEmpty);
      final List<MusicAlbumRow> albums = await db.listMusicAlbums();
      expect(albums, hasLength(1));
      expect(albums.single.title, 'Live 2026');

      final int imported = await discService.importChapters(
        discInfo,
        titleNumbers: const <int>{1},
        chapterTitle: (_, MusicDiscChapter ch) => 'Track ${ch.number}',
      );
      expect(imported, 2);
      expect(await db.listMusicTracks(), hasLength(2));
    },
  );

  test(
    'engine MusicScrapeService & MusicDlsiteScraper respect album locks and save cover via EnginePaths',
    () async {
      await db.writeMusicScanBatch(
        musicScanBatchWriteOf(
          <MusicScannedTrack>[
            _scannedTrack(
              trackUid: 'trk-open',
              path: '/music/open/01.flac',
              title: 'Engine Track',
              artistCredit: 'Artist A',
              albumUid: 'alb-open',
              albumTitle: 'Engine Album',
              durationMs: 210000,
            ),
            _scannedTrack(
              trackUid: 'trk-locked',
              path: '/music/locked/01.flac',
              title: 'Secret Track',
              artistCredit: 'Artist B',
              albumUid: 'alb-locked',
              albumTitle: 'RJ123456 Secret',
              durationMs: 210000,
            ),
          ],
          sourceId: null,
          now: 1000,
        ),
      );
      await db.setMediaLocked(TagHostKind.musicAlbum, 'alb-locked', true);

      final MusicScrapeService service = MusicScrapeService(
        database: () => db,
        acoustidApiKey: () => '',
        vgmdbEnabled: () => false,
        fingerprinter: (_) async => null,
        scraperFactory:
            ({required String acoustidApiKey, required bool vgmdbEnabled}) =>
                MusicMetadataScraper(
                  resolver: MusicMetadataResolver(
                    musicBrainz: _FakeMbProvider(),
                    acoustid: AcoustidProvider(apiKey: ''),
                  ),
                  covers: _FakeCoverProvider(),
                  vgmdb: VgmdbProvider(enabled: false),
                ),
        dlsite: MusicDlsiteScraper(
          database: () => db,
          clientFactory: (_) =>
              _FakeDlsiteClient(productBody: '[{"work_name":"Secret"}]'),
        ),
      );

      final MusicScrapeOutcome openOutcome = await service.scrapeTrack(
        'trk-open',
      );
      expect(openOutcome.matched, isTrue);
      final MusicAlbumRow? openAlbum = await db.getMusicAlbum('alb-open');
      expect(openAlbum?.coverPath, isNotNull);
      expect(
        File(rootRegistry.localPathOrEmpty(openAlbum!.coverPath!)).existsSync(),
        isTrue,
      );

      final MusicScrapeOutcome lockedOutcome = await service.scrapeTrack(
        'trk-locked',
      );
      expect(lockedOutcome.matched, isFalse);
      expect(await db.getMusicScrapeMeta('trk-locked'), isNull);
    },
  );

  test(
    'engine MusicVideoService, EngineMusicHostVideoMatcher & EngineMusicVideoAutoMatcher align and bind without Flutter',
    () async {
      final Directory albumDir = Directory(p.join(tempRoot.path, 'mv_album'))
        ..createSync(recursive: true);
      final File audioFile = File(p.join(albumDir.path, '01 Starlight.flac'))
        ..writeAsBytesSync(<int>[1, 2, 3]);
      final File mvFile = File(p.join(albumDir.path, 'Starlight MV.mp4'))
        ..writeAsBytesSync(<int>[4, 5, 6, 7]);
      await db.writeMusicScanBatch(
        musicScanBatchWriteOf(
          <MusicScannedTrack>[
            _scannedTrack(
              trackUid: 'trk-mv',
              path: audioFile.path,
              title: 'Starlight',
              artistCredit: 'Unit',
              albumUid: 'alb-mv',
              albumTitle: 'Single',
              durationMs: 180000,
              fileMtimeMs: 10,
              fileSize: 3,
            ),
          ],
          sourceId: null,
          now: 1000,
        ),
      );

      final _FakeDecoder decoder = _FakeDecoder();
      final ThemeSongDetector detector = ThemeSongDetector(
        database: db,
        decoder: decoder,
        engine: _FakeFingerprintEngine(),
        workDirectory: Directory(p.join(tempRoot.path, 'work')),
      );
      final MusicVideoService videoService = MusicVideoService(
        database: db,
        detector: detector,
      );

      int changeCount = 0;
      final EngineMusicVideoAutoMatcher autoMatcher =
          EngineMusicVideoAutoMatcher(
            database: () => db,
            enabled: () => true,
            service: (_) => videoService,
            collect:
                (Map<String, List<MusicReleaseVideoCandidate>> dirs) async =>
                    <String, MusicVideoNearbyFiles>{
                      for (final String dir in dirs.keys)
                        dir: collectMusicVideoFilesNear(dir),
                    },
            onChanged: () => changeCount++,
          );

      await autoMatcher.schedule();
      expect(autoMatcher.isRunning, isFalse);
      expect(autoMatcher.boundThisRun, 1);
      expect(changeCount, greaterThanOrEqualTo(2));

      final List<MusicVideoRow> bound = await db.listMusicVideos('trk-mv');
      expect(bound, hasLength(1));
      expect(bound.single.ref, mvFile.path);
      expect(bound.single.offsetMs, 1250);

      // EngineMusicHostVideoMatcher delegates to MusicVideoService cleanly.
      final EngineMusicHostVideoMatcher hostMatcher =
          EngineMusicHostVideoMatcher(() => videoService, online: () => false);
      expect(await hostMatcher.rematch('trk-mv'), 1);
    },
  );
}
