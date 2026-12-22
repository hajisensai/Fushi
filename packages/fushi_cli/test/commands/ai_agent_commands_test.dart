import 'dart:collection';
import 'dart:convert';

import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

CtlCommandGroup _group(String name) =>
    kCtlCommandGroups.singleWhere((CtlCommandGroup g) => g.name == name);

CtlCommandContext _context(CtlCommandSpec spec, List<String> args) {
  final ArgParser parser = ArgParser();
  spec.configure?.call(parser);
  return CtlCommandContext(parser.parse(args));
}

/// 脚本化的 app：按顺序回放 GET 会话状态，记下所有请求。
class _ScriptedApp {
  _ScriptedApp(List<Map<String, Object?>> states)
    : _states = Queue<Map<String, Object?>>.of(states);

  final Queue<Map<String, Object?>> _states;
  final List<(String, String, Map<String, Object?>?)> requests =
      <(String, String, Map<String, Object?>?)>[];

  Future<Object?> call(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    requests.add((method, path, body));
    if (method == 'GET') return _states.removeFirst();
    return const <String, Object?>{'ok': true};
  }
}

(String, String, Map<String, Object?>?) _lastPost(_ScriptedApp app) => app
    .requests
    .lastWhere(((String, String, Map<String, Object?>?) r) => r.$1 == 'POST');

Map<String, Object?> _entry(
  String id,
  String kind,
  String status, {
  Map<String, Object?> extra = const <String, Object?>{},
}) => <String, Object?>{'id': id, 'kind': kind, 'status': status, ...extra};

void main() {
  final CtlCommandSpec ask = _group('ai').find('ask')!;

  test('ai 组同时有提供商命令与 AI 助手的 ask / undo / log', () {
    final List<String> names = <String>[
      for (final CtlCommandSpec s in _group('ai').commands) s.name,
    ];
    expect(names.toSet(), hasLength(names.length));
    expect(names, containsAll(<String>['ls', 'assign', 'ask', 'undo', 'log']));
  });

  test('ask：一句话拼进 text，--session 接着说', () {
    final CtlRequestSpec req = ask.build(
      _context(ask, <String>['把', '字幕', '调大', '--session', 'ai1']),
    );
    expect(req.method, 'POST');
    expect(req.path, '/api/admin/ai/agent/ask');
    // 每次提问带一个自己取的 id（app 按它记这句话的下场）。
    final Object? askId = req.body!['askId'];
    expect(parseAgentAskId(askId), isNotNull);
    expect(req.body, <String, Object?>{
      'text': '把 字幕 调大',
      'sessionId': 'ai1',
      'askId': askId,
    });
    expect(
      ask.build(_context(ask, <String>['x'])).body!['askId'],
      isNot(askId),
      reason: '每次提问一个新 id',
    );
  });

  group('app 回的东西不合约定 → 76，经统一失败出口', () {
    Future<(int, String, String)> follow(
      Object? first,
      List<Map<String, Object?>> states, {
      required bool json,
    }) async {
      final _ScriptedApp app = _ScriptedApp(states);
      final StringBuffer out = StringBuffer();
      final StringBuffer err = StringBuffer();
      final int code = await ask.follow!(
        CtlFollowContext(
          command: _context(ask, <String>['x']),
          call: app.call,
          io: CommandIo.forCommand(
            addJsonFlag(ArgParser()).parse(<String>[if (json) '--json']),
            out: out,
            err: err,
          ),
          readLine: () async => 'n',
          delay: () async {},
        ),
        first,
      );
      return (code, out.toString(), err.toString());
    }

    test('没给会话 id：--json 时 stdout 是 {"ok":false,…}', () async {
      final (int code, String out, String err) = await follow(
        const <String, Object?>{},
        const <Map<String, Object?>>[],
        json: true,
      );
      expect(code, kExitProtocol);
      expect(err, contains('会话 id'));
      expect(jsonDecode(out), <String, Object?>{
        'ok': false,
        'exitCode': kExitProtocol,
        'error': 'app 没返回会话 id',
      });
    });

    test('没给会话 id：人读时 stdout 为空、原因在 stderr', () async {
      final (int code, String out, String err) = await follow(
        const <String, Object?>{},
        const <Map<String, Object?>>[],
        json: false,
      );
      expect(code, kExitProtocol);
      expect(out, isEmpty);
      expect(err, contains('会话 id'));
    });
  });

  group('这句话的下场（askId）', () {
    Future<(int, String, String, _ScriptedApp)> follow(
      List<Map<String, Object?>> states, {
      Object? first = const <String, Object?>{
        'sessionId': 'ai1',
        'askId': 'a1',
      },
    }) async {
      final _ScriptedApp app = _ScriptedApp(states);
      final StringBuffer out = StringBuffer();
      final StringBuffer err = StringBuffer();
      final int code = await ask.follow!(
        CtlFollowContext(
          command: _context(ask, <String>['x']),
          call: app.call,
          io: CommandIo(out: out, err: err),
          readLine: () async => 'n',
          delay: () async {},
        ),
        first,
      );
      return (code, out.toString(), err.toString(), app);
    }

    Map<String, Object?> state(
      String? askState, {
      bool running = false,
      List<Object?> entries = const <Object?>[],
    }) => <String, Object?>{
      'running': running,
      'entries': entries,
      'asks': <Object?>[
        if (askState != null) <String, Object?>{'id': 'a1', 'state': askState},
      ],
    };

    test('没进对话：说明原因，退出码 $kExitTempFail（不是 0，也不是「办了没办成」的 1）', () async {
      for (final (String wire, String reason) in <(String, String)>[
        ('cancelled', '被停止'),
        ('disposed', '已经关掉'),
        ('busy', '上一句还在执行'),
        ('failed', '准备出了错'),
      ]) {
        final (int code, String out, String err, _) = await follow(
          <Map<String, Object?>>[state(wire)],
        );
        expect(code, kExitTempFail, reason: wire);
        expect(err, contains('这句话没有送到'), reason: wire);
        expect(err, contains(reason), reason: wire);
        expect(err, contains('fushi_cli ai ask --session ai1'));
        expect(out, isNot(contains('接着说')), reason: wire);
      }
    });

    test('排队时被停止：先看到 queued 接着等，变成 cancelled 才退出', () async {
      final (
        int code,
        _,
        String err,
        _ScriptedApp app,
      ) = await follow(<Map<String, Object?>>[
        state('queued', running: true),
        state('queued', running: true),
        state('cancelled'),
      ]);
      expect(code, kExitTempFail);
      expect(err, contains('被停止'));
      expect(app.requests, hasLength(3));
    });

    test('还在准备（running=false 但提问 queued）：不当成结束', () async {
      final (int code, String out, _, _ScriptedApp app) = await follow(
        <Map<String, Object?>>[
          state('queued'),
          state('running', running: true),
          state(
            'delivered',
            entries: <Object?>[
              _entry(
                's-1',
                'assistant',
                'none',
                extra: <String, Object?>{'text': '办好了'},
              ),
            ],
          ),
        ],
      );
      expect(code, 0);
      expect(out, contains('办好了'));
      expect(app.requests, hasLength(3));
    });

    test('app 回报下场却没有这次提问的记录：对话已经不在了', () async {
      final (int code, _, String err, _) = await follow(<Map<String, Object?>>[
        state(null),
      ]);
      expect(code, kExitTempFail);
      expect(err, contains('这场对话已经不在了'));
    });

    test('老版本 app（不回显 askId / 回包没有 asks）：照旧只看 running', () async {
      // 不回显 askId：即使回包里有 asks 也不按它判。
      final (int legacy, _, _, _) = await follow(
        <Map<String, Object?>>[state('cancelled')],
        first: const <String, Object?>{'sessionId': 'ai1'},
      );
      expect(legacy, 0);
      // 回显了但状态回包没有 asks。
      final (int noAsks, _, _, _) = await follow(<Map<String, Object?>>[
        <String, Object?>{'running': false, 'entries': <Object?>[]},
      ]);
      expect(noAsks, 0);
      // 更新的 app 给了本端不认识的短码：不当成没送到。
      final (int unknown, _, _, _) = await follow(<Map<String, Object?>>[
        state('some_future_state'),
      ]);
      expect(unknown, 0);
    });
  });

  group('AgentAskState / AgentAskReport', () {
    test('短码往返；进没进对话的判定只在枚举上', () {
      for (final AgentAskState state in AgentAskState.values) {
        expect(AgentAskState.fromWire(state.wire), state);
      }
      expect(AgentAskState.fromWire('nope'), isNull);
      expect(AgentAskState.fromWire(null), isNull);
      expect(
        <AgentAskState, bool?>{
          for (final AgentAskState s in AgentAskState.values) s: s.entered,
        },
        <AgentAskState, bool?>{
          AgentAskState.queued: null,
          AgentAskState.running: true,
          AgentAskState.delivered: true,
          AgentAskState.cancelled: false,
          AgentAskState.disposed: false,
          AgentAskState.busy: false,
          AgentAskState.failed: false,
        },
      );
    });

    test('回包：不是列表 = 对端不回报；按 id 取；坏行跳过', () {
      expect(AgentAskReport.fromWire(null), isNull);
      expect(AgentAskReport.fromWire('x'), isNull);
      final AgentAskReport report = AgentAskReport.fromWire(<Object?>[
        agentAskToWire('a1', AgentAskState.cancelled),
        <String, Object?>{'id': 'a2', 'state': 'future'},
        'junk',
        <String, Object?>{'state': 'busy'},
      ])!;
      expect(report.stateOf('a1'), AgentAskState.cancelled);
      expect((report.knows('a2'), report.stateOf('a2')), (true, null));
      expect((report.knows('a3'), report.stateOf('a3')), (false, null));
    });

    test('提问 id：随机、够长；进线校验形状', () {
      final Set<String> ids = <String>{
        for (int i = 0; i < 200; i++) newAgentAskId(),
      };
      expect(ids, hasLength(200));
      expect(ids.every((String id) => parseAgentAskId(id) == id), isTrue);
      expect(parseAgentAskId(null), isNull);
      for (final Object bad in <Object>[
        1,
        '',
        'x' * (kAgentAskIdMaxLength + 1),
      ]) {
        expect(() => parseAgentAskId(bad), throwsFormatException);
      }
    });
  });

  test('ask 跟进：打印结果与撤销命令；装扩展的确认卡片按终端 y/N 作答', () async {
    final _ScriptedApp app = _ScriptedApp(<Map<String, Object?>>[
      <String, Object?>{
        'running': true,
        'entries': <Object?>[
          _entry(
            's-1',
            'toolCall',
            'done',
            extra: <String, Object?>{
              'toolName': 'settings.set',
              'before': '20',
              'after': '28',
              'actionId': '7',
              'undoable': true,
            },
          ),
          _entry(
            's-2',
            'confirm',
            'pending',
            extra: <String, Object?>{
              'toolName': 'online.extension.install',
              'risk': 'write',
              'arguments': <String, Object?>{'pkg': 'x.y'},
            },
          ),
        ],
        'pending': <String, Object?>{'kind': 'confirm', 'entryId': 's-2'},
      },
      <String, Object?>{
        'running': false,
        'tokens': 42,
        'entries': <Object?>[
          _entry('s-1', 'toolCall', 'done'),
          _entry('s-2', 'confirm', 'declined'),
          _entry(
            's-3',
            'assistant',
            'none',
            extra: <String, Object?>{'text': '好的，没装。'},
          ),
        ],
      },
    ]);
    final StringBuffer out = StringBuffer();
    final int code = await ask.follow!(
      CtlFollowContext(
        command: _context(ask, <String>['x']),
        call: app.call,
        io: CommandIo(out: out, err: StringBuffer()),
        readLine: () async => 'n',
        delay: () async {},
      ),
      const <String, Object?>{'sessionId': 'ai1'},
    );
    expect(code, 0);
    final String text = out.toString();
    expect(text, contains('✓ settings.set：20 → 28（撤销：fushi_cli ai undo 7）'));
    expect(text, contains('要安装这个扩展吗？ online.extension.install'));
    expect(text, contains('执行后可以撤销'));
    expect(text, contains('好的，没装。'));
    final (String, String, Map<String, Object?>?) answer = _lastPost(app);
    expect(answer.$2, '/api/admin/ai/agent/sessions/ai1/answer');
    // 作答带上看到的那张卡片的 id（BUG-4458）：卡片换了 app 回 409，不落到别的卡片上。
    expect(answer.$3, <String, Object?>{'approve': false, 'entryId': 's-2'});
  });

  group('ask 跟进：只算这句话之后的条目', () {
    Future<(int, String)> follow(List<Map<String, Object?>> states) async {
      final StringBuffer out = StringBuffer();
      final int code = await ask.follow!(
        CtlFollowContext(
          command: _context(ask, <String>['继续', '--session', 'ai1']),
          call: _ScriptedApp(states).call,
          io: CommandIo(out: out, err: StringBuffer()),
          readLine: () async => null,
          delay: () async {},
        ),
        const <String, Object?>{'sessionId': 'ai1', 'askId': 'a2'},
      );
      return (code, out.toString());
    }

    List<Object?> asks(String state) => <Object?>[
      <String, Object?>{'id': 'a2', 'state': state},
    ];
    final List<Object?> before = <Object?>[
      _entry('s-1', 'user', 'none', extra: <String, Object?>{'text': '写'}),
      _entry(
        's-2',
        'assistant',
        'none',
        extra: <String, Object?>{'text': '前半'},
      ),
      _entry(
        's-3',
        'notice',
        'none',
        extra: <String, Object?>{'errorCode': 'reply_truncated'},
      ),
    ];
    final Map<String, Object?> again = _entry(
      's-4',
      'user',
      'none',
      extra: <String, Object?>{'text': '继续'},
    );

    test('上一轮被截断、这一轮写完：退出码 0，不重复打印上一轮', () async {
      final (int code, String out) = await follow(<Map<String, Object?>>[
        <String, Object?>{
          'running': false,
          'entries': before,
          'asks': asks('queued'),
        },
        <String, Object?>{
          'running': false,
          'asks': asks('delivered'),
          'entries': <Object?>[
            ...before,
            again,
            _entry(
              's-5',
              'assistant',
              'none',
              extra: <String, Object?>{'text': '后半'},
            ),
          ],
        },
      ]);
      expect(code, kExitOk);
      expect(out, contains('后半'));
      expect(out, isNot(contains('前半')));
      expect(out, isNot(contains('没写完')));
    });

    test('这一轮被截断：说明怎么接着写，退出码非 0；长任务结束不算失败', () async {
      Future<(int, String)> notice(String code) =>
          follow(<Map<String, Object?>>[
            <String, Object?>{
              'running': false,
              'asks': asks('delivered'),
              'entries': <Object?>[
                ...before,
                again,
                _entry(
                  's-5',
                  'notice',
                  'none',
                  extra: <String, Object?>{'errorCode': code},
                ),
              ],
            },
          ]);
      final (int cut, String cutOut) = await notice('reply_truncated');
      expect(cut, kExitFailure);
      expect(cutOut, contains('没写完'));
      expect(cutOut, isNot(contains('reply_truncated')));
      final (int done, String doneOut) = await notice('task_finished');
      expect(done, kExitOk);
      expect(doneOut, contains('任务结束'));
    });
  });

  test('ask 跟进：候选按序号选；回车 = 都不是', () async {
    for (final (String input, Map<String, Object?> body)
        in <(String, Map<String, Object?>)>[
          ('2', <String, Object?>{'choice': 'b', 'entryId': 's-1'}),
          ('', <String, Object?>{'entryId': 's-1'}),
        ]) {
      final _ScriptedApp app = _ScriptedApp(<Map<String, Object?>>[
        <String, Object?>{
          'running': true,
          'entries': <Object?>[
            _entry(
              's-1',
              'choice',
              'pending',
              extra: <String, Object?>{
                'text': '哪一部？',
                'options': <Object?>[
                  <String, Object?>{'id': 'a', 'label': 'A'},
                  <String, Object?>{'id': 'b', 'label': 'B', 'detail': '2019'},
                ],
              },
            ),
          ],
          'pending': <String, Object?>{'kind': 'choice', 'entryId': 's-1'},
        },
        <String, Object?>{'running': false, 'entries': const <Object?>[]},
      ]);
      final StringBuffer out = StringBuffer();
      await ask.follow!(
        CtlFollowContext(
          command: _context(ask, <String>['x']),
          call: app.call,
          io: CommandIo(out: out, err: StringBuffer()),
          readLine: () async => input,
          delay: () async {},
        ),
        const <String, Object?>{'sessionId': 'ai1'},
      );
      expect(out.toString(), contains('2. B · 2019'));
      expect(_lastPost(app).$3, body);
    }
  });

  test('ask --yes：确认卡片自动回答执行，不读终端', () async {
    final _ScriptedApp app = _ScriptedApp(<Map<String, Object?>>[
      <String, Object?>{
        'running': true,
        'entries': <Object?>[
          _entry(
            's-1',
            'confirm',
            'pending',
            extra: <String, Object?>{
              'toolName': 'library.item.remove',
              'risk': 'irreversible',
            },
          ),
        ],
        'pending': <String, Object?>{'kind': 'confirm', 'entryId': 's-1'},
      },
      <String, Object?>{'running': false, 'entries': const <Object?>[]},
    ]);
    final StringBuffer out = StringBuffer();
    await ask.follow!(
      CtlFollowContext(
        command: _context(ask, <String>['x', '--yes']),
        call: app.call,
        io: CommandIo(out: out, err: StringBuffer()),
        readLine: () async => fail('不该读终端'),
        delay: () async {},
      ),
      const <String, Object?>{'sessionId': 'ai1'},
    );
    expect(out.toString(), contains('这一步无法撤销'));
    expect(_lastPost(app).$3, <String, Object?>{
      'approve': true,
      'entryId': 's-1',
    });
  });

  test('undo / log 的请求形状', () {
    final CtlCommandSpec undo = _group('ai').find('undo')!;
    final CtlRequestSpec u = undo.build(_context(undo, <String>['12']));
    expect((u.method, u.path), ('POST', '/api/admin/ai/agent/actions/12/undo'));
    expect(
      undo.render!(const <String, Object?>{'status': 'superseded'}),
      contains('保留现状'),
    );
    final CtlCommandSpec log = _group('ai').find('log')!;
    final CtlRequestSpec l = log.build(
      _context(log, <String>['--session', 'ai1']),
    );
    expect((l.method, l.path), ('GET', '/api/admin/ai/agent/actions'));
    expect(l.query, <String, String>{'sessionId': 'ai1'});
  });

  test('op 组：ls 带关键词、describe 编码 id、call 合并 --args 与 --arg 并带 --yes', () {
    final CtlCommandGroup op = _group('op');
    final CtlCommandSpec ls = op.find('ls')!;
    expect(
      ls.build(_context(ls, <String>['subtitle', 'size'])).query,
      <String, String>{'q': 'subtitle size'},
    );
    final CtlCommandSpec describe = op.find('describe')!;
    expect(
      describe.build(_context(describe, <String>['settings.set'])).path,
      '/api/admin/ops/describe/settings.set',
    );
    final CtlCommandSpec call = op.find('call')!;
    final CtlRequestSpec req = call.build(
      _context(call, <String>[
        'settings.set',
        '--args',
        '{"key":"a"}',
        '--arg',
        'value=28',
        '--yes',
      ]),
    );
    expect(req.body, <String, Object?>{
      'id': 'settings.set',
      'args': <String, Object?>{'key': 'a', 'value': '28'},
      'yes': true,
    });
    expect(
      () => call.build(_context(call, <String>['x', '--arg', 'novalue'])),
      throwsA(isA<CtlUsageError>()),
    );
  });
}
