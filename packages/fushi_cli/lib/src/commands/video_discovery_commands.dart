import 'package:args/args.dart';

import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/specs/video_discovery_ops.dart';

/// 视频发现「搜作品 → 搜资源（种子）→ 入队下载」的命令（拍板台 q0otHl9KCO）。声明在
/// [VideoDiscoveryOps]，app 侧实现见 `fushi/lib/src/ops/ctl_video_discovery_routes.dart`。
///
/// 同一组操作有两个入口：
/// - `video discover / resources / get`（[videoDiscoveryCommands]，不限分类）；
/// - `anime search / torrents / get`（[animeCommandGroups]，「下载动画」对话框的口径：
///   搜番固定 `category=anime`）。
///
/// 入队交给下载管线，任务出现在下载中心：`dl get <jobId>` 看进度，`dl cancel <jobId>`
/// 撤回（`dl rm <jobId> --yes` 连任务一起删）。
const List<CtlCommandSpec> videoDiscoveryCommands = <CtlCommandSpec>[
  CtlCommandSpec(
    name: 'discover',
    summary: '在视频发现源里搜作品（结果 id 用于 video resources）',
    usage: '<关键词...>',
    configure: _configureDiscover,
    op: VideoDiscoveryOps.search,
    call: _callDiscover,
    render: renderVideoDiscoverResult,
  ),
  CtlCommandSpec(
    name: 'resources',
    summary: '为发现到的作品搜下载资源（结果 id 用于 video get）',
    usage: '<作品结果 id>',
    configure: configureVideoResourceFilters,
    op: VideoDiscoveryOps.resources,
    call: callVideoResources,
    render: renderVideoResources,
  ),
  CtlCommandSpec(
    name: 'get',
    summary: '把一条资源交给下载管线（完成后自动入库，dl get <jobId> 看进度）',
    usage: '<资源结果 id>',
    configure: configureVideoAcquire,
    op: VideoDiscoveryOps.acquire,
    call: callVideoAcquire,
    render: renderVideoAcquired,
  ),
];

/// `fushi_cli anime …`：用 CLI 补番（搜番 → 列种子 → 交给下载管线）。与 `video discover /
/// resources / get` 是同一组操作，搜番固定动画分类。
const List<CtlCommandGroup> animeCommandGroups = <CtlCommandGroup>[
  CtlCommandGroup(
    name: 'anime',
    summary: '补番：搜番 → 列种子（集数 / 合集 / 做种 / 字幕组）→ 交给下载管线（dl cancel 撤回）',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'search',
        summary: '搜番（发现源的动画分类；结果 id 用于 anime torrents）',
        usage: '<关键词...>',
        configure: _configurePage,
        op: VideoDiscoveryOps.search,
        call: _callAnimeSearch,
        render: renderVideoDiscoverResult,
      ),
      CtlCommandSpec(
        name: 'torrents',
        summary:
            '列这部番的种子（--episode 只看含该集的、--pack batch|single；结果 id 用于 anime get）',
        usage: '<番结果 id>',
        configure: configureVideoResourceFilters,
        op: VideoDiscoveryOps.resources,
        call: callVideoResources,
        render: renderVideoResources,
      ),
      CtlCommandSpec(
        name: 'get',
        summary: '把选中的种子交给下载管线（下完自动入库；dl get <jobId> 看进度，dl cancel <jobId> 撤回）',
        usage: '<种子结果 id>',
        configure: configureVideoAcquire,
        op: VideoDiscoveryOps.acquire,
        call: callVideoAcquire,
        render: renderVideoAcquired,
      ),
    ],
  ),
];

// ── 搜作品 ───────────────────────────────────────────────────────────────

void _configurePage(ArgParser parser) {
  parser.addOption('page', help: '页码（从 1 开始）');
}

void _configureDiscover(ArgParser parser) {
  _configurePage(parser);
  parser.addOption('category', help: 'anime | tv | movie（缺省不限）');
}

int? _page(CtlCommandContext context) =>
    context.intOptionFor('page', VideoDiscoveryOps.searchPage);

CtlOpCall _callDiscover(CtlCommandContext context) {
  final String query = context.joinedRest(0, '关键词');
  final String? category = context.option('category')?.toLowerCase();
  if (category != null && !VideoDiscoveryOps.categories.contains(category)) {
    throw CtlUsageError('--category 只能是 anime | tv | movie：$category');
  }
  return CtlOpCall(
    args: <String, Object?>{
      VideoDiscoveryOps.searchQuery.name: query,
      VideoDiscoveryOps.searchCategory.name: category,
      VideoDiscoveryOps.searchPage.name: _page(context),
    },
  );
}

CtlOpCall _callAnimeSearch(CtlCommandContext context) => CtlOpCall(
  args: <String, Object?>{
    VideoDiscoveryOps.searchQuery.name: context.joinedRest(0, '关键词'),
    VideoDiscoveryOps.searchCategory.name: 'anime',
    VideoDiscoveryOps.searchPage.name: _page(context),
  },
);

String _failures(Object? data) {
  if (data is! Map || data['failures'] is! List) return '';
  return <String>[
    for (final Object? f in data['failures'] as List<Object?>)
      if (f is Map) '  来源失败 ${f['source']}: ${f['message']}',
  ].join('\n');
}

String _withFailures(String table, Object? data) {
  final String failures = _failures(data);
  return failures.isEmpty ? table : '$table\n$failures';
}

String renderVideoDiscoverResult(Object? data) => _withFailures(
  renderCtlTable(
    data,
    const <(String, String)>[
      ('id', 'id'),
      ('标题', 'title'),
      ('原名', 'originalTitle'),
      ('年份', 'year'),
      ('类型', 'kind'),
      ('资料源', 'provider'),
    ],
    listKey: 'works',
    empty: '没有结果',
  ),
  data,
);

// ── 搜资源 ───────────────────────────────────────────────────────────────

void configureVideoResourceFilters(ArgParser parser) {
  parser
    ..addOption('query', abbr: 'q', help: '资源搜索词（缺省用作品的首选检索词）')
    ..addOption('episode', help: '只看含这一集的（单集、覆盖它的合集 / 整季包、标题没写集号的）')
    ..addOption('pack', help: 'batch = 只看合集 / 整季包，single = 只看单集，all（缺省）');
}

CtlOpCall callVideoResources(CtlCommandContext context) {
  final int? episode = context.intOptionFor(
    'episode',
    VideoDiscoveryOps.resourcesEpisode,
  );
  final String? pack = context.option('pack')?.toLowerCase();
  if (pack != null && !VideoDiscoveryOps.packScopes.contains(pack)) {
    throw CtlUsageError('--pack 只能是 all | batch | single：$pack');
  }
  return CtlOpCall(
    pathArgs: <String, String>{
      VideoDiscoveryOps.workId.name: context.positional(0, '作品结果 id'),
    },
    args: <String, Object?>{
      VideoDiscoveryOps.resourcesQuery.name: context.option('query'),
      VideoDiscoveryOps.resourcesEpisode.name: episode,
      VideoDiscoveryOps.resourcesPack.name: pack,
    },
  );
}

/// 集数身份的一格：单集 `07`、区间 `01-12`、整季包 `整季` / `整季(13)`、判不出 `-`。
String videoResourceEpisodesLabel(Object? episodes) {
  if (episodes is! Map) return '';
  String two(Object? n) => '$n'.padLeft(2, '0');
  return switch (episodes['kind']) {
    'single' => two(episodes['episode']),
    'range' => '${two(episodes['from'])}-${two(episodes['to'])}',
    'season' => episodes['count'] == null ? '整季' : '整季(${episodes['count']})',
    _ => '-',
  };
}

String renderVideoResources(Object? data) {
  // 表格只认扁平字段：把集数身份折成一格、标记折成一格。
  final Object? rows = data is Map
      ? <String, Object?>{
          ...Map<String, Object?>.from(data),
          'resources': <Object?>[
            if (data['resources'] case final List<Object?> list)
              for (final Object? r in list)
                if (r is Map)
                  <String, Object?>{
                    ...Map<String, Object?>.from(r),
                    'episodesLabel': videoResourceEpisodesLabel(r['episodes']),
                    'flags': <String>[
                      if (r['trusted'] == true) '可信',
                      if (r['remake'] == true) '转载',
                      if (r['burnedInSubtitles'] == true) '硬字幕',
                      if (r['dubOnly'] == true) '仅配音',
                    ].join(' '),
                  },
          ],
        }
      : data;
  final String table = renderCtlTable(
    rows,
    const <(String, String)>[
      ('id', 'id'),
      ('标题', 'title'),
      ('集数', 'episodesLabel'),
      ('大小', 'size'),
      ('做种', 'seeders'),
      ('分辨率', 'resolution'),
      ('字幕组', 'group'),
      ('标记', 'flags'),
      ('来源', 'provider'),
    ],
    listKey: 'resources',
    empty: '没有资源',
  );
  final String head = data is Map
      ? '${data['title']} · 搜索「${data['query']}」'
            '${data['filteredOut'] is int ? '（筛掉 ${data['filteredOut']} 条）' : ''}\n'
      : '';
  return _withFailures('$head$table', data);
}

// ── 入队 ─────────────────────────────────────────────────────────────────

void configureVideoAcquire(ArgParser parser) {
  parser
    ..addOption('source', help: '落地的受管视频来源 id（缺省用下载设置里的默认来源）')
    ..addOption(
      'subtitles',
      help: '字幕策略：none | bestEffort | required（缺省 bestEffort）',
    );
}

CtlOpCall callVideoAcquire(CtlCommandContext context) {
  final String id = context.positional(0, '资源结果 id');
  final int? source = context.intOption('source');
  final String? raw = context.option('subtitles');
  // 声明里的枚举大小写敏感；命令行照旧不分大小写，发出去换成声明里的写法。
  final String? subtitles = raw == null
      ? null
      : VideoDiscoveryOps.subtitlePolicies.firstWhere(
          (String p) => p.toLowerCase() == raw.trim().toLowerCase(),
          orElse: () => throw CtlUsageError(
            '--subtitles 只能是 none | bestEffort | required：$raw',
          ),
        );
  return CtlOpCall(
    args: <String, Object?>{
      VideoDiscoveryOps.resourceId.name: id,
      VideoDiscoveryOps.acquireSourceId.name: source,
      VideoDiscoveryOps.acquireSubtitles.name: subtitles,
    },
  );
}

String renderVideoAcquired(Object? data) => data is Map
    ? '已入队：${data['title']} → ${data['source']}，任务 ${data['jobId']}'
          '（fushi_cli dl get ${data['jobId']} 查看进度，'
          'fushi_cli dl cancel ${data['jobId']} 撤回）'
    : '完成';
