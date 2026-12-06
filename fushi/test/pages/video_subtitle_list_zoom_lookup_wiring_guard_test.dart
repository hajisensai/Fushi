import 'package:flutter_test/flutter_test.dart';

import 'video_fushi_page_source_corpus.dart';

/// 视频字幕列表「缩放 / 字号持久化 / Shift 查词」页面级接线的 source guard
/// （BUG-877 / BUG-878 / BUG-879 / BUG-880 / BUG-881）。这些接线活在 5500 行的
/// [VideoFushiPage]（主壳 + part 文件），无法在无头 libmpv 下驱动，故按源扫描守卫；
/// 面板本体行为由 `video_subtitle_jump_panel_test.dart` 的 widget 测试覆盖。
void main() {
  final String src = readVideoFushiSource();

  group('BUG-877 面板宽度可自定义 + 持久化', () {
    test('面板宽度从 Drift preferences 读（未自定义按屏宽自适应）', () {
      expect(
        src.contains('appModel.prefsRepo.videoSubtitleListWidth'),
        isTrue,
        reason: '面板宽度必须读持久化值（0=跟随自适应）',
      );
    });

    test('存在左边缘拖拽把手并把宽度落盘', () {
      expect(
        src.contains('_subtitleListResizeHandle('),
        isTrue,
        reason: '必须有左边缘拖拽把手改宽度（撤 BUG-877 → 无把手）',
      );
      expect(
        src.contains('appModel.prefsRepo.setVideoSubtitleListWidth('),
        isTrue,
        reason: '拖拽 / 双击复位必须经 appModel setter 落 Drift preferences',
      );
    });
  });

  group('BUG-878 行字号档位持久化', () {
    test('面板字号档位初值从 Drift preferences 读', () {
      expect(
        RegExp(
          r'initialFontScaleIndex:\s*'
          r'appModel\.prefsRepo\.videoSubtitleListFontScaleIndex',
        ).hasMatch(src),
        isTrue,
        reason: '字号档位初值必须来自持久化（不再每次重开重置成默认档）',
      );
    });

    test('调节字号经 appModel setter 落盘', () {
      expect(
        // 全程用 \s* 容忍 dart format 的换行：缩进变深时连 `(value)` 的括号内部都会被
        // 折行（接线没变、只是排版变了），写死紧邻会让这条守卫在无关改动上假红。
        // `,?`：tall style 拆行时会把 `(value)` 写成 `(\n  value,\n)`，尾随逗号
        // 也是排版不是接线。
        RegExp(
          r'onFontScaleIndexChanged:\s*\(int value\)\s*=>\s*unawaited\(\s*'
          r'appModel\s*\.\s*prefsRepo\s*\.\s*setVideoSubtitleListFontScaleIndex\(\s*value\s*,?\s*\)',
        ).hasMatch(src),
        isTrue,
        reason: '字号档位变化必须经 appModel setter 持久化（BUG-878）',
      );
    });
  });

  group('BUG-879 列表行文本 Shift-悬停查词门控传入', () {
    test('面板收到 hoverAutoLookupEnabled（与画面字幕同源）', () {
      expect(
        RegExp(
          r'VideoSubtitleJumpPanel\([\s\S]*?hoverAutoLookupEnabled:\s*'
          r'ReaderFushiSource\.instance\.hoverAutoLookup',
        ).hasMatch(src),
        isTrue,
        reason: '列表 Shift-悬停查词门控必须与画面字幕共用同一 hoverAutoLookup',
      );
    });
  });

  group('BUG-880 Shift 静止光标查词（keydown 反查最后指针位置）', () {
    test('页面根持续记录全局指针位置', () {
      // BUG-1798：这个回调从箭头函数改成了块体（先按 [_isSyntheticControlsHover] 滤掉
      // [_pokeControlsVisible] 派发的合成 hover，再记账——合成事件的位置恒为视频区几何
      // 中心，写进来会把「用户光标在哪」记成画面正中，Shift 反查随即查错位置）。故正则
      // 同时容纳箭头体与块体：本条守卫要守的是「页面根确实记录了指针位置」，回调写成哪
      // 种形式不是它的约束对象。
      expect(
        RegExp(
          r'onPointerHover:\s*\(PointerHoverEvent event\)\s*(?:=>|\{)'
          r'[\s\S]{0,400}?_lastGlobalPointerPos = event\.position',
        ).hasMatch(src),
        isTrue,
        reason: 'Shift 按下时要用最后指针位置反查，必须先在页面根记录它',
      );
    });

    test('Shift 按下触发 keydown 反查查词', () {
      expect(
        RegExp(
          r'event is KeyDownEvent[\s\S]*?'
          r'LogicalKeyboardKey\.shiftLeft[\s\S]*?'
          r'_triggerShiftLookupAtLastPointer\(\)',
        ).hasMatch(src),
        isTrue,
        reason: 'Shift keydown 必须触发在最后指针位置的反查查词（根治「按了不出」）',
      );
    });

    test('反查同时覆盖画面字幕与字幕列表两个命中句柄', () {
      final RegExp method = RegExp(
        r'void _triggerShiftLookupAtLastPointer\(\)[\s\S]*?\n  \}',
      );
      final Match? match = method.firstMatch(src);
      expect(
        match,
        isNotNull,
        reason: '必须存在 _triggerShiftLookupAtLastPointer 方法',
      );
      final String body = match!.group(0)!;
      expect(
        body.contains('_subtitleHitTester.hitTest'),
        isTrue,
        reason: 'Shift 按下要能反查画面字幕字符',
      );
      expect(
        body.contains('_sideListHitAt('),
        isTrue,
        reason: 'Shift 按下也要能反查推挤式侧栏（字幕列表 / 聊天回放栏）字符',
      );
    });

    test('推挤式侧栏反查同时覆盖字幕列表与聊天回放栏两个句柄', () {
      final RegExp method = RegExp(
        r'_SideListHit\? _sideListHitAt\([\s\S]*?\n  \}',
      );
      final Match? match = method.firstMatch(src);
      expect(match, isNotNull, reason: '必须存在 _sideListHitAt 统一反查');
      final String body = match!.group(0)!;
      expect(body.contains('_subtitleListHitTester.hitTest'), isTrue);
      expect(body.contains('_liveChatHitTester.hitTest'), isTrue);
    });
  });

  group('BUG-881 浮层开着时 barrier 悬停反查列表兜底', () {
    test('_onDismissBarrierHover 在画面字幕 miss 后反查字幕列表', () {
      final RegExp method = RegExp(
        r'void _onDismissBarrierHover\(PointerHoverEvent event\)'
        r'[\s\S]*?\n  \}',
      );
      final Match? match = method.firstMatch(src);
      expect(match, isNotNull, reason: '必须存在 _onDismissBarrierHover 方法');
      final String body = match!.group(0)!;
      expect(
        body.contains('_sideListHitAt('),
        isTrue,
        reason:
            '浮层开着时 Shift 悬停列表下一个词必须经 barrier 反查列表句柄换词'
            '（与 barrier tap 的列表兜底对称，BUG-881）',
      );
      expect(
        body.contains('_lastGlobalPointerPos = event.position'),
        isTrue,
        reason:
            '浮层盖住页面根 Listener 时，barrier hover 要接力更新最后指针位置'
            '（供 Shift keydown 在浮层态也能反查）',
      );
    });
  });
}
