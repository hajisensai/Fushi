import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/ai_agent_page.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:material_ui/material_ui.dart';

/// AI 助手的回复按 Markdown 渲染：`**粗体**` 不再原样露出星号，列表 / 引用照常排；
/// 选区可以跨段（反馈 SCtEJeqCfO）。
void main() {
  Future<void> pump(WidgetTester tester, String text) async {
    await tester.pumpWidget(
      MaterialApp(
        // 与生产根同构：选区工具栏靠根上的桥拿到旧 SDK 的本地化。
        builder: (BuildContext context, Widget? child) =>
            LegacyDesignCompatibility(child: child!),
        home: Scaffold(
          body: SingleChildScrollView(
            child: AiAgentMarkdown(text: text, color: Colors.black),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  List<InlineSpan> spansOf(WidgetTester tester) => <InlineSpan>[
    for (final RichText w in tester.widgetList<RichText>(
      find.descendant(
        of: find.byType(AiAgentMarkdown),
        matching: find.byType(RichText),
      ),
    ))
      w.text,
  ];

  Finder block(String text) => find.textContaining(text, findRichText: true);

  /// 当前选区「复制」出来的文字。
  Future<String?> copySelection(WidgetTester tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final SelectableRegionState region = tester.state<SelectableRegionState>(
      find.byType(SelectableRegion),
    );
    region.contextMenuButtonItems
        .firstWhere(
          (ContextMenuButtonItem i) => i.type == ContextMenuButtonType.copy,
        )
        .onPressed!();
    await tester.pumpAndSettle();
    return copied;
  }

  testWidgets('粗体、列表、引用按 Markdown 排，不露出标记', (WidgetTester tester) async {
    await pump(
      tester,
      '**中文大意**：米利根话音刚落。\n\n'
      '> ミリガンが告げると同時に\n\n'
      '- **告げると同時に**：刚一……就……\n'
      '- 目を瞠る',
    );

    final String text = spansOf(
      tester,
    ).map((InlineSpan s) => s.toPlainText()).join('\n');
    expect(text, contains('中文大意'));
    expect(text, contains('ミリガンが告げると同時に'));
    expect(text, contains('目を瞠る'));
    expect(text, isNot(contains('**')));
    expect(text, isNot(contains('> ')));

    final List<TextSpan> bold = <TextSpan>[];
    for (final InlineSpan root in spansOf(tester)) {
      root.visitChildren((InlineSpan span) {
        if (span is TextSpan &&
            span.text == '中文大意' &&
            span.style?.fontWeight == FontWeight.w700) {
          bold.add(span);
        }
        return true;
      });
    }
    expect(bold, isNotEmpty, reason: '「中文大意」要渲染成粗体');
  });

  testWidgets('拖选能跨过标题、段落与列表，复制出来保留分行', (WidgetTester tester) async {
    await pump(tester, '# 标题\n\n第一段文字\n\n- 甲项\n- 乙项\n\n最后一段');
    final Rect first = tester.getRect(block('标题').first);
    final Rect last = tester.getRect(block('乙项').first);
    final TestGesture drag = await tester.startGesture(
      first.centerLeft + const Offset(1, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await drag.moveTo(last.centerRight - const Offset(1, 0));
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();

    expect(await copySelection(tester), '标题\n第一段文字\n• 甲项\n• 乙项');
  });

  testWidgets('全选包含代码块与表格', (WidgetTester tester) async {
    await pump(
      tester,
      '说明\n\n```\ncode line\n```\n\n| 词 | 义 |\n|---|---|\n| 猫 | cat |\n\n结尾',
    );
    tester
        .state<SelectableRegionState>(find.byType(SelectableRegion))
        .selectAll(SelectionChangedCause.toolbar);
    await tester.pumpAndSettle();

    final String copied = (await copySelection(tester))!;
    expect(copied, startsWith('说明\n'));
    expect(copied, contains('code line'));
    expect(copied, contains('词 义\n猫 cat\n'));
    expect(copied, endsWith('结尾'));
  });

  // 同一行里两块不等高：符号只有一行、正文折成好几行，或表格一行里各格行数不同。
  final String long = 'あ' * 90;
  for (final (String name, String markdown, String copied)
      in <(String, String, String)>[
        ('无序列表', '- $long\n- 乙项', '• $long\n• 乙项'),
        ('有序列表', '1. $long\n2. 乙项', '1. $long\n2. 乙项'),
        ('嵌套列表', '- $long\n  - $long\n- 乙项', '• $long\n• $long\n• 乙项'),
        (
          '表格右格高',
          '| 词 | 义 |\n|---|---|\n| 猫 | $long |\n| 犬 | dog |',
          '词 义\n猫 $long\n犬 dog',
        ),
        (
          '表格左格高',
          '| 词 | 义 |\n|---|---|\n| $long | cat |\n| 犬 | dog |',
          '词 义\n$long cat\n犬 dog',
        ),
      ]) {
    testWidgets('窄屏折行后复制，同一行不拆开：$name', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(tester, markdown);
      final Finder tall = block(long).first;
      expect(
        tester.getSize(tall).height,
        greaterThan(
          tester
                  .getSize(block(name.startsWith('表格') ? '犬' : '乙项').first)
                  .height *
              2.5,
        ),
        reason: '要折到 3 行以上才测得到',
      );
      tester
          .state<SelectableRegionState>(find.byType(SelectableRegion))
          .selectAll(SelectionChangedCause.toolbar);
      await tester.pumpAndSettle();
      expect(await copySelection(tester), copied);
    });
  }

  testWidgets('长按选词不崩', (WidgetTester tester) async {
    await pump(tester, '一段可以选中的回复');
    await tester.longPress(block('一段可以选中的回复').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
