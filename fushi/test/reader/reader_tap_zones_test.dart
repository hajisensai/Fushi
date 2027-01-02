import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show SwitchMember, IfStatement;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/reader/reader_pagination_scripts.dart'
    show ReaderNavigationDirection;
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_settings_ia.dart';
import 'package:fushi/src/reader/reader_tap_zones.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/reader_engine_sources.dart';

/// indZkg2A0I：小说阅读器「点击翻页区域」模板。
///
/// 分发逻辑是纯函数（几何 + 书写方向），三种 view mode 共用同一个 `_paginate`
/// 入口——翻页 = 上一页 / 下一页、滚动 = 滚一屏、VN = 上一屏 / 下一屏。宿主接线
/// （空白点击才分发、查词弹窗优先、VN 点击前进优先）用源码切片守住。
void main() {
  const ReaderNavigationDirection fwd = ReaderNavigationDirection.forward;
  const ReaderNavigationDirection back = ReaderNavigationDirection.backward;

  ReaderNavigationDirection? turn(
    ReaderTapZoneLayout layout,
    double x,
    double y, {
    bool rtl = false,
  }) => readerTapZoneTurn(layout, x: x, y: y, rtl: rtl);

  group('模板几何', () {
    test('关闭：任何位置都不翻页（落回工具栏旧行为）', () {
      for (final double x in <double>[0, 0.1, 0.5, 0.9, 1]) {
        expect(turn(ReaderTapZoneLayout.disabled, x, 0.5), isNull);
      }
    });

    test('左右：横排左上一页右下一页，竖排（右开本）互换；中间不翻页', () {
      expect(turn(ReaderTapZoneLayout.leftRight, 0.1, 0.5), back);
      expect(turn(ReaderTapZoneLayout.leftRight, 0.9, 0.5), fwd);
      expect(turn(ReaderTapZoneLayout.leftRight, 0.1, 0.5, rtl: true), fwd);
      expect(turn(ReaderTapZoneLayout.leftRight, 0.9, 0.5, rtl: true), back);
      expect(turn(ReaderTapZoneLayout.leftRight, 0.5, 0.5), isNull);
      expect(turn(ReaderTapZoneLayout.leftRight, 0.5, 0.5, rtl: true), isNull);
    });

    test('单手：左右两侧都下一页（不随书写方向翻转），中间不翻页', () {
      for (final bool rtl in <bool>[false, true]) {
        expect(turn(ReaderTapZoneLayout.allForward, 0.05, 0.2, rtl: rtl), fwd);
        expect(turn(ReaderTapZoneLayout.allForward, 0.95, 0.8, rtl: rtl), fwd);
        expect(
          turn(ReaderTapZoneLayout.allForward, 0.5, 0.5, rtl: rtl),
          isNull,
        );
      }
    });

    test('上下：上方上一页、下方下一页，中间一带不翻页', () {
      for (final bool rtl in <bool>[false, true]) {
        expect(turn(ReaderTapZoneLayout.topBottom, 0.5, 0.1, rtl: rtl), back);
        expect(turn(ReaderTapZoneLayout.topBottom, 0.5, 0.9, rtl: rtl), fwd);
        expect(turn(ReaderTapZoneLayout.topBottom, 0.1, 0.5, rtl: rtl), isNull);
      }
    });

    test('每个开启的模板都给工具栏留出中心点', () {
      for (final ReaderTapZoneLayout layout in ReaderTapZoneLayout.values) {
        expect(turn(layout, 0.5, 0.5), isNull, reason: '$layout 中心必须留给工具栏');
      }
    });

    test('三分之一边界：左区不含 1/3，右区含 2/3', () {
      expect(turn(ReaderTapZoneLayout.leftRight, 0.33, 0.5), back);
      expect(turn(ReaderTapZoneLayout.leftRight, 1 / 3, 0.5), isNull);
      expect(turn(ReaderTapZoneLayout.leftRight, 2 / 3, 0.5), fwd);
    });

    test('越界 / 非有限坐标视为未命中', () {
      for (final ReaderTapZoneLayout layout in ReaderTapZoneLayout.values) {
        expect(turn(layout, -0.1, 0.5), isNull);
        expect(turn(layout, 1.2, 0.5), isNull);
        expect(turn(layout, 0.1, double.nan), isNull);
        expect(turn(layout, double.infinity, 0.9), isNull);
      }
    });
  });

  group('坐标归一化', () {
    test('视口像素 → 0..1', () {
      final ({double x, double y})? p = normalizeReaderTapPoint(
        x: 50,
        y: 300,
        viewportWidth: 400,
        viewportHeight: 800,
      );
      expect(p, isNotNull);
      expect(p!.x, closeTo(0.125, 1e-9));
      expect(p.y, closeTo(0.375, 1e-9));
    });

    test('缺参数或视口为零 → null（落回工具栏行为）', () {
      expect(
        normalizeReaderTapPoint(
          x: 1,
          y: 1,
          viewportWidth: null,
          viewportHeight: 10,
        ),
        isNull,
      );
      expect(
        normalizeReaderTapPoint(
          x: 1,
          y: 1,
          viewportWidth: 0,
          viewportHeight: 10,
        ),
        isNull,
      );
    });
  });

  group('偏好', () {
    late FushiDatabase db;
    late ReaderSettings readerSettings;

    setUp(() async {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      MediaSource.setDatabase(db);
      readerSettings = ReaderSettings(db);
      await readerSettings.refreshFromDb();
      ReaderFushiSource.readerSettings = readerSettings;
    });

    tearDown(() async {
      ReaderFushiSource.readerSettings = null;
      await db.close();
    });

    test('默认关闭；写入后重启读回；未知值回落关闭', () async {
      expect(readerSettings.tapZoneLayout, ReaderTapZoneLayout.disabled);
      expect(
        ReaderFushiSource.instance.tapZoneLayout,
        ReaderTapZoneLayout.disabled,
      );
      await ReaderFushiSource.instance.setTapZoneLayout(
        ReaderTapZoneLayout.allForward,
      );
      final ReaderSettings restored = ReaderSettings(db);
      await restored.refreshFromDb();
      expect(restored.tapZoneLayout, ReaderTapZoneLayout.allForward);

      await db.setPref('src:reader_fushi:tap_zone_layout', 'diagonal');
      await restored.refreshFromDb();
      expect(restored.tapZoneLayout, ReaderTapZoneLayout.disabled);
    });

    test('持久化 key 往返', () {
      for (final ReaderTapZoneLayout layout in ReaderTapZoneLayout.values) {
        expect(ReaderTapZoneLayout.fromKey(layout.key), layout);
      }
    });

    test('设置项进了阅读器设置面板的「操作」', () {
      final bool listed = kReaderSettingsSections.any(
        (ReaderSettingsSectionSpec s) =>
            s.itemIds.contains('reading_controls.tap_zone_layout'),
      );
      expect(listed, isTrue);
    });
  });

  group('宿主接线（源码切片）', () {
    final String webview = readReaderSources(
      dart: const <String>[
        'lib/src/pages/implementations/reader_fushi/webview.part.dart',
      ],
      engine: const <String>['install', 'wheel_paged'],
    );
    final String chrome = File(
      'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
    ).readAsStringSync();
    final String selection = readReaderSources(
      engine: const <String>['selection', 'long_press_drag'],
    );

    final DartSource web = DartSource.file(
      'lib/src/pages/implementations/reader_fushi/webview.part.dart',
    );

    test('选词脚本判空白时带回坐标与视口尺寸（点到文字走 onTextSelected，不进模板）', () {
      expect(
        selection,
        contains("'onTapEmpty', x, y, window.innerWidth, window.innerHeight);"),
      );
    });

    test('onTapEmpty：查词弹窗先关，再按模板翻页，未命中才落到工具栏', () {
      final String handler = web.code(
        nodesOf<SwitchMember>(
          web.units.single,
        ).singleWhere((m) => m.toSource().startsWith('case ReaderTapEmpty():')),
      );
      expect(handler, contains('_handleReaderBlankTap('));
      expect(
        handler,
        contains('viewportHeight: event.viewportHeight,'),
        reason: 'onTapEmpty 带回点击坐标与视口尺寸（ReaderTapEmpty 已解码好）',
      );
      final String body = DartSource(chrome).bodyCode('_handleReaderBlankTap');
      final int dict = body.indexOf('if (isDictionaryShown) {');
      final int zone = body.indexOf('_turnPageByTapZone(');
      final int chromeBranch = body.indexOf('_toggleControlBar();');
      expect(dict, greaterThanOrEqualTo(0));
      expect(zone, greaterThan(dict), reason: '弹窗在场时点空白是关弹窗，不是翻页');
      expect(chromeBranch, greaterThan(zone), reason: '模板未命中才走工具栏分支');
    });

    test('onTap：仅关闭单击查词时栏收起才先翻页/唤栏（GitHub #6444）', () {
      final String body = web.bodyCode('_onBodyTap');
      final branchNode = nodesOf<IfStatement>(web.body('_onBodyTap'))
          .singleWhere(
            (s) =>
                s.expression.toSource() ==
                '!event.shiftKey && !_tapGateChrome && '
                    '!ReaderFushiSource.instance.highlightOnTap',
          );
      final int hidden = body.indexOf(web.code(branchNode));
      final int zone = body.indexOf('_turnPageByTapZone(');
      final int toggle = body.indexOf('_toggleChrome();');
      expect(hidden, greaterThanOrEqualTo(0));
      expect(zone, greaterThan(hidden));
      expect(toggle, greaterThan(zone), reason: '模板未命中才唤栏');
      expect(
        toggle,
        lessThan(body.indexOf('_selectTextAt(event.x, event.y);')),
      );
    });

    test('onTap：单击查词关闭时，点正文与点空白同语义（GitHub #3088）', () {
      final branchNode = nodesOf<IfStatement>(web.body('_onBodyTap'))
          .singleWhere(
            (s) =>
                s.expression.toSource() ==
                '!event.shiftKey && !ReaderFushiSource.instance.highlightOnTap',
          );
      final String branch = web.code(branchNode.thenStatement);
      expect(
        branchNode.end,
        lessThan(
          callsNamed(web.body('_onBodyTap'), '_selectTextAt').single.offset,
        ),
      );
      expect(
        branch.indexOf('_handleReaderBlankTap('),
        lessThan(branch.indexOf('return;')),
      );
      expect(branch, contains('_handleReaderBlankTap('));
      expect(
        branch,
        contains('viewportHeight: event.viewportHeight,'),
        reason:
            'onTap 带回 (x, y, shift, 视口宽, 视口高)；关掉单击查词后这一击'
            '必须走空白单击的全部语义（关弹窗 / 清拖选 / 翻页区域 / 悬浮栏唤出），'
            '不能只夺回焦点就吞掉',
      );
    });

    test('JS 的 VN「点击空白前进」先于选词脚本：VN 开了点击前进时模板不参与', () {
      final int vn = webview.indexOf("fushiBridge.emit('onVnBlankTap')");
      final int select = webview.indexOf(
        'window.fushiSelection.selectText(x, y, tapGate.maxLen || 400, false);',
      );
      expect(vn, greaterThanOrEqualTo(0));
      expect(select, greaterThan(vn));
    });

    test('分发统一走 _paginate（三种 view mode 各自解释方向），歌词层不参与', () {
      final String body = DartSource(chrome).bodyCode('_turnPageByTapZone');
      expect(body, contains('if (_lyrics.mode) return false;'));
      expect(body, contains('ReaderFushiSource.instance.tapZoneLayout'));
      expect(body, contains('rtl: _isRtlReading'));
      expect(body, contains('_paginate(direction)'));
      expect(body, contains('FocusReclaimCause.gesture'));
    });
  });
}
