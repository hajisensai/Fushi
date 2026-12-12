import 'dart:convert';

import 'package:fushi/src/ops/ctl_online_support.dart';
import 'package:fushi/src/media/online/host/online_write_gate.dart';
import 'package:fushi_cli/fushi_cli.dart';

import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/ops/op_task_status.dart';

/// 在线源（扩展仓库 / 扩展 / 在线漫画·小说·视频源 / 发现源）以及同一路由文件里的
/// 播放遥控、顶层导航的操作描述（spec `docs/specs/2026-10-26-ai-operations-agent-design.md`
/// §4、§5.2、D9）。路由在 `ctl_online_routes.dart`；在线源的两个下载队列（漫画章节 /
/// 视频源剧集）与 CLI 小说下载任务归 `op_descriptions_downloads.dart`。
///
/// - 装扩展、更新扩展、添加仓库一律 `confirm: true`（D9）。
/// - 一条路由服务三个生态（`kind`），风险级按最坏的那个生态定。卸载扩展三个生态都
///   保留数据（源偏好 / LNReader 插件存储），撤销 = 从同一仓库重装同一版本并接回；
///   清数据只走 `online.source.clear-data`（irreversible）。
/// - iOS 合规：可用性只认 [StoreRestrictedCapability]。
List<OpDescription> describeOnlineOps(OpDescribeKit kit) {
  final _OnlineUndo u = _OnlineUndo(kit);
  return <OpDescription>[
    // ── 扩展仓库 ──────────────────────────────────────────────────────────
    OpDescription(
      id: 'online.repo.list',
      method: 'GET',
      pattern: '/api/admin/extensions/repos',
      summary:
          'List the extension repositories configured for one ecosystem '
          '(manga = Mihon, anime = Aniyomi, novel = LNReader) with sync errors.',
      params: const <OpParam>[_kind],
    ),
    OpDescription(
      id: 'online.repo.add',
      method: 'POST',
      pattern: '/api/admin/extensions/repos',
      summary:
          'Add an extension repository URL and fetch its catalog. Always asks '
          'the user first. Plain-http Mihon/Aniyomi repositories are only added '
          'after the user explicitly trusts the insecure URL on the confirmation '
          'card. Undo removes the repository again.',
      risk: OpRisk.write,
      confirm: true,
      installsCode: true,
      params: const <OpParam>[
        _kind,
        OpParam.remoteUrl(
          'url',
          description: 'Repository index URL (https preferred).',
          required: true,
        ),
        OpParam.userGate(
          'allowInsecure',
          description: 'User trusted a plain-http repository URL.',
        ),
      ],
      undo: u.repoAddUndo(),
    ),
    OpDescription(
      id: 'online.repo.remove',
      method: 'DELETE',
      pattern: '/api/admin/extensions/repos',
      summary:
          'Remove an extension repository (installed extensions stay installed). '
          'Undo adds the same URL back and re-syncs it.',
      risk: OpRisk.write,
      params: const <OpParam>[
        _kind,
        // 只从已存的仓库表里删一条，不请求它。
        OpParam.storedAddress(
          'url',
          description: 'Repository URL exactly as listed by online.repo.list.',
          required: true,
        ),
        OpParam.userGate('confirm', description: 'Destructive-action consent.'),
      ],
      undo: u.repoRemoveUndo(),
    ),
    OpDescription(
      id: 'online.repo.sync',
      method: 'POST',
      pattern: '/api/admin/extensions/repos/sync',
      summary:
          'Re-fetch every repository catalog of one ecosystem (refreshes the '
          'list of installable extensions and update badges; installs nothing).',
      params: const <OpParam>[_kind],
    ),
    // ── 扩展 ──────────────────────────────────────────────────────────────
    OpDescription(
      id: 'online.extension.list',
      method: 'GET',
      pattern: '/api/admin/extensions',
      summary:
          'List installed extensions (version, enabled, hasUpdate); with '
          'available=true also the installable catalog from the repositories.',
      params: const <OpParam>[
        _kind,
        OpParam.boolean(
          'available',
          description: 'Include the repository catalog (not-yet-installed).',
        ),
        OpParam.string(
          'query',
          description: 'Filter by name or id substring (case-insensitive).',
        ),
        OpParam.string(
          'lang',
          description: 'Filter by language code, e.g. "ja".',
        ),
      ],
    ),
    OpDescription(
      id: 'online.extension.install',
      method: 'POST',
      pattern: '/api/admin/extensions/install',
      summary:
          'Install an extension from a configured repository (third-party code). '
          'Always asks the user first; the card shows name, repository and signer. '
          'A Mihon/Aniyomi extension whose signer is not yet trusted is only '
          'installed when the user explicitly trusts that signer on the card. '
          'Undo uninstalls it (only if it was not installed before).',
      risk: OpRisk.write,
      confirm: true,
      installsCode: true,
      params: const <OpParam>[
        _kind,
        OpParam.string(
          'id',
          description:
              'Extension package name / plugin id from '
              'online.extension.list (available=true).',
          required: true,
        ),
        OpParam.userGate(
          'trustSigner',
          description:
              'User trusted the extension signer (SHA-256 shown on the card).',
        ),
      ],
      undo: u.extensionInstallUndo(),
    ),
    OpDescription(
      id: 'online.extension.update',
      method: 'POST',
      pattern: '/api/admin/extensions/update',
      summary:
          'Update installed extensions that have a newer catalog version (all of '
          'one ecosystem, or just id). Never trusts a changed signer: those land in '
          '"failed". Always asks first; cannot be undone because the previous '
          'version is not kept.',
      risk: OpRisk.irreversible,
      confirm: true,
      installsCode: true,
      params: const <OpParam>[
        _kind,
        OpParam.string(
          'id',
          description: 'Only update this extension id; omit for all updatable.',
        ),
      ],
    ),
    OpDescription(
      id: 'online.extension.remove',
      method: 'DELETE',
      pattern: '/api/admin/extensions/:id',
      summary:
          'Uninstall an extension. Its data (source preferences, LNReader plugin '
          'storage / login state) is kept, so reinstalling picks it up again; to '
          'wipe data use online.source.clear-data. Undo reinstalls the same '
          'version from the same repository.',
      // 路由的 clearData 参数在这里刻意不声明（未声明的参数会被拒）：AI 侧卸载永远
      // 保留数据，所以可撤销；清数据是独立的不可逆操作 online.source.clear-data。
      risk: OpRisk.write,
      undo: u.extensionRemoveUndo(),
      params: const <OpParam>[
        OpParam.string(
          'id',
          description: 'Installed extension id from online.extension.list.',
          required: true,
          inPath: true,
        ),
        _kind,
        OpParam.userGate('confirm', description: 'Destructive-action consent.'),
      ],
    ),
    OpDescription(
      id: 'online.extension.set-enabled',
      method: 'POST',
      pattern: '/api/admin/extensions/:id/enabled',
      summary:
          'Enable or disable an installed extension (disabling hides all of its '
          'sources). Undo restores the previous state.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.string(
          'id',
          description: 'Installed extension id from online.extension.list.',
          required: true,
          inPath: true,
        ),
        _kind,
        OpParam.boolean('enabled', description: 'true = on.', required: true),
      ],
      undo: u.extensionEnabledUndo(),
    ),
    // ── 在线源 ────────────────────────────────────────────────────────────
    OpDescription(
      id: 'online.source.list',
      method: 'GET',
      pattern: '/api/admin/sources',
      summary:
          'List the online sources provided by installed extensions '
          '(id, name, language, enabled, pinned).',
      params: const <OpParam>[_kind],
    ),
    OpDescription(
      id: 'online.source.search',
      method: 'GET',
      pattern: '/api/admin/sources/:sourceId/search',
      summary:
          'Search works in one enabled online source. Returns url/title/cover; '
          'pass url to online.source.get / add / download.',
      params: const <OpParam>[
        _sourceId,
        _kind,
        OpParam.string('q', description: 'Search keywords.', required: true),
        OpParam.integer('page', description: 'Page number, from 1.'),
      ],
    ),
    OpDescription(
      id: 'online.source.get',
      method: 'GET',
      pattern: '/api/admin/sources/:sourceId/work',
      summary:
          'Fetch a work\'s details and chapter / episode list (1-based index, '
          'locked, in-library / downloaded flags; bookKey if already on the shelf).',
      params: const <OpParam>[
        _sourceId,
        _kind,
        // 作品引用：交给已装扩展（安装时用户已确认，D9）按它自己的站点拼请求。
        OpParam.entityRef(
          'url',
          description: 'Work url from online.source.search / browse.',
          required: true,
        ),
      ],
    ),
    OpDescription(
      id: 'online.source.add',
      method: 'POST',
      pattern: '/api/admin/sources/:sourceId/library',
      summary:
          'Add an online work to the bookshelf (manga, novel) or the video library '
          '(anime: one online row per episode). Undo removes a shelf entry it '
          'created as long as it was not opened since (anime cannot be undone).',
      risk: OpRisk.write,
      params: const <OpParam>[
        _sourceId,
        _kind,
        // 作品引用：交给已装扩展（安装时用户已确认，D9）按它自己的站点拼请求。
        OpParam.entityRef(
          'url',
          description: 'Work url from online.source.search / browse.',
          required: true,
        ),
      ],
      undo: u.sourceAddUndo(),
    ),
    OpDescription(
      id: 'online.source.download',
      method: 'POST',
      pattern: '/api/admin/sources/:sourceId/downloads',
      summary:
          'Download chapters / episodes of an online work. manga: adds to shelf and '
          'queues unlocked chapters (returns jobIds, see online.manga-download.list); anime: queues '
          'episodes in the download center (returns taskIds); novel: starts a '
          'whole-book download task (returns task id, see online.task.get). Undo '
          'cancels / removes what was queued and the shelf entry it created.',
      risk: OpRisk.write,
      longRunning: true,
      taskIdOf: opOnlineDownloadTaskIdOf,
      taskStatus: (String id) => opOnlineDownloadTaskStatus(kit, id),
      params: const <OpParam>[
        _sourceId,
        _kind,
        // 作品引用：交给已装扩展（安装时用户已确认，D9）按它自己的站点拼请求。
        OpParam.entityRef(
          'url',
          description: 'Work url from online.source.search / browse.',
          required: true,
        ),
        OpParam.string(
          'chapters',
          description:
              '1-based ranges like "1-10,15,20-"; omit for all chapters / episodes.',
        ),
      ],
      undo: u.sourceDownloadUndo(),
    ),
    OpDescription(
      id: 'online.source.set',
      method: 'POST',
      pattern: '/api/admin/sources/:sourceId/settings',
      summary:
          'Enable / disable or pin / unpin one online source (give at least one). '
          'Undo restores only the source settings changed by this call.',
      risk: OpRisk.write,
      params: const <OpParam>[
        _sourceIdAny,
        _kind,
        OpParam.boolean('enabled', description: 'Source on / off.'),
        OpParam.boolean('pinned', description: 'Pin to the top of the list.'),
      ],
      undo: u.sourceSettingsUndo(),
    ),
    OpDescription(
      id: 'online.source.prefs',
      method: 'GET',
      pattern: '/api/admin/sources/:sourceId/preferences',
      summary:
          'List a Mihon/Aniyomi source\'s preferences (key, kind, current value, '
          'options). Not available for novel plugins.',
      params: const <OpParam>[_sourceIdAny, _kind],
    ),
    OpDescription(
      id: 'online.source.set-pref',
      method: 'POST',
      pattern: '/api/admin/sources/:sourceId/preferences',
      summary:
          'Change one Mihon/Aniyomi source preference, like the source settings '
          'dialog. Undo writes the previous value back.',
      risk: OpRisk.write,
      params: const <OpParam>[
        _sourceIdAny,
        _kind,
        OpParam.string(
          'key',
          description: 'Preference key from online.source.prefs.',
          required: true,
        ),
        OpParam.string(
          'value',
          description:
              'New value: true/false, text, option label / value or "#N" '
              '(1-based), comma-separated list for multi-select.',
          required: true,
        ),
      ],
      undo: u.sourcePreferenceUndo(),
    ),
    OpDescription(
      id: 'online.source.clear-data',
      method: 'DELETE',
      pattern: '/api/admin/sources/:sourceId/data',
      summary:
          'Clear a source\'s stored data: Mihon/Aniyomi runtime data and saved '
          'preferences, LNReader plugin storage (login state / tokens). Cannot be '
          'undone, so the user confirms.',
      risk: OpRisk.irreversible,
      params: const <OpParam>[
        _sourceIdAny,
        _kind,
        OpParam.userGate('confirm', description: 'Destructive-action consent.'),
      ],
    ),
    OpDescription(
      id: 'online.source.filters',
      method: 'GET',
      pattern: '/api/admin/sources/:sourceId/filters',
      summary:
          'List the filters a source supports (Mihon/Aniyomi: apply to search; '
          'LNReader: apply to popular / latest).',
      params: const <OpParam>[_sourceId, _kind],
    ),
    OpDescription(
      id: 'online.source.browse',
      method: 'POST',
      pattern: '/api/admin/sources/:sourceId/browse',
      summary:
          'Browse one page of a source: popular / latest listing, or keyword search, '
          'optionally with filters from online.source.filters.',
      params: const <OpParam>[
        _sourceId,
        _kind,
        OpParam.string(
          'listing',
          description: 'popular or latest (mutually exclusive with query).',
          enumValues: <String>['popular', 'latest'],
        ),
        OpParam.string(
          'query',
          description: 'Keyword search instead of listing.',
        ),
        OpParam.integer('page', description: 'Page number, from 1.'),
        OpParam.object(
          'filters',
          description:
              '{filter name or path: value} from online.source.filters.',
        ),
      ],
    ),
    // ── 发现 ──────────────────────────────────────────────────────────────
    OpDescription(
      id: 'online.discovery.sources',
      method: 'GET',
      pattern: '/api/admin/discovery/sources',
      summary:
          'List discovery sources (resource indexers for books, audiobooks, manga, '
          'games) and whether each is enabled.',
      params: const <OpParam>[_domainOptional],
    ),
    OpDescription(
      id: 'online.discovery.search',
      method: 'GET',
      pattern: '/api/admin/discovery/search',
      summary:
          'Search discovery sources for downloadable resources. Result ids '
          'are opaque and valid for online.discovery.acquire during this app '
          'run only.',
      params: const <OpParam>[
        _domainOptional,
        OpParam.string('q', description: 'Search keywords.', required: true),
        OpParam.string(
          'source',
          description:
              'Only this discovery source id (online.discovery.sources).',
        ),
      ],
    ),
    OpDescription(
      id: 'online.discovery.acquire',
      method: 'POST',
      pattern: '/api/admin/discovery/acquire',
      summary:
          'Download one discovery result through the download center (torrent / '
          'direct link) and import it automatically. May show an in-app dialog. '
          'Cannot be undone (torrents announce to peers; the route returns no task '
          'id), so the user confirms.',
      risk: OpRisk.irreversible,
      needsUi: true,
      params: const <OpParam>[
        OpParam.string(
          'id',
          description: 'Result id from online.discovery.search.',
          required: true,
        ),
      ],
    ),
    // ── 播放遥控 ──────────────────────────────────────────────────────────
    const OpDescription(
      id: 'playback.status',
      method: 'GET',
      pattern: '/api/admin/playback',
      summary:
          'Current playback state of the video player page or the audiobook '
          '(title, playing, position, duration, speed, current cue).',
      params: <OpParam>[_target],
    ),
    OpDescription(
      id: 'playback.control',
      method: 'POST',
      pattern: '/api/admin/playback/control',
      summary:
          'Pause / resume / toggle playback or jump to the next / previous cue. '
          'Undo restores only the affected position or play state.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.string(
          'action',
          description: 'What to do.',
          required: true,
          enumValues: <String>['pause', 'resume', 'toggle', 'next', 'prev'],
        ),
        _target,
      ],
      undo: u.playbackPositionUndo(control: true),
    ),
    OpDescription(
      id: 'playback.seek',
      method: 'POST',
      pattern: '/api/admin/playback/seek',
      summary:
          'Seek to an absolute position in seconds, or relative (+/-) with '
          'relative=true. Undo returns to the previous position.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.number(
          'seconds',
          description: 'Target position (or offset when relative) in seconds.',
          required: true,
        ),
        OpParam.boolean(
          'relative',
          description: 'Treat seconds as an offset from the current position.',
        ),
        _target,
      ],
      undo: u.playbackPositionUndo(control: false),
    ),
    OpDescription(
      id: 'playback.rate',
      method: 'POST',
      pattern: '/api/admin/playback/rate',
      summary:
          'Set the playback speed (0.25–4; video speed is remembered per video). '
          'Undo restores the previous speed.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.number(
          'rate',
          description: 'Speed multiplier 0.25–4.',
          required: true,
        ),
        _target,
      ],
      undo: u.playbackRateUndo(),
    ),
    // ── 顶层导航 ──────────────────────────────────────────────────────────
    const OpDescription(
      id: 'nav.list',
      method: 'GET',
      pattern: '/api/admin/navigation',
      summary:
          'List the top-level pages (home, books, manga, video, music, browse, '
          'dictionaries, srs, games, web, settings), which are available and '
          'which is current.',
    ),
    const OpDescription(
      id: 'nav.go',
      method: 'POST',
      pattern: '/api/admin/navigation',
      summary:
          'Switch the app to a top-level page (pop=true first closes the reader / '
          'player on top). Navigation only; changes no data.',
      params: <OpParam>[
        OpParam.string(
          'page',
          description: 'Page name from nav.list.',
          required: true,
        ),
        OpParam.boolean(
          'pop',
          description: 'Close pages stacked on top (reader, player) first.',
        ),
      ],
    ),
  ];
}

// ── 共用参数 ──────────────────────────────────────────────────────────────

const OpParam _kind = OpParam.string(
  'kind',
  description:
      'Ecosystem: manga (Mihon), anime (Aniyomi video), novel (LNReader).',
  required: true,
  enumValues: <String>['manga', 'anime', 'novel'],
);

const OpParam _sourceId = OpParam.string(
  'sourceId',
  description:
      'Source id from online.source.list (novel: plugin id; manga/anime: source '
      'id, or "<extension package>:<source id>" when ambiguous). Must be enabled.',
  required: true,
  inPath: true,
);

const OpParam _sourceIdAny = OpParam.string(
  'sourceId',
  description:
      'Source id from online.source.list (novel: plugin id; manga/anime: source '
      'id, or "<extension package>:<source id>" when ambiguous).',
  required: true,
  inPath: true,
);

const OpParam _domainOptional = OpParam.string(
  'domain',
  description: 'Content domain; default book.',
  enumValues: <String>['book', 'audiobook', 'manga', 'game'],
);

const OpParam _target = OpParam.string(
  'target',
  description:
      'Which player: video page or audiobook; default auto (video page if open).',
  enumValues: <String>['auto', 'video', 'audiobook'],
);

// ── 私有助手（可能值得提进 OpDescribeKit） ───────────────────────────────

/// 撤销读写时要带的「作用域」：路径参数 + 原调用 body 里的若干字段（如 `kind`）。
/// kit 的 snapshotUndo 只带路径参数，而本域每条路由都靠 body 的 `kind` 选生态。
typedef _Scope = ({Map<String, String> params, Map<String, Object?> body});

List<Map<String, Object?>> _rows(Object? response, String key) {
  final Object? rows = response is Map ? response[key] : null;
  if (rows is! List) return const <Map<String, Object?>>[];
  return <Map<String, Object?>>[
    for (final Object? row in rows)
      if (row is Map) row.cast<String, Object?>(),
  ];
}

Map<String, Object?> _map(Object? raw) =>
    raw is Map ? raw.cast<String, Object?>() : const <String, Object?>{};

String? _show(Object? value) {
  if (value == null) return null;
  final String text = value is String ? value : jsonEncode(value);
  return text.length > 200 ? '${text.substring(0, 200)}…' : text;
}

OpUndoOutcome _failure(CtlFailure failure) => failure.status == 404
    ? OpUndoOutcome.superseded(failure.message)
    : OpUndoOutcome.failed(failure.message ?? failure.code);

class _OnlineUndo {
  _OnlineUndo(this.kit);

  final OpDescribeKit kit;

  ConditionalRestore _guarded(
    Future<OpUndoOutcome> Function(Map<String, Object?>, Set<String>) restore, {
    String? queue,
  }) => ConditionalRestore((Map<String, Object?> payload, Set<String> fields) {
    final Object? rawKind = payload['kind'] ?? _map(payload['body'])['kind'];
    final String key = queue ?? parseOnlineSourceKind('$rawKind').name;
    return onlineWriteGate.runAllReentrant(<String>{
      key,
      if (fields.contains('jobIds') && key == 'manga') 'mangaDownloads',
      if (fields.contains('taskIds') && key == 'anime')
        for (final String id in opUndoStrings(payload['taskIds']))
          'episode:$id',
    }, () => restore(payload, fields));
  });

  /// 带 body 作用域的快照撤销（见 [_Scope]）。撤销前当前值已不是执行结果 →
  /// superseded，不覆盖用户的手动修改。
  OpUndo scopedSnapshot({
    required Set<String> ownedFields,
    required List<String> scope,
    required Future<Object?> Function(_Scope s) read,
    required Future<void> Function(_Scope s, Object? old) write,
    required Object? Function(CtlCall call, Object? result) newValue,
  }) => OpUndo(
    ownedFields: ownedFields,
    capture: (CtlCall call) async {
      final _Scope s = (
        params: Map<String, String>.of(call.params),
        body: <String, Object?>{
          for (final String key in scope)
            if (call.body.containsKey(key)) key: call.body[key],
        },
      );
      return <String, Object?>{
        'params': s.params,
        'body': s.body,
        'old': await read(s),
      };
    },
    record: (CtlCall call, Map<String, Object?> before, Object? result) {
      final Object? after = newValue(call, result);
      return OpUndoRecord(
        payload: <String, Object?>{
          ...before,
          'new': after,
          'changed': <String>[
            for (final String field in ownedFields)
              if (call.body.containsKey(field)) field,
          ],
        },
        before: _show(before['old']),
        after: _show(after),
      );
    },
    restore: _guarded((Map<String, Object?> payload, Set<String> fields) async {
      final _Scope s = (
        params: <String, String>{
          for (final MapEntry<String, Object?> e in _map(
            payload['params'],
          ).entries)
            e.key: '${e.value}',
        },
        body: _map(payload['body']),
      );
      try {
        final Object? current = await read(s);
        if (fields.length > 1) {
          final Map<String, Object?> old = _map(payload['old']);
          final Map<String, Object?> expected = _map(payload['new']);
          final Map<String, Object?> patch = <String, Object?>{};
          final List<String> skipped = <String>[];
          for (final String field in fields) {
            if (payload['changed'] is List &&
                !(payload['changed'] as List).contains(field)) {
              continue;
            }
            if (old[field] is! bool ||
                expected[field] is! bool ||
                old[field] == expected[field]) {
              continue;
            }
            if (_map(current)[field] != expected[field]) {
              skipped.add(field);
            } else {
              patch[field] = old[field];
            }
          }
          if (patch.isNotEmpty) await write(s, patch);
          if (skipped.isEmpty) return const OpUndoOutcome.done();
          return patch.isEmpty
              ? const OpUndoOutcome.superseded()
              : OpUndoOutcome.partial(skipped.join(', '));
        }
        if (!OpDescribeKit.sameJson(current, payload['new'])) {
          return const OpUndoOutcome.superseded();
        }
        if (!OpDescribeKit.sameJson(payload['old'], payload['new'])) {
          await write(s, payload['old']);
        }
        return const OpUndoOutcome.done();
      } on CtlFailure catch (failure) {
        return _failure(failure);
      }
    }),
  );

  Future<List<String>> _repoUrls(Object? kind) async => <String>[
    for (final Map<String, Object?> row in _rows(
      await kit.callRoute(
        'GET',
        '/api/admin/extensions/repos',
        body: <String, Object?>{'kind': kind},
      ),
      'repos',
    ))
      '${row['url']}',
  ];

  /// 只认写入当时登记的规范 URL。旧记录没有该字段时也绝不猜测后来新增的仓库。
  OpUndo repoAddUndo() => OpUndo(
    ownedFields: const <String>{'url'},
    capture: (CtlCall call) async => <String, Object?>{
      'kind': call.body['kind'],
      'url': call.body['url'],
      'before': await _repoUrls(call.body['kind']),
    },
    record: (CtlCall call, Map<String, Object?> before, Object? result) =>
        OpUndoRecord(
          payload: <String, Object?>{
            ...before,
            if (_map(result).containsKey('addedUrl'))
              'addedUrl': _map(result)['addedUrl'],
          },
          after: '${before['url']}',
        ),
    restore: _guarded((Map<String, Object?> payload, Set<String> fields) async {
      final Object? url = payload.containsKey('addedUrl')
          ? payload['addedUrl']
          : payload[fields.single];
      if (url == null || (payload['before'] as List?)?.contains(url) == true) {
        return const OpUndoOutcome.done('repository existed before; kept');
      }
      if (!(await _repoUrls(payload['kind'])).contains(url)) {
        return const OpUndoOutcome.superseded();
      }
      await kit.callRoute(
        'DELETE',
        '/api/admin/extensions/repos',
        body: <String, Object?>{
          'kind': payload['kind'],
          'url': url,
          'confirm': true,
        },
      );
      return const OpUndoOutcome.done();
    }),
  );

  /// 删除仓库的撤销：把同一地址加回去（明文 http 地址当初就被用户信任过，按原
  /// scheme 放行）。仓库此时已在 → superseded。
  OpUndo repoRemoveUndo() => opCustomUndo(
    ownedFields: const <String>{'url'},
    payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
        <String, Object?>{'kind': call.body['kind'], 'url': call.body['url']},
    describe: (Map<String, Object?> payload) => 'removed ${payload['url']}',
    restore: _guarded((Map<String, Object?> payload, Set<String> fields) async {
      final String url = '${payload[fields.single]}';
      if ((await _repoUrls(payload['kind'])).contains(url)) {
        throw CtlFailure.notFound('repository $url is back already');
      }
      await kit.callRoute(
        'POST',
        '/api/admin/extensions/repos',
        body: <String, Object?>{
          'kind': payload['kind'],
          'url': url,
          if (Uri.tryParse(url)?.scheme == 'http') 'allowInsecure': true,
        },
      );
      return const OpUndoOutcome.done();
    }),
  );

  Future<Map<String, Object?>?> _installed(Object? kind, String id) async {
    for (final Map<String, Object?> row in _rows(
      await kit.callRoute(
        'GET',
        '/api/admin/extensions',
        body: <String, Object?>{'kind': kind},
      ),
      'installed',
    )) {
      if ('${row['id']}' == id) return row;
    }
    return null;
  }

  /// 安装的撤销：卸载（保留数据的那条）。执行前已装着（覆盖安装 / 升级）就不卸——
  /// 旧版本取不回来，卸掉反而比执行前更糟。
  OpUndo extensionInstallUndo() => OpUndo(
    ownedFields: const <String>{'id', 'version'},
    capture: (CtlCall call) async {
      final String id = '${call.body['id']}';
      final Map<String, Object?>? row = await _installed(call.body['kind'], id);
      return <String, Object?>{
        'kind': call.body['kind'],
        'id': id,
        'wasInstalled': row != null,
        if (row != null) 'version': row['version'],
      };
    },
    record: (CtlCall call, Map<String, Object?> before, Object? result) =>
        OpUndoRecord(
          payload: <String, Object?>{
            ...before,
            'installedVersion': _map(result)['version'],
          },
          before: before['wasInstalled'] == true
              ? '${before['id']} ${before['version']}'
              : null,
          after: '${before['id']} ${_map(result)['version'] ?? ''}'.trim(),
        ),
    restore: _guarded((Map<String, Object?> payload, Set<String> fields) async {
      if (payload['wasInstalled'] == true) {
        return OpUndoOutcome.failed(
          '${payload['id']} was installed before (version '
          '${payload['version']}); the previous version cannot be restored',
        );
      }
      try {
        final String id = '${payload['id']}';
        final Map<String, Object?>? row = await _installed(payload['kind'], id);
        if (row != null &&
            fields.contains('version') &&
            payload['installedVersion'] != null &&
            row['version'] != payload['installedVersion']) {
          return const OpUndoOutcome.superseded('extension was upgraded');
        }
        if (row == null) {
          return const OpUndoOutcome.superseded('already uninstalled');
        }
        await kit.callRoute(
          'DELETE',
          '/api/admin/extensions/:id',
          params: <String, String>{'id': id},
          body: <String, Object?>{'kind': payload['kind'], 'confirm': true},
        );
        return const OpUndoOutcome.done();
      } on CtlFailure catch (failure) {
        return _failure(failure);
      }
    }),
  );

  /// 卸载的撤销：从同一仓库重装同一版本（数据卸载时保留着，重装即接回），执行前
  /// 是停用的再停回去。执行前从扩展列表（含仓库目录）记下包名 / 来源仓库 / 版本。
  ///
  /// 重装也是「装扩展」，D9 要用户确认：撤销是用户在撤销按钮上点的，这次点击本身
  /// 就是确认，所以这里直接调安装路由、不再出卡片。安装路由唯一的表态参数
  /// `trustSigner` **刻意不给**：该扩展当初装上时签名者已入信任表（卸载不撤销信任），
  /// 同一签名重装照常通过；仓库里换了签名者就让安装路由拒绝、撤销如实报失败——
  /// 撤销点击确认的是「装回原来那个」，不是信任一个新签名者。
  /// 仓库已不提供该扩展、版本变了、或别的仓库会让安装路由选中另一版本 → failed。
  OpUndo extensionRemoveUndo() => OpUndo(
    ownedFields: const <String>{'id', 'version', 'enabled'},
    capture: (CtlCall call) async {
      final Object? kind = call.body['kind'];
      final String id = call.params['id']!;
      final Object? listed = await kit.callRoute(
        'GET',
        '/api/admin/extensions',
        body: <String, Object?>{'kind': kind, 'available': true},
      );
      Map<String, Object?>? row;
      for (final Map<String, Object?> r in _rows(listed, 'installed')) {
        if ('${r['id']}' == id) row = r;
      }
      final String? version = row == null ? null : '${row['version']}';
      String? repo;
      for (final Map<String, Object?> e in _rows(listed, 'available')) {
        if ('${e['id']}' != id || e['repo'] == null) continue;
        if (repo == null || '${e['version']}' == version) repo = '${e['repo']}';
      }
      return <String, Object?>{
        'kind': kind,
        'id': id,
        'version': version,
        'repo': repo,
        'enabled': row?['enabled'] ?? true,
      };
    },
    record: (CtlCall call, Map<String, Object?> before, Object? result) =>
        OpUndoRecord(
          payload: before,
          before: '${before['id']} ${before['version'] ?? ''}'.trim(),
          after: 'uninstalled (data kept)',
        ),
    restore: _guarded((Map<String, Object?> payload, Set<String> fields) async {
      final Object? kind = payload['kind'];
      final String id = '${payload['id']}';
      final String? version = payload['version'] as String?;
      final String? repo = payload['repo'] as String?;
      try {
        if (await _installed(kind, id) != null) {
          return const OpUndoOutcome.superseded('already reinstalled');
        }
        if (repo == null) {
          return OpUndoOutcome.failed(
            '$id was not installed from a configured repository; '
            'reinstall it manually',
          );
        }
        final List<Map<String, Object?>> offers = <Map<String, Object?>>[
          for (final Map<String, Object?> e in _rows(
            await kit.callRoute(
              'GET',
              '/api/admin/extensions',
              body: <String, Object?>{'kind': kind, 'available': true},
            ),
            'available',
          ))
            if ('${e['id']}' == id) e,
        ];
        final Map<String, Object?>? same = offers
            .where((Map<String, Object?> e) => '${e['repo']}' == repo)
            .firstOrNull;
        if (same == null) {
          return OpUndoOutcome.failed(
            'repository $repo no longer offers $id (removed or not synced)',
          );
        }
        // 安装路由不收仓库参数（同包多仓库时自己挑），所以要求它能挑中的只有
        // 这一个版本，才算「从同一仓库装回同一版本」。
        final Set<String> versions = <String>{
          for (final Map<String, Object?> e in offers) '${e['version']}',
        };
        if (version != null &&
            (versions.length != 1 || versions.single != version)) {
          return OpUndoOutcome.failed(
            '$id $version is no longer available (repositories offer '
            '${versions.join(', ')}); reinstall manually if wanted',
          );
        }
        await kit.callRoute(
          'POST',
          '/api/admin/extensions/install',
          body: <String, Object?>{'kind': kind, 'id': id},
        );
        if (fields.contains('enabled') && payload['enabled'] == false) {
          await kit.callRoute(
            'POST',
            '/api/admin/extensions/:id/enabled',
            params: <String, String>{'id': id},
            body: <String, Object?>{'kind': kind, 'enabled': false},
          );
        }
        return const OpUndoOutcome.done();
      } on CtlFailure catch (failure) {
        return OpUndoOutcome.failed(failure.message ?? failure.code);
      }
    }),
  );

  OpUndo extensionEnabledUndo() => scopedSnapshot(
    ownedFields: const <String>{'enabled'},
    scope: const <String>['kind'],
    read: (_Scope s) async {
      final Map<String, Object?>? row = await _installed(
        s.body['kind'],
        s.params['id']!,
      );
      if (row == null) {
        throw CtlFailure.notFound('${s.params['id']} is not installed');
      }
      return row['enabled'];
    },
    write: (_Scope s, Object? old) async {
      await kit.callRoute(
        'POST',
        '/api/admin/extensions/:id/enabled',
        params: s.params,
        body: <String, Object?>{'kind': s.body['kind'], 'enabled': old == true},
      );
    },
    newValue: (CtlCall call, Object? result) =>
        _map(result)['enabled'] ?? call.body['enabled'],
  );

  /// 源列表里的一行（`sourceId` 或 `扩展包名:sourceId`）。
  Future<Map<String, Object?>> _sourceRow(Object? kind, String raw) async {
    for (final Map<String, Object?> row in _rows(
      await kit.callRoute(
        'GET',
        '/api/admin/sources',
        body: <String, Object?>{'kind': kind},
      ),
      'sources',
    )) {
      if ('${row['id']}' == raw || '${row['extension']}:${row['id']}' == raw) {
        return row;
      }
    }
    throw CtlFailure.notFound('source $raw no longer exists');
  }

  OpUndo sourceSettingsUndo() => scopedSnapshot(
    ownedFields: const <String>{'enabled', 'pinned'},
    scope: const <String>['kind'],
    read: (_Scope s) async {
      final Map<String, Object?> row = await _sourceRow(
        s.body['kind'],
        s.params['sourceId']!,
      );
      return <String, Object?>{
        'enabled': (row['sourceEnabled'] ?? row['enabled']) == true,
        'pinned': row['pinned'] == true,
      };
    },
    write: (_Scope s, Object? old) async {
      final Map<String, Object?> value = _map(old);
      await kit.callRoute(
        'POST',
        '/api/admin/sources/:sourceId/settings',
        params: s.params,
        body: <String, Object?>{'kind': s.body['kind'], ...value},
      );
    },
    newValue: (CtlCall call, Object? result) => <String, Object?>{
      'enabled': _map(result)['enabled'] == true,
      'pinned': _map(result)['pinned'] == true,
    },
  );

  static Map<String, Object?>? _preference(Object? response, String key) {
    for (final Map<String, Object?> p in _rows(response, 'preferences')) {
      if ('${p['key']}' == key) {
        if (_looksLikeCredential(p)) {
          throw const CtlFailure.rejected(
            'Credential preferences cannot be recorded',
          );
        }
        return <String, Object?>{'kind': p['kind'], 'value': p['value']};
      }
    }
    return null;
  }

  /// 偏好值 → 设置路由认的文本（list 存的是下标，写回用 `#N`；多选用逗号连）。
  static String _preferenceText(Map<String, Object?> pref) {
    final Object? value = pref['value'];
    switch ('${pref['kind']}') {
      case 'list':
        final int? index = value is int ? value : int.tryParse('$value');
        if (index == null || index < 0) {
          throw const CtlFailure.rejected('previous value was unset');
        }
        return '#${index + 1}';
      case 'multiSelect':
        return value is List
            ? value.map((Object? v) => '$v').join(',')
            : '${value ?? ''}';
      default:
        return '${value ?? ''}';
    }
  }

  OpUndo sourcePreferenceUndo() => scopedSnapshot(
    ownedFields: const <String>{'value'},
    scope: const <String>['kind', 'key'],
    read: (_Scope s) async {
      final String key = '${s.body['key']}';
      final Map<String, Object?>? pref = _preference(
        await kit.callRoute(
          'GET',
          '/api/admin/sources/:sourceId/preferences',
          params: s.params,
          body: <String, Object?>{'kind': s.body['kind']},
        ),
        key,
      );
      if (pref == null) throw CtlFailure.notFound('preference $key is gone');
      return pref;
    },
    write: (_Scope s, Object? old) async {
      await kit.callRoute(
        'POST',
        '/api/admin/sources/:sourceId/preferences',
        params: s.params,
        body: <String, Object?>{
          'kind': s.body['kind'],
          'key': s.body['key'],
          'value': _preferenceText(_map(old)),
        },
      );
    },
    newValue: (CtlCall call, Object? result) =>
        _preference(result, '${call.body['key']}'),
  );

  /// 无插入回执的旧操作无法证明创建过这本书。没有证据时保留条目。
  Future<OpUndoOutcome> _removeCreatedShelfBook(
    Object? bookKey,
    Map<String, Object?> receipt,
  ) async {
    if (receipt['created'] == false) {
      return const OpUndoOutcome.done('no new shelf item; kept');
    }
    final Object? uid = receipt['bookUid'];
    final Object? importedAt = receipt['importedAt'];
    if (bookKey is! String ||
        bookKey.isEmpty ||
        receipt['created'] != true ||
        uid is! String ||
        uid.isEmpty ||
        importedAt is! int) {
      return const OpUndoOutcome.superseded('无法确认本次新建的书籍，已保留');
    }
    final String key = 'book:$bookKey';
    final Object? item = await kit.callRoute(
      'GET',
      '/api/admin/library/items/:key',
      params: <String, String>{'key': key},
    );
    final Object? percent = _map(item)['percent'];
    if (_map(item)['bookUid'] != uid ||
        _map(item)['importedAt'] != importedAt ||
        _map(item)['audiobookKey'] != null ||
        _map(item)['completed'] == true ||
        (percent is num && percent > 0)) {
      return const OpUndoOutcome.superseded('book has changed; kept');
    }
    await kit.callRoute(
      'DELETE',
      '/api/admin/library/items/:key',
      params: <String, String>{'key': key},
      body: <String, Object?>{
        'confirm': true,
        'ifUnread': true,
        'ifImportedAt': importedAt,
        'ifBookUid': uid,
      },
    );
    return const OpUndoOutcome.done();
  }

  OpUndo sourceAddUndo() => OpUndo(
    ownedFields: const <String>{'bookKey'},
    capture: (CtlCall call) async {
      final String kind = parseOnlineSourceKind(call.optString('kind')).name;
      return <String, Object?>{'kind': kind};
    },
    record: (CtlCall call, Map<String, Object?> before, Object? result) =>
        OpUndoRecord(
          payload: <String, Object?>{
            ...before,
            'bookKey': _map(result)['bookKey'],
            'created': _map(result)['created'],
            'bookUid': _map(result)['bookUid'],
            'importedAt': _map(result)['importedAt'],
            'title': _map(result)['title'],
          },
          after: '${_map(result)['title'] ?? ''}',
        ),
    restore: _guarded((Map<String, Object?> payload, Set<String> fields) async {
      if (!fields.contains('bookKey') ||
          !const <String>{'manga', 'novel'}.contains(payload['kind'])) {
        return const OpUndoOutcome.failed(
          'anime episodes added to the video library are not tracked by id; '
          'remove them from the video library',
        );
      }
      try {
        return await _removeCreatedShelfBook(payload['bookKey'], payload);
      } on CtlFailure catch (failure) {
        return _failure(failure);
      }
    }),
  );

  Future<List<String>> _mangaJobIds() async => <String>[
    for (final Map<String, Object?> row in _rows(
      await kit.callRoute('GET', '/api/admin/online/manga-downloads'),
      'jobs',
    ))
      '${row['id']}',
  ];

  /// 下载的撤销，按生态：
  /// - novel：任务还在跑 → 取消；已完成 → 删掉它建的那本书（没被读过）；
  /// - manga：取消 + 删除这次新入队的章节任务（回包的 `jobIds` 里执行前还不存在的
  ///   那些——执行前就在队列里的任务不是这次建的，别的批次后来入队的也不是），
  ///   再删这次新进书架的条目；
  /// - anime：未完成的剧集任务暂停后连 `.part` 放弃；已下完的保留并在消息里说明。
  OpUndo sourceDownloadUndo() => OpUndo(
    ownedFields: const <String>{'bookKey', 'status', 'jobIds', 'taskIds'},
    capture: (CtlCall call) async {
      final String kind = parseOnlineSourceKind(call.optString('kind')).name;
      if (kind != 'manga') return <String, Object?>{'kind': kind};
      return <String, Object?>{
        'kind': kind,
        'jobsBefore': await _mangaJobIds(),
      };
    },
    record: (CtlCall call, Map<String, Object?> before, Object? result) {
      final Map<String, Object?> r = _map(result);
      return OpUndoRecord(
        payload: <String, Object?>{
          ...before,
          'bookKey': r['bookKey'],
          'created': r['created'],
          'bookUid': r['bookUid'],
          'importedAt': r['importedAt'],
          'jobIds': r['jobIds'],
          'jobCreatedAt': r['jobCreatedAt'],
          'taskId': r['id'],
          'taskIds': r['taskIds'],
        },
        after: '${r['title'] ?? ''}',
      );
    },
    restore: _guarded((Map<String, Object?> payload, Set<String> fields) async {
      try {
        if (!fields.contains('status')) return const OpUndoOutcome.superseded();
        switch ('${payload['kind']}') {
          case 'novel':
            return await _revertNovelDownload('${payload['taskId']}');
          case 'manga':
            return await _revertMangaDownload(payload);
          default:
            return await _revertEpisodeDownloads(<String>[
              for (final Object? id
                  in payload['taskIds'] as List? ?? const <Object?>[])
                '$id',
            ]);
        }
      } on CtlFailure catch (failure) {
        return _failure(failure);
      }
    }),
  );

  Future<OpUndoOutcome> _revertNovelDownload(String taskId) async {
    final Map<String, Object?> task = _map(
      await kit.callRoute(
        'GET',
        '/api/admin/online/tasks/:id',
        params: <String, String>{'id': taskId},
      ),
    );
    switch ('${task['status']}') {
      case 'running':
        await kit.callRoute(
          'POST',
          '/api/admin/online/tasks/:id/cancel',
          params: <String, String>{'id': taskId},
        );
        return const OpUndoOutcome.done('cancel requested');
      case 'done':
        return _removeCreatedShelfBook(task['resultKey'], task);
      default:
        return const OpUndoOutcome.done();
    }
  }

  Future<OpUndoOutcome> _revertMangaDownload(
    Map<String, Object?> payload,
  ) async {
    final String? bookKey = payload['bookKey'] as String?;
    final Set<String> before = <String>{
      for (final Object? id
          in payload['jobsBefore'] as List? ?? const <Object?>[])
        '$id',
    };
    final Set<String>? queuedHere = (payload['jobIds'] as List?)
        ?.map((Object? id) => '$id')
        .toSet();
    if (queuedHere == null) {
      return const OpUndoOutcome.superseded('无法确认本次入队的任务');
    }
    final Map<String, Object?> created = _map(payload['jobCreatedAt']);
    bool changed = false;
    for (final Map<String, Object?> job in _rows(
      await kit.callRoute(
        'GET',
        '/api/admin/online/manga-downloads',
        body: <String, Object?>{'book': bookKey},
      ),
      'jobs',
    )) {
      final String id = '${job['id']}';
      if (before.contains(id)) continue;
      if (!queuedHere.contains(id)) continue;
      if (created.containsKey(id) && created[id] != job['createdAt']) {
        changed = true;
        continue;
      }
      final Map<String, String> params = <String, String>{'id': id};
      if (job['status'] == 'queued' || job['status'] == 'running') {
        await kit.callRoute(
          'POST',
          '/api/admin/online/manga-downloads/:id/cancel',
          params: params,
        );
      }
      await kit.callRoute(
        'DELETE',
        '/api/admin/online/manga-downloads/:id',
        params: params,
        body: const <String, Object?>{'confirm': true},
      );
    }
    if (changed) return const OpUndoOutcome.partial('同名任务已被替换，保留新任务及书架条目');
    return _removeCreatedShelfBook(bookKey, payload);
  }

  Future<OpUndoOutcome> _revertEpisodeDownloads(List<String> ids) async {
    final List<String> kept = <String>[];
    for (final String id in ids) {
      final Map<String, String> params = <String, String>{'id': id};
      Map<String, Object?> task;
      try {
        task = _map(
          await kit.callRoute(
            'GET',
            '/api/admin/online/episode-downloads/:id',
            params: params,
          ),
        );
      } on CtlFailure catch (failure) {
        if (failure.status == 404) continue;
        rethrow;
      }
      if (task['status'] == 'completed') {
        kept.add('${task['title'] ?? id}');
        continue;
      }
      if (task['canPause'] == true) {
        await kit.callRoute(
          'POST',
          '/api/admin/online/episode-downloads/:id/pause',
          params: params,
        );
      }
      await kit.callRoute(
        'DELETE',
        '/api/admin/online/episode-downloads/:id',
        params: params,
        body: const <String, Object?>{
          'confirm': true,
          'deleteFiles': true,
          'unfinishedOnly': true,
        },
      );
    }
    return kept.isEmpty
        ? const OpUndoOutcome.done()
        : OpUndoOutcome.done('already downloaded, kept: ${kept.join(', ')}');
  }

  // ── 播放 ────────────────────────────────────────────────────────────────

  Future<Map<String, Object?>> _playback(Object? target) async => _map(
    await kit.callRoute(
      'GET',
      '/api/admin/playback',
      body: <String, Object?>{if (target != null) 'target': target},
    ),
  );

  static Map<String, Object?> _playbackGuard(
    Map<String, Object?> status,
    String field,
  ) => <String, Object?>{
    'kind': status['kind'],
    'bookUid': status['bookUid'],
    'bookKey': status['bookKey'],
    field: status[field],
  };

  /// 播放器身份：视频看 bookUid，有声书看 bookKey。
  static String _identity(Map<String, Object?> status) =>
      '${status['kind']}:${status['bookUid'] ?? status['bookKey'] ?? ''}';

  /// 控制 / 跳转的撤销：回到执行前的位置与播放状态。换了视频 / 书 → superseded。
  OpUndo playbackPositionUndo({required bool control}) => OpUndo(
    aroundRun: (Future<Object?> Function() run, Map<String, Object?> before) =>
        onlineWriteGate.runReentrant('playback', run),
    ownedFields: control
        ? const <String>{'positionMs', 'playing'}
        : const <String>{'positionMs'},
    capture: (CtlCall call) async => <String, Object?>{
      'status': await _playback(call.body['target']),
    },
    record: (CtlCall call, Map<String, Object?> before, Object? result) {
      final Map<String, Object?> status = _map(before['status']);
      return OpUndoRecord(
        payload: <String, Object?>{
          ...before,
          'field':
              control &&
                  !const <String>{'next', 'prev'}.contains(call.body['action'])
              ? 'playing'
              : 'positionMs',
          'new': <String, Object?>{
            'positionMs': _map(result)['positionMs'],
            'playing': _map(result)['playing'],
          },
        },
        before: '${status['positionMs']} ms',
        after: '${_map(result)['positionMs']} ms',
      );
    },
    restore: _guarded((Map<String, Object?> payload, Set<String> fields) async {
      final Map<String, Object?> old = _map(payload['status']);
      if (old['active'] != true || old['positionMs'] is! num) {
        return const OpUndoOutcome.failed('nothing was playing');
      }
      try {
        final String target = '${old['kind']}';
        final Map<String, Object?> now = await _playback(target);
        if (now['active'] != true || _identity(now) != _identity(old)) {
          return const OpUndoOutcome.superseded('a different item is playing');
        }
        final String field = '${payload['field']}';
        if (!fields.contains(field) ||
            _map(payload['new'])[field] != now[field]) {
          return const OpUndoOutcome.superseded();
        }
        if (now[field] == old[field]) return const OpUndoOutcome.done();
        if (field == 'positionMs') {
          await kit.callRoute(
            'POST',
            '/api/admin/playback/seek',
            body: <String, Object?>{
              'target': target,
              'expected': _playbackGuard(now, field),
              'seconds': (old['positionMs']! as num) / 1000,
            },
          );
        } else {
          await kit.callRoute(
            'POST',
            '/api/admin/playback/control',
            body: <String, Object?>{
              'target': target,
              'expected': _playbackGuard(now, field),
              'action': old['playing'] == true ? 'resume' : 'pause',
            },
          );
        }
        return const OpUndoOutcome.done();
      } on CtlFailure catch (failure) {
        return failure.status == 409
            ? OpUndoOutcome.superseded(failure.message)
            : _failure(failure);
      }
    }, queue: 'playback'),
  );

  OpUndo playbackRateUndo() => OpUndo(
    aroundRun: (Future<Object?> Function() run, Map<String, Object?> before) =>
        onlineWriteGate.runReentrant('playback', run),
    ownedFields: const <String>{'speed'},
    capture: (CtlCall call) async => <String, Object?>{
      'status': await _playback(call.body['target']),
    },
    record: (CtlCall call, Map<String, Object?> before, Object? result) =>
        OpUndoRecord(
          payload: <String, Object?>{...before, 'new': _map(result)['speed']},
          before: '${_map(before['status'])['speed']}x',
          after: '${_map(result)['speed']}x',
        ),
    restore: _guarded((Map<String, Object?> payload, Set<String> fields) async {
      final Map<String, Object?> old = _map(payload['status']);
      if (old['active'] != true || old['speed'] is! num) {
        return const OpUndoOutcome.failed('nothing was playing');
      }
      try {
        final String target = '${old['kind']}';
        final Map<String, Object?> now = await _playback(target);
        if (now['active'] != true ||
            _identity(now) != _identity(old) ||
            !OpDescribeKit.sameJson(now[fields.single], payload['new'])) {
          return const OpUndoOutcome.superseded();
        }
        await kit.callRoute(
          'POST',
          '/api/admin/playback/rate',
          body: <String, Object?>{
            'target': target,
            'rate': old['speed'],
            'expected': _playbackGuard(now, fields.single),
          },
        );
        return const OpUndoOutcome.done();
      } on CtlFailure catch (failure) {
        return failure.status == 409
            ? OpUndoOutcome.superseded(failure.message)
            : _failure(failure);
      }
    }, queue: 'playback'),
  );
}

/// 源偏好看起来是凭据（标题 / 键名带 password / token / 密码…）。
bool _looksLikeCredential(
  Map<String, Object?> pref,
) => <Object?>[pref['key'], pref['title']].any(
  (Object? v) =>
      v is String &&
      RegExp(
        r'(password|passwd|api[ _-]?key|token|secret|cookie|credential|密码|密碼|パスワード|トークン)',
        caseSensitive: false,
      ).hasMatch(v),
);
