// BUG-1027 源码守卫：音轨快照自动刷新接线 + 诊断页 UX 修正不得被后续改动悄悄退化。
//
// 行为断言见 test/mining/gal_hook_track_autorefresh_test.dart；此处守卫接线本身：
//   ① controller 各激活路径 / backend 迁移路径都调 _syncTrackAutoRefresh（自动刷新）；
//   ② _stopSources 回收音轨刷新定时器（定时器生命周期挂会话）；
//   ③ 诊断页 initState 自动拉一次快照——refreshAudioTracks 不再只有手动按钮一个调用点；
//   ④ 「刷新音轨」按钮就近挂在「活跃音轨」卡片，页头不再持有；
//   ⑤ gameResource / Loopback 空轨解释态分支存在（不再误导「尚无音轨数据」）；
//   ⑥ selectVoiceTrack 无 engine 有结构化事件 + 页面 toast（不再静默）。
import 'dart:io';

import 'package:test/test.dart';
import 'package:analyzer/dart/ast/ast.dart';
import '../helpers/dart_decl_ast.dart';

void main() {
  final DartSource controller = DartSource.file(
    'lib/src/mining/gal_hook_session_controller.dart',
  );
  final String pageSrc = File(
    'lib/src/pages/implementations/game_diagnostics_page.dart',
  ).readAsStringSync();
  final DartSource page = DartSource(pageSrc);
  // 轨列表体（解释态/门控/逐轨操作）抽成了诊断页与捕获工作台共用的组件，
  // 断言跟着搬到共享组件文件，诊断页只再守「有没有接上共享组件」。
  final String panelSrc = File(
    'lib/src/mining/gal_audio_tracks_panel.dart',
  ).readAsStringSync();

  test('controller：激活/backend 迁移路径接线 _syncTrackAutoRefresh（BUG-1027 ①）', () {
    expect(
      controller.declarationCode('_syncTrackAutoRefresh'),
      contains('void _syncTrackAutoRefresh()'),
    );
    for (final (String name, String type) in const <(String, String)>[
      ('_activateEngine', 'void'),
      ('_activateResourceWithLoopback', 'Future<void>'),
      ('_activateTextWithLoopback', 'Future<bool>'),
      ('_promoteLateResourceAudio', 'void'),
    ]) {
      expect(controller.declarationCode(name), contains('$type $name('));
      expect(
        hasStatement(controller.body(name), '_syncTrackAutoRefresh();'),
        isTrue,
        reason: '$name 内必须自动刷新音轨快照',
      );
    }
  });

  test('controller：_stopSources 回收音轨刷新定时器', () {
    expect(
      callsNamed(controller.body('_stopSources'), '_stopSourcesInternal'),
      isNotEmpty,
      reason: '_stopSources 必须委托 _stopSourcesInternal',
    );
    final BlockFunctionBody body =
        controller.body('_stopSourcesInternal') as BlockFunctionBody;
    final List<Statement> statements = body.block.statements;
    final int cancel = statements.indexWhere(
      (Statement s) => sameCode(s.toSource(), '_trackRefreshTimer?.cancel();'),
    );
    expect(
      cancel,
      isNonNegative,
      reason: '音轨刷新定时器的取消必须是 _stopSourcesInternal 的顶层语句',
    );
    expect(
      statements.take(cancel).whereType<ReturnStatement>(),
      isEmpty,
      reason: '取消定时器之前不得有顶层 return',
    );
  });

  test('诊断页：initState 自动拉音轨快照（refreshAudioTracks 非仅手动按钮）', () {
    expect(
      callsNamed(
        page.body('initState', owner: '_GameDiagnosticsPageState'),
        'refreshAudioTracks',
      ),
      isNotEmpty,
    );
  });

  test('诊断页：「刷新音轨」按钮在活跃音轨卡片内、不在页头 actions', () {
    final String headerActions = namedArgumentIn(
      page.body('build', owner: '_GameDiagnosticsPageState'),
      'actions',
    ).toSource();
    expect(
      headerActions.contains('game_refresh_tracks'),
      isFalse,
      reason: '刷新音轨按钮应就近移入「活跃音轨」卡片标题行，页头只留清事件',
    );

    expect(
      page.typeCode('_AudioTracksCard'),
      contains('game_refresh_tracks'),
      reason: '「活跃音轨」卡片必须保有手动刷新按钮（自动刷新的兜底）',
    );
  });

  test('诊断页：gameResource / Loopback 空轨走解释态分支（BUG-1027 ②）', () {
    final String tracksCard = page.typeCode('_AudioTracksCard');
    expect(
      tracksCard.contains('GalAudioTracksPanel('),
      isTrue,
      reason: '诊断页音轨卡片必须接共享面板组件，不许再写第二份轨列表',
    );

    expect(
      panelSrc.contains('galTrackEmptyHintFor'),
      isTrue,
      reason: '空轨解释态必须按 audioBackend 分支（纯函数 galTrackEmptyHintFor）',
    );
    expect(
      panelSrc.contains('game_tracks_resource_mode_hint'),
      isTrue,
      reason: 'gameResource 空轨必须显示资源模式解释而非通用「尚无音轨数据」',
    );
    expect(
      panelSrc.contains('game_tracks_loopback_hint'),
      isTrue,
      reason: '纯 Loopback 空轨必须显示回环无逐轨枚举的解释',
    );
  });

  test('选轨无 engine 不静默：controller 记事件 + 页面 toast（BUG-1027 ④）', () {
    expect(
      controller.declarationCode('selectVoiceTrack'),
      contains('void selectVoiceTrack(int sourcePtr)'),
    );
    expect(
      controller.bodyCode('selectVoiceTrack'),
      contains('audio.voice_track_select_unavailable'),
      reason: 'selectVoiceTrack 无 engine 必须记结构化警告事件',
    );

    expect(
      pageSrc.contains('game_track_select_requires_engine'),
      isTrue,
      reason: '诊断页无 engine 选轨必须 toast 提示',
    );
  });

  test('诊断页：逐轨试听接线（grabUtterance 导出 + 播放/停止切换）', () {
    expect(
      pageSrc.contains('exportTrackPreview'),
      isTrue,
      reason: '音轨行必须能经 exportTrackPreview 抓取该轨片段试听',
    );
    expect(
      pageSrc.contains('game_track_preview_failed'),
      isTrue,
      reason: '试听失败必须 toast 反馈，不得静默',
    );
    expect(
      controller.declarationCode('exportTrackPreview'),
      contains('Future<GalTrackPreview?> exportTrackPreview('),
    );
    expect(
      callsNamed(
        controller.body('exportTrackPreview'),
        '_exportTrackPreviewAt',
      ),
      isNotEmpty,
    );
    expect(
      callsNamed(controller.body('_exportTrackPreviewAt'), 'grabUtterance'),
      isNotEmpty,
      reason: '试听必须走既有 grabUtterance IPC 按轨抓取',
    );
  });
}
