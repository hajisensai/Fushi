import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// BUG-3492：在线视频后台制卡时弹窗当场只拿到「已加入」（`MinePopupResult.queued`），
/// 卡真正进 Anki 是在后台任务落地那一刻。落地后必须经 [MinedStateSignal] 通知正在
/// 显示这个词的弹窗重问 Anki，把「已加入」换成真 ✓——否则同一个弹窗里点 ✓ / 从
/// 「高级制卡」回点都走不到覆盖，用户只能关掉弹窗重新查词。
///
/// 后台落卡在视频页私有方法 `_mineVideoCard` 里，要真跑需要播放器 + ffmpeg + Anki；
/// popup.js 侧的行为由 `test/utils/misc/popup_asset_behavior_test.js` 真跑钉住，这里
/// 只钉住宿主那一半接线没被拆掉。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  final FunctionBody mine = page.body('_mineVideoCard');
  final Expression track = callsNamed(mine, '_trackBackgroundMine').single;
  final Statement queued = statementsMatching(
    mine,
    'return MinePopupResult.queuedLanding(landedMine);',
  ).single;

  test('后台落卡成功后通知弹窗重问这个词的制卡态', () {
    expect(track.end, lessThan(queued.offset));
    final IfStatement notify = nodesOf<IfStatement>(track).singleWhere(
      (IfStatement gate) => gate.expression.toSource() == 'landed.ankiConnect',
    );
    final String branch = page.code(notify);
    expect(
      branch,
      contains("MinedStateSignal.instance.notifyWord(fields['expression']"),
      reason: '落地后要通知弹窗刷新，否则同一弹窗里的「已加入」永远不撤',
    );
    expect(
      branch,
      contains('landed.ankiConnect'),
      reason: '只有卡真的进了 Anki 才通知（暂存 / 失败不该把按钮画成 ✓）',
    );
  });

  // 排队覆盖（方案 B）的结算必须覆盖所有结局：`then(onSuccess, onError:)` 的 onError
  // 只接 job 自己的错误，onSuccess 里 `land(res)` 抛错时不会走到它——不包住就会让这个词
  // 的在途标记永远不清、排队的覆盖永远不结算。
  test('后台落卡：land 抛错也结算排队的覆盖，且按写入代号结算', () {
    final Expression landed = variableInitializerIn(mine, 'landedMine');
    expect(landed.end, lessThan(track.offset));
    final String branch = page.code(landed);
    final String source = page.code(mine);
    expect(
      RegExp(
        r'try \{\s*landed = land\(res\);\s*\} on Object catch \(error\) \{\s*'
        r'settleFailed\(error\);\s*rethrow;',
      ).hasMatch(branch),
      isTrue,
      reason: 'land(res) 抛错必须先结算排队的覆盖再抛出',
    );
    expect(
      RegExp(
        r'onError: \(Object error, StackTrace stack\) \{\s*settleFailed\(error\);',
      ).hasMatch(branch),
      isTrue,
      reason: 'job 自己抛错同样要结算',
    );
    expect(
      source,
      contains('_pendingOverwrites.addStarted(overwriteKey)'),
      reason: '每次后台写入领一个代号',
    );
    expect(branch, contains('overwriteAddId,'), reason: '结算时带上这次写入的代号');
  });

  // 回给弹窗的「已加入」带着落地结局（查词事件据此关联落地的卡）。那个结局经
  // [MinePopupResult.queuedLanding] 收成「永不抛」，错误只走 _trackBackgroundMine 这一条链报告与重试；
  // 落地 future 的成功分支与出错分支都要先结算排队的覆盖，通知弹窗仍只在卡真进了 Anki 时发。
  test('后台落卡：落地结局交给弹窗时不抛，结算与通知各在原位', () {
    final String body = page.code(mine);
    expect(
      RegExp(
        r'final Future<MinePopupResult> landedMine = job\.then<MinePopupResult>\('
        r'[\s\S]*?landed = land\(res\);\s*\} on Object catch \(error\) \{\s*'
        r'settleFailed\(error\);'
        r'[\s\S]*?onError: \(Object error, StackTrace stack\) \{\s*'
        r'settleFailed\(error\);'
        r'[\s\S]*?\);\s*_trackBackgroundMine\(',
      ).hasMatch(body),
      isTrue,
      reason: '落地结局 landedMine 的成功 / 出错分支都要先结算，然后才交给 _trackBackgroundMine',
    );
    // 错误由 _trackBackgroundMine 那条链接住；只有卡真进了 Anki 才通知弹窗；弹窗拿到的
    // 是 queuedLanding（永不抛的落地结局）。
    expect(
      RegExp(
        r'_trackBackgroundMine\(\s*landedMine\.then\('
        r'[\s\S]*?if \(landed\.ankiConnect\) \{\s*'
        r'MinedStateSignal\.instance\.notifyWord\('
        r'[\s\S]*?return MinePopupResult\.queuedLanding\(landedMine\);',
      ).hasMatch(body),
      isTrue,
      reason: '错误走 _trackBackgroundMine 链、通知只在进了 Anki 时发、弹窗拿 queuedLanding',
    );
  });

  test('迟到的覆盖请求按那次写入的结局回 settled，而不是一律说「还在写入」', () {
    final FunctionBody request = page.body('_onQueueOverwriteImpl');
    final IfStatement lateRequest = nodesOf<IfStatement>(request).singleWhere(
      (IfStatement branch) => sameCode(
        branch.expression.toSource(),
        '!_pendingOverwrites.isAddPending(key)',
      ),
    );
    expect(
      lateRequest.end,
      lessThan(variableInitializerIn(request, 'overrides').offset),
    );
    final String body = page.code(lateRequest.thenStatement);
    expect(body, contains('_pendingOverwrites.lastLanded(key)'));
    expect(body, contains('QueuedOverwriteSettled.landed'));
    expect(body, contains('QueuedOverwriteSettled.failed'));
  });
}
