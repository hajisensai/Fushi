import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_export.dart';

void main() {
  // 拍板 GQoBc2cIjq（选 b）取代 BUG-968 的「不一致只渲选区」契约：画面恒显示覆盖
  // 这段音频的完整 cue 文本。纯函数行为见 audiobook_clip_selection_emphasis_test.dart。
  group('exported card text follows the audio it carries', () {
    test('reader plan renders cue text and emphasizes the selection', () {
      final String source = File(
        'lib/src/pages/implementations/reader_fushi/audiobook.part.dart',
      ).readAsStringSync();
      final int exportable = source.indexOf('if (!result.isExportable) return');
      final int emphasis = source.indexOf(
        'audiobookClipSelectionEmphasis(',
        exportable,
      );
      final int renderCueText = source.indexOf(
        'text: plan.cueSpans[i].text',
        emphasis,
      );
      expect(exportable, greaterThanOrEqualTo(0));
      expect(emphasis, greaterThan(exportable));
      expect(renderCueText, greaterThan(emphasis));
      expect(
        source.indexOf('emphasis: i < plan.selectionEmphasis.length', emphasis),
        greaterThan(renderCueText),
        reason: '逐句帧必须带上选区强调',
      );
      // 动态失败后的静态回退同样显示同一组句段（文本 + 振假名；音频仍是整段 cue 窗口）。
      expect(source, contains('audiobookClipCardText(dynamicPlan.cueSpans)'));
      final int still = source.indexOf('renderAudiobookClipStillViaWebView(');
      expect(still, greaterThanOrEqualTo(0));
      expect(
        source.indexOf('segments: segments,', still),
        greaterThan(still),
        reason: '静态回退必须渲与动态帧同一份 segments',
      );
    });
  });

  group('every synthesized clip explicitly carries the audio input', () {
    void expectExplicitMaps(List<String> args) {
      expect(
        args,
        containsAllInOrder(<String>['-map', '0:v:0', '-map', '1:a:0']),
      );
      expect(args, containsAllInOrder(<String>['-c:a', 'aac']));
      // BUG-2011：输出是 mp4，ffmpeg 默认等价 `-map_chapters 0`。只要有一路输入带
      // 章节，mp4 muxer 就会建一条与最后一个章节等长的 chapter text track，把
      // mvhd.duration 拉满（几秒的片段显示成整本的进度条）。今天两路输入都不带章节
      // （图片/帧序列 + 已裁好的裸 ADTS .aac），但那是靠调用方维持的隐式契约；
      // 就地钉死比指望远处的约定不被改动可靠，且没有章节可丢时它是空操作。
      expect(args, containsAllInOrder(<String>['-map_chapters', '-1']));
    }

    test('static card maps video input 0 and audio input 1', () {
      expectExplicitMaps(
        buildFfmpegImageAudioToVideoArgs(
          imagePath: '/card.jpg',
          audioPath: '/clip.aac',
          outputPath: '/clip.mp4',
          durationMs: 2500,
        ),
      );
    });

    test('dynamic frame sequence maps video input 0 and audio input 1', () {
      expectExplicitMaps(
        buildFfmpegImageSeqAudioToVideoArgs(
          framesDir: '/frames',
          audioPath: '/clip.aac',
          outputPath: '/clip.mp4',
          durationMs: 2500,
        ),
      );
    });

    test('BUG-1243 mobile share exposes one self-contained video only', () {
      // TODO-2357：两端产物统一 H.264/.mp4，mime 恒 video/mp4（不再按编码器分叉）。
      final List<AudiobookClipShareAttachment> attachments =
          audiobookClipMobileShareAttachments(videoPath: '/tmp/clip.mp4');
      expect(attachments, hasLength(1));
      expect(attachments.single.path, '/tmp/clip.mp4');
      expect(attachments.single.mimeType, 'video/mp4');
      expect(
        attachments.where(
          (AudiobookClipShareAttachment attachment) =>
              attachment.mimeType.startsWith('audio/'),
        ),
        isEmpty,
        reason: 'AAC is an intermediate file, never a second share attachment',
      );
    });
  });
}
