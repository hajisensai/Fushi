import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/mining/sentence_audio_format.dart'
    show SentenceAudioFormat;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/src/engine_bindings.dart';
import 'package:fushi/src/mining/immersion_mining_engine.dart';
import 'package:fushi/src/utils/net/ffmpeg_relay_route.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show FfmpegFailureReporter, FfmpegRemoteInputRoute, MiningMediaCompression;

import '../helpers/source_guard.dart';

/// BUG-2642 残留：在线视频源的制卡输入改走本机中继。
///
/// 制卡请求必须在点击当下**同步**入队（连续点击按序、换集前冻结输入），而「经中继」
/// 的登记是异步的（读播放器识别的容器、确认中继端点、探 ffmpeg 能力）。所以视频页
/// 当场改写地址、把登记作为 [ImmersionMiningRequest.mediaSourceRouteReady] 挂上，引擎
/// 轮到本任务时先等它再调抽取器。本文件钉这条接线；参数层见
/// `test/media/video/ffmpeg_remote_input_route_args_test.dart`，真 ffmpeg + 真中继见
/// `test/utils/net/ffmpeg_relay_route_e2e_test.dart`。
class _FakeRepo implements BaseAnkiRepository {
  @override
  Future<MiningFieldMappings?> effectiveFieldMappings({
    MiningRequestOverrides? overrides,
    ExistingNoteTarget? into,
  }) async => null;

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async => const MineOutcome.success(
    note: AnkiNoteHandle(collection: 'test', noteId: 1),
  );

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Spy {
  final List<String> calls = <String>[];
  final List<String> audioInputs = <String>[];

  Future<String?> takeGif({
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

  Future<String?> takeAudio({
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
    audioInputs.add(inputPath);
    return outputPath;
  }

  Future<String?> takeFrame({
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
}

Future<String?> _noMaterialize({
  required String audioUrl,
  required String outputPath,
  FfmpegFailureReporter? onFailure,
}) async => null;

ImmersionMiningRequest _request(Future<void>? ready) => ImmersionMiningRequest(
  fields: const <String, String>{'expression': 'x'},
  mediaSource: 'http://cdn.example-hoster.net:443/hls/index',
  clipStartMs: 1000,
  clipEndMs: 3000,
  sentence: 's',
  documentTitle: 'Episode 1',
  source: AnkiMiningSource.video,
  requireAudio: true,
  mediaSourceRouteReady: ready,
);

void main() {
  late Directory tmp;
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('mining_relay_route');
  });
  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  test('路由登记完成前，任何抽取器都不启动', () async {
    final _Spy spy = _Spy();
    final Completer<void> gate = Completer<void>();
    final Future<ImmersionMiningResult> mining =
        ImmersionMiningEngine(
          gifExtractor: spy.takeGif,
          audioExtractor: spy.takeAudio,
          frameExtractor: spy.takeFrame,
          audioMaterializer: _noMaterialize,
        ).mine(
          _request(gate.future),
          compression: MiningMediaCompression.resolve(
            imageTier: 1,
            audioTier: 0,
            audioFormat: SentenceAudioFormat.aac,
            format: MiningAnimatedFormat.gif,
          ),
          tempDir: tmp.path,
          repo: _FakeRepo(),
        );
    for (int i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(spy.calls, isEmpty, reason: '没等登记就构造 ffmpeg 参数 = 直连原始地址');

    gate.complete();
    await mining;
    expect(spy.calls, contains('audio'));
  });

  test('外挂音轨与视频同口径取登记的替代地址（HLS master → 选中那一档）', () async {
    // 反馈 8OMfE31tl3 / MvAdeotHAK / PzJ3y1FuNT：外挂音轨也经中继登记后，master 的
    // 选档同样要落到音频抽取的输入上；过去引擎只对 mediaSource 取替代地址。
    const String audioMaster =
        'http://cdn.example-hoster.net:443/audio/ja/master';
    const String audioVariant = 'http://cdn.example-hoster.net:443/audio/ja/hi';
    final FfmpegRemoteInputRouteResolver? previous =
        ffmpegRemoteInputRouteResolver;
    addTearDown(() => ffmpegRemoteInputRouteResolver = previous);
    ffmpegRemoteInputRouteResolver = (String input) => input == audioMaster
        ? const FfmpegRemoteInputRoute(input: audioVariant)
        : null;
    final _Spy spy = _Spy();
    await ImmersionMiningEngine(
      gifExtractor: spy.takeGif,
      audioExtractor: spy.takeAudio,
      frameExtractor: spy.takeFrame,
      audioMaterializer: _noMaterialize,
    ).mine(
      ImmersionMiningRequest(
        fields: const <String, String>{'expression': 'x'},
        mediaSource: 'http://cdn.example-hoster.net:443/hls/index',
        audioSource: audioMaster,
        clipStartMs: 1000,
        clipEndMs: 3000,
        sentence: 's',
        documentTitle: 'Episode 1',
        source: AnkiMiningSource.video,
        requireAudio: true,
        mediaSourceRouteReady: Future<void>.value(),
      ),
      compression: MiningMediaCompression.resolve(
        imageTier: 1,
        audioTier: 0,
        audioFormat: SentenceAudioFormat.aac,
        format: MiningAnimatedFormat.gif,
      ),
      tempDir: tmp.path,
      repo: _FakeRepo(),
    );
    expect(spy.audioInputs, <String>[audioVariant]);
  });

  test('frozen() 保留登记信号：入队后换集也等点击那一刻的登记', () {
    final Future<void> ready = Future<void>.value();
    expect(_request(ready).frozen().mediaSourceRouteReady, same(ready));
  });

  test('宿主装配：installEngineHostBindings 把登记表接到引擎装配点', () {
    // 没接线时视频页照样改写地址、照样登记，引擎却永远查不到——ffmpeg 拿着中继形式的
    // 明文地址直连，静默失败。
    final HostSlot<FfmpegRemoteInputRouteResolver> slot =
        appEngineHostBindings().ffmpegRemoteInputRoute;
    expect(slot, isA<HostProvided<FfmpegRemoteInputRouteResolver>>());
    expect(identical(slot.valueOrNull, ffmpegRelayRouteFor), isTrue);
  });

  group('源码扫描守卫：视频页只对在线流改道，并把登记信号交给请求', () {
    // `_mineVideoCard` 是页面 State 的私有方法，没有可注入的缝；与
    // `remote_mining_stream_headers_test.dart` 的请求头守卫同形。
    late String src;
    setUpAll(() {
      src = maskComments(
        File(
          'lib/src/pages/implementations/video_fushi/lookup_mining.part.dart',
        ).readAsStringSync(),
      );
    });

    test('ImmersionMiningRequest 收 mediaSourceRouteReady', () {
      expect(
        methodBody(src, 'ImmersionMiningRequest('),
        contains('mediaSourceRouteReady: mediaSourceRouteReady'),
      );
    });

    test('改道与否只经 videoMiningInputUsesPlaybackRelay 判', () {
      // 判据本身（在线流 / 媒体服务器改道，互联主机 / 本地 / YouTube 不改）的行为
      // 测试见 `test/mining/media_server_mining_relay_test.dart`（BUG-2692）。
      final int call = src.indexOf('relayFfmpegRemoteInput(');
      expect(call, greaterThanOrEqualTo(0));
      final String guard = src.substring(src.lastIndexOf('if (', call), call);
      expect(guard, contains('videoMiningInputUsesPlaybackRelay('));
      expect(guard, contains('remoteClient: remoteClient'));
      expect(
        RegExp(
          r'RemoteVideoClient\? remoteClient = _backend\s*\.capability<RemoteVideoClient>\(\);',
        ).hasMatch(src),
        isTrue,
      );
      expect(
        src.substring(call, src.indexOf(';', call)),
        contains('isHls: playingStream ? controller.isHlsStream() : null'),
        reason:
            '主流判 HLS 以播放器识别的容器为准（在线源播放列表常不带 .m3u8）；'
            '外挂音轨播放器不单独报容器，交给登记按正文判',
      );
    });

    test('外挂音轨与视频同一条中继（反馈 8OMfE31tl3 / MvAdeotHAK / PzJ3y1FuNT）', () {
      // 播放器 `audio-add` 外挂音轨也经 nativePlaybackUri 走中继；制卡 ffmpeg 过去对它
      // 直连原地址，扩展给的 HLS 音轨分片伪装成图片 → `Invalid data found when
      // processing input` → required audio missing。
      final String body = methodBody(src, '_ffmpegPlaybackInput(');
      expect(
        body,
        contains('viaPlaybackRelay(rawAudioSource, playingStream: false)'),
      );
      expect(body, contains('audioSource: audioSource'));
      expect(
        body,
        isNot(contains('audioSource: controller.miningAudioSource')),
      );
      // 登记信号覆盖两路：任何一路改道都要等。
      expect(body, contains('registrations.add(relayed.ready)'));
    });
  });
}
