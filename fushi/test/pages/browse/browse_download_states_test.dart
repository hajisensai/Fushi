import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/download_tasks/download_task_browser.dart';
import 'package:fushi/src/media/download_tasks/download_task_card.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/download_task_browser_actions.dart';
import '../../helpers/shortcut_scope.dart';
import 'browse_shell_harness.dart';

DownloadTaskEntry _task(
  String id, {
  DownloadTaskStatus status = DownloadTaskStatus.active,
  String? problem,
}) => DownloadTaskEntry(
  id: id,
  title: 'Task $id',
  kind: DownloadTaskKind.video,
  status: status,
  progress: 0.4,
  actions: DownloadTaskActions(
    retry: problem == null ? null : () async {},
    pause: problem == null ? () async {} : null,
  ),
  builder: (BuildContext context) => DownloadTaskCard(
    taskId: id,
    title: 'Task $id',
    status: downloadTaskStatusLabel(status),
    progress: 0.4,
    problem: problem,
    details: Text('details-$id'),
  ),
);

/// 任务列表的各种状态与详情容器：三种外观 × 宽窄。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  final Finder panel = find.byKey(
    const ValueKey<String>('download-task-detail-panel'),
  );
  final Finder close = find.byKey(
    const ValueKey<String>('download-task-detail-close'),
  );

  Future<void> pump(
    WidgetTester tester,
    BrowseSkin skin,
    Size size,
    Widget child,
  ) =>
      pumpBrowseShell(tester, withShortcutScope(child), skin: skin, size: size);

  for (final BrowseSkin skin in BrowseSkin.values) {
    for (final bool wide in <bool>[true, false]) {
      final Size size = wide ? kBrowseWide : kBrowseNarrow;
      final String tag = '${skin.name} ${wide ? '宽屏' : '窄屏'}';

      testWidgets('$tag：没有任务给去发现 / 添加任务两个出口', (WidgetTester tester) async {
        int added = 0;
        int discovered = 0;
        await pump(
          tester,
          skin,
          size,
          DownloadTaskBrowser(
            tasks: const <DownloadTaskEntry>[],
            onAddTask: () => added++,
            onOpenDiscover: () => discovered++,
          ),
        );
        expect(find.text(t.download_empty_title), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey<String>('download-task-empty-discover')),
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('download-task-empty-add')),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect((discovered, added), (1, 1));
        expect(tester.takeException(), isNull);
      });

      testWidgets('$tag：还在读库时画骨架，不说「没有任务」', (WidgetTester tester) async {
        await pump(
          tester,
          skin,
          size,
          const DownloadTaskBrowser(
            tasks: <DownloadTaskEntry>[],
            loading: true,
          ),
        );
        expect(
          find.byKey(const ValueKey<String>('download-task-skeleton')),
          findsOneWidget,
        );
        expect(find.text(t.download_empty_title), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('$tag：详情是${wide ? '面板' : '整页'}；任务消失就收掉', (
        WidgetTester tester,
      ) async {
        final ValueNotifier<List<DownloadTaskEntry>> tasks =
            ValueNotifier<List<DownloadTaskEntry>>(<DownloadTaskEntry>[
              _task('a'),
              _task(
                'b',
                status: DownloadTaskStatus.attention,
                problem: 'Disk full',
              ),
            ]);
        addTearDown(tasks.dispose);
        final List<bool> pages = <bool>[];
        await pump(
          tester,
          skin,
          size,
          ValueListenableBuilder<List<DownloadTaskEntry>>(
            valueListenable: tasks,
            builder: (_, List<DownloadTaskEntry> value, _) =>
                DownloadTaskBrowser(
                  tasks: value,
                  onDetailPageChanged: pages.add,
                ),
          ),
        );
        // 出错的那条：原因写在行上，重试直接可点。
        expect(find.text('Disk full'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('download-task-quick-retry-b')),
          findsOneWidget,
        );

        await openDownloadDetail(tester, 'b');
        expect(find.text('details-b'), findsOneWidget);
        expect(panel, wide ? findsOneWidget : findsNothing);
        expect(pages, wide ? isEmpty : <bool>[true]);
        if (wide) {
          // 面板开着直接点另一行：换内容，不叠第二块。
          await openDownloadDetail(tester, 'a');
          expect(find.text('details-b'), findsNothing);
          expect(find.text('details-a'), findsOneWidget);
          await tester.tap(close);
          await tester.pump(const Duration(seconds: 1));
          expect(panel, findsNothing);
          await openDownloadDetail(tester, 'b');
        }

        tasks.value = <DownloadTaskEntry>[_task('a')];
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('details-b'), findsNothing);
        expect(panel, findsNothing);
        expect(find.text('Task a'), findsOneWidget);
        if (!wide) expect(pages, <bool>[true, false]);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('窗口跨过分界：整页换成面板，再换回整页，开着的任务不变', (WidgetTester tester) async {
    await pump(
      tester,
      BrowseSkin.fushi,
      kBrowseNarrow,
      DownloadTaskBrowser(tasks: <DownloadTaskEntry>[_task('a')]),
    );
    await openDownloadDetail(tester, 'a');
    expect(panel, findsNothing);
    expect(find.text('details-a'), findsOneWidget);

    Future<void> resize(Size size) async {
      tester.view.physicalSize = size;
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await resize(kBrowseWide);
    expect(panel, findsOneWidget);
    expect(find.text('details-a'), findsOneWidget);
    await resize(kBrowseNarrow);
    expect(panel, findsNothing);
    expect(find.text('details-a'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
