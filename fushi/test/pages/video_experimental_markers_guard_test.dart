import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';
import '../../tool/i18n_source.dart';

/// 源码守卫：锁定「视频功能已毕业为常驻 tab，移除所有实验性视觉标记」，防回归：
///   1. 设置页不再有「实验性功能」区块里的视频开关（功能不再受开关门控）。
///   2. 底栏视频 tab 图标不带实验性小圆点徽标（视频已是常驻功能）。
///   3. 视频页头下方不再有实验性提示横幅，且 i18n key video_experimental_banner 已删除。
///
/// 用源码扫描而非整页 widget pump：底栏自绘导航 + 视频页都依赖完整 AppModel + DB +
/// FushiFocusRoot，整页启动成本高且脆弱；这些不变式正是本次需求的精确正面，源码
/// 扫描足以守住（与 video_tags_menu_source_guard_test 同范式）。
String _read(String relative) {
  final File f = File(relative);
  if (!f.existsSync()) {
    throw StateError(
      'missing source: $relative (cwd=${Directory.current.path})',
    );
  }
  return f.readAsStringSync();
}

void main() {
  group('视频功能毕业：设置不再门控', () {
    // TODO-586：实验视频开关若存在只会落在 video 或 system 领域文件，拼两份扫描。
    final String schemaSrc =
        _read('lib/src/settings/settings_schema_video.dart') +
        _read('lib/src/settings/settings_schema_system.dart');

    test('设置 schema 不再有实验视频开关项', () {
      expect(
        schemaSrc.contains('system.experimental_video'),
        isFalse,
        reason: '实验视频开关应已从设置中删除（视频改为常驻）',
      );
      expect(
        schemaSrc.contains('setExperimentalVideoEnabled'),
        isFalse,
        reason: '不应再调用已删除的 setExperimentalVideoEnabled',
      );
      expect(
        schemaSrc.contains('t.section_experimental'),
        isFalse,
        reason: '「实验性功能」设置区块应已删除',
      );
    });
  });

  group('底栏视频 tab 实验性徽标', () {
    final String navSrc = _read(
      'lib/src/utils/adaptive/adaptive_navigation.dart',
    );
    final DartSource homeAst = DartSource.library(
      'lib/src/pages/implementations/home_page.dart',
    );

    test('AdaptiveNavItem 暴露 experimentalBadge 字段', () {
      expect(navSrc.contains('this.experimentalBadge'), isTrue);
    });

    test('实验性目的地用共享 Badge 叠加图标', () {
      // 01b40f7d304 收口到共享控件；无 label 仍是小圆点。
      // 锚定方法本体，别让其它导航分支的徽标调用代偿这里的回归。
      // 命名参数也有顶格 `}`，用共享词法配对定位真正的方法体结尾。
      final String body = maskComments(
        methodBody(navSrc, 'Widget _maybeBadge('),
      );
      expect(body, contains('if (!item.experimentalBadge)'));
      expect(body, contains('FushiBadgeControl(child: child)'));
      expect(body, isNot(contains('label:')));
    });

    test('视频 tab 导航项不再带实验性小圆点徽标（底栏小红点已移除）', () {
      // 锚定到 _homeNavItemBase 的 HomeTab.video 分支，确保断言落在视频项而非别的
      // tab。用户要求去掉视频底栏小红点。
      final FunctionBody baseBody = homeAst.body('_homeNavItemBase');
      final List<SwitchMember> videoCases = <SwitchMember>[
        for (final SwitchMember m in nodesOf<SwitchMember>(baseBody))
          if (switch (m) {
            SwitchCase(:final Expression expression) => sameCode(
              expression.toSource(),
              'HomeTab.video',
            ),
            SwitchPatternCase(:final GuardedPattern guardedPattern) => sameCode(
              guardedPattern.toSource(),
              'HomeTab.video',
            ),
            _ => false,
          })
            m,
      ];
      expect(videoCases, hasLength(1), reason: '应有 HomeTab.video 导航项');
      expect(
        homeAst.code(videoCases.single).contains('experimentalBadge'),
        isFalse,
        reason: '视频 tab 不应再带实验性徽标（底栏小红点已移除）',
      );
    });
  });

  group('视频页不再有实验性提示横幅', () {
    final String videoSrc = _read(
      'lib/src/pages/implementations/home_video_page.dart',
    );
    final String baseI18n = appI18nText('en');
    final String zhI18n = appI18nText('zh-CN');

    test('视频页不再渲染实验性横幅（方法与调用均已删除）', () {
      expect(
        videoSrc.contains('_buildExperimentalBanner'),
        isFalse,
        reason: '视频已是常驻功能，实验性横幅方法/调用应已删除',
      );
      expect(
        videoSrc.contains('video_experimental_banner'),
        isFalse,
        reason: '视频页不应再引用 video_experimental_banner 文案',
      );
      expect(
        videoSrc.contains('Icons.science_outlined'),
        isFalse,
        reason: '实验性烧瓶图标应随横幅一并删除',
      );
    });

    test('i18n key video_experimental_banner 已从源文件删除', () {
      expect(
        baseI18n.contains('video_experimental_banner'),
        isFalse,
        reason: '英文源文件不应再有该 key',
      );
      expect(
        zhI18n.contains('video_experimental_banner'),
        isFalse,
        reason: '中文源文件不应再有该 key',
      );
    });
  });

  group('视频页页头与书架/词典统一', () {
    final String videoSrc = _read(
      'lib/src/pages/implementations/home_video_page.dart',
    );

    test('改用 FushiPageHeader 大标题，不再用 adaptiveAppBar 小标题', () {
      expect(
        videoSrc.contains('FushiPageHeader('),
        isTrue,
        reason: '标题字号要与书架/词典统一，须用 FushiPageHeader',
      );
      expect(
        videoSrc.contains('appBar: adaptiveAppBar('),
        isFalse,
        reason: '不应再用独立 Scaffold + adaptiveAppBar（小标题）',
      );
    });

    test('动作按钮用 FushiIconButton（与书架按钮位置/样式统一）', () {
      expect(videoSrc.contains('FushiIconButton('), isTrue);
      // 旧实现用 Material IconButton(onPressed: ...)；统一后走 FushiIconButton(onTap:)。
      // 正反锚原先挂在页头统计钮上，统计入口收敛到首页 dashboard 后那颗钮已撤——
      // 只删正锚会让反锚 `onPressed: _openStatistics` 变成对不存在符号的恒真断言，
      // 整条不变式零覆盖。锚点迁到仍在页头的收藏夹钮；收藏夹入口收敛到首页
      // dashboard（2026-10-14）后再迁到「管理来源」钮；#3515 把独立使用时的「管理
      // 来源」收进页头「⋯」（FushiHeaderMoreEntry.onSelected），锚点跟随。
      expect(videoSrc.contains('onSelected: _openManageSources'), isTrue);
      expect(
        videoSrc.contains('onPressed: _openManageSources'),
        isFalse,
        reason: '不应再用裸 Material IconButton(onPressed:) 作页头动作',
      );
      expect(
        videoSrc.contains('_openStatistics'),
        isFalse,
        reason: '视频页头统计入口已收敛到首页 dashboard',
      );
      expect(
        videoSrc.contains('onTap: _openImport'),
        isFalse,
        reason: '常规单视频导入按钮已从视频媒体库删除',
      );
      expect(videoSrc.contains('onPressed: _openImport'), isFalse);
    });

    test('用 DesktopContentLayout 约束宽度（与书架 readerShelf 一致）', () {
      expect(videoSrc.contains('DesktopContentLayout('), isTrue);
      expect(
        videoSrc.contains('DesktopContentKind.readerShelf'),
        isTrue,
        reason: '桌面内容宽度应与书架统一',
      );
    });

    test('页头五平台恒建（与书架/词典同一版面）', () {
      expect(videoSrc, contains('_buildPageHeader(allTags),'));
    });
  });
}
