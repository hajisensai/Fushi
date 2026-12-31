// 源码接线守卫（反馈批次 bluray-mediaserver）：
// - BUG-3290：原盘菜单的方向键 / 点击走「是否被原盘接收」的入口，不再把未接收当错误；
// - st-N1qypUF：原盘菜单顶栏替换了常规控制条，必须另给全屏键；
// - 5m4b74SHhv：媒体服务器流的自动对轴走只裁前 N 分钟的对轴音源，ASR 仍只认整集音源；
// - EUvw-RjUE4：波形视图不再沿用自动对轴的探测上界（片长全程、按段抽，流只拉被请求的段）。
// 这三处都在超大页面 / 控制器里，行为测试要起真播放器，故钉源码接线。
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  final DartSource subtitleSource = DartSource.file(
    'lib/src/pages/implementations/video_fushi/subtitle.part.dart',
  );
  final String subtitle = subtitleSource.code(subtitleSource.unit);
  test('disc input commands report consumption instead of throwing', () {
    final String body = DartSource.file(
      'lib/src/media/video/video_disc_menu.part.dart',
    ).bodyCode('_sendDiscCommand');
    expect(body, contains('isVideoDiscInputCommand(command)'));
    expect(body, contains('runVideoDiscInputCommand(native, command)'));
    expect(body, contains('runCheckedVideoDiscCommand(native, command)'));
    // 未接收与「当前流已不是可导航原盘」在 mpv 那里是同一个 -12：不能只 debugPrint
    // 吞掉，要留进诊断日志；菜单状态由命令后的重采样判定。
    expect(body, contains('ErrorLogService.instance.logDiagnostic('));
    expect(body, isNot(contains('debugPrint(')));
    final int input = body.indexOf('runVideoDiscInputCommand(native, command)');
    final int resample = body.lastIndexOf('_sampleDiscMenu(player, token)');
    expect(resample, greaterThan(input), reason: '命令后必须重采样菜单状态');
  });

  test('the authored-menu chrome carries its own fullscreen button', () {
    final String body = page.bodyCode('_buildDiscMenuChrome');
    expect(body, contains('VideoControlItem.fullscreen'));
    expect(body, contains("'bluray-menu-fullscreen'"));
    expect(body, contains('_toggleVideoFullscreen(ctx)'));
    expect(body, contains('!isMobilePlatform'));
    // 会话控制栏走 FushiFloatingTopBar 的自适应溢出（默认平铺、放不下才收进「⋯」）。
    expect(body, contains('FushiFloatingTopBar('));
    expect(body, isNot(contains('VideoControlBar(')));
    expect(body, isNot(contains('adaptiveOverflow: false')));
  });

  test('waveform and auto-align accept stream audio; ASR does not', () {
    final String shell = page.units.map(page.code).join('\n');
    for (final String start in <String>[
      '_openSubtitleWaveformAlign',
      '_autoAlignSubtitle',
    ]) {
      final String body = page.bodyCode(start);
      expect(
        body,
        isNot(contains('_resolveSubtitleTimingAudio()')),
        reason: start,
      );
      expect(
        body,
        isNot(contains('!_canResolveSubtitleTimingAudio')),
        reason: start,
      );
    }
    // 波形分段：整集音源走整集音源解析（按段 -ss 切），只能读流时走流对轴音源、只拉该段。
    final String waveform = page.bodyCode('_loadSubtitleWaveformSegment');
    // 判据是「本机 / host 现成的整集音源」：`_canResolveSubtitleTimingAudio` 自字幕工作台
    // 起还包含「在线流能把整集音频拉到本机」（转录用），波形若沿用它就会为看一段波形
    // 去拉整集流音频。
    expect(waveform, contains('if (_hasLocalOrHostTimingAudio)'));
    expect(waveform, isNot(contains('_canResolveSubtitleTimingAudio')));
    expect(waveform, contains('_streamAlignAudio'));
    expect(
      page.bodyCode('_extractStreamWaveformSegment'),
      contains('startMs: startMs'),
    );
    expect(
      page.bodyCode('_transcribeVideoSpeech'),
      contains('_resolveSubtitleTimingAudio()'),
    );
    // 流对轴音源与制卡同一判据、同一中继。
    final String fetch = page.bodyCode('_fetchStreamAlignAudio');
    expect(fetch, contains('relayFfmpegRemoteInput('));
    expect(fetch, contains('ffmpegRemoteInputFor(relayed.url)'));
    expect(fetch, contains('httpHeaders: headers'));
    expect(
      page.bodyCode('_streamAlignAudio'),
      allOf(
        contains('videoMiningInputUsesPlaybackRelay('),
        // BUG-6009：与整集音频同一个选源函数，认外挂音轨（miningAudioSource）。
        contains('resolveStreamAlignAudioInput('),
        contains('controller.miningAudioSource'),
      ),
    );
    // 对轴 / 波形不再各自读主流地址：入口只经 _streamAlignAudio。
    expect(subtitle, isNot(contains('_streamAlignAudioSource')));
    expect(
      RegExp(
        r'_canResolveSubtitleAlignAudio\s*\n?\s*\? _loadSubtitleWaveformSegment',
      ).hasMatch(shell),
      isTrue,
    );
    expect(
      RegExp(
        r'_canResolveSubtitleAlignAudio\s*\n?\s*\? _autoAlignSubtitle',
      ).hasMatch(shell),
      isTrue,
    );
  });

  // 拍板台 design-nmv-autosync-epoch：图形字幕 OCR 边识别边发布时，只有首次发布
  // （图形轨 → 文本）算换源；之后的补发走 updateCuesInSameSource，不推进
  // cueSourceEpoch，否则期间跑着的自动对轴会把同一源的结果当过期丢掉。
  test('graphic OCR live re-publish keeps the cue source epoch', () {
    final String body = page.bodyCode('publishLive');
    final int firstPublish = body.indexOf('if (!livePublished) {');
    final int sameSource = body.indexOf(
      'controller.updateCuesInSameSource(live);',
    );
    expect(firstPublish, isNonNegative);
    expect(sameSource, greaterThan(firstPublish));
    expect(
      'controller.setCues(live);'.allMatches(body).length,
      1,
      reason: '只有首次发布用 setCues',
    );
    expect(
      body.indexOf('controller.setCues(live);'),
      lessThan(sameSource),
      reason: 'setCues 只能在首次发布分支里',
    );
  });

  test('auto-align audio, envelope and cue raster share one probe limit', () {
    expect(
      page.bodyCode('_subtitleAlignProbeLimitMs'),
      contains('subtitleAlignProbeLimitMs('),
    );
    expect(
      subtitle.contains('limitMs: kSubtitleAutoAlignProbeLimitMs'),
      isFalse,
    );
    expect(
      page.bodyCode('_fetchStreamAlignAudio'),
      isNot(contains('kSubtitleAutoAlignProbeLimitMs')),
    );
    expect(
      page.bodyCode('_resolveSubtitleAlignAudio'),
      contains('_subtitleAlignProbeLimitMs'),
    );
    // EUvw-RjUE4：波形视图时间窗是片长全程，探测上界只属于自动对轴——波形抽取、
    // 键盘直达弹窗与快速设置面板都不许再拿它截时间窗 / 截包络。
    for (final String start in <String>[
      '_loadSubtitleWaveformSegment',
      '_extractStreamWaveformSegment',
      '_openSubtitleWaveformAlign',
    ]) {
      expect(
        page.bodyCode(start),
        isNot(contains('_subtitleAlignProbeLimitMs')),
        reason: start,
      );
    }
    expect(
      page.bodyCode('_openSubtitleWaveformAlign'),
      contains('subtitleWaveformWindowEndMs('),
    );
    expect(
      page.units.map(page.code).join('\n'),
      isNot(contains('subtitleProbeLimitMs')),
    );
    final DartSource panel = DartSource.file(
      'lib/src/media/video/subtitle_waveform_align_panel.dart',
    );
    expect(panel.code(panel.unit), isNot(contains('probeLimitMs')));
  });
}
