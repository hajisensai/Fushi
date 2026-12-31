// 复习（SRS）控制通道路由与操作描述的共用实现（srs_ctl_routes.dart / srs_ctl_ops.dart）：app 与无头服务端
// 都只是往里注入一个 SrsCtlHost。这里对真 SrsDbStore（临时 srs.db，一份库上开两份 profile）跑：
// - 路由本体：查询、冲突中心、重复笔记、批量改笔记；
// - 多 profile 宿主：`profile` 参数（query / body）点名哪一份，两份互不串；宿主的拒绝原样抛出；写后通知带着
//   这次作用的 profile；
// - 操作目录：每条路由都有描述、id 前缀与追加参数生效；写操作的撤销载荷里带 profile，撤销回到同一份
//   （哪怕宿主的「没点名」解析之后变了）；单库宿主（app）的载荷不带这个键。
// app 侧的同一批行为（单库装配）仍由 fushi/test/ops/ctl_srs_routes_test.dart、op_undo_srs_test.dart、
// op_srs_note_batch_test.dart 覆盖。
import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart' show LemmaToken;
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_ctl_ops.dart';
import 'package:fushi_engine/srs/srs_ctl_routes.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_duplicate_notes.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'support/srs_sync2_peers.dart';
import 'support/srs_test_storage.dart';

const String kJa = '01928c3e-0000-7000-8000-0000000000a1';
const String kZh = '01928c3e-0000-7000-8000-0000000000b2';

Map<String, Object?> _map(Object? v) => Map<String, Object?>.from(v! as Map);

List<Map<String, Object?>> _rows(Object? v) => <Map<String, Object?>>[
  for (final Object? row in v! as List<Object?>) _map(row),
];

Matcher _failure(int status, [String? code]) => throwsA(
  isA<CtlFailure>()
      .having((CtlFailure f) => f.status, 'status', status)
      .having((CtlFailure f) => f.code, 'code', code ?? anything),
);

/// 按 `METHOD path` 找路由并调用（GET 的参数走 query，其余走 body——与 HTTP 入口同形）。
Future<Object?> _call(
  List<CtlRoute> routes,
  String method,
  String path, [
  Map<String, Object?> args = const <String, Object?>{},
]) {
  for (final CtlRoute route in routes) {
    if (route.method != method) continue;
    final Map<String, String>? params = route.match(path);
    if (params == null) continue;
    return route.invoke(
      method == 'GET'
          ? CtlCall(
              method: method,
              path: path,
              params: params,
              query: <String, String>{
                for (final MapEntry<String, Object?> e in args.entries)
                  e.key: '${e.value}',
              },
            )
          : CtlCall(method: method, path: path, params: params, body: args),
    );
  }
  throw StateError('没有路由 $method $path');
}

/// 一份 srs.db 上的两份 profile + 多 profile 宿主（与无头服务端同形：点名取那份，没点名取 [fallback]）。
class _Env {
  _Env(this.ja, this.zh);

  final SrsDbStore ja;
  final SrsDbStore zh;

  /// 没点名时解析到哪份（null = 拒绝，要求点名）。
  String? fallback;

  /// 两份库各自发过「要推送」的变更事件没有（库自己的变更流：宿主订阅它，路由不另发写后通知）。
  final Set<String> _wrote = <String>{};

  /// 上次问过之后写过库的 profile（先让广播流把已经发的事件送完）；问完清零。
  Future<Set<String>> wrote() async {
    await Future<void>.delayed(Duration.zero);
    final Set<String> out = Set<String>.of(_wrote);
    _wrote.clear();
    return out;
  }

  void _watch() {
    for (final SrsDbStore s in <SrsDbStore>[ja, zh]) {
      final StreamSubscription<SrsStoreChange> sub = s.changes
          .where((SrsStoreChange c) => c.needsPush)
          .listen((_) => _wrote.add(s.profileUid));
      addTearDown(sub.cancel);
    }
  }

  SrsDbStore of(String uid) => uid == kJa ? ja : zh;

  late final SrsCtlHost host = SrsCtlHost(
    open: (String? profile) async {
      final String? uid = profile ?? fallback;
      if (uid == null) {
        throw const CtlFailure(409, 'profile_required', 'profile_required');
      }
      if (uid != kJa && uid != kZh) {
        throw const CtlFailure(404, 'profile_not_served', 'profile_not_served');
      }
      return SrsCtlTarget(of(uid), profile: uid);
    },
  );

  /// 多 profile 宿主都声明 `profile`（与 admin_srs_ctl.dart 同形）。
  late final List<CtlRoute> routes = srsCtlRoutes(
    host,
    scopeParams: const <OpParam>[
      OpParam.string(kSrsCtlProfileParam, description: 'profile'),
    ],
  );

  static Future<_Env> open() async {
    final SrsStorage st = await openTestSrsStorage();
    Future<SrsDbStore> store(String uid) => SrsDbStore.open(
      core: st.core,
      profileUid: uid,
      deviceId: 'dev',
      engine: FfiFsrsEngine.create(),
    );
    return _Env(await store(kJa), await store(kZh)).._watch();
  }
}

Future<String> _addNote(
  SrsDbStore s,
  String expression, {
  String sentence = '',
}) => s.createNote(
  noteTypeId: s.lapisNoteTypeId,
  fieldsById: <String, String>{
    srsLapisFieldId(s.profileUid, 'Expression'): expression,
    if (sentence.isNotEmpty)
      srsLapisFieldId(s.profileUid, 'Sentence'): sentence,
  },
);

Future<String> _field(SrsDbStore s, String noteId, String key) async =>
    (await s.note(noteId))!.field(srsLapisFieldId(s.profileUid, key));

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('路由：查询', () {
    late _Env env;
    late String fish;

    setUp(() async {
      env = await _Env.open();
      fish = await _addNote(env.ja, '魚', sentence: '魚を食べる');
      await _addNote(env.ja, '犬');
      await _addNote(env.zh, '吃饭');
      await env.wrote(); // 上面铺数据的写入不算
    });

    test('没查的词：由存下的原句推出，回包里没有原句；没有词典就拒绝', () async {
      final int now = DateTime.now().millisecondsSinceEpoch;
      await env.ja.recordLookup(
        SrsLookupEvent(
          id: '0193a1b2-0000-7000-8000-0000000000e1',
          atMs: now,
          headword: '食べる',
          reading: 'たべる',
          keySource: SrsLookupKeySource.local,
          source: SrsLookupSource.reader,
          dwellMs: 1,
          context: const SrsLookupContext(sentence: '魚を食べた', offset: 2),
        ),
      );
      Future<Object?> run(List<List<LemmaToken>>? tokens) => _call(
        <CtlRoute>[
          srsLookupExposuresOp(
            env.host,
            idPrefix: '',
            scopeParams: const <OpParam>[
              OpParam.string(kSrsCtlProfileParam, description: 'profile'),
            ],
            tokenize: (List<String> texts) async => tokens,
          ).route,
        ],
        'GET',
        SrsLookupOps.exposures.pattern,
        <String, Object?>{'profile': kJa},
      );
      final Map<String, Object?> out = _map(
        await run(const <List<LemmaToken>>[
          <LemmaToken>[
            (start: 0, length: 1, lemmas: <String>['魚']),
            (start: 1, length: 1, lemmas: <String>['を']),
            (start: 2, length: 3, lemmas: <String>['食べる']),
          ],
        ]),
      );
      expect(out['unlooked'], <String, int>{'魚': 1});
      expect((out['splitChecked'], out['splitAgreed']), (1, 1));
      expect(jsonEncode(out), isNot(contains('魚を食べた')));
      await expectLater(run(null), _failure(422));
      expect(await env.wrote(), <String>{kJa}, reason: '只有上面那次记录');
    });

    test('decks / notes / note / stats 读的是点名的那一份，两份互不串', () async {
      final List<Map<String, Object?>> decks = _rows(
        _map(
          await _call(
            env.routes,
            'GET',
            '$kSrsCtlRoot/decks',
            <String, Object?>{'profile': kJa},
          ),
        )['decks'],
      );
      expect(decks, isNotEmpty);
      expect(
        decks.fold<int>(
          0,
          (int sum, Map<String, Object?> d) =>
              sum + (d['depth'] == 0 ? d['new']! as int : 0),
        ),
        greaterThanOrEqualTo(2),
      );

      Future<Map<String, Object?>> search(Map<String, Object?> args) async =>
          _map(await _call(env.routes, 'GET', '$kSrsCtlRoot/notes', args));

      final Map<String, Object?> ja = await search(<String, Object?>{
        'profile': kJa,
      });
      expect(ja['total'], 2);
      expect(ja['mode'], 'notes');
      final Map<String, Object?> zh = await search(<String, Object?>{
        'profile': kZh,
      });
      expect(zh['total'], 1);
      expect(_rows(zh['items']).single['sortField'], '吃饭');

      final Map<String, Object?> hit = await search(<String, Object?>{
        'profile': kJa,
        'q': '魚',
      });
      expect(_rows(hit['items']).single['noteId'], fish);
      expect(
        (await search(<String, Object?>{
          'profile': kJa,
          'field': 'Expression',
          'q': '犬',
        }))['total'],
        1,
      );
      expect(
        (await search(<String, Object?>{
          'profile': kJa,
          'field': 'Expression',
          'q': '食べる',
        }))['total'],
        0,
        reason: '例句不在 Expression 字段里',
      );
      final Map<String, Object?> cards = await search(<String, Object?>{
        'profile': kJa,
        'q': '魚',
        'mode': 'cards',
        'limit': 1,
      });
      expect(_rows(cards['items']).single['cardId'], isNotNull);
      await expectLater(
        search(<String, Object?>{'profile': kJa, 'mode': 'x'}),
        _failure(400),
      );

      final Map<String, Object?> note = _map(
        await _call(
          env.routes,
          'GET',
          '$kSrsCtlRoot/notes/$fish',
          <String, Object?>{'profile': kJa},
        ),
      );
      expect(_map(note['fields'])['Expression'], '魚');
      expect(_map(note['fields'])['Sentence'], '魚を食べる');
      expect(note['cards'], isNotEmpty);
      // 同一个 id 在另一份 profile 里不存在。
      await expectLater(
        _call(env.routes, 'GET', '$kSrsCtlRoot/notes/$fish', <String, Object?>{
          'profile': kZh,
        }),
        _failure(404),
      );

      final Map<String, Object?> stats = _map(
        await _call(env.routes, 'GET', '$kSrsCtlRoot/stats', <String, Object?>{
          'profile': kJa,
        }),
      );
      expect(_map(stats['cards'])['total'], greaterThanOrEqualTo(2));
      expect(_map(stats['today'])['reviews'], 0);
      await expectLater(
        _call(env.routes, 'GET', '$kSrsCtlRoot/stats', <String, Object?>{
          'profile': kJa,
          'deck': 'no such deck',
        }),
        _failure(404),
      );
      expect(await env.wrote(), isEmpty, reason: '只读路由不写库');
    });

    test('宿主的拒绝原样抛出：没点名 / 没提供的 profile', () async {
      await expectLater(
        _call(env.routes, 'GET', '$kSrsCtlRoot/decks'),
        _failure(409, 'profile_required'),
      );
      await expectLater(
        _call(env.routes, 'GET', '$kSrsCtlRoot/conflicts', <String, Object?>{
          'profile': '01928c3e-0000-7000-8000-0000000000ff',
        }),
        _failure(404, 'profile_not_served'),
      );
      env.fallback = kZh;
      expect(
        _map(await _call(env.routes, 'GET', '$kSrsCtlRoot/notes'))['total'],
        1,
        reason: '没点名时用宿主解析出的那份',
      );
    });
  });

  group('路由：重复笔记与批量改笔记', () {
    late _Env env;

    setUp(() async => env = await _Env.open());

    test(
      '执行途中库被关（SrsCoreClosedException）：每条路由一律 409 conflict，不落成 500 / 400',
      () async {
        // BUG-5724：Dart 侧已关从 StateError 改成 SrsCoreClosedException 后，merge 的 `on StateError` 不再接它
        // （以前误落成 400），其余路由一直落成 500 internal。现在由路由表统一映射。
        final String keep = await _addNote(env.ja, '雪');
        final String other = await _addNote(env.ja, '雪');
        await env.ja.core.close();
        const Map<String, Object?> ja = <String, Object?>{'profile': kJa};

        await expectLater(
          _call(env.routes, 'GET', '$kSrsCtlRoot/decks', ja),
          _failure(409, 'conflict'),
        );
        await expectLater(
          _call(
            env.routes,
            'POST',
            '$kSrsCtlRoot/duplicates/merge',
            <String, Object?>{
              ...ja,
              'keep': keep,
              'absorb': <String>[other],
            },
          ),
          _failure(409, 'conflict'),
        );
      },
    );

    test('合并被内核拒绝按类型分：笔记不在 404、笔记类型不同 400；副本已作废 409', () async {
      final String keep = await _addNote(env.ja, '雪');
      final String other = await env.ja.createNote(
        noteTypeId: env.ja.fushiCardNoteTypeId,
        fieldsById: <String, String>{
          srsFushiCardFieldId(kJa, 'Expression'): '雪',
        },
      );
      const Map<String, Object?> ja = <String, Object?>{'profile': kJa};
      Future<Object?> merge(List<String> absorb) => _call(
        env.routes,
        'POST',
        '$kSrsCtlRoot/duplicates/merge',
        <String, Object?>{...ja, 'keep': keep, 'absorb': absorb},
      );

      await expectLater(merge(<String>[other]), _failure(400));
      await expectLater(
        merge(<String>['01928c3e-0000-7000-8000-00000000dead']),
        _failure(404),
      );
      await expectLater(
        env.ja.mergeNotes(keepId: keep, absorbIds: <String>[other]),
        throwsA(
          isA<SrsMergeRejected>().having(
            (SrsMergeRejected e) => e.reason,
            'reason',
            SrsMergeRejectReason.differentNoteTypes,
          ),
        ),
      );

      // 副本被换掉（retire）之后的写入：SrsStoreRetiredException → 409，不当成请求不成立的 400 / 404。
      await env.ja.retire(() async {});
      await expectLater(merge(<String>[other]), _failure(409, 'conflict'));
    });

    test('conflicts 列出重复建议；merge 写的是点名的那份并通知；dismiss 之后建议消失', () async {
      final String keep = await _addNote(env.ja, '雪');
      final String rainA = await _addNote(env.ja, '雨');
      // 合并建议只认两台设备并发制的同词笔记（BUG-6135）：另一条在另一台设备上离线建。
      final (String other, String rainB) = await srsOnPeerDevice(
        env.ja,
        (SrsDbStore peer) async =>
            (await _addNote(peer, '雪'), await _addNote(peer, '雨')),
      );
      await env.wrote(); // 上面铺数据的写入不算
      const Map<String, Object?> ja = <String, Object?>{'profile': kJa};

      Future<List<Map<String, Object?>>> duplicates() async => _rows(
        _map(
          await _call(env.routes, 'GET', '$kSrsCtlRoot/conflicts', ja),
        )['duplicates'],
      );

      expect(await duplicates(), hasLength(2));
      expect(
        _rows(
          _map(
            await _call(
              env.routes,
              'GET',
              '$kSrsCtlRoot/conflicts',
              <String, Object?>{'profile': kZh},
            ),
          )['duplicates'],
        ),
        isEmpty,
      );

      await expectLater(
        _call(
          env.routes,
          'POST',
          '$kSrsCtlRoot/duplicates/merge',
          <String, Object?>{
            ...ja,
            'keep': keep,
            'absorb': <String>[keep],
          },
        ),
        _failure(400),
      );
      await expectLater(
        _call(
          env.routes,
          'POST',
          '$kSrsCtlRoot/duplicates/merge',
          <String, Object?>{
            ...ja,
            'keep': keep,
            'absorb': <String>['nope'],
          },
        ),
        _failure(404),
      );
      expect(await env.wrote(), isEmpty, reason: '被拒的写不落库');

      final Map<String, Object?> merged = _map(
        await _call(
          env.routes,
          'POST',
          '$kSrsCtlRoot/duplicates/merge',
          <String, Object?>{
            ...ja,
            'keep': keep,
            'absorb': <String>[other],
          },
        ),
      );
      expect(merged['absorbed'], <String>[other]);
      expect(merged['linkedCards'], 1);
      expect(await env.wrote(), <String>{kJa});
      expect((await env.ja.note(other))?.deletedAt, isNotNull);
      expect(await duplicates(), hasLength(1));

      await expectLater(
        _call(
          env.routes,
          'POST',
          '$kSrsCtlRoot/duplicates/dismiss',
          <String, Object?>{
            ...ja,
            'notes': <String>[rainA],
          },
        ),
        _failure(400),
      );
      await _call(
        env.routes,
        'POST',
        '$kSrsCtlRoot/duplicates/dismiss',
        <String, Object?>{
          ...ja,
          'notes': <String>[rainA, rainB],
        },
      );
      expect(await duplicates(), isEmpty);
      expect((await env.ja.note(rainB))!.deletedAt, isNull);
      expect(await env.wrote(), <String>{kJa});
    });

    test('被扣住的删除 / 被覆盖的标志：不存在的冲突 404', () async {
      const Map<String, Object?> ja = <String, Object?>{'profile': kJa};
      await expectLater(
        _call(
          env.routes,
          'POST',
          '$kSrsCtlRoot/conflicts/held/nope/delete',
          ja,
        ),
        _failure(404),
      );
      await expectLater(
        _call(env.routes, 'POST', '$kSrsCtlRoot/conflicts/held/nope/keep', ja),
        _failure(400),
        reason: '没确认：先要表态，不去找那条冲突',
      );
      await expectLater(
        _call(
          env.routes,
          'POST',
          '$kSrsCtlRoot/conflicts/held/nope/keep',
          <String, Object?>{...ja, 'confirm': true},
        ),
        _failure(404),
      );
      await expectLater(
        _call(
          env.routes,
          'POST',
          '$kSrsCtlRoot/conflicts/fields/resolve',
          <String, Object?>{
            ...ja,
            'kind': 'card',
            'entity': 'nope',
            'key': 'flag',
            'keep': 'current',
          },
        ),
        _failure(404),
      );
      await expectLater(
        _call(
          env.routes,
          'POST',
          '$kSrsCtlRoot/conflicts/fields/resolve',
          <String, Object?>{
            ...ja,
            'kind': 'card',
            'entity': 'nope',
            'key': 'flag',
            'keep': 'both',
          },
        ),
        _failure(400),
      );
    });

    test('批量改笔记：预演不写；没给目标 400；真改只动点名那份里的笔记', () async {
      final String ja = await _addNote(env.ja, '魚', sentence: 'old');
      final String zh = await _addNote(env.zh, '鱼', sentence: 'old');
      await env.wrote(); // 上面铺数据的写入不算
      const String path = '$kSrsCtlRoot/notes/batch/set-field';

      await expectLater(
        _call(env.routes, 'POST', path, <String, Object?>{
          'profile': kJa,
          'targetField': 'Sentence',
          'value': 'new',
        }),
        _failure(400),
        reason: '不给 notes / 查询 = 不允许改全库',
      );

      final Map<String, Object?> preview = _map(
        await _call(env.routes, 'POST', path, <String, Object?>{
          'profile': kJa,
          'targetField': 'Sentence',
          'value': 'new',
          'q': 'Sentence:old',
          'dryRun': true,
        }),
      );
      expect(preview['dryRun'], isTrue);
      expect(preview['notes'], 1);
      expect(_rows(preview['sample']).single['after'], 'new');
      expect(await _field(env.ja, ja, 'Sentence'), 'old');
      expect(await env.wrote(), isEmpty);

      final Map<String, Object?> done = _map(
        await _call(env.routes, 'POST', path, <String, Object?>{
          'profile': kJa,
          'targetField': 'Sentence',
          'value': 'new',
          'q': 'Sentence:old',
        }),
      );
      expect(done['dryRun'], isFalse);
      expect(done['notes'], 1);
      expect(await _field(env.ja, ja, 'Sentence'), 'new');
      expect(await _field(env.zh, zh, 'Sentence'), 'old');
      expect(await env.wrote(), <String>{kJa});

      final Map<String, Object?> replaced = _map(
        await _call(
          env.routes,
          'POST',
          '$kSrsCtlRoot/notes/batch/find-replace',
          <String, Object?>{
            'profile': kZh,
            'notes': <String>[zh],
            'find': 'o(l)d',
            'replace': r'$1',
            'regex': true,
          },
        ),
      );
      expect(replaced['fieldChanges'], 1);
      expect(await _field(env.zh, zh, 'Sentence'), 'l');
      await expectLater(
        _call(
          env.routes,
          'POST',
          '$kSrsCtlRoot/notes/batch/find-replace',
          <String, Object?>{
            'profile': kZh,
            'notes': <String>[zh],
            'find': '(',
            'replace': '',
            'regex': true,
          },
        ),
        _failure(400),
      );
      await expectLater(
        _call(
          env.routes,
          'POST',
          '$kSrsCtlRoot/notes/batch/card-type',
          <String, Object?>{
            'profile': kZh,
            'notes': <String>[zh],
            'type': 'haiku',
          },
        ),
        _failure(400),
      );
    });

    // BUG-4480 / BUG-4626：点名 A 却给 B 的 id——复习库自己按 profile 核对，别的 profile 的 id 与库里
    // 根本没有的 id 同一个回答：读 / 合并 / 标记不是重复 404，批量改笔记把它记进 missing、不写。
    test('点名的 profile 里没有这些笔记（id 是另一份的）：当不存在，两份都没被写错', () async {
      final String ja = await _addNote(env.ja, '魚', sentence: 'old');
      final String dupA = await _addNote(env.ja, '雪');
      final String dupB = await srsOnPeerDevice(
        env.ja,
        (SrsDbStore peer) => _addNote(peer, '雪'),
      );
      final String zh = await _addNote(env.zh, '鱼', sentence: 'old');
      await env.wrote(); // 上面铺数据的写入不算
      // 本机操作日志条数（内核 `status` 的 `ops`）：一条都不该多。
      Future<Object?> edits() async => (await env.ja.sync2Status())['ops'];
      final Object? editsBefore = await edits();

      Future<Object?> asZh(String path, Map<String, Object?> body) => _call(
        env.routes,
        'POST',
        '$kSrsCtlRoot/$path',
        <String, Object?>{'profile': kZh, ...body},
      );

      for (final bool dryRun in <bool>[true, false]) {
        final Map<String, Object?> set = _map(
          await asZh('notes/batch/set-field', <String, Object?>{
            'targetField': 'Sentence',
            'value': 'X',
            'notes': <String>[ja],
            'dryRun': dryRun,
          }),
        );
        expect(set['missing'], <String>[ja], reason: 'dryRun=$dryRun');
        expect(set['fieldChanges'], 0, reason: 'dryRun=$dryRun');
      }
      final Map<String, Object?> replaced = _map(
        await asZh('notes/batch/find-replace', <String, Object?>{
          'find': 'old',
          'replace': 'X',
          'notes': <String>[ja],
        }),
      );
      expect(replaced['missing'], <String>[ja]);
      expect(replaced['fieldChanges'], 0);
      final Map<String, Object?> typed = _map(
        await asZh('notes/batch/card-type', <String, Object?>{
          'type': 'sentence',
          'notes': <String>[ja],
        }),
      );
      expect(typed['missing'], <String>[ja]);
      await expectLater(
        asZh('duplicates/merge', <String, Object?>{
          'keep': dupA,
          'absorb': <String>[dupB],
        }),
        _failure(404),
      );
      await expectLater(
        asZh('duplicates/dismiss', <String, Object?>{
          'notes': <String>[dupA, dupB],
        }),
        _failure(404),
      );
      await expectLater(
        _call(env.routes, 'GET', '$kSrsCtlRoot/notes/$ja', <String, Object?>{
          'profile': kZh,
        }),
        _failure(404),
      );

      expect(await env.wrote(), isEmpty);
      expect(await _field(env.ja, ja, 'Sentence'), 'old');
      expect((await env.ja.note(dupB))!.deletedAt, isNull);
      expect(await env.ja.duplicateNoteGroups(), hasLength(1));
      expect(await edits(), editsBefore, reason: '没有往任何一份写修改记录');

      // 自己的笔记混着别人的：只改自己的，别人的进 missing。
      final Map<String, Object?> mixed = _map(
        await asZh('notes/batch/set-field', <String, Object?>{
          'targetField': 'Sentence',
          'value': 'X',
          'notes': <String>[zh, ja],
        }),
      );
      expect(mixed['missing'], <String>[ja]);
      expect(mixed['fieldChanges'], 1);
      expect(await _field(env.zh, zh, 'Sentence'), 'X');
      expect(await _field(env.ja, ja, 'Sentence'), 'old');
    });
  });

  group('操作目录', () {
    late _Env env;

    const OpParam profileParam = OpParam.string(
      'profile',
      description: 'Profile uid.',
    );

    OpCatalog catalogOf(SrsCtlHost host, {bool available = true}) =>
        OpCatalog.build(
          srsCtlRoutes(
            host,
            idPrefix: 'server.',
            scopeParams: const <OpParam>[profileParam],
            availability: () => available
                ? const OpAvailability.available()
                : const OpAvailability.unavailable('srs_unavailable'),
          ),
          srsCtlOpDescriptions(
            host,
            idPrefix: 'server.',
            availability: () => available
                ? const OpAvailability.available()
                : const OpAvailability.unavailable('srs_unavailable'),
            scopeParams: const <OpParam>[profileParam],
          ),
        );

    Map<String, Object?> roundTrip(OpUndoRecord record) =>
        jsonDecode(jsonEncode(record.payload)) as Map<String, Object?>;

    setUp(() async => env = await _Env.open());

    test('每条路由都有描述；id 带前缀、每条都带追加的参数；写操作要么可撤销要么不可逆且带表态参数', () {
      final OpCatalog catalog = catalogOf(env.host);
      final List<CtlRoute> routes = srsCtlRoutes(env.host);
      expect(catalog.ops, hasLength(routes.length));
      expect(
        <String>{
          for (final FushiOp op in catalog.ops)
            '${op.route.method} ${op.route.pattern}',
        },
        <String>{for (final CtlRoute r in routes) '${r.method} ${r.pattern}'},
      );
      expect(
        <String>[for (final FushiOp op in catalog.ops) op.id],
        <String>[
          'server.srs.conflict.held.delete',
          'server.srs.conflict.held.keep',
          'server.srs.conflict.field.resolve',
          'server.srs.duplicates.merge',
          'server.srs.duplicates.dismiss',
          'server.srs.conflict.pending.resolve',
          'server.srs.trash.list',
          'server.srs.trash.restore',
          'server.srs.trash.purge',
          'server.srs.lookup.exposures',
          'server.srs.deck.order',
          'server.srs.deck.order.update',
          'server.srs.model.templates',
          'server.srs.model.styling',
          'server.srs.model.templates.update',
          'server.srs.model.styling.update',
          'server.srs.rebuild.status',
          'server.srs.rebuild.start',
          'server.srs.rebuild.follow',
          'server.srs.rebuild.cancel',
          'server.srs.rebuild.revert',
          'server.srs.rebuild.clear',
          'server.srs.rebuild.discard',
          'server.srs.retained.status',
          'server.srs.retained.delete',
          'server.srs.decks.list',
          'server.srs.notes.search',
          'server.srs.note.get',
          'server.srs.stats',
          'server.srs.conflicts.list',
          'server.srs.notes.card-type',
          'server.srs.notes.set-field',
          'server.srs.notes.find-replace',
        ],
      );
      for (final FushiOp op in catalog.ops) {
        expect(
          op.params.where((OpParam p) => p.name == 'profile'),
          hasLength(1),
          reason: op.id,
        );
        expect(op.currentAvailability().isAvailable, isTrue, reason: op.id);
        switch (op.risk) {
          case OpRisk.read:
            expect(op.route.method, 'GET', reason: op.id);
            expect(op.undo, isNull, reason: op.id);
          case OpRisk.write:
            expect(op.undo, isNotNull, reason: op.id);
          case OpRisk.irreversible:
            expect(<String>{
              'server.srs.conflict.held.keep',
              'server.srs.trash.purge',
              'server.srs.retained.delete',
              'server.srs.rebuild.start',
              'server.srs.rebuild.follow',
              'server.srs.rebuild.cancel',
              'server.srs.rebuild.revert',
              'server.srs.rebuild.clear',
              'server.srs.rebuild.discard',
            }, contains(op.id));
            expect(op.spec.gateParams.map((OpParam p) => p.name), <String>[
              'confirm',
            ]);
        }
        // 说明文字里引用的别的操作 id 也带前缀（不留指向不存在的 `srs.x` 的引用）。
        for (final String text in <String>[
          op.summary,
          for (final OpParam p in op.params) p.description,
        ]) {
          expect(
            RegExp(r'(?<![.\w])srs\.[a-z]').hasMatch(text),
            isFalse,
            reason: '${op.id}: $text',
          );
        }
      }
      expect(
        catalogOf(
          env.host,
          available: false,
        ).ops.every((FushiOp op) => !op.currentAvailability().isAvailable),
        isTrue,
      );

      // 不带前缀 / 追加参数（app 的装配）：id 与参数原样。
      final OpCatalog plain = OpCatalog.build(
        routes,
        srsCtlOpDescriptions(env.host),
      );
      expect(plain['srs.notes.search'], isNotNull);
      expect(
        plain['srs.notes.search']!.params.any(
          (OpParam p) => p.name == 'profile',
        ),
        isFalse,
      );
      expect(plain['srs.note.get']!.currentAvailability().isAvailable, isTrue);
    });

    test('已删除的笔记：清单 → 恢复（撤销 = 重新删除）→ 永久删除要表态、做完不在清单里', () async {
      final OpInvoker invoker = OpInvoker(catalogOf(env.host));
      final String gone = await _addNote(env.ja, '魚');
      final String alive = await _addNote(env.ja, '犬');
      await env.ja.deleteNote(gone);
      Future<OpInvocation> run(
        String op,
        Map<String, Object?> args, {
        Set<String> grantedGates = const <String>{},
      }) => invoker.invoke(
        'server.srs.trash.$op',
        <String, Object?>{'profile': kJa, ...args},
        caller: OpCaller.model,
        captureUndo: true,
        grantedGates: grantedGates,
      );
      Future<List<String>> listed() async => <String>[
        for (final Object? n
            in _map(
                  (await run('list', const <String, Object?>{})).result,
                )['notes']!
                as List<Object?>)
          _map(n)['id']! as String,
      ];
      expect(await listed(), <String>[gone]);

      final OpInvocation restored = await run('restore', <String, Object?>{
        'notes': <String>[gone, alive],
      });
      expect(_map(restored.result)['restored'], 1);
      expect(_map(restored.result)['skipped'], 1);
      expect(await listed(), isEmpty);
      expect((await env.ja.note(gone))!.deletedAt, isNull);
      final OpUndoOutcome undone = await catalogOf(
        env.host,
      )['server.srs.trash.restore']!.undo!.revert(roundTrip(restored.undo!));
      expect(undone.status, OpUndoStatus.done);
      expect(await listed(), <String>[gone]);

      // 恢复之后又被删掉：撤销那次恢复不动后来的删除。
      final OpInvocation again = await run('restore', <String, Object?>{
        'notes': <String>[gone],
      });
      await env.ja.deleteNote(gone);
      final int? deletedAt = (await env.ja.note(gone))!.deletedAt;
      final OpUndoOutcome late = await catalogOf(
        env.host,
      )['server.srs.trash.restore']!.undo!.revert(roundTrip(again.undo!));
      expect(late.status, OpUndoStatus.superseded);
      expect((await env.ja.note(gone))!.deletedAt, deletedAt);

      await expectLater(
        run('restore', const <String, Object?>{}),
        throwsA(isA<CtlFailure>()),
      );
      await expectLater(
        run('purge', <String, Object?>{'all': true}),
        throwsA(isA<CtlFailure>()),
        reason: '没有用户确认不能永久删除',
      );
      await expectLater(
        run('purge', <String, Object?>{'all': true, 'confirm': true}),
        _failure(400),
        reason: '模型不能替用户表态',
      );
      expect(await listed(), <String>[gone]);
      final OpInvocation purged = await run(
        'purge',
        <String, Object?>{
          'notes': <String>[gone, alive],
        },
        grantedGates: const <String>{'confirm'},
      );
      expect(_map(purged.result)['purged'], 1, reason: '没删除的不能清');
      expect(await listed(), isEmpty);
      expect((await env.ja.note(alive))!.deletedAt, isNull);
    });

    test('批量改笔记：撤销载荷带 profile，撤销回到同一份——哪怕「没点名」之后解析到了别的', () async {
      final OpInvoker invoker = OpInvoker(catalogOf(env.host));
      final String ja = await _addNote(env.ja, '魚', sentence: 'old');
      final String zh = await _addNote(env.zh, '鱼', sentence: 'old');

      // 没点名：宿主此刻解析到日语那份。
      env.fallback = kJa;
      final OpInvocation done = await invoker.invoke(
        'server.srs.notes.set-field',
        <String, Object?>{
          'targetField': 'Sentence',
          'value': 'new',
          'q': 'Sentence:old',
        },
        caller: OpCaller.model,
        captureUndo: true,
      );
      expect(_map(done.result)['notes'], 1);
      expect(await _field(env.ja, ja, 'Sentence'), 'new');
      expect(await _field(env.zh, zh, 'Sentence'), 'old');
      final Map<String, Object?> payload = roundTrip(done.undo!);
      expect(payload['profile'], kJa);
      expect(payload['notes'], 1);

      // 之后「没点名」变成解析到中文那份：撤销仍然回日语那份。
      env.fallback = kZh;
      await env.wrote();
      final OpUndoOutcome outcome = await invoker
          .catalog['server.srs.notes.set-field']!
          .undo!
          .revert(payload);
      expect(outcome.status, OpUndoStatus.done);
      expect(await _field(env.ja, ja, 'Sentence'), 'old');
      expect(await _field(env.zh, zh, 'Sentence'), 'old');
      expect(await env.wrote(), <String>{kJa});

      // 预演不写入：载荷为空，撤销是空操作。
      final OpInvocation preview = await invoker.invoke(
        'server.srs.notes.set-field',
        <String, Object?>{
          'profile': kZh,
          'targetField': 'Sentence',
          'value': 'x',
          'notes': <String>[zh],
          'dryRun': true,
        },
        caller: OpCaller.model,
        captureUndo: true,
      );
      expect(roundTrip(preview.undo!)['undo'], isEmpty);
    });

    test('所有可撤销操作拒绝夹带其他域的有效 dot，不产生写入', () async {
      final OpCatalog catalog = catalogOf(env.host);
      final String note = await _addNote(env.ja, '森');
      final String card = (await env.ja.cardsOfNote(note)).single.id;
      final SrsEditUndo receipt = await env.ja.editFieldsUndoable(
        <SrsFieldChange>[
          SrsFieldChange(SrsEntityKind.card, card, SrsFieldKeys.flag, 4),
        ],
      );
      final Map<String, Object?> payload = <String, Object?>{
        'profile': kJa,
        'undo': receipt.toJson(),
        // 冲突裁决只能还原裁决的那个键，不能借道改其他标志。
        'kind': 'card',
        'entity': card,
        'key': SrsFieldKeys.suspended,
      };
      await env.wrote();
      for (final FushiOp op in catalog.ops) {
        if (op.risk != OpRisk.write) continue;
        final OpUndoOutcome result = await op.undo!.revert(payload);
        expect(result.status, OpUndoStatus.superseded, reason: op.id);
      }
      expect(await env.wrote(), isEmpty);
      expect((await env.ja.cardRow(card))!.flag, 4);
      final int commands = env.ja.debugCoreCommands;
      expect((await env.ja.revertEdits(receipt)).reverted, 1);
      expect(
        env.ja.debugCoreCommands - commands,
        1,
        reason: '按 dot 裁决与写入不跨内核命令',
      );
      expect((await env.ja.cardRow(card))!.flag, 0);
    });

    test('旧合并没有删除时刻，不能用后来的删除冒充原来的删除', () async {
      final OpCatalog catalog = catalogOf(env.host);
      final String keep = await _addNote(env.zh, '雪');
      final String other = await _addNote(env.zh, '雪');
      await env.zh.deleteNote(other);
      final OpUndo undo = catalog['server.srs.duplicates.merge']!.undo!;
      final OpUndoOutcome result = await undo.revert(<String, Object?>{
        'profile': kZh,
        'keep': keep,
        'absorb': <String>[other],
        'alreadyDeleted': <String>[],
      });
      expect(result.status, OpUndoStatus.superseded);
      expect((await env.zh.note(other))!.deletedAt, isNotNull);
    });

    test('合并 / 不是重复：撤销拆回原样；之后又被改过的字段保留现值、报 partial', () async {
      final OpInvoker invoker = OpInvoker(catalogOf(env.host));
      final String keep = await _addNote(env.zh, '雪');
      final String other = await srsOnPeerDevice(
        env.zh,
        (SrsDbStore peer) => _addNote(peer, '雪', sentence: '下雪了'),
      );

      final OpInvocation merged = await invoker.invoke(
        'server.srs.duplicates.merge',
        <String, Object?>{
          'profile': kZh,
          'keep': keep,
          'absorb': <String>[other],
        },
        caller: OpCaller.model,
        captureUndo: true,
      );
      expect(await _field(env.zh, keep, 'Sentence'), '下雪了', reason: '空字段补齐');
      expect((await env.zh.note(other))?.deletedAt, isNotNull);
      final Map<String, Object?> payload = roundTrip(merged.undo!);
      expect(payload['profile'], kZh);
      final OpUndo undo = invoker.catalog['server.srs.duplicates.merge']!.undo!;
      expect((await undo.revert(payload)).status, OpUndoStatus.done);
      expect(await _field(env.zh, keep, 'Sentence'), '');
      expect((await env.zh.note(other))!.deletedAt, isNull);
      expect(await env.zh.duplicateNoteGroups(), hasLength(1));

      final OpInvocation again = await invoker.invoke(
        'server.srs.duplicates.merge',
        <String, Object?>{
          'profile': kZh,
          'keep': keep,
          'absorb': <String>[other],
        },
        caller: OpCaller.model,
        captureUndo: true,
      );
      await env.zh.updateNote(
        keep,
        fieldsById: <String, String>{srsLapisFieldId(kZh, 'Sentence'): '手动改过'},
      );
      // 撤销凭据按字段键裁决（srs_edit_undo.dart）：被改过的那个字段保留现值，其余键照样撤回 → partial。
      expect(
        (await undo.revert(roundTrip(again.undo!))).status,
        OpUndoStatus.partial,
      );
      expect(await _field(env.zh, keep, 'Sentence'), '手动改过');
      expect((await env.zh.note(other))!.deletedAt, isNull, reason: '其余照拆');
      expect(
        await env.zh.duplicateNoteGroups(),
        hasLength(1),
        reason: '雪这组回来了',
      );

      final String rainA = await _addNote(env.zh, '雨');
      final String rainB = await srsOnPeerDevice(
        env.zh,
        (SrsDbStore peer) => _addNote(peer, '雨'),
      );
      final OpInvocation dismissed = await invoker.invoke(
        'server.srs.duplicates.dismiss',
        <String, Object?>{
          'profile': kZh,
          'notes': <String>[rainA, rainB],
        },
        caller: OpCaller.model,
        captureUndo: true,
      );
      expect(await env.zh.duplicateNoteGroups(), hasLength(1), reason: '只剩雪');
      final Map<String, Object?> dismissPayload = roundTrip(dismissed.undo!);
      expect(dismissPayload['profile'], kZh);
      expect(
        (await invoker.catalog['server.srs.duplicates.dismiss']!.undo!.revert(
          dismissPayload,
        )).status,
        OpUndoStatus.done,
      );
      expect(await env.zh.duplicateNoteGroups(), hasLength(2));
    });

    test('撤销时那份库取不到 → failed，不抛；保留被扣住的删除没有表态参数时模型给不出来', () async {
      final OpInvoker invoker = OpInvoker(catalogOf(env.host));
      final String note = await _addNote(env.ja, '魚', sentence: 'old');
      final OpInvocation done = await invoker.invoke(
        'server.srs.notes.set-field',
        <String, Object?>{
          'profile': kJa,
          'targetField': 'Sentence',
          'value': 'new',
          'notes': <String>[note],
        },
        caller: OpCaller.model,
        captureUndo: true,
      );
      final Map<String, Object?> payload = roundTrip(done.undo!)
        ..['profile'] = '01928c3e-0000-7000-8000-0000000000ff';
      final OpUndoOutcome outcome = await invoker
          .catalog['server.srs.notes.set-field']!
          .undo!
          .revert(payload);
      expect(outcome.status, OpUndoStatus.superseded, reason: '404 = 对象已不在');
      expect(await _field(env.ja, note, 'Sentence'), 'new');

      await expectLater(
        invoker.invoke('server.srs.conflict.held.keep', <String, Object?>{
          'profile': kJa,
          'id': 'x',
          'confirm': true,
        }, caller: OpCaller.model),
        _failure(400),
        reason: '表态参数只能由运行时在用户确认后注入',
      );
    });

    test('单库宿主（app 的装配）：载荷不带 profile，撤销照常', () async {
      final SrsCtlHost single = SrsCtlHost(
        open: (String? profile) async => SrsCtlTarget(env.ja),
      );
      await env.wrote();
      final OpInvoker invoker = OpInvoker(
        OpCatalog.build(srsCtlRoutes(single), srsCtlOpDescriptions(single)),
      );
      final String note = await _addNote(env.ja, '魚', sentence: 'old');
      final OpInvocation done = await invoker.invoke(
        'srs.notes.set-field',
        <String, Object?>{
          'targetField': 'Sentence',
          'value': 'new',
          'notes': <String>[note],
        },
        caller: OpCaller.model,
        captureUndo: true,
      );
      final Map<String, Object?> payload = roundTrip(done.undo!);
      expect(payload.containsKey('profile'), isFalse);
      expect(payload.keys.toSet(), <String>{'notes', 'undo'});
      expect(await env.wrote(), <String>{kJa});
      expect(
        (await invoker.catalog['srs.notes.set-field']!.undo!.revert(
          payload,
        )).status,
        OpUndoStatus.done,
      );
      expect(await _field(env.ja, note, 'Sentence'), 'old');
      expect(await env.wrote(), <String>{kJa});
    });
  });

  // 旧版本保留副本（D32）：目录与执行端由宿主给；查看状态原样转出；删除要表态，没表态不碰执行端；宿主没有目录回 422。
  group('路由：旧版本保留副本', () {
    SrsCtlHost hostWith(_FakeRetained fake, {String? dir = 'D:/lib'}) =>
        SrsCtlHost(
          open: (String? _) async => throw const CtlFailure.rejected('no'),
          libraryDir: () => dir,
          retainedCopy: fake,
        );

    test('状态原样转出；删除没表态 400、不碰执行端；表态后删', () async {
      final _FakeRetained fake = _FakeRetained();
      final List<CtlRoute> routes = srsCtlRoutes(hostWith(fake));
      expect(
        _map(await _call(routes, 'GET', '$kSrsCtlRoot/retained')),
        <String, Object?>{
          'copy': 'sealed',
          'bytes': 42,
          'migratedAtMs': 1,
          'firstSyncAtMs': null,
          'dueAtMs': 2,
          'due': false,
          'error': null,
        },
      );
      expect(fake.stateDirs, <String>['D:/lib']);
      await expectLater(
        _call(routes, 'POST', '$kSrsCtlRoot/retained/delete'),
        _failure(400),
      );
      expect(fake.deleted, isEmpty);
      expect(
        _map(
          await _call(
            routes,
            'POST',
            '$kSrsCtlRoot/retained/delete',
            <String, Object?>{'confirm': true},
          ),
        ),
        <String, Object?>{'deleted': true, 'freedBytes': 42, 'reason': null},
      );
      expect(fake.deleted, <String>['D:/lib']);
    });

    test('宿主没有库目录：422，不碰执行端', () async {
      final _FakeRetained fake = _FakeRetained();
      final List<CtlRoute> routes = srsCtlRoutes(hostWith(fake, dir: null));
      await expectLater(
        _call(routes, 'GET', '$kSrsCtlRoot/retained'),
        _failure(422),
      );
      await expectLater(
        _call(routes, 'POST', '$kSrsCtlRoot/retained/delete', <String, Object?>{
          'confirm': true,
        }),
        _failure(422),
      );
      expect(fake.stateDirs, isEmpty);
      expect(fake.deleted, isEmpty);
    });

    test('内核核对不过：409，原因原样带回', () async {
      final _FakeRetained fake = _FakeRetained()
        ..refuse = 'srs4.db failed its integrity check';
      final List<CtlRoute> routes = srsCtlRoutes(hostWith(fake));
      await expectLater(
        _call(routes, 'POST', '$kSrsCtlRoot/retained/delete', <String, Object?>{
          'confirm': true,
        }),
        throwsA(
          isA<CtlFailure>()
              .having((CtlFailure f) => f.status, 'status', 409)
              .having((CtlFailure f) => f.message, 'message', fake.refuse),
        ),
      );
    });
  });
}

class _FakeRetained implements SrsRetainedCopyBackend {
  final List<String> stateDirs = <String>[];
  final List<String> deleted = <String>[];
  String? refuse;

  @override
  Future<SrsRetainedCopyState> state(String dir, {required int nowMs}) async {
    stateDirs.add(dir);
    return const SrsRetainedCopyState(
      kind: SrsRetainedCopyKind.sealed,
      bytes: 42,
      migratedAtMs: 1,
      dueAtMs: 2,
    );
  }

  @override
  Future<SrsRetainedCopyDeletion> delete(String dir) async {
    final String? why = refuse;
    if (why != null) throw SrsCoreException(-1, why);
    deleted.add(dir);
    return const SrsRetainedCopyDeletion(deleted: true, freedBytes: 42);
  }
}
