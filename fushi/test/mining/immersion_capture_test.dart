import 'dart:io';
import 'dart:typed_data';

import 'package:analyzer/dart/ast/ast.dart'
    show CompilationUnit, Expression, MethodInvocation;
import 'package:fushi_engine/mining/sentence_audio_format.dart'
    show SentenceAudioFormat;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/mining_sentence_tts_repository.dart'
    show sentenceTtsAppliesTo;
import 'package:fushi/src/mining/immersion_capture.dart';
import 'package:fushi_anki/fushi_anki_core.dart'
    show
        AnkiMiningContext,
        AnkiMiningSource,
        MiningMosaicRegion,
        SubtitleTrackTexts;
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';

import '../helpers/dart_decl_ast.dart';

ImmersionMinePayload _payload({Uint8List? shot}) => ImmersionMinePayload(
  fields: const {'expression': '走る'},
  sentence: 's',
  netflixVideoId: '81',
  clipStartMs: 1000,
  clipEndMs: 3000,
  screenshotBytes: shot,
);

void main() {
  group('buildImmersionRequest', () {
    test('隐身来源：标题 / 网址带了也丢弃，不用站名或查回来的标题补', () {
      for (final bool private in <bool>[true, false]) {
        final ImmersionMinePayload p = ImmersionMinePayload.fromJson(
          <String, dynamic>{
            'fields': <String, String>{'expression': '走る'},
            'sentence': 's',
            'documentTitle': 'YouTube',
            'sourceUrl': 'https://example.com/v',
            'netflixVideoId': '81',
            'clipStartMs': 1000,
            'clipEndMs': 3000,
            if (private) 'privateSource': true,
          },
        );
        final ImmersionMiningRequest req = buildImmersionRequest(
          p,
          ImmersionCaptureResult(gifBytes: Uint8List.fromList(<int>[1])),
          audioExpected: false,
        );
        expect(p.privateSource, private);
        expect(req.documentTitle, private ? isNull : 'YouTube');
        expect(req.sourceUrl, private ? isNull : 'https://example.com/v');
        expect(p.textContext.documentTitle, private ? isNull : 'YouTube');
        expect(p.cardTitle('站点查回的标题'), private ? isNull : '站点查回的标题');
      }
    });

    test('沉浸卡的每个落卡请求都经 payload.cardTitle 取标题', () {
      int requests = 0;
      for (final String path in <String>[
        'lib/src/mining/immersion_payload_mining.dart',
        'lib/src/mining/immersion_capture.dart',
      ]) {
        for (final CompilationUnit unit in DartSource.file(path).units) {
          for (final Expression request in callsNamed(
            unit,
            'ImmersionMiningRequest',
          )) {
            requests++;
            final Expression? title = namedArgumentOf(request, 'documentTitle');
            expect(
              title is MethodInvocation ? title.methodName.name : title,
              'cardTitle',
              reason: path,
            );
          }
        }
      }
      expect(requests, 3);
    });

    // 拍板台 design-di6Ket2Np7-web-queue：扩展上报的主字幕原文进落卡请求。
    test('扩展 /api/mine 的 subtitleTracks 原样进 request', () {
      const SubtitleTrackTexts tracks = SubtitleTrackTexts(primary: '走る');
      final req = buildImmersionRequest(
        ImmersionMinePayload(
          fields: const {'expression': '走る'},
          sentence: 's',
          subtitleTracks: tracks,
          netflixVideoId: '81',
          clipStartMs: 1000,
          clipEndMs: 3000,
        ),
        ImmersionCaptureResult(
          gifBytes: Uint8List.fromList([1]),
          audioBytes: Uint8List.fromList([2]),
        ),
        audioExpected: true,
      );
      expect(req.subtitleTracks, tracks);
    });

    // BUG-6160 附带：「高级制卡」/ 制卡按钮方案的不要音频 / 不要图片 / 打码进落卡请求。
    test('覆盖项（不要音频 / 不要图片 / 打码）原样进 request；默认都不省', () {
      final ImmersionCaptureResult cap = ImmersionCaptureResult(
        gifBytes: Uint8List.fromList([1]),
        audioBytes: Uint8List.fromList([2]),
      );
      final plain = buildImmersionRequest(_payload(), cap, audioExpected: true);
      expect(plain.omitAudio, isFalse);
      expect(plain.omitCover, isFalse);
      expect(plain.coverMosaic, isEmpty);
      const List<MiningMosaicRegion> mosaic = <MiningMosaicRegion>[
        MiningMosaicRegion(left: 0.1, top: 0.1, right: 0.3, bottom: 0.3),
      ];
      final req = buildImmersionRequest(
        _payload(),
        cap,
        audioExpected: true,
        omitAudio: true,
        omitCover: true,
        coverMosaic: mosaic,
      );
      expect(req.omitAudio, isTrue);
      expect(req.omitCover, isTrue);
      expect(req.coverMosaic, mosaic);
    });

    // ── BUG-2080：卡面时间窗 vs 抽取意图，两层语义拆开 ──────────────────────
    //
    // 修复前这里硬编码 `clipStartMs: 0, clipEndMs: 0`，因为当时 `hasRange` 就是
    // 「窗非空」——填真值会连带打开区间抽取，而 Netflix 前台 `mediaSource == null`
    // 根本没有可裁的源。代价是 `{clip-timestamp}` 对 Netflix **结构性恒空**。
    test('Netflix：扩展上报的时间窗原样透传到 request（{clip-timestamp} 的数据源）', () {
      final req = buildImmersionRequest(
        _payload(),
        ImmersionCaptureResult(
          gifBytes: Uint8List.fromList([1]),
          audioBytes: Uint8List.fromList([2]),
        ),
        audioExpected: true,
      );
      // _payload() 带的是 1000/3000。修复前这两条恒 0。
      expect(req.clipStartMs, 1000);
      expect(req.clipEndMs, 3000);
    });

    test('录屏片段的真实区间 = 扩展实测锚点 + 片段时长；没发锚点按字幕窗', () {
      ImmersionMiningRequest build({int? anchorMs}) => buildImmersionRequest(
        ImmersionMinePayload(
          fields: const <String, String>{'expression': '走る'},
          sentence: 's',
          clipBytes: Uint8List.fromList(<int>[1]),
          clipDurationMs: 4000,
          clipAnchorMs: anchorMs,
          clipStartMs: 1000,
          clipEndMs: 3000,
        ),
        ImmersionCaptureResult(audioBytes: Uint8List.fromList(<int>[2])),
        audioExpected: true,
      );
      expect(build(anchorMs: 700).providedClipWindow, (
        startMs: 700,
        endMs: 4700,
      ));
      expect(build().providedClipWindow, isNull);
    });

    // 这一条是**防回退**守卫：谁要是把 `hasRange` 化简回「窗非空」，它立刻红。
    // 有窗 ≠ 要裁——Netflix 前台有窗（播放器时间轴）但无源（本地零字节）。
    test('Netflix：有卡面窗，但抽取意图仍为假（无 mediaSource/audioSource 可裁）', () {
      final req = buildImmersionRequest(
        _payload(),
        ImmersionCaptureResult(
          gifBytes: Uint8List.fromList([1]),
          audioBytes: Uint8List.fromList([2]),
        ),
        audioExpected: true,
      );
      expect(req.mediaSource, isNull);
      expect(req.audioSource, isNull);
      expect(req.hasClipWindow, true, reason: '窗非空，卡面要渲染时间戳');
      expect(req.hasRange, false, reason: '没有可裁的源 ⇒ 引擎不得走区间抽取路径');
    });

    test('Netflix：payload 没带窗（null）→ 两端 0，两个判据都为假', () {
      final req = buildImmersionRequest(
        ImmersionMinePayload(
          fields: const {'expression': '走る'},
          sentence: 's',
          netflixVideoId: '81',
          screenshotBytes: Uint8List.fromList([9]),
        ),
        const ImmersionCaptureResult(error: 'black frame'),
        audioExpected: false,
      );
      expect(req.clipStartMs, 0);
      expect(req.clipEndMs, 0);
      expect(req.hasClipWindow, false);
      expect(req.hasRange, false);
    });

    test(
      'capture ok with gif+audio -> uses gif cover + audio, requireAudio true',
      () {
        final req = buildImmersionRequest(
          _payload(),
          ImmersionCaptureResult(
            gifBytes: Uint8List.fromList([1]),
            audioBytes: Uint8List.fromList([2]),
          ),
          audioExpected: true,
        );
        expect(req.providedCoverName, 'netflix_clip.gif');
        expect(req.providedCoverBytes, [1]);
        expect(req.providedAudioBytes, [2]);
        expect(
          req.providedAudioName,
          'netflix_audio.${SentenceAudioFormat.aac.extension}',
        );
        expect(req.requireAudio, true);
        expect(req.mediaSource, isNull);
        expect(req.documentTitle, 'Netflix');
      },
    );

    test(
      'capture error -> degrades to screenshot cover, no audio, requireAudio false',
      () {
        final req = buildImmersionRequest(
          _payload(shot: Uint8List.fromList([9])),
          const ImmersionCaptureResult(error: 'black frame'),
          audioExpected: false,
        );
        expect(req.providedCoverName, 'netflix_shot.jpg');
        expect(req.providedCoverBytes, [9]);
        expect(req.providedAudioBytes, isNull);
        expect(req.requireAudio, false);
      },
    );

    test('capture ok but gif missing -> falls back to screenshot cover', () {
      final req = buildImmersionRequest(
        _payload(shot: Uint8List.fromList([7])),
        ImmersionCaptureResult(audioBytes: Uint8List.fromList([2])),
        audioExpected: true,
      );
      expect(req.providedCoverName, 'netflix_shot.jpg');
      expect(req.providedCoverBytes, [7]);
      expect(req.providedAudioBytes, [2]);
      expect(
        req.providedAudioName,
        'netflix_audio.${SentenceAudioFormat.aac.extension}',
      );
      expect(req.requireAudio, true);
    });

    // BUG-1330：封面扩展名必须跟随**实际产出格式**（ImmersionCaptureResult.animatedFormat），
    // 不是硬编码 .gif，也不是用户所选格式 —— 编码器缺失时捕获内部已降级 GIF，按所选格式
    // 拼名会写出 `.avif` 里装 GIF 字节的卡（Anki 按扩展名判 MIME → 封面显示不出来）。
    test('cover name follows the actually produced animated format', () {
      for (final MiningAnimatedFormat format in MiningAnimatedFormat.values) {
        final req = buildImmersionRequest(
          _payload(),
          ImmersionCaptureResult(
            gifBytes: Uint8List.fromList([1]),
            audioBytes: Uint8List.fromList([2]),
            animatedFormat: format,
          ),
          audioExpected: true,
        );
        expect(
          req.providedCoverName,
          'netflix_clip.${format.fileExtension}',
          reason: '$format 的封面扩展名必须是 .${format.fileExtension}。BUG-1330。',
        );
      }
    });

    test('animatedFormat defaults to gif', () {
      const ImmersionCaptureResult r = ImmersionCaptureResult();
      expect(r.animatedFormat, MiningAnimatedFormat.gif);
    });

    test('2A only (skip capture) -> screenshot cover, no audio', () {
      final req = buildImmersionRequest(
        _payload(shot: Uint8List.fromList([5])),
        const ImmersionCaptureResult(error: 'skip'),
        audioExpected: false,
      );
      expect(req.providedCoverBytes, [5]);
      expect(req.providedAudioBytes, isNull);
      expect(req.requireAudio, false);
    });

    // 媒体文件名的前缀是「这份字节哪来的」的来源标记（见 ImmersionMiningEngine 文件头）。
    // 扩展现在会在任意网页（bilibili.com 等）取当前解码帧走同一条 provided 字节路——
    // 那些卡再标成 netflix_* 就是把来源标记写成假的。判据取 Netflix 独有的两个字段：
    // 录制片段字节、或后台软解用的 netflixVideoId。
    test('非 Netflix 来源（网页解码帧）不得标成 netflix_*，标题也不回落 Netflix', () {
      final req = buildImmersionRequest(
        ImmersionMinePayload(
          fields: const {'expression': '正道'},
          sentence: '正道ではなく邪道',
          screenshotBytes: Uint8List.fromList([1, 2, 3]),
        ),
        const ImmersionCaptureResult(error: 'skip'),
        audioExpected: false,
      );
      expect(req.providedCoverName, 'web_shot.jpg');
      expect(
        req.documentTitle,
        'Web',
        reason: '非 Netflix 的卡上写着 Netflix 是错的事实，不是缺省值',
      );
      expect(req.providedCoverBytes, [1, 2, 3]);
      expect(req.requireAudio, false, reason: '截图卡本就无音频，不算失败');
      expect(req.source, AnkiMiningSource.video);
      expect(
        sentenceTtsAppliesTo(
          AnkiMiningContext(sentence: req.sentence, source: req.source),
        ),
        isFalse,
        reason: '视频帧来源不拿例句 TTS 顶替',
      );
    });

    test('普通网页手动框选区域截图（pageOrigin=true）：不标成 video，允许例句 TTS 兜底', () {
      final req = buildImmersionRequest(
        ImmersionMinePayload(
          fields: const {'expression': '正道'},
          sentence: '正道ではなく邪道',
          screenshotBytes: Uint8List.fromList([1, 2, 3]),
          pageOrigin: true,
        ),
        const ImmersionCaptureResult(),
        audioExpected: false,
      );
      expect(req.providedCoverName, 'web_shot.jpg');
      expect(req.source, isNull);
      expect(req.requireAudio, isFalse);
      expect(
        sentenceTtsAppliesTo(
          AnkiMiningContext(sentence: req.sentence, source: req.source),
        ),
        isTrue,
        reason: '普通网页框选截图没有原声，应允许例句 TTS 兜底',
      );
    });

    test('扩展带上来的页面标题优先于任何回落', () {
      final req = buildImmersionRequest(
        ImmersionMinePayload(
          fields: const {'expression': '正道'},
          sentence: 's',
          documentTitle: 'Re:ゼロ 第四季 第13話',
          screenshotBytes: Uint8List.fromList([1]),
        ),
        const ImmersionCaptureResult(error: 'skip'),
        audioExpected: false,
      );
      expect(req.documentTitle, 'Re:ゼロ 第四季 第13話');
    });

    test('Netflix 来源（录制片段/后台软解）的来源标记与标题一字未改', () {
      // 只有 clipBytes、没有 netflixVideoId 时也必须认出是 Netflix 来源。
      final req = buildImmersionRequest(
        ImmersionMinePayload(
          fields: const {'expression': 'x'},
          sentence: 's',
          clipBytes: Uint8List.fromList([1]),
          screenshotBytes: Uint8List.fromList([2]),
        ),
        const ImmersionCaptureResult(error: 'black frame'),
        audioExpected: false,
      );
      expect(req.providedCoverName, 'netflix_shot.jpg');
      expect(req.documentTitle, 'Netflix');
    });
  });
  // PR#1172：来源判据收成唯一原语——封面命名与失败提示语必须问同一个函数，
  // 否则会出现「卡的封面叫 web_shot.jpg，失败提示却说 Netflix 制卡失败」。
  group('immersionPayloadFromNetflix', () {
    test('录制片段字节 = Netflix 捕获路', () {
      expect(
        immersionPayloadFromNetflix(
          ImmersionMinePayload(
            fields: const {'expression': 'x'},
            sentence: 's',
            clipBytes: Uint8List.fromList(<int>[1]),
          ),
        ),
        isTrue,
      );
    });
    test('netflixVideoId = Netflix 后台软解路', () {
      expect(
        immersionPayloadFromNetflix(
          const ImmersionMinePayload(
            fields: {'expression': 'x'},
            sentence: 's',
            netflixVideoId: '81',
            clipStartMs: 0,
            clipEndMs: 1,
          ),
        ),
        isTrue,
      );
    });
    test(
      '两者皆无 = 非 Netflix（primevideo / hulu.jp / tver.jp / bilibili.tv 等）',
      () {
        expect(
          immersionPayloadFromNetflix(
            ImmersionMinePayload(
              fields: const {'expression': 'x'},
              sentence: 's',
              documentTitle: 'Prime Video',
              screenshotBytes: Uint8List.fromList(<int>[1]),
            ),
          ),
          isFalse,
        );
        expect(
          immersionPayloadFromNetflix(
            const ImmersionMinePayload(
              fields: {'expression': 'x'},
              sentence: 's',
            ),
          ),
          isFalse,
        );
      },
    );
  });
}
