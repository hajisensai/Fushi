import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

/// 一次调用的源码（[call]，注释已遮掉）与它后面紧跟的代码（[after]，注释与
/// 字符串内容都已遮掉）。
typedef _Invocation = ({String call, String after});

/// 取 [invocation] 的整个调用。
///
/// 括号配平在遮掉注释与字符串内容的结构文本上做：实参区的注释或字符串里出现
/// 一个 `)`（「见上 :)」、`tooltip: 'a) b'`）不会让提取提前收口——提前收口后，
/// 下面那些「不得出现」的断言会在截短的文本上静默通过。返回的 [call] 遮掉了
/// 注释，所以注释里提到某个入口不算它回潮，也不能拿注释冒充实现。
_Invocation? _extractInvocation(
  String source,
  String invocation, {
  int startAt = 0,
}) {
  final String structural = maskCommentsAndStrings(source);
  final String code = maskComments(source);
  final int invocationStart = structural.indexOf(invocation, startAt);
  if (invocationStart < 0) return null;
  final int openParen = structural.indexOf('(', invocationStart);
  if (openParen < 0) return null;

  int depth = 0;
  for (int index = openParen; index < structural.length; index++) {
    switch (structural[index]) {
      case '(':
        depth++;
        break;
      case ')':
        depth--;
        if (depth == 0) {
          return (
            call: code.substring(invocationStart, index + 1),
            after: structural.substring(index + 1),
          );
        }
        break;
    }
  }
  return null;
}

/// 库页页头在 `Column` 里的下一个兄弟：提取结果后面必须紧跟它，才说明取到的
/// 是完整的页头调用。
final RegExp _nextSiblingAfterHeader = RegExp(r'^\s*,\s*Expanded\s*\(');

int _occurrences(String source, String token) {
  int count = 0;
  int start = 0;
  while (true) {
    final int index = source.indexOf(token, start);
    if (index < 0) return count;
    count++;
    start = index + token.length;
  }
}

List<String> _libraryHeaderGuardProblems(_Invocation invocation) {
  final String header = invocation.call;
  final List<String> problems = <String>[];
  // 分区页签由游戏外壳的浮动工具栏画（GameSectionTabsHostScope），库页页头主位
  // 是零尺寸占位：页头整行零高度，不在浮动工具区下面留一条钉死的空白带
  // （2026-10-06 库页顶部改「内容滚到工具区底下」）。
  if (!header.contains('title: const SizedBox.shrink()')) {
    problems.add('missing segmented title');
  }
  // 提取完整性：取到的必须是整个页头调用——它后面紧跟 `Column` 里的下一个
  // 兄弟 `Expanded(`。提取在中途收口（或取到了别的调用）时，后面跟的是页头
  // 剩下的实参，不是这个兄弟。旧锚是 title 之后的 `GamesLibraryLayoutToggle()`，
  // 那个页头动作只属于已删的隐藏 Cupertino 版面；「以 `)` 结尾且括号配平」不能
  // 当锚——括号配平提取的任何结果都满足它，恒真。
  if (!_nextSiblingAfterHeader.hasMatch(invocation.after)) {
    problems.add('truncated header');
  }
  // 页头整行零高度、不挂任何动作：动作都在游戏库自己的单行页头里。统计入口 /
  // 捕获入口是其中踩过坑的两种，下面单独点名。
  if (_occurrences(header, 'actions:') != 0) {
    problems.add('header actions must stay empty');
  }
  // 统计入口已收敛到首页 dashboard（2026-09-01），页头不得再挂。
  if (_occurrences(header, 'onTap: _openStatistics') != 0) {
    problems.add('statistics action must not appear');
  }
  // 踩坑换来、原样保留：捕获入口与下方 GameSectionTabs「工作台」分段去向完全
  // 相同，纯冗余，不得回潮到页头。
  if (_occurrences(header, 'onTap: _showMonitor') != 0) {
    problems.add('duplicate capture action');
  }
  return problems;
}

/// 源码扫描守卫（游戏库页 UX 收敛）：
///
/// 用户反馈游戏库页顶部两张大卡（「捕获工具已就绪…打开捕获工作台」/
/// 「兼容性诊断…打开诊断」）意义不明，且其导航与顶部 GameSectionTabs 页签完全
/// 冗余。改为一条紧凑会话状态带 [_CaptureStatusStrip]：只留库页独有的会话摘要，
/// 整条可点进入捕获工作台；诊断细节（序号缺口 / 端点连通）归诊断页。
///
/// 这些是「不该回潮」的结构不变式，用源码扫描锁死，防后续有人把两张大卡、
/// 显式大按钮或与页签冗余的顶部图标钮加回来。
void main() {
  final File source = File('lib/src/pages/implementations/home_game_page.dart');

  late final String src;

  setUpAll(() {
    expect(
      source.existsSync(),
      isTrue,
      reason: 'home_game_page.dart 应存在: ${source.path}',
    );
    src = source.readAsStringSync();
  });

  group('游戏库页顶部收敛为紧凑会话状态带', () {
    test('两张总览大卡与横向滚动 Row 已删除', () {
      expect(
        src.contains('_CaptureOverviewCard'),
        isFalse,
        reason: '捕获总览大卡应已被状态带替代',
      );
      expect(
        src.contains('_DiagnosticsOverviewCard'),
        isFalse,
        reason: '诊断总览大卡应已被状态带替代（诊断细节归诊断页）',
      );
    });

    test('存在状态带且整条 onTap 进入捕获工作台', () {
      expect(
        src.contains('class _CaptureStatusStrip'),
        isTrue,
        reason: '应存在紧凑会话状态带组件',
      );
      expect(src.contains('_CaptureStatusStrip('), isTrue, reason: '库页应挂载状态带');
      expect(
        src.contains('onOpen: _showMonitor'),
        isTrue,
        reason: '状态带点击必须走 _showMonitor（捕获工作台）',
      );
      expect(
        src.contains('captureStatusKey'),
        isTrue,
        reason: '状态带须挂稳定 Key 供测试与焦点驱动定位',
      );
    });

    test('库页顶部不再放与页签冗余的捕获图标钮', () {
      final int libraryStart = src.indexOf('Widget _buildLibrary(');
      expect(libraryStart, greaterThanOrEqualTo(0));
      final _Invocation? header = _extractInvocation(
        src,
        'FushiPageHeader.customTitle',
        startAt: libraryStart,
      );
      expect(header, isNotNull, reason: '库页必须有 FushiPageHeader.customTitle 页头');
      expect(
        _libraryHeaderGuardProblems(header!),
        isEmpty,
        reason: '页头不得挂统计动作（已收敛到首页），也不得让捕获入口回潮',
      );
    });

    test('动作守卫能杀死截断、统计入口回潮与捕获入口回潮变异', () {
      final int libraryStart = src.indexOf('Widget _buildLibrary(');
      final _Invocation header = _extractInvocation(
        src,
        'FushiPageHeader.customTitle',
        startAt: libraryStart,
      )!;

      // 播种锚从已撤掉的 `onTap: _openStatistics` 改成仍在的 title 参数——旧锚在
      // 源码里不存在时 replaceFirst 是空操作，三条变异会全变成「拿原文比原文」的
      // 空转，守卫看着绿其实什么都没杀。
      const String seed = 'title: const SizedBox.shrink()';
      expect(header.call.contains(seed), isTrue, reason: '变异播种锚必须真实存在');
      _Invocation mutated(String replacement) => (
        call: header.call.replaceFirst(seed, replacement),
        after: header.after,
      );

      expect(
        _libraryHeaderGuardProblems(mutated('title: Text(')),
        contains('missing segmented title'),
        reason: '把分段页签标题换掉的 mutation 必须变红',
      );

      // 提取在 title 前收口：页头剩下的部分落到「后面紧跟的代码」里。
      final int cut = header.call.indexOf(seed);
      expect(
        _libraryHeaderGuardProblems((
          call: header.call.substring(0, cut),
          after: header.call.substring(cut) + header.after,
        )),
        contains('truncated header'),
        reason: 'header 提取在 title 前截断的 mutation 必须变红',
      );

      expect(
        _libraryHeaderGuardProblems(
          mutated(
            'actions: <Widget>[FushiIconButton(onTap: _openStatistics)], $seed',
          ),
        ),
        contains('statistics action must not appear'),
        reason: '把统计入口塞回页头的 mutation 必须变红',
      );

      expect(
        _libraryHeaderGuardProblems(
          mutated(
            'actions: <Widget>[FushiIconButton(onTap: _showMonitor)], $seed',
          ),
        ),
        contains('duplicate capture action'),
        reason: '把捕获入口重新塞回页头的 mutation 必须变红',
      );
    });

    test('实参区的注释 / 字符串里有右括号时，提取不提前收口、回潮照样抓到', () {
      // 这段源码的页头里，注释和字符串各有一个多余的 `)`，真正的回潮写在它们
      // 后面。逐字符数括号的提取会在注释那个 `)` 处收口，后面的回潮看不见。
      const String tricky = '''
Widget _buildLibrary(BuildContext context) {
  return Column(
    children: <Widget>[
      FushiPageHeader.customTitle(
        // 旧入口已撤（见上 :) 不再挂）
        tooltip: 'a) b',
        title: const SizedBox.shrink(),
        actions: <Widget>[FushiIconButton(onTap: _showMonitor)],
      ),
      Expanded(child: body),
    ],
  );
}
''';
      final _Invocation header = _extractInvocation(
        tricky,
        'FushiPageHeader.customTitle',
      )!;
      final List<String> problems = _libraryHeaderGuardProblems(header);
      expect(problems, isNot(contains('truncated header')));
      expect(problems, contains('duplicate capture action'));
      expect(problems, contains('header actions must stay empty'));

      // 假如提取真的在注释里那个 `)` 处收了口，完整性锚必须报出来，而不是让
      // 负向断言在截短的文本上静默通过。
      final int cut = tricky.indexOf(':)') + 2;
      final int start = tricky.indexOf('FushiPageHeader.customTitle');
      final List<String> cutShort = _libraryHeaderGuardProblems((
        call: tricky.substring(start, cut),
        after: tricky.substring(cut),
      ));
      expect(cutShort, contains('truncated header'));
      expect(cutShort, isNot(contains('duplicate capture action')));
    });

    test('注释里提到入口不算回潮，也不能冒充实现', () {
      const String commented = '''
Widget _buildLibrary(BuildContext context) {
  return Column(
    children: <Widget>[
      FushiPageHeader.customTitle(
        // title: const SizedBox.shrink()
        // actions: <Widget>[FushiIconButton(onTap: _showMonitor)],
        title: Text(label),
      ),
      Expanded(child: body),
    ],
  );
}
''';
      final List<String> problems = _libraryHeaderGuardProblems(
        _extractInvocation(commented, 'FushiPageHeader.customTitle')!,
      );
      expect(problems, <String>['missing segmented title']);
    });

    test('诊断细节（序号缺口 / 端点连通）不再出现在库页', () {
      expect(
        src.contains('endpointStatuses'),
        isFalse,
        reason: '端点连通数属诊断页，库页状态带不应展示',
      );
      expect(
        src.contains('textGapCount'),
        isFalse,
        reason: '序号缺口属诊断页，库页状态带不应展示',
      );
    });
  });
}
