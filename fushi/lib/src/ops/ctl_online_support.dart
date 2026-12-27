/// online 域控制通道路由的纯函数与进程内小账本（与 UI / AppModel 无关，便于单测）。
///
/// - [parseOnlineSourceKind]：`--kind manga|anime|novel` 的解析；
/// - [parseCtlIndexRanges]：`--chapters 1-10,15,20-` 的解析；
/// - [CtlOnlineTaskRegistry]：CLI 发起、没有现成下载中心承载的长任务（LNReader 整本下载）；
/// - [homeTabFromCtlName] / [kCtlNavigationNames]：`nav go <页面>` 的名字表；
/// - [resolveCtlPlaybackTarget]：`play --target video|audiobook` 的选择。
library;

import 'package:fushi_core/fushi_core.dart'
    show FushiDatabase, EpubBookRow, LibraryInsertCapture;
import 'package:fushi_cli/fushi_cli.dart'
    show CtlFailure, ProcessLocalId, ProcessLocalTable;

import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/media/online/host/online_source_session.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/models/home_tab.dart';

/// `--kind manga|anime|novel` 的解析：`manga`（别名 `comic`）/ `anime`（别名
/// `video`）/ `novel`（别名 `book`）；缺省按 [fallback]。
///
/// 内容域本身是 [OnlineSourceKind]（与「浏览」模块同一个枚举），这里只管 CLI 别名。
OnlineSourceKind parseOnlineSourceKind(
  String? raw, {
  OnlineSourceKind? fallback,
}) {
  final String value = (raw ?? '').trim().toLowerCase();
  switch (value) {
    case 'manga' || 'comic':
      return OnlineSourceKind.manga;
    case 'anime' || 'video':
      return OnlineSourceKind.anime;
    case 'novel' || 'book' || 'books':
      return OnlineSourceKind.novel;
    case '':
      if (fallback != null) return fallback;
      throw const CtlFailure.badRequest('kind 缺失（manga | anime | novel）');
  }
  throw CtlFailure.badRequest('未知 kind：$raw（manga | anime | novel）');
}

/// 解析 1 起的序号范围（`1-10,15,20-`），返回去重升序的 0 起下标。
///
/// [total] 是可选项总数：`20-` 表示 20 到末尾；越界的序号抛 400，而不是静默丢掉——
/// 「我要 1-10 章」被悄悄截成 1-8 章比报错更糟。null / 空串 = 全部。
List<int> parseCtlIndexRanges(String? spec, int total) {
  final String text = (spec ?? '').trim();
  if (text.isEmpty || text == 'all' || text == '*') {
    return List<int>.generate(total, (int i) => i);
  }
  final Set<int> picked = <int>{};
  for (final String part in text.split(',')) {
    final String token = part.trim();
    if (token.isEmpty) continue;
    final RegExpMatch? match = RegExp(
      r'^(\d+)?\s*(-)?\s*(\d+)?$',
    ).firstMatch(token);
    if (match == null || (match.group(1) == null && match.group(3) == null)) {
      throw CtlFailure.badRequest('无法解析范围：$token');
    }
    final bool isRange = match.group(2) != null;
    final int start = int.tryParse(match.group(1) ?? '') ?? 1;
    final int end = isRange
        ? int.tryParse(match.group(3) ?? '') ?? total
        : start;
    if (!isRange && match.group(3) != null) {
      throw CtlFailure.badRequest('无法解析范围：$token');
    }
    if (start < 1 || end < start || end > total) {
      throw CtlFailure.badRequest('范围 $token 越界（共 $total 项）');
    }
    for (int i = start; i <= end; i++) {
      picked.add(i - 1);
    }
  }
  if (picked.isEmpty) throw CtlFailure.badRequest('范围为空：$text');
  return picked.toList()..sort();
}

/// 仅本次实际插行的回执可用于撤销。复用已有书、修复缺失文件和刷新章节都不算新建。
/// 书架列表会折叠配对字幕书，不能从列表缺少某个 key 推断本次新建。
typedef OnlineShelfWrite<T> = ({T result, Map<String, Object?> receipt});

Future<OnlineShelfWrite<T>> captureOnlineShelfWrite<T>(
  FushiDatabase db,
  Future<T> Function() write,
  String Function(T result) keyOf,
) async {
  final Map<String, ({String uid, int importedAt})> inserted =
      <String, ({String uid, int importedAt})>{};
  final T result = await LibraryInsertCapture.run<T>(db, write, (
    Object row,
  ) async {
    if (row is EpubBookRow) {
      inserted[row.bookKey] = (uid: row.uid, importedAt: row.importedAt);
    }
  });
  final ({String uid, int importedAt})? created = inserted[keyOf(result)];
  return (
    result: result,
    receipt: <String, Object?>{
      'created': created != null,
      if (created != null) ...<String, Object?>{
        'bookUid': created.uid,
        'importedAt': created.importedAt,
      },
    },
  );
}

/// 一个 CLI 发起的后台任务的快照。
class CtlOnlineTask {
  CtlOnlineTask({
    required this.id,
    required this.kind,
    required this.title,
    required this.total,
    required this.createdAt,
  });

  final ProcessLocalId id;
  final String kind;
  final String title;
  final int total;
  final int createdAt;

  /// `running` / `done` / `failed` / `cancelled`。
  String status = 'running';
  int done = 0;
  String? error;

  /// 完成后的产物（如入库书的 bookKey）。
  String? resultKey;
  Map<String, Object?>? _bookReceipt;
  int? finishedAt;

  /// CLI 请求了取消；任务在下一个检查点（章节之间）停下并转为 `cancelled`。
  bool cancelRequested = false;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id.value,
    'kind': kind,
    'title': title,
    'status': status,
    'done': done,
    'total': total,
    if (error != null) 'error': error,
    if (resultKey != null) 'resultKey': resultKey,
    ...?_bookReceipt,
    if (cancelRequested && status == 'running') 'cancelRequested': true,
    'createdAt': createdAt,
    if (finishedAt != null) 'finishedAt': finishedAt,
  };
}

/// CLI 发起的长任务账本（进程内，app 重启即清空）。
///
/// 只承载**没有现成下载中心**的任务：漫画章节进漫画下载队列、视频剧集进 app 级
/// 下载管理器，那两类在各自的下载中心里可见可控，不在这里重复登记。
class CtlOnlineTaskRegistry {
  CtlOnlineTaskRegistry({int Function()? clock, this.maxFinished = 50})
    : _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  static final CtlOnlineTaskRegistry instance = CtlOnlineTaskRegistry();

  final int Function() _clock;

  /// 保留的已结束任务条数上限（运行中的不计、不淘汰）。
  final int maxFinished;
  late final ProcessLocalTable<CtlOnlineTask> _tasks =
      ProcessLocalTable<CtlOnlineTask>(
        't',
        capacity: maxFinished,
        evictable: (CtlOnlineTask task) => task.status != 'running',
      );

  List<CtlOnlineTask> get tasks =>
      List<CtlOnlineTask>.unmodifiable(_tasks.values);

  CtlOnlineTask? byId(String id) => _tasks[id];

  CtlOnlineTask start({
    required String kind,
    required String title,
    required int total,
  }) {
    return _tasks.add(
      (ProcessLocalId id) => CtlOnlineTask(
        id: id,
        kind: kind,
        title: title,
        total: total,
        createdAt: _clock(),
      ),
    );
  }

  /// 请求取消运行中的任务；已结束的任务抛 409，没有这个任务抛 404。
  CtlOnlineTask cancel(String id) {
    final CtlOnlineTask? task = byId(id);
    if (task == null) throw CtlFailure.notFound('没有这个任务：$id');
    if (task.status != 'running') {
      throw CtlFailure.conflict('任务 $id 已结束（${task.status}）');
    }
    task.cancelRequested = true;
    return task;
  }

  void finish(
    CtlOnlineTask task, {
    required String status,
    String? error,
    String? resultKey,
    Map<String, Object?>? bookReceipt,
  }) {
    task
      ..status = status
      ..error = error
      ..resultKey = resultKey
      .._bookReceipt = bookReceipt
      ..finishedAt = _clock();
    _tasks.prune();
  }
}

/// `nav go` 接受的页面名 → 顶层页签（含别名）。
const Map<String, HomeTab> kCtlNavigationNames = <String, HomeTab>{
  'home': HomeTab.home,
  'dashboard': HomeTab.home,
  'books': HomeTab.books,
  'book': HomeTab.books,
  'library': HomeTab.books,
  'manga': HomeTab.manga,
  'video': HomeTab.video,
  'videos': HomeTab.video,
  'music': HomeTab.music,
  'games': HomeTab.games,
  'game': HomeTab.games,
  'browse': HomeTab.browse,
  'downloads': HomeTab.browse,
  'dictionaries': HomeTab.dictionaries,
  'dictionary': HomeTab.dictionaries,
  'dict': HomeTab.dictionaries,
  'lookup': HomeTab.dictionaries,
  'srs': HomeTab.srs,
  'review': HomeTab.srs,
  'web': HomeTab.web,
  'browser-extension': HomeTab.web,
  'extension': HomeTab.web,
  'settings': HomeTab.settings,
};

/// 页签的规范名（[kCtlNavigationNames] 里与枚举同名或首选的那个）。
String ctlNavigationName(HomeTab tab) => switch (tab) {
  HomeTab.home => 'home',
  HomeTab.books => 'books',
  HomeTab.manga => 'manga',
  HomeTab.video => 'video',
  HomeTab.music => 'music',
  HomeTab.browse => 'browse',
  HomeTab.dictionaries => 'dictionaries',
  HomeTab.srs => 'srs',
  HomeTab.games => 'games',
  HomeTab.web => 'web',
  HomeTab.settings => 'settings',
};

/// 解析 `nav go` 的页面名；未知名抛 400 并列出可用名。
HomeTab homeTabFromCtlName(String raw) {
  final HomeTab? tab = kCtlNavigationNames[raw.trim().toLowerCase()];
  if (tab == null) {
    throw CtlFailure.badRequest(
      '未知页面：$raw（可用：${HomeTab.values.map(ctlNavigationName).join(' / ')}）',
    );
  }
  return tab;
}

/// `play` 命令遥控的播放器种类。
enum CtlPlaybackTarget {
  /// 视频播放页（`videoPlaybackRemotes` 登记的最上层那页）。
  video,

  /// 进程级有声书会话（`AudiobookSessionHost.audiobookSession`）。
  audiobook,
}

/// 选出 `play` 要控制的播放器：
///
/// - [requested] 为 `video` / `audiobook` 时照办（不管那边在不在，由调用方报「没有」）；
/// - 缺省 / `auto`：有视频页登记（[hasVideo]，视频页开着就盖在有声书之上）→ 视频；
///   否则有有声书会话 → 有声书；都没有 → null。
///
/// 未知取值抛 [CtlFailure.badRequest]。
CtlPlaybackTarget? resolveCtlPlaybackTarget({
  required String? requested,
  required bool hasVideo,
  required bool hasAudiobook,
}) {
  final String value = (requested ?? '').trim().toLowerCase();
  switch (value) {
    case '' || 'auto':
      if (hasVideo) return CtlPlaybackTarget.video;
      if (hasAudiobook) return CtlPlaybackTarget.audiobook;
      return null;
    case 'video':
      return CtlPlaybackTarget.video;
    case 'audiobook' || 'audio':
      return CtlPlaybackTarget.audiobook;
    default:
      throw CtlFailure.badRequest('未知 target：$requested（video | audiobook）');
  }
}

/// 视频页遥控状态的应答形状（与有声书那份同字段，`kind: video`，身份键是 `bookUid`）。
/// [snapshot] 为 null = 视频页已打开但控制器还没就绪（`ready: false`）。
Map<String, Object?> ctlVideoPlaybackJson(VideoPlaybackSnapshot? snapshot) {
  if (snapshot == null) {
    return <String, Object?>{'active': true, 'kind': 'video', 'ready': false};
  }
  return <String, Object?>{
    'active': true,
    'kind': 'video',
    'ready': true,
    'bookUid': snapshot.bookUid,
    'title': snapshot.title,
    'playing': snapshot.playing,
    'positionMs': snapshot.positionMs,
    'durationMs': snapshot.durationMs,
    'speed': snapshot.speed,
    'cue': snapshot.cue,
    if (snapshot.volume != null) 'volume': snapshot.volume,
    if (snapshot.audioTrackId != null) 'audioTrack': snapshot.audioTrackId,
    if (snapshot.subtitleSource != null) 'subtitle': snapshot.subtitleSource,
    if (snapshot.secondarySubtitleSource != null)
      'secondarySubtitle': snapshot.secondarySubtitleSource,
  };
}

/// 源浏览 / 搜索结果的一页条目（地址是源内的身份键）。
List<Map<String, Object?>> ctlOnlineItemsJson<T>(
  OnlineSourceSession<T> session,
  List<T> items,
) => <Map<String, Object?>>[
  for (final T item in items)
    <String, Object?>{
      'url': session.keyOf(item),
      'title': session.titleOf(item),
      'cover': session.coverOf(item),
    },
];
