import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

/// BUG-2694：「AI 下视频」入口在 AI 未指派时整颗不渲染，新装用户（AI 没指派、
/// 下载 runtime 也常没起）在 Windows / Mac 上永远看不到它，也没有任何线索提示
/// 要先去「设置 › AI」指派。
///
/// 修法：入口门只剩平台合规（iOS 合规另由 ios_store_compliance_guard_test 钉），
/// 缺 AI 指派改在点击时推 AI 设置页，返回后已指派则继续进对话页。这组源码扫描
/// 钉住两侧，防止有人为了「没配就别显示」把 AI 判据加回入口门。
void main() {
  final String home = compactCode(
    File('lib/src/pages/implementations/home_page.dart').readAsStringSync(),
  );

  final DartSource launcher = DartSource.file(
    'lib/src/media/video/acquisition/ai_video_acquisition_launcher.dart',
  );
  final DartSource page = DartSource.file(
    'lib/src/pages/implementations/home_page.dart',
  );

  test('BUG-2694 入口门不再因 AI 未指派 / 下载 runtime 没起而隐藏入口', () {
    final String gate = compactCode(page.bodyCode('_canAiAcquire'));
    expect(gate, isNot(contains('resolveVideoAcquireAiProvider')));
    expect(gate, isNot(contains('videoResourceRegistry')));
    expect(gate, isNot(contains('videoDownloadPipelineService')));
  });

  test('入口仍尊重用户关掉的模块：AI 模块与下载模块', () {
    expect(
      home,
      contains('onAiAcquire:_canAiAcquire&&_aiAcquireModulesEnabled?'),
      reason: '模块门挂在入口渲染处，iOS 合规门 _canAiAcquire 另由合规守卫钉。',
    );
    final String gate = compactCode(page.bodyCode('_aiAcquireModulesEnabled'));
    expect(
      gate,
      contains('isAiModuleEnabled(appModel.moduleVisibility)'),
      reason: '关了 AI 模块 = 隐藏了设置 › AI，入口不得再把这页推出来。',
    );
    expect(gate, contains('moduleVisibility.isEnabled(ModuleId.browse)'));
  });

  test('互联 host 的 AI 助手与首页入口同一模块门：AI 模块关闭回「已关闭」', () {
    final DartSource assemblySource = DartSource.file(
      'lib/src/media/video/acquisition/app_video_acquisition_assembly.dart',
    );
    final String assembly = compactCode(
      assemblySource.code(assemblySource.namedArgument('videoAcquireBlocker')),
    );
    const int start = 0;
    final int disabled = assembly.indexOf(
      'returnkHostAssistantReasonDisabled;',
      start,
    );
    final int noProvider = assembly.indexOf(
      'returnkHostAssistantReasonNoProvider;',
      start,
    );
    expect(disabled, greaterThan(start));
    expect(noProvider, greaterThan(disabled));
    expect(
      assembly.indexOf('!isAiModuleEnabled(host.moduleVisibility)'),
      inInclusiveRange(0, disabled - 1),
      reason: '模块关闭必须先于「没配提供商」判出，否则对端被引向已隐藏的设置页。',
    );
  });

  test('BUG-2694 点击时 AI 未指派 → 推 AI 设置页，返回后重判再继续', () {
    final String open = compactCode(launcher.bodyCode('open'));
    expect(
      open,
      contains(
        'if(resolveVideoAcquireAiProvider(appModel.prefsRepo)==null){'
        '_launch.showMessage(context,t.ai_assist_no_provider);'
        'awaitpushAiSettingsPage(context);'
        'if(!context.mounted||'
        'resolveVideoAcquireAiProvider(appModel.prefsRepo)==null){'
        'return;}}',
      ),
    );
    // 路由本体在 ai_settings_route.dart（「AI 下载」三域共用）。
    expect(
      compactCode(
        File(
          'lib/src/pages/implementations/ai_settings_route.dart',
        ).readAsStringSync(),
      ),
      contains('SettingsDetailPage(destination:buildAiDestination())'),
      reason: 'pushAiSettingsPage 必须落到「设置 › AI」目的地。',
    );
  });
}
