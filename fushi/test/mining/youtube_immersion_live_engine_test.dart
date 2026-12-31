// TODO-1000（BUG-528/522）真网络+真 ffmpeg 端到端：resolveYoutubeSource → 用 controller
// 会设的同款制卡源（miningVideoUrl 抽 GIF、audioStreamUrl 抽音频）跑真 ImmersionMiningEngine，
// 断言产出的 AnkiMiningContext 带真实 GIF 封面 + 真实音频 + 字幕句子。
//
// 依赖真网络（直连 YouTube）+ 本机 ffmpeg，故**默认 skip**，仅 FUSHI_YT_LIVE_ITEST=1 时跑：
//   $env:FUSHI_YT_LIVE_ITEST=1
//   flutter test test/mining/youtube_immersion_live_engine_test.dart
// 纯 host VM（无 libmpv / 无设备 / 不碰用户 DB）——播放器侧证据见
// integration_test/youtube_stream_playback_itest.dart。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart';
import 'package:fushi/src/mining/immersion_mining_engine.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show MiningMediaCompression;

const String _kUrl = 'https://youtu.be/fKMEsvCtlZA';

bool get _live => Platform.environment['FUSHI_YT_LIVE_ITEST'] == '1';

/// 只捕获制卡 context 的假 Anki repo（不连真 Anki——验的是「从直播流抽出的媒体」）。
class _CaptureRepo implements BaseAnkiRepository {
  @override
  Future<MiningFieldMappings?> effectiveFieldMappings({
    MiningRequestOverrides? overrides,
    ExistingNoteTarget? into,
  }) async => null;

  AnkiMiningContext? captured;

  /// 落卡那一刻封面 / 句子音频的字节数。引擎落卡后就删掉本张卡的私有临时目录
  /// （video-30），事后按路径量会扑空。
  int? coverLengthAtImport;
  int? audioLengthAtImport;

  static int? _lengthOf(String? path) =>
      path != null && File(path).existsSync() ? File(path).lengthSync() : null;

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    captured = context;
    coverLengthAtImport = _lengthOf(context.coverPath);
    audioLengthAtImport = _lengthOf(context.sentenceAudioPath);
    return const MineOutcome.success(
      note: AnkiNoteHandle(collection: 'test', noteId: 1),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'live: resolve → engine mines real GIF + audio from stream sources',
    () async {
      final YoutubeResolvedSource src = await resolveYoutubeSource(_kUrl);
      // ignore: avoid_print
      print(
        '[yt-mine] title="${src.title}" cues=${src.cues.length} '
        'muxedFallback=${src.isMuxedFallback} '
        'miningVideoNull=${src.miningVideoUrl == null}',
      );
      expect(src.cues, isNotEmpty, reason: '字幕 cue = 制卡句子来源');

      // controller.miningSource / miningAudioSource 的同款取法（见 video_fushi_page）：
      // GIF/帧从低分辨率 miningVideoUrl（回落 streamUrl），音频从 audio-only。
      final String miningVideo = src.miningVideoUrl ?? src.streamUrl;
      final String? miningAudio = src.audioStreamUrl;

      final Directory tmp = await Directory.systemTemp.createTemp(
        'yt_mine_engine',
      );
      final _CaptureRepo repo = _CaptureRepo();
      final ImmersionMiningResult res = await ImmersionMiningEngine().mine(
        ImmersionMiningRequest(
          source: AnkiMiningSource.video,
          fields: const <String, String>{'expression': 'アンキ'},
          mediaSource: miningVideo,
          audioSource: miningAudio,
          clipStartMs: 5000,
          clipEndMs: 8000,
          sentence: src.cues.first.text,
          documentTitle: src.title,
          requireAudio: true,
        ),
        compression: MiningMediaCompression.compressed,
        tempDir: tmp.path,
        repo: repo,
        // ignore: avoid_print
        onFailure: (String s) => print(
          '[yt-mine] FFMPEG_FAIL '
          '${s.substring(0, s.length < 240 ? s.length : 240)}',
        ),
      );

      // ignore: avoid_print
      print(
        '[yt-mine] aborted=${res.aborted} '
        'cover=${repo.captured?.coverPath} '
        'audio=${repo.captured?.sentenceAudioPath}',
      );
      expect(res.aborted, isFalse, reason: 'GIF+音频都应抽到，制卡不中止');
      final AnkiMiningContext ctx = repo.captured!;
      expect(ctx.coverPath, isNotNull);
      expect(ctx.coverPath, endsWith('.gif'), reason: '封面应是 cue GIF（非降级静帧）');
      expect(repo.coverLengthAtImport, greaterThan(1000));
      expect(ctx.sentenceAudioPath, isNotNull);
      expect(repo.audioLengthAtImport, greaterThan(1000));
      expect(ctx.sentence, isNotEmpty);
      expect(ctx.source, AnkiMiningSource.video);
    },
    timeout: const Timeout(Duration(minutes: 6)),
    skip: !_live,
  );
}
