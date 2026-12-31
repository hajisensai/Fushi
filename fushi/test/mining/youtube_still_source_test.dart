import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/url_stream_video.dart';
import 'package:fushi/src/mining/immersion_mining_engine.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show FfmpegFailureReporter, MiningMediaCompression;
import 'package:image/image.dart' as img;

/// 反馈 V3wN-M6hXm：YouTube 制卡的静帧按「图片清晰度」挑流，不再与动图共用 ≤360p 的
/// 制卡低清流；清晰流抽不出来时回落低清流，不让整张卡失败。

class _Repo implements BaseAnkiRepository {
  @override
  Future<MiningFieldMappings?> effectiveFieldMappings({
    MiningRequestOverrides? overrides,
    ExistingNoteTarget? into,
  }) async => null;

  Uint8List? cover;

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    // 私有临时目录随落卡删掉：封面字节当场读走。
    cover = await File(context.coverPath!).readAsBytes();
    return const MineOutcome.success(
      note: AnkiNoteHandle(collection: 'test', noteId: 1),
    );
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

YoutubeVideoVariant _tier(int width, int height) => YoutubeVideoVariant(
  height: height,
  width: width,
  label: '${height}p',
  videoUrl: 'v$height',
  codec: 'avc1',
);

YoutubeVariantSet _set(List<YoutubeVideoVariant> variants) =>
    YoutubeVariantSet(variants: variants, audioStreamUrl: 'a', defaultIndex: 0);

void main() {
  group('pickYoutubeStillVideoUrl', () {
    final YoutubeVariantSet landscape = _set(<YoutubeVideoVariant>[
      _tier(3840, 2160),
      _tier(2560, 1440),
      _tier(1920, 1080),
      _tier(1280, 720),
      _tier(854, 480),
      _tier(640, 360),
    ]);

    test('取够用的最低档：1000px 上限 → 720p', () {
      expect(pickYoutubeStillVideoUrl(landscape, maxLongEdge: 1000), 'v720');
    });

    test('原图直通与 2000px 上限都取 1080p，不去解 4K', () {
      expect(pickYoutubeStillVideoUrl(landscape, maxLongEdge: 0), 'v1080');
      expect(pickYoutubeStillVideoUrl(landscape, maxLongEdge: 2000), 'v1080');
    });

    test('没有一档够用时取最高档', () {
      expect(
        pickYoutubeStillVideoUrl(
          _set(<YoutubeVideoVariant>[_tier(854, 480), _tier(640, 360)]),
          maxLongEdge: 1000,
        ),
        'v480',
      );
    });

    test('竖屏视频按高度算长边', () {
      expect(
        pickYoutubeStillVideoUrl(
          _set(<YoutubeVideoVariant>[
            _tier(1080, 1920),
            _tier(720, 1280),
            _tier(480, 854),
          ]),
          maxLongEdge: 0,
        ),
        'v1920',
      );
    });

    test('没有分离流 → null', () {
      expect(pickYoutubeStillVideoUrl(null, maxLongEdge: 1000), isNull);
      expect(
        pickYoutubeStillVideoUrl(
          _set(const <YoutubeVideoVariant>[]),
          maxLongEdge: 1000,
        ),
        isNull,
      );
    });
  });

  test('app 内 YouTube 播放：客户端按图片清晰度给出静帧流（经中继）', () async {
    final UrlStreamVideoClient client = UrlStreamVideoClient(
      streamUrl: 'play',
      miningVideoUrl: 'muxed360',
      youtubeVariants: _set(<YoutubeVideoVariant>[
        _tier(1920, 1080),
        _tier(1280, 720),
      ]),
      youtubeStreamRelay: (String url, Map<String, String> headers) async =>
          'relay:$url',
    );
    addTearDown(client.close);
    expect(await client.miningStillSource(maxLongEdge: 1000)!(), 'relay:v720');
    final UrlStreamVideoClient plain = UrlStreamVideoClient(streamUrl: 'x');
    addTearDown(plain.close);
    expect(plain.miningStillSource(maxLongEdge: 1000), isNull);
  });

  group('引擎', () {
    late Directory tmp;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('still_source');
    });
    tearDown(() => tmp.delete(recursive: true));

    Future<({ImmersionMiningResult result, _Repo repo, List<String> inputs})>
    mine({
      required VideoMiningImageMode mode,
      required Future<String?> Function()? stillSource,
      bool stillBroken = false,
      List<String>? coverFailures,
    }) async {
      final _Repo repo = _Repo();
      final List<String> inputs = <String>[];
      final ImmersionMiningResult result =
          await ImmersionMiningEngine(
            gifExtractor:
                ({
                  required String inputPath,
                  required int startMs,
                  required int endMs,
                  required String outputPath,
                  int fps = 0,
                  int width = 0,
                  MiningAnimatedFormat format = MiningAnimatedFormat.gif,
                  bool diagnosticOnly = false,
                  FfmpegFailureReporter? onFailure,
                  String? tlsPinSha256,
                  Map<String, String> httpHeaders = const <String, String>{},
                }) async => null,
            frameExtractor:
                ({
                  required String inputPath,
                  required String outputPath,
                  double atSeconds = 0,
                  FfmpegFailureReporter? onFailure,
                  String? tlsPinSha256,
                  Map<String, String> httpHeaders = const <String, String>{},
                  bool diagnosticOnly = false,
                }) async {
                  inputs.add(inputPath);
                  final bool sharp = inputPath == 'sharp';
                  if (sharp && stillBroken) {
                    onFailure?.call('403');
                    return null;
                  }
                  final img.Image frame = sharp
                      ? img.Image(width: 1280, height: 720)
                      : img.Image(width: 640, height: 360);
                  await File(outputPath).writeAsBytes(img.encodeJpg(frame));
                  return outputPath;
                },
          ).mine(
            ImmersionMiningRequest(
              fields: const <String, String>{'expression': 'x'},
              clipStartMs: 1000,
              clipEndMs: 2000,
              sentence: 's',
              mediaSource: 'low',
              stillSource: stillSource,
              source: AnkiMiningSource.video,
              omitAudio: true,
              imageMode: mode,
            ),
            compression: MiningMediaCompression.compressed,
            tempDir: tmp.path,
            repo: repo,
            onCoverFailure: coverFailures?.add,
          );
      return (result: result, repo: repo, inputs: inputs);
    }

    int longEdgeOf(Uint8List bytes) {
      final img.Image decoded = img.decodeImage(bytes)!;
      return decoded.width > decoded.height ? decoded.width : decoded.height;
    }

    test('静态档从清晰流抽，并缩到截图长边上限', () async {
      final r = await mine(
        mode: VideoMiningImageMode.subtitleStart,
        stillSource: () async => 'sharp',
      );
      expect(r.result.aborted, isFalse);
      expect(r.inputs, <String>['sharp']);
      expect(longEdgeOf(r.repo.cover!), 1000);
    });

    test('动图失败降级的单帧同样从清晰流抽', () async {
      final r = await mine(
        mode: VideoMiningImageMode.gif,
        stillSource: () async => 'sharp',
      );
      expect(r.result.degradedToStill, isTrue);
      expect(longEdgeOf(r.repo.cover!), 1000);
    });

    test('清晰流抽不出来：回落低清流，不报封面失败', () async {
      final List<String> failures = <String>[];
      final r = await mine(
        mode: VideoMiningImageMode.subtitleStart,
        stillSource: () async => 'sharp',
        stillBroken: true,
        coverFailures: failures,
      );
      expect(r.result.aborted, isFalse);
      expect(r.inputs.last, 'low');
      expect(longEdgeOf(r.repo.cover!), 640);
      expect(failures, isEmpty);
    });

    test('取流本身抛错 / 没有单独的静帧流：照旧从制卡源抽', () async {
      final thrown = await mine(
        mode: VideoMiningImageMode.subtitleStart,
        stillSource: () async => throw const SocketException('relay down'),
      );
      expect(thrown.inputs, <String>['low']);
      final none = await mine(
        mode: VideoMiningImageMode.subtitleStart,
        stillSource: null,
      );
      expect(none.inputs, <String>['low']);
    });
  });
}
