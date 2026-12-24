import 'dart:io';

import 'package:fushi_engine/media/video/library/release_file_roles.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/video/download/video_download_organizer.dart';
import 'package:fushi_engine/media/video/library/video_download_path_mapping.dart';
import 'package:path/path.dart' as p;

/// 本机侧根目录，按**当前平台**给。
///
/// [VideoDownloadPathMapping] 的本机侧走 `p.normalize(p.absolute(...))` + `p.join`
/// （平台上下文），远端侧才统一 `/`。原来这条用例把本机根硬编码成 `C:\Media\Downloads`：
/// Linux CI 上它不是绝对路径，`p.absolute` 会给它前置 CWD 变成
/// `/…/cwd/C:\Media\Downloads`，拼出来的结果与期望值必然不等——「本机 Windows 绿、
/// CI 必红」。本机路径按平台原生给才是这个类的真实用法，所以修的是用例的平台假设。
final String _localRoot = Platform.isWindows
    ? r'C:\Media\Downloads'
    : '/Media/Downloads';

void main() {
  group('非法字符替身：新任务全角，旧任务沿用 _（ZDYNkAP3Ln）', () {
    VideoOrganizationPlan planFor({required bool legacy}) =>
        const VideoDownloadOrganizer().plan(
          VideoOrganizationRequest(
            torrentId: 'hash',
            title: 'Re:Zero? <Ex>',
            year: 2016,
            kind: VideoOrganizationKind.episodic,
            sourceRoot: _localRoot,
            pathMapping: VideoDownloadPathMapping(
              remoteRoot: '/library',
              localRoot: _localRoot,
            ),
            legacyUnderscoreNames: legacy,
          ),
          const <TorrentFileEntry>[
            TorrentFileEntry(
              name: '[G] Re Zero - 03 [1080p].mkv',
              size: 9,
              progress: 1,
              index: 0,
            ),
          ],
        );

    test('默认全角替身；legacy 请求逐字节复现旧路径', () {
      expect(
        planFor(legacy: false).files.single.targetRelativePath,
        'Re：Zero？ ＜Ex＞ (2016)/Season 01/Re：Zero？ ＜Ex＞ (2016) - S01E03.mkv',
      );
      expect(
        planFor(legacy: true).files.single.targetRelativePath,
        'Re_Zero_ _Ex_ (2016)/Season 01/Re_Zero_ _Ex_ (2016) - S01E03.mkv',
      );
      expect(videoOrganizationDisplayRoot('A: B', null), 'A： B');
      expect(videoOrganizationDisplayRoot('A: B', 1, legacy: true), 'A_ B (1)');
      expect(
        () => videoOrganizationDisplayRoot('\u0001', null),
        throwsFormatException,
      );
    });

    test('沿用旧规则的判据：落过的意图优先，其次看哪种作品目录已存在', () {
      bool keeps({
        String title = 'Re:Zero',
        Iterable<String?> persisted = const <String?>[],
        bool legacyExists = false,
        bool currentExists = false,
      }) => videoOrganizationKeepsLegacyNames(
        title: title,
        year: 2016,
        persistedTargets: persisted,
        legacyRootExists: legacyExists,
        currentRootExists: currentExists,
      );

      // 崩溃重放：意图是旧规则算的 → 旧规则；新规则算的 → 新规则，与磁盘无关。
      expect(
        keeps(
          persisted: <String?>[
            null,
            'Re_Zero (2016)/Season 01/Re_Zero (2016) - S01E01.mkv',
          ],
        ),
        isTrue,
      );
      expect(
        keeps(
          persisted: <String?>['Re：Zero (2016)/Season 01/x.mkv'],
          legacyExists: true,
        ),
        isFalse,
      );
      // 没落过意图：旧作品目录在、新的不在 → 跟着已有的集走。
      expect(keeps(legacyExists: true), isTrue);
      expect(keeps(legacyExists: true, currentExists: true), isFalse);
      expect(keeps(), isFalse);
      // 标题里没有非法字符：两种规则同名，恒走新规则。
      expect(keeps(title: 'Plain', legacyExists: true), isFalse);
    });
  });

  test('remote/local path mapping is bidirectional and prefix-safe', () {
    final VideoDownloadPathMapping mapping = VideoDownloadPathMapping(
      remoteRoot: '/srv/downloads/',
      localRoot: _localRoot,
      localCaseSensitive: false,
    );

    expect(
      mapping.remoteToLocal('/srv/downloads/Show/E01.mkv'),
      p.normalize(p.joinAll(<String>[_localRoot, 'Show', 'E01.mkv'])),
    );
    // 大小写不敏感回程：把**根**整段转小写、目录段保持原样，两个平台都真的在考
    // `localCaseSensitive: false`（Windows 上仍是原来那条 `c:\media\downloads\…`）。
    expect(
      mapping.localToRemote(
        p.joinAll(<String>[_localRoot.toLowerCase(), 'Show', 'E01.mkv']),
      ),
      '/srv/downloads/Show/E01.mkv',
    );
    expect(mapping.remoteToLocal('/srv/downloads-other/E01.mkv'), isNull);
  });

  test('远端根是文件系统根 `/` 时回程不拼出 `//` 开头的 UNC 形路径', () {
    final VideoDownloadPathMapping mapping = VideoDownloadPathMapping(
      remoteRoot: '/',
      localRoot: _localRoot,
    );
    expect(mapping.remoteRoot, '/');
    expect(
      mapping.localToRemote(p.joinAll(<String>[_localRoot, 'Show', 'E01.mkv'])),
      '/Show/E01.mkv',
    );
    expect(mapping.localToRemote(_localRoot), '/');
  });

  test(
    'episodic organizer uses managed naming and backend-only mutation',
    () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'fushi-organizer-',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final _FakeBackend backend = _FakeBackend(<TorrentFileEntry>[
        // 种子内路径用 `/`：这是 qBittorrent `torrents/files` 真实返回的形态（与本机
        // 平台无关）。原来写成反斜杠，只有 Windows 的 `p.basename` 认得，Linux 上取
        // basename 会把整串当文件名——用例因此带上了不该有的平台依赖。
        const TorrentFileEntry(
          name: 'Original/Show.S02E03.mkv',
          size: 100,
          progress: 1,
          index: 4,
        ),
      ]);
      final List<VideoOrganizationFilePlan> committed =
          <VideoOrganizationFilePlan>[];

      final VideoOrganizationResult result =
          await const VideoDownloadOrganizer().organize(
            backend: backend,
            request: VideoOrganizationRequest(
              torrentId: 'hash',
              title: 'Show: Name',
              year: 2024,
              kind: VideoOrganizationKind.episodic,
              sourceRoot: root.path,
              pathMapping: VideoDownloadPathMapping(
                remoteRoot: '/library',
                localRoot: root.path,
              ),
            ),
            onFileCommitted: (VideoOrganizationFilePlan value) async {
              committed.add(value);
            },
          );

      expect(result.ok, isTrue, reason: result.error);
      // 非法字符换全角替身（与视频库「整理文件名」同一套，ZDYNkAP3Ln），
      // 不再是 `Show_ Name`。
      expect(
        result.files.single.targetRelativePath,
        'Show： Name (2024)/Season 02/Show： Name (2024) - S02E03.mkv',
      );
      expect(backend.operations, <String>[
        'rename:4:Show： Name (2024)/Season 02/Show： Name (2024) - S02E03.mkv',
        'move:/library',
      ]);
      expect(committed, hasLength(1));
    },
  );

  test(
    'movie organizer chooses the largest video and keeps extras distinct',
    () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'fushi-organizer-movie-',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
        VideoOrganizationRequest(
          torrentId: 'hash',
          title: 'Movie',
          year: 1999,
          kind: VideoOrganizationKind.movie,
          sourceRoot: root.path,
          pathMapping: VideoDownloadPathMapping(
            remoteRoot: '/library',
            localRoot: root.path,
          ),
        ),
        <TorrentFileEntry>[
          const TorrentFileEntry(
            name: 'feature.mkv',
            size: 200,
            progress: 1,
            index: 0,
          ),
          const TorrentFileEntry(
            name: 'trailer.mp4',
            size: 20,
            progress: 1,
            index: 1,
          ),
        ],
      );

      expect(
        plan.files.map(
          (VideoOrganizationFilePlan file) => file.targetRelativePath,
        ),
        <String>[
          'Movie (1999)/Movie (1999).mkv',
          'Movie (1999)/Extras/trailer.mp4',
        ],
      );
    },
  );

  test('movie organizer keeps sibling standalone movies out of Extras and '
      'mirrors their source names without lossy renaming (BUG-2007)', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'fushi-organizer-multimovie-',
    );
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
      VideoOrganizationRequest(
        torrentId: 'hash',
        title: 'Doraemon Movie 1',
        year: 2013,
        kind: VideoOrganizationKind.movie,
        sourceRoot: root.path,
        pathMapping: VideoDownloadPathMapping(
          remoteRoot: '/library',
          localRoot: root.path,
        ),
      ),
      <TorrentFileEntry>[
        const TorrentFileEntry(
          name: 'Movies/Doraemon 2013.mkv',
          size: 200,
          progress: 1,
          index: 0,
        ),
        // 前編/後編：文件名解析会把两者归约成同一个标题——目标路径绝不允许
        // 用有损解析结果命名，否则这里撞名、整条 job 硬失败（BUG-2007 重做：
        // 并列正片沿用 Extras 同款「镜像源结构」，唯一性由源路径保证）。
        const TorrentFileEntry(
          name: 'Movies/Gekijouban Aoi Zenpen (2011).mkv',
          size: 150,
          progress: 1,
          index: 1,
        ),
        const TorrentFileEntry(
          name: 'Movies/Gekijouban Aoi Kouhen (2011).mkv',
          size: 150,
          progress: 1,
          index: 2,
        ),
        // 特典目录照旧进 Extras，体量够大也不例外。
        const TorrentFileEntry(
          name: 'Movies/SPs/Bonus Feature.mkv',
          size: 150,
          progress: 1,
          index: 3,
        ),
        // 小文件（< 主片 1/4）照旧进 Extras。
        const TorrentFileEntry(
          name: 'Movies/CM Collection.mkv',
          size: 20,
          progress: 1,
          index: 4,
        ),
      ],
    );

    expect(
      plan.files.map(
        (VideoOrganizationFilePlan file) => file.targetRelativePath,
      ),
      <String>[
        'Doraemon Movie 1 (2013)/Doraemon Movie 1 (2013).mkv',
        'Doraemon Movie 1 (2013)/Gekijouban Aoi Zenpen (2011).mkv',
        'Doraemon Movie 1 (2013)/Gekijouban Aoi Kouhen (2011).mkv',
        'Doraemon Movie 1 (2013)/Extras/SPs/Bonus Feature.mkv',
        'Doraemon Movie 1 (2013)/Extras/CM Collection.mkv',
      ],
    );
  });

  test(
    'a numbered movie pack (Movie 01…NN) keeps every film as a standalone '
    'movie instead of filing all but the largest under Extras (BUG-2965)',
    () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'fushi-organizer-moviepack-',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
        VideoOrganizationRequest(
          torrentId: 'hash',
          title: 'Doraemon Movies',
          kind: VideoOrganizationKind.movie,
          sourceRoot: root.path,
          pathMapping: VideoDownloadPathMapping(
            remoteRoot: '/library',
            localRoot: root.path,
          ),
        ),
        <TorrentFileEntry>[
          const TorrentFileEntry(
            name: 'Pack/[Fabre-RAW] Doraemon Movie 01 (1980) [1080p].mkv',
            size: 200,
            progress: 1,
            index: 0,
          ),
          const TorrentFileEntry(
            name: 'Pack/[Fabre-RAW] Doraemon Movie 02 (1981) [1080p].mkv',
            size: 190,
            progress: 1,
            index: 1,
          ),
          const TorrentFileEntry(
            name: 'Pack/[Fabre-RAW] Doraemon Movie 25 (2004) [1080p].mkv',
            size: 180,
            progress: 1,
            index: 2,
          ),
          // 不带电影提示的带号小片照旧进 Extras（`Bonus - 01` 不是并列正片）。
          const TorrentFileEntry(
            name: 'Pack/Bonus - 01.mkv',
            size: 120,
            progress: 1,
            index: 3,
          ),
        ],
      );

      final List<String> targets = plan.files
          .map((VideoOrganizationFilePlan file) => file.targetRelativePath)
          .toList();
      expect(targets.where((String t) => t.contains('/Extras/')), <String>[
        'Doraemon Movies/Extras/Bonus - 01.mkv',
      ]);
      expect(
        targets,
        containsAll(<String>[
          'Doraemon Movies/[Fabre-RAW] Doraemon Movie 02 (1981) [1080p].mkv',
          'Doraemon Movies/[Fabre-RAW] Doraemon Movie 25 (2004) [1080p].mkv',
        ]),
      );
    },
  );

  group('multi-movie pack picks the feature matching the job title, not the '
      'largest (BUG-4195)', () {
    // 真实种子 [Airota&VCB-Studio] BOCCHI THE ROCK! Re：／Re：Re：：Re： 比 Re：Re：
    // 大，旧口径把 Re： 改名成任务标题「Re:Re:」，库里出现两部 Re:Re:。
    const String root =
        '[Airota&VCB-Studio] BOCCHI THE ROCK! Re：／Re：Re： '
        '[Ma10p_1080p]';
    const String reName =
        '$root/[Airota&VCB-Studio] BOCCHI THE ROCK! Re： '
        '[Ma10p_1080p][x265_flac].mkv';
    const String rereName =
        '$root/[Airota&VCB-Studio] BOCCHI THE ROCK! Re：Re： '
        '[Ma10p_1080p][x265_flac].mkv';
    const List<TorrentFileEntry> files = <TorrentFileEntry>[
      TorrentFileEntry(name: reName, size: 4421550371, progress: 1, index: 3),
      TorrentFileEntry(name: rereName, size: 3465579099, progress: 1, index: 7),
    ];

    Future<List<String>> targetsFor(String title) async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi-organizer-bocchi-',
      );
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
        VideoOrganizationRequest(
          torrentId: 'hash',
          title: title,
          year: 2024,
          kind: VideoOrganizationKind.movie,
          sourceRoot: dir.path,
          pathMapping: VideoDownloadPathMapping(
            remoteRoot: '/library',
            localRoot: dir.path,
          ),
        ),
        files,
      );
      return plan.files
          .map((VideoOrganizationFilePlan file) => file.targetRelativePath)
          .toList();
    }

    test('job Re:Re: renames the smaller Re：Re： file, mirrors Re：', () async {
      expect(await targetsFor('ぼっち・ざ・ろっく！ Re:Re:'), <String>[
        'ぼっち・ざ・ろっく！ Re：Re： (2024)/'
            '[Airota&VCB-Studio] BOCCHI THE ROCK! Re： [Ma10p_1080p][x265_flac].mkv',
        'ぼっち・ざ・ろっく！ Re：Re： (2024)/ぼっち・ざ・ろっく！ Re：Re： (2024).mkv',
      ]);
    });

    test('job Re: renames the Re： file, mirrors Re：Re：', () async {
      expect(await targetsFor('ぼっち・ざ・ろっく！ Re:'), <String>[
        'ぼっち・ざ・ろっく！ Re： (2024)/ぼっち・ざ・ろっく！ Re： (2024).mkv',
        'ぼっち・ざ・ろっく！ Re： (2024)/'
            '[Airota&VCB-Studio] BOCCHI THE ROCK! Re：Re： [Ma10p_1080p][x265_flac].mkv',
      ]);
    });

    test('title that matches no feature tail falls back to the largest', () {
      expect(
        mainMovieFeatureIndex(
          title: '孤独摇滚 总集篇',
          featurePaths: <String>[reName, rereName],
          sizes: <int>[4421550371, 3465579099],
        ),
        0,
      );
      expect(
        mainMovieFeatureIndex(
          title: 'Doraemon Movies',
          featurePaths: <String>[
            'Pack/[Fabre-RAW] Doraemon Movie 01 (1980) [1080p].mkv',
            'Pack/[Fabre-RAW] Doraemon Movie 02 (1981) [1080p].mkv',
          ],
          sizes: <int>[190, 200],
        ),
        1,
      );
    });

    test('numbered sequel title picks its own file', () {
      expect(
        mainMovieFeatureIndex(
          title: 'Doraemon Movie 2',
          featurePaths: <String>[
            'Pack/[Fabre-RAW] Doraemon Movie 1 (1980) [1080p].mkv',
            'Pack/[Fabre-RAW] Doraemon Movie 2 (1981) [1080p].mkv',
          ],
          sizes: <int>[200, 190],
        ),
        1,
      );
    });
  });

  group('movie identity holding a multi-episode pack (BUG-2760)', () {
    VideoOrganizationRequest movieRequest(String root) =>
        VideoOrganizationRequest(
          torrentId: 'hash',
          title: 'スーパーの裏でヤニ吸うふたり',
          year: 2026,
          kind: VideoOrganizationKind.movie,
          sourceRoot: root,
          pathMapping: VideoDownloadPathMapping(
            remoteRoot: '/library',
            localRoot: root,
          ),
        );

    // 用户生产库原样：TMDB 电影身份 + [Karin] 12 集 ABEMA 先行合集包。
    List<TorrentFileEntry> karinPack() => <TorrentFileEntry>[
      for (int episode = 1; episode <= 12; episode++)
        TorrentFileEntry(
          name:
              '[Karin] Yanisuu - ${episode.toString().padLeft(2, '0')} '
              '[ABEMA Early Release][WEB-DL 1080p AVC-8bit AAC] '
              '[${(0xA0B0C000 + episode).toRadixString(16).toUpperCase()}].mkv',
          // 第 7 集最大：修前它会被抬成「电影正片」，其余 11 集进 Extras。
          size: episode == 7 ? 900 : 700 + episode,
          progress: 1,
          index: episode - 1,
        ),
    ];

    test('is organized as Season 01 episodes with no Extras', () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'fushi-organizer-moviepack-',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      const String show = 'スーパーの裏でヤニ吸うふたり (2026)';

      final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
        movieRequest(root.path),
        karinPack(),
      );

      expect(plan.kind, VideoOrganizationKind.episodic);
      expect(
        plan.files.map(
          (VideoOrganizationFilePlan file) => file.targetRelativePath,
        ),
        <String>[
          for (int episode = 1; episode <= 12; episode++)
            '$show/Season 01/$show - '
                'S01E${episode.toString().padLeft(2, '0')}.mkv',
        ],
      );
      expect(
        plan.files.map((VideoOrganizationFilePlan file) => file.episodeNumber),
        <int>[for (int episode = 1; episode <= 12; episode++) episode],
      );
      expect(
        plan.files.map((VideoOrganizationFilePlan file) => file.seasonNumber),
        everyElement(1),
      );
    });

    test('a genuine movie with NCOP / PV extras keeps the movie layout', () {
      final VideoOrganizationPlan plan = const VideoDownloadOrganizer()
          .plan(movieRequest(_localRoot), <TorrentFileEntry>[
            const TorrentFileEntry(
              name: 'Release/Some Film (2024) [BD 1080p].mkv',
              size: 1000,
              progress: 1,
              index: 0,
            ),
            const TorrentFileEntry(
              name: 'Release/Some Film NCOP.mkv',
              size: 50,
              progress: 1,
              index: 1,
            ),
            const TorrentFileEntry(
              name: 'Release/Some Film PV01.mkv',
              size: 40,
              progress: 1,
              index: 2,
            ),
            const TorrentFileEntry(
              name: 'Release/Some Film PV02.mkv',
              size: 40,
              progress: 1,
              index: 3,
            ),
          ]);

      const String film = 'スーパーの裏でヤニ吸うふたり (2026)';
      expect(plan.kind, VideoOrganizationKind.movie);
      expect(
        plan.files.map(
          (VideoOrganizationFilePlan file) => file.targetRelativePath,
        ),
        <String>[
          '$film/$film.mkv',
          '$film/Extras/Some Film NCOP.mkv',
          '$film/Extras/Some Film PV01.mkv',
          '$film/Extras/Some Film PV02.mkv',
        ],
      );
    });

    test('an unnumbered main feature beside numbered bonus clips stays a '
        'movie', () {
      final VideoOrganizationPlan plan = const VideoDownloadOrganizer()
          .plan(movieRequest(_localRoot), <TorrentFileEntry>[
            const TorrentFileEntry(
              name: 'Some Film (2024).mkv',
              size: 1000,
              progress: 1,
              index: 0,
            ),
            const TorrentFileEntry(
              name: 'Bonus Clip - 01.mkv',
              size: 30,
              progress: 1,
              index: 1,
            ),
            const TorrentFileEntry(
              name: 'Bonus Clip - 02.mkv',
              size: 30,
              progress: 1,
              index: 2,
            ),
          ]);

      expect(plan.kind, VideoOrganizationKind.movie);
      expect(
        plan.files.first.targetRelativePath,
        'スーパーの裏でヤニ吸うふたり (2026)/スーパーの裏でヤニ吸うふたり (2026).mkv',
      );
      expect(
        plan.files
            .skip(1)
            .map((VideoOrganizationFilePlan file) => file.targetRelativePath),
        everyElement(contains('/Extras/')),
      );
    });

    test('looksLikeEpisodicPack is conservative', () {
      expect(
        looksLikeEpisodicPack(
          karinPack()
              .map((TorrentFileEntry file) => file.name)
              .toList(growable: false),
        ),
        isTrue,
      );
      // 一集的两个版本不构成合集。
      expect(
        looksLikeEpisodicPack(<String>[
          'Show - 01 [v1].mkv',
          'Show - 01 [v2].mkv',
        ]),
        isFalse,
      );
      // 单文件、没有集号的真电影。
      expect(looksLikeEpisodicPack(<String>['Some Film (2024).mkv']), isFalse);
      // 剧场版合集是多部电影，不是分集。
      expect(
        looksLikeEpisodicPack(<String>[
          '[Group] Detective Conan Movie 01 [1080p].mkv',
          '[Group] Detective Conan Movie 02 [1080p].mkv',
          '[Group] Detective Conan Movie 03 [1080p].mkv',
        ]),
        isFalse,
      );
      // 特典目录里的编号文件不算分集。
      expect(
        looksLikeEpisodicPack(<String>[
          'Film/Some Film (2024).mkv',
          'Film/SPs/Making - 01.mkv',
          'Film/SPs/Making - 02.mkv',
        ]),
        isFalse,
      );
      // 非视频文件不参与。
      expect(
        looksLikeEpisodicPack(<String>[
          'Show - 01.mkv',
          'Show - 02.mkv',
          'Show - 01.ass',
          'cover.jpg',
        ]),
        isTrue,
      );
    });
  });

  test('episodic organizer routes unnumbered specials to Extras (BUG-1785)', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'fushi-organizer-extras-',
    );
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    const String releaseRoot = '[VCB-Studio] Hibike! Euphonium 2 [Ma10p_1080p]';
    final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
      VideoOrganizationRequest(
        torrentId: 'hash',
        title: '響け！ユーフォニアム 2',
        year: 2016,
        kind: VideoOrganizationKind.episodic,
        defaultSeasonNumber: 2,
        sourceRoot: root.path,
        pathMapping: VideoDownloadPathMapping(
          remoteRoot: '/library',
          localRoot: root.path,
        ),
      ),
      <TorrentFileEntry>[
        const TorrentFileEntry(
          name:
              '$releaseRoot/'
              '[VCB-Studio] Hibike! Euphonium 2 [01][Ma10p_1080p][x265_flac].mkv',
          size: 900,
          progress: 1,
          index: 0,
        ),
        // 内置引擎在 Windows 上报反斜杠路径（用户原始报错原样）。
        const TorrentFileEntry(
          name:
              '$releaseRoot\\Previews\\'
              '[VCB-Studio] Hibike! Euphonium 2 [WEB Preview02][Ma10p_1080p][x265_flac].mkv',
          size: 30,
          progress: 1,
          index: 1,
        ),
        const TorrentFileEntry(
          name:
              '$releaseRoot/SPs/'
              '[VCB-Studio] Hibike! Euphonium 2 [NCOP][Ma10p_1080p][x265_flac].mkv',
          size: 40,
          progress: 1,
          index: 2,
        ),
      ],
    );

    final Map<int, VideoOrganizationFilePlan> byIndex =
        <int, VideoOrganizationFilePlan>{
          for (final VideoOrganizationFilePlan file in plan.files)
            file.backendFileIndex: file,
        };
    expect(
      byIndex[0]!.targetRelativePath,
      '響け！ユーフォニアム 2 (2016)/Season 02/'
      '響け！ユーフォニアム 2 (2016) - S02E01.mkv',
    );
    expect(byIndex[0]!.episodeNumber, 1);
    expect(
      byIndex[1]!.targetRelativePath,
      '響け！ユーフォニアム 2 (2016)/Extras/Previews/'
      '[VCB-Studio] Hibike! Euphonium 2 [WEB Preview02][Ma10p_1080p][x265_flac].mkv',
    );
    expect(byIndex[1]!.episodeNumber, isNull);
    expect(
      byIndex[2]!.targetRelativePath,
      '響け！ユーフォニアム 2 (2016)/Extras/SPs/'
      '[VCB-Studio] Hibike! Euphonium 2 [NCOP][Ma10p_1080p][x265_flac].mkv',
    );
  });

  test('numbered specials in an EXTRA directory never claim episode targets '
      '(BUG-1865)', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'fushi-organizer-numbered-extras-',
    );
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    // 用户原始种子（Moozzi2 Hibike! Euphonium S3 - TV + SP）的真实文件名：
    // EXTRA 里有 6 个以 `- 05` 结尾的特典，硬按文件名解集号时它们与真正的第 5
    // 集抢同一个 `Season 03/… - S03E05.mkv`，整批整理直接失败。
    const String releaseRoot =
        '[Moozzi2] Hibike! Euphonium S3 [ x265-10Bit Ver. ] - TV + SP';
    const String suffix = '(BD 1920x1080 x265-10Bit Flac).mkv';
    final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
      VideoOrganizationRequest(
        torrentId: 'hash',
        title: '響け！ユーフォニアム３',
        year: 2024,
        kind: VideoOrganizationKind.episodic,
        defaultSeasonNumber: 3,
        sourceRoot: root.path,
        pathMapping: VideoDownloadPathMapping(
          remoteRoot: '/library',
          localRoot: root.path,
        ),
      ),
      <TorrentFileEntry>[
        const TorrentFileEntry(
          name:
              '$releaseRoot/EXTRA/[Moozzi2] Hibike! Euphonium S3 '
              '[SP05] Making Video Collection - 05 $suffix',
          size: 30,
          progress: 1,
          index: 11,
        ),
        const TorrentFileEntry(
          name:
              '$releaseRoot/EXTRA/[Moozzi2] Hibike! Euphonium S3 '
              '[SP08] Extra Episode - 05 $suffix',
          size: 31,
          progress: 1,
          index: 16,
        ),
        const TorrentFileEntry(
          name:
              '$releaseRoot/EXTRA/[Moozzi2] Hibike! Euphonium S3 '
              '[SP00] Menu - 05 [ Ver.01 ] $suffix',
          size: 32,
          progress: 1,
          index: 26,
        ),
        const TorrentFileEntry(
          name:
              '$releaseRoot/EXTRA/[Moozzi2] Hibike! Euphonium S3 '
              '[SP01] NCOP $suffix',
          size: 33,
          progress: 1,
          index: 13,
        ),
        const TorrentFileEntry(
          name:
              '$releaseRoot/[Moozzi2] Hibike! Euphonium S3 - 05 '
              '(BD 1920x1080 x265-10Bit FLACx3).mkv',
          size: 900,
          progress: 1,
          index: 64,
        ),
      ],
    );

    final Map<int, VideoOrganizationFilePlan> byIndex =
        <int, VideoOrganizationFilePlan>{
          for (final VideoOrganizationFilePlan file in plan.files)
            file.backendFileIndex: file,
        };
    // 唯一的正片拿到 Season 目标，且拿到的是它自己的集号。
    expect(
      byIndex[64]!.targetRelativePath,
      '響け！ユーフォニアム３ (2024)/Season 03/'
      '響け！ユーフォニアム３ (2024) - S03E05.mkv',
    );
    expect(byIndex[64]!.episodeNumber, 5);
    // 特典一律镜像进 Extras/EXTRA/，且**不带集号**——带了就意味着它还在参与
    // 集号命名空间，撞号只是迟早的事。
    for (final int index in <int>[11, 16, 26, 13]) {
      expect(
        byIndex[index]!.targetRelativePath,
        startsWith('響け！ユーフォニアム３ (2024)/Extras/EXTRA/'),
        reason: 'index $index 应进 Extras',
      );
      expect(byIndex[index]!.episodeNumber, isNull, reason: 'index $index');
    }
    // Season 目录下有且只有正片一个文件。
    expect(
      plan.files
          .where(
            (VideoOrganizationFilePlan file) =>
                file.targetRelativePath.contains('/Season '),
          )
          .map((VideoOrganizationFilePlan file) => file.backendFileIndex),
      <int>[64],
    );
  });

  test(
    'flat numbered NCED stays in Extras instead of colliding (BUG-1969)',
    () {
      // 用户截图的真实形状：正片与 NCED 平铺在种子根目录，两者文件名都含 `- 24`。
      // 只看目录的 BUG-1865 修复拦不住它；若先解析集号，两者都会抢 S01E24。
      const String suffix = '(BD 1920x1080 x265 10bit FLAC).mkv';
      final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
        VideoOrganizationRequest(
          torrentId: 'hash',
          title: '薬屋のひとりごと 第3期',
          year: 2026,
          kind: VideoOrganizationKind.episodic,
          sourceRoot: _localRoot,
          pathMapping: VideoDownloadPathMapping(
            remoteRoot: '/library',
            localRoot: _localRoot,
          ),
        ),
        <TorrentFileEntry>[
          const TorrentFileEntry(
            name: '[Shiniori-Raws] Kusuriya no Hitorigoto - 24 END $suffix',
            size: 900,
            progress: 1,
            index: 0,
          ),
          const TorrentFileEntry(
            name:
                '[Shiniori-Raws] Kusuriya no Hitorigoto - 24 NCED Version '
                '$suffix',
            size: 40,
            progress: 1,
            index: 1,
          ),
        ],
      );

      expect(
        plan.files.first.targetRelativePath,
        '薬屋のひとりごと 第3期 (2026)/Season 01/'
        '薬屋のひとりごと 第3期 (2026) - S01E24.mkv',
      );
      expect(plan.files.first.episodeNumber, 24);
      expect(
        plan.files.last.targetRelativePath,
        '薬屋のひとりごと 第3期 (2026)/Extras/'
        '[Shiniori-Raws] Kusuriya no Hitorigoto - 24 NCED Version $suffix',
      );
      expect(plan.files.last.episodeNumber, isNull);
    },
  );

  test('numbered specials in SPs/Previews directories stay out of Season '
      '(BUG-1865)', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'fushi-organizer-vcb-extras-',
    );
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    // 第二个真实种子（VCB-Studio Hibike! Euphonium 2）：编号写在方括号里
    // （`[SP05]` `[Menu05]` `[WEB Preview05]`）。
    //
    // 注意这三种**方括号编号** `parseVideoFilename` 其实解不出集号（实测
    // `[SP05]` → `episode=null`），BUG-1785 之后它们本来就进 Extras——只拿它们
    // 当语料的话，去掉目录判定这条用例照样绿，那就不是负向对照而只是形状文档。
    // 所以额外放一个**解得出集号**的特典（`… - 05`，与正片 `[05]` 同解 5）：去掉
    // 目录判定时它会和正片抢同一个 `S02E05`，用例必红。
    const String releaseRoot = '[VCB-Studio] Hibike! Euphonium 2 [Ma10p_1080p]';
    final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
      VideoOrganizationRequest(
        torrentId: 'hash',
        title: '響け！ユーフォニアム 2',
        year: 2016,
        kind: VideoOrganizationKind.episodic,
        defaultSeasonNumber: 2,
        sourceRoot: root.path,
        pathMapping: VideoDownloadPathMapping(
          remoteRoot: '/library',
          localRoot: root.path,
        ),
      ),
      <TorrentFileEntry>[
        const TorrentFileEntry(
          name:
              '$releaseRoot/'
              '[VCB-Studio] Hibike! Euphonium 2 [05][Ma10p_1080p][x265_flac_2aac].mkv',
          size: 900,
          progress: 1,
          index: 0,
        ),
        const TorrentFileEntry(
          name:
              '$releaseRoot\\SPs\\'
              '[VCB-Studio] Hibike! Euphonium 2 [SP05][Ma10p_1080p][x265_flac].mkv',
          size: 40,
          progress: 1,
          index: 1,
        ),
        const TorrentFileEntry(
          name:
              '$releaseRoot/SPs/'
              '[VCB-Studio] Hibike! Euphonium 2 [Menu05][Ma10p_1080p][x265_flac].mkv',
          size: 41,
          progress: 1,
          index: 2,
        ),
        const TorrentFileEntry(
          name:
              '$releaseRoot/Previews/'
              '[VCB-Studio] Hibike! Euphonium 2 [WEB Preview05][Ma10p_1080p][x265_flac].mkv',
          size: 42,
          progress: 1,
          index: 3,
        ),
        // 负向对照的承重件：这条**解得出** `episode=5`（`- 05`），只有目录判定
        // 拦得住它。
        const TorrentFileEntry(
          name:
              '$releaseRoot/SPs/'
              '[VCB-Studio] Hibike! Euphonium 2 [SP] Bonus Interview - 05 '
              '[Ma10p_1080p][x265_flac].mkv',
          size: 43,
          progress: 1,
          index: 4,
        ),
      ],
    );

    final Map<int, VideoOrganizationFilePlan> byIndex =
        <int, VideoOrganizationFilePlan>{
          for (final VideoOrganizationFilePlan file in plan.files)
            file.backendFileIndex: file,
        };
    expect(
      byIndex[0]!.targetRelativePath,
      '響け！ユーフォニアム 2 (2016)/Season 02/'
      '響け！ユーフォニアム 2 (2016) - S02E05.mkv',
    );
    expect(
      byIndex[1]!.targetRelativePath,
      startsWith('響け！ユーフォニアム 2 (2016)/Extras/SPs/'),
    );
    expect(
      byIndex[2]!.targetRelativePath,
      startsWith('響け！ユーフォニアム 2 (2016)/Extras/SPs/'),
    );
    expect(
      byIndex[3]!.targetRelativePath,
      startsWith('響け！ユーフォニアム 2 (2016)/Extras/Previews/'),
    );
    expect(
      byIndex[4]!.targetRelativePath,
      startsWith('響け！ユーフォニアム 2 (2016)/Extras/SPs/'),
    );
    expect(byIndex[4]!.episodeNumber, isNull);
    // Season 目录下有且只有正片一个文件。
    expect(
      plan.files
          .where(
            (VideoOrganizationFilePlan file) =>
                file.targetRelativePath.contains('/Season '),
          )
          .map((VideoOrganizationFilePlan file) => file.backendFileIndex),
      <int>[0],
    );
  });

  group('a tv request holding a single standalone feature (9Fpg5zXriP)', () {
    VideoOrganizationRequest tvRequest() => VideoOrganizationRequest(
      torrentId: 'hash',
      title: 'Hibike! Euphonium',
      year: 2015,
      kind: VideoOrganizationKind.episodic,
      sourceRoot: _localRoot,
      pathMapping: VideoDownloadPathMapping(
        remoteRoot: '/library',
        localRoot: _localRoot,
      ),
    );

    test('is reorganized as a movie named after the file, not the series', () {
      // 用户原样：TV 版身份（tv · 2015）配上单文件剧场版。修前两趟都认不出集号，
      // 抛 `unable to determine episode number`，下到 100% 的任务卡在整理。
      final VideoOrganizationPlan plan = const VideoDownloadOrganizer()
          .plan(tvRequest(), <TorrentFileEntry>[
            const TorrentFileEntry(
              name:
                  '[FFF-Kantai] Hibike! Euphonium - Chikai no Finale '
                  '[BD][1080p-FLAC].mkv',
              size: 8000,
              progress: 1,
              index: 0,
            ),
          ]);

      expect(plan.kind, VideoOrganizationKind.movie);
      expect(
        plan.standaloneFeatureTitle,
        'Hibike! Euphonium - Chikai no Finale',
      );
      // 不进 TV 版的 `Hibike! Euphonium (2015)/`，也不编 S00E01。
      expect(
        plan.files.single.targetRelativePath,
        'Hibike! Euphonium - Chikai no Finale/'
        'Hibike! Euphonium - Chikai no Finale.mkv',
      );
      expect(plan.files.single.seasonNumber, isNull);
      expect(plan.files.single.episodeNumber, isNull);
    });

    test('replaying with the reclassified movie request yields the same '
        'targets', () {
      // 管线先把任务改成电影（标题 = standaloneFeatureTitle、无年份）再整理；
      // 崩溃重放时以那份电影请求重算，必须落到同一批路径。
      final List<TorrentFileEntry> files = <TorrentFileEntry>[
        const TorrentFileEntry(
          name: 'Release/[Grp] Liz to Aoi Tori [BD 1080p].mkv',
          size: 9000,
          progress: 1,
          index: 0,
        ),
        const TorrentFileEntry(
          name: 'Release/SPs/[Grp] Liz to Aoi Tori Menu.mkv',
          size: 30,
          progress: 1,
          index: 1,
        ),
      ];
      final VideoOrganizationPlan first = const VideoDownloadOrganizer().plan(
        tvRequest(),
        files,
      );
      final VideoOrganizationPlan replay = const VideoDownloadOrganizer().plan(
        VideoOrganizationRequest(
          torrentId: 'hash',
          title: first.standaloneFeatureTitle!,
          kind: VideoOrganizationKind.movie,
          sourceRoot: _localRoot,
          pathMapping: VideoDownloadPathMapping(
            remoteRoot: '/library',
            localRoot: _localRoot,
          ),
        ),
        files,
      );

      expect(first.kind, VideoOrganizationKind.movie);
      expect(
        first.files.map((VideoOrganizationFilePlan f) => f.targetRelativePath),
        <String>[
          'Liz to Aoi Tori/Liz to Aoi Tori.mkv',
          'Liz to Aoi Tori/Extras/SPs/[Grp] Liz to Aoi Tori Menu.mkv',
        ],
      );
      expect(
        replay.files.map((VideoOrganizationFilePlan f) => f.finalLocalPath),
        first.files.map((VideoOrganizationFilePlan f) => f.finalLocalPath),
      );
      expect(replay.standaloneFeatureTitle, isNull);
    });

    test('a torrent of only explicit extras still fails explicitly', () {
      expect(
        () =>
            const VideoDownloadOrganizer().plan(tvRequest(), <TorrentFileEntry>[
              const TorrentFileEntry(
                name: 'Show NCOP.mkv',
                size: 100,
                progress: 1,
                index: 0,
              ),
            ]),
        throwsA(
          isA<FormatException>().having(
            (FormatException error) => error.message,
            'message',
            contains('unable to determine episode number'),
          ),
        ),
      );
    });

    test('an extra larger than the only feature still fails explicitly', () {
      // 改判后电影整理按体量抬正片：特典比唯一正片还大时两边会指向不同文件，
      // 重放排出另一套路径——宁可显式失败。
      expect(
        () =>
            const VideoDownloadOrganizer().plan(tvRequest(), <TorrentFileEntry>[
              const TorrentFileEntry(
                name: 'Pack/Feature.mkv',
                size: 100,
                progress: 1,
                index: 0,
              ),
              const TorrentFileEntry(
                name: 'Pack/Extras/Making of.mkv',
                size: 200,
                progress: 1,
                index: 1,
              ),
            ]),
        throwsA(isA<FormatException>()),
      );
    });

    test('standaloneFeatureTitleOf strips release tags but keeps the subtitle '
        'after the dash', () {
      expect(
        standaloneFeatureTitleOf(
          'Root/[FFF-Kantai] Hibike! Euphonium - Chikai no Finale '
          '[BD][1080p-FLAC].mkv',
        ),
        'Hibike! Euphonium - Chikai no Finale',
      );
      expect(standaloneFeatureTitleOf('【字幕组】劇場版 響け！ 【1080P】.mp4'), '劇場版 響け！');
      // 整个名字都在括号里：退回原文件名，不出空标题。
      expect(standaloneFeatureTitleOf('[Only Tags].mkv'), '[Only Tags]');
    });
  });

  test('a specials-only torrent falls back to filename parsing instead of '
      'failing (BUG-1865)', () {
    // 纯特典种子（用户单独下的 SP 盘）：所有视频都在 `SPs/` 下，先分类会一集都
    // 认不出。这时必须退回旧口径按文件名解集号，而不是抛
    // `unable to determine episode number` 把任务打进 needsAttention——那是把一
    // 个修复前能正常整理的种子弄坏。
    final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
      VideoOrganizationRequest(
        torrentId: 'hash',
        title: 'Show',
        kind: VideoOrganizationKind.episodic,
        sourceRoot: _localRoot,
        pathMapping: VideoDownloadPathMapping(
          remoteRoot: '/library',
          localRoot: _localRoot,
        ),
      ),
      <TorrentFileEntry>[
        const TorrentFileEntry(
          name: 'Show SP Disc/SPs/Show - 01.mkv',
          size: 10,
          progress: 1,
          index: 0,
        ),
        const TorrentFileEntry(
          name: 'Show SP Disc/SPs/Show - 02.mkv',
          size: 11,
          progress: 1,
          index: 1,
        ),
      ],
    );

    expect(
      plan.files.map((VideoOrganizationFilePlan f) => f.targetRelativePath),
      <String>[
        'Show/Season 01/Show - S01E01.mkv',
        'Show/Season 01/Show - S01E02.mkv',
      ],
    );
    expect(plan.files.first.episodeNumber, 1);
    expect(plan.files.last.episodeNumber, 2);
  });

  test('a CJK-named extras directory is classified like EXTRA (BUG-1865)', () {
    // `特典映像` / `映像特典` / `メニュー` 是日语/华语发布组最常见的特典目录名。
    // 归一化一旦把非 ASCII 删光，这些目录名恒归一成空串、词表结构上不可能命中，
    // 用户看到的仍然是与正片一模一样的撞号。`【】` 这类标点则必须继续被去掉。
    final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
      VideoOrganizationRequest(
        torrentId: 'hash',
        title: 'Show',
        kind: VideoOrganizationKind.episodic,
        sourceRoot: _localRoot,
        pathMapping: VideoDownloadPathMapping(
          remoteRoot: '/library',
          localRoot: _localRoot,
        ),
      ),
      <TorrentFileEntry>[
        const TorrentFileEntry(
          name: 'Show/Show - 05.mkv',
          size: 100,
          progress: 1,
          index: 0,
        ),
        const TorrentFileEntry(
          name: 'Show/【特典映像】/Show - 05.mkv',
          size: 10,
          progress: 1,
          index: 1,
        ),
        const TorrentFileEntry(
          name: 'Show/メニュー/Show - 05.mkv',
          size: 11,
          progress: 1,
          index: 2,
        ),
      ],
    );

    expect(
      plan.files.first.targetRelativePath,
      'Show/Season 01/Show - S01E05.mkv',
    );
    expect(
      plan.files[1].targetRelativePath,
      'Show/Extras/【特典映像】/Show - 05.mkv',
    );
    expect(plan.files[1].episodeNumber, isNull);
    expect(
      plan.files.last.targetRelativePath,
      'Show/Extras/メニュー/Show - 05.mkv',
    );
    expect(plan.files.last.episodeNumber, isNull);
  });

  test('a Season subdirectory is not mistaken for an extras directory', () {
    // 特典判定只认词表里的目录名。`Season 1/` 这类真·正片目录不在表里，必须
    // 继续走集号解析——否则整季种子会被整批扫进 Extras，比撞号还糟。
    final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
      VideoOrganizationRequest(
        torrentId: 'hash',
        title: 'Show',
        kind: VideoOrganizationKind.episodic,
        sourceRoot: _localRoot,
        pathMapping: VideoDownloadPathMapping(
          remoteRoot: '/library',
          localRoot: _localRoot,
        ),
      ),
      <TorrentFileEntry>[
        const TorrentFileEntry(
          name: 'Show Complete/Season 1/Show - 01.mkv',
          size: 100,
          progress: 1,
          index: 0,
        ),
        const TorrentFileEntry(
          name: 'Show Complete/Extras/Show NCOP.mkv',
          size: 10,
          progress: 1,
          index: 1,
        ),
      ],
    );

    expect(
      plan.files.first.targetRelativePath,
      'Show/Season 01/Show - S01E01.mkv',
    );
    expect(plan.files.first.episodeNumber, 1);
    expect(
      plan.files.last.targetRelativePath,
      'Show/Extras/Extras/Show NCOP.mkv',
    );
  });

  test('a genuine duplicate still fails, and names both source files', () {
    // 撞号检查保留给**真**冲突（同一集两个文件）。修 BUG-1865 是把假冲突消掉，
    // 不是把冲突检查拆掉；消息必须点名两个源文件，否则用户无从判断删哪个。
    expect(
      () => const VideoDownloadOrganizer().plan(
        VideoOrganizationRequest(
          torrentId: 'hash',
          title: 'Show',
          kind: VideoOrganizationKind.episodic,
          sourceRoot: _localRoot,
          pathMapping: VideoDownloadPathMapping(
            remoteRoot: '/library',
            localRoot: _localRoot,
          ),
        ),
        <TorrentFileEntry>[
          const TorrentFileEntry(
            name: 'Show/Show - 01 [v1].mkv',
            size: 100,
            progress: 1,
            index: 0,
          ),
          const TorrentFileEntry(
            name: 'Show/Show - 01 [v2].mkv',
            size: 110,
            progress: 1,
            index: 1,
          ),
        ],
      ),
      throwsA(
        isA<FormatException>().having(
          (FormatException error) => error.message,
          'message',
          allOf(
            contains('organization target collision'),
            contains('Show - 01 [v1].mkv'),
            contains('Show - 01 [v2].mkv'),
          ),
        ),
      ),
    );
  });

  group('multi-directory packs (kg41f2PGdC)', () {
    VideoOrganizationRequest request({int defaultSeason = 1}) =>
        VideoOrganizationRequest(
          torrentId: 'hash',
          title: '向山进发',
          year: 2013,
          kind: VideoOrganizationKind.episodic,
          defaultSeasonNumber: defaultSeason,
          sourceRoot: _localRoot,
          pathMapping: VideoDownloadPathMapping(
            remoteRoot: '/library',
            localRoot: _localRoot,
          ),
        );

    List<TorrentFileEntry> entries(List<String> names) => <TorrentFileEntry>[
      for (int i = 0; i < names.length; i++)
        TorrentFileEntry(name: names[i], size: 100, progress: 1, index: i),
    ];

    const String vcb = '[VCB-Studio] Yama no Susume';

    test('a sequel directory without a season number no longer collides with '
        'the base work and is kept as a sibling work', () {
      // 用户原包：本作与续作各自一个目录，文件名都只有 [01]，没有季号。旧口径
      // 两边都落 `S01E01`，整条任务 `organization target collision` 硬失败。
      final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
        request(),
        entries(<String>[
          '$vcb/$vcb [Ma10p_1080p]/$vcb [01][Ma10p_1080p][x265_flac].mkv',
          '$vcb/$vcb [Ma10p_1080p]/$vcb [02][Ma10p_1080p][x265_flac].mkv',
          '$vcb/$vcb Next Summit [Ma10p_1080p]/'
              '$vcb Next Summit [01][Ma10p_1080p][x265_flac].mkv',
          '$vcb/$vcb Next Summit [Ma10p_1080p]/'
              '$vcb Next Summit [02][Ma10p_1080p][x265_flac].mkv',
          '$vcb/$vcb [Ma10p_1080p]/SPs/$vcb [NCOP][Ma10p_1080p].mkv',
        ]),
      );
      final Map<int, VideoOrganizationFilePlan> byIndex =
          <int, VideoOrganizationFilePlan>{
            for (final VideoOrganizationFilePlan file in plan.files)
              file.backendFileIndex: file,
          };

      // 基础作品（系列名是续作系列名的词前缀）沿用任务默认季。
      expect(
        byIndex[0]!.targetRelativePath,
        '向山进发 (2013)/Season 01/向山进发 (2013) - S01E01.mkv',
      );
      expect(
        byIndex[1]!.targetRelativePath,
        '向山进发 (2013)/Season 01/向山进发 (2013) - S01E02.mkv',
      );
      expect(byIndex[0]!.siblingWork, isFalse);
      // 续作：镜像源目录、不编季集号、不冒充本作分集。
      for (final int index in <int>[2, 3]) {
        final VideoOrganizationFilePlan file = byIndex[index]!;
        expect(file.siblingWork, isTrue);
        expect(file.seasonNumber, isNull);
        expect(file.episodeNumber, isNull);
        expect(
          file.targetRelativePath,
          startsWith('向山进发 (2013)/$vcb Next Summit [Ma10p_1080p]/'),
        );
      }
      expect(
        byIndex[2]!.targetRelativePath,
        endsWith('$vcb Next Summit [01][Ma10p_1080p][x265_flac].mkv'),
      );
      // 特典照旧进 Extras。
      expect(byIndex[4]!.targetRelativePath, contains('/Extras/'));
      expect(byIndex[4]!.siblingWork, isFalse);
      // 所有目标唯一（不覆盖）。
      expect(
        plan.files
            .map((VideoOrganizationFilePlan f) => f.targetRelativePath)
            .toSet(),
        hasLength(plan.files.length),
      );
    });

    test('English ordinal season directories (Second / Third Season) merge '
        'into the same work by season instead of becoming sibling works', () {
      // VCB 合集包完整形态：本作 + Second Season + Third Season + Next Summit。
      // BUG-3816 时解析器不认英文序数词季名，Second/Third 目录只能当并列作品；
      // 现在它们按季并进同一作品（Next Summit 没有季号 token，仍是并列作品）。
      final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
        request(),
        entries(<String>[
          '$vcb/$vcb [Ma10p_1080p]/$vcb [01][Ma10p_1080p][x265_flac].mkv',
          '$vcb/$vcb [Ma10p_1080p]/$vcb [02][Ma10p_1080p][x265_flac].mkv',
          '$vcb/$vcb Second Season [Ma10p_1080p]/'
              '$vcb Second Season [01][Ma10p_1080p][x265_flac].mkv',
          '$vcb/$vcb Second Season [Ma10p_1080p]/'
              '$vcb Second Season [02][Ma10p_1080p][x265_flac].mkv',
          '$vcb/$vcb Third Season [Ma10p_1080p]/'
              '$vcb Third Season [01][Ma10p_1080p][x265_flac].mkv',
          '$vcb/$vcb Next Summit [Ma10p_1080p]/'
              '$vcb Next Summit [01][Ma10p_1080p][x265_flac].mkv',
          '$vcb/$vcb [Ma10p_1080p]/SPs/$vcb [NCOP][Ma10p_1080p].mkv',
        ]),
      );
      final Map<int, VideoOrganizationFilePlan> byIndex =
          <int, VideoOrganizationFilePlan>{
            for (final VideoOrganizationFilePlan file in plan.files)
              file.backendFileIndex: file,
          };
      expect(
        <String>[for (int i = 0; i <= 4; i++) byIndex[i]!.targetRelativePath],
        <String>[
          '向山进发 (2013)/Season 01/向山进发 (2013) - S01E01.mkv',
          '向山进发 (2013)/Season 01/向山进发 (2013) - S01E02.mkv',
          '向山进发 (2013)/Season 02/向山进发 (2013) - S02E01.mkv',
          '向山进发 (2013)/Season 02/向山进发 (2013) - S02E02.mkv',
          '向山进发 (2013)/Season 03/向山进发 (2013) - S03E01.mkv',
        ],
      );
      for (int i = 0; i <= 4; i++) {
        expect(byIndex[i]!.siblingWork, isFalse, reason: 'index $i');
      }
      expect(byIndex[5]!.siblingWork, isTrue);
      expect(byIndex[6]!.targetRelativePath, contains('/Extras/'));
      expect(
        plan.files
            .map((VideoOrganizationFilePlan f) => f.targetRelativePath)
            .toSet(),
        hasLength(plan.files.length),
      );
    });

    test('"Season Two" style season directories supply the season number', () {
      final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
        request(),
        entries(<String>[
          'Show Complete/Season One/Show - 01.mkv',
          'Show Complete/Season Two/Show - 01.mkv',
        ]),
      );
      expect(
        plan.files.map((VideoOrganizationFilePlan f) => f.targetRelativePath),
        <String>[
          '向山进发 (2013)/Season 01/向山进发 (2013) - S01E01.mkv',
          '向山进发 (2013)/Season 02/向山进发 (2013) - S02E01.mkv',
        ],
      );
    });

    test('season directories inside a pack supply the season number', () {
      final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
        request(),
        entries(<String>[
          'Show Complete/Season 1/Show - 01.mkv',
          'Show Complete/Season 1/Show - 02.mkv',
          'Show Complete/Season 2/Show - 01.mkv',
          'Show Complete/Season 2/Show - 02.mkv',
        ]),
      );
      expect(
        plan.files.map((VideoOrganizationFilePlan f) => f.targetRelativePath),
        <String>[
          '向山进发 (2013)/Season 01/向山进发 (2013) - S01E01.mkv',
          '向山进发 (2013)/Season 01/向山进发 (2013) - S01E02.mkv',
          '向山进发 (2013)/Season 02/向山进发 (2013) - S02E01.mkv',
          '向山进发 (2013)/Season 02/向山进发 (2013) - S02E02.mkv',
        ],
      );
      expect(
        plan.files.any((VideoOrganizationFilePlan f) => f.siblingWork),
        isFalse,
      );
    });

    test('a single-directory torrent keeps the job season (no directory '
        'season override)', () {
      // 发布根名带尾数（`Show 2`）时季语义由任务身份决定，单目录种子旧行为不变。
      final VideoOrganizationPlan plan = const VideoDownloadOrganizer().plan(
        request(defaultSeason: 1),
        entries(<String>[
          '[Grp] Show 2 [1080p]/[Grp] Show - 01 [1080p].mkv',
          '[Grp] Show 2 [1080p]/[Grp] Show - 02 [1080p].mkv',
        ]),
      );
      expect(
        plan.files.map((VideoOrganizationFilePlan f) => f.seasonNumber),
        <int?>[1, 1],
      );
    });

    test('directories of the same series without a unique base still fail '
        'explicitly instead of guessing', () {
      // 两个目录系列名相同、互不为前缀：判不出谁是本作，宁可显式失败也不猜。
      expect(
        () => const VideoDownloadOrganizer().plan(
          request(),
          entries(<String>[
            'Pack/[A] Show [1080p]/[A] Show - 01 [1080p].mkv',
            'Pack/[B] Show [720p]/[B] Show - 01 [720p].mkv',
          ]),
        ),
        throwsA(
          isA<FormatException>().having(
            (FormatException error) => error.message,
            'message',
            contains('organization target collision'),
          ),
        ),
      );
    });
  });

  test(
    'unparseable episodic filename blocks before backend mutation',
    () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'fushi-organizer-block-',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      // 两个无集号正片：说不清谁是作品、是不是电影（单部正片会改判电影，见
      // 9Fpg5zXriP 用例），仍须在动后端之前显式失败。
      final _FakeBackend backend = _FakeBackend(<TorrentFileEntry>[
        const TorrentFileEntry(
          name: 'unknown.mkv',
          size: 100,
          progress: 1,
          index: 0,
        ),
        const TorrentFileEntry(
          name: 'another unknown.mkv',
          size: 90,
          progress: 1,
          index: 1,
        ),
      ]);

      final VideoOrganizationResult result =
          await const VideoDownloadOrganizer().organize(
            backend: backend,
            request: VideoOrganizationRequest(
              torrentId: 'hash',
              title: 'Show',
              kind: VideoOrganizationKind.episodic,
              sourceRoot: root.path,
              pathMapping: VideoDownloadPathMapping(
                remoteRoot: '/library',
                localRoot: root.path,
              ),
            ),
          );

      expect(result.ok, isFalse);
      expect(result.error, contains('episode number'));
      expect(backend.operations, isEmpty);
    },
  );
  test('同一作品的两条 job 并发落位：第二条走「已存在」失败，不得覆盖', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'fushi-organizer-race-',
    );
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    // finalLocalPath 是 (title, year, sourceRoot, season/episode) 的**纯函数**，
    // 所以同一作品的两条 job 必然算出同一路径。此前查重只有 organize 里那一趟
    // `exists()` 前置检查：并发进来时磁盘上还什么都没有，两条**双双通过**，随后
    // 各自让后端往同一个路径搬。作品页允许「下载中再下一个」之后，这条路径从
    // UI 不可达变成一键可达。
    List<String> targetsOf(_MaterializingBackend b) => b.materialized;

    VideoOrganizationRequest requestFor(String torrentId) =>
        VideoOrganizationRequest(
          torrentId: torrentId,
          title: 'Race Show',
          year: 2024,
          kind: VideoOrganizationKind.episodic,
          sourceRoot: root.path,
          pathMapping: VideoDownloadPathMapping(
            remoteRoot: '/library',
            localRoot: root.path,
          ),
        );

    final _MaterializingBackend first = _MaterializingBackend(root.path);
    final _MaterializingBackend second = _MaterializingBackend(root.path);

    final List<VideoOrganizationResult> results =
        await Future.wait(<Future<VideoOrganizationResult>>[
          const VideoDownloadOrganizer().organize(
            backend: first,
            request: requestFor('hash-a'),
          ),
          const VideoDownloadOrganizer().organize(
            backend: second,
            request: requestFor('hash-b'),
          ),
        ]);

    final int okCount = results
        .where((VideoOrganizationResult r) => r.ok)
        .length;
    expect(
      okCount,
      1,
      reason:
          '两条都成功 = 后端被要求往同一路径搬两次（qBittorrent 的 '
          'setLocation 不保证目标已存在时不覆盖），正是要挡的形状',
    );
    final VideoOrganizationResult failed = results.firstWhere(
      (VideoOrganizationResult r) => !r.ok,
    );
    expect(
      failed.error,
      contains('organization target already exists'),
      reason: '第二条必须走正常的「已存在」失败路径，而不是覆盖',
    );
    // 只有一条真的落了盘。
    expect(targetsOf(first).length + targetsOf(second).length, 1);
  });
}

/// 会把目标文件真的落到磁盘的假后端 —— 只有这样第二条 job 的 `exists()` 才看得
/// 到第一条的结果。普通的 [_FakeBackend] 只记操作、不碰文件系统。
class _MaterializingBackend
    with TorrentBackendWithoutOptionalOps
    implements TorrentBackend {
  _MaterializingBackend(this.localRoot);

  /// 本机侧根：真后端把文件搬到 `savePath/<targetRelativePath>`，这里照做，
  /// 这样第二条 job 的 `exists()` 才看得到第一条的结果。
  final String localRoot;
  final List<String> materialized = <String>[];
  final List<String> _pendingRelative = <String>[];

  @override
  Future<List<TorrentFileEntry>> listFiles(String torrentId) async {
    // 让两条 job 有机会都进到临界区之前（无闸时它们会双双通过 exists()）。
    await Future<void>.delayed(Duration.zero);
    return const <TorrentFileEntry>[
      TorrentFileEntry(
        name: 'Original/Race.S01E01.mkv',
        size: 100,
        progress: 1,
        index: 0,
      ),
    ];
  }

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) async {
    await Future<void>.delayed(Duration.zero);
    _pendingRelative.add(newPath);
    return TorrentStorageResult(ok: true, path: newPath);
  }

  @override
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  ) async {
    await Future<void>.delayed(Duration.zero);
    for (final String relative in _pendingRelative) {
      final File target = File(
        p.joinAll(<String>[localRoot, ...p.posix.split(relative)]),
      );
      target.parent.createSync(recursive: true);
      target.writeAsStringSync('moved');
      materialized.add(target.path);
    }
    return TorrentStorageResult(ok: true, path: newSavePath);
  }

  @override
  Future<bool> addTorrent(
    String magnetOrUrl, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async => true;

  @override
  void close() {}

  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async => const <TorrentSnapshot>[];

  @override
  Future<bool> prepareCategory(String category) async => true;

  @override
  Future<TorrentProbeOutcome> probeConnection() async =>
      const TorrentProbeOutcome.ok('fake');
}

class _FakeBackend
    with TorrentBackendWithoutOptionalOps
    implements TorrentBackend {
  _FakeBackend(this.files);

  final List<TorrentFileEntry> files;
  final List<String> operations = <String>[];

  @override
  Future<bool> addTorrent(
    String magnetOrUrl, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async => true;

  @override
  void close() {}

  @override
  Future<List<TorrentFileEntry>> listFiles(String torrentId) async => files;

  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async => const <TorrentSnapshot>[];

  @override
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  ) async {
    operations.add('move:$newSavePath');
    return TorrentStorageResult(ok: true, path: newSavePath);
  }

  @override
  Future<bool> prepareCategory(String category) async => true;

  @override
  Future<TorrentProbeOutcome> probeConnection() async =>
      const TorrentProbeOutcome.ok('fake');

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) async {
    operations.add('rename:$fileIndex:$newPath');
    return TorrentStorageResult(ok: true, path: newPath);
  }
}
