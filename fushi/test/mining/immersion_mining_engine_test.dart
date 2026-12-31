import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/mining/sentence_audio_format.dart'
    show SentenceAudioFormat;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/src/mining/immersion_mining_engine.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show MiningMediaCompression, FfmpegFailureReporter;

class _FakeRepo implements BaseAnkiRepository {
  @override
  Future<MiningFieldMappings?> effectiveFieldMappings({
    MiningRequestOverrides? overrides,
    ExistingNoteTarget? into,
  }) async => mappings == null
      ? null
      : MiningFieldMappings(store: MiningCardStore.anki, byField: mappings!);

  /// 目标笔记的字段映射；null = 读不到（按「要」处理）。
  Map<String, String>? mappings;

  AnkiMiningContext? minedContext;
  int? updatedNoteId;

  /// 落卡那一刻封面文件的字节数。引擎落卡后就删掉本张卡的私有临时目录（video-30），
  /// 事后按路径量会扑空。
  int? coverLengthAtImport;

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    minedContext = context;
    final String? cover = context.coverPath;
    coverLengthAtImport = cover != null && File(cover).existsSync()
        ? File(cover).lengthSync()
        : null;
    return const MineOutcome.success(
      note: AnkiNoteHandle(collection: 'test', noteId: 42),
    );
  }

  @override
  Future<MineOutcome> updateMinedNote({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    updatedNoteId = note.noteId;
    minedContext = context;
    return const MineOutcome.success(
      note: AnkiNoteHandle(collection: 'test', noteId: 99),
    );
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late Directory tmp;
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('immersion_engine');
  });
  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  ImmersionMiningEngine build({
    required GifExtractor gif,
    required AudioExtractor audio,
    required FrameExtractor frame,
    RemoteAudioMaterializer? materializer,
  }) => ImmersionMiningEngine(
    gifExtractor: gif,
    audioExtractor: audio,
    frameExtractor: frame,
    audioMaterializer: materializer,
  );

  Future<String?> okGif({
    required String inputPath,
    required int startMs,
    required int endMs,
    required String outputPath,
    int fps = 8,
    int width = 320,
    MiningAnimatedFormat format = MiningAnimatedFormat.gif,
    bool diagnosticOnly = false,
    FfmpegFailureReporter? onFailure,
    String? tlsPinSha256,
    Map<String, String> httpHeaders = const {},
  }) async => outputPath;
  Future<String?> nullGif({
    required String inputPath,
    required int startMs,
    required int endMs,
    required String outputPath,
    int fps = 8,
    int width = 320,
    MiningAnimatedFormat format = MiningAnimatedFormat.gif,
    bool diagnosticOnly = false,
    FfmpegFailureReporter? onFailure,
    String? tlsPinSha256,
    Map<String, String> httpHeaders = const {},
  }) async => null;
  Future<String?> okAudio({
    required String inputPath,
    required int startMs,
    required int endMs,
    required String outputPath,
    int? audioStreamIndex,
    int? audioStreamCount,
    FfmpegFailureReporter? onFailure,
    int audioChannels = 1,
    String audioBitrate = '64k',
    String? tlsPinSha256,
    Map<String, String> httpHeaders = const {},
    double? gainDb,
  }) async => outputPath;
  Future<String?> nullAudio({
    required String inputPath,
    required int startMs,
    required int endMs,
    required String outputPath,
    int? audioStreamIndex,
    int? audioStreamCount,
    FfmpegFailureReporter? onFailure,
    int audioChannels = 1,
    String audioBitrate = '64k',
    String? tlsPinSha256,
    Map<String, String> httpHeaders = const {},
    double? gainDb,
  }) async => null;
  Future<String?> okFrame({
    required String inputPath,
    required String outputPath,
    double atSeconds = 10.0,
    FfmpegFailureReporter? onFailure,
    String? tlsPinSha256,
    Map<String, String> httpHeaders = const {},
    bool diagnosticOnly = false,
  }) async => outputPath;
  Future<String?> nullFrame({
    required String inputPath,
    required String outputPath,
    double atSeconds = 10.0,
    FfmpegFailureReporter? onFailure,
    String? tlsPinSha256,
    Map<String, String> httpHeaders = const {},
    bool diagnosticOnly = false,
  }) async => null;

  test(
    'queued source review preserves identity and updates its bound note',
    () async {
      final repo = _FakeRepo();
      final source = CardSourceLink(
        kind: CardSourceKind.video,
        uid: 'video/中文 第1话',
        sourceId: CardSourceLink.newSourceId(),
        episodeIndex: 0,
        startMs: 1000,
        endMs: 3000,
        fingerprint: List<String>.filled(64, 'a').join(),
      );
      AnkiMiningContext? edited;
      final res = await build(gif: okGif, audio: okAudio, frame: okFrame).mine(
        ImmersionMiningRequest(
          source: AnkiMiningSource.video,
          fields: const {'expression': '走る'},
          mediaSource: '/fake/video.mp4',
          clipStartMs: 1000,
          clipEndMs: 3000,
          sentence: '走り出した。',
          sourceLinkResolver: () async => source,
          sourceReviewMine:
              ({
                required String rawPayloadJson,
                required AnkiMiningContext context,
              }) async {
                edited = context;
                return const MineOutcome.success(
                  note: AnkiNoteHandle(collection: 'test', noteId: 77),
                );
              },
        ),
        compression: MiningMediaCompression.compressed,
        tempDir: tmp.path,
        repo: repo,
      );
      expect(res.aborted, isFalse);
      expect(edited!.sourceLink, same(source));
      expect(repo.minedContext, isNull);
      expect((res.outcome as MineOutcome).note?.noteId, 77);
    },
  );

  // 反馈 LzfL3Q7xk1：不要图片 / 只要截图时制卡照样很慢。
  group('没有字段要的媒体不抽', () {
    Future<
      ({_FakeRepo repo, List<String> extracted, ImmersionMiningResult res})
    >
    mine(
      Map<String, String>? mappings, {
      VideoMiningImageMode imageMode = VideoMiningImageMode.gif,
    }) async {
      final _FakeRepo repo = _FakeRepo()..mappings = mappings;
      final List<String> extracted = <String>[];
      final ImmersionMiningResult res =
          await ImmersionMiningEngine(
            gifExtractor:
                ({
                  required String inputPath,
                  required int startMs,
                  required int endMs,
                  required String outputPath,
                  int fps = 8,
                  int width = 320,
                  MiningAnimatedFormat format = MiningAnimatedFormat.gif,
                  bool diagnosticOnly = false,
                  FfmpegFailureReporter? onFailure,
                  String? tlsPinSha256,
                  Map<String, String> httpHeaders = const {},
                }) async {
                  extracted.add('gif');
                  return outputPath;
                },
            audioExtractor:
                ({
                  required String inputPath,
                  required int startMs,
                  required int endMs,
                  required String outputPath,
                  int? audioStreamIndex,
                  int? audioStreamCount,
                  FfmpegFailureReporter? onFailure,
                  int audioChannels = 1,
                  String audioBitrate = '64k',
                  String? tlsPinSha256,
                  Map<String, String> httpHeaders = const {},
                  double? gainDb,
                }) async {
                  extracted.add('audio');
                  return outputPath;
                },
            frameExtractor: okFrame,
          ).mine(
            ImmersionMiningRequest(
              source: AnkiMiningSource.video,
              fields: const {'expression': '走る'},
              mediaSource: '/fake/video.mp4',
              clipStartMs: 1000,
              clipEndMs: 3000,
              sentence: '走る',
              imageMode: imageMode,
            ),
            compression: MiningMediaCompression.compressed,
            tempDir: tmp.path,
            repo: repo,
          );
      return (repo: repo, extracted: extracted, res: res);
    }

    test('没有图片字段 → 只抽句子音频', () async {
      final result = await mine(const <String, String>{
        'Audio': '{sentence-audio}',
      });
      expect(result.res.aborted, isFalse);
      expect(result.extracted, <String>['audio']);
      expect(result.repo.minedContext!.coverPath, isNull);
    });

    test('没有句子音频字段 → 只抽图片，也不因缺音频中止', () async {
      final result = await mine(const <String, String>{
        'Picture': '{card-image}',
      });
      expect(result.res.aborted, isFalse);
      expect(result.extracted, <String>['gif']);
      expect(result.repo.minedContext!.sentenceAudioPath, isNull);
    });

    test('两样都没有字段 → 什么都不抽，照常出文字卡', () async {
      final result = await mine(const <String, String>{
        'Word': '{expression}',
      }, imageMode: VideoMiningImageMode.videoClip);
      expect(result.res.aborted, isFalse);
      expect(result.extracted, isEmpty);
    });

    test('没有图片字段、来源又没有音频 → 仍出卡，不当成抽取失败', () async {
      final _FakeRepo repo = _FakeRepo()
        ..mappings = const <String, String>{'Word': '{expression}'};
      final ImmersionMiningResult res =
          await build(gif: nullGif, audio: nullAudio, frame: nullFrame).mine(
            ImmersionMiningRequest(
              source: AnkiMiningSource.video,
              fields: const {'expression': '走る'},
              clipStartMs: -1,
              clipEndMs: -1,
              providedCoverBytes: Uint8List.fromList(<int>[1, 2, 3]),
              sentence: '走る',
              requireAudio: false,
            ),
            compression: MiningMediaCompression.compressed,
            tempDir: tmp.path,
            repo: repo,
          );
      expect(res.aborted, isFalse);
      expect(repo.minedContext, isNotNull);
    });

    test('映射读不到 → 照抽', () async {
      final result = await mine(null);
      expect(result.extracted, unorderedEquals(<String>['gif', 'audio']));
    });

    test('一个字段都没配 → 照抽（还没配置，不是不要）', () async {
      final result = await mine(const <String, String>{});
      expect(result.extracted, unorderedEquals(<String>['gif', 'audio']));
    });
  });

  test('来源指纹与媒体抽取并行，不挡抽取', () async {
    final Completer<CardSourceLink?> link = Completer<CardSourceLink?>();
    final Completer<void> audioStarted = Completer<void>();
    final _FakeRepo repo = _FakeRepo();
    final Future<ImmersionMiningResult> pending =
        build(
          gif: okGif,
          audio:
              ({
                required String inputPath,
                required int startMs,
                required int endMs,
                required String outputPath,
                int? audioStreamIndex,
                int? audioStreamCount,
                FfmpegFailureReporter? onFailure,
                int audioChannels = 1,
                String audioBitrate = '64k',
                String? tlsPinSha256,
                Map<String, String> httpHeaders = const {},
                double? gainDb,
              }) async {
                audioStarted.complete();
                return outputPath;
              },
          frame: okFrame,
        ).mine(
          ImmersionMiningRequest(
            source: AnkiMiningSource.video,
            fields: const {'expression': '走る'},
            mediaSource: '/fake/video.mp4',
            clipStartMs: 1000,
            clipEndMs: 3000,
            sentence: '走る',
            sourceLinkResolver: () => link.future,
          ),
          compression: MiningMediaCompression.compressed,
          tempDir: tmp.path,
          repo: repo,
        );
    await audioStarted.future.timeout(const Duration(seconds: 10));
    expect(repo.minedContext, isNull, reason: '指纹没出来之前不落卡');
    link.complete(null);
    expect((await pending).aborted, isFalse);
    expect(repo.minedContext, isNotNull);
  });

  test('failed source fingerprint aborts before creating any note', () async {
    final repo = _FakeRepo();
    final res = await build(gif: okGif, audio: okAudio, frame: okFrame).mine(
      ImmersionMiningRequest(
        source: AnkiMiningSource.video,
        fields: const {'expression': '走る'},
        clipStartMs: 1000,
        clipEndMs: 3000,
        sentence: '走る',
        sourceLinkResolver: () async =>
            throw const FileSystemException('changed'),
      ),
      compression: MiningMediaCompression.compressed,
      tempDir: tmp.path,
      repo: repo,
    );
    expect(res.aborted, isTrue);
    expect(res.abortReason, contains('identity could not be verified'));
    expect(repo.minedContext, isNull);
  });

  test('gif+audio success builds context and calls mineEntry', () async {
    final repo = _FakeRepo();
    final res = await build(gif: okGif, audio: okAudio, frame: okFrame).mine(
      const ImmersionMiningRequest(
        source: AnkiMiningSource.video,
        fields: {'expression': '走る'},
        mediaSource: '/fake/video.mp4',
        clipStartMs: 1000,
        clipEndMs: 3000,
        sentence: '走り出した。',
        subtitleTracks: SubtitleTrackTexts(
          primary: '走り出した。',
          cues: <SubtitleCueTiming>[
            SubtitleCueTiming(text: '前', startMs: 0, endMs: 900),
            SubtitleCueTiming(text: '走り出した。', startMs: 1200, endMs: 4000),
          ],
        ),
      ),
      compression: MiningMediaCompression.compressed,
      tempDir: tmp.path,
      repo: repo,
    );
    expect(res.aborted, false);
    // `{subtitle-timings}`：按最终片段区间裁、换成相对秒；context 不再带播放器轴的逐句时间。
    expect(
      repo.minedContext!.subtitleTimings,
      '[{"text":"走り出した。","start":0.2,"end":2.0}]',
    );
    expect(
      repo.minedContext!.subtitleTracks,
      const SubtitleTrackTexts(primary: '走り出した。'),
    );
    expect(repo.minedContext!.sentence, '走り出した。');
    expect(repo.minedContext!.coverPath, endsWith('.gif'));
    expect(
      repo.minedContext!.sentenceAudioPath,
      endsWith('immersion_audio.${SentenceAudioFormat.aac.extension}'),
    );
    expect(repo.minedContext!.source, AnkiMiningSource.video);
    // 片段时间窗必须原样接进落卡 context（渲染 `{clip-timestamp}` 的唯一来源）。
    // 引擎是「制卡请求 → 落卡 context」的唯一收口：这里漏传，视频页真实制卡就没有
    // 时间窗，而直调渲染器 / 直造 context 的测试结构上照不到这根线。
    expect(repo.minedContext!.clipStartMs, 1000);
    expect(repo.minedContext!.clipEndMs, 3000);
  });

  test('{subtitle-timings}：外部给字节的来源按片段真实区间算，不按字幕窗', () async {
    final repo = _FakeRepo();
    await build(gif: okGif, audio: okAudio, frame: okFrame).mine(
      ImmersionMiningRequest(
        source: AnkiMiningSource.video,
        fields: const {'expression': '走る'},
        clipStartMs: 1000,
        clipEndMs: 3000,
        providedClipWindow: (startMs: 600, endMs: 3400),
        providedAudioBytes: Uint8List.fromList(<int>[1]),
        providedAudioName: 'a.aac',
        sentence: '走る',
        subtitleTracks: const SubtitleTrackTexts(
          cues: <SubtitleCueTiming>[
            SubtitleCueTiming(text: '走る', startMs: 1000, endMs: 3000),
          ],
        ),
      ),
      compression: MiningMediaCompression.compressed,
      tempDir: tmp.path,
      repo: repo,
    );
    expect(
      repo.minedContext!.subtitleTimings,
      '[{"text":"走る","start":0.4,"end":2.4}]',
    );
  });

  test(
    'BUG-1004 remoteAudioClipper 命中远端流 → 用 host 端裁产物、不调 ffmpeg 音频抽取',
    () async {
      final repo = _FakeRepo();
      bool audioCalled = false;
      bool clipperCalled = false;
      Future<String?> trackingAudio({
        required String inputPath,
        required int startMs,
        required int endMs,
        required String outputPath,
        int? audioStreamIndex,
        int? audioStreamCount,
        FfmpegFailureReporter? onFailure,
        int audioChannels = 1,
        String audioBitrate = '64k',
        String? tlsPinSha256,
        Map<String, String> httpHeaders = const {},
        double? gainDb,
      }) async {
        audioCalled = true;
        return outputPath;
      }

      final res = await build(gif: okGif, audio: trackingAudio, frame: okFrame)
          .mine(
            ImmersionMiningRequest(
              source: AnkiMiningSource.video,
              fields: const {'expression': '走る'},
              // 互联 host 自签 https 流：client ffmpeg 打不开，改走 host 端裁。
              mediaSource:
                  'https://host.example:38765/api/library/videos/v/stream?token=x',
              clipStartMs: 1000,
              clipEndMs: 3000,
              sentence: '走り出した。',
              remoteAudioClipper:
                  ({
                    required int startMs,
                    required int endMs,
                    required String outputPath,
                  }) async {
                    clipperCalled = true;
                    expect(startMs, 1000);
                    expect(endMs, 3000);
                    return outputPath;
                  },
            ),
            compression: MiningMediaCompression.compressed,
            tempDir: tmp.path,
            repo: repo,
          );
      expect(res.aborted, false);
      expect(clipperCalled, true, reason: 'host 端裁切器应被调用');
      expect(audioCalled, false, reason: 'host 端裁命中后不得再对远端 URL 跑 ffmpeg 抽取');
      expect(
        repo.minedContext!.sentenceAudioPath,
        endsWith('immersion_audio_host.aac'),
      );
    },
  );

  test('BUG-1004 remoteAudioClipper 返回 null → 回退 ffmpeg-over-URL 抽取', () async {
    final repo = _FakeRepo();
    bool audioCalled = false;
    Future<String?> trackingAudio({
      required String inputPath,
      required int startMs,
      required int endMs,
      required String outputPath,
      int? audioStreamIndex,
      int? audioStreamCount,
      FfmpegFailureReporter? onFailure,
      int audioChannels = 1,
      String audioBitrate = '64k',
      String? tlsPinSha256,
      Map<String, String> httpHeaders = const {},
      double? gainDb,
    }) async {
      audioCalled = true;
      return outputPath;
    }

    final res = await build(gif: okGif, audio: trackingAudio, frame: okFrame)
        .mine(
          ImmersionMiningRequest(
            source: AnkiMiningSource.video,
            fields: const {'expression': '走る'},
            mediaSource:
                'https://host.example:38765/api/library/videos/v/stream?token=x',
            clipStartMs: 1000,
            clipEndMs: 3000,
            sentence: '走り出した。',
            // 老 host 无 clipaudio 端点 / 网络失败：裁切器返 null。
            remoteAudioClipper:
                ({
                  required int startMs,
                  required int endMs,
                  required String outputPath,
                }) async => null,
          ),
          compression: MiningMediaCompression.compressed,
          tempDir: tmp.path,
          repo: repo,
        );
    expect(res.aborted, false);
    expect(
      audioCalled,
      true,
      reason: 'host 端裁返 null 后必须回退直连 ffmpeg 抽取（Never break userspace）',
    );
    expect(
      repo.minedContext!.sentenceAudioPath,
      endsWith('immersion_audio.${SentenceAudioFormat.aac.extension}'),
    );
  });

  test(
    'provided audio bytes use the platform-aware immersion audio filename',
    () async {
      final repo = _FakeRepo();
      await build(gif: nullGif, audio: nullAudio, frame: nullFrame).mine(
        ImmersionMiningRequest(
          source: AnkiMiningSource.video,
          fields: const {'expression': 'x'},
          clipStartMs: 0,
          clipEndMs: 0,
          sentence: 's',
          providedAudioBytes: Uint8List.fromList(<int>[1, 2, 3]),
        ),
        compression: MiningMediaCompression.compressed,
        tempDir: tmp.path,
        repo: repo,
      );
      expect(
        repo.minedContext!.sentenceAudioPath,
        endsWith('immersion_audio.${SentenceAudioFormat.aac.extension}'),
      );
    },
  );

  test('gif fails -> frame fallback yields still cover', () async {
    final repo = _FakeRepo();
    final res = await build(gif: nullGif, audio: okAudio, frame: okFrame).mine(
      const ImmersionMiningRequest(
        source: AnkiMiningSource.video,
        fields: {'expression': 'x'},
        mediaSource: '/v.mp4',
        clipStartMs: 0,
        clipEndMs: 2000,
        sentence: 's',
      ),
      compression: MiningMediaCompression.compressed,
      tempDir: tmp.path,
      repo: repo,
    );
    expect(res.degradedToStill, true);
    expect(repo.minedContext!.coverPath, endsWith('.jpg'));
  });

  test(
    'large GIF keeps the selected quality and is not size-downgraded',
    () async {
      final repo = _FakeRepo();
      final List<({int fps, int width})> calls = <({int fps, int width})>[];
      Future<String?> largeGif({
        required String inputPath,
        required int startMs,
        required int endMs,
        required String outputPath,
        int fps = 8,
        int width = 320,
        MiningAnimatedFormat format = MiningAnimatedFormat.gif,
        bool diagnosticOnly = false,
        FfmpegFailureReporter? onFailure,
        String? tlsPinSha256,
        Map<String, String> httpHeaders = const {},
      }) async {
        calls.add((fps: fps, width: width));
        await File(
          outputPath,
        ).writeAsBytes(List<int>.filled(5 * 1024 * 1024, 0));
        return outputPath;
      }

      final res = await build(gif: largeGif, audio: okAudio, frame: okFrame)
          .mine(
            const ImmersionMiningRequest(
              source: AnkiMiningSource.video,
              fields: {'expression': 'x'},
              mediaSource: '/v.mp4',
              clipStartMs: 0,
              clipEndMs: 4000,
              sentence: 's',
            ),
            compression: MiningMediaCompression.highFidelity,
            tempDir: tmp.path,
            repo: repo,
          );

      expect(calls, <({int fps, int width})>[(fps: 12, width: 720)]);
      expect(res.degradedToStill, isFalse);
      expect(repo.minedContext!.coverPath, endsWith('immersion_clip.gif'));
      expect(repo.coverLengthAtImport, greaterThan(4 * 1024 * 1024));
    },
  );

  test('requireAudio && audio missing -> abort, no mine', () async {
    final repo = _FakeRepo();
    final res = await build(gif: okGif, audio: nullAudio, frame: nullFrame)
        .mine(
          const ImmersionMiningRequest(
            source: AnkiMiningSource.video,
            fields: {'expression': 'x'},
            mediaSource: '/v.mp4',
            clipStartMs: 0,
            clipEndMs: 2000,
            sentence: 's',
          ),
          compression: MiningMediaCompression.compressed,
          tempDir: tmp.path,
          repo: repo,
        );
    expect(res.aborted, true);
    expect(repo.minedContext, isNull);
  });

  test('requireAudio=false (netflix 2A) allows still-only card', () async {
    final repo = _FakeRepo();
    final res = await build(gif: nullGif, audio: nullAudio, frame: okFrame)
        .mine(
          const ImmersionMiningRequest(
            source: AnkiMiningSource.video,
            fields: {'expression': 'x'},
            mediaSource: '/v.mp4',
            clipStartMs: 0,
            clipEndMs: 2000,
            sentence: 's',
            requireAudio: false,
          ),
          compression: MiningMediaCompression.compressed,
          tempDir: tmp.path,
          repo: repo,
        );
    expect(res.aborted, false);
    expect(repo.minedContext!.sentenceAudioPath, isNull);
    expect(repo.minedContext!.coverPath, endsWith('.jpg'));
  });

  // TODO-1314(B5) / PR#1172: 物化判据是「谁在限速」而不是「有没有分离音轨」——`range=` 查询参数
  // 分片是 googlevideo 专属绕行，所以 fixture 必须用真的 googlevideo 主机名（旧 fixture
  // `audio-only.example` 只满足旧的形状判据，与用例名里的 youtube split 不一致）。
  test(
    'audioSource (youtube split) is materialized locally then cut (TODO-1314 B5)',
    () async {
      final repo = _FakeRepo();
      String? gifInput;
      String? audioInput;
      String? materializedUrl;
      final String localAudio = '${tmp.path}/materialized_audio_src';
      Future<String?> capGif({
        required String inputPath,
        required int startMs,
        required int endMs,
        required String outputPath,
        int fps = 8,
        int width = 320,
        MiningAnimatedFormat format = MiningAnimatedFormat.gif,
        bool diagnosticOnly = false,
        FfmpegFailureReporter? onFailure,
        String? tlsPinSha256,
        Map<String, String> httpHeaders = const {},
      }) async {
        gifInput = inputPath;
        return outputPath;
      }

      Future<String?> capAudio({
        required String inputPath,
        required int startMs,
        required int endMs,
        required String outputPath,
        int? audioStreamIndex,
        int? audioStreamCount,
        FfmpegFailureReporter? onFailure,
        int audioChannels = 1,
        String audioBitrate = '64k',
        String? tlsPinSha256,
        Map<String, String> httpHeaders = const {},
        double? gainDb,
      }) async {
        audioInput = inputPath;
        return outputPath;
      }

      Future<String?> capMaterialize({
        required String audioUrl,
        required String outputPath,
        FfmpegFailureReporter? onFailure,
      }) async {
        materializedUrl = audioUrl;
        return localAudio;
      }

      await build(
        gif: capGif,
        audio: capAudio,
        frame: okFrame,
        materializer: capMaterialize,
      ).mine(
        const ImmersionMiningRequest(
          source: AnkiMiningSource.video,
          fields: {'expression': 'x'},
          mediaSource: 'https://video-only.example/v',
          audioSource:
              'https://rr1---sn-4g5e6nez.googlevideo.com/videoplayback?id=x',
          clipStartMs: 0,
          clipEndMs: 2000,
          sentence: 's',
        ),
        compression: MiningMediaCompression.compressed,
        tempDir: tmp.path,
        repo: repo,
      );
      expect(gifInput, 'https://video-only.example/v'); // GIF 仍从视频流
      // 分离 audio-only 流先经 range 分片下载物化到本地，再对本地文件裁（不再对 URL 直接 HTTP seek）。
      expect(
        materializedUrl,
        'https://rr1---sn-4g5e6nez.googlevideo.com/videoplayback?id=x',
      );
      expect(audioInput, localAudio);
    },
  );

  // PR#1172 反向守卫：非 googlevideo 的分离音轨（bilibili DASH audio-only m4s 等）
  // **不得**走 range 分片物化——`range=` 是它们不认识的查询参数，被忽略后每一片
  // 都返回整个文件，会把同一个流反复下满 maxBytes（比直接 seek 慢几十倍）。
  // 它们直接对 URL `-ss` 裁即可。这一条钉住判据是「谁在限速」而非「有没有分离音轨」。
  test(
    'non-googlevideo split audio is cut from the URL, not materialized',
    () async {
      final repo = _FakeRepo();
      String? audioInput;
      String? materializedUrl;
      const String biliAudio =
          'https://upos-hz-mirrorakam.akamaized.net/upgcxcode/x-1-30280.m4s';
      Future<String?> capAudio({
        required String inputPath,
        required int startMs,
        required int endMs,
        required String outputPath,
        int? audioStreamIndex,
        int? audioStreamCount,
        FfmpegFailureReporter? onFailure,
        int audioChannels = 1,
        String audioBitrate = '64k',
        String? tlsPinSha256,
        Map<String, String> httpHeaders = const {},
        double? gainDb,
      }) async {
        audioInput = inputPath;
        return outputPath;
      }

      Future<String?> capMaterialize({
        required String audioUrl,
        required String outputPath,
        FfmpegFailureReporter? onFailure,
      }) async {
        materializedUrl = audioUrl;
        return '${tmp.path}/should_not_be_used';
      }

      await build(
        gif: okGif,
        audio: capAudio,
        frame: okFrame,
        materializer: capMaterialize,
      ).mine(
        const ImmersionMiningRequest(
          source: AnkiMiningSource.video,
          fields: {'expression': 'x'},
          mediaSource: 'https://video-only.example/v',
          audioSource: biliAudio,
          clipStartMs: 0,
          clipEndMs: 2000,
          sentence: 's',
        ),
        compression: MiningMediaCompression.compressed,
        tempDir: tmp.path,
        repo: repo,
      );
      expect(materializedUrl, isNull);
      expect(audioInput, biliAudio);
    },
  );

  test('updateNote routes to updateMinedNote', () async {
    final repo = _FakeRepo();
    await build(gif: okGif, audio: okAudio, frame: okFrame).mine(
      const ImmersionMiningRequest(
        source: AnkiMiningSource.video,
        fields: {'expression': 'x'},
        mediaSource: '/v.mp4',
        clipStartMs: 0,
        clipEndMs: 2000,
        sentence: 's',
        updateNote: AnkiNoteHandle(collection: 'test', noteId: 7),
      ),
      compression: MiningMediaCompression.compressed,
      tempDir: tmp.path,
      repo: repo,
    );
    expect(repo.updatedNoteId, 7);
  });

  // TODO-1303：Netflix provided-bytes 路径（无 range）本应带音频却丢音轨 → 中止而非静默出
  // 无声卡。此前 requireAudio 被 `&& hasRange` 门控架空（Netflix clip 恒 hasRange=false），
  // 音频丢时永不中止 → 「制卡失败报成功」的无声/空壳卡。带回 abortReason 供远端写日志 + 回传。
  test(
    'audio expected via provided cover but audio missing -> abort',
    () async {
      final repo = _FakeRepo();
      final res = await build(gif: nullGif, audio: nullAudio, frame: nullFrame)
          .mine(
            ImmersionMiningRequest(
              source: AnkiMiningSource.video,
              fields: const {'expression': 'x'},
              clipStartMs: 0,
              clipEndMs: 0,
              sentence: 's',
              providedCoverBytes: Uint8List.fromList(<int>[1, 2, 3]),
              providedCoverName: 'netflix_clip.gif',
              requireAudio: true,
            ),
            compression: MiningMediaCompression.compressed,
            tempDir: tmp.path,
            repo: repo,
          );
      expect(res.aborted, true);
      expect(res.abortReason, contains('audio'));
      expect(repo.minedContext, isNull);
    },
  );

  // ── BUG-2127：Netflix 现在带真实卡面时间窗，抽取路径必须一个字节都不变 ──────
  //
  // 修复前 `buildImmersionRequest` 把窗硬编码成 0，唯一目的就是让当时「窗非空 = 要裁」
  // 的 `hasRange` 保持 false。窗改成透传真值后，抽取意图改由 [hasRange]（窗非空 **且**
  // 有可裁的源）承载 —— 下面两条把「Netflix 形状 + 非零窗」这个此前不存在的组合钉住。
  test('BUG-2127：Netflix 形状（无源 + provided 字节 + 非零窗）音频丢失仍中止', () async {
    final repo = _FakeRepo();
    final res = await build(gif: nullGif, audio: nullAudio, frame: nullFrame)
        .mine(
          ImmersionMiningRequest(
            source: AnkiMiningSource.video,
            fields: const {'expression': 'x'},
            // 非零窗：修复前这里只可能是 0/0。
            clipStartMs: 1000,
            clipEndMs: 3000,
            sentence: 's',
            providedCoverBytes: Uint8List.fromList(<int>[1, 2, 3]),
            providedCoverName: 'netflix_clip.gif',
            requireAudio: true,
          ),
          compression: MiningMediaCompression.compressed,
          tempDir: tmp.path,
          repo: repo,
        );
    // 中止判据走的仍是 provided-bytes 那条腿（`providedCoverBytes != null && !hasRange`），
    // 没有因为窗变非零而改走 range 腿。
    expect(res.aborted, true);
    expect(res.abortReason, contains('audio'));
    expect(repo.minedContext, isNull);
  });

  // TODO-1303：空壳卡兜底——封面 + 音频全无（截图/GIF/音频全失败）→ 中止，绝不产出无媒体卡，
  // 即便 requireAudio=false（这正是「降级空壳卡仍报成功」的根）。
  test('empty shell (no cover, no audio) -> abort', () async {
    final repo = _FakeRepo();
    final res = await build(gif: nullGif, audio: nullAudio, frame: nullFrame)
        .mine(
          const ImmersionMiningRequest(
            source: AnkiMiningSource.video,
            fields: {'expression': 'x'},
            clipStartMs: 0,
            clipEndMs: 0,
            sentence: 's',
            requireAudio: false,
          ),
          compression: MiningMediaCompression.compressed,
          tempDir: tmp.path,
          repo: repo,
        );
    expect(res.aborted, true);
    expect(res.abortReason, contains('no cover'));
    expect(repo.minedContext, isNull);
  });

  // ── BUG-1664：中止原因必须带**根因**，不能只报症状 ──────────────────────
  // 真实事故：macOS 装的包（build 885，早于 BUG-1421 给 macOS bundle 补 ffmpeg）里
  // Contents/MacOS/ 没有 ffmpeg，PATH 上也没有（macOS 不自带）→ 抽取层 Process.start
  // 抛 ProcessException(errorCode=2, "No such file or directory")。该精确摘要**已经**
  // 经 onFailure 送到了引擎，却只被调用方丢进诊断日志；引擎回的是常量 'required audio
  // missing'。于是浏览器扩展批量制卡整批失败，用户只看到「已处理 0 · 失败 4」，必须翻到
  // 沙盒容器里的 error_log.txt 才知道是缺 ffmpeg。这三条锁住「根因一路走到 abortReason」。

  /// 抽取失败并**如实上报根因**（模拟 ffmpeg 可执行不存在），再返回 null。
  Future<String?> reportingNullAudio({
    required String inputPath,
    required int startMs,
    required int endMs,
    required String outputPath,
    int? audioStreamIndex,
    int? audioStreamCount,
    FfmpegFailureReporter? onFailure,
    int audioChannels = 1,
    String audioBitrate = '64k',
    String? tlsPinSha256,
    Map<String, String> httpHeaders = const {},
    double? gainDb,
  }) async {
    onFailure?.call(
      'ffmpeg launch failed: executable=ffmpeg; '
      'errorCode=2; message=No such file or directory',
    );
    return null;
  }

  test(
    'BUG-1664 abort carries the real root cause, not just the symptom',
    () async {
      final repo = _FakeRepo();
      final res =
          await build(
            gif: okGif,
            audio: reportingNullAudio,
            frame: nullFrame,
          ).mine(
            const ImmersionMiningRequest(
              source: AnkiMiningSource.video,
              fields: {'expression': 'x'},
              mediaSource: '/tmp/in.mp4',
              clipStartMs: 0,
              clipEndMs: 1000,
              sentence: 's',
              requireAudio: true,
            ),
            compression: MiningMediaCompression.compressed,
            tempDir: tmp.path,
            repo: repo,
          );
      expect(res.aborted, true);
      // 症状前缀保持不变（既有调用方/测试按它断言）……
      expect(res.abortReason, startsWith('required audio missing'));
      // ……根因必须跟在后面，且点名 ffmpeg 与「找不到」。
      expect(res.abortReason, contains('ffmpeg launch failed'));
      expect(res.abortReason, contains('No such file or directory'));
      expect(repo.minedContext, isNull);
    },
  );

  // 没有任何抽取上报根因时（provided-bytes 路径真没跑过抽取）逐字保持旧文案，
  // 不给用户凭空拼一个空括号。
  test(
    'BUG-1664 abort reason unchanged when no root cause was reported',
    () async {
      final repo = _FakeRepo();
      final res = await build(gif: nullGif, audio: nullAudio, frame: nullFrame)
          .mine(
            ImmersionMiningRequest(
              source: AnkiMiningSource.video,
              fields: const {'expression': 'x'},
              clipStartMs: 0,
              clipEndMs: 0,
              sentence: 's',
              providedCoverBytes: Uint8List.fromList(<int>[1, 2, 3]),
              providedCoverName: 'netflix_clip.gif',
              requireAudio: true,
            ),
            compression: MiningMediaCompression.compressed,
            tempDir: tmp.path,
            repo: repo,
          );
      expect(res.aborted, true);
      expect(res.abortReason, 'required audio missing');
    },
  );

  // 超长根因（ffmpeg 的 stderr 可以很长）要截断——这串会一路走到扩展 toast。
  test('BUG-1664 long root cause is clipped', () async {
    final repo = _FakeRepo();
    final String longCause = 'x' * 900;
    Future<String?> longReportingAudio({
      required String inputPath,
      required int startMs,
      required int endMs,
      required String outputPath,
      int? audioStreamIndex,
      int? audioStreamCount,
      FfmpegFailureReporter? onFailure,
      int audioChannels = 1,
      String audioBitrate = '64k',
      String? tlsPinSha256,
      Map<String, String> httpHeaders = const {},
      double? gainDb,
    }) async {
      onFailure?.call(longCause);
      return null;
    }

    final res =
        await build(
          gif: okGif,
          audio: longReportingAudio,
          frame: nullFrame,
        ).mine(
          const ImmersionMiningRequest(
            source: AnkiMiningSource.video,
            fields: {'expression': 'x'},
            mediaSource: '/tmp/in.mp4',
            clipStartMs: 0,
            clipEndMs: 1000,
            sentence: 's',
            requireAudio: true,
          ),
          compression: MiningMediaCompression.compressed,
          tempDir: tmp.path,
          repo: repo,
        );
    expect(res.aborted, true);
    expect(res.abortReason!.length, lessThan(longCause.length));
    expect(res.abortReason, contains('…'));
  });

  // ── 视频制卡封面图片模式（VideoMiningImageMode）─────────────────────────
  // gif 模式与旧阶梯逐字等价（上面 'gif+audio success' / 'gif fails -> frame fallback'
  // 已覆盖，且 imageMode 默认 gif）。以下覆盖两个静态模式：主动选静态图不置 degradedToStill、
  // 走对的来源、且不调 GIF。

  test('静态封面按最终选中的帧合成字幕，动图跳过', () async {
    Future<String?> frame({
      required String inputPath,
      required String outputPath,
      double atSeconds = 10.0,
      FfmpegFailureReporter? onFailure,
      String? tlsPinSha256,
      Map<String, String> httpHeaders = const {},
      bool diagnosticOnly = false,
    }) async {
      await File(outputPath).writeAsBytes(<int>[1]);
      return outputPath;
    }

    for (final VideoMiningImageMode mode in <VideoMiningImageMode>[
      VideoMiningImageMode.subtitleStart,
      VideoMiningImageMode.currentFrame,
      VideoMiningImageMode.gif,
    ]) {
      final List<bool> calls = <bool>[];
      final repo = _FakeRepo();
      final result = await build(gif: okGif, audio: okAudio, frame: frame).mine(
        ImmersionMiningRequest(
          source: AnkiMiningSource.video,
          fields: const {'expression': 'x'},
          mediaSource: '/v.mp4',
          clipStartMs: 1000,
          clipEndMs: 3000,
          sentence: 's',
          imageMode: mode,
          stillFallback: () async => Uint8List.fromList(<int>[2]),
          stillOverlay: (Uint8List bytes, {required bool currentFrame}) async {
            calls.add(currentFrame);
            expect(bytes.single, currentFrame ? 2 : 1);
            // 无有效图片头时转码器会按约定保留原字节。用长度校验进的是合成图。
            return Uint8List.fromList(<int>[3, 4, 5]);
          },
        ),
        compression: MiningMediaCompression.compressed,
        tempDir: tmp.path,
        repo: repo,
      );
      expect(result.aborted, isFalse);
      if (mode == VideoMiningImageMode.gif) {
        expect(calls, isEmpty);
      } else {
        expect(calls, <bool>[mode == VideoMiningImageMode.currentFrame]);
        expect(repo.coverLengthAtImport, 3);
      }
    }
  });

  // 制卡时截图：当前解码帧（stillFallback → immersion_shot.jpg）优先，不抽 GIF、非降级。
  test(
    'imageMode=currentFrame uses screenshot, no gif, not degraded',
    () async {
      final repo = _FakeRepo();
      bool gifCalled = false;
      Future<String?> flagGif({
        required String inputPath,
        required int startMs,
        required int endMs,
        required String outputPath,
        int fps = 8,
        int width = 320,
        MiningAnimatedFormat format = MiningAnimatedFormat.gif,
        bool diagnosticOnly = false,
        FfmpegFailureReporter? onFailure,
        String? tlsPinSha256,
        Map<String, String> httpHeaders = const {},
      }) async {
        gifCalled = true;
        return outputPath;
      }

      final res = await build(gif: flagGif, audio: okAudio, frame: okFrame)
          .mine(
            ImmersionMiningRequest(
              source: AnkiMiningSource.video,
              fields: const {'expression': 'x'},
              mediaSource: '/v.mp4',
              clipStartMs: 1000,
              clipEndMs: 3000,
              sentence: 's',
              imageMode: VideoMiningImageMode.currentFrame,
              stillFallback: () async => Uint8List.fromList(<int>[9, 9, 9]),
            ),
            compression: MiningMediaCompression.compressed,
            tempDir: tmp.path,
            repo: repo,
          );
      expect(res.aborted, false);
      expect(gifCalled, false, reason: '静态模式不该抽 GIF');
      expect(res.degradedToStill, false, reason: '用户主动选静态图，非降级');
      expect(repo.minedContext!.coverPath, endsWith('immersion_shot.jpg'));
    },
  );

  // 字幕开头截图：字幕起点单帧（immersion_frame.jpg）优先，不抽 GIF、非降级。
  test(
    'imageMode=subtitleStart uses start frame, no gif, not degraded',
    () async {
      final repo = _FakeRepo();
      bool gifCalled = false;
      Future<String?> flagGif({
        required String inputPath,
        required int startMs,
        required int endMs,
        required String outputPath,
        int fps = 8,
        int width = 320,
        MiningAnimatedFormat format = MiningAnimatedFormat.gif,
        bool diagnosticOnly = false,
        FfmpegFailureReporter? onFailure,
        String? tlsPinSha256,
        Map<String, String> httpHeaders = const {},
      }) async {
        gifCalled = true;
        return outputPath;
      }

      final res = await build(gif: flagGif, audio: okAudio, frame: okFrame)
          .mine(
            const ImmersionMiningRequest(
              source: AnkiMiningSource.video,
              fields: {'expression': 'x'},
              mediaSource: '/v.mp4',
              clipStartMs: 1000,
              clipEndMs: 3000,
              sentence: 's',
              imageMode: VideoMiningImageMode.subtitleStart,
            ),
            compression: MiningMediaCompression.compressed,
            tempDir: tmp.path,
            repo: repo,
          );
      expect(res.aborted, false);
      expect(gifCalled, false, reason: '静态模式不该抽 GIF');
      expect(res.degradedToStill, false, reason: '用户主动选静态图，非降级');
      expect(repo.minedContext!.coverPath, endsWith('immersion_frame.jpg'));
    },
  );

  // currentFrame 无 stillFallback（如无当前帧）→ 退字幕起点单帧，仍非降级。
  test(
    'imageMode=currentFrame without screenshot falls back to start frame',
    () async {
      final repo = _FakeRepo();
      final res = await build(gif: nullGif, audio: okAudio, frame: okFrame)
          .mine(
            const ImmersionMiningRequest(
              source: AnkiMiningSource.video,
              fields: {'expression': 'x'},
              mediaSource: '/v.mp4',
              clipStartMs: 1000,
              clipEndMs: 3000,
              sentence: 's',
              imageMode: VideoMiningImageMode.currentFrame,
            ),
            compression: MiningMediaCompression.compressed,
            tempDir: tmp.path,
            repo: repo,
          );
      expect(res.aborted, false);
      expect(res.degradedToStill, false);
      expect(repo.minedContext!.coverPath, endsWith('immersion_frame.jpg'));
    },
  );

  // subtitleStart 起点帧失败 → 退当前解码帧（immersion_shot.jpg），仍非降级。
  test(
    'imageMode=subtitleStart with frame failure falls back to screenshot',
    () async {
      final repo = _FakeRepo();
      final res = await build(gif: okGif, audio: okAudio, frame: nullFrame)
          .mine(
            ImmersionMiningRequest(
              source: AnkiMiningSource.video,
              fields: const {'expression': 'x'},
              mediaSource: '/v.mp4',
              clipStartMs: 1000,
              clipEndMs: 3000,
              sentence: 's',
              imageMode: VideoMiningImageMode.subtitleStart,
              stillFallback: () async => Uint8List.fromList(<int>[7, 7, 7]),
            ),
            compression: MiningMediaCompression.compressed,
            tempDir: tmp.path,
            repo: repo,
          );
      expect(res.aborted, false);
      expect(res.degradedToStill, false);
      expect(repo.minedContext!.coverPath, endsWith('immersion_shot.jpg'));
    },
  );

  // wireName 往返 + 未设/未知值回退默认 videoClip（用户拍板：所有能拿到画面的来源默认
  // 出音画一体片段；显式选过的值原样保留）。
  test(
    'VideoMiningImageMode.fromWireName round-trips and defaults to videoClip',
    () {
      for (final VideoMiningImageMode mode in VideoMiningImageMode.values) {
        expect(VideoMiningImageMode.fromWireName(mode.wireName), mode);
      }
      expect(
        VideoMiningImageMode.fromWireName(null),
        VideoMiningImageMode.videoClip,
      );
      expect(
        VideoMiningImageMode.fromWireName('nonsense'),
        VideoMiningImageMode.videoClip,
      );
      expect(
        VideoMiningImageMode.fromWireName('gif'),
        VideoMiningImageMode.gif,
      );
      expect(VideoMiningImageMode.gif.isStill, false);
      expect(VideoMiningImageMode.currentFrame.isStill, true);
      expect(VideoMiningImageMode.subtitleStart.isStill, true);
      // 视频片段既不是静图也不是动图；wireName 稳定为 video_clip（偏好持久化契约）。
      expect(VideoMiningImageMode.videoClip.isStill, false);
      expect(VideoMiningImageMode.videoClip.isVideoClip, true);
      expect(VideoMiningImageMode.videoClip.wireName, 'video_clip');
      expect(VideoMiningImageMode.gif.isVideoClip, false);
    },
  );

  // ── 高级制卡：用户为这一张卡省略音频 / 图片（omitAudio / omitCover）────────
  group('高级制卡 omitAudio / omitCover', () {
    late List<String> calls;
    Future<String?> gifT({
      required String inputPath,
      required int startMs,
      required int endMs,
      required String outputPath,
      int fps = 8,
      int width = 320,
      MiningAnimatedFormat format = MiningAnimatedFormat.gif,
      bool diagnosticOnly = false,
      FfmpegFailureReporter? onFailure,
      String? tlsPinSha256,
      Map<String, String> httpHeaders = const {},
    }) async {
      calls.add('gif');
      return outputPath;
    }

    Future<String?> audioT({
      required String inputPath,
      required int startMs,
      required int endMs,
      required String outputPath,
      int? audioStreamIndex,
      int? audioStreamCount,
      FfmpegFailureReporter? onFailure,
      int audioChannels = 1,
      String audioBitrate = '64k',
      String? tlsPinSha256,
      Map<String, String> httpHeaders = const {},
      double? gainDb,
    }) async {
      calls.add('audio');
      return outputPath;
    }

    Future<String?> frameT({
      required String inputPath,
      required String outputPath,
      double atSeconds = 10.0,
      FfmpegFailureReporter? onFailure,
      String? tlsPinSha256,
      Map<String, String> httpHeaders = const {},
      bool diagnosticOnly = false,
    }) async {
      calls.add('frame');
      return outputPath;
    }

    setUp(() => calls = <String>[]);

    test('omitAudio：不启动音频抽取、不因缺音频中止，封面照常', () async {
      final repo = _FakeRepo();
      final res = await build(gif: gifT, audio: audioT, frame: frameT).mine(
        const ImmersionMiningRequest(
          source: AnkiMiningSource.video,
          fields: {'expression': 'x'},
          mediaSource: '/v.mp4',
          clipStartMs: 1000,
          clipEndMs: 3000,
          sentence: 's',
          omitAudio: true,
        ),
        compression: MiningMediaCompression.compressed,
        tempDir: tmp.path,
        repo: repo,
      );
      expect(res.aborted, isFalse);
      expect(calls, <String>['gif'], reason: '音频抽取一次都不该跑');
      expect(repo.minedContext!.sentenceAudioPath, isNull);
      expect(repo.minedContext!.coverPath, endsWith('.gif'));
    });

    test('omitAudio 但封面全部失败：用户要的那份媒体没出来，仍按空壳卡中止', () async {
      final repo = _FakeRepo();
      final res = await build(gif: nullGif, audio: audioT, frame: nullFrame)
          .mine(
            const ImmersionMiningRequest(
              source: AnkiMiningSource.video,
              fields: {'expression': 'x'},
              mediaSource: '/v.mp4',
              clipStartMs: 1000,
              clipEndMs: 3000,
              sentence: 's',
              omitAudio: true,
            ),
            compression: MiningMediaCompression.compressed,
            tempDir: tmp.path,
            repo: repo,
          );
      expect(res.aborted, isTrue);
      expect(res.abortReason, startsWith('no cover and no audio produced'));
      expect(calls, isEmpty);
      expect(repo.minedContext, isNull);
    });

    test('omitCover：封面阶梯与当前帧截图都不跑，音频照常', () async {
      final repo = _FakeRepo();
      bool screenshotTaken = false;
      final res = await build(gif: gifT, audio: audioT, frame: frameT).mine(
        ImmersionMiningRequest(
          source: AnkiMiningSource.video,
          fields: const {'expression': 'x'},
          mediaSource: '/v.mp4',
          clipStartMs: 1000,
          clipEndMs: 3000,
          sentence: 's',
          imageMode: VideoMiningImageMode.currentFrame,
          stillFallback: () async {
            screenshotTaken = true;
            return Uint8List.fromList(<int>[1, 2, 3]);
          },
          omitCover: true,
        ),
        compression: MiningMediaCompression.compressed,
        tempDir: tmp.path,
        repo: repo,
      );
      expect(res.aborted, isFalse);
      expect(calls, <String>['audio']);
      expect(screenshotTaken, isFalse);
      expect(repo.minedContext!.coverPath, isNull);
      expect(repo.minedContext!.sentenceAudioPath, isNotNull);
    });

    test('omitCover：外部给好的封面字节也不落盘', () async {
      final repo = _FakeRepo();
      final res = await build(gif: gifT, audio: audioT, frame: frameT).mine(
        ImmersionMiningRequest(
          source: AnkiMiningSource.video,
          fields: const {'expression': 'x'},
          clipStartMs: 0,
          clipEndMs: 0,
          sentence: 's',
          providedCoverBytes: Uint8List.fromList(<int>[1, 2, 3]),
          providedAudioBytes: Uint8List.fromList(<int>[4, 5, 6]),
          requireAudio: false,
          omitCover: true,
        ),
        compression: MiningMediaCompression.compressed,
        tempDir: tmp.path,
        repo: repo,
      );
      expect(res.aborted, isFalse);
      expect(repo.minedContext!.coverPath, isNull);
      expect(repo.minedContext!.sentenceAudioPath, isNotNull);
    });

    test('两者都省略：纯文本卡照常落卡，不当空壳卡中止，任何抽取都不跑', () async {
      final repo = _FakeRepo();
      final res = await build(gif: gifT, audio: audioT, frame: frameT).mine(
        ImmersionMiningRequest(
          source: AnkiMiningSource.video,
          fields: const {'expression': 'x'},
          mediaSource: '/v.mp4',
          clipStartMs: 1000,
          clipEndMs: 3000,
          sentence: 's',
          stillFallback: () async => Uint8List.fromList(<int>[1]),
          omitAudio: true,
          omitCover: true,
        ),
        compression: MiningMediaCompression.compressed,
        tempDir: tmp.path,
        repo: repo,
      );
      expect(res.aborted, isFalse);
      expect(calls, isEmpty);
      expect(repo.minedContext!.coverPath, isNull);
      expect(repo.minedContext!.sentenceAudioPath, isNull);
      expect(repo.minedContext!.sentence, 's');
    });

    test('videoClip + omitAudio：降级成动图（不探测模板、不出无声片段）', () async {
      // _FakeRepo 没实现 rendersSynchronizedClip：若引擎仍去探测模板，这里直接抛。
      final repo = _FakeRepo();
      final res = await build(gif: gifT, audio: audioT, frame: frameT).mine(
        const ImmersionMiningRequest(
          source: AnkiMiningSource.video,
          fields: {'expression': 'x'},
          mediaSource: '/v.mp4',
          clipStartMs: 1000,
          clipEndMs: 3000,
          sentence: 's',
          imageMode: VideoMiningImageMode.videoClip,
          omitAudio: true,
        ),
        compression: MiningMediaCompression.compressed,
        tempDir: tmp.path,
        repo: repo,
      );
      expect(res.aborted, isFalse);
      expect(calls, <String>['gif']);
      expect(repo.minedContext!.synchronizedVideo, isFalse);
      expect(repo.minedContext!.coverPath, endsWith('.gif'));
      expect(repo.minedContext!.sentenceAudioPath, isNull);
    });

    test('frozen / withCachedSnapshot 保留两个省略标记', () {
      const ImmersionMiningRequest req = ImmersionMiningRequest(
        source: AnkiMiningSource.video,
        fields: {'expression': 'x'},
        mediaSource: 'https://example.com/v.m3u8',
        clipStartMs: 1000,
        clipEndMs: 3000,
        sentence: 's',
        omitAudio: true,
        omitCover: true,
      );
      for (final ImmersionMiningRequest copy in <ImmersionMiningRequest>[
        req.frozen(),
        req.withCachedSnapshot(
          const CachedMediaSnapshot(path: '/tmp/x.mkv', zeroMs: 500),
        ),
      ]) {
        expect(copy.omitAudio, isTrue);
        expect(copy.omitCover, isTrue);
      }
    });
  });
}
