import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/media/video/ffmpeg_watched_run.dart';
import 'package:fushi_engine/media/video/subtitle/plain_subtitle_overlap.dart'
    show debugPlainTextOverlapClampRuns;
import 'package:fushi_engine/media/video/subtitle/subtitle_language_target.dart'
    show SubtitleLanguageTarget;
import 'package:fushi_engine/media/video/video_subtitle_source.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show EmbeddedSubtitleExtractFailure;
import 'package:path/path.dart' as p;

import '../../helpers/unified_ffmpeg.dart';

/// 「持久化值能否按路径直接重放」（原 `isImportedExternalSubtitlePath`）：
/// [SubtitleTrackFile] 且扩展名可解析。
bool replayableSubtitleFile(String? persisted) =>
    switch (SubtitleTrackRef.parse(persisted)) {
      SubtitleTrackFile(:final bool hasParseableExtension) =>
        hasParseableExtension,
      _ => false,
    };

void main() {
  // B（浏览器扩展加载外挂字幕文件）：server 端点把用户上传的 srt/ass/vtt 文本解析成扩展
  // 面板可消费的 cue JSON。纯函数（parseSubtitleContent 无 IO），复用 app 内已测的 parser。
  group('buildParsedSubtitleResponse (extension external subtitle)', () {
    test('SRT → cues {text,startMs,endMs}', () {
      const String srt =
          '1\n'
          '00:00:01,500 --> 00:00:03,500\n'
          '走り出した\n\n'
          '2\n'
          '00:00:04,000 --> 00:00:05,000\n'
          'こんにちは\n';
      final Map<String, dynamic> json = buildParsedSubtitleResponse(
        filename: 'movie.ja.srt',
        content: srt,
      );
      final List<dynamic> cues = json['cues'] as List<dynamic>;
      expect(cues.length, 2);
      expect(cues[0], <String, dynamic>{
        'text': '走り出した',
        'startMs': 1500,
        'endMs': 3500,
      });
      expect((cues[1] as Map<String, dynamic>)['startMs'], 4000);
      expect(json['format'], 'srt');
    });

    test('ASS 也解析（复用 AssParser）', () {
      const String ass =
          '[Events]\n'
          'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n'
          'Dialogue: 0,0:00:02.00,0:00:04.00,Default,,0,0,0,,テスト\n';
      final Map<String, dynamic> json = buildParsedSubtitleResponse(
        filename: 'x.ass',
        content: ass,
      );
      final List<dynamic> cues = json['cues'] as List<dynamic>;
      expect(cues.length, 1);
      expect((cues[0] as Map<String, dynamic>)['text'], 'テスト');
      expect((cues[0] as Map<String, dynamic>)['startMs'], 2000);
    });

    test('不支持的扩展名 → error、不抛', () {
      final Map<String, dynamic> json = buildParsedSubtitleResponse(
        filename: 'notes.txt',
        content: 'x',
      );
      expect(json['error'], 'unsupported');
      expect(json['cues'], isEmpty);
    });
  });

  group('parseSubtitleStreamsFromFfmpegLog', () {
    test('解析龙女仆 S01E01 真实 ffmpeg stderr：2 条字幕轨（eng/ass）', () {
      // 真实 `ffmpeg -i "...S01E01.mkv"` stderr 片段（HEVC + 2 opus 音轨 +
      // 2 条 ass 字幕 + 大量字体附件）。字幕在 #0:3 / #0:4，但相对字幕序号是 0/1。
      const String stderr = '''
Input #0, matroska,webm, from 'S01E01.mkv':
  Metadata:
    encoder         : libebml v1.4.4 + libmatroska v1.7.1
  Duration: 00:24:11.30, start: 0.007000, bitrate: 3500 kb/s
  Stream #0:0: Video: hevc (Main 10), yuv420p10le(tv, bt709), 1920x1080 [SAR 1:1 DAR 16:9], 23.98 fps, 23.98 tbr, 1k tbn, start 0.007000 (default)
  Stream #0:1(eng): Audio: opus, 48000 Hz, 5.1, fltp (default)
  Stream #0:2(jpn): Audio: opus, 48000 Hz, stereo, fltp
  Stream #0:3(eng): Subtitle: ass (ssa) (forced)
  Stream #0:4(eng): Subtitle: ass (ssa) (default)
  Stream #0:5: Attachment: ttf
  Stream #0:6: Attachment: ttf
''';

      final List<EmbeddedSubtitleTrack> tracks =
          parseSubtitleStreamsFromFfmpegLog(stderr);

      expect(tracks, hasLength(2));

      expect(tracks[0].streamIndex, 0);
      expect(tracks[0].language, 'eng');
      expect(tracks[0].codec, 'ass');
      // 该片段字幕 Stream 行后无 Metadata 块 → title 保持 null。
      expect(tracks[0].title, isNull);

      expect(tracks[1].streamIndex, 1);
      expect(tracks[1].language, 'eng');
      expect(tracks[1].codec, 'ass');
      expect(tracks[1].title, isNull);
    });

    test('subrip(srt) 字幕轨 + 多语言 + 无语言括号', () {
      const String stderr = '''
  Stream #0:0: Video: h264
  Stream #0:1(jpn): Audio: aac
  Stream #0:2(jpn): Subtitle: subrip (default)
  Stream #0:3: Subtitle: subrip
  Stream #0:4(eng): Subtitle: hdmv_pgs_subtitle
''';
      final List<EmbeddedSubtitleTrack> tracks =
          parseSubtitleStreamsFromFfmpegLog(stderr);

      expect(tracks, hasLength(3));
      expect(tracks[0].streamIndex, 0);
      expect(tracks[0].language, 'jpn');
      expect(tracks[0].codec, 'subrip');
      // 无语言括号：language 为 null。
      expect(tracks[1].streamIndex, 1);
      expect(tracks[1].language, isNull);
      expect(tracks[1].codec, 'subrip');
      // 图形字幕（pgs）也照样枚举，相对序号继续递增。
      expect(tracks[2].streamIndex, 2);
      expect(tracks[2].codec, 'hdmv_pgs_subtitle');
    });

    test('mp4 mov_text 行含 [0x..] 十六进制流 id（新版 ffmpeg）仍解析', () {
      // 新版 ffmpeg 对 mp4 字幕流多打印一个十六进制流 id：
      //   Stream #0:1[0x2](und): Subtitle: mov_text (tx3g / 0x67337874)
      // 旧正则（#\d+:\d+ 后紧跟可选 (lang)）因这个 [0x2] 整条漏掉
      // → mp4 内封字幕枚举为 0（BUG-071 表面 2/2）。
      const String stderr = '''
  Stream #0:0[0x1](und): Video: h264 (High)
  Stream #0:1[0x2](und): Subtitle: mov_text (tx3g / 0x67337874), 0 kb/s (default)
''';
      final List<EmbeddedSubtitleTrack> tracks =
          parseSubtitleStreamsFromFfmpegLog(stderr);
      expect(tracks, hasLength(1));
      expect(tracks[0].streamIndex, 0);
      expect(tracks[0].language, 'und');
      expect(tracks[0].codec, 'mov_text');
    });

    test('mkv 无 [0x..] 与 mp4 有 [0x..] 混合：两条都解析、相对序号递增', () {
      const String stderr = '''
  Stream #0:2(jpn): Subtitle: subrip
  Stream #0:3[0x4](eng): Subtitle: mov_text
''';
      final List<EmbeddedSubtitleTrack> tracks =
          parseSubtitleStreamsFromFfmpegLog(stderr);
      expect(
        tracks.map((EmbeddedSubtitleTrack t) => t.codec).toList(),
        <String>['subrip', 'mov_text'],
      );
      expect(tracks[0].streamIndex, 0);
      expect(tracks[1].streamIndex, 1);
    });

    test('mkv 轨 Metadata title 提取（龙女仆：Full Subtitles / Signs & Songs）', () {
      // 真实 mkv：每条字幕 Stream 行下方有更深缩进的独立 Metadata 块，
      // `title : <名字>` 才是用户可读的轨名（Stream 行本身只有 lang/codec）。
      const String stderr = '''
  Stream #0:0: Video: hevc (Main 10)
  Stream #0:1(eng): Audio: opus (default)
  Stream #0:2(eng): Subtitle: ass (default)
    Metadata:
      title           : Full Subtitles
  Stream #0:3(eng): Subtitle: ass
    Metadata:
      title           : Signs & Songs
  Stream #0:4: Attachment: ttf
    Metadata:
      filename        : font.ttf
''';
      final List<EmbeddedSubtitleTrack> tracks =
          parseSubtitleStreamsFromFfmpegLog(stderr);
      expect(tracks, hasLength(2));
      expect(tracks[0].streamIndex, 0);
      expect(tracks[0].title, 'Full Subtitles');
      expect(tracks[0].codec, 'ass');
      expect(tracks[1].streamIndex, 1);
      expect(tracks[1].title, 'Signs & Songs');
      // Attachment 轨的 Metadata（filename）不应污染上一条字幕的 title。
    });

    test('无 Metadata title 的字幕轨：title 保持 null（旧行为不变）', () {
      const String stderr = '''
  Stream #0:2(eng): Subtitle: ass (ssa) (forced)
  Stream #0:3(eng): Subtitle: ass (ssa) (default)
''';
      final List<EmbeddedSubtitleTrack> tracks =
          parseSubtitleStreamsFromFfmpegLog(stderr);
      expect(tracks, hasLength(2));
      expect(tracks[0].title, isNull);
      expect(tracks[1].title, isNull);
    });

    test('mp4 容器：handler_name 回退作 title，但 SubtitleHandler 噪声被过滤', () {
      const String stderr = '''
  Stream #0:0[0x1](und): Video: h264 (High)
    Metadata:
      handler_name    : VideoHandler
  Stream #0:1[0x2](eng): Subtitle: mov_text (tx3g)
    Metadata:
      handler_name    : English Forced
  Stream #0:2[0x3](jpn): Subtitle: mov_text (tx3g)
    Metadata:
      handler_name    : SubtitleHandler
''';
      final List<EmbeddedSubtitleTrack> tracks =
          parseSubtitleStreamsFromFfmpegLog(stderr);
      expect(tracks, hasLength(2));
      // 有意义的 handler_name 作 title 回退。
      expect(tracks[0].title, 'English Forced');
      // SubtitleHandler 是容器噪声，过滤后 title 为 null。
      expect(tracks[1].title, isNull);
    });

    test('title 优先于 handler_name（同一轨两者都有时取 title）', () {
      const String stderr = '''
  Stream #0:1(jpn): Subtitle: subrip
    Metadata:
      title           : 日本語字幕
      handler_name    : SubtitleHandler
''';
      final List<EmbeddedSubtitleTrack> tracks =
          parseSubtitleStreamsFromFfmpegLog(stderr);
      expect(tracks, hasLength(1));
      expect(tracks[0].title, '日本語字幕');
    });

    test('无字幕轨返回空列表', () {
      const String stderr = '''
  Stream #0:0: Video: h264
  Stream #0:1: Audio: aac
''';
      expect(parseSubtitleStreamsFromFfmpegLog(stderr), isEmpty);
    });

    test('空字符串返回空列表', () {
      expect(parseSubtitleStreamsFromFfmpegLog(''), isEmpty);
    });
  });

  group('embeddedSubtitleTrackLabel（菜单标签含 title·TODO-844）', () {
    test('有 title：内封 N: lang / title / codec', () {
      expect(
        embeddedSubtitleTrackLabel(
          const EmbeddedSubtitleTrack(
            streamIndex: 0,
            codec: 'ass',
            language: 'eng',
            title: 'Full Subtitles',
          ),
        ),
        '内封 0: eng / Full Subtitles / ass',
      );
    });

    test('无 title：退回旧标签 内封 N: lang / codec（不显示 title）', () {
      expect(
        embeddedSubtitleTrackLabel(
          const EmbeddedSubtitleTrack(
            streamIndex: 1,
            codec: 'subrip',
            language: 'jpn',
          ),
        ),
        '内封 1: jpn / subrip',
      );
    });

    test('无 language 有 title：内封 N: title / codec', () {
      expect(
        embeddedSubtitleTrackLabel(
          const EmbeddedSubtitleTrack(
            streamIndex: 2,
            codec: 'ass',
            title: 'Signs & Songs',
          ),
        ),
        '内封 2: Signs & Songs / ass',
      );
    });

    test('lang/title 全缺省：内封 N: codec', () {
      expect(
        embeddedSubtitleTrackLabel(
          const EmbeddedSubtitleTrack(streamIndex: 3, codec: 'mov_text'),
        ),
        '内封 3: mov_text',
      );
    });
  });

  group('subtitleParserForExtension（格式路由覆盖 srt/ass/ssa/vtt）', () {
    test('.srt → srt', () {
      expect(subtitleFormatForPath('/x/a.srt'), SubtitleFormat.srt);
      expect(subtitleFormatForPath('/x/a.JA.SRT'), SubtitleFormat.srt);
    });
    test('.ass / .ssa → ass', () {
      expect(subtitleFormatForPath('/x/a.ass'), SubtitleFormat.ass);
      expect(subtitleFormatForPath('/x/a.ssa'), SubtitleFormat.ass);
    });
    test('.vtt → vtt', () {
      expect(subtitleFormatForPath('/x/a.vtt'), SubtitleFormat.vtt);
    });
    test('未知扩展名 → null', () {
      expect(subtitleFormatForPath('/x/a.txt'), isNull);
    });
  });

  group('subtitleFormatForCodec（内嵌轨 codec → 解析格式）', () {
    test('ass / ssa → ass', () {
      expect(subtitleFormatForCodec('ass'), SubtitleFormat.ass);
      expect(subtitleFormatForCodec('ssa'), SubtitleFormat.ass);
    });
    test('subrip / srt → srt', () {
      expect(subtitleFormatForCodec('subrip'), SubtitleFormat.srt);
      expect(subtitleFormatForCodec('srt'), SubtitleFormat.srt);
    });
    test('webvtt / vtt → vtt', () {
      expect(subtitleFormatForCodec('webvtt'), SubtitleFormat.vtt);
      expect(subtitleFormatForCodec('vtt'), SubtitleFormat.vtt);
    });
    test('图形字幕 codec → null（无法转文本 cue）', () {
      expect(subtitleFormatForCodec('hdmv_pgs_subtitle'), isNull);
      expect(subtitleFormatForCodec('dvd_subtitle'), isNull);
    });
    test('更多图形字幕 codec 也 → null（位图，需 OCR）', () {
      expect(subtitleFormatForCodec('dvb_subtitle'), isNull);
      expect(subtitleFormatForCodec('xsub'), isNull);
      expect(subtitleFormatForCodec('pgssub'), isNull);
    });
    test('mov_text / tx3g / text（mp4 文本字幕）→ srt（经 ffmpeg 转码，BUG-071）', () {
      expect(subtitleFormatForCodec('mov_text'), SubtitleFormat.srt);
      expect(subtitleFormatForCodec('tx3g'), SubtitleFormat.srt);
      expect(subtitleFormatForCodec('text'), SubtitleFormat.srt);
    });
    test('未知文本 codec 默认按 srt 处理（fail-open；真图形轨由 ffmpeg 转码失败兜底空）', () {
      expect(subtitleFormatForCodec('microdvd'), SubtitleFormat.srt);
      expect(subtitleFormatForCodec('subviewer'), SubtitleFormat.srt);
    });
  });

  group('parseSubtitleContent（按格式路由到对应 parser）', () {
    const String bookUid = 'video_book_x://book/1';

    test('srt 内容路由到 SrtParser', () {
      const String srt = '''
1
00:00:01,000 --> 00:00:03,000
こんにちは
''';
      final cues = parseSubtitleContent(
        SubtitleFormat.srt,
        content: srt,
        bookUid: bookUid,
      );
      expect(cues, hasLength(1));
      expect(cues.first.text, 'こんにちは');
    });

    test('ass 内容路由到 AssParser', () {
      const String ass = '''
[Script Info]
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,おはよう
''';
      final cues = parseSubtitleContent(
        SubtitleFormat.ass,
        content: ass,
        bookUid: bookUid,
      );
      expect(cues, hasLength(1));
      expect(cues.first.text, 'おはよう');
    });

    test('vtt 内容路由到 VttParser', () {
      const String vtt = '''
WEBVTT

00:00:01.000 --> 00:00:03.000
さようなら
''';
      final cues = parseSubtitleContent(
        SubtitleFormat.vtt,
        content: vtt,
        bookUid: bookUid,
      );
      expect(cues, hasLength(1));
      expect(cues.first.text, 'さようなら');
    });
  });

  // 拍板台 0jnNr_P5Rd：重叠的 srt 在 overlay 槽位里一句贴底一句在上、换句就跳。
  // 纯文本字幕解析时把部分重叠收到下一句开始；ASS / 同起点 / 完整包住的不动。
  group('纯文本字幕重叠收口（0jnNr_P5Rd）', () {
    const String bookUid = 'video_book_x://book/overlap';
    const String rollingSrt = '''
1
00:00:01,000 --> 00:00:04,500
dal canto suo ha toccato con mano le

2
00:00:03,000 --> 00:00:06,500
potenzialità di quella bevanda e gli

3
00:00:05,000 --> 00:00:08,000
vende il sogno
''';

    List<(int, int)> spans(List<AudioCue> cues) => <(int, int)>[
      for (final AudioCue c in cues) (c.startMs, c.endMs),
    ];

    test('srt 部分重叠：前一句收到下一句开始，最后一句不动', () {
      final List<AudioCue> cues = parseSubtitleContent(
        SubtitleFormat.srt,
        content: rollingSrt,
        bookUid: bookUid,
      );
      expect(spans(cues), <(int, int)>[
        (1000, 3000),
        (3000, 5000),
        (5000, 8000),
      ]);
    });

    test('async 路径同语义（播放器外挂 / 内封都走这里）', () async {
      final List<AudioCue> cues = await parseSubtitleContentAsync(
        SubtitleFormat.srt,
        content: rollingSrt,
        bookUid: bookUid,
      );
      expect(spans(cues), <(int, int)>[
        (1000, 3000),
        (3000, 5000),
        (5000, 8000),
      ]);
    });

    test('vtt 部分重叠同样收口', () async {
      const String vtt = '''
WEBVTT

00:00:01.000 --> 00:00:04.000
一句目

00:00:02.000 --> 00:00:05.000
二句目
''';
      for (final List<AudioCue> cues in <List<AudioCue>>[
        parseSubtitleContent(
          SubtitleFormat.vtt,
          content: vtt,
          bookUid: bookUid,
        ),
        await parseSubtitleContentAsync(
          SubtitleFormat.vtt,
          content: vtt,
          bookUid: bookUid,
        ),
      ]) {
        expect(spans(cues), <(int, int)>[(1000, 2000), (2000, 5000)]);
      }
    });

    test('完整包住（长注释 + 中间对白）与同起点并列不收口', () {
      const String srt = '''
1
00:00:00,000 --> 00:00:10,000
【注】招牌

2
00:00:02,000 --> 00:00:04,000
台词一

3
00:00:20,000 --> 00:00:23,000
甲：同时开口

4
00:00:20,000 --> 00:00:22,000
乙：同时开口
''';
      final List<AudioCue> cues = parseSubtitleContent(
        SubtitleFormat.srt,
        content: srt,
        bookUid: bookUid,
      );
      expect(spans(cues), <(int, int)>[
        (0, 10000),
        (2000, 4000),
        (20000, 23000),
        (20000, 22000),
      ]);
    });

    test('ASS 的重叠原样保留', () {
      const String ass = '''
[Script Info]
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:04.00,Default,,0,0,0,,一句目
Dialogue: 0,0:00:02.00,0:00:05.00,Default,,0,0,0,,二句目
''';
      final List<AudioCue> cues = parseSubtitleContent(
        SubtitleFormat.ass,
        content: ass,
        bookUid: bookUid,
      );
      expect(spans(cues), <(int, int)>[(1000, 4000), (2000, 5000)]);
    });
  });

  group('parseSubtitleContentAsync (TODO-475 async parser route)', () {
    const String bookUid = 'video_book_x://book/async';

    test(
      'routes small vtt content through the async parser entry point',
      () async {
        const String vtt = '''
WEBVTT

00:00:01.000 --> 00:00:03.000
hello async vtt
''';

        final List<AudioCue> cues = await parseSubtitleContentAsync(
          SubtitleFormat.vtt,
          content: vtt,
          bookUid: bookUid,
        );

        expect(cues, hasLength(1));
        expect(cues.single.bookKey, bookUid);
        expect(cues.single.text, 'hello async vtt');
      },
    );

    test('parses large srt content through the async entry point', () async {
      final String srt = _largeSrt(cueCount: 5000);
      expect(
        srt.length,
        greaterThan(1024 * 1024),
        reason: 'The large-content path should be exercised.',
      );

      final List<AudioCue> cues = await parseSubtitleContentAsync(
        SubtitleFormat.srt,
        content: srt,
        bookUid: bookUid,
      );

      expect(cues, hasLength(5000));
      expect(cues.first.text, startsWith('large async srt cue 0'));
      expect(cues.last.text, startsWith('large async srt cue 4999'));
    });

    test('parses large ass content through the async entry point', () async {
      final String ass = _largeAss(cueCount: 5000);
      expect(
        ass.length,
        greaterThan(1024 * 1024),
        reason: 'The large-content path should be exercised.',
      );

      final List<AudioCue> cues = await parseSubtitleContentAsync(
        SubtitleFormat.ass,
        content: ass,
        bookUid: bookUid,
      );

      expect(cues, hasLength(5000));
      expect(cues.first.text, startsWith('large async ass cue 0'));
      expect(cues.last.text, startsWith('large async ass cue 4999'));
    });

    test('parses large vtt content through the async entry point', () async {
      final String vtt = _largeVtt(cueCount: 5000);
      expect(
        vtt.length,
        greaterThan(1024 * 1024),
        reason: 'The large-content path should be exercised.',
      );

      final List<AudioCue> cues = await parseSubtitleContentAsync(
        SubtitleFormat.vtt,
        content: vtt,
        bookUid: bookUid,
      );

      expect(cues, hasLength(5000));
      expect(cues.first.text, startsWith('large async cue 0'));
      expect(cues.last.text, startsWith('large async cue 4999'));
    });

    test('large-content threshold counts UTF-8 bytes, not Dart characters', () {
      final String cjkSubtitle =
          '字幕' * ((SrtParser.largeContentComputeThreshold ~/ 6) + 1);

      expect(
        cjkSubtitle.length,
        lessThan(1024 * 1024),
        reason: 'CJK files can be byte-large while char-count-small.',
      );
      expect(
        SrtParser.utf8ContentByteLength(cjkSubtitle),
        greaterThan(SrtParser.largeContentComputeThreshold),
      );
      expect(SrtParser.shouldParseInIsolate(cjkSubtitle), isTrue);
      expect(AssParser.shouldParseInIsolate(cjkSubtitle), isTrue);
      expect(VttParser.shouldParseInIsolate(cjkSubtitle), isTrue);
    });

    // HBK-AUDIT-012：大字幕轨的整轨后处理（复制 + 排序 + 重叠收口）必须和解析同在
    // 后台任务里做完；调用方 isolate（播放器页面 = UI isolate）只收结果。收口计数是
    // isolate 局部的静态量，落在调用方就会 +1。
    for (final SubtitleFormat format in <SubtitleFormat>[
      SubtitleFormat.srt,
      SubtitleFormat.vtt,
    ]) {
      test(
        'large ${format.name}: overlap clamp runs inside the background parse '
        'task, not on the caller isolate',
        () async {
          final String content = _largeOverlappingPlainText(
            format,
            cueCount: 3000,
          );
          expect(SrtParser.shouldParseInIsolate(content), isTrue);
          debugPlainTextOverlapClampRuns = 0;

          final List<AudioCue> cues = await parseSubtitleContentAsync(
            format,
            content: content,
            bookUid: bookUid,
          );

          expect(debugPlainTextOverlapClampRuns, 0);
          expect(cues, hasLength(3000));
          // 收口语义不变：每句（倒序写入，所以先按起点排）尾巴收到下一句开头，末句不动。
          final List<AudioCue> byStart = List<AudioCue>.of(cues)
            ..sort((AudioCue a, AudioCue b) => a.startMs.compareTo(b.startMs));
          for (int i = 0; i < byStart.length - 1; i++) {
            expect(byStart[i].endMs, byStart[i + 1].startMs);
          }
          expect(byStart.last.endMs, byStart.last.startMs + 1500);
        },
      );
    }

    test('small content still clamps synchronously on the caller', () async {
      debugPlainTextOverlapClampRuns = 0;
      final List<AudioCue> cues = await parseSubtitleContentAsync(
        SubtitleFormat.srt,
        content: _largeOverlappingPlainText(SubtitleFormat.srt, cueCount: 3),
        bookUid: bookUid,
      );
      expect(debugPlainTextOverlapClampRuns, 1);
      expect(cues.map((AudioCue c) => c.endMs), <int>[3500, 2000, 1000]);
    });

    test('video subtitle load paths await the async parser entry point', () {
      // 实现已搬进引擎包（cwd 仍是 fushi/，所以要往上一级）。写死旧路径的后果
      // 是 PathNotFoundException——硬红，不会伪装成通过。
      final String source = File(
        p.join(
          Directory.current.path,
          '..',
          'packages',
          'fushi_engine',
          'lib',
          'media',
          'video',
          'video_subtitle_source.dart',
        ),
      ).readAsStringSync();

      // BUG-1490 起「读文件 + 解析」抽成共享的 _readAndParse（为的是把失败原因
      // 分成 fileUnreadable / parseFailed 两类）。TODO-475 的意图不变：视频字幕
      // 加载路径必须经**异步** parser 入口（大文件走 isolate），不能退回同步
      // parseString。所以这里既钉共享尾段用异步入口，也钉两个 loader 都必须经它
      // ——否则谁绕过去自己 readAsString + 同步解析，本守卫照样红。
      expect(
        _functionBody(source, 'Future<SubtitleCueLoadResult> _readAndParse'),
        contains('await parseSubtitleContentAsync('),
      );
      expect(
        _functionBody(
          source,
          'Future<SubtitleCueLoadResult> _loadEmbeddedCuesNow',
        ),
        contains('_readAndParse('),
      );
      expect(
        _functionBody(
          source,
          'Future<SubtitleCueLoadResult> loadExternalSubtitleCueResult',
        ),
        contains('_readAndParse('),
      );
    });
  });

  group('SubtitleSource', () {
    test('内嵌源序列化为 embedded:<n>，外挂源序列化为 path', () {
      const SubtitleSource embedded = SubtitleSource.embedded(
        streamIndex: 1,
        label: '内嵌 1: eng / ass',
        language: 'eng',
        codec: 'ass',
      );
      expect(embedded.toPersistedValue(), 'embedded:1');
      expect(embedded.isEmbedded, isTrue);

      const SubtitleSource external = SubtitleSource.external(
        externalPath: r'D:\v\a.ja.srt',
        label: 'a.ja.srt',
      );
      expect(external.toPersistedValue(), r'D:\v\a.ja.srt');
      expect(external.isEmbedded, isFalse);
    });

    test('matchesPersisted 区分内嵌/外挂当前选中', () {
      const SubtitleSource embedded = SubtitleSource.embedded(
        streamIndex: 1,
        label: 'x',
      );
      expect(embedded.matchesPersisted('embedded:1'), isTrue);
      expect(embedded.matchesPersisted('embedded:0'), isFalse);
      expect(embedded.matchesPersisted(r'D:\v\a.srt'), isFalse);

      const SubtitleSource external = SubtitleSource.external(
        externalPath: r'D:\v\a.srt',
        label: 'a.srt',
      );
      expect(external.matchesPersisted(r'D:\v\a.srt'), isTrue);
      expect(external.matchesPersisted('embedded:1'), isFalse);
    });

    test('isGraphicEmbedded：图形内封轨 true，文本/外挂 false（BUG-122）', () {
      // 图形（位图）内嵌轨：codec 无文本格式映射 → 不能转 cue → 交 libmpv 画面渲染。
      const SubtitleSource pgs = SubtitleSource.embedded(
        streamIndex: 0,
        label: '内封 0: jpn / hdmv_pgs_subtitle',
        codec: 'hdmv_pgs_subtitle',
      );
      expect(pgs.isGraphicEmbedded, isTrue);
      expect(
        const SubtitleSource.embedded(
          streamIndex: 1,
          label: 'x',
          codec: 'dvd_subtitle',
        ).isGraphicEmbedded,
        isTrue,
      );

      // 文本内嵌轨（ass/subrip/mov_text）：能转 cue → 不是图形轨。
      expect(
        const SubtitleSource.embedded(
          streamIndex: 0,
          label: 'x',
          codec: 'ass',
        ).isGraphicEmbedded,
        isFalse,
      );
      expect(
        const SubtitleSource.embedded(
          streamIndex: 0,
          label: 'x',
          codec: 'subrip',
        ).isGraphicEmbedded,
        isFalse,
      );
      expect(
        const SubtitleSource.embedded(
          streamIndex: 0,
          label: 'x',
          codec: 'mov_text',
        ).isGraphicEmbedded,
        isFalse,
      );

      // 未知/空 codec：fail-open 当文本（subtitleFormatForCodec→srt）→ 非图形。
      expect(
        const SubtitleSource.embedded(
          streamIndex: 0,
          label: 'x',
        ).isGraphicEmbedded,
        isFalse,
      );

      // 外挂源恒非图形（codec 永远 null，但 isEmbedded=false 先短路）。
      expect(
        const SubtitleSource.external(
          externalPath: r'D:\v\a.srt',
          label: 'a',
        ).isGraphicEmbedded,
        isFalse,
      );
    });
  });

  group('firstSubtitlePath', () {
    test('从混合路径里挑第一个受支持字幕', () {
      expect(
        firstSubtitlePath(<String>[
          r'C:\v\EP01.mkv',
          r'C:\v\EP01.ja.srt',
          r'C:\v\cover.jpg',
        ]),
        r'C:\v\EP01.ja.srt',
      );
    });

    test('支持 srt/ass/ssa/vtt 四类，大小写不敏感', () {
      expect(firstSubtitlePath(<String>['/a/x.Srt']), '/a/x.Srt');
      expect(firstSubtitlePath(<String>['/a/x.ASS']), '/a/x.ASS');
      expect(firstSubtitlePath(<String>['/a/x.Ssa']), '/a/x.Ssa');
      expect(firstSubtitlePath(<String>['/a/x.VTT']), '/a/x.VTT');
    });

    test('无受支持字幕返回 null', () {
      expect(
        firstSubtitlePath(<String>['/a/v.mp4', '/a/n.txt', '/a/i.png']),
        isNull,
      );
    });

    test('空列表返回 null', () {
      expect(firstSubtitlePath(const <String>[]), isNull);
    });
  });

  group('embeddedSubtitleCacheKey（BUG-104 缓存键）', () {
    test('同名+同尺寸+同 mtime → 同键（命中缓存）', () {
      expect(
        embeddedSubtitleCacheKey('movie', 27000000000, 1700000000000),
        embeddedSubtitleCacheKey('movie', 27000000000, 1700000000000),
      );
    });

    test('文件被原地替换（尺寸或 mtime 变）→ 键变（不吃旧缓存）', () {
      final String base = embeddedSubtitleCacheKey('movie', 1000, 111);
      expect(embeddedSubtitleCacheKey('movie', 2000, 111), isNot(base));
      expect(embeddedSubtitleCacheKey('movie', 1000, 222), isNot(base));
    });

    test('基名里的非法目录字符折叠为下划线', () {
      final String key = embeddedSubtitleCacheKey(
        'My Movie:S01 (BD)/x',
        10,
        20,
      );
      expect(key, isNot(contains(' ')));
      expect(key, isNot(contains(':')));
      expect(key, isNot(contains('/')));
      expect(key, isNot(contains('(')));
      expect(key, startsWith('My_Movie_S01_'));
      expect(key, endsWith('_10_20'));
    });
  });

  group('subtitleExtractTimeoutForBytes（BUG-104 超时按体积放宽）', () {
    test('小文件取 ~60s 下限（不再是固定 30s 静默失败）', () {
      expect(subtitleExtractTimeoutForBytes(0).inSeconds, 60);
      // 100MB ≈ 0.1GB → 60 + 0.1*8 ≈ 61s，紧贴下限、远超旧 30s。
      final int small = subtitleExtractTimeoutForBytes(
        100 * 1024 * 1024,
      ).inSeconds;
      expect(small, inInclusiveRange(60, 61));
      expect(small, greaterThan(30));
    });

    test('27GB REMUX 远超旧 30s（实测单趟 demux ~20s，给足裕量）', () {
      const int gb27 = 27 * 1024 * 1024 * 1024;
      final int seconds = subtitleExtractTimeoutForBytes(gb27).inSeconds;
      // 60 + 27*8 = 276s。
      expect(seconds, 276);
      expect(seconds, greaterThan(30));
    });

    test('超大文件夹紧到 1200s 上限', () {
      const int gb1000 = 1000 * 1024 * 1024 * 1024;
      expect(subtitleExtractTimeoutForBytes(gb1000).inSeconds, 1200);
    });

    test('随体积单调不减', () {
      final int t1 = subtitleExtractTimeoutForBytes(
        5 * 1024 * 1024 * 1024,
      ).inSeconds;
      final int t2 = subtitleExtractTimeoutForBytes(
        50 * 1024 * 1024 * 1024,
      ).inSeconds;
      expect(t2, greaterThanOrEqualTo(t1));
    });
  });

  group('replayableSubtitleFile (BUG-132)', () {
    test('app 文档目录里的导入字幕路径 → true（应直接按路径恢复）', () {
      expect(
        replayableSubtitleFile(
          '/data/app/docs/video_subtitles/Show S01E01.ja.srt',
        ),
        isTrue,
      );
      expect(
        replayableSubtitleFile('C:/docs/video_subtitles/movie.ass'),
        isTrue,
      );
    });

    test('内嵌轨指针 embedded:<n> → false（不按路径恢复，走内封枚举）', () {
      expect(replayableSubtitleFile('embedded:0'), isFalse);
      expect(replayableSubtitleFile('embedded:3'), isFalse);
    });

    test('空 / 非字幕扩展名 → false', () {
      expect(replayableSubtitleFile(''), isFalse);
      expect(replayableSubtitleFile('/x/video.mkv'), isFalse);
      expect(replayableSubtitleFile('/x/cover.png'), isFalse);
    });

    test('四种受支持字幕扩展名都识别（大小写不敏感）', () {
      for (final String ext in <String>['srt', 'ass', 'ssa', 'vtt']) {
        expect(replayableSubtitleFile('/d/sub.$ext'), isTrue, reason: ext);
        expect(
          replayableSubtitleFile('/d/SUB.${ext.toUpperCase()}'),
          isTrue,
          reason: ext,
        );
      }
    });
  });

  group('includeCurrentPersistedSubtitleForMenu (TODO-016)', () {
    late Directory tempDir;
    late File video;
    late File imported;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('fushi_todo016_menu_');
      video = File(p.join(tempDir.path, 'Miss Kobayashi S01E01.mkv'))
        ..writeAsStringSync('fake video bytes');
      imported =
          File(
              p.join(
                tempDir.path,
                'video_subtitles',
                'todo016-imported-reentry.srt',
              ),
            )
            ..createSync(recursive: true)
            ..writeAsStringSync('''
1
00:00:00,000 --> 00:00:01,000
TODO016 imported subtitle survives reopen.
''');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'uses already loaded cues as evidence for the current persisted source',
      () async {
        final List<SubtitleSource>
        sources = await includeCurrentPersistedSubtitleForMenu(
          const <SubtitleSource>[
            SubtitleSource.embedded(streamIndex: 0, label: '内封 0: eng / ass'),
          ],
          videoPath: video.path,
          bookUid: 'video/todo016',
          currentSubtitleSource: imported.path,
          currentCues: <AudioCue>[
            _cue('video/todo016', 'TODO016 imported subtitle survives reopen.'),
          ],
          loadCues: (_, __, ___) {
            fail('已有 DB cues 时菜单不应再因为二次解析失败隐藏当前持久化字幕源');
          },
        );

        expect(sources.map((SubtitleSource s) => s.label).toList(), <String>[
          'todo016-imported-reentry.srt',
          '内封 0: eng / ass',
        ]);
      },
    );

    test(
      'parses the current persisted source when no cues are loaded',
      () async {
        final List<SubtitleSource> sources =
            await includeCurrentPersistedSubtitleForMenu(
              const <SubtitleSource>[],
              videoPath: video.path,
              bookUid: 'video/todo016',
              currentSubtitleSource: imported.path,
            );

        expect(sources, hasLength(1));
        expect(sources.single.externalPath, imported.path);
      },
    );

    test('dedupes an existing source for the same canonical path', () async {
      final List<SubtitleSource> sources =
          await includeCurrentPersistedSubtitleForMenu(
            <SubtitleSource>[
              SubtitleSource.external(
                externalPath: p.normalize(imported.path),
                label: 'already-listed.srt',
              ),
            ],
            videoPath: video.path,
            bookUid: 'video/todo016',
            currentSubtitleSource: imported.path,
            currentCues: <AudioCue>[_cue('video/todo016', 'already loaded')],
          );

      expect(sources, hasLength(1));
      expect(sources.single.label, 'already-listed.srt');
    });

    // BUG-2094：只被选作**副**字幕的导入档也必须有一行。此前菜单只补主字幕那条
    // 持久化指针，重开视频后（本会话登记的导入档已按视频源作用域清空、枚举又永远
    // 看不到 video_subtitles/）副字幕那个档在列表里彻底消失，而它的 cue 仍从库里
    // 重放——「副字幕没了，但视频里还在显示」。
    test(
      'lists an import that is only used as the secondary subtitle',
      () async {
        final List<SubtitleSource> sources =
            await includeCurrentPersistedSubtitleForMenu(
              const <SubtitleSource>[
                SubtitleSource.embedded(
                  streamIndex: 0,
                  label: '内封 0: jpn / ass',
                ),
              ],
              videoPath: video.path,
              bookUid: 'video/todo016',
              currentSubtitleSource: 'embedded:0',
              currentSecondarySubtitleSource: imported.path,
              currentSecondaryCues: <AudioCue>[
                _cue('video/todo016', 'secondary line'),
              ],
              loadCues: (_, __, ___) {
                fail('已有副字幕 cues 时不应再二次解析');
              },
            );

        expect(sources.map((SubtitleSource s) => s.label).toList(), <String>[
          'todo016-imported-reentry.srt',
          '内封 0: jpn / ass',
        ]);
      },
    );

    test('lists both persisted imports with the primary one first', () async {
      final File secondaryImported =
          File(p.join(tempDir.path, 'video_subtitles', 'todo016-secondary.srt'))
            ..createSync(recursive: true)
            ..writeAsStringSync('''
1
00:00:00,000 --> 00:00:01,000
BUG-2094 secondary import.
''');

      final List<SubtitleSource> sources =
          await includeCurrentPersistedSubtitleForMenu(
            const <SubtitleSource>[
              SubtitleSource.embedded(streamIndex: 0, label: '内封 0: jpn / ass'),
            ],
            videoPath: video.path,
            bookUid: 'video/todo016',
            currentSubtitleSource: imported.path,
            currentCues: <AudioCue>[_cue('video/todo016', 'primary line')],
            currentSecondarySubtitleSource: secondaryImported.path,
            currentSecondaryCues: <AudioCue>[
              _cue('video/todo016', 'secondary line'),
            ],
          );

      expect(sources.map((SubtitleSource s) => s.label).toList(), <String>[
        'todo016-imported-reentry.srt',
        'todo016-secondary.srt',
        '内封 0: jpn / ass',
      ]);
    });

    test(
      'lists a single row when primary and secondary share one file',
      () async {
        final List<SubtitleSource> sources =
            await includeCurrentPersistedSubtitleForMenu(
              const <SubtitleSource>[],
              videoPath: video.path,
              bookUid: 'video/todo016',
              currentSubtitleSource: imported.path,
              currentCues: <AudioCue>[_cue('video/todo016', 'primary line')],
              currentSecondarySubtitleSource: p.normalize(imported.path),
              currentSecondaryCues: <AudioCue>[
                _cue('video/todo016', 'secondary line'),
              ],
            );

        expect(sources, hasLength(1));
        expect(sources.single.externalPath, imported.path);
      },
    );
  });

  group('embedded subtitle cache prewarm (TODO-011)', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('fushi_vsub_prewarm_');
    });

    tearDown(() {
      setFfmpegBackendForTesting(null);
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'prewarm extracts all text embedded subtitles without parsing cues',
      () async {
        final File video = File(p.join(tempDir.path, 'movie.mkv'))
          ..writeAsStringSync('fake video bytes');
        final _FakeFfmpegBackend backend = _FakeFfmpegBackend();
        setFfmpegBackendForTesting(backend);

        await prewarmEmbeddedSubtitleCache(video.path);

        expect(backend.probeCount, 1);
        expect(backend.extractCount, 1);
        expect(backend.extractedSubtitleIndices, <int>[0, 1]);
        final Directory cacheDir = await embeddedSubtitleCacheDir(video.path);
        expect(File(p.join(cacheDir.path, 'sub_0.srt')).existsSync(), isTrue);
        expect(File(p.join(cacheDir.path, 'sub_1.ass')).existsSync(), isTrue);
        expect(
          File(p.join(cacheDir.path, 'sub_2.srt')).existsSync(),
          isFalse,
          reason:
              'PGS/image subtitles must not be prewarmed into text overlay.',
        );
      },
    );

    test('manual switch reuses a pending background extraction', () async {
      final File video = File(p.join(tempDir.path, 'pending.mkv'))
        ..writeAsStringSync('fake video bytes');
      final _FakeFfmpegBackend backend = _FakeFfmpegBackend.blockingExtract();
      setFfmpegBackendForTesting(backend);

      final Future<void> prewarm = prewarmEmbeddedSubtitleCache(video.path);
      await backend.extractStarted.future;

      final Future<List<AudioCue>> manualLoad = loadCuesForSource(
        const SubtitleSource.embedded(
          streamIndex: 0,
          label: '内封 0: jpn / subrip',
          language: 'jpn',
          codec: 'subrip',
        ),
        video.path,
        'video_book_x://book/pending',
      );

      await Future<void>.delayed(Duration.zero);
      expect(
        backend.extractCount,
        1,
        reason: 'manual switch should await the pending prewarm task.',
      );

      backend.completeExtract();
      await prewarm;
      final List<AudioCue> cues = await manualLoad;

      expect(backend.extractCount, 1);
      expect(cues, isNotEmpty);
    });

    test(
      'two playlist episode prewarms keep separate caches for later switches',
      () async {
        final File first = File(p.join(tempDir.path, 'episode1.mkv'))
          ..writeAsStringSync('fake episode 1 bytes');
        final File second = File(p.join(tempDir.path, 'episode2.mkv'))
          ..writeAsStringSync('fake episode 2 bytes');
        final _FakeFfmpegBackend backend = _FakeFfmpegBackend();
        setFfmpegBackendForTesting(backend);

        await prewarmEmbeddedSubtitleCache(first.path);
        await prewarmEmbeddedSubtitleCache(second.path);

        expect(backend.extractCount, 2);
        expect(
          File(
            p.join(
              (await embeddedSubtitleCacheDir(first.path)).path,
              'sub_0.srt',
            ),
          ).existsSync(),
          isTrue,
        );
        expect(
          File(
            p.join(
              (await embeddedSubtitleCacheDir(second.path)).path,
              'sub_0.srt',
            ),
          ).existsSync(),
          isTrue,
        );

        final List<AudioCue> secondCues = await loadCuesForSource(
          const SubtitleSource.embedded(
            streamIndex: 0,
            label: '内封 0: jpn / subrip',
            language: 'jpn',
            codec: 'subrip',
          ),
          second.path,
          'video_book_x://book/episode2',
        );

        expect(secondCues, isNotEmpty);
        expect(
          backend.extractCount,
          2,
          reason: 'manual switch for prewarmed next episode must hit cache',
        );
      },
    );

    test(
      'transient (timeout) prewarm failure clears in-flight state so manual '
      'selection retries (BUG-863: timeouts are NOT negatively cached)',
      () async {
        final File video = File(p.join(tempDir.path, 'broken.mkv'))
          ..writeAsStringSync('fake video bytes');
        // returnCode null == ffmpeg timed out (SIGKILL) — transient, retryable.
        final _FakeFfmpegBackend backend = _FakeFfmpegBackend(
          extractReturnCode: null,
          writeOutputs: false,
        );
        setFfmpegBackendForTesting(backend);

        await prewarmEmbeddedSubtitleCache(video.path);
        final int afterPrewarm = backend.extractCount;
        expect(afterPrewarm, greaterThan(0));

        final List<AudioCue> cues = await loadCuesForSource(
          const SubtitleSource.embedded(
            streamIndex: 0,
            label: '内封 0: jpn / subrip',
            language: 'jpn',
            codec: 'subrip',
          ),
          video.path,
          'video_book_x://book/broken',
        );

        expect(cues, isEmpty);
        // A timeout leaves no `.unsupported` sentinel, and the failed prewarm
        // cleared the in-flight future, so manual selection re-attempts.
        expect(
          backend.extractCount,
          greaterThan(afterPrewarm),
          reason:
              'transient prewarm failure must clear in-flight state so a '
              'later manual selection can retry.',
        );
      },
    );

    test('definitive prewarm failure is negatively cached — manual selection '
        'does not re-read the container (BUG-863)', () async {
      final File video = File(p.join(tempDir.path, 'exotic.mkv'))
        ..writeAsStringSync('fake video bytes');
      // Non-zero, non-timeout exit == ffmpeg definitively rejected the track
      // (a codec the bundled build can't decode).
      final _FakeFfmpegBackend backend = _FakeFfmpegBackend(
        extractReturnCode: 1,
        writeOutputs: false,
      );
      setFfmpegBackendForTesting(backend);

      await prewarmEmbeddedSubtitleCache(video.path);
      final int afterPrewarm = backend.extractCount;
      expect(
        afterPrewarm,
        greaterThan(0),
        reason: 'prewarm probes + attempts (batch + per-track fallback).',
      );

      final List<AudioCue> cues = await loadCuesForSource(
        const SubtitleSource.embedded(
          streamIndex: 0,
          label: '内封 0: jpn / subrip',
          language: 'jpn',
          codec: 'subrip',
        ),
        video.path,
        'video_book_x://book/exotic',
      );

      expect(cues, isEmpty);
      // The undecodable tracks were sentinel-ed, so the manual path skips them
      // instead of re-reading the whole container and re-logging.
      expect(
        backend.extractCount,
        afterPrewarm,
        reason: 'a definitively-rejected track must not be re-extracted.',
      );
    });
  });

  group('listEmbeddedSubtitleTracks 超时 size-scaled（BUG-303 / TODO-412）', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('fushi_vsub_enum_');
    });

    tearDown(() {
      setFfmpegBackendForTesting(null);
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('真实 BanG Dream S01E01 ffmpeg -i 日志（1 条 ass + attachment 流 + '
        '"Could not find codec parameters" 警告）枚举出 1 条字幕', () {
      // 本机对真文件 `ffmpeg -hide_banner -i` 的真实 stderr：那条 ass 字幕轨在
      // 一连串 attachment 流的 "Could not find codec parameters" 警告之后。
      // 守住「解析层永远能从这段真实日志里挑出那条 ass」——根因不在解析。
      const String stderr = '''
[in#0/matroska,webm @ 0] Could not find codec parameters for stream 3 (Attachment: none): unknown codec
[in#0/matroska,webm @ 0] Could not find codec parameters for stream 16 (Attachment: none): unknown codec
[in#0/matroska,webm @ 0] Could not find codec parameters for stream 17 (Attachment: none): unknown codec
Input #0, matroska,webm, from 'BanG Dream! - S01E01.mkv':
  Stream #0:0(zxx): Video: hevc (Main 10), yuv420p10le, 1920x1080 (default)
  Stream #0:1(jpn): Audio: flac, 48000 Hz, stereo (default)
  Stream #0:2(eng): Subtitle: ass (ssa) (default)
  Stream #0:3: Attachment: none
  Stream #0:17: Attachment: none
At least one output file must be specified
''';
      final List<EmbeddedSubtitleTrack> tracks =
          parseSubtitleStreamsFromFfmpegLog(stderr);
      expect(tracks, hasLength(1));
      expect(tracks.single.streamIndex, 0);
      expect(tracks.single.language, 'eng');
      expect(tracks.single.codec, 'ass');
    });

    test('枚举 -i 的超时随容器体积放大（不再固定 30s）——用 '
        'subtitleExtractTimeoutForBytes，与抽取路径一致', () async {
      // 根因：原固定 30s 超时，大体积交错容器在冷缓存 + 并发抽取 + 播放争用磁盘
      // 时 `-i` 探测可能超时 → 返回空 → 菜单「一个字幕没有」。捕获实际传给后端的
      // timeout，断言它等于按文件字节算的 size-scaled 值，且 > 旧的 30s。
      final File big = File(p.join(tempDir.path, 'big.mkv'))
        ..writeAsBytesSync(List<int>.filled(2048, 0));
      final int realSize = big.lengthSync();
      final _TimeoutCapturingBackend backend = _TimeoutCapturingBackend();
      setFfmpegBackendForTesting(backend);

      final List<EmbeddedSubtitleTrack> tracks =
          await listEmbeddedSubtitleTracks(big.path);

      expect(backend.lastTimeout, isNotNull);
      expect(backend.lastTimeout, subtitleExtractTimeoutForBytes(realSize));
      expect(
        backend.lastTimeout!.inSeconds,
        greaterThan(30),
        reason: '固定 30s 已被 size-scaled 超时取代（下限 60s）',
      );
      expect(tracks, hasLength(1));
      expect(tracks.single.codec, 'ass');
    });

    test('1GB 与 27GB 容器的枚举超时 = 抽取路径同一公式（回归 BUG-104 同源）', () {
      const int oneGb = 1024 * 1024 * 1024;
      const int twentySevenGb = 27 * oneGb;
      expect(subtitleExtractTimeoutForBytes(oneGb).inSeconds, greaterThan(30));
      expect(
        subtitleExtractTimeoutForBytes(twentySevenGb).inSeconds,
        greaterThan(200),
      );
    });

    test('BUG-6973：蓝光分集照常枚举，不同盘的同名分集不共用抽取缓存', () async {
      final List<String> episodes = <String>[];
      for (final (String disc, int size) in <(String, int)>[
        ('Vol.1', 300),
        ('Vol.2', 400),
      ]) {
        final Directory playlist = Directory(
          p.join(tempDir.path, disc, 'BDMV', 'PLAYLIST'),
        )..createSync(recursive: true);
        File(
          p.join(playlist.path, '00001.mpls'),
        ).writeAsBytesSync(List<int>.filled(size, 0));
        episodes.add(p.join(playlist.path, '00001.p01.mpls'));
      }
      setFfmpegBackendForTesting(
        const _ProbeResultBackend(
          FfmpegRunResult(
            returnCode: 1,
            output:
                '  Stream #0:0: Video: h264\n'
                'At least one output file must be specified',
          ),
        ),
      );
      expect(
        (await probeEmbeddedSubtitleTracks(episodes.first)).status,
        EmbeddedSubtitleTrackProbeStatus.success,
      );
      expect(
        (await embeddedSubtitleCacheDir(episodes[0])).path,
        isNot((await embeddedSubtitleCacheDir(episodes[1])).path),
      );
    });

    test('诊断 API 区分枚举 timeout 与真无字幕', () async {
      final File video = File(p.join(tempDir.path, 'timeout.mkv'))
        ..writeAsBytesSync(<int>[0, 1, 2]);
      setFfmpegBackendForTesting(
        const _ProbeResultBackend(
          FfmpegRunResult(returnCode: null, output: ''),
        ),
      );

      final EmbeddedSubtitleTrackProbeResult timedOut =
          await probeEmbeddedSubtitleTracks(video.path);

      expect(timedOut.status, EmbeddedSubtitleTrackProbeStatus.timeout);
      expect(timedOut.tracks, isEmpty);
      expect(
        timedOut.timeout,
        subtitleExtractTimeoutForBytes(video.lengthSync()),
      );

      setFfmpegBackendForTesting(
        const _ProbeResultBackend(
          FfmpegRunResult(
            returnCode: 1,
            output:
                '  Stream #0:0: Video: h264\n'
                'At least one output file must be specified',
          ),
        ),
      );

      final EmbeddedSubtitleTrackProbeResult noSubtitles =
          await probeEmbeddedSubtitleTracks(video.path);

      expect(noSubtitles.status, EmbeddedSubtitleTrackProbeStatus.success);
      expect(noSubtitles.tracks, isEmpty);
    });
  });

  group('默认文本内封字幕加载（TODO-446）', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('fushi_vsub_default_');
    });

    tearDown(() {
      setFfmpegBackendForTesting(null);
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('跳过 PGS/DVD 图形轨，默认抽第一条可转 cue 的文本轨', () async {
      final File video = File(p.join(tempDir.path, 'movie.mkv'))
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);
      final _DefaultSubtitleFfmpegBackend backend =
          _DefaultSubtitleFfmpegBackend();
      setFfmpegBackendForTesting(backend);

      final DefaultEmbeddedSubtitleLoadResult result =
          await loadDefaultTextEmbeddedSubtitleCues(
            videoPath: video.path,
            bookUid: 'video/book',
          );

      expect(result.status, DefaultEmbeddedSubtitleLoadStatus.loaded);
      expect(
        result.source?.streamIndex,
        1,
        reason: 'stream 0 is PGS and must stay out of searchable cues',
      );
      expect(result.cues.map((AudioCue c) => c.text), <String>['hello mov']);
      expect(backend.extractedSubtitleIndices, <int>[
        1,
      ], reason: 'default load should demux the first text-capable track only');
    });

    test('文本轨抽取为空时返回可提示的失败状态，不静默空屏', () async {
      final File video = File(p.join(tempDir.path, 'bad-text.mkv'))
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);
      setFfmpegBackendForTesting(
        _DefaultSubtitleFfmpegBackend(writeOutputs: false),
      );

      final DefaultEmbeddedSubtitleLoadResult result =
          await loadDefaultTextEmbeddedSubtitleCues(
            videoPath: video.path,
            bookUid: 'video/book',
          );

      expect(result.status, DefaultEmbeddedSubtitleLoadStatus.emptyCues);
      expect(result.source?.streamIndex, 1);
      expect(result.cues, isEmpty);
      // BUG-4838：失败原因随结果带出（ffmpeg 正常退出却没写出这条轨 = 抽取失败）。
      expect(result.cueFailure, SubtitleCueLoadFailure.extractionFailed);
    });

    test('日语音频 + 多语种内封无日语轨 → 返回 noMatchingTrack，不兜底其他语言也不抽轨', () async {
      final File video = File(p.join(tempDir.path, 'jpn-no-ja-sub.mkv'))
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);
      final _CustomProbeSubtitleBackend backend = _CustomProbeSubtitleBackend(
        probeOutput: '''
  Stream #0:0: Video: h264
  Stream #0:1(jpn): Audio: aac, 48000 Hz (default)
  Stream #0:2(eng): Subtitle: ass (default)
    Metadata:
      title           : English
  Stream #0:3(spa): Subtitle: ass
  Stream #0:4(chi): Subtitle: subrip
''',
      );
      setFfmpegBackendForTesting(backend);

      final DefaultEmbeddedSubtitleLoadResult result =
          await loadDefaultTextEmbeddedSubtitleCues(
            videoPath: video.path,
            bookUid: 'video/jpn-no-ja-sub',
          );

      expect(result.status, DefaultEmbeddedSubtitleLoadStatus.noMatchingTrack);
      expect(result.shouldNotifyFailure, isFalse);
      expect(isTransientDefaultEmbeddedSubtitleLoad(result.status), isFalse);
      expect(result.cues, isEmpty);
      expect(result.source, isNull);
      expect(
        backend.extractedSubtitleIndices,
        isEmpty,
        reason: '未匹配到目标语言时不得触发整轨抽取',
      );
    });

    test(
      '日语音频 + 日语仅 PGS 图形轨 + 其他语言文本轨 → 返回 noMatchingTrack，不误抽外语文本轨',
      () async {
        final File video = File(p.join(tempDir.path, 'jpn-pgs-only.mkv'))
          ..writeAsBytesSync(<int>[1, 2, 3, 4]);
        final _CustomProbeSubtitleBackend backend = _CustomProbeSubtitleBackend(
          probeOutput: '''
  Stream #0:0: Video: h264
  Stream #0:1(jpn): Audio: flac (default)
  Stream #0:2(jpn): Subtitle: hdmv_pgs_subtitle
  Stream #0:3(eng): Subtitle: ass (default)
  Stream #0:4(chi): Subtitle: ass
''',
        );
        setFfmpegBackendForTesting(backend);

        final DefaultEmbeddedSubtitleLoadResult result =
            await loadDefaultTextEmbeddedSubtitleCues(
              videoPath: video.path,
              bookUid: 'video/jpn-pgs-only',
            );

        expect(
          result.status,
          DefaultEmbeddedSubtitleLoadStatus.noMatchingTrack,
        );
        expect(backend.extractedSubtitleIndices, isEmpty);
      },
    );

    test('双语容器按当前音轨（记忆 id > default 音轨）判定音频语言，并避开 forced/signs 轨', () async {
      final File video = File(p.join(tempDir.path, 'dual-audio.mkv'))
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);
      final _CustomProbeSubtitleBackend backend = _CustomProbeSubtitleBackend(
        probeOutput: '''
  Stream #0:0: Video: h264
  Stream #0:1(eng): Audio: aac (default)
  Stream #0:2(jpn): Audio: aac
  Stream #0:3(eng): Subtitle: ass (default)
  Stream #0:4(jpn): Subtitle: ass (forced)
    Metadata:
      title           : Signs & Songs
  Stream #0:5(jpn): Subtitle: ass
    Metadata:
      title           : Full Subtitles
''',
      );
      setFfmpegBackendForTesting(backend);

      // 记忆选了第 2 条音轨（jpn）→ 跳过 eng 默认轨与 jpn forced 轨，抽第 2 条字幕（Full Subtitles）。
      final DefaultEmbeddedSubtitleLoadResult jpnAudioResult =
          await loadDefaultTextEmbeddedSubtitleCues(
            videoPath: video.path,
            bookUid: 'video/dual-audio',
            preferredAudioTrackId: '2',
          );
      expect(jpnAudioResult.status, DefaultEmbeddedSubtitleLoadStatus.loaded);
      expect(jpnAudioResult.source?.streamIndex, 2);

      // 同容器但删除日语字幕 → 记忆音轨是 jpn 时必须关闭，不能回退 eng。
      final File noJaSub = File(p.join(tempDir.path, 'dual-audio-no-ja.mkv'))
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);
      setFfmpegBackendForTesting(
        _CustomProbeSubtitleBackend(
          probeOutput: '''
  Stream #0:0: Video: h264
  Stream #0:1(eng): Audio: aac (default)
  Stream #0:2(jpn): Audio: aac
  Stream #0:3(eng): Subtitle: ass (default)
  Stream #0:4(fre): Subtitle: ass
''',
        ),
      );
      final DefaultEmbeddedSubtitleLoadResult noJaResult =
          await loadDefaultTextEmbeddedSubtitleCues(
            videoPath: noJaSub.path,
            bookUid: 'video/dual-audio-no-ja',
            preferredAudioTrackId: '2',
          );
      expect(
        noJaResult.status,
        DefaultEmbeddedSubtitleLoadStatus.noMatchingTrack,
      );
    });

    test('日语音频 + 唯一一条没标语言的字幕（老字幕组 MKV）→ 照旧自动显示', () async {
      final File video = File(p.join(tempDir.path, 'untagged-sub.mkv'))
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);
      setFfmpegBackendForTesting(
        _CustomProbeSubtitleBackend(
          probeOutput: '''
  Stream #0:0: Video: h264
  Stream #0:1(jpn): Audio: aac (default)
  Stream #0:2: Subtitle: ass (default)
''',
        ),
      );
      final DefaultEmbeddedSubtitleLoadResult result =
          await loadDefaultTextEmbeddedSubtitleCues(
            videoPath: video.path,
            bookUid: 'video/untagged-sub',
          );
      expect(result.status, DefaultEmbeddedSubtitleLoadStatus.loaded);
      expect(result.source?.streamIndex, 0);
    });

    test('日语音频 + 标中文、标题「简日双语」→ 自动显示双语轨', () async {
      final File video = File(p.join(tempDir.path, 'bilingual-sub.mkv'))
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);
      setFfmpegBackendForTesting(
        _CustomProbeSubtitleBackend(
          probeOutput: '''
  Stream #0:0: Video: h264
  Stream #0:1(jpn): Audio: aac (default)
  Stream #0:2(chi): Subtitle: ass (default)
    Metadata:
      title           : 简体中文
  Stream #0:3(chi): Subtitle: ass
    Metadata:
      title           : 简日双语
''',
        ),
      );
      final DefaultEmbeddedSubtitleLoadResult result =
          await loadDefaultTextEmbeddedSubtitleCues(
            videoPath: video.path,
            bookUid: 'video/bilingual-sub',
          );
      expect(result.status, DefaultEmbeddedSubtitleLoadStatus.loaded);
      expect(result.source?.streamIndex, 1);
    });

    test('没标语言的轨之间：完整对白先于强制 / 看板轨，再看容器默认标记', () {
      SubtitleSource track(
        int index,
        String title, {
        String? language,
        bool isDefault = false,
        bool isForced = false,
      }) => SubtitleSource.embedded(
        streamIndex: index,
        label: '内封 $index: $title / ass',
        language: language,
        codec: 'ass',
        isDefault: isDefault,
        isForced: isForced,
      );
      expect(
        pickDefaultTextEmbeddedSubtitleSource(<SubtitleSource>[
          track(0, 'x', language: 'eng', isDefault: true),
          track(1, 'Signs', isDefault: true),
          track(2, 'A'),
          track(3, 'B', isDefault: true),
        ], target: const SubtitleLanguageTarget('ja'))?.streamIndex,
        3,
      );
    });

    test('主字幕挑不到是定论，副字幕仍按自己的偏好挑；读失败不是', () {
      for (final DefaultEmbeddedSubtitleLoadStatus status
          in DefaultEmbeddedSubtitleLoadStatus.values) {
        expect(
          DefaultEmbeddedSubtitleLoadResult(
            status: status,
            cues: const <AudioCue>[],
            embeddedProbe: const EmbeddedSubtitleTrackProbeResult(
              tracks: <EmbeddedSubtitleTrack>[],
              status: EmbeddedSubtitleTrackProbeStatus.success,
              timeout: Duration(seconds: 60),
              sizeBytes: 0,
            ),
          ).settledWithoutPrimary,
          const <DefaultEmbeddedSubtitleLoadStatus>{
            DefaultEmbeddedSubtitleLoadStatus.noEmbeddedTracks,
            DefaultEmbeddedSubtitleLoadStatus.noTextTrack,
            DefaultEmbeddedSubtitleLoadStatus.noMatchingTrack,
          }.contains(status),
          reason: '$status',
        );
      }
    });

    test('pickDefaultTextEmbeddedSubtitleSource：偏好 / 目标 / 未知语言边界', () {
      const SubtitleSource eng = SubtitleSource.embedded(
        streamIndex: 0,
        label: '内封 0: eng / ass',
        language: 'eng',
        codec: 'ass',
        isDefault: true,
      );
      const SubtitleSource spa = SubtitleSource.embedded(
        streamIndex: 1,
        label: '内封 1: spa / ass',
        language: 'spa',
        codec: 'ass',
      );
      const SubtitleSource chs = SubtitleSource.embedded(
        streamIndex: 2,
        label: '内封 2: chi / 简体中文 / ass',
        language: 'chi',
        codec: 'ass',
      );

      // 偏好显式指定 jpn 但容器只有 eng/spa/chs → null（不兜底）
      expect(
        pickDefaultTextEmbeddedSubtitleSource(
          const <SubtitleSource>[eng, spa, chs],
          preferredLanguages: const <String>['jpn'],
        ),
        isNull,
      );
      // 偏好写 jpn, chs → 没 jpn 时按偏好次序命中 chs
      expect(
        pickDefaultTextEmbeddedSubtitleSource(
          const <SubtitleSource>[eng, spa, chs],
          preferredLanguages: const <String>['jpn', 'chs'],
        )?.streamIndex,
        2,
      );
      // 目标与偏好全空 + 多国语言且无 default 标记 → 不猜，返回 null
      expect(
        pickDefaultTextEmbeddedSubtitleSource(const <SubtitleSource>[
          SubtitleSource.embedded(
            streamIndex: 0,
            label: '内封 0: eng / ass',
            language: 'eng',
            codec: 'ass',
          ),
          spa,
          chs,
        ]),
        isNull,
      );
      // 目标与偏好全空 + 唯一语言（或无标签）→ 允许加载
      expect(
        pickDefaultTextEmbeddedSubtitleSource(const <SubtitleSource>[
          SubtitleSource.embedded(
            streamIndex: 0,
            label: '内封 0: subrip',
            codec: 'subrip',
          ),
        ])?.streamIndex,
        0,
      );
    });

    test(
      'parseAudioStreamsFromFfmpegLog 与 resolveEmbeddedAudioLanguageTarget',
      () {
        const String log = '''
  Stream #0:0: Video: h264
  Stream #0:1(eng): Audio: aac, 48000 Hz
  Stream #0:2(jpn): Audio: flac, 48000 Hz (default)
  Stream #0:3(und): Audio: aac, 48000 Hz
''';
        final List<EmbeddedAudioTrack> tracks = parseAudioStreamsFromFfmpegLog(
          log,
        );
        expect(tracks.length, 3);
        expect(tracks[0].language, 'eng');
        expect(tracks[0].isDefault, isFalse);
        expect(tracks[1].language, 'jpn');
        expect(tracks[1].isDefault, isTrue);
        expect(tracks[2].language, isNull);

        // 未指定记忆音轨 → 优先 (default) 的 jpn，不盲取第 0 条 eng
        expect(
          resolveEmbeddedAudioLanguageTarget(audioTracks: tracks),
          const SubtitleLanguageTarget('ja'),
        );
        // 记忆选了第 1 条音轨 → eng
        expect(
          resolveEmbeddedAudioLanguageTarget(
            audioTracks: tracks,
            preferredAudioTrackId: '1',
          ),
          const SubtitleLanguageTarget('en'),
        );
        // 记忆选了第 3 条无标签音轨 → 返回 null，不借用其他音轨
        expect(
          resolveEmbeddedAudioLanguageTarget(
            audioTracks: tracks,
            preferredAudioTrackId: '3',
          ),
          isNull,
        );
      },
    );

    test('真实 ffmpeg 合成 mkv+SRT 与 mp4 mov_text 都能默认显示文本内封', () async {
      final String? ffmpeg = await _workingFfmpegExecutable();
      if (ffmpeg == null) {
        markTestSkipped('ffmpeg 不可用，跳过合成内封字幕自验');
        return;
      }
      setFfmpegBackendForTesting(null);
      // 被测代码要用的正是上面验过能跑的那一份：它可能只是随包统一 FFmpeg（PATH 上
      // 没有 ffmpeg 的 worker，如 wight-mac），而生产解析是「覆盖 > app 旁捆绑 > PATH」，
      // 测试进程旁没有捆绑件——不装配覆盖，合成成功、枚举却去 PATH 找 ffmpeg 起不来。
      final String? previousFfmpeg = ffmpegPathOverride;
      ffmpegPathOverride = ffmpeg;
      addTearDown(() => ffmpegPathOverride = previousFfmpeg);
      final File srt = File(p.join(tempDir.path, 'sample.srt'))
        ..writeAsStringSync('''
1
00:00:00,000 --> 00:00:01,000
synthetic subtitle
''');

      final File mkv = File(p.join(tempDir.path, 'sample.mkv'));
      final String? mkvError = await _runFfmpeg(ffmpeg, <String>[
        '-y',
        '-f',
        'lavfi',
        '-i',
        'color=c=black:s=16x16:d=2',
        '-f',
        'srt',
        '-i',
        srt.path,
        '-map',
        '0:v:0',
        '-map',
        '1:0',
        '-c:v',
        'mpeg4',
        '-c:s',
        'srt',
        '-t',
        '2',
        mkv.path,
      ]);
      if (mkvError != null) {
        markTestSkipped('ffmpeg 无法合成 mkv+srt: $mkvError');
        return;
      }

      final DefaultEmbeddedSubtitleLoadResult mkvResult =
          await loadDefaultTextEmbeddedSubtitleCues(
            videoPath: mkv.path,
            bookUid: 'video/mkv',
          );
      expect(mkvResult.status, DefaultEmbeddedSubtitleLoadStatus.loaded);
      expect(mkvResult.source?.codec, 'subrip');
      expect(mkvResult.cues.single.text, 'synthetic subtitle');

      final File mp4 = File(p.join(tempDir.path, 'sample.mp4'));
      final String? mp4Error = await _runFfmpeg(ffmpeg, <String>[
        '-y',
        '-f',
        'lavfi',
        '-i',
        'color=c=black:s=16x16:d=2',
        '-f',
        'srt',
        '-i',
        srt.path,
        '-map',
        '0:v:0',
        '-map',
        '1:0',
        '-c:v',
        'mpeg4',
        '-c:s',
        'mov_text',
        '-t',
        '2',
        mp4.path,
      ]);
      if (mp4Error != null) {
        markTestSkipped('ffmpeg 无法合成 mp4 mov_text: $mp4Error');
        return;
      }

      final DefaultEmbeddedSubtitleLoadResult mp4Result =
          await loadDefaultTextEmbeddedSubtitleCues(
            videoPath: mp4.path,
            bookUid: 'video/mp4',
          );
      expect(mp4Result.status, DefaultEmbeddedSubtitleLoadStatus.loaded);
      expect(mp4Result.source?.codec, 'mov_text');
      expect(mp4Result.cues.single.text, 'synthetic subtitle');
    }, timeout: const Timeout(Duration(seconds: 60)));
  });

  group('文本内封抽取：卡死不重跑、可取消、原因传到结果（BUG-4838）', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('fushi_vsub_4791_');
    });

    tearDown(() {
      setFfmpegBackendForTesting(null);
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    File videoNamed(String name) =>
        File(p.join(tempDir.path, '$name.mkv'))
          ..writeAsStringSync('fake bytes for $name');

    const SubtitleSource jpn0 = SubtitleSource.embedded(
      streamIndex: 0,
      label: '内封 0: jpn / subrip',
      language: 'jpn',
      codec: 'subrip',
    );

    test('subtitleCueFailureForExtract：卡死 / 取消各自成类，其余归抽取失败', () {
      expect(
        subtitleCueFailureForExtract(EmbeddedSubtitleExtractFailure.stalled),
        SubtitleCueLoadFailure.extractionStalled,
      );
      expect(
        subtitleCueFailureForExtract(EmbeddedSubtitleExtractFailure.cancelled),
        SubtitleCueLoadFailure.extractionCancelled,
      );
      for (final EmbeddedSubtitleExtractFailure? f
          in <EmbeddedSubtitleExtractFailure?>[
            EmbeddedSubtitleExtractFailure.failed,
            EmbeddedSubtitleExtractFailure.ffmpegUnavailable,
            EmbeddedSubtitleExtractFailure.inputMissing,
            null,
          ]) {
        expect(
          subtitleCueFailureForExtract(f),
          SubtitleCueLoadFailure.extractionFailed,
        );
      }
    });

    test('抽取卡死 → 默认加载报 emptyCues + extractionStalled，整轨只读一次、'
        '自动加载不再重跑', () async {
      final File video = videoNamed('stall4791');
      final _WatchedSubtitleBackend backend = _WatchedSubtitleBackend(
        mode: _WatchedMode.stall,
      );
      setFfmpegBackendForTesting(backend);
      int readyWaits = 0;

      final DefaultEmbeddedSubtitleLoadResult result =
          await loadDefaultTextEmbeddedSubtitleCuesWithReadinessRetry(
            videoPath: video.path,
            bookUid: 'video/stall',
            waitForReady: () async => readyWaits++,
            isStillCurrent: () => true,
          );

      expect(result.status, DefaultEmbeddedSubtitleLoadStatus.emptyCues);
      expect(result.cueFailure, SubtitleCueLoadFailure.extractionStalled);
      expect(backend.extractCount, 1, reason: '卡死不是瞬态：不再等就绪后把整个容器再读一遍');
      expect(readyWaits, 0);
      expect(backend.plainExtractCount, 0, reason: '抽取一律走观察式运行');
    });

    test('emptyCues（抽取 / 解析失败）不触发就绪重试', () async {
      int loadCalls = 0;
      final DefaultEmbeddedSubtitleLoadResult result =
          await loadDefaultTextEmbeddedSubtitleCuesWithReadinessRetry(
            videoPath: '/tmp/x.mkv',
            bookUid: 'video/x',
            waitForReady: () async {},
            isStillCurrent: () => true,
            loadOnce:
                ({
                  required String videoPath,
                  required String bookUid,
                  String langCode = 'ja',
                  List<String> preferredLanguages = const <String>[],
                }) async {
                  loadCalls++;
                  return const DefaultEmbeddedSubtitleLoadResult(
                    status: DefaultEmbeddedSubtitleLoadStatus.emptyCues,
                    cues: <AudioCue>[],
                    embeddedProbe: EmbeddedSubtitleTrackProbeResult(
                      tracks: <EmbeddedSubtitleTrack>[],
                      status: EmbeddedSubtitleTrackProbeStatus.success,
                      timeout: Duration(seconds: 60),
                      sizeBytes: 0,
                    ),
                    cueFailure: SubtitleCueLoadFailure.extractionStalled,
                  );
                },
          );
      expect(loadCalls, 1);
      expect(result.cueFailure, SubtitleCueLoadFailure.extractionStalled);
    });

    test('共享抽取：一个等待方取消不杀进程，另一个照样拿到 cue', () async {
      final File video = videoNamed('share4791');
      final _WatchedSubtitleBackend backend = _WatchedSubtitleBackend(
        mode: _WatchedMode.block,
      );
      setFfmpegBackendForTesting(backend);
      final Completer<void> pageCancel = Completer<void>();
      final Completer<void> playerCancel = Completer<void>();

      final Future<void> prewarm = prewarmEmbeddedSubtitleCache(
        video.path,
        cancel: pageCancel.future,
      );
      await backend.started.future;
      final Future<SubtitleCueLoadResult> manual = loadSubtitleCueResult(
        jpn0,
        video.path,
        'video/share',
        cancel: playerCancel.future,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      pageCancel.complete();
      await prewarm;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(backend.killed, isFalse, reason: '还有别的可取消等待方在等');

      backend.release();
      final SubtitleCueLoadResult r = await manual;
      expect(r.isFailure, isFalse);
      expect(backend.extractCount, 1);
    });

    test('共享抽取：所有可取消的等待方都撤走 → 强杀进程、结果为 extractionCancelled', () async {
      final File video = videoNamed('cancel4791');
      final _WatchedSubtitleBackend backend = _WatchedSubtitleBackend(
        mode: _WatchedMode.block,
      );
      setFfmpegBackendForTesting(backend);
      final Completer<void> cancel = Completer<void>();

      final Future<SubtitleCueLoadResult> pending = loadSubtitleCueResult(
        jpn0,
        video.path,
        'video/cancel',
        cancel: cancel.future,
      );
      await backend.started.future;
      cancel.complete();
      final SubtitleCueLoadResult r = await pending;
      expect(r.failure, SubtitleCueLoadFailure.extractionCancelled);
      await backend.finished.future;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(backend.killed, isTrue);
      expect(await debugEmbeddedSubtitleExtractInFlight(video.path), isFalse);
    });

    test('共享抽取：有不可取消的等待方（互联 host / ASR 取证）时，页面取消不杀进程', () async {
      final File video = videoNamed('pinned4791');
      final _WatchedSubtitleBackend backend = _WatchedSubtitleBackend(
        mode: _WatchedMode.block,
      );
      setFfmpegBackendForTesting(backend);
      final Completer<void> cancel = Completer<void>();

      final Future<File?> host = extractEmbeddedSubtitleTrackFile(
        videoPath: video.path,
        streamIndex: 0,
        codec: 'subrip',
      );
      await backend.started.future;
      final Future<void> prewarm = prewarmEmbeddedSubtitleCache(
        video.path,
        cancel: cancel.future,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      cancel.complete();
      await prewarm;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(backend.killed, isFalse);
      backend.release();
      expect(await host, isNotNull);
    });

    test('extractEmbeddedSubtitleTrackFiles：多条轨整体只抽一次；失败时也只读一遍容器', () async {
      final File ok = videoNamed('multi_ok4791');
      final _WatchedSubtitleBackend backend = _WatchedSubtitleBackend(
        mode: _WatchedMode.succeed,
      );
      setFfmpegBackendForTesting(backend);
      const List<EmbeddedSubtitleTrack> tracks = <EmbeddedSubtitleTrack>[
        EmbeddedSubtitleTrack(streamIndex: 0, language: 'jpn', codec: 'subrip'),
        EmbeddedSubtitleTrack(streamIndex: 1, language: 'eng', codec: 'subrip'),
        EmbeddedSubtitleTrack(streamIndex: 2, language: 'chi', codec: 'subrip'),
      ];
      final Map<int, File> files = await extractEmbeddedSubtitleTrackFiles(
        videoPath: ok.path,
        tracks: tracks,
      );
      expect(files.keys.toSet(), <int>{0, 1, 2});
      expect(backend.extractCount, 1);

      final File bad = videoNamed('multi_bad4791');
      final _WatchedSubtitleBackend stalled = _WatchedSubtitleBackend(
        mode: _WatchedMode.stall,
      );
      setFfmpegBackendForTesting(stalled);
      final Map<int, File> none = await extractEmbeddedSubtitleTrackFiles(
        videoPath: bad.path,
        tracks: tracks,
      );
      expect(none, isEmpty);
      expect(stalled.extractCount, 1, reason: '逐轨触发会把一次卡死放大成 3 次全量读盘');
    });
  });

  group('首开瞬态争用重试（TODO-572）', () {
    DefaultEmbeddedSubtitleLoadResult resultFor(
      DefaultEmbeddedSubtitleLoadStatus status, {
      List<AudioCue> cues = const <AudioCue>[],
    }) {
      return DefaultEmbeddedSubtitleLoadResult(
        status: status,
        cues: cues,
        embeddedProbe: const EmbeddedSubtitleTrackProbeResult(
          tracks: <EmbeddedSubtitleTrack>[],
          status: EmbeddedSubtitleTrackProbeStatus.success,
          timeout: Duration(seconds: 60),
          sizeBytes: 0,
        ),
      );
    }

    test('isTransientDefaultEmbeddedSubtitleLoad 只对枚举超时/失败为真'
        '（空 cue 自 BUG-4838 起不再算瞬态）', () {
      expect(
        isTransientDefaultEmbeddedSubtitleLoad(
          DefaultEmbeddedSubtitleLoadStatus.enumerationTimeout,
        ),
        isTrue,
      );
      expect(
        isTransientDefaultEmbeddedSubtitleLoad(
          DefaultEmbeddedSubtitleLoadStatus.enumerationFailed,
        ),
        isTrue,
      );
      expect(
        isTransientDefaultEmbeddedSubtitleLoad(
          DefaultEmbeddedSubtitleLoadStatus.emptyCues,
        ),
        isFalse,
      );
      expect(
        isTransientDefaultEmbeddedSubtitleLoad(
          DefaultEmbeddedSubtitleLoadStatus.loaded,
        ),
        isFalse,
      );
      expect(
        isTransientDefaultEmbeddedSubtitleLoad(
          DefaultEmbeddedSubtitleLoadStatus.noEmbeddedTracks,
        ),
        isFalse,
      );
      expect(
        isTransientDefaultEmbeddedSubtitleLoad(
          DefaultEmbeddedSubtitleLoadStatus.noTextTrack,
        ),
        isFalse,
      );
      expect(
        isTransientDefaultEmbeddedSubtitleLoad(
          DefaultEmbeddedSubtitleLoadStatus.noMatchingTrack,
        ),
        isFalse,
      );
      expect(
        isTransientDefaultEmbeddedSubtitleLoad(
          DefaultEmbeddedSubtitleLoadStatus.missingFile,
        ),
        isFalse,
      );
    });

    test('首次枚举超时(瞬态空)→等就绪后重试一次→第二次拿到 cue', () async {
      int loadCalls = 0;
      bool readinessWaited = false;
      final List<AudioCue> cues = <AudioCue>[_cue('video/todo572', 'second')];

      final DefaultEmbeddedSubtitleLoadResult result =
          await loadDefaultTextEmbeddedSubtitleCuesWithReadinessRetry(
            videoPath: '/tmp/movie.mkv',
            bookUid: 'video/todo572',
            waitForReady: () async {
              readinessWaited = true;
            },
            isStillCurrent: () => true,
            loadOnce:
                ({
                  required String videoPath,
                  required String bookUid,
                  String langCode = 'ja',
                  List<String> preferredLanguages = const <String>[],
                }) async {
                  loadCalls++;
                  if (loadCalls == 1) {
                    return resultFor(
                      DefaultEmbeddedSubtitleLoadStatus.enumerationTimeout,
                    );
                  }
                  return resultFor(
                    DefaultEmbeddedSubtitleLoadStatus.loaded,
                    cues: cues,
                  );
                },
          );

      expect(loadCalls, 2, reason: '瞬态失败必须触发恰好一次重试');
      expect(readinessWaited, isTrue, reason: '重试前必须等就绪信号，而非固定延迟');
      expect(result.status, DefaultEmbeddedSubtitleLoadStatus.loaded);
      expect(result.cues, cues);
    });

    test('首次即 loaded：不等就绪、不重试', () async {
      int loadCalls = 0;
      bool readinessWaited = false;
      final List<AudioCue> cues = <AudioCue>[_cue('video/todo572', 'first')];

      final DefaultEmbeddedSubtitleLoadResult result =
          await loadDefaultTextEmbeddedSubtitleCuesWithReadinessRetry(
            videoPath: '/tmp/movie.mkv',
            bookUid: 'video/todo572',
            waitForReady: () async {
              readinessWaited = true;
            },
            isStillCurrent: () => true,
            loadOnce:
                ({
                  required String videoPath,
                  required String bookUid,
                  String langCode = 'ja',
                  List<String> preferredLanguages = const <String>[],
                }) async {
                  loadCalls++;
                  return resultFor(
                    DefaultEmbeddedSubtitleLoadStatus.loaded,
                    cues: cues,
                  );
                },
          );

      expect(loadCalls, 1);
      expect(readinessWaited, isFalse);
      expect(result.status, DefaultEmbeddedSubtitleLoadStatus.loaded);
    });

    test('终态 noEmbeddedTracks：不重试（真无字幕，重试无意义）', () async {
      int loadCalls = 0;
      bool readinessWaited = false;

      final DefaultEmbeddedSubtitleLoadResult result =
          await loadDefaultTextEmbeddedSubtitleCuesWithReadinessRetry(
            videoPath: '/tmp/movie.mkv',
            bookUid: 'video/todo572',
            waitForReady: () async {
              readinessWaited = true;
            },
            isStillCurrent: () => true,
            loadOnce:
                ({
                  required String videoPath,
                  required String bookUid,
                  String langCode = 'ja',
                  List<String> preferredLanguages = const <String>[],
                }) async {
                  loadCalls++;
                  return resultFor(
                    DefaultEmbeddedSubtitleLoadStatus.noEmbeddedTracks,
                  );
                },
          );

      expect(loadCalls, 1, reason: '终态不应重试');
      expect(readinessWaited, isFalse);
      expect(result.status, DefaultEmbeddedSubtitleLoadStatus.noEmbeddedTracks);
    });

    test('重试后仍瞬态空：只重试一次（不无限重试），返回末次结果', () async {
      int loadCalls = 0;

      final DefaultEmbeddedSubtitleLoadResult result =
          await loadDefaultTextEmbeddedSubtitleCuesWithReadinessRetry(
            videoPath: '/tmp/movie.mkv',
            bookUid: 'video/todo572',
            waitForReady: () async {},
            isStillCurrent: () => true,
            loadOnce:
                ({
                  required String videoPath,
                  required String bookUid,
                  String langCode = 'ja',
                  List<String> preferredLanguages = const <String>[],
                }) async {
                  loadCalls++;
                  return resultFor(
                    DefaultEmbeddedSubtitleLoadStatus.enumerationTimeout,
                  );
                },
          );

      expect(loadCalls, 2, reason: '有界重试：最多一次重试');
      expect(
        result.status,
        DefaultEmbeddedSubtitleLoadStatus.enumerationTimeout,
      );
    });

    test('等就绪期间换片(isStillCurrent变假)：不重试、丢弃旧结果', () async {
      int loadCalls = 0;
      bool current = true;

      final DefaultEmbeddedSubtitleLoadResult result =
          await loadDefaultTextEmbeddedSubtitleCuesWithReadinessRetry(
            videoPath: '/tmp/old.mkv',
            bookUid: 'video/old',
            waitForReady: () async {
              current = false;
            },
            isStillCurrent: () => current,
            loadOnce:
                ({
                  required String videoPath,
                  required String bookUid,
                  String langCode = 'ja',
                  List<String> preferredLanguages = const <String>[],
                }) async {
                  loadCalls++;
                  return resultFor(
                    DefaultEmbeddedSubtitleLoadStatus.enumerationTimeout,
                  );
                },
          );

      expect(loadCalls, 1, reason: '换片后不得用旧 videoPath 再枚举');
      expect(
        result.status,
        DefaultEmbeddedSubtitleLoadStatus.enumerationTimeout,
        reason: '返回首次结果，调用方据 isStillCurrent 丢弃，不应用到新片',
      );
    });

    test('首次加载后即换片：不重试（双判据在第一个 await 边界丢弃）', () async {
      int loadCalls = 0;
      bool readinessWaited = false;

      final DefaultEmbeddedSubtitleLoadResult result =
          await loadDefaultTextEmbeddedSubtitleCuesWithReadinessRetry(
            videoPath: '/tmp/old.mkv',
            bookUid: 'video/old',
            waitForReady: () async {
              readinessWaited = true;
            },
            isStillCurrent: () => false,
            loadOnce:
                ({
                  required String videoPath,
                  required String bookUid,
                  String langCode = 'ja',
                  List<String> preferredLanguages = const <String>[],
                }) async {
                  loadCalls++;
                  return resultFor(
                    DefaultEmbeddedSubtitleLoadStatus.enumerationTimeout,
                  );
                },
          );

      expect(loadCalls, 1);
      expect(readinessWaited, isFalse, reason: '非当前 load 不应再等就绪/重试');
      expect(
        result.status,
        DefaultEmbeddedSubtitleLoadStatus.enumerationTimeout,
      );
    });
  });
}

AudioCue _cue(String bookKey, String text) {
  return AudioCue()
    ..bookKey = bookKey
    ..chapterHref = 'video://default'
    ..sentenceIndex = 0
    ..textFragmentId = ''
    ..text = text
    ..startMs = 0
    ..endMs = 1000
    ..audioFileIndex = 0;
}

String _largeSrt({required int cueCount}) {
  final String filler = List<String>.filled(240, 'x').join();
  final StringBuffer buffer = StringBuffer();
  for (int i = 0; i < cueCount; i++) {
    final int startMs = i * 1000;
    buffer
      ..writeln(i + 1)
      ..writeln(
        '${_srtTimestamp(startMs)} --> '
        '${_srtTimestamp(startMs + 750)}',
      )
      ..writeln('<i>large async srt cue $i</i> $filler')
      ..writeln();
  }
  return buffer.toString();
}

/// 部分重叠的纯文本字幕：第 i 句 [i*1000, i*1000+1500)，**倒序**写入（文件顺序与
/// 时间顺序不一致，收口必须先排序）。
String _largeOverlappingPlainText(
  SubtitleFormat format, {
  required int cueCount,
}) {
  final String filler = List<String>.filled(120, 'z').join();
  final bool vtt = format == SubtitleFormat.vtt;
  final StringBuffer buffer = StringBuffer(vtt ? 'WEBVTT\n\n' : '');
  for (int i = cueCount - 1; i >= 0; i--) {
    final int startMs = i * 1000;
    String stamp(int ms) {
      final String srt = _srtTimestamp(ms);
      return vtt ? srt.replaceAll(',', '.') : srt;
    }

    if (!vtt) buffer.writeln(cueCount - i);
    buffer
      ..writeln('${stamp(startMs)} --> ${stamp(startMs + 1500)}')
      ..writeln('overlap cue $i $filler')
      ..writeln();
  }
  return buffer.toString();
}

String _largeAss({required int cueCount}) {
  final String filler = List<String>.filled(240, 'y').join();
  final StringBuffer buffer = StringBuffer('''
[Script Info]
PlayResX: 1920
PlayResY: 1080

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
''');
  for (int i = 0; i < cueCount; i++) {
    final int startMs = i * 1000;
    buffer.writeln(
      'Dialogue: 0,${_assTimestamp(startMs)},'
      '${_assTimestamp(startMs + 750)},Default,,0,0,0,,'
      '{\\an8}large async ass cue $i $filler',
    );
  }
  return buffer.toString();
}

String _largeVtt({required int cueCount}) {
  final String filler = List<String>.filled(240, 'x').join();
  final StringBuffer buffer = StringBuffer('WEBVTT\n\n');
  for (int i = 0; i < cueCount; i++) {
    final int startMs = i * 1000;
    buffer
      ..writeln(i)
      ..writeln(
        '${_vttTimestamp(startMs)} --> '
        '${_vttTimestamp(startMs + 750)}',
      )
      ..writeln('large async cue $i $filler')
      ..writeln();
  }
  return buffer.toString();
}

String _srtTimestamp(int millis) {
  return _subtitleTimestamp(millis, millisecondSeparator: ',');
}

String _vttTimestamp(int millis) {
  return _subtitleTimestamp(millis, millisecondSeparator: '.');
}

String _subtitleTimestamp(int millis, {required String millisecondSeparator}) {
  final int hours = millis ~/ 3600000;
  final int minutes = (millis ~/ 60000) % 60;
  final int seconds = (millis ~/ 1000) % 60;
  final int ms = millis % 1000;
  return '${hours.toString().padLeft(2, '0')}:'
      '${minutes.toString().padLeft(2, '0')}:'
      '${seconds.toString().padLeft(2, '0')}$millisecondSeparator'
      '${ms.toString().padLeft(3, '0')}';
}

String _assTimestamp(int millis) {
  final int hours = millis ~/ 3600000;
  final int minutes = (millis ~/ 60000) % 60;
  final int seconds = (millis ~/ 1000) % 60;
  final int centiseconds = (millis % 1000) ~/ 10;
  return '$hours:${minutes.toString().padLeft(2, '0')}:'
      '${seconds.toString().padLeft(2, '0')}.'
      '${centiseconds.toString().padLeft(2, '0')}';
}

String _functionBody(String source, String signature) {
  final int start = source.indexOf(signature);
  if (start < 0) return '';
  // 先跳过整个参数表：命名可选参数本身就是一对 `{...}`，直接找第一个 `{` 会把
  // 参数表当函数体截走（守卫会变成永远看不到函数体的假绿）。
  final int paramsOpen = source.indexOf('(', start);
  if (paramsOpen < 0) return '';
  int parenDepth = 0;
  int paramsClose = -1;
  for (int i = paramsOpen; i < source.length; i++) {
    if (source[i] == '(') {
      parenDepth++;
    } else if (source[i] == ')') {
      parenDepth--;
      if (parenDepth == 0) {
        paramsClose = i;
        break;
      }
    }
  }
  if (paramsClose < 0) return '';
  final int open = source.indexOf('{', paramsClose);
  if (open < 0) return '';
  int depth = 0;
  for (int i = open; i < source.length; i++) {
    final String char = source[i];
    if (char == '{') {
      depth++;
    } else if (char == '}') {
      depth--;
      if (depth == 0) return source.substring(open, i + 1);
    }
  }
  return source.substring(open);
}

class _FakeFfmpegBackend implements FfmpegBackend {
  /// 查询类命令（BUG-2938 新增原语）：本假件不区分，交给 [run]。
  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) =>
      run(args, timeout);

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) async =>
      const FfmpegRunResult(returnCode: 0, output: '{"format":{}}');

  _FakeFfmpegBackend({this.extractReturnCode = 0, this.writeOutputs = true})
    : _blockExtract = false;

  _FakeFfmpegBackend.blockingExtract()
    : extractReturnCode = 0,
      writeOutputs = true,
      _blockExtract = true;

  /// ffmpeg exit code for extraction runs. `null` models a timeout (SIGKILL),
  /// which is transient and must NOT be negatively cached (BUG-863).
  final int? extractReturnCode;
  final bool writeOutputs;
  final bool _blockExtract;

  int probeCount = 0;
  int extractCount = 0;
  final List<int> extractedSubtitleIndices = <int>[];
  final Completer<void> extractStarted = Completer<void>();
  final Completer<void> _allowExtract = Completer<void>();

  void completeExtract() {
    if (!_allowExtract.isCompleted) _allowExtract.complete();
  }

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async {
    if (args.contains('-hide_banner')) {
      probeCount++;
      return const FfmpegRunResult(
        returnCode: 1,
        output: '''
  Stream #0:0: Video: h264
  Stream #0:1(jpn): Subtitle: subrip (srt) (default)
  Stream #0:2(eng): Subtitle: ass (ssa)
  Stream #0:3(jpn): Subtitle: hdmv_pgs_subtitle
''',
      );
    }

    extractCount++;
    if (!extractStarted.isCompleted) extractStarted.complete();
    if (_blockExtract) await _allowExtract.future;

    for (int i = 0; i < args.length - 2; i++) {
      if (args[i] == '-map' && args[i + 1].startsWith('0:s:')) {
        final int index = int.parse(args[i + 1].substring('0:s:'.length));
        extractedSubtitleIndices.add(index);
        if (writeOutputs) {
          final File output = File(args[i + 2]);
          output.parent.createSync(recursive: true);
          output.writeAsStringSync(_subtitleTextFor(output.path));
        }
      }
    }
    return FfmpegRunResult(returnCode: extractReturnCode, output: '');
  }

  String _subtitleTextFor(String outputPath) {
    if (outputPath.toLowerCase().endsWith('.ass')) {
      return '''
[Script Info]
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,hello
''';
    }
    return '''
1
00:00:01,000 --> 00:00:02,000
こんにちは
''';
  }
}

class _TimeoutCapturingBackend implements FfmpegBackend {
  /// 查询类命令（BUG-2938 新增原语）：本假件不区分，交给 [run]。
  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) =>
      run(args, timeout);

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) async =>
      const FfmpegRunResult(returnCode: 0, output: '{"format":{}}');

  Duration? lastTimeout;

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async {
    lastTimeout = timeout;
    // Mimic a working `ffmpeg -i` enumeration of a single ass embedded track.
    return const FfmpegRunResult(
      returnCode: 1,
      output:
          '  Stream #0:2(eng): Subtitle: ass (ssa) (default)\n'
          'At least one output file must be specified',
    );
  }
}

class _ProbeResultBackend implements FfmpegBackend {
  /// 查询类命令（BUG-2938 新增原语）：本假件不区分，交给 [run]。
  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) =>
      run(args, timeout);

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) async =>
      const FfmpegRunResult(returnCode: 0, output: '{"format":{}}');

  const _ProbeResultBackend(this.result);

  final FfmpegRunResult result;

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async {
    return result;
  }
}

class _DefaultSubtitleFfmpegBackend implements FfmpegBackend {
  /// 查询类命令（BUG-2938 新增原语）：本假件不区分，交给 [run]。
  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) =>
      run(args, timeout);

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) async =>
      const FfmpegRunResult(returnCode: 0, output: '{"format":{}}');

  _DefaultSubtitleFfmpegBackend({this.writeOutputs = true});

  final bool writeOutputs;
  final List<int> extractedSubtitleIndices = <int>[];

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async {
    if (args.contains('-hide_banner')) {
      return const FfmpegRunResult(
        returnCode: 1,
        output: '''
  Stream #0:0: Video: h264
  Stream #0:1(jpn): Subtitle: hdmv_pgs_subtitle
  Stream #0:2(jpn): Subtitle: mov_text (tx3g / 0x67337874) (default)
  Stream #0:3(eng): Subtitle: dvd_subtitle
''',
      );
    }

    for (int i = 0; i < args.length - 2; i++) {
      if (args[i] == '-map' && args[i + 1].startsWith('0:s:')) {
        final int index = int.parse(args[i + 1].substring('0:s:'.length));
        extractedSubtitleIndices.add(index);
        if (writeOutputs) {
          final File output = File(args[i + 2]);
          output.parent.createSync(recursive: true);
          output.writeAsStringSync('''
1
00:00:01,000 --> 00:00:02,000
hello mov
''');
        }
      }
    }
    return const FfmpegRunResult(returnCode: 0, output: '');
  }
}

Future<String?> _workingFfmpegExecutable() async {
  for (final String executable in <String>[
    'ffmpeg',
    ?resolveBundledUnifiedFfmpegForTests()?.ffmpeg,
  ]) {
    try {
      final ProcessResult result = await Process.run(executable, <String>[
        '-hide_banner',
        '-version',
      ]).timeout(const Duration(seconds: 10));
      if (result.exitCode == 0) return executable;
    } catch (_) {
      // Try the next candidate.
    }
  }
  return null;
}

Future<String?> _runFfmpeg(String executable, List<String> args) async {
  try {
    final ProcessResult result = await Process.run(
      executable,
      args,
    ).timeout(const Duration(seconds: 20));
    if (result.exitCode == 0) return null;
    return '${result.exitCode}: ${result.stderr}'.trim();
  } catch (e) {
    return e.toString();
  }
}

enum _WatchedMode { succeed, stall, block }

/// 支持观察式运行的假后端（BUG-4838）：`ffmpeg -i` 枚举走 [run]，列出三条 subrip 轨；
/// 整轨抽取走 [runWatched]：succeed 立即写出全部轨；stall 返回「卡死」（returnCode
/// null + 卡死标记）；block 一直挂着，直到 [release]（写出、退出 0）或 watch.cancel
/// （记 [killed]，返回取消标记）。
class _WatchedSubtitleBackend implements FfmpegBackend, FfmpegWatchedRunner {
  _WatchedSubtitleBackend({required this.mode});

  final _WatchedMode mode;
  int extractCount = 0;
  int plainExtractCount = 0;
  bool killed = false;
  final Completer<void> started = Completer<void>();
  final Completer<void> finished = Completer<void>();
  final Completer<void> _release = Completer<void>();

  void release() {
    if (!_release.isCompleted) _release.complete();
  }

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async {
    if (args.contains('-hide_banner')) {
      return const FfmpegRunResult(
        returnCode: 1,
        output: '''
  Stream #0:0: Video: h264
  Stream #0:1(jpn): Subtitle: subrip (srt) (default)
  Stream #0:2(eng): Subtitle: subrip (srt)
  Stream #0:3(chi): Subtitle: subrip (srt)
''',
      );
    }
    plainExtractCount++;
    return const FfmpegRunResult(returnCode: 1, output: 'plain run');
  }

  void _writeOutputs(List<String> args) {
    for (int i = 0; i + 2 < args.length; i++) {
      if (args[i] != '-map' || !RegExp(r'^0:s:\d+$').hasMatch(args[i + 1])) {
        continue;
      }
      if (args[i + 2].startsWith('-')) continue;
      final File out = File(args[i + 2]);
      out.parent.createSync(recursive: true);
      out.writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\nこんにちは\n');
    }
  }

  @override
  Future<FfmpegRunResult> runWatched(
    List<String> args,
    FfmpegWatch watch,
  ) async {
    extractCount++;
    if (!started.isCompleted) started.complete();
    try {
      switch (mode) {
        case _WatchedMode.succeed:
          _writeOutputs(args);
          return const FfmpegRunResult(returnCode: 0, output: '');
        case _WatchedMode.stall:
          return FfmpegRunResult(
            returnCode: null,
            output: ffmpegStallMarker(watch.stallTimeout),
          );
        case _WatchedMode.block:
          final Future<void>? cancel = watch.cancel;
          final bool cancelled = await Future.any(<Future<bool>>[
            _release.future.then((_) => false),
            if (cancel != null) cancel.then((_) => true),
          ]);
          if (cancelled) {
            killed = true;
            return const FfmpegRunResult(
              returnCode: null,
              output: kFfmpegCancelledMarker,
            );
          }
          _writeOutputs(args);
          return const FfmpegRunResult(returnCode: 0, output: '');
      }
    } finally {
      if (!finished.isCompleted) finished.complete();
    }
  }

  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) =>
      run(args, timeout);

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) async =>
      const FfmpegRunResult(returnCode: 0, output: '{"format":{}}');
}

class _CustomProbeSubtitleBackend implements FfmpegBackend {
  _CustomProbeSubtitleBackend({required this.probeOutput});

  final String probeOutput;
  final List<int> extractedSubtitleIndices = <int>[];

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async {
    if (args.contains('-hide_banner')) {
      return FfmpegRunResult(returnCode: 1, output: probeOutput);
    }
    for (int i = 0; i < args.length - 2; i++) {
      if (args[i] == '-map' && args[i + 1].startsWith('0:s:')) {
        final int index = int.parse(args[i + 1].substring('0:s:'.length));
        extractedSubtitleIndices.add(index);
        final File output = File(args[i + 2]);
        output.parent.createSync(recursive: true);
        output.writeAsStringSync('''
[Script Info]
ScriptType: v4.00+

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,こんにちは
''');
      }
    }
    return const FfmpegRunResult(returnCode: 0, output: '');
  }

  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) =>
      run(args, timeout);

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) async =>
      const FfmpegRunResult(returnCode: 0, output: '{"format":{}}');
}
