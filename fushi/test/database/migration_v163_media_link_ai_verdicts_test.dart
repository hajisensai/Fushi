import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:test/test.dart';

/// v163：`media_link_ai_verdicts`——作品图谱 AI 裁决的本机缓存。纯建表、幂等；设备
/// 本地缓存不挂外键；同一对端点只留最新一条；按裁决时刻过期清理。
void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_v163_');
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  bool tableExists(sqlite.Database db, String name) => db.select(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
    <Object?>[name],
  ).isNotEmpty;

  MediaLinkAiVerdictsCompanion row({
    required int judgedAt,
    String bKey = '1',
    bool related = false,
    String fingerprint = 'f1',
  }) => MediaLinkAiVerdictsCompanion.insert(
    aKind: 'game',
    aKey: 'g',
    bKind: 'video_collection',
    bKey: bKey,
    fingerprint: fingerprint,
    related: related,
    relation: Value<String?>(related ? 'adaptation' : null),
    aIsOriginal: Value<bool?>(related ? true : null),
    confidence: 0.8,
    judgedAt: judgedAt,
  );

  test('v162 → v163 建表；重跑不报错不清数据；无外键', () async {
    final String path = p.join(tmp.path, 'fushi.db');
    final FushiDatabase db = FushiDatabase.forTestingFile(
      path,
      isMainProcess: false,
    );
    await db.getAllTags(); // 触发建库
    await db.close();

    final sqlite.Database raw = sqlite.sqlite3.open(path);
    raw.execute('DROP TABLE media_link_ai_verdicts');
    raw.execute('PRAGMA user_version = 162');
    raw.dispose();

    final FushiDatabase migrated = FushiDatabase.forTestingFile(
      path,
      isMainProcess: false,
    );
    expect(migrated.schemaVersion, kFushiDbSchemaVersion);
    await migrated.upsertMediaLinkAiVerdicts(<MediaLinkAiVerdictsCompanion>[
      row(judgedAt: 100, related: true),
    ]);
    await migrated.close();

    final sqlite.Database probe = sqlite.sqlite3.open(path);
    expect(
      probe.select('PRAGMA user_version').first.values.first,
      kFushiDbSchemaVersion,
    );
    expect(tableExists(probe, 'media_link_ai_verdicts'), isTrue);
    expect(
      probe.select('PRAGMA foreign_key_list(media_link_ai_verdicts)'),
      isEmpty,
      reason: '设备本地缓存不挂外键',
    );
    // 重跑 v163 步：表已在，不得报错、不得清数据。
    probe.execute('PRAGMA user_version = 162');
    probe.dispose();

    final FushiDatabase reopened = FushiDatabase.forTestingFile(
      path,
      isMainProcess: false,
    );
    final MediaLinkAiVerdictRow kept = (await reopened.mediaLinkAiVerdictsSince(
      0,
    )).single;
    expect(kept.related, isTrue);
    expect(kept.relation, 'adaptation');
    expect(kept.aIsOriginal, isTrue);
    expect(kept.reason, '');
    await reopened.close();
  });

  test('同一对端点覆盖成最新一条；按裁决时刻读取与清理', () async {
    final FushiDatabase db = FushiDatabase.forTestingFile(
      p.join(tmp.path, 'fushi.db'),
      isMainProcess: false,
    );
    addTearDown(db.close);
    await db.upsertMediaLinkAiVerdicts(<MediaLinkAiVerdictsCompanion>[
      row(judgedAt: 100),
      row(judgedAt: 200, bKey: '2'),
    ]);
    await db.upsertMediaLinkAiVerdicts(<MediaLinkAiVerdictsCompanion>[
      row(judgedAt: 300, related: true, fingerprint: 'f2'),
    ]);
    final List<MediaLinkAiVerdictRow> all = await db.mediaLinkAiVerdictsSince(
      0,
    );
    expect(all, hasLength(2));
    final MediaLinkAiVerdictRow first = all.firstWhere(
      (MediaLinkAiVerdictRow r) => r.bKey == '1',
    );
    expect(first.fingerprint, 'f2');
    expect(first.related, isTrue);
    expect(await db.mediaLinkAiVerdictsSince(250), hasLength(1));
    expect(await db.pruneMediaLinkAiVerdicts(250), 1);
    expect((await db.mediaLinkAiVerdictsSince(0)).single.bKey, '1');
  });

  // HBK-AUDIT-043：按端点对查，只读回请求的对；超过单条 SELECT 的对数分批、重复的对只算一次。
  test('按端点对批查：只读回请求的、有效期内的对；多于一批的对数照样齐', () async {
    final FushiDatabase db = FushiDatabase.forTestingFile(
      p.join(tmp.path, 'fushi.db'),
      isMainProcess: false,
    );
    addTearDown(db.close);
    await db.upsertMediaLinkAiVerdicts(<MediaLinkAiVerdictsCompanion>[
      for (int i = 0; i < 600; i++) row(judgedAt: 300, bKey: '$i'),
      row(judgedAt: 100, bKey: 'old'),
    ]);
    MediaLinkAiVerdictPair pair(String bKey) =>
        (aKind: 'game', aKey: 'g', bKind: 'video_collection', bKey: bKey);

    final List<MediaLinkAiVerdictRow> some = await db
        .mediaLinkAiVerdictsForPairs(<MediaLinkAiVerdictPair>[
          pair('3'),
          pair('3'),
          pair('7'),
          pair('old'),
          pair('missing'),
        ], 200);
    expect(some.map((MediaLinkAiVerdictRow r) => r.bKey).toSet(), <String>{
      '3',
      '7',
    });
    expect(some, hasLength(2), reason: '重复的对只读一次；过期 / 不存在的不读');

    final List<MediaLinkAiVerdictRow> many = await db
        .mediaLinkAiVerdictsForPairs(<MediaLinkAiVerdictPair>[
          for (int i = 0; i < 450; i++) pair('$i'),
        ], 200);
    expect(many, hasLength(450));
    expect(
      await db.mediaLinkAiVerdictsForPairs(<MediaLinkAiVerdictPair>[], 0),
      isEmpty,
    );
  });
}
