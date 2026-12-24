import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_scroll.dart';
import 'package:fushi/src/utils/components/fushi_latest_list.dart';
import 'package:material_ui/material_ui.dart';

/// 「最新的在最下面」的列表：打开停在最新、停在最新时跟随、翻上去时画面不动。
void main() {
  late FushiLatestListController controller;
  late List<(String, double)> items;
  late StateSetter rebuild;
  bool follow = true;

  Future<void> pumpList(
    WidgetTester tester,
    List<(String, double)> initial, {
    bool following = true,
  }) async {
    items = initial;
    follow = following;
    controller = FushiLatestListController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              rebuild = setState;
              return FushiLatestList(
                controller: controller,
                follow: follow,
                padding: const EdgeInsets.all(8),
                itemCount: items.length,
                idAt: (int i) => items[i].$1,
                itemBuilder: (BuildContext _, int i) =>
                    SizedBox(height: items[i].$2, child: Text(items[i].$1)),
              );
            },
          ),
        ),
      ),
    );
  }

  /// 只推一帧：位置要在同一帧里就对，不许先跳开、下一帧再跳回来。
  Future<void> change(WidgetTester tester, VoidCallback edit) async {
    rebuild(edit);
    await tester.pump();
  }

  double topOf(WidgetTester tester, String id) =>
      tester.getTopLeft(find.text(id)).dy;

  List<(String, double)> messages(int n) => <(String, double)>[
    for (int i = 0; i < n; i++) ('m$i', i % 7 == 0 ? 900 : 40),
  ];

  testWidgets('高矮悬殊的条目，首帧就停在最新一条', (WidgetTester tester) async {
    await pumpList(tester, messages(40));
    expect(tester.getBottomLeft(find.text('m39')).dy, lessThanOrEqualTo(600));
    expect(controller.offset, 0);
  });

  testWidgets('不满一屏时顶端对齐', (WidgetTester tester) async {
    await pumpList(tester, <(String, double)>[('a', 40), ('b', 40)]);
    expect(topOf(tester, 'a'), 8);
    expect(topOf(tester, 'b'), 48);
  });

  testWidgets('停在最新时，新来的一条露在底部', (WidgetTester tester) async {
    await pumpList(tester, messages(40));
    await change(
      tester,
      () => items = <(String, double)>[...items, ('new', 60)],
    );
    expect(tester.getBottomLeft(find.text('new')).dy, 592);
    // 离底差一点也算停在最新：贴回底部。
    controller.jumpTo(20);
    await tester.pump();
    await change(
      tester,
      () => items = <(String, double)>[...items, ('n2', 60)],
    );
    expect(controller.offset, 0);
  });

  testWidgets('翻上去之后，新消息、最新一条变长、旧条目变高都不推走画面', (WidgetTester tester) async {
    await pumpList(tester, <(String, double)>[
      for (int i = 0; i < 60; i++) ('m$i', 40.0 + i % 3 * 10),
    ]);
    controller.jumpTo(700);
    await tester.pump();
    final double y = topOf(tester, 'm44');
    expect(y, inInclusiveRange(0, 560));

    await change(
      tester,
      () => items = <(String, double)>[...items, ('new', 120)],
    );
    expect(topOf(tester, 'm44'), moreOrLessEquals(y, epsilon: 0.2));

    await change(
      tester,
      () => items = <(String, double)>[
        ...items.take(items.length - 1),
        ('new', 420),
      ],
    );
    expect(topOf(tester, 'm44'), moreOrLessEquals(y, epsilon: 0.2));

    // 一次来的内容比「画面 + 预建区」还高。
    await change(
      tester,
      () => items = <(String, double)>[...items, ('tall', 4000), ('last', 40)],
    );
    expect(topOf(tester, 'm44'), moreOrLessEquals(y, epsilon: 0.2));

    // 用户自己滚照常滚。
    controller.jumpTo(controller.offset + 30);
    await tester.pump();
    expect(topOf(tester, 'm44'), moreOrLessEquals(y + 30, epsilon: 0.2));
  });

  testWidgets('一条长消息占满画面时，它往下长也不推走正在看的那段', (WidgetTester tester) async {
    await pumpList(tester, <(String, double)>[('q', 40), ('answer', 3000)]);
    controller.jumpTo(1000);
    await tester.pump();
    final double y = topOf(tester, 'answer');
    await change(
      tester,
      () => items = <(String, double)>[('q', 40), ('answer', 3300)],
    );
    expect(topOf(tester, 'answer'), moreOrLessEquals(y, epsilon: 0.2));
  });

  testWidgets('不跟随（follow = false）时停在底部也不动', (WidgetTester tester) async {
    await pumpList(tester, <(String, double)>[
      for (int i = 0; i < 30; i++) ('m$i', 40),
    ], following: false);
    final double y = topOf(tester, 'm25');
    await change(
      tester,
      () => items = <(String, double)>[...items, ('new', 90)],
    );
    expect(topOf(tester, 'm25'), moreOrLessEquals(y, epsilon: 0.2));
  });

  testWidgets('整份内容换掉时从最新一条看起；showLatest 回到最新', (WidgetTester tester) async {
    await pumpList(tester, messages(40));
    controller.jumpTo(1500);
    await tester.pump();
    await change(
      tester,
      () => items = <(String, double)>[
        for (int i = 0; i < 30; i++) ('other$i', 50),
      ],
    );
    expect(controller.offset, 0);

    controller.jumpTo(500);
    await tester.pump();
    expect(controller.atLatest, isFalse);
    controller.showLatest(tester.element(find.byType(FushiLatestList)));
    await tester.pumpAndSettle();
    expect(controller.offset, 0);
  });

  testWidgets('键盘 / 手柄翻屏在倒序列表上按屏幕方向走', (WidgetTester tester) async {
    await pumpList(tester, <(String, double)>[
      for (int i = 0; i < 60; i++) ('m$i', 50),
    ]);
    final ScrollPosition position = controller.position;
    // 停在底部：往下滚不动，往上翻得动。
    expect(
      FushiFocusScroll.canScrollToward(position, towardEnd: true),
      isFalse,
    );
    expect(
      FushiFocusScroll.canScrollToward(position, towardEnd: false),
      isTrue,
    );
    expect(
      FushiFocusScroll.scrollPositionByViewportFraction(position, 0.8),
      isFalse,
    );
    expect(
      FushiFocusScroll.scrollPositionByViewportFraction(position, -0.8),
      isTrue,
    );
    await tester.pumpAndSettle();
    expect(position.pixels, moreOrLessEquals(480, epsilon: 1));
    FushiFocusScroll.scrollPositionToEdge(position, toEnd: false);
    await tester.pumpAndSettle();
    expect(find.text('m0'), findsOneWidget);
    FushiFocusScroll.scrollPositionToEdge(position, toEnd: true);
    await tester.pumpAndSettle();
    expect(position.pixels, 0);
  });

  test('不许再写「跳到估算的末尾」', () {
    // 懒列表的 maxScrollExtent 是估算值，一次 jumpTo 到不了真正的末尾（BUG-6486）。
    // 要停在最新一条用 FushiLatestList。
    final RegExp jump = RegExp(r'jumpTo\(\s*[\w.!?]*maxScrollExtent\s*,?\s*\)');
    const Set<String> allowed = <String>{
      // 用户点「到底部」：逐帧重看、直到高度收敛。
      'lib/src/media/manga/reader/manga_chapter_drawer.dart',
    };
    final List<String> hits = <String>[
      for (final FileSystemEntity file in Directory(
        'lib',
      ).listSync(recursive: true))
        if (file is File && file.path.endsWith('.dart'))
          if (jump.hasMatch(file.readAsStringSync()))
            file.path.replaceAll(r'\', '/'),
    ];
    expect(hits.toSet().difference(allowed), isEmpty);
    expect(hits, containsAll(allowed), reason: '名单里的文件已不需要豁免，删掉它');
  });
}
