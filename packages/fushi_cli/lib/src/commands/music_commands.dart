import 'package:args/args.dart';

import 'package:fushi_cli/src/commands/ctl_json_input.dart';
import 'package:fushi_cli/src/commands/music_import_commands.dart';
import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/specs/music_lyrics_ops.dart';
import 'package:fushi_cli/src/ops/specs/music_lyrics_theme_ops.dart';
import 'package:fushi_cli/src/ops/specs/music_playlist_ops.dart';
import 'package:fushi_cli/src/ops/specs/music_visualizer_ops.dart';

/// `fushi_cli music …`：音乐库：列表 / 刮削 / 指定录音 / 歌单 / 播放（app 侧路由见 `fushi/lib/src/ops/ctl_music_routes.dart`）。
///
/// 音乐扫描根也在这里（`sources` / `source-add` / `source-rm` / `scan`）：`library`
/// 组的来源命令刻意不认 music。歌单用 `playlists` / `playlist-*`。
const List<CtlCommandGroup> musicCommandGroups = <CtlCommandGroup>[
  CtlCommandGroup(
    name: 'music',
    summary: '音乐库：曲库 / 识别 / 歌单 / 扫描根 / 播放遥控 / 导入（文件 / 光盘 / 插件 / 音频 CD）/ 歌词导出',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'albums',
        summary: '列出 / 搜索专辑',
        usage: '[关键词...]',
        configure: _configureLimit,
        build: _buildAlbums,
        render: _renderAlbums,
      ),
      CtlCommandSpec(
        name: 'album',
        summary: '专辑详情（按碟号 / 轨号列曲目）',
        usage: '<albumUid>',
        build: _buildAlbum,
        render: _renderAlbum,
      ),
      CtlCommandSpec(
        name: 'album-dlsite',
        summary: '取 / 刷新音声专辑的 DLsite 资料（按专辑名 / 文件夹里的 RJ 编号）',
        usage: '<albumUid>',
        build: _buildAlbumDlsite,
        render: renderMusicAlbumDlsite,
      ),
      CtlCommandSpec(
        name: 'artists',
        summary: '列出 / 搜索艺人',
        usage: '[关键词...]',
        configure: _configureLimit,
        build: _buildArtists,
        render: _renderArtists,
      ),
      CtlCommandSpec(
        name: 'tracks',
        summary: '列出 / 搜索曲目（--album / --artist 只看一张专辑 / 一位艺人）',
        usage: '[关键词...]',
        configure: _configureTracks,
        build: _buildTracks,
        render: _renderTracks,
      ),
      CtlCommandSpec(
        name: 'track',
        summary: '曲目详情：识别结论与可选的候选录音',
        usage: '<trackUid>',
        build: _buildTrack,
        render: renderMusicTrack,
      ),
      CtlCommandSpec(
        name: 'playlists',
        summary: '列出歌单（按 app 里选的排序）',
        build: _buildPlaylists,
        render: _renderPlaylists,
      ),
      CtlCommandSpec(
        name: 'playlist-sort',
        summary: '歌单列表按什么排：name / created / updated / manual；--order 直接给手动次序',
        usage: '[name|created|updated|manual]',
        configure: _configurePlaylistSort,
        op: MusicPlaylistOps.setOrder,
        call: _callPlaylistSort,
        render: _renderPlaylists,
      ),
      CtlCommandSpec(
        name: 'playlist-tracks',
        summary: '一张歌单里的曲目（条目 id 用于移除 / 重排）',
        usage: '<playlistUid>',
        op: MusicPlaylistOps.listTracks,
        call: _callPlaylistTracks,
        render: _renderPlaylist,
      ),
      CtlCommandSpec(
        name: 'playlist-import',
        summary: '导入歌单快照（只收录曲库已有曲目，不随文件更新）',
        usage: '<文件.m3u|文件.m3u8>',
        op: MusicPlaylistOps.importFile,
        call: _callPlaylistImport,
        render: _renderPlaylistImport,
      ),
      CtlCommandSpec(
        name: 'playlist-create',
        summary: '新建歌单（可带初始曲目）',
        usage: '<名字> [trackUid...]',
        op: MusicPlaylistOps.create,
        call: _callPlaylistCreate,
        render: _renderPlaylist,
      ),
      CtlCommandSpec(
        name: 'playlist-rename',
        summary: '歌单改名',
        usage: '<playlistUid> <新名字>',
        op: MusicPlaylistOps.rename,
        call: _callPlaylistRename,
        render: _renderPlaylist,
      ),
      CtlCommandSpec(
        name: 'playlist-rm',
        summary: '删除歌单（曲目留在曲库；可撤销，连曲目与次序放回）',
        usage: '<playlistUid>',
        op: MusicPlaylistOps.delete,
        call: _callPlaylistDelete,
        render: _renderPlaylistDeleted,
      ),
      CtlCommandSpec(
        name: 'playlist-track-add',
        summary: '把曲目追加到歌单末尾（智能歌单不行）',
        usage: '<playlistUid> <trackUid...>',
        op: MusicPlaylistOps.addTracks,
        call: _callPlaylistAddTracks,
        render: _renderPlaylist,
      ),
      CtlCommandSpec(
        name: 'playlist-track-rm',
        summary: '从歌单移除条目（playlist-tracks 列出的条目 id，不是曲目 uid）',
        usage: '<playlistUid> <entryId...>',
        op: MusicPlaylistOps.removeTracks,
        call: _callPlaylistRemoveTracks,
        render: _renderPlaylist,
      ),
      CtlCommandSpec(
        name: 'playlist-track-order',
        summary: '调整歌单里的曲目次序：按想要的先后给条目 id，没列到的排在后面',
        usage: '<playlistUid> <entryId...>',
        op: MusicPlaylistOps.orderTracks,
        call: _callPlaylistOrderTracks,
        render: _renderPlaylist,
      ),
      CtlCommandSpec(
        name: 'lyrics-theme',
        summary: '看一首的歌词与歌词动画主题，附可用取值（外部 AI 设计主题前先读它）',
        usage: '<trackUid>',
        op: MusicLyricsThemeOps.read,
        call: _callLyricsTheme,
        render: renderCtlJson,
      ),
      CtlCommandSpec(
        name: 'lyrics-theme-set',
        summary: '写一首的歌词动画主题（形状同 lyrics-theme 返回的 theme）；--clear 改回封面取色，可撤销',
        usage:
            '<trackUid> --revision <r> (--set-file <json> | --set-json <json> | --clear)',
        configure: _configureLyricsThemeSet,
        op: MusicLyricsThemeOps.write,
        call: _callLyricsThemeSet,
        render: renderCtlJson,
      ),
      CtlCommandSpec(
        name: 'scrape',
        summary: '联网识别一首（--recording 指定 MusicBrainz 录音 id）',
        usage: '<trackUid>',
        configure: _configureScrape,
        build: _buildScrape,
        render: renderMusicTrack,
      ),
      CtlCommandSpec(
        name: 'scrape-all',
        summary: '后台识别整个曲库里还没识别的曲目（进度见 scrape-status）',
        build: _buildScrapeAll,
        render: renderMusicScrapeJob,
      ),
      CtlCommandSpec(
        name: 'scrape-status',
        summary: '整库识别的进度 / 结果',
        build: _buildScrapeStatus,
        render: renderMusicScrapeJob,
      ),
      CtlCommandSpec(
        name: 'scrape-cancel',
        summary: '停止正在跑的整库识别（已识别的保留）',
        build: _buildScrapeCancel,
        render: renderMusicScrapeJob,
      ),
      CtlCommandSpec(
        name: 'sources',
        summary: '列出音乐扫描根（文件夹）',
        build: _buildSources,
        render: _renderSources,
      ),
      CtlCommandSpec(
        name: 'source-add',
        summary: '添加音乐文件夹并扫描（与曲库页「添加文件夹」同一路径）',
        usage: '<path>',
        build: _buildSourceAdd,
        render: _renderSourceAdd,
      ),
      CtlCommandSpec(
        name: 'source-rm',
        summary: '移除音乐文件夹（曲目移出曲库，磁盘文件不动；需 --yes）',
        usage: '<id>',
        configure: _configureYes,
        build: _buildSourceRm,
      ),
      CtlCommandSpec(
        name: 'scan',
        summary: '重新扫描音乐文件夹（--source 只扫一个）',
        configure: _configureScan,
        build: _buildScan,
        render: _renderScan,
      ),
      CtlCommandSpec(
        name: 'now',
        summary: '正在播放：当前曲目、播放 / 暂停、位置、队列',
        build: _buildNow,
        render: renderMusicPlayer,
      ),
      CtlCommandSpec(
        name: 'play',
        summary: '播放：不带参数 = 续播；--album 放整张专辑；--track 依次给曲目',
        configure: _configurePlay,
        build: _buildPlay,
        render: renderMusicPlayer,
      ),
      CtlCommandSpec(
        name: 'pause',
        summary: '暂停',
        build: _buildPause,
        render: renderMusicPlayer,
      ),
      CtlCommandSpec(
        name: 'next',
        summary: '下一首',
        build: _buildNext,
        render: renderMusicPlayer,
      ),
      CtlCommandSpec(
        name: 'prev',
        summary: '上一首（放过开头几秒则回到本曲开头）',
        build: _buildPrevious,
        render: renderMusicPlayer,
      ),
      CtlCommandSpec(
        name: 'jump',
        summary: '跳到队列第 N 首（从 0 数）',
        usage: '<index>',
        build: _buildJump,
        render: renderMusicPlayer,
      ),
      CtlCommandSpec(
        name: 'lyrics-search',
        summary: '在线搜一首歌的歌词（LRCLIB 与歌词插件），列出候选；不保存',
        usage: '<trackUid>',
        configure: _configureLyricsKeywords,
        op: MusicLyricsOps.search,
        call: _callLyricsSearch,
        render: _renderLyricsCandidates,
      ),
      CtlCommandSpec(
        name: 'lyrics-apply',
        summary:
            '选用 lyrics-search 列出的一个候选作这首的歌词（搜索时带过 --title / --artist 就照样带上）',
        usage: '<trackUid> <候选 id>',
        configure: _configureLyricsKeywords,
        op: MusicLyricsOps.apply,
        call: _callLyricsApply,
        render: _renderLyricsApplied,
      ),
      CtlCommandSpec(
        name: 'visualizer-assets',
        summary: '歌词动画的素材包：各样式有哪些包；给了包就列里面的图片',
        usage: '[样式] [包]',
        op: MusicVisualizerOps.assets,
        call: _callVisualizerAssets,
        render: _renderVisualizerAssets,
      ),
      CtlCommandSpec(
        name: 'visualizer-import',
        summary: '把本机图片复制进歌词动画的素材包（不覆盖已有的；放不下就整批不做）',
        usage: '<样式> <包> <图片...>',
        op: MusicVisualizerOps.importImages,
        call: _callVisualizerImport,
        render: _renderVisualizerAssets,
      ),
      ...musicImportCommands,
    ],
  ),
];

const String _root = '/api/admin/music';
const String _player = '/api/admin/music/player';

String _enc(String raw) => Uri.encodeComponent(raw.trim());

String? _search(CtlCommandContext c) {
  final String text = c.rest.join(' ').trim();
  return text.isEmpty ? null : text;
}

void _configureLimit(ArgParser parser) {
  parser.addOption('limit', help: '最多列几条');
}

Map<String, String> _listQuery(CtlCommandContext c) {
  final int? limit = c.intOption('limit');
  if (limit != null && limit <= 0) throw const CtlUsageError('--limit 必须是正整数');
  return <String, String>{
    if (_search(c) != null) 'search': _search(c)!,
    if (limit != null) 'limit': '$limit',
  };
}

CtlRequestSpec _buildAlbums(CtlCommandContext c) =>
    CtlRequestSpec.get('$_root/albums', query: _listQuery(c));

CtlRequestSpec _buildAlbum(CtlCommandContext c) =>
    CtlRequestSpec.get('$_root/albums/${_enc(c.positional(0, 'albumUid'))}');

CtlRequestSpec _buildAlbumDlsite(CtlCommandContext c) => CtlRequestSpec.post(
  '$_root/albums/${_enc(c.positional(0, 'albumUid'))}/dlsite',
);

CtlRequestSpec _buildArtists(CtlCommandContext c) =>
    CtlRequestSpec.get('$_root/artists', query: _listQuery(c));

void _configureTracks(ArgParser parser) {
  parser
    ..addOption('album', help: '只看这张专辑（albumUid）')
    ..addOption('artist', help: '只看这位艺人（artistUid）')
    ..addOption('limit', help: '最多列几条');
}

CtlRequestSpec _buildTracks(CtlCommandContext c) => CtlRequestSpec.get(
  '$_root/tracks',
  query: <String, String>{
    ..._listQuery(c),
    if (c.option('album') != null) 'album': c.option('album')!,
    if (c.option('artist') != null) 'artist': c.option('artist')!,
  },
);

CtlRequestSpec _buildTrack(CtlCommandContext c) =>
    CtlRequestSpec.get('$_root/tracks/${_enc(c.positional(0, 'trackUid'))}');

CtlRequestSpec _buildPlaylists(CtlCommandContext c) =>
    const CtlRequestSpec.get('$_root/playlists');

void _configurePlaylistSort(ArgParser parser) =>
    parser.addMultiOption('order', help: '歌单 uid，按想要的先后给（可重复 / 逗号分隔）；没列到的排在后面');

CtlOpCall _callPlaylistSort(CtlCommandContext c) {
  final List<String> order = c.multiOption('order');
  final String? sort = c.optionalPositional(0);
  if (sort == null && order.isEmpty) {
    throw const CtlUsageError(
      '给一种排序（name / created / updated / manual）或 --order',
    );
  }
  return CtlOpCall(
    recordUndo: true,
    args: <String, Object?>{
      MusicPlaylistOps.sort.name: ?sort,
      if (order.isNotEmpty) MusicPlaylistOps.order.name: order,
    },
  );
}

Map<String, String> _playlistArg(CtlCommandContext c) => <String, String>{
  MusicPlaylistOps.uid.name: c.positional(0, 'playlistUid'),
};

/// 第一个位置参数之后的全部，去空白；一个都没有是用法错误。
List<String> _restAfterFirst(CtlCommandContext c, String what) {
  final List<String> values = <String>[
    for (final String v in c.rest.skip(1))
      if (v.trim().isNotEmpty) v.trim(),
  ];
  if (values.isEmpty) throw CtlUsageError('缺少参数 <$what>');
  return values;
}

CtlOpCall _callPlaylistTracks(CtlCommandContext c) =>
    CtlOpCall(pathArgs: _playlistArg(c));

CtlOpCall _callPlaylistImport(CtlCommandContext c) {
  if (c.rest.length != 1) throw const CtlUsageError('请指定一个歌单文件');
  return CtlOpCall(
    recordUndo: true,
    args: <String, Object?>{
      MusicPlaylistOps.filePath.name: ctlAbsolutePath(c.positional(0, '歌单文件')),
    },
  );
}

String _renderPlaylistImport(Object? data) => switch (data) {
  {
    'outcome': 'imported',
    'uid': final String uid,
    'matched': final int count,
  } =>
    '已导入 $count 首曲目，歌单 $uid',
  {'outcome': 'alreadyImported', 'uid': final String uid} => '已导入过，保留原歌单 $uid',
  {'outcome': 'noMatches'} => '没有匹配的曲库曲目，未创建歌单',
  _ => renderCtlJson(data),
};

CtlOpCall _callPlaylistCreate(CtlCommandContext c) {
  final String name = c.positional(0, '名字');
  final List<String> tracks = <String>[
    for (final String v in c.rest.skip(1))
      if (v.trim().isNotEmpty) v.trim(),
  ];
  return CtlOpCall(
    recordUndo: true,
    args: <String, Object?>{
      MusicPlaylistOps.name.name: name,
      if (tracks.isNotEmpty) MusicPlaylistOps.initialTracks.name: tracks,
    },
  );
}

CtlOpCall _callPlaylistRename(CtlCommandContext c) => CtlOpCall(
  recordUndo: true,
  pathArgs: _playlistArg(c),
  args: <String, Object?>{
    MusicPlaylistOps.name.name: _restAfterFirst(c, '新名字').join(' '),
  },
);

CtlOpCall _callPlaylistDelete(CtlCommandContext c) =>
    CtlOpCall(recordUndo: true, pathArgs: _playlistArg(c));

CtlOpCall _callPlaylistAddTracks(CtlCommandContext c) => CtlOpCall(
  recordUndo: true,
  pathArgs: _playlistArg(c),
  args: <String, Object?>{
    MusicPlaylistOps.tracks.name: _restAfterFirst(c, 'trackUid...'),
  },
);

/// 条目 id（`playlist-tracks` 的「条目」列）：都是整数，给成曲目 uid 当场报用法错误。
List<String> _entryIds(CtlCommandContext c) {
  final List<String> ids = _restAfterFirst(c, 'entryId...');
  for (final String id in ids) {
    if (int.tryParse(id) == null) {
      throw CtlUsageError('<entryId> 是 playlist-tracks 列出的条目 id（整数）：$id');
    }
  }
  return ids;
}

CtlOpCall _callPlaylistRemoveTracks(CtlCommandContext c) => CtlOpCall(
  recordUndo: true,
  pathArgs: _playlistArg(c),
  args: <String, Object?>{MusicPlaylistOps.removeEntries.name: _entryIds(c)},
);

CtlOpCall _callPlaylistOrderTracks(CtlCommandContext c) => CtlOpCall(
  recordUndo: true,
  pathArgs: _playlistArg(c),
  args: <String, Object?>{MusicPlaylistOps.orderEntries.name: _entryIds(c)},
);

void _configureLyricsKeywords(ArgParser parser) => parser
  ..addOption('title', help: '按这个歌名搜（缺省用曲目标题）')
  ..addOption('artist', help: '按这个艺人搜（缺省用曲目艺人；给空串 = 不限艺人）');

Map<String, Object?> _lyricsKeywords(CtlCommandContext c) => <String, Object?>{
  MusicLyricsOps.title.name: ?c.option('title'),
  // 空串有意义（不限艺人），不经 option() 把空白折成「没给」。
  MusicLyricsOps.artist.name: ?(c.args['artist'] as String?)?.trim(),
};

CtlOpCall _callLyricsSearch(CtlCommandContext c) => CtlOpCall(
  pathArgs: <String, String>{
    MusicLyricsOps.uid.name: c.positional(0, 'trackUid'),
  },
  args: _lyricsKeywords(c),
);

CtlOpCall _callLyricsApply(CtlCommandContext c) => CtlOpCall(
  recordUndo: true,
  pathArgs: <String, String>{
    MusicLyricsOps.uid.name: c.positional(0, 'trackUid'),
  },
  args: <String, Object?>{
    MusicLyricsOps.candidate.name: c.positional(1, '候选 id'),
    ..._lyricsKeywords(c),
  },
);

CtlOpCall _callVisualizerAssets(CtlCommandContext c) => CtlOpCall(
  args: <String, Object?>{
    MusicVisualizerOps.listStyle.name: ?c.optionalPositional(0),
    MusicVisualizerOps.listPack.name: ?c.optionalPositional(1),
  },
);

CtlOpCall _callVisualizerImport(CtlCommandContext c) {
  final String style = c.positional(0, '样式');
  final String pack = c.positional(1, '包');
  final List<String> paths = <String>[
    for (final String v in c.rest.skip(2))
      if (v.trim().isNotEmpty) ctlAbsolutePath(v.trim()),
  ];
  if (paths.isEmpty) throw const CtlUsageError('缺少参数 <图片...>');
  return CtlOpCall(
    recordUndo: true,
    args: <String, Object?>{
      MusicVisualizerOps.style.name: style,
      MusicVisualizerOps.pack.name: pack,
      MusicVisualizerOps.paths.name: paths,
    },
  );
}

CtlOpCall _callLyricsTheme(CtlCommandContext c) => CtlOpCall(
  pathArgs: <String, String>{
    MusicLyricsThemeOps.trackUid.name: c.positional(0, 'trackUid'),
  },
);

void _configureLyricsThemeSet(ArgParser parser) {
  addJsonInputOptions(parser, fileHelp: '从 JSON 文件读主题', jsonHelp: '直接给主题 JSON');
  parser
    ..addOption(
      'revision',
      help: 'lyrics-theme 给的 revision（必填）；之后主题又变过就不写，重新读取再改',
    )
    ..addFlag('clear', negatable: false, help: '去掉这首的主题，改回封面取色')
    ..addFlag('dry-run', negatable: false, help: '只校验，返回会存成什么样、哪些值没被采用');
}

CtlOpCall _callLyricsThemeSet(CtlCommandContext c) {
  final ({Object? value})? input = readJsonInput(c);
  final bool clear = c.flag('clear'), dryRun = c.flag('dry-run');
  if ((input == null) != clear) {
    throw const CtlUsageError('--set-file / --set-json / --clear 给一个');
  }
  if (input != null && input.value is! Map) {
    throw const CtlUsageError('主题必须是 JSON 对象');
  }
  final String? revision = c.option('revision');
  if (revision == null || revision.isEmpty) {
    throw const CtlUsageError('缺少 --revision（lyrics-theme 输出里的 revision）');
  }
  return CtlOpCall(
    recordUndo: !dryRun,
    pathArgs: <String, String>{
      MusicLyricsThemeOps.trackUid.name: c.positional(0, 'trackUid'),
    },
    args: <String, Object?>{
      MusicLyricsThemeOps.revision.name: revision,
      MusicLyricsThemeOps.theme.name: ?input?.value,
      if (clear) MusicLyricsThemeOps.clear.name: true,
      if (dryRun) MusicLyricsThemeOps.dryRun.name: true,
    },
  );
}

final RegExp _mbid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

void _configureScrape(ArgParser parser) {
  parser.addOption(
    'recording',
    help: '手动指定 MusicBrainz 录音 id（track 列出的候选，或自己查到的）',
  );
}

CtlRequestSpec _buildScrape(CtlCommandContext c) {
  final String uid = c.positional(0, 'trackUid');
  final String? recording = c.option('recording')?.toLowerCase();
  if (recording != null && !_mbid.hasMatch(recording)) {
    throw CtlUsageError('--recording 不是 MusicBrainz 录音 id：$recording');
  }
  return CtlRequestSpec.post(
    '$_root/tracks/${_enc(uid)}/scrape',
    body: <String, Object?>{'recordingId': ?recording},
  );
}

CtlRequestSpec _buildScrapeAll(CtlCommandContext c) =>
    const CtlRequestSpec.post('$_root/scrape');

CtlRequestSpec _buildScrapeStatus(CtlCommandContext c) =>
    const CtlRequestSpec.get('$_root/scrape');

CtlRequestSpec _buildScrapeCancel(CtlCommandContext c) =>
    const CtlRequestSpec.post('$_root/scrape/cancel');

CtlRequestSpec _buildSources(CtlCommandContext c) =>
    const CtlRequestSpec.get('$_root/sources');

CtlRequestSpec _buildSourceAdd(CtlCommandContext c) => CtlRequestSpec.post(
  '$_root/sources',
  body: <String, Object?>{'path': ctlAbsolutePath(c.positional(0, 'path'))},
);

void _configureYes(ArgParser parser) {
  parser.addFlag('yes', abbr: 'y', negatable: false, help: '确认移除（必需）');
}

CtlRequestSpec _buildSourceRm(CtlCommandContext c) {
  final String raw = c.positional(0, 'id');
  if (!RegExp(r'^[1-9]\d*$').hasMatch(raw)) {
    throw CtlUsageError('扫描根 id 必须是正整数：$raw');
  }
  return CtlRequestSpec(
    'DELETE',
    '$_root/sources/$raw',
    body: const <String, Object?>{'confirm': true},
  );
}

void _configureScan(ArgParser parser) {
  parser.addOption('source', help: '只扫这个扫描根 id');
}

CtlRequestSpec _buildScan(CtlCommandContext c) {
  final int? source = c.intOption('source');
  return CtlRequestSpec.post(
    '$_root/scan',
    body: <String, Object?>{'source': ?source},
  );
}

CtlRequestSpec _buildNow(CtlCommandContext c) =>
    const CtlRequestSpec.get(_player);

void _configurePlay(ArgParser parser) {
  parser
    ..addOption('album', help: '放这张专辑（albumUid）')
    ..addMultiOption('track', help: '依次放这些曲目（trackUid，可重复）')
    ..addOption('index', help: '从第几首开始（从 0 数）')
    ..addFlag('shuffle', negatable: false, help: '随机播放');
}

CtlRequestSpec _buildPlay(CtlCommandContext c) {
  final String? album = c.option('album');
  final List<String> tracks = <String>[
    for (final String t in c.multiOption('track'))
      if (t.trim().isNotEmpty) t.trim(),
  ];
  if (album != null && tracks.isNotEmpty) {
    throw const CtlUsageError('--album 与 --track 只能给一个');
  }
  final int? index = c.intOption('index');
  if (index != null && index < 0) throw const CtlUsageError('--index 不能为负');
  final bool target = album != null || tracks.isNotEmpty;
  if (!target && (index != null || c.flag('shuffle'))) {
    throw const CtlUsageError('--index / --shuffle 要配 --album 或 --track');
  }
  return CtlRequestSpec.post(
    '$_player/play',
    body: <String, Object?>{
      'album': ?album,
      if (tracks.isNotEmpty) 'tracks': tracks,
      'index': ?index,
      if (c.flag('shuffle')) 'shuffle': true,
    },
  );
}

CtlRequestSpec _buildPause(CtlCommandContext c) =>
    const CtlRequestSpec.post('$_player/pause');

CtlRequestSpec _buildNext(CtlCommandContext c) =>
    const CtlRequestSpec.post('$_player/next');

CtlRequestSpec _buildPrevious(CtlCommandContext c) =>
    const CtlRequestSpec.post('$_player/previous');

CtlRequestSpec _buildJump(CtlCommandContext c) {
  final String raw = c.positional(0, 'index');
  final int? index = int.tryParse(raw);
  if (index == null || index < 0) {
    throw CtlUsageError('<index> 必须是非负整数：$raw');
  }
  return CtlRequestSpec.post(
    '$_player/jump',
    body: <String, Object?>{'index': index},
  );
}

// ── render ──────────────────────────────────────────────────────────────

String _durationText(Object? ms) {
  if (ms is! num) return '';
  final int s = ms ~/ 1000;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

String _withTotal(Object? data, String table, String key) {
  if (data is! Map) return table;
  final Object? total = data['total'];
  final Object? rows = data[key];
  if (total is int && rows is List && rows.length < total) {
    return '$table\n（共 $total 条，只列出前 ${rows.length} 条）';
  }
  return table;
}

String _renderAlbums(Object? data) => _withTotal(
  data,
  renderCtlTable(
    data,
    const <(String, String)>[
      ('uid', 'uid'),
      ('专辑', 'title'),
      ('艺人', 'artist'),
      ('曲目', 'tracks'),
    ],
    listKey: 'albums',
    empty: '没有专辑',
  ),
  'albums',
);

String _renderAlbum(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? tracks = data['tracks'];
  return '${data['title']}'
      '${data['artist'] != null ? ' · ${data['artist']}' : ''}'
      '${data['date'] != null ? ' · ${data['date']}' : ''}\n'
      '${_trackTable(tracks)}';
}

/// `album-dlsite` 的输出：编号、状态与资料行。
String renderMusicAlbumDlsite(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  String names(Object? v) => v is List ? v.join(' / ') : '';
  final StringBuffer out = StringBuffer()
    ..writeln('${data['workId']} · ${data['status']}');
  void line(String label, Object? value) {
    final String text = value is List ? names(value) : '${value ?? ''}';
    if (text.isNotEmpty) out.writeln('$label：$text');
  }

  line('标题', data['title']);
  line('社团', data['circle']);
  line('声优', data['voiceActors']);
  line('作者', data['authors']);
  line('剧本', data['scenarioWriters']);
  line('插画', data['illustrators']);
  line('音乐', data['musicians']);
  line('类型', data['workType']);
  line('发售日', data['releaseDate']);
  line('分级', data['ageCategory']);
  line('评分', data['rating']);
  line('评分人数', data['ratingCount']);
  line('销量', data['downloads']);
  line('收藏数', data['wishlists']);
  line('标签', data['tags']);
  line('页面', data['pageUrl']);
  return out.toString().trimRight();
}

String _trackTable(Object? tracks) => renderCtlTable(
  <Map<String, Object?>>[
    if (tracks is List)
      for (final Object? t in tracks)
        if (t is Map)
          <String, Object?>{
            'no': t['disc'] != null ? '${t['disc']}-${t['no'] ?? ''}' : t['no'],
            'uid': t['uid'],
            'title': t['title'],
            'artist': t['artist'],
            'album': t['album'],
            'length': _durationText(t['durationMs']),
          },
  ],
  const <(String, String)>[
    ('#', 'no'),
    ('uid', 'uid'),
    ('曲目', 'title'),
    ('艺人', 'artist'),
    ('专辑', 'album'),
    ('时长', 'length'),
  ],
  empty: '没有曲目',
);

String _renderArtists(Object? data) => _withTotal(
  data,
  renderCtlTable(
    data,
    const <(String, String)>[('uid', 'uid'), ('艺人', 'name')],
    listKey: 'artists',
    empty: '没有艺人',
  ),
  'artists',
);

String _renderTracks(Object? data) => _withTotal(
  data,
  _trackTable(data is Map ? data['tracks'] : null),
  'tracks',
);

/// 识别结论状态 → 一句话。
String describeMusicIdentification(Object? status) => switch (status) {
  'matched' => '已识别',
  'unmatched' => '没找到匹配',
  'error' => '识别失败（资料源连不上）',
  'none' => '还没识别',
  _ => '$status',
};

/// `track` / `scrape` 的输出：曲目 + 识别结论 + 候选录音。
String renderMusicTrack(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final StringBuffer out = StringBuffer();
  if (data['title'] != null) {
    out.writeln(
      '${data['title']}'
      '${data['artist'] != null ? ' · ${data['artist']}' : ''}'
      '${data['album'] != null ? ' · ${data['album']}' : ''}',
    );
  } else {
    out.writeln('${data['uid']}');
  }
  final Object? id = data['identification'];
  if (id is Map) {
    out.write('识别：${describeMusicIdentification(id['status'])}');
    if (id['recordingId'] != null) out.write('（录音 ${id['recordingId']}）');
    if (id['method'] != null) out.write(' · 方式 ${id['method']}');
    if (id['confidence'] is num) {
      out.write(' · 置信度 ${((id['confidence'] as num) * 100).round()}%');
    }
    out.writeln();
    if (id['title'] != null) {
      out.writeln(
        '  → ${id['title']}'
        '${id['artist'] != null ? ' · ${id['artist']}' : ''}'
        '${id['album'] != null ? ' · ${id['album']}' : ''}',
      );
    }
    final Object? candidates = id['candidates'];
    if (candidates is List && candidates.isNotEmpty) {
      out
        ..writeln('候选（music scrape <uid> --recording <录音 id> 手动指定）：')
        ..writeln(
          renderCtlTable(candidates, const <(String, String)>[
            ('录音 id', 'recordingId'),
            ('标题', 'title'),
            ('艺人', 'artist'),
            ('发行', 'release'),
            ('日期', 'date'),
          ]),
        );
    }
  }
  if (data['error'] != null) out.writeln('错误：${data['error']}');
  return out.toString().trimRight();
}

String _renderPlaylists(Object? data) => renderCtlTable(
  data,
  const <(String, String)>[('uid', 'uid'), ('歌单', 'name'), ('智能', 'smart')],
  listKey: 'playlists',
  empty: '没有歌单',
);

/// 一张歌单 + 曲目表。
String _renderPlaylist(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? tracks = data['tracks'];
  final String table = renderCtlTable(
    <Map<String, Object?>>[
      if (tracks is List)
        for (final Object? t in tracks)
          if (t is Map)
            <String, Object?>{
              'entryId': t['entryId'],
              'uid': t['uid'],
              'title': t['title'],
              'artist': t['artist'],
              'length': _durationText(t['durationMs']),
            },
    ],
    const <(String, String)>[
      ('条目', 'entryId'),
      ('uid', 'uid'),
      ('曲目', 'title'),
      ('艺人', 'artist'),
      ('时长', 'length'),
    ],
    empty: '没有曲目',
  );
  return '${data['name']}${data['smart'] == true ? '（智能歌单）' : ''} · '
      '${data['uid']}\n$table';
}

String _renderPlaylistDeleted(Object? data) =>
    data is Map ? '已删除歌单：${data['name']}' : renderCtlJson(data);

String _lyricsCandidate(Map<Object?, Object?> c) {
  final Object? preview = c['preview'];
  return <String>[
    '${c['label']} · ${c['source']} · ${c['format']} · ${c['timing']} · '
        '${c['lines']} 行${c['script'] == null ? '' : ' · ${c['script']}'}',
    if (preview is List)
      for (final Object? line in preview) '    $line',
  ].join('\n');
}

String _renderLyricsCandidates(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? found = data['candidates'];
  if (found is! List || found.isEmpty) return '没有找到歌词';
  return <String>[
    for (final Object? c in found)
      if (c is Map) '${c['id']}\n  ${_lyricsCandidate(c)}',
  ].join('\n');
}

String _renderLyricsApplied(Object? data) => switch (data) {
  {'applied': final Map<Object?, Object?> c} => '已选用：${_lyricsCandidate(c)}',
  _ => renderCtlJson(data),
};

String _renderVisualizerAssets(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? styles = data['styles'], images = data['images'];
  if (styles is List) {
    return renderCtlTable(
      <Map<String, Object?>>[
        for (final Object? s in styles)
          if (s is Map)
            <String, Object?>{
              'style': s['style'],
              'max': s['maxFiles'],
              'packs': (s['packs']! as List<Object?>).join(' '),
            },
      ],
      const <(String, String)>[
        ('样式', 'style'),
        ('每包上限', 'max'),
        ('素材包', 'packs'),
      ],
      empty: '没有收素材的样式',
    );
  }
  if (images is! List) return renderCtlJson(data);
  final Object? added = data['added'];
  final String table = renderCtlTable(
    <Map<String, Object?>>[
      for (final Object? i in images)
        if (i is Map) <String, Object?>{'name': i['name'], 'bytes': i['bytes']},
    ],
    const <(String, String)>[('图片', 'name'), ('字节', 'bytes')],
    empty: '包里没有图片',
  );
  return '${data['style']} / ${data['pack']}'
      '${added is List ? ' · 新增 ${added.length} 张' : ''}\n$table';
}

/// 整库识别任务 → 一句话。
String renderMusicScrapeJob(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  if (data['id'] == null) return '还没有跑过整库识别';
  final String status = switch (data['status']) {
    'running' => data['cancelRequested'] == true ? '正在停止' : '识别中',
    'done' => '已完成',
    'cancelled' => '已取消',
    'failed' => '失败',
    _ => '${data['status']}',
  };
  final StringBuffer out = StringBuffer(
    '整库识别 ${data['id']} · $status · ${data['done']}/${data['total']}',
  );
  final Object? report = data['report'];
  if (report is Map) {
    out.write(
      '\n识别 ${report['matched']} · 没找到 ${report['unmatched']} · '
      '失败 ${report['failed']}（共 ${report['total']}）',
    );
  }
  if (data['error'] != null) out.write('\n错误：${data['error']}');
  return out.toString();
}

String _renderSources(Object? data) => renderCtlTable(
  data,
  const <(String, String)>[
    ('id', 'id'),
    ('名称', 'label'),
    ('路径', 'path'),
    ('扫描错误', 'lastScanError'),
  ],
  listKey: 'sources',
  empty: '还没有音乐文件夹（music source-add <path>）',
);

String _renderSourceAdd(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  if (data['added'] != true) return '这个文件夹已经在曲库里：${data['path']}';
  return '已添加音乐文件夹 #${data['id']}：${data['path']}（曲库现有 ${data['tracks']} 首）';
}

String _renderScan(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final String table = renderCtlTable(
    data,
    const <(String, String)>[
      ('id', 'id'),
      ('路径', 'path'),
      ('成功', 'ok'),
      ('错误', 'error'),
    ],
    listKey: 'results',
    empty: '没有音乐文件夹',
  );
  return '$table\n曲库现有 ${data['tracks']} 首';
}

/// 播放器状态 → 人话。
String renderMusicPlayer(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  if (data['active'] != true) return '没有在放音乐';
  final Object? track = data['track'];
  final String title = track is Map
      ? '${track['title']}'
            '${track['artist'] != null ? ' · ${track['artist']}' : ''}'
      : '';
  final Object? queue = data['queue'];
  final int count = queue is List ? queue.length : 0;
  final Object? index = data['index'];
  final String position = _durationText(data['positionMs']);
  final String duration = _durationText(data['durationMs']);
  return '${data['playing'] == true ? '▶ 播放中' : '⏸ 已暂停'}：$title\n'
      '${position.isEmpty ? '' : '$position${duration.isEmpty ? '' : ' / $duration'} · '}'
      '队列 ${index is int ? index + 1 : '?'}/$count';
}
