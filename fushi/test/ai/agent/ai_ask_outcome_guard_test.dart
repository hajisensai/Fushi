// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*
// 「这句话有没有送到」的守卫（拍板台 design-arch-b1-ai-ask-outcome-wire）。
//
// 起因：app 本机界面知道一句话被作废了（`AgentSendOutcome`，#4656 / #4660），命令行
// `fushi_cli ai ask` 与互联远端界面却不知道——它们的入口不等那一轮跑完就回「成功」，
// 之后那句话被停止 / 会话被关，没有任何回包告诉它们。现在每次提问带一个 id，会话
// 记下它的下场（`AgentSession.asks`），随 ctl 状态回包与互联快照回出去。
//
// 这类问题再出现的写法有三种，各守一条：
// 1. 新开一个「把用户的话交给 AI 助手」的入口，却不等下场、也不带提问 id
//    → [_entryPoints] 登记制 + 「不等结果的 send 必须带 askId」。
// 2. 新开一个过线面（或在现有面上手写键名）绕开统一的键与编解码
//    → [_wireSurfaces] 登记制 + 禁止手写 `'askId'` / `'asks'`。
// 3. 某个入口自己再写一份「哪些状态算没送到」的判定
//    → 提到具体 `AgentAskState.<值>` 的文件只能是 [_stateReaders] 里那几个，
//    并且 app 的换算（`AiAgentSendFate.ofAsk`）逐值与 `AgentAskState.entered` 对齐。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ai/agent/ai_agent_conversation_controller.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/ai/agent/agent_session.dart';

const String _definition = '../packages/fushi_cli/lib/src/agent_ask.dart';

/// 过线面：用到 `kAgentAskIdKey` / `kAgentAsksKey` 的文件，和它在这条线上的角色。
const Map<String, String> _wireSurfaces = <String, String>{
  _definition: '定义：键、状态短码、编解码',
  '../packages/fushi_cli/lib/src/commands/ai_agent_commands.dart':
      '命令行：请求带 askId，按回显的 id 从状态回包的 asks 读下场',
  'lib/src/ops/ctl_ai_agent_routes.dart':
      'ctl host：ask 收 askId 并回显，会话状态回包带 asks',
  '../packages/fushi_engine/lib/sync/assistant/agent_assistant_host.dart':
      '互联 host：text 动作收 askId，快照带 asks',
  'lib/src/ai/agent/remote_ai_agent_session.dart':
      '互联远端界面：text 动作带 askId，从快照的 asks 读下场',
};

/// 把用户的话交给 AI 助手的入口（文件里有 `.send(` / `.submit(` 且提到会话 /
/// 控制器类型的），和这句话的下场怎么回到说话的人那里。
const Map<String, String> _entryPoints = <String, String>{
  'lib/src/ai/agent/ai_agent_controller.dart':
      '本机控制器：等 AgentSession.send 的下场，换算成 AiAgentSendFate',
  'lib/src/ops/ctl_ai_agent_routes.dart':
      'ctl ask：不等，带 askId，下场随 sessions/:id 的 asks 回给终端',
  '../packages/fushi_engine/lib/sync/assistant/agent_assistant_host.dart':
      '互联 host：不等，带 askId，下场随快照的 asks 回给远端界面',
  'lib/src/pages/implementations/ai_agent_page.dart':
      '输入栏：submit，下场经发送回执（takeSendReports）还给输入栏',
  'lib/src/media/library_curate/library_agent_review.dart':
      '无人值守复查：等 send 的结果并按 fate 记下',
};

/// 允许提到具体 `AgentAskState.<值>` 的文件：定义、唯一的记账方、两处换算 / 文案。
const Map<String, String> _stateReaders = <String, String>{
  _definition: '定义与 entered 判定',
  '../packages/fushi_engine/lib/ai/agent/agent_session.dart':
      '唯一的记账方（AgentSession.send）与 AgentSendOutcome.askState',
  'lib/src/ai/agent/ai_agent_conversation_controller.dart':
      'AiAgentSendFate.ofAsk：提问状态 → 这句话的下场',
  '../packages/fushi_cli/lib/src/commands/ai_agent_commands.dart':
      '命令行没送到时对人说的原因（判定仍取 entered）',
};

final RegExp _lineComment = RegExp(r'(^|\s)//.*$');

/// 去掉行注释后的源码（守卫只看代码，不看说明文字）。
String _code(String source) => source
    .split('\n')
    .map((String line) => line.replaceFirst(_lineComment, ''))
    .join('\n');

Map<String, String> _loadLibSources() {
  final Map<String, String> sources = <String, String>{};
  void addTree(String root) {
    final Directory dir = Directory(root);
    if (!dir.existsSync()) return;
    for (final FileSystemEntity entity in dir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.endsWith('.g.dart')) continue;
      sources[entity.path.replaceAll(r'\', '/')] = _code(
        entity.readAsStringSync(),
      );
    }
  }

  expect(
    Directory('lib/src/ai/agent').existsSync(),
    isTrue,
    reason: '守卫要在 fushi/ 下跑',
  );
  addTree('lib');
  for (final FileSystemEntity package in Directory('../packages').listSync()) {
    if (package is Directory) {
      addTree('${package.path.replaceAll(r'\', '/')}/lib');
    }
  }
  return sources;
}

Set<String> _filesMatching(Map<String, String> sources, RegExp pattern) =>
    <String>{
      for (final MapEntry<String, String> file in sources.entries)
        if (pattern.hasMatch(file.value)) file.key,
    };

/// [code] 里从 [open]（一个 `(` 的下标）到与它配对的 `)` 的那一段。
String _balanced(String code, int open) {
  int depth = 0;
  for (int i = open; i < code.length; i++) {
    final String ch = code[i];
    if (ch == '(') depth++;
    if (ch == ')' && --depth == 0) return code.substring(open, i + 1);
  }
  return code.substring(open);
}

void main() {
  late Map<String, String> sources;

  setUpAll(() => sources = _loadLibSources());

  test('过线面是登记的这几个：用到 askId / asks 键的文件逐个对上', () {
    expect(
      _filesMatching(sources, RegExp(r'\bkAgentAsk(?:Id|s)Key\b')),
      _wireSurfaces.keys.toSet(),
      reason:
          '新增 / 去掉一个带提问下场的过线面要改 _wireSurfaces，并说明它在这条线上'
          '是提问方（带 askId、读 asks）还是 host（收 askId、回 asks）',
    );
  });

  test('键名只写在定义里：别处不手写 askId / asks 字面量', () {
    final RegExp literal = RegExp('''['"](?:askId|asks)['"]''');
    expect(
      _filesMatching(sources, literal)..remove(_definition),
      isEmpty,
      reason: '用 kAgentAskIdKey / kAgentAsksKey（手写的键不在 _wireSurfaces 的登记里）',
    );
    // 定义里的两个键就是过线的这两个名字（改名 = 改 wire，旧对端读不到）。
    expect((kAgentAskIdKey, kAgentAsksKey), ('askId', 'asks'));
  });

  test('把话交给 AI 助手的入口是登记的这几个；不等结果的 send 必须带 askId', () {
    final RegExp agentType = RegExp(
      r'\b(?:AgentSession|AiAgentController|AiAgentConversationController|'
      r'RemoteAiAgentSession|AiAgentSendOutbox)\b',
    );
    final RegExp sendCall = RegExp(r'\.(?:send|submit)\(');
    final Set<String> found = <String>{
      for (final MapEntry<String, String> file in sources.entries)
        if (agentType.hasMatch(file.value) && sendCall.hasMatch(file.value))
          file.key,
    };
    expect(
      found,
      _entryPoints.keys.toSet(),
      reason:
          '新入口要登记这句话的下场怎么回到说话的人那里：等 send 的结果，或带 '
          'askId 让提问方按 id 读（不许接下之后就回成功）',
    );

    final List<String> dropped = <String>[];
    for (final String path in found) {
      final String code = sources[path]!;
      for (final RegExpMatch m in RegExp(r'\bunawaited\(').allMatches(code)) {
        final String call = _balanced(code, m.end - 1);
        if (RegExp(r'\.send\(').hasMatch(call) && !call.contains('askId')) {
          dropped.add('$path: ${call.replaceAll(RegExp(r'\s+'), ' ')}');
        }
      }
    }
    expect(
      dropped,
      isEmpty,
      reason: '不等结果的 send 丢了下场：带上 askId，下场才进 AgentSession.asks',
    );
  });

  test('「哪些状态算没送到」只有一处判定：提到具体状态值的文件是登记的这几个', () {
    final String values = AgentAskState.values
        .map((AgentAskState s) => s.name)
        .join('|');
    expect(
      _filesMatching(sources, RegExp('\\bAgentAskState\\.(?:$values)\\b')),
      _stateReaders.keys.toSet(),
      reason:
          '进没进对话用 AgentAskState.entered（命令行）/ AiAgentSendFate.ofAsk'
          '（界面）判，不在新的地方按状态值再分一遍',
    );
  });

  test('三个入口同一个答案：界面的换算逐值与 AgentAskState.entered 对齐', () {
    for (final AgentAskState state in AgentAskState.values) {
      final AiAgentSendFate? fate = AiAgentSendFate.ofAsk(state);
      switch (state.entered) {
        case null:
          expect(fate, isNull, reason: '$state 还没定');
          expect(state.pending, isTrue);
        case true:
          expect(fate, AiAgentSendFate.entered, reason: '$state');
        case false:
          expect(fate, isNotNull, reason: '$state');
          // 没进对话：界面把话还回输入框，命令行以非 0 退出——同一个判定。
          expect(fate!.returnsDraft, isTrue, reason: '$state');
          expect(state.pending, isFalse);
      }
    }
    // 本机入口：会话交回的下场先成提问状态再换算，与过线的两个入口同一条路。
    for (final AgentSendOutcome outcome in AgentSendOutcome.values) {
      final AgentAskState? state = outcome.askState;
      if (state == null) {
        expect(outcome, AgentSendOutcome.empty);
        continue;
      }
      expect(AiAgentSendFate.ofAsk(state), isNotNull, reason: '$outcome 已有定论');
    }
  });
}
