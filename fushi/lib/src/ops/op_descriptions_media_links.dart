import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi/src/ops/op_database_restore.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/ops/ctl_media_links_routes.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/ops/op_descriptions_library.dart' show opUndoDisplay;

/// 作品图谱（跨媒体关联建议的接受 / 拒绝）与人物的操作描述（spec §4）。
///
/// 撤销一律走数据层的**对称方法**，不删用户数据：
/// - 接受建议 → `unconfirmMediaLink` 退回建议；
/// - 「不相关」→ `restoreMediaLinkSuggestion` 清墓碑恢复成建议；
/// - 关联作品 / 移除关联 → `restoreMediaLinkSnapshot` 把这一行恢复成执行前的快照
///   （执行前没有这一行就写墓碑，不删行）；
/// - 查找相关作品 → `discardMediaLinkSuggestion` 删掉这轮刚写入、用户还没处理过的
///   建议（不写墓碑，下次推断仍可再提）；`revertAiMediaLink` 撤回这轮 AI 直接生效、
///   用户还没确认 / 否决的连接：凭空新建的写墓碑（已同步出去的副本不会被拉回来，
///   这一对也不再自动连），把已有建议升成生效的退回那条建议；
/// - 确认 / 否决同一人 → `restoreManualPersonBridge` 把这一对的手动桥恢复成执行前
///   （执行前没有就删掉）。
/// 执行后用户又处理过（确认 / 否决 / 改判）的，撤销报 superseded、不覆盖。
List<OpDescription> describeMediaLinksOps(OpDescribeKit kit) {
  return <OpDescription>[
    const OpDescription(
      id: 'links.candidates',
      method: 'GET',
      pattern: kMediaLinkCandidatesCtlRoot,
      summary:
          'Find local library items of one kind by title, to get the '
          '<kind>:<key> endpoint that links.add / links.list need.',
      params: <OpParam>[
        OpParam.string(
          'kind',
          description: 'Item kind to search.',
          required: true,
          enumValues: <String>[
            'book',
            'audiobook',
            'video_collection',
            'video_episode',
            'game',
            'music_album',
            'music_track',
          ],
        ),
        OpParam.string('search', description: 'Title keyword.'),
        OpParam.integer('limit', description: 'Max rows; default 50.'),
      ],
    ),
    const OpDescription(
      id: 'links.list',
      method: 'GET',
      pattern: '$kMediaLinksCtlRoot/:endpoint',
      summary:
          'List cross-media links of one library item (original work, '
          'adaptations, game, theme songs…): confirmed links and pending '
          'suggestions with their source, confidence and reason.',
      params: <OpParam>[
        _endpointParam,
        OpParam.string(
          'state',
          description: 'Filter; default all.',
          enumValues: <String>['all', 'confirmed', 'suggested'],
        ),
      ],
    ),
    OpDescription(
      id: 'links.accept',
      method: 'POST',
      pattern: '$kMediaLinksCtlRoot/:endpoint/accept',
      summary:
          'Accept a suggested link of an item (it then shows as a fact in '
          '"same work").',
      risk: OpRisk.write,
      params: _pickParams,
      undo: _linkUndo(
        kit,
        (FushiDatabase db, MediaLinkId id) => db.unconfirmMediaLink(id),
        verb: 'unconfirm',
      ),
    ),
    OpDescription(
      id: 'links.reject',
      method: 'POST',
      pattern: '$kMediaLinksCtlRoot/:endpoint/reject',
      summary:
          'Mark a suggested link as unrelated (it will not be suggested '
          'again). Two items with no link at all can be marked too: they '
          'are never suggested or sent to an AI again.',
      risk: OpRisk.write,
      params: _pickParams,
      undo: _linkUndo(
        kit,
        (FushiDatabase db, MediaLinkId id) => db.restoreMediaLinkSuggestion(id),
        inverseCreated: (FushiDatabase db, MediaLinkId id, int writtenAt) =>
            db.undoMediaLinkVeto(id, writtenAt: writtenAt),
        verb: 'restore',
      ),
    ),
    OpDescription(
      id: 'links.add',
      method: 'POST',
      pattern: '$kMediaLinksCtlRoot/:endpoint/add',
      summary:
          'Link two library items as related works (same as "Link work" on '
          'the detail page; the link is confirmed at once). Use this when the '
          'user names the works to link: e.g. a bonus CD / soundtrack album '
          'with its anime (same_work), a novel with its anime adaptation '
          '(adaptation), an OP / ED song with the anime (theme_song), a '
          'sequel novel / season 2 / sequel game (sequel), a side story / '
          'spin-off / movie / fan disc (side_story). sequel and side_story '
          'link different works of one series and never merge them. Look up '
          'both endpoints with links.candidates first.',
      risk: OpRisk.write,
      params: const <OpParam>[
        _endpointParam,
        OpParam.entityRef(
          'other',
          description: 'The item to link to, as <kind>:<key>.',
          required: true,
        ),
        OpParam.string(
          'relation',
          description:
              'adaptation = one is the source material of the other; '
              'theme_song = a music track / album is an OP / ED / insert song '
              'of a video (one side music, other side video); sequel = one is '
              'a later installment of the other; side_story = one is a side '
              'story / spin-off / movie of the other; same_work = any other '
              '"belongs to the same work" pairing.',
          required: true,
          enumValues: <String>[
            'adaptation',
            'same_work',
            'theme_song',
            'sequel',
            'side_story',
          ],
        ),
        OpParam.string(
          'selfIs',
          description:
              'Direction, required for adaptation / sequel / side_story. '
              'adaptation: original = endpoint is the source material, '
              'adaptation = endpoint is the adaptation. sequel: prequel = '
              'endpoint comes first, sequel = endpoint is the sequel. '
              'side_story: main = endpoint is the main story, side_story = '
              'endpoint is the side story.',
          enumValues: <String>[
            'original',
            'adaptation',
            'prequel',
            'sequel',
            'main',
            'side_story',
          ],
        ),
        OpParam.string(
          'role',
          description: 'theme_song only; default op.',
          enumValues: <String>['op', 'ed', 'insert'],
        ),
        OpParam.string(
          'episodes',
          description:
              'theme_song only: episodes the song is used in, e.g. 1-12 or '
              '1-6,8; omit for all.',
        ),
      ],
      undo: _snapshotUndo(kit, removing: false),
    ),
    OpDescription(
      id: 'links.remove',
      method: 'POST',
      pattern: '$kMediaLinksCtlRoot/:endpoint/remove',
      summary:
          'Remove a confirmed link between two items (same as "Remove link" '
          'on the detail page). For a pending suggestion use links.reject.',
      risk: OpRisk.write,
      params: _pickParams,
      undo: _snapshotUndo(kit, removing: true),
    ),
    OpDescription(
      id: 'links.infer',
      method: 'POST',
      pattern: '$kMediaLinksCtlRoot/:endpoint/infer',
      summary:
          'Find related works for an item (shared external ids, MAL source '
          'material, title match; for a music album / track: the anime or '
          'game it belongs to, from audio-fingerprint hits and album / track '
          'titles naming the work plus OST / OP / ED keywords). Strong '
          'evidence and high-confidence LLM '
          'verdicts are linked directly (confirmed_by=ai, undoable); the rest '
          'are stored as suggestions. Queries MAL / Wikidata; when an LLM is '
          'assigned to "media links" the candidates are also sent to that LLM '
          'for a verdict, and same-kind items with overlapping titles (two '
          'video collections / movies, two games) that no metadata source '
          'relates are sent too, to find sequels and side stories. Slow.',
      risk: OpRisk.write,
      aiUses: const <OpAiUse>[OpAiUse.assist('mediaLinks')],
      params: const <OpParam>[_endpointParam],
      undo: opCustomUndo(
        payloadOf: (CtlCall call, Map<String, Object?> before, Object? r) =>
            <String, Object?>{
              'fresh': <Object?>[
                if (r is Map && r['suggestions'] is List)
                  for (final Object? item in r['suggestions'] as List)
                    if (item is Map) _linkReceipt(item),
              ],
              // AI 把已有建议升成生效的：id + 升级前的行（撤销退回建议）。
              'upgraded': <Object?>[
                if (r is Map && r['upgraded'] is List)
                  for (final Object? u in r['upgraded'] as List)
                    if (u is Map)
                      <String, Object?>{
                        ..._linkReceipt(u),
                        'previous': u['previous'],
                      },
              ],
            },
        describe: (Map<String, Object?> p) =>
            '${(p['fresh'] as List? ?? const <Object?>[]).length + (p['upgraded'] as List? ?? const <Object?>[]).length} link(s)',
        ownedFields: const <String>{
          'confirmedBy',
          'isUserConfirmed',
          'deletedAt',
          'source',
          'role',
          'confidence',
          'reason',
        },
        restore: databaseRestore(kit, (
          FushiDatabase db,
          Map<String, Object?> payload,
          Set<String> ownedFields,
        ) async {
          if (payload['fresh'] is! List) {
            return const OpUndoOutcome.superseded();
          }
          final List<Object?> fresh = payload['fresh']! as List;
          final List<Object?> upgraded =
              payload['upgraded'] as List? ?? const <Object?>[];
          int reverted = 0;
          await db.transaction(() async {
            for (final Object? raw in fresh) {
              if (raw is! Map) continue;
              final MediaLinkId? id = mediaLinkIdFromJson(raw['id']);
              if (id == null ||
                  !await _sameLinkWrite(db, id, raw, ownedFields)) {
                continue;
              }
              // 这一轮新写的行：建议直接删；AI 生效的写墓碑（之前没有这一行）。用户
              // 之后确认 / 否决过的两者都拒绝，算已被处理。
              if (await db.discardMediaLinkSuggestion(id) ||
                  await db.revertAiMediaLink(id)) {
                reverted++;
              }
            }
            for (final Object? raw in upgraded) {
              if (raw is! Map) continue;
              final MediaLinkId? id = mediaLinkIdFromJson(raw['id']);
              final Object? previous = raw['previous'];
              if (id == null ||
                  previous is! Map ||
                  !await _sameLinkWrite(db, id, raw, ownedFields)) {
                continue;
              }
              if (await db.revertAiMediaLink(
                id,
                previous: MediaLinkRow.fromJson(
                  Map<String, dynamic>.from(previous),
                ),
              )) {
                reverted++;
              }
            }
          });
          final int total = fresh.length + upgraded.length;
          if (total > 0 && reverted == 0) {
            return const OpUndoOutcome.superseded('这些连接都已被处理过');
          }
          return OpUndoOutcome.done(
            reverted < total ? '已撤回 $reverted 条，其余已被处理过，保留' : null,
          );
        }),
      ),
    ),
    const OpDescription(
      id: 'people.list',
      method: 'GET',
      pattern: kPeopleCtlRoot,
      summary:
          'List people (voice actors, staff, artists) merged across video, '
          'games and music, with their person node, names and external ids.',
      params: <OpParam>[
        OpParam.string('search', description: 'Name keyword.'),
        OpParam.integer('limit', description: 'Max rows; default 50.'),
      ],
    ),
    const OpDescription(
      id: 'people.get',
      method: 'GET',
      pattern: '$kPeopleCtlRoot/:node',
      summary:
          'One person: voiced anime / game characters, staff credits, songs, '
          '"maybe the same person" suggestions and manual merges.',
      params: <OpParam>[_nodeParam],
    ),
    OpDescription(
      id: 'people.same',
      method: 'POST',
      pattern: '$kPeopleCtlRoot/:node/same',
      summary:
          'Confirm (same=true) or reject (same=false) that another person is '
          'the same person. same=false on a manually merged record undoes '
          'that merge.',
      risk: OpRisk.write,
      params: const <OpParam>[
        _nodeParam,
        OpParam.string(
          'other',
          description:
              'Node of the other person (from suggestions / people.list).',
          required: true,
        ),
        OpParam.boolean(
          'same',
          description: 'true = same person, false = not the same.',
          required: true,
        ),
      ],
      undo: opCustomUndo(
        payloadOf: (CtlCall call, Map<String, Object?> before, Object? r) {
          final Map<Object?, Object?> m = r is Map ? r : const {};
          return <String, Object?>{
            'pair': m['pair'],
            'same': m['same'],
            'at': m['at'],
            'previous': m['previous'],
          };
        },
        describe: (Map<String, Object?> p) => opUndoDisplay(p['pair']),
        ownedFields: _personBridgeFields,
        restore: databaseRestore(kit, (
          FushiDatabase db,
          Map<String, Object?> payload,
          Set<String> ownedFields,
        ) async {
          if (!ownedFields.containsAll(_personBridgeFields)) {
            return const OpUndoOutcome.superseded();
          }
          final List<String> pair = opUndoStrings(payload['pair']);
          if (pair.length != 2) return const OpUndoOutcome.failed('撤销载荷缺 pair');
          final PersonIdentityBridgeRow? now = await db.manualPersonBridge(
            pair[0],
            pair[1],
          );
          final bool same = payload['same'] == true;
          final bool unchanged =
              now != null &&
              now.createdAt == (payload['at'] as num?)?.toInt() &&
              (now.deletedAt == null) == same;
          if (!unchanged) return const OpUndoOutcome.superseded();
          final Object? prev = payload['previous'];
          final bool ordered = pair[0].compareTo(pair[1]) <= 0;
          await db.restoreManualPersonBridge(
            pair[0],
            pair[1],
            previous: prev is Map
                ? PersonIdentityBridgeRow(
                    subject: ordered ? pair[0] : pair[1],
                    object: ordered ? pair[1] : pair[0],
                    source: PersonIdentityBridgeSource.manual,
                    createdAt: (prev['createdAt']! as num).toInt(),
                    deletedAt: (prev['deletedAt'] as num?)?.toInt(),
                  )
                : null,
          );
          return const OpUndoOutcome.done();
        }),
      ),
    ),
  ];
}

/// 本地条目引用（`book:<key>` 等），不是网络地址。
const OpParam _endpointParam = OpParam.entityRef(
  'endpoint',
  description:
      'Item as <kind>:<local key>; kind is book / audiobook / video_collection '
      '/ video_episode / game / music_album / music_track (e.g. book:<bookKey>, '
      'video_collection:<collection id>, game:<game id>).',
  required: true,
  inPath: true,
);

const OpParam _nodeParam = OpParam.string(
  'node',
  description: 'Person node from people.list, e.g. ref:video:<personKey>.',
  required: true,
  inPath: true,
);

const List<OpParam> _pickParams = <OpParam>[
  _endpointParam,
  OpParam.entityRef(
    'other',
    description: 'The other end of the link as <kind>:<key> (from links.list).',
    required: true,
  ),
  OpParam.string(
    'relation',
    description:
        'Only needed when the two items have several links: adaptation / '
        'theme_song / soundtrack / same_work / cast / sequel / side_story.',
  ),
];

/// 关联 / 移除关联的撤销：载荷是连接身份、这次写入的时刻与执行前的整行快照；
/// 执行后用户又改过这一行（`updatedAt` 变了）就报 superseded。
OpUndo _snapshotUndo(OpDescribeKit kit, {required bool removing}) =>
    opCustomUndo(
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? r) {
        final Map<Object?, Object?> m = r is Map ? r : const {};
        final Object? link = m['link'];
        return <String, Object?>{
          'id': link is Map ? link['id'] : null,
          'other': link is Map && link['other'] is Map
              ? (link['other'] as Map)['title']
              : null,
          'writtenAt': m['writtenAt'],
          'previous': m['previous'],
        };
      },
      describe: (Map<String, Object?> p) => '${p['other'] ?? ''}',
      ownedFields: removing
          ? const <String>{'deletedAt'}
          : const <String>{
              'role',
              'episodeRange',
              'source',
              'confidence',
              'reason',
              'confirmedBy',
              'isUserConfirmed',
              'deletedAt',
            },
      restore: databaseRestore(kit, (
        FushiDatabase db,
        Map<String, Object?> payload,
        Set<String> ownedFields,
      ) async {
        final MediaLinkId? id = mediaLinkIdFromJson(payload['id']);
        final Object? writtenAt = payload['writtenAt'];
        if (id == null || writtenAt is! num) {
          return const OpUndoOutcome.failed('撤销载荷缺连接身份');
        }
        final Object? previous = payload['previous'];
        final bool restored = await db.restoreMediaLinkSnapshot(
          id,
          writtenAt: writtenAt.toInt(),
          restoreDeletionOnly:
              ownedFields.length == 1 && ownedFields.contains('deletedAt'),
          previous: previous is Map
              ? MediaLinkRow.fromJson(Map<String, dynamic>.from(previous))
              : null,
        );
        return restored
            ? const OpUndoOutcome.done()
            : const OpUndoOutcome.superseded();
      }),
    );

/// 接受 / 否决的撤销：载荷是结果里那条连接的五元组身份，[inverse] 是数据层的对称
/// 方法；它回 false（用户之后又处理过这条）就报 superseded。
OpUndo _linkUndo(
  OpDescribeKit kit,
  Future<bool> Function(FushiDatabase db, MediaLinkId id) inverse, {
  Future<bool> Function(FushiDatabase db, MediaLinkId id, int writtenAt)?
  inverseCreated,
  required String verb,
}) => opCustomUndo(
  payloadOf: (CtlCall call, Map<String, Object?> before, Object? r) {
    final Object? link = r is Map ? r['link'] : null;
    return <String, Object?>{
      'id': link is Map ? link['id'] : null,
      'writtenAt': r is Map ? r['writtenAt'] : null,
      // 那次写入新建了这一行（原来没有任何关联）。
      if (r is Map && r['created'] == true) 'created': true,
      'other': link is Map && link['other'] is Map
          ? (link['other'] as Map)['title']
          : null,
    };
  },
  describe: (Map<String, Object?> p) => '$verb ${p['other'] ?? ''}'.trim(),
  ownedFields: verb == 'restore'
      ? const <String>{'deletedAt'}
      : const <String>{'confirmedBy', 'isUserConfirmed'},
  restore: databaseRestore(kit, (
    FushiDatabase db,
    Map<String, Object?> payload,
    Set<String> ownedFields,
  ) async {
    final MediaLinkId? id = mediaLinkIdFromJson(payload['id']);
    if (id == null) return const OpUndoOutcome.failed('撤销载荷缺连接身份');
    final MediaLinkRow? row = await db.mediaLinkById(id);
    if (row == null ||
        (payload['writtenAt'] != null &&
            payload['writtenAt'] != row.updatedAt) ||
        (ownedFields.contains('confirmedBy') &&
            mediaLinkConfirmerOf(row) != MediaLinkConfirmer.user)) {
      return const OpUndoOutcome.superseded();
    }
    final Object? writtenAt = payload['writtenAt'];
    final bool undone =
        payload['created'] == true && inverseCreated != null && writtenAt is int
        ? await inverseCreated(db, id, writtenAt)
        : await inverse(db, id);
    return undone
        ? const OpUndoOutcome.done()
        : const OpUndoOutcome.superseded();
  }),
);

/// 推断产生的新建议与 AI 生效连接能共用基准时钟，只比 updatedAt 不能区分两次写入。
Map<String, Object?> _linkReceipt(Map<Object?, Object?> view) =>
    <String, Object?>{
      for (final String field in const <String>[
        'id',
        'createdAt',
        'updatedAt',
        'source',
        'confidence',
        'reason',
        'role',
        'confirmedBy',
      ])
        field: view[field],
    };

Future<bool> _sameLinkWrite(
  FushiDatabase db,
  MediaLinkId id,
  Map<Object?, Object?> expected,
  Set<String> fields,
) async {
  final MediaLinkRow? row = await db.mediaLinkById(id);
  if (row == null ||
      row.createdAt != expected['createdAt'] ||
      row.updatedAt != expected['updatedAt'] ||
      row.deletedAt != null) {
    return false;
  }
  final Map<String, Object?> current = <String, Object?>{
    'source': row.source,
    'confidence': row.confidence,
    'role': row.role,
    'reason': row.reason,
    'confirmedBy': mediaLinkConfirmerOf(row),
  };
  return current.keys
      .where(fields.contains)
      .every((String field) => current[field] == expected[field]);
}

/// 以下后端命令必须整组还原，字段授权不足时不能执行其中一部分。
const Set<String> _personBridgeFields = <String>{'createdAt', 'deletedAt'};
