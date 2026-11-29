import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_mask.dart';

/// 控制通道的横切门只有一个声明处（架构重构 C5），按**读取面**查，不按名字名单、
/// 不按拒绝文案查。
///
/// 模块开关、存储只读这两种状态，`lib/src/ops/` 里只有 `op_gates.dart` 读
/// （`OpGates`：路由在构造处用它声明门，由路由的唯一入口 `CtlRoute.invoke` 执行）。
/// 别的文件要拒绝调用只能声明门；确实不是门的读取（设置回显模块状态、把可见性整个
/// 传给别的子系统去算、导航页签是否存在）逐文件按数登记在 [_nonGateReads]——多一处
/// 少一处都红，登记数与现状相等。
///
/// 读取面 = 这几个符号的任何引用：`moduleVisibility` / `moduleEnabled` /
/// `isAiModuleEnabled`（模块开关）、`isMigrationReadonly` / `writeGate`（只读），以及
/// `OpGates` 上给非门读取开的 `isModuleOn` / `isReadonly`。换个闭包名、换句文案绕不
/// 过去：不经这几个符号拿不到状态。
final RegExp _stateRead = RegExp(
  r'\bmoduleVisibility\b|\bmoduleEnabled\b|\bisAiModuleEnabled\b|'
  r'\bisMigrationReadonly\b|\bwriteGate\b|'
  // OpGates 上给「不是门的读取」开的两个口子，同样逐处登记。
  r'\bisModuleOn\b|\bgates\.isReadonly\b',
);

/// 不是门的读取：文件 → 处数。
const Map<String, int> _nonGateReads = <String, int>{
  // AI 下载会话：AI 模块关着时会话协议回 `disabled`（宿主会话自己的回包形状）；
  // 把可见性传给「在线来源哪些域可见」的判据（选后端，不拒绝调用）。
  'ctl_ai_download_routes.dart': 2,
  // AI 库管家：AI 模块关着时只跑不用 AI 的那几步。
  'ctl_library_curate_routes.dart': 1,
  // 列条目 / 列来源时按模块可见性过滤（不拒绝调用）。
  'ctl_library_routes.dart': 1,
  // 关联推断：AI 模块关着时只用规则。
  'ctl_media_links_routes.dart': 1,
  // 导航：首页此刻有哪些页签（`nav` 列出 / 切换页签）。
  'ctl_online_routes.dart': 2,
  // 设置回显：AI 模块开没开。
  'ctl_settings_ai_routes.dart': 2,
  // 设置项的可见性判据（哪些设置项此刻在设置页里）。
  'ctl_settings_body_downloads.dart': 1,
  'ctl_settings_body_music_effects.dart': 1,
  'ctl_settings_body_tracking.dart': 1,
  'ctl_settings_body_video_providers.dart': 2,
  // `settings modules`：模块开关本身的读写。
  'ctl_settings_routes.dart': 4,
};

Map<String, String> _opsSources() => <String, String>{
  for (final FileSystemEntity f in Directory('lib/src/ops').listSync())
    if (f is File && f.path.endsWith('.dart'))
      f.uri.pathSegments.last: maskCommentsAndStrings(f.readAsStringSync()),
};

Map<String, int> _count(
  RegExp pattern, {
  Set<String> except = const <String>{},
}) {
  final Map<String, int> found = <String, int>{};
  _opsSources().forEach((String name, String src) {
    if (except.contains(name)) return;
    final int n = pattern.allMatches(src).length;
    if (n > 0) found[name] = n;
  });
  return found;
}

void main() {
  test('模块开关与只读状态只有 op_gates.dart 读；不是门的读取逐处登记', () {
    expect(_opsSources(), isNotEmpty);
    expect(
      _count(_stateRead, except: <String>{'op_gates.dart'}),
      _nonGateReads,
      reason:
          'lib/src/ops/ 里读模块开关 / 只读状态的地方变了。要拒绝调用就在路由上声明门'
          '（OpContext.gates：gates.module / gates.writes / …），由 CtlRoute.invoke 执行；'
          '确实不是门的读取在本文件的 _nonGateReads 里按文件登记处数。',
    );
  });

  test('只读的拒绝文案只有一个出处', () {
    final List<String> texts = <String>[
      for (final FileSystemEntity f in Directory('lib/src/ops').listSync())
        if (f is File &&
            f.path.endsWith('.dart') &&
            maskComments(f.readAsStringSync()).contains("'数据已迁移到新版，旧版处于只读状态'"))
          f.uri.pathSegments.last,
    ];
    expect(texts, <String>['op_gates.dart']);
  });
}
