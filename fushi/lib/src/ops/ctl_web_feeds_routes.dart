import 'dart:math' as math;

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/media/greader/greader_service.dart';

import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/web_browser/data/web_feeds_account_provider.dart';

/// RSS 聚合服务的操作实现（声明见 [WebFeedsOps]）：与「网站订阅」页读写同一个
/// [GReaderService]（同一条待发送队列）。
///
/// 密码是凭据：只收用户本人经 CLI 给的值，模型（AI 助手）调用登录一律拒绝（spec §10：
/// AI 不写凭据，也不能把凭据送去它选的地址）；任何回包都只有服务器地址与用户名。
List<FushiOp> buildWebFeedsOps(OpContext context) => buildWebFeedsOpsFor(
  service: () => context.ref.read(webFeedsAccountProvider),
  gates: context.gates,
);

/// 操作本体：服务按回调注入（测试给假 HTTP）。
List<FushiOp> buildWebFeedsOpsFor({
  required GReaderService Function() service,
  required OpGates gates,
}) {
  final OpGate web = gates.module(ModuleId.web, '「浏览器」模块已关闭（设置 › 功能模块）');

  GReaderService signedIn() {
    final GReaderService s = service();
    if (s.account == null) {
      throw const CtlFailure.conflict('还没有登录 RSS 聚合服务');
    }
    return s;
  }

  return <FushiOp>[
    WebFeedsOps.status.bind(
      availability: web,
      handler: (OpArgs args) async => _status(service()),
    ),
    WebFeedsOps.sync.bind(
      availability: web,
      availabilityFor: gates.writes,
      handler: (OpArgs args) async {
        final GReaderService s = signedIn();
        await _translated(s.refresh);
        return _status(s);
      },
    ),
    WebFeedsOps.articles.bind(
      availability: web,
      availabilityFor: gates.writes,
      handler: (OpArgs args) async {
        final GReaderService s = signedIn();
        final int limit = math.min(
          args.integer(WebFeedsOps.limit) ?? WebFeedsOps.defaultLimit,
          WebFeedsOps.maxLimit,
        );
        final GReaderListing listing = await s.open(
          _streamOf(args.text(WebFeedsOps.stream)),
        );
        // 每轮至少多出一篇才接着取：服务器只给编号、不给条目时不会一直翻下去。
        int before = -1;
        while (listing.failure == null &&
            listing.hasMore &&
            listing.ids.length > before &&
            listing.ids.length < limit) {
          before = listing.ids.length;
          await s.more(listing);
        }
        return <String, Object?>{
          'articles': <Object?>[
            for (final String id in listing.ids.take(limit))
              if (s.entry(id) case final GReaderEntry e) e.toJson(),
          ],
          if (listing.failure case final GReaderFailure f) 'problem': f.name,
        };
      },
    ),
    WebFeedsOps.mark.bind(
      availability: web,
      availabilityFor: gates.writes,
      handler: (OpArgs args) async {
        final GReaderService s = signedIn();
        final Map<GReaderFlag, bool> wanted = <GReaderFlag, bool>{
          if (args.boolean(WebFeedsOps.read) case final bool v)
            GReaderFlag.read: v,
          if (args.boolean(WebFeedsOps.starred) case final bool v)
            GReaderFlag.starred: v,
        };
        if (wanted.isEmpty) {
          throw CtlFailure.badRequest(
            '${WebFeedsOps.read.name} / ${WebFeedsOps.starred.name} 至少给一个',
          );
        }
        final Set<String> ids = args.strings(WebFeedsOps.articleIds).toSet();
        for (final String id in ids) {
          // 不认识的 id 没有「改之前」可记，撤销就无从谈起：先列出来再标。
          if (s.entry(id) == null) {
            throw CtlFailure.notFound(
              '本机没有这篇文章：$id（先用 web.feeds.articles 列出来）',
            );
          }
        }
        final Map<String, Object?> changes = <String, Object?>{};
        final Set<String> changed = <String>{};
        for (final MapEntry<GReaderFlag, bool> w in wanted.entries) {
          final List<String> affected = <String>[
            for (final String id in ids)
              if (s.entry(id)!.flag(w.key) != w.value) id,
          ];
          if (affected.isEmpty) continue;
          await s.mark(affected, flag: w.key, value: w.value);
          changed.addAll(affected);
          changes[w.key.name] = <String, Object?>{
            'ids': affected,
            'value': w.value,
          };
        }
        args.undoReceipt?.data.addAll(<String, Object?>{
          'account': _accountKey(s.account!),
          ...changes,
        });
        await s.submitPending();
        return <String, Object?>{
          'changed': changed.length,
          'pending': s.pendingCount,
          if (s.problem case final GReaderFailure f) 'problem': f.name,
        };
      },
      undo: opCustomUndo(
        ownedFields: <String>{
          for (final GReaderFlag flag in GReaderFlag.values) flag.name,
        },
        affectedFields: (Map<String, Object?> payload) => <String>{
          for (final GReaderFlag flag in GReaderFlag.values)
            if (payload[flag.name] != null) flag.name,
        },
        payloadOf:
            (CtlCall call, Map<String, Object?> before, Object? result) =>
                <String, Object?>{...?call.undoReceipt?.data},
        restore: ConditionalRestore(
          (Map<String, Object?> payload, Set<String> fields) =>
              _undoMark(service(), payload, fields),
        ),
      ),
    ),
    WebFeedsOps.signIn.bind(
      availability: web,
      availabilityFor: gates.writes,
      handler: (OpArgs args) async {
        if (args.fromModel) {
          throw const CtlFailure.rejected('登录要用密码，只能由用户本人输入，AI 不经手');
        }
        final GReaderService s = service();
        try {
          await _translated(
            () => s.signIn(
              server: args.requiredText(WebFeedsOps.server),
              username: args.requiredText(WebFeedsOps.username),
              password: args.rawText(WebFeedsOps.password)!,
            ),
          );
        } on FormatException {
          throw const CtlFailure.badRequest('服务器地址不对：要 http(s) 地址，不带账号与查询串');
        }
        await _translated(s.refresh);
        return _status(s);
      },
    ),
    WebFeedsOps.signOut.bind(
      availability: web,
      availabilityFor: gates.writes,
      handler: (OpArgs args) async {
        final GReaderService s = service();
        await s.signOut();
        return _status(s);
      },
    ),
  ];
}

String _streamOf(String? name) => switch (name) {
  null || 'unread' => GReaderStream.unread,
  'starred' => GReaderStream.starred,
  'all' => GReaderStream.all,
  _ => name,
};

String _accountKey(GReaderAccountInfo a) => '${a.username}@${a.server}';

Map<String, Object?> _status(GReaderService s) {
  final GReaderAccountInfo? account = s.account;
  if (account == null) return const <String, Object?>{'signedIn': false};
  return <String, Object?>{
    'signedIn': true,
    'server': account.server.toString(),
    'username': account.username,
    'pending': s.pendingCount,
    if (s.problem case final GReaderFailure f) 'problem': f.name,
    'unread': ?s.unreadCount(GReaderStream.all),
    'subscriptions': <Object?>[
      for (final GReaderSubscription sub in s.subscriptions)
        <String, Object?>{...sub.toJson(), 'unread': ?s.unreadCount(sub.id)},
    ],
  };
}

/// 只把「现在仍是那次标成的值」的改回去；之后又标过的、已经换了账号的不动。
Future<OpUndoOutcome> _undoMark(
  GReaderService s,
  Map<String, Object?> payload,
  Set<String> fields,
) async {
  if (s.account == null || payload['account'] != _accountKey(s.account!)) {
    return const OpUndoOutcome.superseded('已经不是当时登录的账号');
  }
  int restored = 0;
  int kept = 0;
  for (final GReaderFlag flag in GReaderFlag.values) {
    if (!fields.contains(flag.name)) continue;
    if (payload[flag.name] case {
      'ids': final List<Object?> ids,
      'value': final bool value,
    }) {
      final List<String> back = <String>[
        for (final Object? id in ids)
          if (id is String && s.entry(id)?.flag(flag) == value) id,
      ];
      kept += ids.length - back.length;
      if (back.isEmpty) continue;
      await s.mark(back, flag: flag, value: !value);
      restored += back.length;
    } else {
      return const OpUndoOutcome.failed('撤销载荷不完整');
    }
  }
  if (restored == 0) return const OpUndoOutcome.superseded();
  return kept == 0
      ? const OpUndoOutcome.done()
      : OpUndoOutcome.partial('改回 $restored 处；之后又标过或本机已没有的 $kept 处没动');
}

Future<void> _translated(Future<void> Function() call) async {
  try {
    await call();
  } on GReaderException catch (e) {
    throw CtlFailure(
      switch (e.failure) {
        GReaderFailure.unavailable || GReaderFailure.badResponse => 502,
        GReaderFailure.otherAccount => 409,
        GReaderFailure.signInRejected ||
        GReaderFailure.notAService ||
        GReaderFailure.refused => 422,
      },
      'feeds_${_snake(e.failure.name)}',
      switch (e.failure) {
        GReaderFailure.signInRejected => '服务器不认这个用户名或密码（要用聚合服务里单独设的 API 密码）',
        GReaderFailure.notAService => '这个地址上没有 Google Reader 兼容接口',
        GReaderFailure.unavailable => '连不上 RSS 聚合服务，或它暂时出错',
        GReaderFailure.refused => 'RSS 聚合服务拒绝了请求',
        GReaderFailure.badResponse => 'RSS 聚合服务的应答看不懂',
        GReaderFailure.otherAccount => '已经登录着另一个账号，先退出',
      },
    );
  }
}

String _snake(String name) => name.replaceAllMapped(
  RegExp('[A-Z]'),
  (Match m) => '_${m[0]!.toLowerCase()}',
);
