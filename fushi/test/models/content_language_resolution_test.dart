import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/content_font_chain.dart';
import 'package:fushi/src/media/video/video_subtitle_overlay.dart';

void main() {
  group('resolveContentLanguage', () {
    test('三档优先级：资源手动指定 > 内容元数据 > 全局默认', () {
      expect(
        resolveContentLanguage(
          explicit: 'zh-Hant',
          metadata: 'ja',
          globalDefault: 'ko',
        ),
        'zh-Hant',
      );
      expect(resolveContentLanguage(metadata: 'ja', globalDefault: 'ko'), 'ja');
      expect(resolveContentLanguage(globalDefault: 'ko'), 'ko');
      expect(resolveContentLanguage(), isNull);
    });

    test('空串与纯空白视同「没设」——偏好默认值是空串，DB 列也可能存进空串', () {
      // 这条如果错了，症状是「设置里清空了默认语言，却还按空串去建链」，
      // 或者「资源上存了个空串，把真正有值的下一档挡住」。
      expect(resolveContentLanguage(explicit: '', metadata: 'ja'), 'ja');
      expect(resolveContentLanguage(explicit: '   ', metadata: 'ja'), 'ja');
      expect(resolveContentLanguage(explicit: '', globalDefault: ''), isNull);
    });

    test('返回值去掉首尾空白（用户手输的标签常带空格）', () {
      expect(resolveContentLanguage(explicit: '  ja  '), 'ja');
    });
  });

  group('字幕回退链', () {
    test(
      '语言未知的通用链五端同一条、日文字体打头（Apple 优先 Hiragino，Windows 优先 Noto Sans 后兜底 Yu Gothic）',
      () {
        // Windows 曾有 Microsoft YaHei UI 打头的专用链（BUG-929 的字号度量基准）；
        // 缺字体 ASS 改走系统回退后它失去依据，已删（拍板台
        // design-sub-generic-chain-windows）。语言未知时日文汉字不再以中文字形渲染。
        expect(kSubtitleCjkFontFallbacks.take(5), <String>[
          'Hiragino Sans',
          'Hiragino Kaku Gothic ProN',
          'Noto Sans CJK JP',
          'Noto Sans JP',
          'Yu Gothic',
        ]);
        expect(
          kSubtitleCjkFontFallbacks,
          isNot(contains('Microsoft YaHei UI')),
        );
      },
    );

    test('语言已知时按语言建链，Windows 日文优先 Noto Sans 后兜底全宽假名 Yu Gothic', () {
      final List<String> ja = contentFontFamilies(
        languageTag: 'ja',
        platform: TargetPlatform.windows,
      );
      expect(ja.take(3), <String>[
        'Noto Sans CJK JP',
        'Noto Sans JP',
        'Yu Gothic',
      ]);
      expect(ja.indexOf('Yu Gothic'), lessThan(ja.indexOf('Yu Gothic UI')));
      // 中文字体仍在链里（中日混排字幕的缺字续接），但必须排在日文之后。
      expect(ja.indexOf('Yu Gothic'), lessThan(ja.indexOf('Noto Sans CJK SC')));
      expect(ja.indexOf('Yu Gothic'), lessThan(ja.indexOf('Microsoft YaHei')));
    });

    test('语言未知 → 空链 → 调用方退回历史链（逐像素不变）', () {
      expect(
        contentFontFamilies(
          languageTag: null,
          platform: TargetPlatform.windows,
        ),
        isEmpty,
      );
    });
  });
}
