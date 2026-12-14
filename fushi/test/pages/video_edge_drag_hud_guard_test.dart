import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';
import 'video_fushi_page_source_corpus.dart';

/// 反向守卫（TODO-899）：桌面端「画面边缘竖拖调音量/亮度」手势（原 TODO-754）已移除。
///
/// **背景**：TODO-754 曾在桌面给 [layout.part.dart] 的 [GestureDetector] 加一组
/// onVerticalDrag*（左半区调亮度 / 右半区调音量），是桌面专属 Flutter 竖拖手势。
/// 用户反馈这个手势在桌面误触多、不想要 → TODO-899 整体删除（接线 + 三 handler +
/// 状态字段 + 纯函数/常量），不留替代入口（桌面已有音量条 UI + 方向键音量）。
///
/// 移动端竖滑是另一条独立路径：media_kit 内建 volumeGesture / brightnessGesture
/// （见 [_mobileControlsTheme]），与桌面手势零共享，本次不动 → 正向断言其仍启用，
/// 防止误删移动端功能。
///
/// 守卫只能落在源码层：media_kit/libmpv 在测试宿主不可用，无法真实拖动；且这是
/// 「不该再存在的代码」的反向守卫，源码断言比 widget 行为更精确、能防日后被加回来。
void main() {
  group('TODO-899 反向守卫 — 桌面边缘竖拖手势已删除', () {
    final String page = readVideoFushiSource();

    test('GestureDetector 不再绑 onVerticalDrag*（接线已删）', () {
      // 唯一合法的竖拖：移动端竖屏学习版式里查词卡顶上的拖动条（拍板台
      // P9AS-fvjJh）。它在根 Overlay 浮层栈里、只拖查词卡高度，不碰画面、不调音量 /
      // 亮度，与 TODO-754 的画面边缘手势无关——整段剔除这个方法后再扫，别处再出现
      // 竖拖接线照样红。
      const String portraitHandle =
          'Widget _buildPortraitLookupDragHandle(Size screen, ColorScheme cs)';
      final String handle = methodBody(page, portraitHandle);
      expect(
        handle,
        contains('_portraitLookupDragHeight'),
        reason: '豁免只给查词卡拖动条：它的竖拖只能改查词卡高度',
      );
      expect(handle, isNot(contains('Volume')));
      expect(handle, isNot(contains('Brightness')));
      // methodBody 返回的体已把注释掩成等长空白，必须在同样掩过注释的语料里剔除；
      // 拿原文去 replaceFirst，体里一有注释就静默剔不掉，豁免形同没做。
      final String code = maskComments(page);
      final String rest = code.replaceFirst(handle, '');
      expect(
        rest.length,
        code.length - handle.length,
        reason: '查词卡拖动条方法体必须真的从语料里剔除',
      );
      expect(
        rest.contains('onVerticalDragStart:'),
        isFalse,
        reason: '桌面不应再有竖拖手势入口（TODO-899 已删 TODO-754 接线）',
      );
      expect(rest.contains('onVerticalDragUpdate:'), isFalse);
      expect(rest.contains('onVerticalDragEnd:'), isFalse);
    });

    test('三个 edge-drag handler 定义已删', () {
      expect(
        page.contains('_handleVideoEdgeDragStart('),
        isFalse,
        reason: 'start handler 应随手势一并删除',
      );
      expect(page.contains('_handleVideoEdgeDragUpdate('), isFalse);
      expect(page.contains('_handleVideoEdgeDragEnd('), isFalse);
    });

    test('edge-drag 状态字段已删', () {
      expect(
        page.contains('_edgeDragIsRightHalf'),
        isFalse,
        reason: '拖动状态字段应随手势一并删除（无残留 unused_field）',
      );
      expect(page.contains('_edgeDragStartValue'), isFalse);
      expect(page.contains('_edgeDragStartDy'), isFalse);
    });

    test('edge-drag 纯函数 / 灵敏度常量已删', () {
      expect(
        page.contains('edgeDragValueDeltaFor'),
        isFalse,
        reason: '纯函数无调用方应删除',
      );
      expect(
        page.contains('edgeDragVerticalSensitivity'),
        isFalse,
        reason: '灵敏度常量无引用应删除',
      );
    });

    test('保留勿删的共享逻辑仍在（删手势没误伤其它入口）', () {
      // 音量统一入口（方向键 / 音量条 / 移动端回调都走它）。
      expect(
        page.contains('_applyUserVideoVolume('),
        isTrue,
        reason: '音量统一入口是共享逻辑，不属本手势私有',
      );
      // 页面级 HUD（移动端 media_kit 竖滑 + 音量条仍在用）。
      expect(page.contains('_showVolumeOsd('), isTrue);
      expect(page.contains('_showBrightnessOsd('), isTrue);
    });
  });

  group('TODO-899 正向守卫 — 移动端 media_kit 竖滑保留', () {
    final String page = readVideoFushiSource();

    test('移动控制条仍启用 media_kit volumeGesture / brightnessGesture', () {
      // 移动端竖滑是独立路径，与被删的桌面手势零共享，必须保留。#1525 起它接在
      // 用户开关上（默认开 = 旧行为，默认值由 video_asbplayer_config_test 钉），
      // 守卫钉的是「仍接线到开关」，不是写死 true。
      expect(
        page.contains('volumeGesture: _asbConfig.volumeSwipeGesture'),
        isTrue,
        reason: '移动端 media_kit 音量竖滑不应被误删',
      );
      expect(
        page.contains('_asbConfig.brightnessSwipeGesture'),
        isTrue,
        reason: '移动端 media_kit 亮度竖滑不应被误删',
      );
      expect(
        page.contains('brightnessGesture:'),
        isTrue,
        reason: '移动端 media_kit 亮度竖滑不应被误删',
      );
    });
  });
}
