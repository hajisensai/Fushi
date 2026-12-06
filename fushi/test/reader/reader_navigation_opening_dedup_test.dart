import 'package:test/test.dart';

import '../helpers/source_mask.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

/// 源码守卫：阅读器三个导航入口（章节 / spread / 带 fragment）的开场白与失败收尾
/// 只各有一份（[_beginNavigation] / [_abandonNavigation]），三方法都转调，不再逐字
/// 复制开场白（任一改动要三处同步，否则导航 / 恢复代际状态漂移）。
///
/// 开场白里位置那一半（代际 +1、章号、恢复目标、可信位置、遮罩、看门狗、等待句柄）
/// 由阅读位置机一次完成（`NavigationStarted`），行为测在 fushi_engine
/// `test/epub/reading_position_machine_test.dart`「导航」组。
void main() {
  final String src = maskComments(readReaderPageSource());

  group('阅读器导航开场白/失败收尾单一真相', () {
    test('_beginNavigation / _abandonNavigation helper 定义存在', () {
      expect(
        src,
        contains('void _beginNavigation('),
        reason: '导航开场白应收口成 _beginNavigation',
      );
      expect(
        src,
        contains('void _abandonNavigation(RestoreAbandonCause cause)'),
        reason: '导航失败收尾应收口成 _abandonNavigation',
      );
      // 代际只在位置机里递增；页面只有只读视图。
      expect(
        RegExp(r'_navigateGeneration\s*(\+\+|\+=|=(?![=>]))').hasMatch(src),
        isFalse,
        reason: '页面不得再自己写导航代际',
      );
      expect('++_navigateGeneration'.allMatches(src).length, 0);
      expect(
        'NavigationStarted('.allMatches(src).length,
        2,
        reason: '_beginNavigation + 同章重载（_reloadWithCurrentSettings）两处开导航',
      );
    });

    test('三个导航入口都转调 _beginNavigation，装载失败都走 _abandonNavigation', () {
      final int beginCalls = RegExp(
        r'_beginNavigation\(\n',
      ).allMatches(src).length;
      expect(
        beginCalls,
        greaterThanOrEqualTo(3),
        reason: 'chapter/spread/withFragment 三入口都应调 _beginNavigation',
      );
      final int failCalls =
          '_abandonNavigation(RestoreAbandonCause.documentLoadFailed);'
              .allMatches(src)
              .length;
      expect(
        failCalls,
        greaterThanOrEqualTo(3),
        reason: '三入口的 catch 都应调 _abandonNavigation',
      );
    });
  });
}
