import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// 下载任务列表里几个「先开菜单再点」的入口（2026-12-25 重设计后分组 / 排序 / 选择 /
/// 清除等不再平铺在工具条上）。
///
/// 在途任务的波浪进度条常驻动画时 pumpAndSettle 不会返回，这里一律按时长推帧。
Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Finder downloadMoreItem(String command) =>
    find.byKey(ValueKey<String>('download-task-more-$command'));

/// 打开列表的「⋯」菜单。
Future<void> openDownloadMoreMenu(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey<String>('download-task-more')));
  await _settle(tester);
}

/// 列表「⋯」菜单里的一项（select / collapse / clearCompleted / retryVisible …）。
Future<void> tapDownloadMore(WidgetTester tester, String command) async {
  await openDownloadMoreMenu(tester);
  await tester.tap(downloadMoreItem(command));
  await _settle(tester);
}

/// 宽屏「按状态 ▾」菜单里的一项：`group-collection`、`sort-title`、`reverse`……
Future<void> tapDownloadView(WidgetTester tester, String item) async {
  await tester.tap(find.byKey(const ValueKey<String>('download-task-view')));
  await _settle(tester);
  await tester.tap(find.byKey(ValueKey<String>('download-task-view-$item')));
  await _settle(tester);
}

/// 换分组：宽时在「按状态 ▾」里，窄时在「⋯」的第二层。[grouping] 是枚举名
/// （status / collection / kind / none）。
Future<void> groupDownloadTasksBy(WidgetTester tester, String grouping) async {
  if (find
      .byKey(const ValueKey<String>('download-task-view'))
      .evaluate()
      .isNotEmpty) {
    return tapDownloadView(tester, 'group-$grouping');
  }
  await tapDownloadMore(tester, 'group');
  await tester.tap(
    find.byKey(ValueKey<String>('download-task-view-group-$grouping')),
  );
  await _settle(tester);
}

/// 往任务搜索框里打字；窄屏先把搜索展开。
Future<void> searchDownloadTasks(WidgetTester tester, String query) async {
  final Finder toggle = find.byKey(
    const ValueKey<String>('download-task-search-toggle'),
  );
  final Finder field = find.byKey(
    const ValueKey<String>('download-task-search'),
  );
  if (toggle.evaluate().isNotEmpty && field.evaluate().isEmpty) {
    await tester.tap(toggle);
    await _settle(tester);
  }
  await tester.enterText(field, query);
  await _settle(tester);
}

/// 点一行（面板 / 整页详情）。
Future<void> openDownloadDetail(WidgetTester tester, String taskId) async {
  await tester.tap(
    find.byKey(ValueKey<String>('download-task-toggle-$taskId')),
  );
  await _settle(tester);
}

/// 任务行「⋯」菜单里的一项。
Finder downloadRowMenuItem(String taskId, String action) =>
    find.byKey(ValueKey<String>('download-task-menu-item-$taskId-$action'));

Future<void> openDownloadRowMenu(WidgetTester tester, String taskId) async {
  await tester.tap(find.byKey(ValueKey<String>('download-task-menu-$taskId')));
  await _settle(tester);
}

/// 详情（面板或整页）里的动作按钮。
Finder downloadDetailAction(String taskId, String action) =>
    find.byKey(ValueKey<String>('download-task-detail-action-$taskId-$action'));
