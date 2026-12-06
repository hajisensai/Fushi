import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi_engine/media/video/video_subtitle_source.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart';

/// TODO-1302 / BUG-602 + 回归 TODO-1302（「YouTube 字幕直接没了」）源码守卫 + 逻辑单测。
///
/// 演进：
/// - BUG-602：YouTube 预解析 cue 直接注入 overlay 但绕过字幕轨模型 → 选择器无 YouTube 行。
///   初版用单条合成哨兵 `_kYoutubeCaptionsSource` 让菜单渲染一行。
/// - TODO-1307 快加载把字幕改后置：单条 `_resolveDeferredYoutubeCaptions` 把「字幕轨行 +
///   overlay」双双吊在**一次** cue 解析成败上（`preresolvedCues.isEmpty` 门控），一次解析空/
///   失败/未回来 → 选择器与 overlay 双空 =「字幕直接没了」的回归。
/// - 本次修复（track-list-first + lazy-cue-on-select + A3）：起播后先一次 getPlayerResponse
///   取**字幕轨列表**回填 `client.youtubeCaptionTracks`（列表出现**不依赖 cue 就绪**），字幕轨
///   选择器每轨渲染一行；选中某轨才 [resolveYoutubeCaptionCues] 懒下载那一轨 cue 挂 overlay；
///   默认自动应用最佳轨（[pickBestYoutubeCaptionTrack]：人工>ASR·精确语言），含 autoTranslate
///   母语对照变体。
///
/// VideoFushiPage 过重（需完整 app + media_kit controller）无法在 widget test 拉起私有状态
/// 与菜单构建，故这里落最强可落地层：① 源码语料守卫（切片断言列表回填/菜单按轨表渲染/懒加载
/// 均在位、且**不再**把行吊在 cue 门控上——删任一即红）；② 真逻辑单测（A3 选轨 + trackKey +
/// 懒下载 URL + 合成源不被误判「关闭」）。
void main() {
  late String pageSrc;
  late String subtitleSrc;
  setUpAll(() {
    String read(String p) =>
        File(p).readAsStringSync().replaceAll('\r\n', '\n');
    pageSrc = read('lib/src/pages/implementations/video_fushi_page.dart');
    subtitleSrc = read(
      'lib/src/pages/implementations/video_fushi/subtitle.part.dart',
    );
  });

  group('源码守卫：track-list-first + lazy-cue-on-select', () {
    test('起播后回填字幕轨列表（不依赖 cue 就绪 → 修「字幕整个消失」）', () {
      expect(
        pageSrc.contains('client.setYoutubeCaptionTracks(tracks)'),
        isTrue,
        reason: '字幕轨列表必须回填 client，供字幕轨选择器渲染（与 cue 下载解耦）',
      );
      // 回填在 setState 之前（列表立即可见），且不被任何「cue 是否就绪」门控。
      expect(
        pageSrc.contains('client.preresolvedCues.isEmpty &&'),
        isFalse,
        reason: '不得把字幕轨行吊在一次 cue 解析成败上（回归根因）',
      );
    });

    test('字幕轨选择器按轨表逐行渲染 + trackKey 高亮 + on-select 懒下载', () {
      expect(
        subtitleSrc.contains(
          'for (final YoutubeCaptionTrack track in _youtubeCaptionTracks)',
        ),
        isTrue,
        reason: '菜单必须按 client 的字幕轨列表逐轨渲染一行',
      );
      expect(
        subtitleSrc.contains('_currentSubtitleSource == track.trackKey'),
        isTrue,
        reason: '每行高亮判据 = 当前源等于该轨 trackKey',
      );
      expect(
        subtitleSrc.contains('_applyYoutubeCaptionTrack(controller, track)'),
        isTrue,
        reason: '点某行必须 on-select 懒下载那一轨的 cue',
      );
    });

    test('引用的 getter + helper 定义在同一私有作用域（防不编译回归）', () {
      expect(
        subtitleSrc.contains(
          'List<YoutubeCaptionTrack> get _youtubeCaptionTracks {',
        ),
        isTrue,
        reason: '字幕轨列表 getter 必须在此定义',
      );
      expect(
        subtitleSrc.contains('Future<void> _applyYoutubeCaptionTrack(\n'),
        isTrue,
        reason: 'on-select 懒加载 helper 必须在此定义',
      );
      // 派生自真实客户端的 youtubeCaptionTracks，无独立可失步状态。
      expect(
        subtitleSrc.contains(
          '_backend.capability<UrlStreamVideoClient>()?.youtubeCaptionTracks',
        ),
        isTrue,
        reason: '列表必须派生自来源客户端的 youtubeCaptionTracks',
      );
    });

    test('on-select 懒下载有 per-track cue 缓存（重选不重复下载）', () {
      expect(
        subtitleSrc.contains('client.cachedCaptionCues(track.trackKey)'),
        isTrue,
        reason: '懒下载前先读缓存',
      );
      expect(
        subtitleSrc.contains('client.cacheCaptionCues(track.trackKey, cues)'),
        isTrue,
        reason: '下载好的 cue 必须缓存供重选复用',
      );
    });

    test('「关闭」高亮判据保持 isOff 或 remote-null（trackKey 非空 → 关闭不被误选）', () {
      expect(
        subtitleSrc.contains(
              'SubtitleTrackRef.parse(_currentSubtitleSource)',
            ) &&
            subtitleSrc
                .replaceAll(RegExp(r'\s+'), ' ')
                .contains(
                  '(_driver.subtitleRoute.unsetPrimaryMeansOff && '
                  '_currentSubtitleSource == null)',
                ) &&
            File(
              'lib/src/pages/implementations/video_fushi/subtitle_route.part.dart',
            ).readAsStringSync().contains(
              'bool get unsetPrimaryMeansOff => true;',
            ),
        isTrue,
        reason:
            'off 行判据不变；YouTube 轨激活时 _currentSubtitleSource=trackKey 非空 → 关闭不被选',
      );
    });
  });

  group('源码守卫：YouTube 字幕轨可选为副字幕（反馈 A41_cyNKcc）', () {
    late String remoteSrc;
    setUpAll(() {
      remoteSrc = File(
        'lib/src/pages/implementations/video_fushi/playback_remote.part.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
    });

    /// 远端路线的副字幕行（`_buildRemoteSecondarySubtitleRows`，到本机路线那份之前）。
    String secondaryRemoteBranch() {
      final int remote = subtitleSrc.indexOf(
        'List<Widget> _buildRemoteSecondarySubtitleRows(',
      );
      final int local = subtitleSrc.indexOf(
        'List<Widget> _buildLibrarySecondarySubtitleRows(',
        remote,
      );
      expect(remote, greaterThanOrEqualTo(0));
      expect(local, greaterThan(remote));
      return subtitleSrc.substring(remote, local);
    }

    test('面板远端副字幕区按同一份 YouTube 轨表逐轨渲染、按副字幕源高亮、点选挂副层', () {
      final String branch = secondaryRemoteBranch();
      expect(
        branch.contains(
          'for (final YoutubeCaptionTrack track in _youtubeCaptionTracks)',
        ),
        isTrue,
        reason: '远端副字幕区必须和主字幕区列同一份 YouTube 字幕轨',
      );
      expect(
        branch.contains('_currentSecondarySubtitleSource == track.trackKey'),
        isTrue,
        reason: '副字幕 YouTube 行高亮判据 = 当前副字幕源等于该轨 trackKey',
      );
      expect(
        branch.contains(
          '_applyYoutubeSecondaryCaptionTrack(controller, track)',
        ),
        isTrue,
        reason: '点副字幕 YouTube 行必须走副字幕落点',
      );
    });

    test('副字幕 YouTube 轨与主字幕共用取 cue（缓存 + 懒下载），落点是副层', () {
      final int start = subtitleSrc.indexOf(
        'Future<void> _applyYoutubeSecondaryCaptionTrack(\n',
      );
      expect(start, greaterThanOrEqualTo(0), reason: '副字幕 YouTube 落点必须存在');
      final int end = subtitleSrc.indexOf('\n  }\n', start);
      final String body = subtitleSrc.substring(start, end);
      expect(body.contains('_resolveYoutubeTrackCues('), isTrue);
      expect(body.contains('controller.setSecondaryCues(cues)'), isTrue);
      expect(
        body.contains('_currentSecondarySubtitleSource = track.trackKey'),
        isTrue,
      );
      expect(
        body.contains('controller.setCues('),
        isFalse,
        reason: '选副字幕不得覆盖主字幕 cue',
      );
      // 主字幕也走同一取 cue 函数（不各自维护一份缓存 / 加载态逻辑）。
      final int primary = subtitleSrc.indexOf(
        'Future<void> _applyYoutubeCaptionTrack(\n',
      );
      final String primaryBody = subtitleSrc.substring(
        primary,
        subtitleSrc.indexOf('\n  }\n', primary),
      );
      expect(primaryBody.contains('_resolveYoutubeTrackCues('), isTrue);
    });

    test('手机遥控字幕列表：YouTube 行可选为副字幕且按副字幕源标注', () {
      final int start = remoteSrc.indexOf(
        'for (final YoutubeCaptionTrack track in _state._youtubeCaptionTracks)',
      );
      expect(start, greaterThanOrEqualTo(0));
      final int end = remoteSrc.indexOf('Xt3RCTPKhX', start);
      final String row = remoteSrc.substring(start, end);
      expect(row.contains('secondarySelectable: false'), isFalse);
      expect(row.contains('secondary: secondary == track.trackKey'), isTrue);
      expect(
        row.contains(
          '_state._applyYoutubeSecondaryCaptionTrack(controller, track)',
        ),
        isTrue,
      );
    });
  });

  group('A3 选轨逻辑单测（人工>ASR·精确语言·autoTranslate）', () {
    YoutubeCaptionTrack t(String lang, {bool asr = false, String? tl}) =>
        YoutubeCaptionTrack(
          baseUrl: 'https://www.youtube.com/api/timedtext?v=x&lang=$lang',
          languageCode: lang,
          languageName: lang,
          isAutoGenerated: asr,
          translateToCode: tl,
        );

    test('排序：精确语言人工 > 精确语言 ASR > 其它人工 > 其它 ASR > 翻译变体', () {
      final List<YoutubeCaptionTrack> input = <YoutubeCaptionTrack>[
        t('en'),
        t('ja', asr: true),
        t('en', asr: true),
        t('ja'),
      ];
      final ordered = orderYoutubeCaptionTracks(input, preferLang: 'ja');
      expect(ordered.map((e) => e.trackKey).toList(), <String>[
        'youtube:captions:ja:human',
        'youtube:captions:ja:asr',
        'youtube:captions:en:human',
        'youtube:captions:en:asr',
      ]);
    });

    test('pickBest：优先精确语言人工轨（不盲选 tracks.first 的 ASR）', () {
      final YoutubeCaptionTrack? best = pickBestYoutubeCaptionTrack(
        <YoutubeCaptionTrack>[t('ja', asr: true), t('ja')],
        preferLang: 'ja',
      );
      expect(best?.trackKey, 'youtube:captions:ja:human');
    });

    test('pickBest：只有 ASR 时退 ASR；空表返回 null', () {
      expect(
        pickBestYoutubeCaptionTrack(<YoutubeCaptionTrack>[
          t('ja', asr: true),
        ], preferLang: 'ja')?.trackKey,
        'youtube:captions:ja:asr',
      );
      expect(
        pickBestYoutubeCaptionTrack(
          const <YoutubeCaptionTrack>[],
          preferLang: 'ja',
        ),
        isNull,
      );
    });

    test('精确语言匹配含地区后缀（ja 匹配 ja-JP、不误匹配 jav）', () {
      expect(captionLanguageMatches('ja', 'ja'), isTrue);
      expect(captionLanguageMatches('ja-JP', 'ja'), isTrue);
      expect(captionLanguageMatches('jav', 'ja'), isFalse);
      expect(captionLanguageMatches('en', 'ja'), isFalse);
    });

    test('autoTranslate：为最佳源轨追加一条母语对照变体', () {
      final ordered = orderYoutubeCaptionTracks(<YoutubeCaptionTrack>[
        t('ja'),
      ], preferLang: 'ja');
      final withTl = withAutoTranslateVariant(ordered, translateTo: 'zh');
      expect(withTl.length, 2);
      expect(withTl.last.isTranslated, isTrue);
      expect(withTl.last.trackKey, 'youtube:captions:ja:human:tl=zh');
    });

    test('autoTranslate：源语言即母语 / 已有母语原始轨 → 不追加', () {
      final zhOnly = orderYoutubeCaptionTracks(<YoutubeCaptionTrack>[
        t('zh'),
      ], preferLang: 'zh');
      expect(withAutoTranslateVariant(zhOnly, translateTo: 'zh').length, 1);

      final jaAndZh = orderYoutubeCaptionTracks(<YoutubeCaptionTrack>[
        t('ja'),
        t('zh'),
      ], preferLang: 'ja');
      expect(withAutoTranslateVariant(jaAndZh, translateTo: 'zh').length, 2);
    });
  });

  group('YoutubeCaptionTrack 数据模型', () {
    test('trackKey 编码：语言 + 人工/ASR + 翻译目标', () {
      const YoutubeCaptionTrack human = YoutubeCaptionTrack(
        baseUrl: 'u',
        languageCode: 'ja',
        languageName: '日本語',
        isAutoGenerated: false,
      );
      expect(human.trackKey, 'youtube:captions:ja:human');
      expect(
        human.translatedTo('zh').trackKey,
        'youtube:captions:ja:human:tl=zh',
      );
    });

    test('cueDownloadUrl 补 fmt=json3；翻译变体再补 tlang', () {
      const YoutubeCaptionTrack tr = YoutubeCaptionTrack(
        baseUrl: 'https://www.youtube.com/api/timedtext?v=x&lang=ja',
        languageCode: 'ja',
        languageName: '日本語',
        isAutoGenerated: false,
      );
      expect(tr.cueDownloadUrl.contains('fmt=json3'), isTrue);
      expect(tr.cueDownloadUrl.contains('tlang='), isFalse);
      final YoutubeCaptionTrack translated = tr.translatedTo('zh');
      expect(translated.cueDownloadUrl.contains('fmt=json3'), isTrue);
      expect(translated.cueDownloadUrl.contains('tlang=zh'), isTrue);
    });

    test('合成 trackKey 不被解码成 SubtitleTrackOff（误判为「关闭」）', () {
      expect(
        (SubtitleTrackRef.parse('youtube:captions:ja:human')
            is SubtitleTrackOff),
        isFalse,
      );
      expect(
        (SubtitleTrackRef.parse(const SubtitleTrackOff().persisted)
            is SubtitleTrackOff),
        isTrue,
      );
      expect((SubtitleTrackRef.parse(null) is SubtitleTrackOff), isFalse);
    });
  });
}
