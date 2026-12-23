import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/stat_session_list.dart';
import 'package:fushi/src/pages/implementations/stat_shared.dart';
import 'package:fushi_engine/stats/study_sessions.dart';
import 'package:fushi_core/fushi_core.dart';
import '../helpers/glass_unwrap.dart';

/// 统计页会话流（用户 2026-09-08：每个域都要会话级统计，能删误点的会话）的行为守卫：
///  * 每行显示 标题 · 起止 · 量纲；空串标题回退 mediaKey；
///  * BUG-2417：命中合集的行在条目名上方挂合集名，标题最多两行（不再单行截断）；
///  * 区块只显示前 [limit] 行，多出来时给「全部会话 (N)」入口进 sheet；
///  * 垃圾桶 → 确认框（会话专用文案）→ 点删除才回调 [onDelete] 并移除该行；取消不动。
StudySession _session(
  String uid, {
  String kind = kActivityMediaBook,
  String title = 'T',
  int start = 0,
  int end = 60000,
  int ms = 60000,
  int chars = 0,
  String deviceId = 'dev',
}) => StudySession(
  mediaKind: kind,
  mediaKey: 'k-$uid',
  title: title,
  format: '',
  deviceId: deviceId,
  startAt: start,
  endAt: end,
  durationMs: ms,
  chars: chars,
  pages: 0,
  segmentUids: <String>[uid],
);

Future<void> _pump(
  WidgetTester tester, {
  required List<StudySession> sessions,
  required Future<void> Function(StudySession) onDelete,
  StatSessionEditOf? onEdit,
  StatSessionSource? readSessions,
  StatSessionClearAll? onClearAll,
  StatSessionCollectionOf? collectionOf,
  StatSessionCoverOf? coverOf,
  StatSessionTitleOf? titleOf,
  int limit = 8,
}) async {
  // 模拟页面持有的重聚合结果。部分测试自行提供派生器，允许段集合变化。
  List<StudySession> current = sessions;
  await tester.pumpWidget(
    TranslationProvider(
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: StatefulBuilder(
              builder: (BuildContext context, StateSetter rebuild) =>
                  buildStatSessionSection(
                    context,
                    readSessions: readSessions ?? () => current,
                    titleOf: titleOf ?? (StudySession s) => s.title,
                    collectionOf: collectionOf,
                    coverOf: coverOf,
                    onDelete: (StudySession s) async {
                      await onDelete(s);
                      rebuild(
                        () => current = current
                            .where((StudySession row) => row != s)
                            .toList(),
                      );
                    },
                    onEdit: (StudySession s, StudySessionEdit e) async {
                      await onEdit?.call(s, e);
                      rebuild(
                        () => current = <StudySession>[
                          for (final StudySession row in current)
                            if (row == s) row.withEdit(e) else row,
                        ],
                      );
                    },
                    onClearAll: onClearAll ?? (List<StudySession> b) async {},
                    limit: limit,
                  ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  testWidgets('每行：标题 + 起止 · 量纲；空标题回退 mediaKey', (WidgetTester tester) async {
    await _pump(
      tester,
      sessions: <StudySession>[
        _session('a', title: '小説', chars: 1200),
        _session('b', title: '', kind: kActivityMediaVideo),
      ],
      onDelete: (_) async {},
    );
    expect(find.text('小説'), findsOneWidget);
    expect(find.text('k-b'), findsOneWidget, reason: '空标题回退 mediaKey');
    expect(find.text(t.stat_sessions_recent), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline), findsNWidgets(2));
    expect(
      find.textContaining(formatStatSessionMeta(_session('a', chars: 1200))),
      findsOneWidget,
    );
    expect(find.text(t.stat_sessions_empty), findsNothing);
  });

  testWidgets('反馈 9NDvo0LHas：手动补记与文件导入各有标识，计时器记下的没有', (
    WidgetTester tester,
  ) async {
    await _pump(
      tester,
      sessions: <StudySession>[
        _session('a', deviceId: '${kManualStudyDevicePrefix}e1'),
        _session('b', deviceId: '${kImportedStudyDevicePrefix}hoshi'),
        _session('c'),
      ],
      onDelete: (_) async {},
    );
    expect(find.textContaining(t.stat_session_origin_manual), findsOneWidget);
    expect(find.textContaining(t.stat_session_origin_import), findsOneWidget);
  });

  testWidgets('BUG-2417：命中合集的行带合集名，未命中只有条目名', (WidgetTester tester) async {
    await _pump(
      tester,
      sessions: <StudySession>[
        _session('a', title: '暗中行动', kind: kActivityMediaVideo),
        _session('b', title: '独立的一本书'),
      ],
      collectionOf: (StudySession s) =>
          s.mediaKey == 'k-a' ? 'Re：从零开始的异世界生活' : null,
      onDelete: (_) async {},
    );
    expect(
      find.text('Re：从零开始的异世界生活'),
      findsOneWidget,
      reason: '分集名单看认不出作品，合集名必须上屏',
    );
    expect(find.text('暗中行动'), findsOneWidget, reason: '合集名不顶掉条目名');
    expect(find.text('独立的一本书'), findsOneWidget);
    expect(
      find.byIcon(Icons.folder_outlined),
      findsOneWidget,
      reason: '不属于合集的行不挂标签',
    );
  });

  testWidgets('BUG-2417：合集名进删除确认文案', (WidgetTester tester) async {
    await _pump(
      tester,
      sessions: <StudySession>[
        _session('a', title: '暗中行动', kind: kActivityMediaVideo),
      ],
      collectionOf: (StudySession s) => '异世界生活',
      onDelete: (_) async {},
    );
    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    expect(find.textContaining('异世界生活 - 暗中行动'), findsOneWidget);
  });

  testWidgets('BUG-2417：长标题排到第二行而不是单行省略', (WidgetTester tester) async {
    // MD3 列表行重做（2026-10：行内缩 4 + 行首间距 16）后文本列比旧实现窄约
    // 20dp；用一个在 400dp 下仍需两行、且两行装得下的长标题钉同一契约。
    const String long = 'Re：从零开始的异世界生活 第七话 暗中行动する者たち';
    // 手机宽度：用户实报的截图就是这个宽度下的单行截断。
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await _pump(
      tester,
      sessions: <StudySession>[
        _session('a', title: long, kind: kActivityMediaVideo),
      ],
      onDelete: (_) async {},
    );
    final RenderParagraph title = tester.renderObject<RenderParagraph>(
      find.text(long),
    );
    expect(title.didExceedMaxLines, isFalse, reason: '两行装得下这个长度的媒体名');
    expect(
      title.size.height,
      greaterThan(title.preferredLineHeight * 1.5),
      reason: '真的排到了第二行（单行 ellipsis 会停在一行高）',
    );
  });

  testWidgets('封面：有封面画 2:3 封面槽，无封面画域图标占位，两行左缘对齐', (WidgetTester tester) async {
    // 1×1 透明 PNG。
    final MemoryImage cover = MemoryImage(
      Uint8List.fromList(<int>[
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
        0x00,
        0x00,
        0x00,
        0x0D,
        0x49,
        0x48,
        0x44,
        0x52,
        0x00,
        0x00,
        0x00,
        0x01,
        0x00,
        0x00,
        0x00,
        0x01,
        0x08,
        0x06,
        0x00,
        0x00,
        0x00,
        0x1F,
        0x15,
        0xC4,
        0x89,
        0x00,
        0x00,
        0x00,
        0x0D,
        0x49,
        0x44,
        0x41,
        0x54,
        0x78,
        0x9C,
        0x63,
        0x00,
        0x01,
        0x00,
        0x00,
        0x05,
        0x00,
        0x01,
        0x0D,
        0x0A,
        0x2D,
        0xB4,
        0x00,
        0x00,
        0x00,
        0x00,
        0x49,
        0x45,
        0x4E,
        0x44,
        0xAE,
        0x42,
        0x60,
        0x82,
      ]),
    );
    await _pump(
      tester,
      sessions: <StudySession>[
        _session('a', title: 'WITH'),
        _session('b', title: 'WITHOUT', kind: kActivityMediaVideo),
      ],
      coverOf: (StudySession s) => s.title == 'WITH' ? cover : null,
      onDelete: (_) async {},
    );
    final Finder image = find.byWidgetPredicate(
      (Widget w) => w is Image && w.image == cover,
    );
    expect(image, findsOneWidget);
    expect(
      tester.getSize(image),
      const Size(kStatSessionCoverWidth, kStatSessionCoverWidth * 1.4),
    );
    expect(find.byIcon(Icons.menu_book), findsNothing, reason: '有封面不再画占位图标');
    expect(find.byIcon(Icons.movie), findsOneWidget, reason: '无封面画域图标占位');
    expect(
      tester.getTopLeft(find.text('WITH')).dx,
      tester.getTopLeft(find.text('WITHOUT')).dx,
      reason: '封面槽定宽，有无封面的行标题左缘对齐',
    );
  });

  testWidgets('不传 coverOf 时 leading 仍是小号域图标（不出空封面槽）', (
    WidgetTester tester,
  ) async {
    await _pump(
      tester,
      sessions: <StudySession>[_session('a', title: 'A')],
      onDelete: (_) async {},
    );
    expect(tester.getSize(find.byIcon(Icons.menu_book)), const Size(18, 18));
  });

  testWidgets('BUG-2417：带封面槽时长标题放宽一行、仍不截断', (WidgetTester tester) async {
    const String long = 'Re：从零开始的异世界生活 第三期 第七话 暗中行动する者たち';
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await _pump(
      tester,
      sessions: <StudySession>[
        _session('a', title: long, kind: kActivityMediaVideo),
      ],
      coverOf: (_) => null,
      onDelete: (_) async {},
    );
    final RenderParagraph title = tester.renderObject<RenderParagraph>(
      find.text(long),
    );
    expect(
      title.didExceedMaxLines,
      isFalse,
      reason: '封面槽挤窄了文本列，放宽后的行数仍装得下这个长度的媒体名',
    );
  });

  testWidgets('空列表显示空态', (WidgetTester tester) async {
    await _pump(
      tester,
      sessions: const <StudySession>[],
      onDelete: (_) async {},
    );
    expect(find.text(t.stat_sessions_empty), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline), findsNothing);
  });

  testWidgets('超过 limit 只显示前 N 行，「全部会话」进 sheet 列全量', (
    WidgetTester tester,
  ) async {
    await _pump(
      tester,
      sessions: <StudySession>[
        for (int i = 0; i < 5; i++) _session('s$i', title: 'S$i'),
      ],
      onDelete: (_) async {},
      limit: 2,
    );
    expect(find.text('S0'), findsOneWidget);
    expect(find.text('S1'), findsOneWidget);
    expect(find.text('S4'), findsNothing);
    final Finder showAll = find.text('${t.stat_sessions_show_all} (5)');
    expect(showAll, findsOneWidget);
    await tester.tap(showAll);
    await tester.pumpAndSettle();
    expect(find.text('S4'), findsOneWidget, reason: 'sheet 里是全量');
  });

  // PDF 图 3（2026-10-09）：手机宽下卡头「全部会话 (N)」+ 清除图标挤进一个 Wrap，
  // 各占一行、标题被顶到中间。现在卡头只有标题 + 清除图标同一行，「全部会话」
  // 在列表下方。
  testWidgets('手机宽：卡头标题与清除钮同一行，「全部会话」在列表下方', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pump(
      tester,
      sessions: <StudySession>[
        for (int i = 0; i < 12; i++) _session('s$i', title: 'S$i'),
      ],
      onDelete: (_) async {},
      limit: 3,
    );
    final Rect title = tester.getRect(find.text(t.stat_sessions_recent));
    final Rect clear = tester.getRect(
      find.byKey(const ValueKey<String>('stat-sessions-clear-all')),
    );
    expect(
      (clear.center.dy - title.center.dy).abs(),
      lessThan(clear.height / 2),
      reason: '清除钮与标题同一行',
    );
    expect(clear.right, greaterThan(360 - 80), reason: '清除钮贴卡片右缘，不在中间');
    final Rect showAll = tester.getRect(
      find.byKey(const ValueKey<String>('stat-sessions-show-all')),
    );
    expect(
      showAll.top,
      greaterThan(tester.getRect(find.text('S2')).bottom),
      reason: '「全部会话」在最后一行之下',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('垃圾桶 → 会话专用确认文案 → 删除回调 + 行移除；取消不动', (WidgetTester tester) async {
    final List<String> deleted = <String>[];
    await _pump(
      tester,
      sessions: <StudySession>[
        _session('a', title: 'A'),
        _session('b', title: 'B'),
      ],
      onDelete: (StudySession s) async => deleted.add(s.segmentUids.single),
    );
    // 取消。
    await tester.tap(find.byIcon(Icons.delete_outline).first);
    await tester.pumpAndSettle();
    // 确认框正文 = 「标题\n\n文案」一个 Text，按包含匹配。
    expect(find.textContaining(t.stat_session_delete_message), findsOneWidget);
    expect(
      find.textContaining(t.stat_delete_message),
      findsNothing,
      reason: '删单次会话不许套「删该项全部统计」的文案',
    );
    await tester.tap(find.text(t.dialog_cancel));
    await tester.pumpAndSettle();
    expect(deleted, isEmpty);
    expect(find.text('A'), findsOneWidget);
    // 确认。
    await tester.tap(find.byIcon(Icons.delete_outline).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dialog_delete));
    await tester.pumpAndSettle();
    expect(deleted, <String>['a']);
    expect(find.text('A'), findsNothing);
    expect(find.text('B'), findsOneWidget);
  });

  // ↓ 用户 2026-09-10：「里面的每个会话做成可编辑」+「再加个清除所有会话记录并且防呆」。

  testWidgets('整行点击弹的是会话编辑框（初值来自这一行）', (WidgetTester tester) async {
    await _pump(
      tester,
      sessions: <StudySession>[
        _session('a', title: 'A', chars: 1200),
        _session('b', title: 'B'),
      ],
      onDelete: (_) async {},
    );
    // 编辑入口是**整行**，不是 trailing 上的第二颗图标按钮：那 48dp 预算里塞两颗
    // 会把标题挤回单行省略（BUG-2417 的回归，见下面「长标题」那条守卫）。
    expect(
      find.byIcon(Icons.edit_outlined),
      findsNothing,
      reason: 'trailing 只放得下一颗按钮，编辑走整行 onTap',
    );
    await tester.tap(find.text('A'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('stat-session-edit-date')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('stat-session-edit-chars')),
      findsOneWidget,
    );
    expect(find.text('A'), findsWidgets, reason: '编辑的是这一行，标题进正文');
  });

  testWidgets('改完保存：onEdit 拿到只带真改过项的 edit，那一行当场显示新值', (
    WidgetTester tester,
  ) async {
    final List<StudySessionEdit> edits = <StudySessionEdit>[];
    await _pump(
      tester,
      sessions: <StudySession>[_session('a', title: 'A', chars: 1200)],
      onDelete: (_) async {},
      onEdit: (StudySession s, StudySessionEdit e) async => edits.add(e),
    );
    expect(
      find.textContaining(formatStatSessionMeta(_session('a', chars: 1200))),
      findsOneWidget,
    );

    await tester.tap(find.text('A'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('stat-session-edit-chars')),
      '900',
    );
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, t.dialog_save));
    await tester.pumpAndSettle();

    expect(edits, hasLength(1));
    expect(edits.single.chars, 900);
    expect(edits.single.date, isNull, reason: '没动日期就别传，避免一次无谓的平移写');
    expect(
      find.textContaining(formatStatSessionMeta(_session('a', chars: 900))),
      findsOneWidget,
      reason: '那一行当场换成重聚合结果',
    );
    expect(
      find.textContaining(formatStatSessionMeta(_session('a', chars: 1200))),
      findsNothing,
    );
  });

  testWidgets('全部会话在同一弹层连续编辑后，删除使用重聚合得到的段 uid', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    StudySession game(int chars) => StudySession(
      mediaKind: kActivityMediaGame,
      mediaKey: 'g',
      title: 'Game',
      format: '',
      deviceId: 'dev',
      startAt: 0,
      endAt: 60000,
      durationMs: 60000,
      chars: chars,
      pages: 0,
      segmentUids: <String>[if (chars > 0) 'persisted'],
      gameSessionId: 1,
    );
    List<StudySession> current = <StudySession>[
      game(0),
      for (int i = 1; i < 9; i++) _session('s$i', title: 'S$i'),
    ];
    final List<List<String>> seen = <List<String>>[];
    await _pump(
      tester,
      sessions: current,
      readSessions: () => current,
      onEdit: (StudySession s, StudySessionEdit e) async {
        seen.add(s.segmentUids);
        current = <StudySession>[game(e.chars!), ...current.skip(1)];
      },
      onDelete: (StudySession s) async {
        seen.add(s.segmentUids);
        current = current.skip(1).toList();
      },
    );
    final Finder all = find.byKey(
      const ValueKey<String>('stat-sessions-show-all'),
    );
    await tester.ensureVisible(all);
    await tester.pumpAndSettle();
    await tester.tap(all);
    await tester.pumpAndSettle();
    final Finder sheet = find.byType(BottomSheet);
    final Finder row = find.descendant(of: sheet, matching: find.text('Game'));
    for (final String chars in <String>['100', '200']) {
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey<String>('stat-session-edit-chars')),
        chars,
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, t.dialog_save));
      await tester.pumpAndSettle();
    }
    expect(current.first.chars, 200);
    await tester.tap(
      find
          .descendant(of: sheet, matching: find.byIcon(Icons.delete_outline))
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dialog_delete));
    await tester.pumpAndSettle();
    expect(seen, <List<String>>[
      <String>[],
      <String>['persisted'],
      <String>['persisted'],
    ]);
    expect(row, findsNothing);
    expect(
      find.descendant(
        of: sheet,
        matching: find.text(t.stat_sessions_count(n: 8)),
      ),
      findsOneWidget,
    );
  });

  testWidgets('清除全部会话：防呆确认后 onClearAll 拿到的是整批，不是截断后的 8 条', (
    WidgetTester tester,
  ) async {
    List<StudySession>? cleared;
    final List<StudySession> all = <StudySession>[
      for (int i = 0; i < 12; i++) _session('s$i', title: 'S$i'),
    ];
    await _pump(
      tester,
      sessions: all,
      onDelete: (_) async {},
      onClearAll: (List<StudySession> batch) async => cleared = batch,
    );
    expect(find.text('S8'), findsNothing, reason: '屏幕上只有前 8 条');

    await tester.tap(
      find.byKey(const ValueKey<String>('stat-sessions-clear-all')),
    );
    await tester.pumpAndSettle();
    final Finder confirm = find.widgetWithText(
      FilledButton,
      t.stat_clear_all_confirm,
    );
    expect(
      tester.widget<FilledButton>(glassUnwrap<FilledButton>(confirm)).onPressed,
      isNull,
      reason: '防呆：没勾确认项之前不许清',
    );
    expect(cleared, isNull);

    await tester.tap(
      find.byKey(const ValueKey<String>('stat-clear-sessions-ack')),
    );
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    expect(cleared, isNotNull);
    expect(
      cleared,
      hasLength(12),
      reason: '清的是这一页拿到的整批（域 tab = 本域全部），不是屏幕上那 8 条',
    );
  });

  testWidgets('取消防呆框 → 一条都不清', (WidgetTester tester) async {
    List<StudySession>? cleared;
    await _pump(
      tester,
      sessions: <StudySession>[_session('a', title: 'A')],
      onDelete: (_) async {},
      onClearAll: (List<StudySession> batch) async => cleared = batch,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('stat-sessions-clear-all')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dialog_cancel));
    await tester.pumpAndSettle();
    expect(cleared, isNull);
    expect(find.text('A'), findsOneWidget);
  });

  testWidgets('空列表：不显示「清除全部会话」按钮（没有东西可清）', (WidgetTester tester) async {
    await _pump(
      tester,
      sessions: const <StudySession>[],
      onDelete: (_) async {},
    );
    expect(
      find.byKey(const ValueKey<String>('stat-sessions-clear-all')),
      findsNothing,
    );
    expect(find.byIcon(Icons.delete_outline), findsNothing);
  });

  testWidgets('BUG-2741：「全部会话」sheet 会话多时截到屏高上限并在内部滚动', (
    WidgetTester tester,
  ) async {
    // iPhone 15 逻辑尺寸；dpr 1 让 physicalSize 即逻辑像素。
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pump(
      tester,
      sessions: <StudySession>[
        for (int i = 0; i < 40; i++) _session('s$i', title: 'S$i'),
      ],
      onDelete: (_) async {},
      limit: 2,
    );
    await tester.tap(find.text('${t.stat_sessions_show_all} (40)'));
    await tester.pumpAndSettle();
    final Finder sheet = find.byType(BottomSheet);
    expect(
      tester.getSize(sheet).height,
      // 内容截到上限；BottomSheet 另含 48dp 拖动条。
      lessThanOrEqualTo(
        852 * kStatSheetMaxHeightFactor + kMinInteractiveDimension + 0.5,
      ),
    );
    await tester.scrollUntilVisible(
      find.text('S39'),
      200,
      scrollable: find
          .descendant(of: sheet, matching: find.byType(Scrollable))
          .first,
    );
    expect(find.text('S39'), findsOneWidget);
  });

  // 反馈 bXmmmN1vLZ（Android，约 600 条会话）：「全部会话」里点开一条记录，编辑弹窗
  // 一打开就卡。sheet 曾经是 SingleChildScrollView + Column，600 行（带封面槽）全量
  // 建出来；编辑框日期栏 autofocus 拉起软键盘，键盘动画每帧改 MediaQuery.viewInsets，
  // 底部 sheet 路由的 buildPage 依赖整份 MediaQuery，于是 sheet builder 每帧重跑、
  // 600 行每帧整批重建。sheet 改成懒加载列表后，任何一次重建只碰视口里那几行。
  testWidgets('反馈 bXmmmN1vLZ：600 条会话的 sheet 懒加载，开编辑框 + 键盘弹出不整批重建', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    int titleCalls = 0;
    await _pump(
      tester,
      sessions: <StudySession>[
        for (int i = 0; i < 600; i++) _session('s$i', title: 'S$i'),
      ],
      onDelete: (_) async {},
      titleOf: (StudySession s) {
        titleCalls++;
        return s.title;
      },
      limit: 2,
    );
    titleCalls = 0;
    await tester.tap(find.text('${t.stat_sessions_show_all} (600)'));
    await tester.pumpAndSettle();
    expect(
      titleCalls,
      lessThan(100),
      reason: '打开 sheet 只建视口内（含缓存区）的行，不建全部 600 行',
    );

    final Finder sheet = find.byType(BottomSheet);
    titleCalls = 0;
    await tester.tap(find.descendant(of: sheet, matching: find.text('S0')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('stat-session-edit-date')),
      findsOneWidget,
    );
    // 模拟软键盘逐帧升起（Android 上 viewInsets 每帧一变）。
    for (final double inset in <double>[60, 120, 180, 240, 300]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(
      titleCalls,
      lessThan(150),
      reason: '开编辑框 + 键盘 5 帧动画：每帧只重建视口内的行（未修前每帧 600 行）',
    );
    // 懒加载不丢功能：最后一条照样滚得到。
    tester.view.resetViewInsets();
    await tester.tap(find.text(t.dialog_cancel));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('S599'),
      2000,
      scrollable: find
          .descendant(of: sheet, matching: find.byType(Scrollable))
          .first,
    );
    expect(find.text('S599'), findsOneWidget);
  });
}
