import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    show RotatedBox, SizedBox, Padding, EdgeInsets, RenderBox;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart'
    show calcPopupPosition, choosePopupAnchorRect;
import 'package:fushi/src/media/manga/reader/page/manga_selection_dispatch.dart';
import 'package:fushi/src/reader/reader_selection_data.dart';
import 'package:fushi/src/media/manga/reader/manga_resource_url.dart';

void main() {
  testWidgets('整幅旋转后选区与字形按视口定位，奇数圈交换弹窗避让方向', (WidgetTester tester) async {
    const Rect source = Rect.fromLTWH(30, 40, 12, 16);
    const List<Rect> expected = [
      Rect.fromLTWH(30, 90, 12, 16),
      Rect.fromLTWH(744, 80, 16, 12),
      Rect.fromLTWH(758, 544, 12, 16),
      Rect.fromLTWH(40, 558, 16, 12),
    ];
    for (int turns = 0; turns < 4; turns++) {
      await tester.pumpWidget(
        Padding(
          padding: const EdgeInsets.only(top: 50),
          child: RotatedBox(
            quarterTurns: turns,
            child: const SizedBox.expand(),
          ),
        ),
      );
      final RenderBox box = tester.renderObject(find.byType(SizedBox));
      expect(
        box.size,
        turns.isOdd ? const Size(550, 800) : const Size(800, 550),
      );
      final MangaViewportTransform transform = MangaViewportTransform(box);
      expect(transform.project(source), rectMoreOrLessEquals(expected[turns]));
      expect(
        box.globalToLocal(expected[turns].center),
        offsetMoreOrLessEquals(source.center),
      );
      final Map<String, double> coords = {
        'x': 30,
        'y': 40,
        'width': 12,
        'height': 16,
      };
      await dispatchMangaSelection(
        ReaderSelectionData.fromJson(<String, dynamic>{
          'text': '世界',
          'verticalWriting': true,
          'rect': coords,
          'glyphRect': coords,
        }),
        fallbackScreen: box.size,
        transform: transform,
        selectPageForMining: (int? page) async {},
        setSentence: (String s) {},
        chooseAnchor: (Rect group, Rect? glyph, bool vertical) {
          expect(group, rectMoreOrLessEquals(expected[turns]));
          expect(glyph, group);
          expect(vertical, turns.isEven);
          return group;
        },
        search: (String term, Rect rect, bool vertical) async {
          expect(rect, rectMoreOrLessEquals(expected[turns]));
          expect(vertical, turns.isEven);
        },
      );
    }
  });

  group('dispatchMangaSelection', () {
    test('设置框内句子并用扫描词 + 其矩形发起查词', () async {
      String? capturedSentence;
      String? capturedTerm;
      Rect? capturedRect;
      bool? capturedVerticalWriting;
      int? capturedPage;

      final ReaderSelectionData data = ReaderSelectionData.fromJson(
        <String, dynamic>{
          'text': '世界',
          'sentence': 'この世界は美しい。',
          'verticalWriting': true,
          'mangaPageIndex': 2,
          'rect': <String, dynamic>{
            'x': 30.0,
            'y': 40.0,
            'width': 12.0,
            'height': 16.0,
          },
        },
      );

      await dispatchMangaSelection(
        data,
        fallbackScreen: const Size(800, 600),
        selectPageForMining: (int? page) async => capturedPage = page,
        setSentence: (String s) => capturedSentence = s,
        search: (String term, Rect rect, bool verticalWriting) async {
          capturedTerm = term;
          capturedRect = rect;
          capturedVerticalWriting = verticalWriting;
        },
      );

      expect(capturedSentence, 'この世界は美しい。');
      expect(capturedTerm, '世界');
      expect(capturedRect, const Rect.fromLTWH(30.0, 40.0, 12.0, 16.0));
      expect(capturedVerticalWriting, isTrue);
      expect(capturedPage, 2);
    });

    test('空 text payload 是 no-op（不设句、不查词）', () async {
      bool searched = false;
      bool sentenceSet = false;
      bool pageSelected = false;

      final ReaderSelectionData data = ReaderSelectionData.fromJson(
        <String, dynamic>{'text': '', 'sentence': ''},
      );

      await dispatchMangaSelection(
        data,
        fallbackScreen: const Size(400, 400),
        selectPageForMining: (_) async => pageSelected = true,
        setSentence: (_) => sentenceSet = true,
        search: (_, __, ___) async => searched = true,
      );

      expect(sentenceSet, isFalse);
      expect(searched, isFalse);
      expect(pageSelected, isFalse);
    });

    test('BUG-2555：查词不等制卡页物化，两者并行、返回前都落地', () async {
      final Completer<void> mining = Completer<void>();
      bool miningStarted = false;
      bool searchedWhileMiningPending = false;
      bool miningAwaited = false;
      final ReaderSelectionData data = ReaderSelectionData.fromJson(
        <String, dynamic>{
          'text': '世界',
          'sentence': 'この世界は美しい。',
          'mangaPageIndex': 7,
        },
      );

      final Future<void> dispatch = dispatchMangaSelection(
        data,
        fallbackScreen: const Size(800, 600),
        selectPageForMining: (int? page) {
          miningStarted = true;
          return mining.future;
        },
        setSentence: (_) {},
        search: (_, __, ___) async {
          // 在线章节这里对应 session.localFile + exists()，此前查词被它串在后面。
          searchedWhileMiningPending = miningStarted && !mining.isCompleted;
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(searchedWhileMiningPending, isTrue, reason: '查词必须在制卡页物化完成前就发起');

      unawaited(dispatch.then((_) => miningAwaited = true));
      await Future<void>.delayed(Duration.zero);
      expect(miningAwaited, isFalse, reason: '返回前仍要等物化收尾（语义不变）');
      mining.complete();
      await dispatch;
      expect(miningAwaited, isTrue);
    });

    test('手柄查词右端上限：查询词截到 maxQueryGraphemes 个字素，句子不变', () async {
      final List<String> terms = <String>[];
      String? sentence;
      final ReaderSelectionData data = ReaderSelectionData.fromJson(
        <String, dynamic>{'text': '大丈夫だよな', 'sentence': '大丈夫だよな？'},
      );
      for (final int? cap in <int?>[null, 3, 1, 99]) {
        await dispatchMangaSelection(
          data,
          fallbackScreen: const Size(800, 600),
          maxQueryGraphemes: cap,
          selectPageForMining: (_) async {},
          setSentence: (String s) => sentence = s,
          search: (String term, _, __) async => terms.add(term),
        );
      }
      expect(terms, <String>['大丈夫だよな', '大丈夫', '大', '大丈夫だよな']);
      expect(sentence, '大丈夫だよな？');
    });

    test('无 rect payload 锚到屏幕中心 1x1（块级兜底）', () async {
      Rect? capturedRect;
      final ReaderSelectionData data = ReaderSelectionData.fromJson(
        <String, dynamic>{'text': '词', 'sentence': '词のある句。'},
      );
      await dispatchMangaSelection(
        data,
        fallbackScreen: const Size(800, 600),
        selectPageForMining: (_) async {},
        setSentence: (_) {},
        search: (_, Rect rect, __) async => capturedRect = rect,
      );
      expect(capturedRect, isNotNull);
      expect(capturedRect!.center, const Offset(400, 300));
      expect(capturedRect!.width, 1);
      expect(capturedRect!.height, 1);
    });

    test('双页 spread 精确解析命中页图片，不取 spread 首页', () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'fushi-mining-page-',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final File spreadFirst = File('${root.path}/right.jpg')
        ..writeAsBytesSync(<int>[1]);
      File('${root.path}/left.jpg').writeAsBytesSync(<int>[2]);
      const MokuroPayload payload = MokuroPayload(
        images: <MokuroImage>[
          MokuroImage(
            url: 'right.jpg',
            size: MokuroSize(100, 200),
            blocks: <MokuroBlock>[],
          ),
          MokuroImage(
            url: 'left.jpg',
            size: MokuroSize(100, 200),
            blocks: <MokuroBlock>[],
          ),
        ],
      );

      final String? resolved = resolveMangaPageImage(payload, root.path, 1);

      expect(resolved, isNotNull);
      expect(File(resolved!).readAsBytesSync(), <int>[2]);
      expect(
        File(resolved).readAsBytesSync(),
        isNot(spreadFirst.readAsBytesSync()),
      );
      expect(resolveMangaPageImage(payload, root.path, 2), isNull);
    });
  });

  // BUG-3604（反馈 9VPd0p5d0V，Android 363x792）：漫画把弹窗锚到整句 OCR 分组的并集。
  // 资料表 / 大段旁白被并成一句、再放大后，并集上下都超出屏幕——按它避让只剩负空间，
  // 弹窗被压成 0 高挤到屏顶，只露出拖拽把手。
  group('BUG-3604：整句并集放不下弹窗时退回贴被点字形', () {
    const Size screen = Size(363, 792);
    const double maxWidth = 480;
    const double maxHeight = 480;
    // 放大后的资料表：并集从屏幕上方一直延伸到屏幕下方。
    const Map<String, dynamic> zoomedGroup = <String, dynamic>{
      'x': 0.0,
      'y': -320.0,
      'width': 363.0,
      'height': 1500.0,
    };
    // 被点的「独占欲」首字。
    const Map<String, dynamic> glyph = <String, dynamic>{
      'x': 300.0,
      'y': 396.0,
      'width': 15.0,
      'height': 16.0,
    };

    Rect place(Rect anchor, bool vertical) => calcPopupPosition(
      selectionRect: anchor,
      screen: screen,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      verticalWriting: vertical,
    );

    Future<Rect> dispatch(
      Map<String, dynamic> payload, {
      bool withChooser = true,
    }) async {
      Rect? captured;
      await dispatchMangaSelection(
        ReaderSelectionData.fromJson(payload),
        fallbackScreen: screen,
        selectPageForMining: (_) async {},
        setSentence: (_) {},
        search: (_, Rect rect, __) async => captured = rect,
        chooseAnchor: withChooser
            ? (Rect groupRect, Rect? glyphRect, bool vertical) =>
                  choosePopupAnchorRect(
                    preferred: groupRect,
                    fallback: glyphRect,
                    screen: screen,
                    bottomDocked: false,
                    maxWidth: maxWidth,
                    maxHeight: maxHeight,
                    verticalWriting: vertical,
                  )
            : null,
      );
      return captured!;
    }

    void expectUsableOnScreen(Rect popup) {
      expect(popup.left, greaterThanOrEqualTo(0));
      expect(popup.top, greaterThanOrEqualTo(0));
      expect(popup.right, lessThanOrEqualTo(screen.width));
      expect(popup.bottom, lessThanOrEqualTo(screen.height));
      expect(popup.height, greaterThanOrEqualTo(120));
      expect(popup.width, greaterThanOrEqualTo(200));
    }

    test('复现：只按并集避让时弹窗被压成 0 高（用户看到的「跑到屏幕外」）', () async {
      final Rect anchor = await dispatch(<String, dynamic>{
        'text': '独占欲',
        'sentence': '高め、無自覚 独占欲',
        'rect': zoomedGroup,
        'glyphRect': glyph,
      }, withChooser: false);
      expect(place(anchor, false).height, lessThan(1));
    });

    test('横排：并集四周放不下 → 锚到被点字形，弹窗完整可用且不盖字', () async {
      final Rect anchor = await dispatch(<String, dynamic>{
        'text': '独占欲',
        'sentence': '高め、無自覚 独占欲',
        'rect': zoomedGroup,
        'glyphRect': glyph,
      });
      expect(anchor, const Rect.fromLTWH(300, 396, 15, 16));
      final Rect popup = place(anchor, false);
      expectUsableOnScreen(popup);
      expect(popup.overlaps(anchor), isFalse);
    });

    test('竖排：并集左右都没有空间时同样退回字形', () async {
      final Rect anchor = await dispatch(<String, dynamic>{
        'text': '独占欲',
        'sentence': '独占欲',
        'verticalWriting': true,
        'rect': <String, dynamic>{
          'x': -200.0,
          'y': -100.0,
          'width': 800.0,
          'height': 1000.0,
        },
        'glyphRect': glyph,
      });
      expect(anchor, const Rect.fromLTWH(300, 396, 15, 16));
      expectUsableOnScreen(place(anchor, true));
    });

    test('并集旁放得下时仍按并集避让（既有气泡避让行为不变）', () async {
      // 普通对白气泡：并集在屏幕下半，上方空间足够整高弹窗。
      final Rect anchor = await dispatch(<String, dynamic>{
        'text': '世界',
        'sentence': 'この世界は美しい。',
        'rect': <String, dynamic>{
          'x': 40.0,
          'y': 520.0,
          'width': 200.0,
          'height': 120.0,
        },
        'glyphRect': <String, dynamic>{
          'x': 60.0,
          'y': 540.0,
          'width': 14.0,
          'height': 14.0,
        },
      });
      expect(anchor, const Rect.fromLTWH(40, 520, 200, 120));
    });

    test('payload 不带 glyphRect（EPUB / 旧 payload）时原样用 rect', () async {
      final Rect anchor = await dispatch(<String, dynamic>{
        'text': '独占欲',
        'sentence': '独占欲',
        'rect': zoomedGroup,
      });
      expect(anchor, const Rect.fromLTWH(0, -320, 363, 1500));
    });
  });

  // 收敛不变式守卫（ERRATA H2/C1）：选区 handler / pointerup 监听全工程唯一，
  // 防串框契约——漫画页与 EPUB 阅读器各自恰好一个 onTextSelected 注册点。
  group('选词路径收敛不变式（ERRATA H2/C1）', () {
    test('漫画页恰好注册一个 onTextSelected JS handler', () {
      // 页内 JS 消息归 MangaWebViewBridge（L4 第三轮）；页面库与它合起来恰好一处。
      final String src = <String>[
        'lib/src/media/manga/reader/manga_fushi_page.dart',
        'lib/src/media/manga/reader/page/manga_webview_bridge.dart',
      ].map((String path) => File(path).readAsStringSync()).join('\n');
      final int handlerCount = "handlerName: 'onTextSelected'"
          .allMatches(src)
          .length;
      expect(
        handlerCount,
        1,
        reason:
            '漫画页是其 onTextSelected handler 的唯一所有者；'
            '恰好一处注册（多注册会把同一 payload 双发查词）',
      );
    });

    test('漫画页绝不再挂第二个 pointerup JS 监听', () {
      final String src = <String>[
        'lib/src/media/manga/reader/manga_fushi_page.dart',
        'lib/src/media/manga/reader/page/manga_webview_bridge.dart',
      ].map((String path) => File(path).readAsStringSync()).join('\n');
      // 全工程唯一的 pointerup 选词监听内嵌在 manga_overlay_html（mangaWindowDocument）。
      expect(src.contains("addEventListener('pointerup'"), isFalse);
      expect(src.contains('addEventListener("pointerup"'), isFalse);
    });

    test('漫画页按本次 OCR 命中的书写方向驱动根弹窗布局', () {
      final String page = File(
        'lib/src/media/manga/reader/manga_fushi_page.dart',
      ).readAsStringSync();
      expect(
        page.contains(
          'bool get popupVerticalWriting => _lookup.popupVerticalWriting;',
        ),
        isTrue,
      );
      final String src = File(
        'lib/src/media/manga/reader/page/manga_lookup_mining_controller.dart',
      ).readAsStringSync();
      expect(
        src.contains('bool get popupVerticalWriting => _popupVerticalWriting;'),
        isTrue,
      );
      expect(
        src.contains('_popupVerticalWriting = verticalWriting;'),
        isTrue,
        reason: '同页竖排与横排混排时，不能沿用页面级固定方向',
      );
    });

    test('制卡只在旧 payload 回退当前 spread，新 payload 使用精确命中页', () {
      final String src = File(
        'lib/src/media/manga/reader/page/manga_lookup_mining_controller.dart',
      ).readAsStringSync();
      expect(src.contains('selectPageForMining: _selectPageForMining'), isTrue);
      expect(
        src,
        matches(
          RegExp(
            r'if \(miningPageIndex != null\) \{\s*pageImage = await _miningPageImagePath;\s*\} else \{\s*pageImage = _host.lookupHostCurrentPageImagePath;',
          ),
        ),
      );
    });

    test('唯一 pointerup 监听只在 manga_overlay_html，且选词调用显式传 maxLength', () {
      final File overlay = File('lib/src/media/manga/manga_overlay_html.dart');
      expect(overlay.existsSync(), isTrue);
      final String src = overlay.readAsStringSync();
      final int pointerupCount =
          'addEventListener("pointerup"'.allMatches(src).length +
          "addEventListener('pointerup'".allMatches(src).length;
      expect(
        pointerupCount,
        1,
        reason: 'manga_overlay_html.dart 必须持有唯一的 pointerup 监听',
      );
      // 这条守卫防的是「选词调用漏传 maxLength → 扫描循环 gate `< undefined`
      // 恒假 → text 恒空 → onTextSelected 永不触发」。
      //
      // PR#474 把 OCR 命中层从「按坐标猜节点」的 `selectText(x, y, 40, false)`
      // 换成字级路径：命中层自己定位到字符节点，再直接调
      // `selectFromPosition(node, offset, maxLength, x, y)`
      // （`reader_selection_scripts.dart:1036`）。选词入口换了函数，但
      // **maxLength 仍是必传参数、漏传仍然会哑火**，危险一点没变，所以这里换靶
      // 不放宽：仍然要求全文件恰好一处选词调用，且 maxLength 显式写成 40。
      // 末参 fromHover 随 payload 回传：宿主只对点击（不是 Shift 悬停）自动做
      // AI 挑词条，漏传就把悬停当点击、每次悬停都发请求。
      final RegExp selectRe = RegExp(
        r'selection\.selectFromPosition\(\s*node\s*,\s*0\s*,\s*40\s*,\s*x\s*,\s*y\s*,\s*fromHover\s*\)',
      );
      expect(
        selectRe.allMatches(src).length,
        1,
        reason: '选词必须是唯一调用点，且显式传 maxLength=40',
      );
      expect(
        src.contains('fushiSelection.selectText('),
        isFalse,
        reason: '旧的按坐标猜节点入口已下线，不得复活成第二条选词路径',
      );
    });
  });
}
