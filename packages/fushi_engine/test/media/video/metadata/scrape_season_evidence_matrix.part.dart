part of 'scrape_matching_contrast_test.dart';

/// 目录季号判定矩阵的一种目录写法。[season] 是人工判定的正确季号。
typedef _MatrixLayout = ({String name, String folder, String file, int season});

const List<_MatrixLayout> _matrixLayouts = <_MatrixLayout>[
  (name: '作品名+季', folder: 'Show Season 2', file: '[Sub] Show - ', season: 2),
  // 资料里有这个译名（TMDB 的别名）。
  (name: '译名+季', folder: '无职转生 第2季', file: '[Sub] Show - ', season: 2),
  (name: '缩写+季', folder: 'AoT Season 2', file: '[Sub] Show - ', season: 2),
  (name: '缩写/季目录', folder: 'Sho/Season 2', file: '[Sub] Show - ', season: 2),
  (name: '收藏夹/季目录', folder: '追番/第2季', file: '[Sub] Show - ', season: 2),
  (name: '归档：播出季度', folder: '2024年第2季', file: '[Sub] Show - ', season: 1),
  (name: '归档：分卷', folder: 'Best Anime S02', file: '[Sub] Show - ', season: 1),
  (
    name: '祖父：作品名+季',
    folder: 'Show Season 2/Disc 1',
    file: '[Sub] Show - ',
    season: 2,
  ),
  (
    name: '祖父：缩写+季',
    folder: 'AoT Season 2/Disc 1',
    file: '[Sub] Show - ',
    season: 2,
  ),
  (name: '祖父：归档', folder: '2024年第2季/Show', file: '[Sub] Show - ', season: 1),
  (name: '无作品名：季目录', folder: 'Show/Season 2', file: '', season: 2),
  (name: '无作品名：播出季度', folder: '2024年第2季', file: '', season: 1),
  (name: '无作品名：分卷', folder: 'Part 2', file: '', season: 1),
  (name: '裸数字：作品名', folder: 'Show 2', file: '[Sub] Show - ', season: 2),
  (name: '裸数字：缩写', folder: 'AoT 2', file: '[Sub] Show - ', season: 2),
  (name: '裸数字：归档', folder: 'Batch 2', file: '[Sub] Show - ', season: 1),
];

/// 跑一格，返回 (要判定的文件绑到哪, 合集里首季那个文件绑到哪, 库里第 2 季剩几集, 有没有说明)。
Future<({String target, String first, int second, bool noted})> _matrixCell(
  _Harness h, {
  required _MatrixLayout layout,
  required VideoMetadataProviderKind primary,
  required bool multi,
  required bool stored,
  required bool down,
}) async {
  // 归档目录里的文件是首季第 3 集，与首季目录里的前两集不撞车。
  final int episode = multi && layout.season == 1 ? 3 : 1;
  final SourceLibraryRow source = await h.library(
    <_FileSpec>[
      _FileSpec('${layout.folder}/${layout.file}0$episode.mkv'),
      if (multi) ...const <_FileSpec>[
        _FileSpec('Show/[Sub] Show - 01.mkv'),
        _FileSpec('Show/[Sub] Show - 02.mkv'),
      ],
    ],
    playlist: 'Show',
    folder: '',
  );
  List<VideoMetadataSeason> seasons(String prefix, int count) =>
      <VideoMetadataSeason>[
        for (int s = 1; s <= count; s++)
          _season(s, <_Ep>[
            for (int e = 1; e <= 3; e++) (s * 100 + e, '$prefix$s-$e', null),
          ]),
      ];
  final bool perSeason = primary == _mal || primary == _anidb;
  final String firstId = primary == _anidb ? '100' : '42';
  final String secondId = primary == _anidb ? '101' : '43';
  // 单条目资料源（Bangumi 一个 id = 一季）没有跨季表：条目就是本地那一季。
  final int cardSeasons = primary == _bangumi ? 1 : 2;
  if (stored) {
    final bool labelled = primary == _bangumi && layout.season == 2 && !multi;
    await h.storeWith(
      source,
      _work(
        primary,
        firstId,
        seasons: <VideoMetadataSeason>[
          for (final VideoMetadataSeason season in seasons('T', cardSeasons))
            labelled ? _renumbered(season, 2) : season,
        ],
      ),
      <String, (int, int)>{
        // Bangumi 的首季条目里没有第 2 季的集，绑不上。
        if (!(primary == _bangumi && multi && layout.season == 2))
          'book-0': (layout.season, episode),
        if (multi) ...<String, (int, int)>{'book-1': (1, 1), 'book-2': (1, 2)},
      },
    );
  }
  final _Provider provider = _Provider(
    primary,
    <VideoMetadataWork>[
      _work(
        primary,
        firstId,
        episodeCount: perSeason ? 3 : null,
        originalTitle: primary == _tmdb ? '无职转生' : null,
        seasons: perSeason ? seasons('T', 1) : seasons('T', cardSeasons),
      ),
      if (perSeason)
        _work(primary, secondId, episodeCount: 3, seasons: seasons('U', 1)),
    ],
    worksDown: <String>{if (down && perSeason) secondId},
    episodesDown: <String>{if (down && !perSeason) firstId},
  );
  await h.scrape(
    source,
    primary: primary,
    confirmed: _lookup(primary, firstId, _tv),
    fribb: perSeason ? _fribbCours : null,
    providers: <_Provider>[provider],
  );
  String target = '-';
  String first = '-';
  for (final String line in await h.boundKeys()) {
    final List<String> parts = line.split(' ← ');
    if (parts[1] == 'book-0') target = parts[0];
    if (parts[1] == 'book-1') first = parts[0];
  }
  return (
    target: target,
    first: first,
    second: (await h.bindings())
        .where((String line) => line.startsWith('S2E'))
        .length,
    noted: h.directorySeasonNoted,
  );
}

VideoMetadataSeason _renumbered(VideoMetadataSeason season, int number) =>
    season.copyWith(
      seasonNumber: number,
      episodes: <VideoMetadataEpisode>[
        for (final VideoMetadataEpisode episode in season.episodes)
          episode.copyWith(seasonNumber: number),
      ],
    );

/// 这一格的正确答案；null = 文件不该绑到任何一集。
String? _matrixTruth(
  _MatrixLayout layout,
  VideoMetadataProviderKind primary, {
  required bool multi,
  required bool stored,
  required bool down,
}) {
  // Bangumi 的首季条目里没有第 2 季的集。
  if (primary == _bangumi && multi && layout.season == 2) return null;
  // 第一次刮、第 2 季那个条目又没拿到：没有那一集可绑。
  if (down &&
      !stored &&
      layout.season == 2 &&
      (primary == _mal || primary == _anidb)) {
    return null;
  }
  return 'S${layout.season}E${multi && layout.season == 1 ? 3 : 1}';
}

/// 拆分决策模块那一版（fb652ba67c1，#5757）上跑同一矩阵的结果：`目录写法|资料源` → 八格是否
/// 正确，位次 = 多季 1 + 重刮 2 + 部分失败 4。基线对的格子一格都不许变差。
const Map<String, String> _matrixBaselineRight = <String, String>{
  '作品名+季|anidb': '11111111',
  '作品名+季|mal': '11111111',
  '作品名+季|tmdb': '00000000',
  '作品名+季|bangumi': '01110111',
  '译名+季|anidb': '11111111',
  '译名+季|mal': '11111111',
  '译名+季|tmdb': '00010001',
  '译名+季|bangumi': '01110111',
  '缩写+季|anidb': '11111111',
  '缩写+季|mal': '11111111',
  '缩写+季|tmdb': '00000000',
  '缩写+季|bangumi': '01110111',
  '缩写/季目录|anidb': '11111111',
  '缩写/季目录|mal': '11111111',
  '缩写/季目录|tmdb': '00000000',
  '缩写/季目录|bangumi': '01110111',
  '收藏夹/季目录|anidb': '11111111',
  '收藏夹/季目录|mal': '11111111',
  '收藏夹/季目录|tmdb': '00010001',
  '收藏夹/季目录|bangumi': '01110111',
  '归档：播出季度|anidb': '00000011',
  '归档：播出季度|mal': '00000011',
  '归档：播出季度|tmdb': '11111111',
  '归档：播出季度|bangumi': '00000011',
  '归档：分卷|anidb': '00000011',
  '归档：分卷|mal': '00000011',
  '归档：分卷|tmdb': '11111111',
  '归档：分卷|bangumi': '00000011',
  '祖父：作品名+季|anidb': '00111111',
  '祖父：作品名+季|mal': '00111111',
  '祖父：作品名+季|tmdb': '00000000',
  '祖父：作品名+季|bangumi': '01110111',
  '祖父：缩写+季|anidb': '00111111',
  '祖父：缩写+季|mal': '00111111',
  '祖父：缩写+季|tmdb': '00000000',
  '祖父：缩写+季|bangumi': '01110111',
  '祖父：归档|anidb': '00000000',
  '祖父：归档|mal': '00000000',
  '祖父：归档|tmdb': '11111111',
  '祖父：归档|bangumi': '00000011',
  '无作品名：季目录|anidb': '11111111',
  '无作品名：季目录|mal': '11111111',
  '无作品名：季目录|tmdb': '00010001',
  '无作品名：季目录|bangumi': '01110111',
  '无作品名：播出季度|anidb': '00000011',
  '无作品名：播出季度|mal': '00000011',
  '无作品名：播出季度|tmdb': '11111111',
  '无作品名：播出季度|bangumi': '00000011',
  '无作品名：分卷|anidb': '00000011',
  '无作品名：分卷|mal': '00000011',
  '无作品名：分卷|tmdb': '11111111',
  '无作品名：分卷|bangumi': '00000011',
  '裸数字：作品名|anidb': '11111111',
  '裸数字：作品名|mal': '11111111',
  '裸数字：作品名|tmdb': '00000000',
  '裸数字：作品名|bangumi': '00000000',
  '裸数字：缩写|anidb': '11111111',
  '裸数字：缩写|mal': '11111111',
  '裸数字：缩写|tmdb': '00000000',
  '裸数字：缩写|bangumi': '00000000',
  '裸数字：归档|anidb': '00000011',
  '裸数字：归档|mal': '00000011',
  '裸数字：归档|tmdb': '11111111',
  '裸数字：归档|bangumi': '11111111',
};

const List<VideoMetadataProviderKind> _matrixPrimaries =
    <VideoMetadataProviderKind>[_anidb, _mal, _tmdb, _bangumi];

String _matrixKey(
  _MatrixLayout layout,
  VideoMetadataProviderKind primary, {
  required bool multi,
  required bool stored,
  required bool down,
}) =>
    '${layout.name}|${primary.name}|${multi ? '多季' : '单季'}|'
    '${stored ? '重刮' : '首刮'}|${down ? '部分失败' : '取全'}';

/// 每一格：绑到正确的分集；不然就得是基线本来也错、而且发了「没能核对」的说明。
void _seasonEvidenceMatrix(_Harness Function() harness) {
  final String? dump = Platform.environment['SEASON_MATRIX_DUMP'];
  group('matrix：目录季号判定', () {
    for (final _MatrixLayout layout in _matrixLayouts) {
      for (final VideoMetadataProviderKind primary in _matrixPrimaries) {
        for (int bits = 0; bits < 8; bits++) {
          final bool multi = bits & 1 != 0;
          final bool stored = bits & 2 != 0;
          final bool down = bits & 4 != 0;
          final String key = _matrixKey(
            layout,
            primary,
            multi: multi,
            stored: stored,
            down: down,
          );
          test(key, () async {
            final ({String target, String first, int second, bool noted}) cell =
                await _matrixCell(
                  harness(),
                  layout: layout,
                  primary: primary,
                  multi: multi,
                  stored: stored,
                  down: down,
                );
            final String truth =
                _matrixTruth(
                  layout,
                  primary,
                  multi: multi,
                  stored: stored,
                  down: down,
                ) ??
                '-';
            if (dump != null) {
              File(dump).writeAsStringSync(
                '$key|$truth|${cell.target}|${cell.first}|${cell.second}|'
                '${cell.noted}\n',
                mode: FileMode.append,
              );
              return;
            }
            if (cell.target != truth) {
              expect(
                _matrixBaselineRight['${layout.name}|${primary.name}']![bits],
                '0',
                reason: '基线绑对的格子变成了 ${cell.target}（应为 $truth）',
              );
              expect(cell.noted, isTrue, reason: '绑到 ${cell.target}，没发说明');
            }
            if (multi) expect(cell.first, 'S1E1', reason: '首季的文件被挤掉');
            if (stored && truth.startsWith('S2')) {
              expect(cell.second, 3, reason: '第 2 季的旧分集被删');
            }
          });
        }
      }
    }
  });
}
