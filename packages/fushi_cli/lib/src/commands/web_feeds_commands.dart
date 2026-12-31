import 'dart:io';

import 'package:args/args.dart';

import 'package:fushi_cli/src/commands/settings_commands.dart'
    show readCtlSecretFromStdin;
import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/specs/web_feeds_ops.dart';

/// `fushi_cli web feeds…`：自建 RSS 聚合服务（FreshRSS、Miniflux……）的账号与文章。声明在
/// [WebFeedsOps]，app 侧实现见 `fushi/lib/src/ops/ctl_web_feeds_routes.dart`。密码只从标准
/// 输入或环境变量读，不收命令行明文（会留在 shell 历史与进程列表里）。
const List<CtlCommandSpec> webFeedsCommands = <CtlCommandSpec>[
  CtlCommandSpec(
    name: 'feeds',
    summary: 'RSS 聚合服务：登录状态、订阅与未读数、待发送的改动（--sync 先联网同步）',
    configure: _configureStatus,
    op: WebFeedsOps.status,
    call: _callStatus,
    render: renderWebFeedsStatus,
  ),
  CtlCommandSpec(
    name: 'feeds-sync',
    summary: '把待发送的已读 / 收藏发给 RSS 聚合服务，再取订阅与未读数',
    op: WebFeedsOps.sync,
    call: _callPlain,
    render: renderWebFeedsStatus,
  ),
  CtlCommandSpec(
    name: 'feeds-articles',
    summary: '列 RSS 聚合服务里的文章（默认未读；也可给 starred / all / 订阅 id）',
    usage: '[unread|starred|all|订阅 id]',
    configure: _configureArticles,
    op: WebFeedsOps.articles,
    call: _callArticles,
    render: _renderArticles,
  ),
  CtlCommandSpec(
    name: 'feeds-mark',
    summary: '标文章：--read / --no-read 已读未读，--star / --no-star 收藏与取消（可撤销）',
    usage: '<文章 id...>',
    configure: _configureMark,
    op: WebFeedsOps.mark,
    call: _callMark,
    render: _renderMark,
  ),
  CtlCommandSpec(
    name: 'feeds-login',
    summary: '登录 RSS 聚合服务（密码从标准输入读，或 --from-env 变量名）',
    usage: '<服务器地址> <用户名>',
    configure: _configureLogin,
    op: WebFeedsOps.signIn,
    call: _callLogin,
    render: renderWebFeedsStatus,
  ),
  CtlCommandSpec(
    name: 'feeds-logout',
    summary: '在本机退出 RSS 聚合服务：清掉登录信息与没发出去的改动（需 --yes）',
    configure: _configureLogout,
    op: WebFeedsOps.signOut,
    call: _callPlain,
    render: renderWebFeedsStatus,
  ),
];

void _configureStatus(ArgParser parser) =>
    parser.addFlag('sync', negatable: false, help: '先联网同步一次');

CtlOpCall _callStatus(CtlCommandContext c) =>
    CtlOpCall(op: c.flag('sync') ? WebFeedsOps.sync : null);

CtlOpCall _callPlain(CtlCommandContext c) => const CtlOpCall();

void _configureArticles(ArgParser parser) => parser.addOption(
  'limit',
  help: '最多几篇（默认 ${WebFeedsOps.defaultLimit}，最多 ${WebFeedsOps.maxLimit}）',
);

CtlOpCall _callArticles(CtlCommandContext c) => CtlOpCall(
  args: <String, Object?>{
    if (c.rest.isNotEmpty) WebFeedsOps.stream.name: c.rest.first,
    WebFeedsOps.limit.name: c.intOptionFor('limit', WebFeedsOps.limit),
  },
);

void _configureMark(ArgParser parser) {
  parser
    ..addFlag('read', defaultsTo: null, help: '标已读（--no-read 标未读）')
    ..addFlag('star', defaultsTo: null, help: '收藏（--no-star 取消收藏）');
}

CtlOpCall _callMark(CtlCommandContext c) {
  if (c.rest.isEmpty) throw const CtlUsageError('缺少参数 <文章 id>');
  final bool? read = c.explicitFlag('read');
  final bool? star = c.explicitFlag('star');
  if (read == null && star == null) {
    throw const CtlUsageError('至少给 --read / --no-read / --star / --no-star 之一');
  }
  return CtlOpCall(
    recordUndo: true,
    args: <String, Object?>{
      WebFeedsOps.articleIds.name: c.rest,
      WebFeedsOps.read.name: ?read,
      WebFeedsOps.starred.name: ?star,
    },
  );
}

void _configureLogin(ArgParser parser) => parser.addOption(
  'from-env',
  valueHelp: 'VAR',
  help: '从这个环境变量读密码（不给 = 读标准输入一行）',
);

CtlOpCall _callLogin(CtlCommandContext c) {
  final String server = c.positional(0, '服务器地址').trim();
  final String username = c.positional(1, '用户名').trim();
  final String? env = c.option('from-env');
  final String password;
  if (env != null) {
    final String? value = Platform.environment[env];
    if (value == null) throw CtlUsageError('环境变量 $env 未设置');
    password = value;
  } else {
    password = readCtlSecretFromStdin();
  }
  if (password.trim().isEmpty) throw const CtlUsageError('密码为空');
  return CtlOpCall(
    args: <String, Object?>{
      WebFeedsOps.server.name: server,
      WebFeedsOps.username.name: username,
      WebFeedsOps.password.name: password,
    },
  );
}

void _configureLogout(ArgParser parser) => parser.addFlag(
  'yes',
  abbr: 'y',
  negatable: false,
  help: '确认退出（没发出去的已读 / 收藏会丢）',
);

/// 状态：账号、订阅与未读数、待发送、上次联网的问题。
String renderWebFeedsStatus(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  if (data['signedIn'] != true) return '没有登录 RSS 聚合服务';
  final List<Object?> subscriptions =
      data['subscriptions'] as List<Object?>? ?? const <Object?>[];
  return <String>[
    '已登录：${data['username']} @ ${data['server']}',
    if (data['problem'] != null) '上次联网：${data['problem']}',
    if (data['pending'] != 0) '待发送的改动：${data['pending']}',
    if (data['unread'] != null) '未读：${data['unread']}',
    for (final Object? s in subscriptions)
      if (s is Map)
        '${s['id']}\t${s['title']}'
            '${s['unread'] == null ? '' : '\t未读 ${s['unread']}'}',
  ].join('\n');
}

String _renderArticles(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final List<Object?> articles =
      data['articles'] as List<Object?>? ?? const <Object?>[];
  return <String>[
    if (data['problem'] != null) '联网失败（${data['problem']}），以下是本机留着的',
    if (articles.isEmpty) '没有文章',
    for (final Object? a in articles)
      if (a is Map)
        '${a['id']}\t${a['read'] == true ? '已读' : '未读'}'
            '${a['starred'] == true ? ' 收藏' : ''}\t${a['title']}'
            '${a['link'] == null ? '' : '\n\t${a['link']}'}',
  ].join('\n');
}

String _renderMark(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  return '已标 ${data['changed']} 篇'
      '${data['pending'] == 0 ? '' : '；还有 ${data['pending']} 处改动等着发给服务器'}';
}
