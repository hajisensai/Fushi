import 'package:flutter_test/flutter_test.dart';

import '../../pages/video_fushi_page_source_corpus.dart';
import '../../helpers/source_guard.dart';

/// 源码守卫：视频播放器 chrome 必须吃主题色——无法用纯单测覆盖（控制条由 media_kit
/// 在真实 libmpv player 上渲染），故在源码层钉死：
///
/// 1. 桌面/移动两套控制条主题的 `buttonBarButtonColor` 必须是 chrome 固定亮色
///    强调色 `_videoChromeButtonForeground(cs)`（UI 巡检 PR-4：控制条压固定深色 scrim，
///    直接用 `cs.primary` 在浅色 / eink 主题下黑压黑；深色主题下二者等值）。
/// 2. 弹出菜单/底部 sheet（音轨/字幕/倍速/剧集）不得硬编码 `Colors.black87` 背景，
///    必须跟随 M3 主题表面色（浅色主题下才不会是死黑）。
void main() {
  // TODO-590 batch11：两套 controls 主题已搬到 controls_theme.part.dart，读「合并语料」
  // （主壳 + 全部 part）才能数到两处 buttonBarButtonColor: _videoChromeButtonForeground(cs)。
  final String page = readVideoFushiSource();

  group('视频控制条按钮吃 chrome 固定亮色强调色', () {
    test(
      '两套控制条主题都用 _videoChromeButtonForeground(cs) 作为 buttonBarButtonColor',
      () {
        final int accentCount =
            'buttonBarButtonColor: _videoChromeButtonForeground(cs)'
                .allMatches(page)
                .length;
        expect(
          accentCount,
          2,
          reason: '桌面与移动两套控制条主题都必须用 _videoChromeButtonForeground（恒亮 tone 强调色）',
        );
      },
    );

    test('neutral button foreground resolves through the shared helpers', () {
      final String helper = methodBody(
        page,
        'Color _videoChromeButtonForeground(',
      );
      // Apple 恒白；M3E 走胶囊前景工厂（随 app 日间 / 深色模式，BUG：播放器不吃
      // 日间 / 深色模式）。都不能退回裸 cs.primary / cs.onSurface。两套取值在
      // chrome 契约（[_VideoChromeSkin.buttonForeground]）里各写一次。
      expect(helper, contains('_chromeSkin.buttonForeground(context)'));
      final String impls = <String>[
        for (final String cls in <String>[
          'final class _VideoM3eChromeSkin',
          'final class _VideoAppleChromeSkin',
        ])
          methodBody(
            page.substring(page.indexOf(cls)),
            'Color buttonForeground(BuildContext context)',
          ),
      ].join('\n');
      expect(impls, contains('videoChromeNeutralForeground'));
      expect(impls, contains('videoM3eChromeForegroundOf(context)'));
      expect(impls, isNot(contains('cs.primary')));
      expect(impls, isNot(contains('cs.onSurface')));
    });

    test('控制条按钮不再用 cs.primary / onSurface / 硬编码白色', () {
      expect(
        page.contains('buttonBarButtonColor: cs.primary'),
        isFalse,
        reason: 'cs.primary 在浅色 / eink 主题下是深色，压深色 scrim 不可读（PR-4）',
      );
      expect(
        page.contains('buttonBarButtonColor: cs.onSurface'),
        isFalse,
        reason: 'onSurface 在浅色主题下叠在深色 scrim 上对比差，应换 chrome 强调色',
      );
      expect(
        page.contains('buttonBarButtonColor: Colors.white'),
        isFalse,
        reason: '硬编码白色丢主题色相，应走 _videoChromeButtonForeground（亮 tone primary）',
      );
    });
  });

  group('视频弹出 sheet 吃主题表面色', () {
    test('sheet 不再硬编码 Colors.black87 背景', () {
      expect(
        page.contains('backgroundColor: Colors.black87'),
        isFalse,
        reason: '音轨/字幕/倍速/剧集 sheet 必须跟随主题表面色，不能死黑',
      );
    });
  });
}
