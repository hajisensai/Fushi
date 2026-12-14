// 源码接线守卫（反馈批次 bluray-mediaserver）：
// - BUG-3290：原盘菜单的方向键 / 点击走「是否被原盘接收」的入口，不再把未接收当错误；
// - st-N1qypUF：原盘菜单顶栏替换了常规控制条，必须另给全屏键；
// - 5m4b74SHhv：媒体服务器流的自动对轴走只裁前 N 分钟的对轴音源，ASR 仍只认整集音源；
// - EUvw-RjUE4：波形视图不再沿用自动对轴的探测上界（片长全程、按段抽，流只拉被请求的段）。
// 这三处都在超大页面 / 控制器里，行为测试要起真播放器，故钉源码接线。
import 'dart:io';

import 'package:test/test.dart';

String _read(String path) => File(path).readAsStringSync();

/// [source] 里从 [start] 开始的那个成员（到下一个两空格缩进的成员声明为止）。
String _member(String source, String start) {
  final int at = source.indexOf(start);
  expect(at, isNonNegative, reason: 'missing: $start');
  final RegExp next = RegExp(r'\n  (?:[A-Za-z_<]|///)');
  final Match? end = next.firstMatch(source.substring(at + start.length));
  return end == null
      ? source.substring(at)
      : source.substring(at, at + start.length + end.start);
}

void main() {
  test('disc input commands report consumption instead of throwing', () {
    final String body = _member(
      _read('lib/src/media/video/video_disc_menu.part.dart'),
      'Future<bool> _sendDiscCommand(',
    );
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
    final String body = _member(
      _read('lib/src/pages/implementations/video_fushi/disc_menu.part.dart'),
      'Widget _buildDiscMenuChrome(',
    );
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
    final String subtitle = _read(
      'lib/src/pages/implementations/video_fushi/subtitle.part.dart',
    );
    final String page = _read(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    for (final String start in <String>[
      'Future<void> _openSubtitleWaveformAlign(',
      'Future<int?> _autoAlignSubtitle(',
    ]) {
      final String body = _member(subtitle, start);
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
    final String waveform = _member(
      subtitle,
      'Future<List<double>> _loadSubtitleWaveformSegment(',
    );
    // 判据是「本机 / host 现成的整集音源」：`_canResolveSubtitleTimingAudio` 自字幕工作台
    // 起还包含「在线流能把整集音频拉到本机」（转录用），波形若沿用它就会为看一段波形
    // 去拉整集流音频。
    expect(waveform, contains('if (_hasLocalOrHostTimingAudio)'));
    expect(waveform, isNot(contains('_canResolveSubtitleTimingAudio')));
    expect(waveform, contains('_streamAlignAudio'));
    expect(
      _member(subtitle, 'Future<List<double>> _extractStreamWaveformSegment('),
      contains('startMs: startMs'),
    );
    expect(
      _member(subtitle, 'Future<String?> _transcribeVideoSpeech('),
      contains('_resolveSubtitleTimingAudio()'),
    );
    // 流对轴音源与制卡同一判据、同一中继。
    final String fetch = _member(
      subtitle,
      'Future<String?> _fetchStreamAlignAudio(',
    );
    expect(fetch, contains('relayFfmpegRemoteInput('));
    expect(fetch, contains('ffmpegRemoteInputFor(relayed.url)'));
    expect(fetch, contains('httpHeaders: headers'));
    expect(
      _member(subtitle, 'StreamAlignAudioInput? get _streamAlignAudio'),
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
      ).hasMatch(page),
      isTrue,
    );
    expect(
      RegExp(
        r'_canResolveSubtitleAlignAudio\s*\n?\s*\? _autoAlignSubtitle',
      ).hasMatch(page),
      isTrue,
    );
  });

  // 拍板台 design-nmv-autosync-epoch：图形字幕 OCR 边识别边发布时，只有首次发布
  // （图形轨 → 文本）算换源；之后的补发走 updateCuesInSameSource，不推进
  // cueSourceEpoch，否则期间跑着的自动对轴会把同一源的结果当过期丢掉。
  test('graphic OCR live re-publish keeps the cue source epoch', () {
    final String subtitle = _read(
      'lib/src/pages/implementations/video_fushi/subtitle.part.dart',
    );
    const String start = 'Future<void> publishLive() async {';
    final int at = subtitle.indexOf(start);
    expect(at, isNonNegative);
    final int end = subtitle.indexOf(
      'final List<GraphicSubtitleTextCue>? texts',
      at,
    );
    expect(end, greaterThan(at));
    final String body = subtitle.substring(at, end);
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
    final String subtitle = _read(
      'lib/src/pages/implementations/video_fushi/subtitle.part.dart',
    );
    // 流只拉前 3 分钟：自动对轴的抽音 / -t / cue 栅格化都取同一个 getter，
    // 页面里不许再直接用 20 分钟常量（否则两侧栅格长度不一致、互相关错位）。
    expect(
      _member(subtitle, 'int get _subtitleAlignProbeLimitMs'),
      contains('subtitleAlignProbeLimitMs('),
    );
    expect(
      subtitle.contains('limitMs: kSubtitleAutoAlignProbeLimitMs'),
      isFalse,
    );
    expect(
      _member(subtitle, 'Future<String?> _fetchStreamAlignAudio('),
      isNot(contains('kSubtitleAutoAlignProbeLimitMs')),
    );
    expect(
      _member(
        subtitle,
        'Future<_SubtitleTimingAudio?> _resolveSubtitleAlignAudio(',
      ),
      contains('_subtitleAlignProbeLimitMs'),
    );
    // EUvw-RjUE4：波形视图时间窗是片长全程，探测上界只属于自动对轴——波形抽取、
    // 键盘直达弹窗与快速设置面板都不许再拿它截时间窗 / 截包络。
    for (final String start in <String>[
      'Future<List<double>> _loadSubtitleWaveformSegment(',
      'Future<List<double>> _extractStreamWaveformSegment(',
      'Future<void> _openSubtitleWaveformAlign(',
    ]) {
      expect(
        _member(subtitle, start),
        isNot(contains('_subtitleAlignProbeLimitMs')),
        reason: start,
      );
    }
    expect(
      _member(subtitle, 'Future<void> _openSubtitleWaveformAlign('),
      contains('subtitleWaveformWindowEndMs('),
    );
    final String page = _read(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    expect(page, isNot(contains('subtitleProbeLimitMs')));
    expect(
      _read('lib/src/media/video/subtitle_waveform_align_panel.dart'),
      isNot(contains('probeLimitMs')),
    );
  });
}
