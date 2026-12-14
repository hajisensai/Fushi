// 反馈接口的客户端契约（服务端：services/leaderboard/src/feedback.js）：
// 反馈人接口不签名、凭 X-Fushi-Ticket；提交按 linkAccount 决定签不签；开发者接口签名；
// 附件 409 slot_taken 视为已传。

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:fushi_engine/feedback/feedback_models.dart';
import 'package:fushi_engine/leaderboard/leaderboard_client.dart';
import 'package:fushi_engine/leaderboard/leaderboard_identity.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

final LeaderboardIdentity _id = LeaderboardIdentity.generate(random: Random(7));

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: <String, String>{'content-type': 'application/json'},
);

Map<String, dynamic> _summary(String id, {String status = 'open'}) =>
    <String, dynamic>{
      'id': id,
      'category': 'bug',
      'title': 't-$id',
      'status': status,
      'createdAt': 1,
      'updatedAt': 2,
      'devReplyAt': null,
      'userReplyAt': null,
    };

({LeaderboardClient client, List<http.Request> requests}) _harness(
  Future<http.Response> Function(http.Request r) handler, {
  LeaderboardIdentity? identity,
}) {
  final List<http.Request> requests = <http.Request>[];
  final LeaderboardClient client = LeaderboardClient(
    baseUrl: Uri.parse('https://rank.example'),
    httpClientFactory: () async => MockClient((http.Request r) {
      requests.add(r);
      return handler(r);
    }),
    identity: identity,
  );
  return (client: client, requests: requests);
}

void main() {
  test('提交：有账户且 linkAccount 时签名；关掉 linkAccount 匿名', () async {
    final h = _harness(
      (http.Request r) async => _json(<String, dynamic>{
        'id': 'abcdefghij',
        'ticket': 'T' * 32,
        'status': 'open',
        'createdAt': 5,
        'updatedAt': 5,
      }, 201),
      identity: _id,
    );
    final FeedbackReceipt r = await h.client.submitFeedback(
      category: FeedbackCategory.suggestion,
      title: 'hi',
      body: 'body',
      contact: 'tg',
      meta: <String, Object?>{'app_version': '1.0'},
    );
    expect(r.id, 'abcdefghij');
    expect(r.ticket, 'T' * 32);
    final http.Request signed = h.requests.single;
    expect(signed.method, 'POST');
    expect(signed.url.path, '/v1/feedback');
    expect(signed.headers['X-Fushi-Account'], _id.accountId);
    expect(jsonDecode(signed.body), <String, dynamic>{
      'category': 'suggestion',
      'title': 'hi',
      'body': 'body',
      'contact': 'tg',
      'meta': <String, dynamic>{'app_version': '1.0'},
    });

    await h.client.submitFeedback(
      category: FeedbackCategory.bug,
      title: 'x',
      body: 'y',
      linkAccount: false,
    );
    expect(h.requests.last.headers.containsKey('X-Fushi-Account'), isFalse);
    expect(h.requests.last.headers.containsKey('X-Fushi-Sig'), isFalse);
    expect(
      (jsonDecode(h.requests.last.body) as Map<String, dynamic>).containsKey(
        'submissionKey',
      ),
      isFalse,
      reason: '没给幂等键就不带（服务端照旧随机回执）',
    );

    // 幂等键：原样放进请求体（服务端按它重放同一张回执）。
    await h.client.submitFeedback(
      category: FeedbackCategory.bug,
      title: 'x',
      body: 'y',
      submissionKey: 'K' * 32,
    );
    expect(
      (jsonDecode(h.requests.last.body)
          as Map<String, dynamic>)['submissionKey'],
      'K' * 32,
    );
  });

  test('附件：带 ticket、不签名；409 slot_taken 当成功；其它错误抛出', () async {
    int calls = 0;
    final h = _harness((http.Request r) async {
      calls++;
      if (calls == 1) return _json(<String, dynamic>{'slot': 's0'}, 201);
      if (calls == 2) {
        return _json(<String, dynamic>{'error': 'slot_taken'}, 409);
      }
      return _json(<String, dynamic>{'error': 'not_an_image'}, 415);
    }, identity: _id);
    final Uint8List png = Uint8List.fromList(<int>[0x89, 0x50, 0x4e, 0x47]);
    await h.client.uploadFeedbackAttachment('abcdefghij', 'tk', 's0', png);
    await h.client.uploadFeedbackAttachment('abcdefghij', 'tk', 's0', png);
    await expectLater(
      h.client.uploadFeedbackAttachment('abcdefghij', 'tk', 's1', png),
      throwsA(
        isA<LeaderboardApiException>().having(
          (LeaderboardApiException e) => e.code,
          'code',
          'not_an_image',
        ),
      ),
    );
    final http.Request first = h.requests.first;
    expect(first.method, 'PUT');
    expect(first.url.path, '/v1/feedback/abcdefghij/attachments/s0');
    expect(first.headers['X-Fushi-Ticket'], 'tk');
    expect(first.headers.containsKey('X-Fushi-Sig'), isFalse);
    expect(first.bodyBytes, png);
    expect(
      () => h.client.uploadFeedbackAttachment('abcdefghij', 'tk', 's9', png),
      throwsArgumentError,
    );
  });

  test('样本文件：流式 PUT f0..f2、带 ticket 与编码后的原文件名；越界槽位 / 体积本机就拒', () async {
    final h = _harness(
      (http.Request r) async => r.url.path.endsWith('/f1')
          ? _json(<String, dynamic>{'error': 'slot_taken'}, 409)
          : _json(<String, dynamic>{'slot': 'f0'}, 201),
      identity: _id,
    );
    final List<int> sent = <int>[];
    await h.client.uploadFeedbackFile(
      'abcdefghij',
      'T' * 32,
      slot: 'f0',
      name: '第1話 字幕.srt',
      body: Stream<List<int>>.value(utf8.encode('ab')),
      length: 2,
      onProgress: sent.add,
    );
    final http.Request r = h.requests.single;
    expect(r.method, 'PUT');
    expect(r.url.path, '/v1/feedback/abcdefghij/attachments/f0');
    expect(r.headers['X-Fushi-Ticket'], 'T' * 32);
    expect(r.headers['X-Fushi-Account'], isNull);
    expect(Uri.decodeComponent(r.headers['X-Fushi-File-Name']!), '第1話 字幕.srt');
    expect(r.headers['X-Fushi-File-Name'], isNot(contains(' ')));
    expect(r.bodyBytes, utf8.encode('ab'));
    expect(sent, <int>[2]);

    // 同槽位 409 slot_taken = 上次已传成功。
    await h.client.uploadFeedbackFile(
      'abcdefghij',
      'T' * 32,
      slot: 'f1',
      name: 'a.md',
      body: Stream<List<int>>.value(<int>[0x61]),
      length: 1,
    );
    expect(
      () => h.client.uploadFeedbackFile(
        'abcdefghij',
        'T' * 32,
        slot: 'v0',
        name: 'a.md',
        body: const Stream<List<int>>.empty(),
        length: 1,
      ),
      throwsArgumentError,
    );
    expect(
      () => h.client.uploadFeedbackFile(
        'abcdefghij',
        'T' * 32,
        slot: 'f2',
        name: 'a.mkv',
        body: const Stream<List<int>>.empty(),
        length: FeedbackLimits.fileMaxBytes + 1,
      ),
      throwsArgumentError,
    );
    expect(h.requests, hasLength(2));
  });

  test('附件元数据：样本文件带原文件名', () {
    final FeedbackAttachmentInfo a =
        FeedbackAttachmentInfo.fromJson(<String, dynamic>{
          'slot': 'f0',
          'kind': 'file',
          'bytes': 3,
          'type': 'application/octet-stream',
          'name': 'notes.md',
        });
    expect(a.isFile, isTrue);
    expect(a.name, 'notes.md');
    expect(FeedbackLimits.isFileSlot('f2'), isTrue);
    expect(FeedbackLimits.isFileSlot('f3'), isFalse);
    expect(FeedbackLimits.fileSlot(1), 'f1');
  });

  test('批量进度 / 详情 / 追加说明：不签名，ticket 在 body 或头里', () async {
    final h = _harness((http.Request r) async {
      if (r.url.path == '/v1/feedback/status') {
        return _json(<String, dynamic>{
          'items': <Object>[_summary('abcdefghij', status: 'in_progress')],
        });
      }
      return _json(<String, dynamic>{
        ..._summary('abcdefghij', status: 'resolved'),
        'devReplyAt': 9,
        'body': 'b',
        'attachments': <Object>[
          <String, dynamic>{
            'slot': 'log',
            'kind': 'log',
            'bytes': 10,
            'type': 'application/gzip',
          },
        ],
        'messages': <Object>[
          <String, dynamic>{
            'id': 1,
            'author': 'dev',
            'body': 'fixed',
            'status': 'resolved',
            'createdAt': 9,
            'nickname': 'dev',
          },
        ],
      }, r.method == 'POST' ? 201 : 200);
    }, identity: _id);
    final List<FeedbackSummary> s = await h.client.feedbackStatuses(
      <({String id, String ticket})>[(id: 'abcdefghij', ticket: 'tk')],
    );
    expect(s.single.status, FeedbackStatus.inProgress);
    expect(jsonDecode(h.requests.last.body), <String, dynamic>{
      'items': <Object>[
        <String, dynamic>{'id': 'abcdefghij', 'ticket': 'tk'},
      ],
    });
    expect(h.requests.last.headers.containsKey('X-Fushi-Sig'), isFalse);

    final FeedbackDetail d = await h.client.feedbackDetail('abcdefghij', 'tk');
    expect(h.requests.last.headers['X-Fushi-Ticket'], 'tk');
    expect(d.status, FeedbackStatus.resolved);
    expect(d.summary.devReplyAt, 9);
    expect(d.attachments.single.isLog, isTrue);
    expect(d.messages.single.fromDeveloper, isTrue);
    expect(d.messages.single.status, FeedbackStatus.resolved);

    await h.client.addFeedbackMessage('abcdefghij', 'tk', 'more');
    expect(h.requests.last.url.path, '/v1/feedback/abcdefghij/messages');
    expect(jsonDecode(h.requests.last.body), <String, dynamic>{'body': 'more'});

    expect(
      await h.client.feedbackStatuses(const <({String id, String ticket})>[]),
      isEmpty,
    );
  });

  test('开发者接口：签名；列表带筛选与游标；改状态 + 回复；附件按文本取', () async {
    final h = _harness((http.Request r) async {
      if (r.url.path == '/v1/dev/feedback') {
        return _json(<String, dynamic>{
          'items': <Object>[
            <String, dynamic>{
              ..._summary('abcdefghij'),
              'hasAccount': true,
              'attachments': 2,
              'awaitingDev': true,
              'flags': <Object>[
                'injection',
                'duplicate:zzzzzzzzzz',
                'future_flag',
              ],
            },
          ],
          'next': '2:abcdefghij',
        });
      }
      if (r.url.path.endsWith('/attachments/log')) {
        return http.Response('line', 200);
      }
      return _json(<String, dynamic>{
        ..._summary('abcdefghij', status: 'in_progress'),
        'body': 'b',
        'contact': 'c',
        'meta': <String, dynamic>{'platform': 'android'},
        'origin': <String, dynamic>{'country': 'JP', 'signed': true},
        'reporter': <String, dynamic>{
          'id': 'acc',
          'nickname': 'neko',
          'discriminator': 7,
        },
        'attachments': <Object>[],
        'messages': <Object>[],
      });
    }, identity: _id);
    final FeedbackInboxPage page = await h.client.devFeedbackList(
      status: 'active',
      cursor: '1:zz',
    );
    expect(page.items.single.awaitingDev, isTrue);
    expect(page.items.single.attachmentCount, 2);
    expect(page.next, '2:abcdefghij');
    // 风险标记：认识的解析，不认识的（新服务端加的）忽略。
    expect(page.items.single.flags, <String>[
      'injection',
      'duplicate:zzzzzzzzzz',
      'future_flag',
    ]);
    final List<FeedbackFlag?> parsed = page.items.single.flags
        .map(FeedbackFlag.parse)
        .toList();
    expect(parsed[0], isA<FeedbackInjectionFlag>());
    expect((parsed[1]! as FeedbackDuplicateFlag).ofId, 'zzzzzzzzzz');
    expect(parsed[2], isNull);
    expect(h.requests.last.url.queryParameters, <String, String>{
      'status': 'active',
      'cursor': '1:zz',
    });
    expect(h.requests.last.headers['X-Fushi-Account'], _id.accountId);

    final FeedbackDetail d = await h.client.devUpdateFeedback(
      'abcdefghij',
      status: FeedbackStatus.inProgress,
      reply: 'on it',
    );
    expect(jsonDecode(h.requests.last.body), <String, dynamic>{
      'status': 'in_progress',
      'reply': 'on it',
    });
    expect(d.reporter!.handle, 'neko#0007');
    expect(d.meta['platform'], 'android');
    expect(d.origin, <String, Object?>{'country': 'JP', 'signed': true});

    final Uint8List log = await h.client.devFeedbackAttachment(
      'abcdefghij',
      'log',
      asText: true,
    );
    expect(utf8.decode(log), 'line');
    expect(h.requests.last.url.queryParameters['view'], 'text');

    final LeaderboardClient anon = _harness(
      (http.Request r) async => _json(<String, dynamic>{}),
    ).client;
    expect(() => anon.devFeedbackList(), throwsStateError);
  });

  test('开发者批改：签名 POST /notes，body 只带 devNote；AI 总结与批改字段解析', () async {
    final h = _harness((http.Request r) async {
      if (r.url.path == '/v1/dev/feedback') {
        return _json(<String, dynamic>{
          'items': <Object>[
            <String, dynamic>{
              ..._summary('abcdefghij'),
              'aiSummary': '阅读器白屏',
              'hasDevNote': true,
            },
            _summary('klmnopqrst'),
          ],
          'next': null,
        });
      }
      final String note =
          (jsonDecode(r.body) as Map<String, dynamic>)['devNote'] as String;
      return _json(<String, dynamic>{
        ..._summary('abcdefghij'),
        'body': 'b',
        'attachments': <Object>[],
        'messages': <Object>[],
        'aiSummary': '阅读器白屏',
        'aiSummaryAt': 11,
        'devNote': note,
        'devNoteAt': note.isEmpty ? null : 12,
      });
    }, identity: _id);

    final FeedbackInboxPage page = await h.client.devFeedbackList();
    expect(page.items.first.aiSummary, '阅读器白屏');
    expect(page.items.first.hasDevNote, isTrue);
    // 旧服务端 / 没生成过：缺字段即 null / false。
    expect(page.items.last.aiSummary, isNull);
    expect(page.items.last.hasDevNote, isFalse);

    final FeedbackDetail d = await h.client.devUpdateFeedbackNote(
      'abcdefghij',
      '根因在分页脚本',
    );
    final http.Request req = h.requests.last;
    expect(req.method, 'POST');
    expect(req.url.path, '/v1/dev/feedback/abcdefghij/notes');
    expect(req.headers['X-Fushi-Account'], _id.accountId);
    expect(req.headers.containsKey('X-Fushi-Sig'), isTrue);
    expect(jsonDecode(req.body), <String, dynamic>{'devNote': '根因在分页脚本'});
    expect(d.aiSummary, '阅读器白屏');
    expect(d.aiSummaryAt, 11);
    expect(d.devNote, '根因在分页脚本');
    expect(d.devNoteAt, 12);
    expect(d.summary.hasDevNote, isTrue);

    // 空串 = 清除：照发空串，回来的空批改解析成 null。
    final FeedbackDetail cleared = await h.client.devUpdateFeedbackNote(
      'abcdefghij',
      '',
    );
    expect(jsonDecode(h.requests.last.body), <String, dynamic>{'devNote': ''});
    expect(cleared.devNote, isNull);
    expect(cleared.devNoteAt, isNull);
    expect(cleared.summary.hasDevNote, isFalse);

    // 反馈人视角（不带这些字段）全部为空。
    final FeedbackDetail reporterView =
        FeedbackDetail.fromJson(<String, dynamic>{
          ..._summary('abcdefghij'),
          'body': 'b',
          'attachments': <Object>[],
          'messages': <Object>[],
        });
    expect(reporterView.aiSummary, isNull);
    expect(reporterView.aiSummaryAt, isNull);
    expect(reporterView.devNote, isNull);
    expect(reporterView.devNoteAt, isNull);

    final LeaderboardClient anon = _harness(
      (http.Request r) async => _json(<String, dynamic>{}),
    ).client;
    expect(
      () => anon.devUpdateFeedbackNote('abcdefghij', 'x'),
      throwsStateError,
    );
  });

  test('APNs 推送令牌：凭 ticket 不签名 PUT 登记 / DELETE 注销', () async {
    final h = _harness(
      (http.Request r) async => _json(<String, dynamic>{
        'registered': r.method == 'PUT',
        if (r.method == 'PUT') 'delivering': true,
      }),
      identity: _id,
    );
    expect(
      await h.client.registerFeedbackPushToken(
        'abcdefghij',
        'T' * 32,
        token: 'ab' * 32,
        lang: 'zh-CN',
      ),
      isTrue,
    );
    await h.client.unregisterFeedbackPushToken(
      'abcdefghij',
      'T' * 32,
      token: 'ab' * 32,
    );
    final http.Request put = h.requests[0];
    expect(put.method, 'PUT');
    expect(put.url.path, '/v1/feedback/abcdefghij/push');
    expect(put.headers['X-Fushi-Ticket'], 'T' * 32);
    expect(put.headers.containsKey('X-Fushi-Sig'), isFalse);
    expect(jsonDecode(put.body), <String, dynamic>{
      'token': 'ab' * 32,
      'lang': 'zh-CN',
    });
    final http.Request del = h.requests[1];
    expect(del.method, 'DELETE');
    expect(del.url.path, '/v1/feedback/abcdefghij/push');
    expect(jsonDecode(del.body), <String, dynamic>{'token': 'ab' * 32});
  });

  test('APNs 推送令牌：账户条目（ticket 为空串）凭账户签名登记 / 注销；没有账户直接抛', () async {
    final h = _harness(
      (http.Request r) async => _json(<String, dynamic>{
        'registered': r.method == 'PUT',
        if (r.method == 'PUT') 'delivering': false,
      }),
      identity: _id,
    );
    expect(
      await h.client.registerFeedbackPushToken(
        'abcdefghij',
        '',
        token: 'ab' * 32,
        lang: 'en',
      ),
      isFalse,
    );
    await h.client.unregisterFeedbackPushToken(
      'abcdefghij',
      '',
      token: 'ab' * 32,
    );
    for (final http.Request r in h.requests) {
      expect(r.url.path, '/v1/feedback/abcdefghij/push');
      expect(r.headers.containsKey('X-Fushi-Ticket'), isFalse);
      expect(r.headers['X-Fushi-Account'], _id.accountId);
      expect(r.headers.containsKey('X-Fushi-Sig'), isTrue);
    }
    expect(h.requests.map((http.Request r) => r.method), <String>[
      'PUT',
      'DELETE',
    ]);

    final LeaderboardClient anon = _harness(
      (http.Request r) async => _json(<String, dynamic>{}),
    ).client;
    expect(
      () => anon.registerFeedbackPushToken(
        'abcdefghij',
        '',
        token: 'ab' * 32,
        lang: 'en',
      ),
      throwsStateError,
    );
  });
  test('槽位校验只认生成的线协议常量：契约里的槽位全放行，越界的 s{n} / f{n} 本机就拒', () async {
    final h = _harness(
      (http.Request r) async => r.method == 'GET'
          ? http.Response.bytes(<int>[1, 2, 3], 200)
          : _json(<String, dynamic>{'slot': r.url.pathSegments.last}, 201),
      identity: _id,
    );
    final Uint8List bytes = Uint8List.fromList(<int>[0x1f, 0x8b, 0]);
    for (final String slot in <String>[
      FeedbackLimits.logSlot,
      ...FeedbackLimits.screenshotSlots,
    ]) {
      await h.client.uploadFeedbackAttachment('abcdefghij', 'tk', slot, bytes);
      expect(h.requests.last.url.pathSegments.last, slot);
    }
    for (final String slot in FeedbackLimits.screenshotSlots) {
      expect(await h.client.feedbackScreenshot('abcdefghij', 'tk', slot), <int>[
        1,
        2,
        3,
      ]);
      expect(h.requests.last.url.pathSegments.last, slot);
    }
    for (final String slot in FeedbackLimits.fileSlots) {
      await h.client.uploadFeedbackFile(
        'abcdefghij',
        'tk',
        slot: slot,
        name: 'a.md',
        body: Stream<List<int>>.value(<int>[0x61]),
        length: 1,
      );
      expect(h.requests.last.url.pathSegments.last, slot);
    }
    final int sent = h.requests.length;

    final String sOver = 's${FeedbackLimits.screenshots}';
    final String fOver = 'f${FeedbackLimits.files}';
    for (final String bad in <String>[sOver, fOver, FeedbackLimits.videoSlot]) {
      expect(
        () => h.client.uploadFeedbackAttachment('abcdefghij', 'tk', bad, bytes),
        throwsArgumentError,
        reason: bad,
      );
    }
    for (final String bad in <String>[
      sOver,
      FeedbackLimits.logSlot,
      FeedbackLimits.fileSlot(0),
    ]) {
      expect(
        () => h.client.feedbackScreenshot('abcdefghij', 'tk', bad),
        throwsArgumentError,
        reason: bad,
      );
    }
    for (final String bad in <String>[
      fOver,
      FeedbackLimits.screenshotSlot(0),
    ]) {
      expect(
        () => h.client.uploadFeedbackFile(
          'abcdefghij',
          'tk',
          slot: bad,
          name: 'a.md',
          body: const Stream<List<int>>.empty(),
          length: 1,
        ),
        throwsArgumentError,
        reason: bad,
      );
    }
    expect(h.requests.length, sent, reason: '越界槽位不该发出请求');
  });
}
