import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/ctl_web_feeds_routes.dart';
import 'package:fushi/src/ops/op_gates.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/media/greader/greader_models.dart'
    show greaderItemId, greaderLongItemId;
import 'package:fushi_engine/media/greader/greader_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/memory_pref_store.dart';

/// RSS 聚合服务的操作：'web.feeds.status' / 'web.feeds.sync' / 'web.feeds.articles' /
/// 'web.feeds.mark' / 'web.feeds.sign-in' / 'web.feeds.sign-out'。
void main() {
  const String password = 'pw-never-shown';
  const String token = 'token-never-shown';

  late GReaderService service;
  late OpInvoker invoker;
  late bool online;
  late bool enabled;
  late Set<String> readIds;

  /// 非 null：服务器每页都给新编号和新的续传标记，却从不给条目；值是已给的页数。
  int? endlessPages;

  http.Response json(Object? body) => http.Response(jsonEncode(body), 200);

  Future<http.Response> answer(http.Request r) async {
    if (!online) throw http.ClientException('offline');
    switch (r.url.path.replaceFirst('/reader/api/0/', '')) {
      case '/accounts/ClientLogin':
        return r.bodyFields['Passwd'] == password
            ? http.Response('Auth=$token\n', 200)
            : http.Response('', 401);
      case 'token':
        return http.Response('T', 200);
      case 'subscription/list':
        return json(<String, Object?>{
          'subscriptions': <Object?>[
            <String, Object?>{'id': 'feed/1', 'title': 'NHK'},
          ],
        });
      case 'unread-count':
        return json(<String, Object?>{
          'unreadcounts': <Object?>[
            for (final String id in <String>['feed/1', GReaderStream.all])
              <String, Object?>{'id': id, 'count': 2 - readIds.length},
          ],
        });
      case 'stream/items/ids':
        if (endlessPages case final int page) {
          endlessPages = page + 1;
          return json(<String, Object?>{
            'itemRefs': <Object?>[
              <String, Object?>{'id': '${100 + page}'},
            ],
            'continuation': 'c$page',
          });
        }
        return json(<String, Object?>{
          'itemRefs': <Object?>[
            for (final String id in <String>['1', '2'])
              <String, Object?>{'id': id},
          ],
        });
      case 'stream/items/contents':
        if (endlessPages != null) {
          return json(<String, Object?>{'items': <Object?>[]});
        }
        return json(<String, Object?>{
          'items': <Object?>[
            for (final String id in <String>['1', '2'])
              <String, Object?>{
                'id': longId(id),
                'title': 'Article $id',
                'published': 1700000000,
                'canonical': <Object?>[
                  <String, Object?>{'href': 'https://news.test/$id'},
                ],
                'origin': <String, Object?>{'streamId': 'feed/1'},
                'categories': <String>[
                  if (readIds.contains(longId(id))) GReaderStream.read,
                ],
              },
          ],
        });
      case 'edit-tag':
        final Uri form = Uri(query: r.body);
        final List<String> ids =
            form.queryParametersAll['i'] ?? const <String>[];
        if (form.queryParameters['a'] == GReaderStream.read) {
          readIds.addAll(ids);
        }
        if (form.queryParameters['r'] == GReaderStream.read) {
          readIds.removeAll(ids);
        }
        return http.Response('OK', 200);
    }
    return http.Response('', 404);
  }

  setUp(() {
    online = true;
    enabled = true;
    readIds = <String>{};
    endlessPages = null;
    service = GReaderService(
      prefs: MemoryPrefStore(),
      client: MockClient(answer),
    );
    invoker = OpInvoker(
      OpCatalog.build(<CtlRoute>[
        for (final FushiOp op in buildWebFeedsOpsFor(
          service: () => service,
          gates: OpGates.fake(moduleOn: (_) => enabled),
        ))
          op.route,
      ], const <OpDescription>[]),
    );
  });
  tearDown(() => service.dispose());

  Future<OpInvocation> invoke(
    String id, [
    Map<String, Object?> args = const <String, Object?>{},
    OpCaller caller = OpCaller.user,
  ]) => invoker.invoke(
    id,
    args,
    caller: caller,
    captureUndo: invoker.catalog[id]!.undo != null,
  );

  Future<Map<String, Object?>> result(
    String id, [
    Map<String, Object?> args = const <String, Object?>{},
  ]) async => ((await invoke(id, args)).result! as Map).cast<String, Object?>();

  const Map<String, Object?> credentials = <String, Object?>{
    'server': 'https://rss.test',
    'username': 'alice',
    'password': password,
  };

  Matcher failure(int status) => throwsA(
    isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', status),
  );

  test('登录：回包有账号与订阅，任何回包都没有密码和令牌；AI 不能登录', () async {
    await expectLater(
      invoke('web.feeds.sign-in', credentials, OpCaller.model),
      throwsA(isA<CtlFailure>()),
    );
    expect(service.account, isNull);
    await expectLater(
      invoke('web.feeds.sign-in', <String, Object?>{
        ...credentials,
        'password': 'wrong',
      }),
      failure(422),
    );
    final Map<String, Object?> signedIn = await result(
      'web.feeds.sign-in',
      credentials,
    );
    expect(signedIn['username'], 'alice');
    expect(signedIn['unread'], 2);
    final String all = jsonEncode(<Object?>[
      signedIn,
      await result('web.feeds.status'),
      await result('web.feeds.sync'),
      await result('web.feeds.articles'),
    ]);
    expect(all, isNot(contains(password)));
    expect(all, isNot(contains(token)));
    expect((await result('web.feeds.sign-out'))['signedIn'], isFalse);
    await expectLater(invoke('web.feeds.articles'), failure(409));
  });

  test('标已读：只记真改了的，撤销只还原仍是那次标成的值', () async {
    await invoke('web.feeds.sign-in', credentials);
    final List<String> ids = <String>[
      for (final Object? a
          in (await result('web.feeds.articles'))['articles']! as List<Object?>)
        (a! as Map)['id']! as String,
    ];
    expect(ids, hasLength(2));
    await expectLater(
      invoke('web.feeds.mark', <String, Object?>{'ids': ids}),
      failure(400),
    );
    await expectLater(
      invoke('web.feeds.mark', <String, Object?>{
        'ids': <String>['ffffffffffffffff'],
        'read': true,
      }),
      failure(404),
    );
    await service.mark(
      <String>[ids.first],
      flag: GReaderFlag.read,
      value: true,
    );
    final OpInvocation done = await invoke('web.feeds.mark', <String, Object?>{
      'ids': ids,
      'read': true,
    });
    expect((done.result! as Map)['changed'], 1);
    expect(readIds, hasLength(2));

    final OpUndo undo = invoker.catalog['web.feeds.mark']!.undo!;
    expect(
      (await undo.revert(done.undo!.storagePayload)).status,
      OpUndoStatus.done,
    );
    await service.submitPending();
    expect(service.entry(ids.first)!.read, isTrue);
    expect(service.entry(ids.last)!.read, isFalse);
    expect(readIds, hasLength(1));
    expect(
      (await undo.revert(done.undo!.storagePayload)).status,
      OpUndoStatus.superseded,
    );
  });

  test('断网时标记照样成功、列在 pending；列表给本机留着的并说明原因', () async {
    await invoke('web.feeds.sign-in', credentials);
    final List<Object?> articles =
        (await result('web.feeds.articles'))['articles']! as List<Object?>;
    online = false;
    final Map<String, Object?> marked = await result(
      'web.feeds.mark',
      <String, Object?>{
        'ids': <Object?>[(articles.first! as Map)['id']],
        'read': true,
      },
    );
    expect(marked['pending'], 1);
    expect(marked['problem'], 'unavailable');
    final Map<String, Object?> offline = await result(
      'web.feeds.articles',
      <String, Object?>{'stream': 'feed/1'},
    );
    expect(offline['problem'], 'unavailable');
    expect(offline['articles'], hasLength(2));
    await expectLater(invoke('web.feeds.sync'), failure(502));
    online = true;
    expect((await result('web.feeds.sync'))['pending'], 0);
    expect(readIds, hasLength(1));
  });

  test('服务器只给编号、不给条目：取到没有新文章就停，不会一直翻', () async {
    await invoke('web.feeds.sign-in', credentials);
    endlessPages = 0;
    final Map<String, Object?> listed = await result(
      'web.feeds.articles',
      <String, Object?>{'stream': 'all'},
    );
    expect(listed['articles'], isEmpty);
    expect(endlessPages, lessThan(5));
  });

  test('「浏览器」模块关着时都不可用', () async {
    enabled = false;
    await expectLater(invoke('web.feeds.status'), throwsA(isA<CtlFailure>()));
    await expectLater(
      invoke('web.feeds.sign-in', credentials),
      throwsA(isA<CtlFailure>()),
    );
    expect(service.account, isNull);
  });
}

String longId(String id) => greaderLongItemId(greaderItemId(id)!);
