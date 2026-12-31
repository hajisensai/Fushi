// tests-for-changes: fushi/lib/src/pages/implementations/video_fushi/**

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/remote_subtitle_catalog.dart';

import '../helpers/dart_decl_ast.dart';

/// 反馈 1QkmT2vVTm「我的互联日语字幕消失了」。
///
/// 根因：`_loadRemoteStream` 只在「这一集没有持久化字幕选择」时才下载 host 默认
/// 字幕，而菜单「服务端字幕」行唯一的数据源 `_remoteSubtitlePath` 只在那条分支里赋值。
/// 用户关过一次字幕（`off:`）、或选过一次内嵌英文轨（`embedded:0`），重进后 host 上的
/// 日语 sidecar 就不再出现在字幕菜单里，再也选不回来。
///
/// 修法：「列不列」与「挂不挂」拆开——[planRemoteBackendDefaultSubtitle] 给出计划，
/// 有选择时走 listOnly：起播后照样下载登记成菜单行，只是不挂到播放上。
///
/// 播放页在 headless test 里跑不起真播放器（见
/// video_remote_default_subtitle_failure_guard_test），页面接线用源码守卫钉住。
void main() {
  group('planRemoteBackendDefaultSubtitle', () {
    test('后端没有默认字幕 → none', () {
      expect(
        planRemoteBackendDefaultSubtitle(
          backendOffersDefault: false,
          selectionRestored: false,
          hasPreresolvedCues: false,
        ),
        RemoteBackendDefaultSubtitlePlan.none,
      );
      expect(
        planRemoteBackendDefaultSubtitle(
          backendOffersDefault: false,
          selectionRestored: true,
          hasPreresolvedCues: true,
        ),
        RemoteBackendDefaultSubtitlePlan.none,
      );
    });

    test('没有别的选择 → apply（起播挂上）', () {
      expect(
        planRemoteBackendDefaultSubtitle(
          backendOffersDefault: true,
          selectionRestored: false,
          hasPreresolvedCues: false,
        ),
        RemoteBackendDefaultSubtitlePlan.apply,
      );
    });

    test('已恢复上次选择（关闭 / 内嵌轨 / 本机档）→ 仍要列出，只是不挂', () {
      expect(
        planRemoteBackendDefaultSubtitle(
          backendOffersDefault: true,
          selectionRestored: true,
          hasPreresolvedCues: false,
        ),
        RemoteBackendDefaultSubtitlePlan.listOnly,
      );
    });

    test('预解析轨优先挂上时，后端默认字幕也照样列出', () {
      expect(
        planRemoteBackendDefaultSubtitle(
          backendOffersDefault: true,
          selectionRestored: false,
          hasPreresolvedCues: true,
        ),
        RemoteBackendDefaultSubtitlePlan.listOnly,
      );
    });
  });

  group('播放页接线（源码守卫）', () {
    final DartSource page = DartSource.library(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    final FunctionBody load = page.body(
      '_loadRemoteStream',
      owner: '_VideoFushiPageState',
    );
    test('计划由已恢复的选择驱动，而不是选择本身挡掉下载', () {
      final Expression plan = callsNamed(
        load,
        'planRemoteBackendDefaultSubtitle',
      ).single;
      expect(
        namedArgumentNodes(plan, 'selectionRestored').single.toSource(),
        'subtitleResolved',
      );
      expect(
        nodesOf<IfStatement>(load).where(
          (node) =>
              sameCode(
                node.expression.toSource(),
                'urls.subtitleUrl != null',
              ) &&
              node.parent is IfStatement,
        ),
        isEmpty,
      );
    });

    test('listOnly 在起播成功后登记菜单行，且换集作废', () {
      final Expression apply = callsNamed(load, '_applyLoad').single;
      final IfStatement listOnly = nodesOf<IfStatement>(load).singleWhere(
        (node) => sameCode(
          node.expression.toSource(),
          'backendDefaultPlan == RemoteBackendDefaultSubtitlePlan.listOnly',
        ),
      );
      final IfStatement success = listOnly.parent!
          .thisOrAncestorOfType<IfStatement>()!;
      expect(success.offset, greaterThan(apply.end));
      expect(
        sameCode(
          success.expression.toSource(),
          'seq.isCurrent && mounted && !_failed',
        ),
        isTrue,
      );
      expect(
        nodesOf<IfStatement>(success.thenStatement),
        contains(same(listOnly)),
      );
      final Expression request = callsNamed(
        listOnly.thenStatement,
        '_listRemoteBackendDefaultSubtitle',
      ).single;
      expect(namedArgumentNodes(request, 'seq').single.toSource(), 'seq');

      final FunctionBody list = page.body(
        '_listRemoteBackendDefaultSubtitle',
        owner: '_VideoFushiPageState',
      );
      final Statement guard = singleStatement(
        list,
        'if (!seq.isEpisodeCurrent || !mounted) return;',
      );
      final IfStatement empty = nodesOf<IfStatement>(
        list,
      ).singleWhere((node) => node.expression.toSource() == 'cues.isEmpty');
      expect(hasStatement(empty.thenStatement, 'return;'), isTrue);
      final AssignmentExpression write = nodesOf<AssignmentExpression>(list)
          .singleWhere(
            (node) => sameCode(
              node.toSource(),
              'seq.state.remoteSubtitlePath = subtitle.path',
            ),
          );
      expect(
        guard.offset,
        greaterThan(callsNamed(list, '_loadExternalSubtitleCues').single.end),
      );
      expect(write.offset, greaterThan(guard.end));
      expect(write.offset, greaterThan(empty.end));
      // 只列不挂，不改主字幕选择与播放器 cue。
      expect(identifiersIn(list), isNot(contains('_currentSubtitleSource')));
      expect(callsNamed(list, 'setCues'), isEmpty);
    });
  });
}
