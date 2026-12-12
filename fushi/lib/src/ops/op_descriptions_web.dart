import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_web_core/fushi_web_core.dart' show AdblockSetting;

import 'package:fushi/src/ops/ctl_web_routes.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/web_adblock/web_adblock_service.dart';
import 'package:fushi/src/web_browser/data/web_browser_store.dart';
import 'package:fushi/src/web_browser/data/web_browser_store_provider.dart';

/// 内置浏览器（书签 / 历史 / 打开网址）与网页广告拦截的操作描述（spec §4）。
///
/// 撤销由书签存储和原生广告拦截核心在写入边界判冲突：
/// - 加书签 / 文件夹 = 删掉刚建的那一项（之后被改过、或文件夹里又放了东西 = superseded）；
/// - 改书签（标题 / 网址 / 移动 / 排序）= 只写回操作改动的字段；
/// - 删书签 / 文件夹 = 按执行前抓的整棵子树重建回原父目录、原顺序（保留本机 id）；之后同一
///   网址又被加回书签 = superseded；
/// - 广告拦截总开关 / 订阅列表 / 白名单（整份设置、加一个、删一个站点）= 快照写回。
///
/// irreversible：打开网址会向站点发送请求，清除浏览历史（按时间范围或按条）——store 没有恢复历史的入口，记一次
/// 访问只会把次数从 1 重新数起。
///
/// read：「立即更新」过滤列表只刷新列表缓存、重编引擎，
/// 不改开关 / 订阅 / 白名单这些用户设置。
List<OpDescription> describeWebOps(
  OpDescribeKit kit, {
  WebAdblockCtlPort Function()? adblock,
}) {
  return <OpDescription>[
    ..._describeBrowserOps(kit),
    ..._describeBookmarkOps(kit),
    ..._describeAdblockOps(
      adblock ??
          () => ServiceWebAdblockPort(
            kit.context.ref.read(webAdblockServiceProvider),
          ),
    ),
  ];
}

const String _root = '/api/admin/web';
const String _bookmarks = '$_root/bookmarks';
const String _adblock = '$_root/adblock';

List<OpDescription> _describeBrowserOps(OpDescribeKit kit) => <OpDescription>[
  OpDescription(
    id: 'web.open',
    method: 'POST',
    pattern: '$_root/open',
    summary:
        'Open a web address in the built-in browser (full-screen page; brings '
        'the main window forward). Text that is not an address is searched '
        'with the current search engine. Navigation only: the page content is '
        'not returned. Loading an address sends a request to that site, which '
        'cannot be taken back, so the user confirms the address first.',
    // 浏览器立即请求模型给的地址（路径 / query 里可以夹带模型看到的任何数据），
    // 这一下出站撤销不了：按 spec §5.2「把数据发给已指派 LLM 以外的第三方」定成
    // irreversible，确认卡片写明地址、用户点了才打开。
    risk: OpRisk.irreversible,
    params: const <OpParam>[
      OpParam.remoteUrl(
        'url',
        description: 'Address (https://…, example.com) or search words.',
        required: true,
      ),
    ],
  ),
  OpDescription(
    id: 'web.history.list',
    method: 'GET',
    pattern: '$_root/history',
    summary: 'Browsing history, most recent first.',
    params: const <OpParam>[
      OpParam.string('search', description: 'Filter by title / address.'),
      OpParam.integer('limit', description: 'Max rows (default 50).'),
      OpParam.integer('offset', description: 'Skip this many rows.'),
    ],
  ),
  OpDescription(
    id: 'web.history.clear',
    method: 'POST',
    pattern: '$_root/history/clear',
    summary:
        'Delete browsing history: everything in a time range, or the given '
        'entries. Cannot be undone.',
    risk: OpRisk.irreversible,
    params: <OpParam>[
      OpParam.string(
        'range',
        description: 'Time range to clear (give range or ids).',
        enumValues: kWebCtlClearRanges.keys.toList(growable: false),
      ),
      const OpParam.stringList(
        'ids',
        description: 'History entry ids from web.history.list.',
      ),
      const OpParam.userGate(
        'confirm',
        description: 'User confirmed deleting the history.',
      ),
    ],
  ),
];

// ── 书签 ──────────────────────────────────────────────────────────────────

const OpParam _bookmarkIdParam = OpParam.string(
  'id',
  description: 'Bookmark / folder id from web.bookmark.list.',
  required: true,
  inPath: true,
);

/// 全部书签与文件夹（扁平，带 parentId / 同级 index）。
Future<List<Map<String, Object?>>> _allBookmarks(OpDescribeKit kit) async {
  final Object? raw = await kit.callRoute(
    'GET',
    _bookmarks,
    body: const <String, Object?>{'recursive': true},
  );
  final Object? rows = raw is Map ? raw['bookmarks'] : null;
  return <Map<String, Object?>>[
    if (rows is List)
      for (final Object? row in rows)
        if (row is Map)
          <String, Object?>{
            for (final MapEntry<Object?, Object?> e in row.entries)
              '${e.key}': e.value,
          },
  ];
}

Map<String, Object?>? _byId(List<Map<String, Object?>> rows, Object? id) {
  for (final Map<String, Object?> row in rows) {
    if ('${row['id']}' == '$id') return row;
  }
  return null;
}

/// 撤销比对用的投影：标题、网址、父目录、同级顺序。
Map<String, Object?> _bookmarkState(Map<String, Object?>? row) => row == null
    ? const <String, Object?>{}
    : <String, Object?>{
        'title': row['title'],
        'url': row['url'],
        'parentId': row['parentId'] == null ? null : '${row['parentId']}',
        'index': row['index'] is num ? (row['index'] as num).toInt() : null,
      };

WebBrowserBookmark _storedBookmark(Map<String, Object?> row) =>
    WebBrowserBookmark(
      id: row['id']! as int,
      title: row['title']! as String,
      url: row['url'] == null ? null : Uri.parse(row['url']! as String),
      parentId: row['parentId'] as int?,
      position: row['index']! as int,
      createdAt: DateTime.fromMillisecondsSinceEpoch(row['createdAt']! as int),
    );

WebBrowserStore _bookmarkStore(OpDescribeKit kit) {
  final OpAvailability gate = kit.route('GET', _bookmarks).listedAvailability();
  if (!gate.isAvailable) throw gate.toDirectFailure();
  return kit.context.ref.read(webBrowserStoreProvider);
}

OpUndoAroundRun _bookmarkTransaction(OpDescribeKit kit) =>
    (Future<Object?> Function() run, Map<String, Object?> before) =>
        kit.context.ref.read(webBrowserStoreProvider).bookmarkTransaction(run);

ConditionalRestore _bookmarkRestore(OpDescribeKit kit, {required bool added}) =>
    ConditionalRestore((
      Map<String, Object?> payload,
      Set<String> fields,
    ) async {
      final Object? rawId = added
          ? payload['id']
          : (payload['params'] as Map?)?['id'];
      final int? id = int.tryParse('$rawId');
      final Object? expected = payload[added ? 'state' : 'new'];
      final Object? previous = payload['old'];
      if (id == null || expected is! Map || (!added && previous is! Map)) {
        return const OpUndoOutcome.failed('没有快照');
      }
      final bool restored = await _bookmarkStore(kit).restoreBookmarkIfCurrent(
        id,
        ownedFields: fields,
        expected: expected.cast<String, Object?>(),
        previous: added ? null : (previous as Map).cast<String, Object?>(),
      );
      return restored
          ? const OpUndoOutcome.done()
          : const OpUndoOutcome.superseded();
    });

List<OpDescription> _describeBookmarkOps(OpDescribeKit kit) => <OpDescription>[
  OpDescription(
    id: 'web.bookmark.list',
    method: 'GET',
    pattern: _bookmarks,
    summary:
        'Bookmarks and folders of one folder (default: root), in their order; '
        'recursive=true lists the whole tree flat with parentId.',
    params: const <OpParam>[
      OpParam.integer('folder', description: 'Folder id (omit for root).'),
      OpParam.boolean('recursive', description: 'Whole tree, flat.'),
    ],
  ),
  OpDescription(
    id: 'web.bookmark.add',
    method: 'POST',
    pattern: _bookmarks,
    summary:
        'Add a bookmark (or a folder with type=folder) at the end of a folder. '
        'Undo deletes it.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'type',
        description: 'What to add (default bookmark).',
        enumValues: <String>['bookmark', 'folder'],
      ),
      // 只存书签，不打开；打开要经 web.open（先确认）或用户自己点。
      OpParam.storedAddress(
        'url',
        description: 'Address (bookmark only; required for bookmarks).',
      ),
      OpParam.string(
        'title',
        description: 'Title (required for folders; bookmark default: host).',
      ),
      OpParam.integer('parent', description: 'Folder id (omit for root).'),
    ],
    undo: opCustomUndo(
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          <String, Object?>{
            'id': result is Map ? result['id'] : null,
            'state': _bookmarkState(
              result is Map ? result.cast<String, Object?>() : null,
            ),
          },
      describe: (Map<String, Object?> p) => 'bookmark ${p['id']}',
      ownedFields: const <String>{'title', 'url', 'parentId'},
      aroundRun: _bookmarkTransaction(kit),
      restore: _bookmarkRestore(kit, added: true),
    ),
  ),
  OpDescription(
    id: 'web.bookmark.update',
    method: 'PUT',
    pattern: '$_bookmarks/:id',
    summary:
        'Edit a bookmark / folder: rename, change address, move to another '
        'folder (parent) or to root (root=true), or reorder (index in its '
        'folder, 0-based). Undo restores the previous values.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _bookmarkIdParam,
      OpParam.string('title', description: 'New title.'),
      OpParam.storedAddress(
        'url',
        description: 'New address (bookmarks only).',
      ),
      OpParam.integer('parent', description: 'Move into this folder id.'),
      OpParam.boolean('root', description: 'Move to the root folder.'),
      OpParam.integer(
        'index',
        description: 'New position among its siblings (0-based).',
      ),
    ],
    undo: kit.snapshotUndo(
      read: (Map<String, String> params) async =>
          _bookmarkState(_byId(await _allBookmarks(kit), params['id'])),
      ownedFields: const <String>{'title', 'url', 'parentId', 'index'},
      aroundRun: _bookmarkTransaction(kit),
      restore: _bookmarkRestore(kit, added: false),
      newValue: (CtlCall call, Object? result) =>
          _bookmarkState(result is Map ? result.cast<String, Object?>() : null),
    ),
  ),
  OpDescription(
    id: 'web.bookmark.delete',
    method: 'DELETE',
    pattern: '$_bookmarks/:id',
    summary:
        'Delete a bookmark, or a folder with everything in it. Undo recreates '
        'it (and its contents) in the same place.',
    risk: OpRisk.write,
    params: const <OpParam>[
      _bookmarkIdParam,
      OpParam.userGate(
        'confirm',
        description: 'User confirmed deleting a non-empty folder.',
      ),
    ],
    undo: opCustomUndo(
      capture: (CtlCall call) async {
        final List<Map<String, Object?>> rows = await _allBookmarks(kit);
        final String id = call.params['id'] ?? '';
        // 子树：自己 + 全部子孙（rows 是深度优先，按 parentId 链收集）。
        final Set<String> ids = <String>{id};
        final List<Map<String, Object?>> subtree = <Map<String, Object?>>[];
        for (final Map<String, Object?> row in rows) {
          if ('${row['id']}' == id || ids.contains('${row['parentId']}')) {
            ids.add('${row['id']}');
            subtree.add(row);
          }
        }
        final Object? url = _byId(subtree, id)?['url'];
        return <String, Object?>{
          'id': id,
          'subtree': subtree,
          if (url != null)
            'existingSameUrl': <int>[
              for (final Map<String, Object?> row in rows)
                if (row['url'] == url && '${row['id']}' != id)
                  row['id']! as int,
            ],
        };
      },
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          before,
      describe: (Map<String, Object?> p) => 'bookmark ${p['id']}',
      ownedFields: const <String>{'subtree'},
      aroundRun: _bookmarkTransaction(kit),
      restore: ConditionalRestore((
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        final List<Map<String, Object?>> subtree = <Map<String, Object?>>[
          for (final Object? row
              in (payload[fields.single] as List? ?? const []))
            if (row is Map) row.cast<String, Object?>(),
        ];
        final Map<String, Object?>? node = _byId(subtree, payload['id']);
        if (node == null) return const OpUndoOutcome.failed('没有快照');
        final BookmarkRestore snapshot = BookmarkRestore(
          subtree.map(_storedBookmark).toList(),
          (payload['existingSameUrl'] as List? ?? const <int>[])
              .cast<int>()
              .toSet(),
        );
        final BookmarkRestoreResult result = await _bookmarkStore(
          kit,
        ).restoreBookmarks(snapshot);
        return switch (result) {
          BookmarkRestoreResult.restored => const OpUndoOutcome.done(),
          BookmarkRestoreResult.superseded => const OpUndoOutcome.superseded(),
          BookmarkRestoreResult.missingParent => const OpUndoOutcome.failed(
            '原来的父文件夹已不存在',
          ),
        };
      }),
    ),
  ),
];

// ── 广告拦截 ──────────────────────────────────────────────────────────────

OpUndo _adblockUndo(
  WebAdblockCtlPort Function() port,
  AdblockSetting setting,
) => OpUndo(
  ownedFields: <String>{setting.name},
  record: (CtlCall call, Map<String, Object?> before, Object? result) {
    final WebAdblockWriteResult write = result! as WebAdblockWriteResult;
    return OpUndoRecord(
      payload: <String, Object?>{
        'params': call.params,
        'old': write.previous,
        'new': write.expected,
      },
      before: '${write.previous}',
      after: '${write.expected}',
    );
  },
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    final AdblockSetting field = AdblockSetting.values.byName(fields.single);
    final bool restored = await port().restoreIfCurrent(
      field,
      listId: (payload['params'] as Map?)?['id'] as String?,
      expected: payload['new']!,
      previous: payload['old']!,
    );
    return restored
        ? const OpUndoOutcome.done()
        : const OpUndoOutcome.superseded();
  }),
);

List<OpDescription> _describeAdblockOps(
  WebAdblockCtlPort Function() port,
) => <OpDescription>[
  const OpDescription(
    id: 'web.adblock.status',
    method: 'GET',
    pattern: _adblock,
    summary:
        'Web ad blocking: master switch, engine status, the built-in filter '
        'lists (subscribed or not, last update) and the allowlisted sites.',
  ),
  OpDescription(
    id: 'web.adblock.enable',
    method: 'POST',
    pattern: '$_adblock/enabled',
    summary:
        'Turn web ad blocking on / off (turning on also syncs the filter '
        'lists). Undo restores the previous switch.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.boolean(
        'enabled',
        description: 'true = on, false = off.',
        required: true,
      ),
    ],
    undo: _adblockUndo(port, AdblockSetting.enabled),
  ),
  OpDescription(
    id: 'web.adblock.list.set',
    method: 'POST',
    pattern: '$_adblock/lists/:id',
    summary:
        'Subscribe / unsubscribe a built-in filter list (ids from '
        'web.adblock.status). The engine catches up in the background. Undo '
        'restores the previous subscription.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'id',
        description: 'Filter list id.',
        required: true,
        inPath: true,
      ),
      OpParam.boolean(
        'enabled',
        description: 'true = subscribe, false = unsubscribe.',
        required: true,
      ),
    ],
    undo: _adblockUndo(port, AdblockSetting.listEnabled),
  ),
  const OpDescription(
    id: 'web.adblock.update',
    method: 'POST',
    pattern: '$_adblock/update',
    summary:
        'Update now: re-download / re-check every subscribed filter list and '
        'rebuild the engine. Refreshes cached lists only; changes no '
        'settings.',
  ),
  OpDescription(
    id: 'web.adblock.allowlist.set',
    method: 'PUT',
    pattern: '$_adblock/allowlist',
    summary:
        'Replace the whole allowlist text (sites where ads are not blocked; '
        'separated by commas / spaces). Undo restores the previous text.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.string(
        'allowlist',
        description: 'Allowlist text, e.g. "example.com, example.org".',
        required: true,
      ),
    ],
    undo: _adblockUndo(port, AdblockSetting.allowlist),
  ),
  OpDescription(
    id: 'web.adblock.allowlist.add',
    method: 'POST',
    pattern: '$_adblock/allowlist',
    summary:
        'Allow ads on one more site (and its subdomains). Undo restores the '
        'previous allowlist.',
    risk: OpRisk.write,
    params: const <OpParam>[
      // 只进广告拦截白名单文本，不请求它。
      OpParam.storedAddress(
        'host',
        description: 'Site, e.g. example.com.',
        required: true,
      ),
    ],
    undo: _adblockUndo(port, AdblockSetting.allowlist),
  ),
  OpDescription(
    id: 'web.adblock.allowlist.remove',
    method: 'DELETE',
    pattern: '$_adblock/allowlist/:host',
    summary:
        'Stop allowing ads on a site (host as listed in allowlistHosts). Undo '
        'restores the previous allowlist.',
    risk: OpRisk.write,
    params: const <OpParam>[
      OpParam.storedAddress(
        'host',
        description: 'Allowlisted host from web.adblock.status.',
        required: true,
        inPath: true,
      ),
    ],
    undo: _adblockUndo(port, AdblockSetting.allowlist),
  ),
];
