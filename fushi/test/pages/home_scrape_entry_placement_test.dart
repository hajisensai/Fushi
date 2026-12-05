// 首页「后台任务」入口（同步 / 复习同步 / 视频源补刮）的摆放判据（review of
// PR #2074，2026-11-03 并入同步进度后改名）。
//
// 回归原样：Apple（Cupertino）下 `_shellFabHostedByBar` 在桌面与移动布局都恒为
// true，右下 FAB 不再画；替代入口只在外壳大标题行右侧出现——而首页 / 设置 /
// 浏览器扩展这几个 tab 的外壳大标题行高度为 0（`_shellBarTitleFor` 返回 null），
// 按钮根本画不出来。后台任务跑着时用户既看不到进度也打不开面板。
//
// MD3 手机（2026-11-04 用户）：入口不许顶替悬浮底栏的「查词」FAB，而是在它正上方
// 另叠一颗小环钮——所以 MD3 从不由栏承载，底栏也不再接外壳的页面 FAB。
//
// 判据抽成纯函数 [homeBackgroundTasksHostedByChrome]，这里逐格钉住；末尾的源码
// 守卫钉住两套布局都经它赋值、且「标题行可见」与标题条判「有标题」同源。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';

void main() {
  group('homeBackgroundTasksHostedByChrome', () {
    test('Apple：外壳大标题行不可见（首页 / 设置 / 浏览器扩展）→ 保留 FAB', () {
      expect(
        homeBackgroundTasksHostedByChrome(
          tasksInNavigationBar: true,
          shellTitleVisible: false,
        ),
        isFalse,
        reason: '没有标题行可承载入口，FAB 不能收走',
      );
    });

    test('Apple：外壳大标题行可见（库页 / 浏览 / 查词）→ 入口在标题行动作位', () {
      expect(
        homeBackgroundTasksHostedByChrome(
          tasksInNavigationBar: true,
          shellTitleVisible: true,
        ),
        isTrue,
      );
    });

    test('MD3：从不由栏承载（手机叠在底栏 FAB 上方，桌面右下），与标题行无关', () {
      for (final bool shellTitleVisible in <bool>[false, true]) {
        expect(
          homeBackgroundTasksHostedByChrome(
            tasksInNavigationBar: false,
            shellTitleVisible: shellTitleVisible,
          ),
          isFalse,
        );
      }
    });
  });

  test('两套布局都经同一判据决定是否收走 FAB，标题行可见性与标题条同源', () {
    final String src = File(
      'lib/src/pages/implementations/home_page.dart',
    ).readAsStringSync();
    // 是否收走右下 FAB 由外壳契约（`_HomeShellSkin.bodyTasksFab`）决定，两套实现
    // 都经同一判据。
    expect(
      RegExp(
        r'if \(!homeBackgroundTasksHostedByChrome\(',
      ).allMatches(src).length,
      2,
      reason: 'M3E 与 Apple 两套外壳各经判据一次',
    );
    expect(
      src,
      contains('titleRowShown: _shellBarTitleFor(_visibleTab) != null'),
      reason: '「标题行可见」必须取外壳标题条判「有标题」的同一份数据',
    );
    expect(
      RegExp(r'shellTitleVisible: titleRowShown').allMatches(src).length,
      2,
    );
    expect(
      src,
      contains('title: _shellBarTitleFor(_visibleTab),'),
      reason: '外壳标题条画的就是这一份（页头大字库页为 null，BUG-4722）',
    );
    expect(
      src,
      isNot(contains('isGlassDesign(context)')),
      reason: '按设计系统一刀切收走 FAB 就是本条回归本身',
    );
    // 右下 FAB 仍由这一位门控，且同步任务也能点亮它（不只补刮）。
    expect(
      src,
      matches(
        RegExp(
          r'if \(_hasBackgroundTasks\)\s+\.\.\._HomeShellSkin\.of\(context\)'
          r'\.bodyTasksFab\(',
        ),
      ),
    );
    expect(src, contains('_syncTasksActive ||'));
    // 跑完但有失败、用户还没看过的同步也点亮它（拍板台
    // design-avatar-combo-placement：头像只管账户，失败提示回到这颗按钮）。
    expect(src, contains('_syncFailuresUnseen ||'));
    // 首页不再由头像外圈承接、不再豁免这颗 FAB。
    expect(src, isNot(contains('homeBackgroundTasksOnAvatar')));
  });

  test('MD3 手机：入口叠在底栏 FAB 上方，不顶替「查词」FAB', () {
    final String src = File(
      'lib/src/pages/implementations/home_page.dart',
    ).readAsStringSync();
    expect(
      src,
      isNot(contains('materialFab:')),
      reason: '外壳不再把页面 FAB 塞进悬浮底栏，底栏那颗始终是「查词」',
    );
    expect(
      src,
      contains('materialNavBarFabExtent('),
      reason: '叠放的入口中线按底栏 FAB 的实际边长对齐',
    );
  });

  test('后台任务入口走设计系统 FushiFab，不画裸 FloatingActionButton', () {
    final String src = File(
      'lib/src/pages/implementations/home_page.dart',
    ).readAsStringSync();
    final int start = src.indexOf('Widget _buildBackgroundTasksFab() {');
    expect(start, isNonNegative, reason: '入口构建方法不能改名丢失');
    final int end = src.indexOf('\n  }\n', start);
    final String body = src.substring(start, end);
    expect(body, contains('FushiFab('));
    expect(
      body,
      isNot(contains('FloatingActionButton')),
      reason: '裸 FAB 拿不到 M3E 尺寸档 / 按压形变，Apple 下也不是原生玻璃圆钮',
    );
    // 叠放（M3E 手机：底栏 FAB 正上方）由外壳契约的 `placeTasksFab` 摆。
    final int place = src.indexOf(
      'Widget placeTasksFab(',
      src.indexOf('final class _HomeShellMaterialSkin'),
    );
    expect(place, isNonNegative, reason: 'M3E 外壳的入口摆放成员不能改名丢失');
    expect(
      src.substring(place, src.indexOf('\n  }\n', place)),
      contains('fushiFabMetrics('),
      reason: '叠放对齐用的边长必须取 FushiFab 自己的尺寸档，不另写死数字',
    );
    // 进度环边长按设计系统取（`_HomeShellSkin.backgroundTasksRing`），M3E 一侧同样
    // 取 FushiFab 自己的尺寸档。
    final int ring = src.indexOf(
      '({double size, double iconSize}) backgroundTasksRing(BuildContext context) =>',
    );
    expect(ring, isNonNegative, reason: '进度环尺寸契约成员不能改名丢失');
    expect(
      src.substring(ring, src.indexOf(';', ring)),
      contains('fushiFabMetrics(FushiFabSize.regular)'),
      reason: 'M3E 进度环边长取 FushiFab 常规档，不另写死数字',
    );
  });
}
