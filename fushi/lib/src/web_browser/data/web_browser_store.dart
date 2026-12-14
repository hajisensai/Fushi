import 'dart:async';

import 'package:flutter/foundation.dart';

/// 浏览器持久化数据的唯一入口（历史、书签及文件夹、标签页会话、最近关闭、下载记录）。
///
/// 浏览页与历史 / 书签 / 下载页只认这个接口；Drift 实现是 `DriftWebBrowserStore`
/// （新表在 `fushi_core`），测试用 `MemoryWebBrowserStore`。
/// 无痕标签页的任何数据都不进这里。
abstract interface class WebBrowserStore implements Listenable {
  // ── 历史 ──────────────────────────────────────────────────────────
  /// 记一次访问（同 url 合并：更新标题、访问次数 +1、lastVisitedAt）。
  Future<void> recordVisit({required Uri url, required String title});

  /// 按最近访问倒序；[query] 非空时按标题 / 地址过滤（统一归一化匹配）。
  Future<List<WebBrowserHistoryEntry>> history({
    String query = '',
    int limit = 200,
    int offset = 0,
  });

  Future<void> deleteHistory(Iterable<int> ids);

  /// [since] 为 null = 全部清空。
  Future<void> clearHistory({DateTime? since});

  // ── 书签 ──────────────────────────────────────────────────────────
  /// [parentId] 为 null = 根目录。按 position 排序，文件夹与书签混排。
  Future<List<WebBrowserBookmark>> bookmarks({int? parentId});

  /// 正向抓取快照与写入、反向核对与还原都在存储的同一个写入边界内完成。
  Future<T> bookmarkTransaction<T>(Future<T> Function() action);

  Future<WebBrowserBookmark?> bookmarkById(int id);

  /// 全部书签（不含文件夹），地址栏联想用。
  Future<List<WebBrowserBookmark>> allBookmarks();

  Future<WebBrowserBookmark?> bookmarkForUrl(Uri url);
  Future<int> addBookmark({
    required String title,
    required Uri url,
    int? parentId,
  });
  Future<int> addFolder({required String title, int? parentId});

  /// 只改显式传入的字段：[parentId] 为 null = 不改父目录；要移到根目录传
  /// [moveToRoot] = true。换父目录且没给 [position] 时排到新目录末尾；给了
  /// [position] 时把同级重新编号成 0..n-1、本条落在该下标（拖动排序）。
  /// 不允许把文件夹移进它自己或其子孙（静默忽略）。
  Future<void> updateBookmark(
    int id, {
    String? title,
    Uri? url,
    int? parentId,
    int? position,
    bool moveToRoot = false,
  });

  /// 删文件夹连同其下全部内容。
  Future<void> deleteBookmark(int id);

  /// 本机撤销删除。整棵树原子恢复，保留本机 id，让更早的操作仍能找到原节点。
  Future<BookmarkRestoreResult> restoreBookmarks(BookmarkRestore snapshot);

  // ── 标签页会话 ─────────────────────────────────────────────────────
  /// 整份覆盖（非无痕标签页，按顺序）。
  Future<void> saveSession(WebBrowserSession session);
  Future<WebBrowserSession?> loadSession();

  /// 最近关闭（最多保留 25 条，最新在前）。
  Future<void> pushClosedTab(WebBrowserClosedTab tab);
  Future<WebBrowserClosedTab?> popClosedTab();
  Future<List<WebBrowserClosedTab>> closedTabs();

  // ── 下载记录 ─────────────────────────────────────────────────────
  Future<int> addDownload(WebBrowserDownload download);
  Future<void> updateDownload(
    int id, {
    int? receivedBytes,
    int? totalBytes,
    WebBrowserDownloadState? state,
    String? savedPath,
  });

  /// 最新开始的在前。
  Future<List<WebBrowserDownload>> downloads();
  Future<void> deleteDownload(int id);
}

/// 提交后再通知，避免监听者继承事务并改掉尚未记账的结果。
mixin BookmarkNotifications on ChangeNotifier {
  final Object _batchKey = Object();

  Future<T> batchBookmarks<T>(
    Future<T> Function() action,
    VoidCallback notify,
  ) async {
    final _BookmarkBatch batch = _BookmarkBatch();
    final T result = await runZoned(
      action,
      zoneValues: <Object, Object>{_batchKey: batch},
    );
    if (batch.changed) notify();
    return result;
  }

  void bookmarkChanged(VoidCallback notify) {
    final Object? batch = Zone.current[_batchKey];
    if (batch is _BookmarkBatch) {
      batch.changed = true;
    } else {
      notify();
    }
  }
}

final class _BookmarkBatch {
  bool changed = false;
}

/// 新增的撤销只允许删掉未改动且没有子项的节点。编辑的撤销只拥有实际改变的字段，
/// 其中父目录和同级下标构成一个位置，必须成对比较和还原。
extension ConditionalBookmarkRestore on WebBrowserStore {
  Future<bool> restoreBookmarkIfCurrent(
    int id, {
    required Set<String> ownedFields,
    required Map<String, Object?> expected,
    Map<String, Object?>? previous,
  }) => bookmarkTransaction(() async {
    final WebBrowserBookmark? current = await bookmarkById(id);
    if (current == null) return false;
    final Set<String> changed = <String>{
      for (final String field in ownedFields)
        if (previous == null || previous[field] != expected[field]) field,
    };
    final bool move =
        previous != null &&
        (changed.contains('parentId') || changed.contains('index'));
    if (move) changed.addAll(<String>{'parentId', 'index'});
    final Map<String, Object?> state = <String, Object?>{
      'title': current.title,
      'url': current.url?.toString(),
      'parentId': current.parentId?.toString(),
      if (move)
        'index': (await bookmarks(
          parentId: current.parentId,
        )).indexWhere((WebBrowserBookmark b) => b.id == id),
    };
    for (final String field in changed) {
      if (!state.containsKey(field) ||
          !expected.containsKey(field) ||
          state[field] != expected[field]) {
        return false;
      }
    }
    if (previous == null) {
      if ((await bookmarks(parentId: id)).isNotEmpty) return false;
      await deleteBookmark(id);
      return true;
    }
    if (changed.isEmpty) return true;
    final int? parent = move && previous['parentId'] != null
        ? int.parse('${previous['parentId']}')
        : null;
    // 原目录可能已被删除，或移动到了待还原节点下。不能让存储静默忽略移动后报成功。
    final Set<int> visited = <int>{id};
    int? cursor = parent;
    while (cursor != null) {
      if (!visited.add(cursor)) return false;
      final WebBrowserBookmark? folder = await bookmarkById(cursor);
      if (folder == null || !folder.isFolder) return false;
      cursor = folder.parentId;
    }
    await updateBookmark(
      id,
      title: changed.contains('title') ? previous['title']! as String : null,
      url: changed.contains('url')
          ? Uri.parse(previous['url']! as String)
          : null,
      parentId: parent,
      moveToRoot: move && parent == null,
      position: move ? previous['index']! as int : null,
    );
    return true;
  });
}

enum BookmarkRestoreResult { restored, superseded, missingParent }

/// [tree] 按先父后子排列，position 为原来的同级下标。
/// 保留删除前已存在的同网址条目，只有后来新增的同址书签才会阻止重复恢复。
class BookmarkRestore {
  const BookmarkRestore(this.tree, this.existingSameUrl);

  final List<WebBrowserBookmark> tree;
  final Set<int> existingSameUrl;

  BookmarkRestoreResult? conflict(Iterable<WebBrowserBookmark> current) {
    final WebBrowserBookmark root = tree.first;
    final Set<int> restoring = tree.map((WebBrowserBookmark b) => b.id).toSet();
    bool parentFound = root.parentId == null;
    for (final WebBrowserBookmark b in current) {
      if (restoring.contains(b.id) ||
          (root.url != null &&
              b.url == root.url &&
              !existingSameUrl.contains(b.id))) {
        return BookmarkRestoreResult.superseded;
      }
      if (b.id == root.parentId && b.isFolder) parentFound = true;
    }
    return parentFound ? null : BookmarkRestoreResult.missingParent;
  }
}

@immutable
class WebBrowserHistoryEntry {
  const WebBrowserHistoryEntry({
    required this.id,
    required this.url,
    required this.title,
    required this.lastVisitedAt,
    required this.visitCount,
  });

  final int id;
  final Uri url;
  final String title;
  final DateTime lastVisitedAt;
  final int visitCount;
}

@immutable
class WebBrowserBookmark {
  const WebBrowserBookmark({
    required this.id,
    required this.title,
    required this.url,
    required this.parentId,
    required this.position,
    required this.createdAt,
  });

  final int id;
  final String title;

  /// null = 文件夹。
  final Uri? url;
  final int? parentId;
  final int position;
  final DateTime createdAt;

  bool get isFolder => url == null;
}

@immutable
class WebBrowserSessionTab {
  const WebBrowserSessionTab({
    required this.id,
    required this.url,
    required this.title,
  });

  final String id;
  final Uri url;
  final String title;
}

@immutable
class WebBrowserSession {
  const WebBrowserSession({required this.tabs, required this.activeTabId});

  final List<WebBrowserSessionTab> tabs;
  final String? activeTabId;
}

@immutable
class WebBrowserClosedTab {
  const WebBrowserClosedTab({
    required this.url,
    required this.title,
    required this.closedAt,
    required this.index,
  });

  final Uri url;
  final String title;
  final DateTime closedAt;

  /// 关闭时在标签列表里的位置（恢复时尽量放回原位）。
  final int index;
}

enum WebBrowserDownloadState { running, completed, failed, cancelled }

@immutable
class WebBrowserDownload {
  const WebBrowserDownload({
    required this.id,
    required this.url,
    required this.fileName,
    required this.startedAt,
    this.mimeType,
    this.totalBytes,
    this.receivedBytes = 0,
    this.state = WebBrowserDownloadState.running,
    this.savedPath,
  });

  /// 新建时传 0，由 store 分配。
  final int id;
  final Uri url;
  final String fileName;
  final DateTime startedAt;
  final String? mimeType;
  final int? totalBytes;
  final int receivedBytes;
  final WebBrowserDownloadState state;
  final String? savedPath;
}
