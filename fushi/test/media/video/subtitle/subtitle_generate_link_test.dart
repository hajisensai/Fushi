import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/media/video/subtitle/subtitle_generate_link.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_generate_link_launch.dart';
import 'package:fushi/src/platform/incoming_fushi_link.dart';

void main() {
  group('SubtitleGenerateLink.tryParse', () {
    test('解析扩展生成的深链（与 player-controls.test.js 同一条样例）', () {
      final SubtitleGenerateLink? link = SubtitleGenerateLink.tryParse(
        'fushi://subtitles/generate?url=https%3A%2F%2Fwww.youtube.com%2Fwatch'
        '%3Fv%3Dabc%26t%3D10&lang=ja&title=Foo%20Bar',
      );
      expect(
        link,
        const SubtitleGenerateLink(
          pageUrl: 'https://www.youtube.com/watch?v=abc&t=10',
          subtitleLanguage: 'ja',
          title: 'Foo Bar',
        ),
      );
    });

    test('toUrl 与 tryParse 往返', () {
      const SubtitleGenerateLink link = SubtitleGenerateLink(
        pageUrl: 'https://tver.jp/episodes/x?a=1&b=2',
        subtitleLanguage: 'en-US',
        title: '第1話 「はじまり」',
      );
      expect(SubtitleGenerateLink.tryParse(link.toUrl()), link);
      const SubtitleGenerateLink bare = SubtitleGenerateLink(
        pageUrl: 'https://tver.jp/episodes/x',
      );
      expect(bare.toUrl(), isNot(contains('lang=')));
      expect(bare.toUrl(), isNot(contains('title=')));
      expect(SubtitleGenerateLink.tryParse(bare.toUrl()), bare);
    });

    test('不是这条深链 / 观看页不是 http(s) → null', () {
      for (final String bad in <String>[
        'fushi://lookup?word=x',
        'fushi://subtitles/other?url=https%3A%2F%2Fa.example',
        'https://subtitles/generate?url=https%3A%2F%2Fa.example',
        'fushi://subtitles/generate',
        'fushi://subtitles/generate?url=file%3A%2F%2F%2FC%3A%2Fa.mp4',
        'fushi://subtitles/generate?url=javascript%3Aalert(1)',
      ]) {
        expect(SubtitleGenerateLink.tryParse(bad), isNull, reason: bad);
      }
    });

    test('lang 只认语言标签形状，站点显示名丢掉；title 压空白、截断', () {
      expect(subtitleGenerateLinkLanguage('ja'), 'ja');
      expect(subtitleGenerateLinkLanguage(' zh_Hant '), 'zh-Hant');
      expect(subtitleGenerateLinkLanguage('English [CC]'), isNull);
      expect(subtitleGenerateLinkLanguage('Japanese'), isNull);
      expect(subtitleGenerateLinkLanguage(''), isNull);
      final SubtitleGenerateLink link = SubtitleGenerateLink.tryParse(
        SubtitleGenerateLink(
          pageUrl: 'https://a.example/v',
          title: 'x' * 300,
        ).toUrl(),
      )!;
      expect(link.title.length, SubtitleGenerateLink.maxTitleLength);
    });

    test('统一分类认它是 subtitleGenerate 一类', () {
      final FushiIncomingLink? classified = FushiIncomingLink.classify(
        'fushi://subtitles/generate?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3Dabc',
      );
      expect(classified, isA<SubtitleGenerateIncomingLink>());
      expect(classified!.kind, FushiIncomingLinkKind.subtitleGenerate);
    });

    test('扩展侧生成端与本解析器的 base / 参数名一致（读 player-controls.js）', () {
      final String js = File(
        '../tools/browser-extension/player-controls.js',
      ).readAsStringSync();
      expect(
        js,
        contains(
          "SUBTITLE_GENERATE_LINK_BASE = 'fushi://${SubtitleGenerateLink.host}"
          "${SubtitleGenerateLink.generatePath}'",
        ),
      );
      expect(js, contains("'?url=' + encodeURIComponent(url)"));
      expect(js, contains("'&lang=' + encodeURIComponent(code)"));
      expect(js, contains("'&title=' + encodeURIComponent(name)"));
      expect(js, contains('.slice(0, ${SubtitleGenerateLink.maxTitleLength})'));
    });
  });

  group('subtitleGenerateLinkTarget', () {
    SubtitleGenerateLinkTarget target(
      String url, {
      bool asr = true,
      TargetPlatform platform = TargetPlatform.macOS,
    }) =>
        subtitleGenerateLinkTarget(url, asrSupported: asr, platform: platform);

    test('YouTube 单个视频在所有平台都能落地', () {
      for (final TargetPlatform p in <TargetPlatform>[
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
        TargetPlatform.linux,
        TargetPlatform.windows,
      ]) {
        expect(
          target('https://www.youtube.com/watch?v=dQw4w9WgXcQ', platform: p),
          SubtitleGenerateLinkTarget.videoPage,
          reason: '$p',
        );
      }
      expect(
        target('https://youtu.be/dQw4w9WgXcQ'),
        SubtitleGenerateLinkTarget.videoPage,
      );
    });

    test('YouTube 首页 / 频道页不是单个视频', () {
      expect(
        target('https://www.youtube.com/'),
        SubtitleGenerateLinkTarget.notEpisode,
      );
    });

    test('其它已知视频站只在 Windows（站点自己的播放器）能落地', () {
      const String tver = 'https://tver.jp/episodes/ep123';
      expect(
        target(tver, platform: TargetPlatform.windows),
        SubtitleGenerateLinkTarget.videoPage,
      );
      expect(target(tver), SubtitleGenerateLinkTarget.unsupportedSite);
      expect(
        target('https://example.com/blog/post'),
        SubtitleGenerateLinkTarget.unsupportedSite,
      );
      expect(
        target(
          'https://example.com/blog/post',
          platform: TargetPlatform.windows,
        ),
        SubtitleGenerateLinkTarget.unsupportedSite,
      );
    });

    test('本机跑不了语音识别时先说这个', () {
      expect(
        target('https://www.youtube.com/watch?v=dQw4w9WgXcQ', asr: false),
        SubtitleGenerateLinkTarget.asrUnavailable,
      );
    });
  });
}
