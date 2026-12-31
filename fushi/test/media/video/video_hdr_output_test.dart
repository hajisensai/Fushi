import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_hdr_output.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../helpers/dart_decl_ast.dart';
import '../../helpers/source_guard.dart';

/// Windows HDR / 10-bit 输出（`video_hdr_output.dart`）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VideoHdrOutputMode 持久化', () {
    test('storageValue 往返', () {
      for (final VideoHdrOutputMode m in VideoHdrOutputMode.values) {
        expect(VideoHdrOutputMode.fromStorage(m.storageValue), m);
      }
    });

    test('坏值 / null 退回 auto（旧偏好 / 手改 DB 不炸）', () {
      expect(VideoHdrOutputMode.fromStorage(null), VideoHdrOutputMode.auto);
      expect(VideoHdrOutputMode.fromStorage(''), VideoHdrOutputMode.auto);
      expect(VideoHdrOutputMode.fromStorage('hdr'), VideoHdrOutputMode.auto);
    });
  });

  group('isHdrVideoParams', () {
    test('bt.2020 + pq / hlg 才算 HDR', () {
      expect(isHdrVideoParams(primaries: 'bt.2020', gamma: 'pq'), isTrue);
      expect(isHdrVideoParams(primaries: 'bt.2020', gamma: 'hlg'), isTrue);
    });

    test('bt.2020 + bt.1886（宽色域 SDR）不是 HDR', () {
      expect(isHdrVideoParams(primaries: 'bt.2020', gamma: 'bt.1886'), isFalse);
    });

    test('bt.709 + pq（畸形）不算；null 不算', () {
      expect(isHdrVideoParams(primaries: 'bt.709', gamma: 'pq'), isFalse);
      expect(isHdrVideoParams(primaries: null, gamma: null), isFalse);
    });
  });

  group('shouldUseHdrOutput（唯一判据）', () {
    test('非 Windows 恒 false，哪怕 always', () {
      for (final VideoHdrOutputMode m in VideoHdrOutputMode.values) {
        expect(
          shouldUseHdrOutput(
            isWindows: false,
            mode: m,
            displayHdr: true,
            sourceHdr: true,
          ),
          isFalse,
          reason: m.name,
        );
      }
    });

    test('off 恒 false', () {
      expect(
        shouldUseHdrOutput(
          isWindows: true,
          mode: VideoHdrOutputMode.off,
          displayHdr: true,
          sourceHdr: true,
        ),
        isFalse,
      );
    });

    test('always 在 Windows 恒 true（SDR 片 / SDR 屏也出 10-bit）', () {
      expect(
        shouldUseHdrOutput(
          isWindows: true,
          mode: VideoHdrOutputMode.always,
          displayHdr: false,
          sourceHdr: false,
        ),
        isTrue,
      );
    });

    test('auto 真值表：只有 显示器 HDR ∧ 片源 HDR 才 true', () {
      for (final bool d in <bool>[false, true]) {
        for (final bool s in <bool>[false, true]) {
          expect(
            shouldUseHdrOutput(
              isWindows: true,
              mode: VideoHdrOutputMode.auto,
              displayHdr: d,
              sourceHdr: s,
            ),
            d && s,
            reason: 'display=$d source=$s',
          );
        }
      }
    });

    // 宿主窗删除后的契约：没有第二个输出窗口，DV 也不再让判据改道。HDR 协调器的重判
    // 里不得再出现切 VO / 拿 HWND 的路径，DV 也不得把合成器 HDR 排除在外（BUG-2691
    // 的修法从「DV 改走 gpu-next 宿主窗」换成了「纹理渲染器自己重整」）。
    test('HDR 协调器只走合成器 HDR：不切 vo、不建窗口、不按 DV 排除', () {
      final DartSource hdrLib = DartSource.library(
        'lib/src/media/video/video_hdr_output.dart',
      );
      final String body = hdrLib.bodyCode(
        '_evaluateHdrOutputNow',
        owner: 'VideoHdrOutputCoordinator',
      );
      expect(body, contains('shouldUseHdrOutput('));
      expect(body, isNot(contains('_sourceIsDolbyVision &&')));
      expect(body, isNot(contains('!_sourceIsDolbyVision')));
      for (final String path in <String>[
        'lib/src/media/video/video_hdr_output.dart',
        'lib/src/media/video/video_player_controller.dart',
      ]) {
        final String src = maskComments(File(path).readAsStringSync());
        for (final String forbidden in <String>["'vo'", 'gpu-next', "'wid'"]) {
          expect(src, isNot(contains(forbidden)), reason: '$path：$forbidden');
        }
      }
    });
  });

  // BUG-2691 办法 4：纹理渲染器不会重整的平台提示用户，而不是让人以为片子坏了。
  group('dolbyVisionColorsUnsupported', () {
    test('非 DV 片源恒 false', () {
      for (final bool w in <bool>[false, true]) {
        expect(
          dolbyVisionColorsUnsupported(isWindows: w, sourceDolbyVision: false),
          isFalse,
          reason: 'windows=$w',
        );
      }
    });

    test('Linux（系统 libmpv，无补丁）：提示', () {
      expect(dolbyVisionColorsUnsupported(sourceDolbyVision: true), isTrue);
    });

    test('Windows / macOS / iOS / Android：随包 gl_video 自带重整，不提示', () {
      expect(
        dolbyVisionColorsUnsupported(isWindows: true, sourceDolbyVision: true),
        isFalse,
      );
      expect(
        dolbyVisionColorsUnsupported(
          isApplePlatform: true,
          sourceDolbyVision: true,
        ),
        isFalse,
      );
      expect(
        dolbyVisionColorsUnsupported(isAndroid: true, sourceDolbyVision: true),
        isFalse,
      );
    });

    test('Android DV P5 强制软解（mediacodec 不解析 RPU），其它平台 / 非 DV 不动', () {
      expect(
        shouldForceSoftwareDecodeForDolbyVision(
          isAndroid: true,
          sourceDolbyVision: true,
        ),
        isTrue,
      );
      expect(
        shouldForceSoftwareDecodeForDolbyVision(
          isAndroid: true,
          sourceDolbyVision: false,
        ),
        isFalse,
      );
      expect(
        shouldForceSoftwareDecodeForDolbyVision(
          isAndroid: false,
          sourceDolbyVision: true,
        ),
        isFalse,
      );
    });
  });

  // BUG-2691：远端播放（Emby / Jellyfin / 互联）的 _initRemote 提前返回，此前漏读
  // HDR 输出与画面 fit，用户设的「关闭」「始终」对远端片源全不生效。BUG-5755 起四个
  // 起播入口都经唯一的 `_restorePagePlaybackPreferences()` 读页面偏好（每个入口都
  // 先调它再起播，由 video_volume_persist_static_test 按 AST 钉住），这里钉住它读了
  // HDR、把 `_playbackPrefReaders` 整张表读了一遍且表里有 fit，远端入口又调了它。
  test('播放页远端初始化读取 HDR 输出与画面 fit 设置', () {
    final String src = File(
      'lib/src/pages/implementations/video_fushi_page.dart',
    ).readAsStringSync();
    final String restore = methodBody(
      src,
      'Future<void> _restorePagePlaybackPreferences() async',
    );
    expect(
      restore,
      contains('_videoHdrOutputMode = appModel.prefsRepo.videoHdrOutputMode'),
    );
    expect(
      restore,
      contains('for (final VoidCallback read in _playbackPrefReaders.values)'),
    );
    expect(
      DartSource.file('lib/src/pages/implementations/video_fushi_page.dart')
          .initializer('_playbackPrefReaders', owner: '_VideoFushiPageState')
          .toSource(),
      contains("'video_fit_mode' : () => _videoFitMode = _prefs.videoFitMode"),
    );
    expect(
      containsIdentifierCall(
        methodBody(
          src,
          'Future<void> _initRemote(RemoteVideoPlaybackBackend remote)',
        ),
        '_restorePagePlaybackPreferences',
      ),
      isTrue,
    );
  });

  group('requiresDolbyVisionReshape', () {
    test('只认 mpv colormatrix=dolbyvision（P5 IPTPQc2 / P8.1）', () {
      expect(requiresDolbyVisionReshape('dolbyvision'), isTrue);
    });

    test('bt.2020-ncl（HDR10 矩阵）、SDR、未知都不算', () {
      expect(requiresDolbyVisionReshape('bt.2020-ncl'), isFalse);
      expect(requiresDolbyVisionReshape('bt.709'), isFalse);
      expect(requiresDolbyVisionReshape(null), isFalse);
    });
  });

  group('HdrDisplayInfo', () {
    test('colorSpace 12（HDR10）才算 HDR；面板能力不算', () {
      const HdrDisplayInfo hdr = HdrDisplayInfo(
        colorSpace: kDxgiColorSpaceHdr10,
        maxLuminance: 1015,
        bitsPerColor: 10,
      );
      const HdrDisplayInfo sdr10bit = HdrDisplayInfo(
        colorSpace: kDxgiColorSpaceSdr,
        maxLuminance: 1015,
        bitsPerColor: 10,
      );
      expect(hdr.isHdr, isTrue);
      expect(sdr10bit.isHdr, isFalse);
      expect(HdrDisplayInfo.unknown.isHdr, isFalse);
    });
  });

  group('compositorHdrFallback（合成器 HDR 失败的记忆范围）', () {
    test('三步都成：不退', () {
      expect(
        compositorHdrFallback(
          engineOn: true,
          textureReady: true,
          textureOn: true,
        ),
        isNull,
      );
    });

    test('引擎没开成：进程级「不支持」', () {
      expect(
        compositorHdrFallback(
          engineOn: false,
          textureReady: true,
          textureOn: false,
        ),
        CompositorHdrFallback.engineUnsupported,
      );
    });

    test('纹理还没建好：等纹理，不记失败（不得被记成进程级不支持）', () {
      expect(
        compositorHdrFallback(
          engineOn: true,
          textureReady: false,
          textureOn: false,
        ),
        CompositorHdrFallback.awaitTexture,
      );
    });

    test('纹理拒绝：只退当前这一路', () {
      expect(
        compositorHdrFallback(
          engineOn: true,
          textureReady: true,
          textureOn: false,
        ),
        CompositorHdrFallback.textureRefused,
      );
    });

    test('HDR 协调器只在 engineUnsupported 分支写进程级缓存', () {
      final DartSource hdrLib = DartSource.library(
        'lib/src/media/video/video_hdr_output.dart',
      );
      final String body = hdrLib.bodyCode(
        '_enterOrUpdateHdrCompositor',
        owner: 'VideoHdrOutputCoordinator',
      );
      expect('_compositorHdrSupported = false'.allMatches(body), hasLength(1));
      final int write = body.indexOf('_compositorHdrSupported = false');
      final String before = body.substring(write - 120, write);
      expect(before, contains('CompositorHdrFallback.engineUnsupported:'));
      final String controllerSrc = maskComments(
        File(
          'lib/src/media/video/video_player_controller.dart',
        ).readAsStringSync(),
      );
      expect(
        controllerSrc,
        isNot(contains('_compositorHdrSupported')),
        reason: 'HDR 状态已迁入 VideoHdrOutputCoordinator，主控制器不再持有进程级缓存',
      );
    });
  });

  group('compositorHdrTarget（合成器内 HDR 的唯一亮度换算）', () {
    test('HDR 显示器：界面白 = SDR 内容亮度，参考白按绝对亮度，峰值 = 面板峰值', () {
      expect(
        compositorHdrTarget(
          const HdrDisplayInfo(
            colorSpace: kDxgiColorSpaceHdr10,
            maxLuminance: 1015,
            bitsPerColor: 10,
            sdrWhiteNits: 280,
          ),
        ),
        const CompositorHdrTarget(
          engineSdrWhiteNits: 280,
          referenceWhiteNits: 280,
          targetPeakNits: 1015,
        ),
      );
    });

    test('HDR 显示器但 SDR 白未知：按 scRGB 基准 80 尼特', () {
      final CompositorHdrTarget target = compositorHdrTarget(
        const HdrDisplayInfo(
          colorSpace: kDxgiColorSpaceHdr10,
          maxLuminance: 0,
          bitsPerColor: 10,
        ),
      );
      expect(target.engineSdrWhiteNits, kScRgbWhiteNits);
      expect(target.referenceWhiteNits, kScRgbWhiteNits);
      // 峰值未知交给 mpv 推断（≤0）。
      expect(target.targetPeakNits, 0);
    });

    test('SDR 显示器（always 模式）：参考白对齐界面白、峰值压到参考白，'
        '不随面板峰值 / SDR 滑块变', () {
      const CompositorHdrTarget sdr = CompositorHdrTarget(
        engineSdrWhiteNits: kScRgbWhiteNits,
        referenceWhiteNits: kMpvReferenceWhiteNits,
        targetPeakNits: kMpvReferenceWhiteNits,
      );
      for (final HdrDisplayInfo display in <HdrDisplayInfo>[
        HdrDisplayInfo.unknown,
        const HdrDisplayInfo(
          colorSpace: kDxgiColorSpaceSdr,
          maxLuminance: 1015,
          bitsPerColor: 10,
          sdrWhiteNits: 280,
        ),
      ]) {
        expect(compositorHdrTarget(display), sdr, reason: '$display');
      }
    });

    test('值相等即相等（控制器靠它判断要不要重下发）', () {
      const HdrDisplayInfo display = HdrDisplayInfo(
        colorSpace: kDxgiColorSpaceHdr10,
        maxLuminance: 600,
        bitsPerColor: 10,
        sdrWhiteNits: 200,
      );
      expect(compositorHdrTarget(display), compositorHdrTarget(display));
      expect(
        compositorHdrTarget(display).hashCode,
        compositorHdrTarget(display).hashCode,
      );
    });
  });

  group('HDR 图形白归一（字幕 / 弹幕层）', () {
    const HdrDisplayInfo hdr280 = HdrDisplayInfo(
      colorSpace: kDxgiColorSpaceHdr10,
      maxLuminance: 1000,
      bitsPerColor: 10,
      sdrWhiteNits: 280,
    );

    test('HDR 输出 + HDR 显示器：压到 203 / SDR 白（用户机实测 280 尼特）', () {
      expect(
        hdrGraphicsWhiteScale(outputActive: true, display: hdr280),
        closeTo(203 / 280, 1e-9),
      );
    });

    test('SDR 输出 / SDR 显示器 / SDR 白未知：恒 1（视频与 Flutter 同在 SDR 基准）', () {
      expect(hdrGraphicsWhiteScale(outputActive: false, display: hdr280), 1);
      expect(
        hdrGraphicsWhiteScale(
          outputActive: true,
          display: const HdrDisplayInfo(
            colorSpace: kDxgiColorSpaceSdr,
            maxLuminance: 400,
            bitsPerColor: 8,
            sdrWhiteNits: 280,
          ),
        ),
        1,
      );
      expect(
        hdrGraphicsWhiteScale(
          outputActive: true,
          display: const HdrDisplayInfo(
            colorSpace: kDxgiColorSpaceHdr10,
            maxLuminance: 1000,
            bitsPerColor: 10,
          ),
        ),
        1,
      );
    });

    test('SDR 白低于 203：界面无法更亮，取 1', () {
      expect(
        hdrGraphicsWhiteScale(
          outputActive: true,
          display: const HdrDisplayInfo(
            colorSpace: kDxgiColorSpaceHdr10,
            maxLuminance: 1000,
            bitsPerColor: 10,
            sdrWhiteNits: 120,
          ),
        ),
        1,
      );
    });

    test('编码域乘数 = sRGB OETF(线性系数)：白经 sRGB EOTF 解回恰为该系数', () {
      double eotf(double v) =>
          v <= 0.04045 ? v / 12.92 : _pow((v + 0.055) / 1.055, 2.4);
      for (final double k in <double>[0.725, 0.5, 0.2, 0.002]) {
        expect(eotf(hdrGraphicsEncodedGain(k)), closeTo(k, 1e-9), reason: '$k');
      }
      expect(hdrGraphicsEncodedGain(1), 1);
      expect(hdrGraphicsEncodedGain(1.4), 1);
    });

    testWidgets('系数 < 1 才套 ColorFiltered；进出 HDR 输出子树 State 不重建', (
      WidgetTester tester,
    ) async {
      Widget host(double scale) => Directionality(
        textDirection: TextDirection.ltr,
        child: HdrGraphicsWhiteLevel(
          linearScale: scale,
          child: const _StatefulProbe(),
        ),
      );
      await tester.pumpWidget(host(1));
      expect(find.byType(ColorFiltered), findsNothing);
      final State probe = tester.state(find.byType(_StatefulProbe));

      await tester.pumpWidget(host(203 / 280));
      expect(find.byType(ColorFiltered), findsOneWidget);
      expect(tester.state(find.byType(_StatefulProbe)), same(probe));

      await tester.pumpWidget(host(1));
      expect(find.byType(ColorFiltered), findsNothing);
      expect(tester.state(find.byType(_StatefulProbe)), same(probe));
    });
  });

  group('HdrOutputChannel', () {
    const MethodChannel channel = MethodChannel('test/hdr_output');
    final List<MethodCall> calls = <MethodCall>[];

    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            calls.add(call);
            switch (call.method) {
              case 'compositorHdrSupported':
                return true;
              case 'setCompositorHdrOutput':
                return (call.arguments as Map<Object?, Object?>)['enabled'];
              case 'displayInfo':
                return <String, Object?>{
                  'valid': true,
                  'colorSpace': 12,
                  'maxLuminance': 1015.0,
                  'bitsPerColor': 10,
                  'sdrWhiteNits': 280.0,
                };
              default:
                return null;
            }
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('displayInfo 解出色彩空间 / 峰值 / 位深 / SDR 白', () async {
      final HdrOutputChannel host = HdrOutputChannel(
        channel: channel,
        isWindows: true,
      );
      final HdrDisplayInfo info = await host.displayInfo();
      expect(info.isHdr, isTrue);
      expect(info.maxLuminance, 1015.0);
      expect(info.bitsPerColor, 10);
      expect(info.sdrWhiteNits, 280.0);
      expect(calls.map((MethodCall c) => c.method).toList(), <String>[
        'displayInfo',
      ]);
    });

    test('合成器内 HDR：能力查询与开关透传参数、回传引擎结果', () async {
      final HdrOutputChannel host = HdrOutputChannel(
        channel: channel,
        isWindows: true,
      );
      expect(await host.compositorHdrSupported(), isTrue);
      expect(
        await host.setCompositorHdrOutput(enabled: true, sdrWhiteNits: 280),
        isTrue,
      );
      expect(
        await host.setCompositorHdrOutput(enabled: false, sdrWhiteNits: 80),
        isFalse,
      );
      expect(calls.map((MethodCall c) => c.method).toList(), <String>[
        'compositorHdrSupported',
        'setCompositorHdrOutput',
        'setCompositorHdrOutput',
      ]);
      expect(calls[1].arguments, <String, Object>{
        'enabled': true,
        'sdrWhiteNits': 280.0,
      });
    });

    test('原版引擎 / 旧 runner（无此方法）报不支持，不抛', () async {
      const MethodChannel bare = MethodChannel('test/hdr_output_bare');
      final HdrOutputChannel host = HdrOutputChannel(
        channel: bare,
        isWindows: true,
      );
      expect(await host.compositorHdrSupported(), isFalse);
      expect(
        await host.setCompositorHdrOutput(enabled: true, sdrWhiteNits: 280),
        isFalse,
      );
    });

    test('非 Windows 全部 no-op：不碰通道', () async {
      final HdrOutputChannel host = HdrOutputChannel(
        channel: channel,
        isWindows: false,
      );
      expect((await host.displayInfo()).isHdr, isFalse);
      expect(await host.compositorHdrSupported(), isFalse);
      expect(
        await host.setCompositorHdrOutput(enabled: true, sdrWhiteNits: 280),
        isFalse,
      );
      expect(calls, isEmpty);
    });

    test('runner 推 onDisplayChanged 触发回调', () async {
      final HdrOutputChannel host = HdrOutputChannel(
        channel: channel,
        isWindows: true,
      );
      int fired = 0;
      host.onDisplayChanged = () => fired++;
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            channel.name,
            channel.codec.encodeMethodCall(
              const MethodCall('onDisplayChanged'),
            ),
            (_) {},
          );
      expect(fired, 1);
    });
  });

  group('VideoHdrOutputCoordinator（订阅归属与生命周期，#5576 Batch 1）', () {
    const HdrDisplayInfo hdrDisplay = HdrDisplayInfo(
      colorSpace: kDxgiColorSpaceHdr10,
      maxLuminance: 1000,
      bitsPerColor: 10,
      sdrWhiteNits: 240,
    );
    const HdrDisplayInfo sdrDisplay = HdrDisplayInfo(
      colorSpace: kDxgiColorSpaceSdr,
      maxLuminance: 300,
      bitsPerColor: 8,
      sdrWhiteNits: 0,
    );
    const VideoParams hdrParams = VideoParams(
      primaries: 'bt.2020',
      gamma: 'pq',
    );
    const VideoParams sdrParams = VideoParams(
      primaries: 'bt.709',
      gamma: 'bt.1886',
    );
    const VideoParams dvParams = VideoParams(
      primaries: 'bt.2020',
      gamma: 'pq',
      colormatrix: 'dolbyvision',
    );

    setUp(VideoHdrOutputCoordinator.debugResetProcessStateForTesting);
    tearDown(VideoHdrOutputCoordinator.debugResetProcessStateForTesting);

    test('开片进入合成器 HDR，dispose 后彻底取消订阅与通道回调并关回 8-bit', () async {
      final _FakeHdrPlatformPlayer fakePlatform = _FakeHdrPlatformPlayer();
      final Player player = Player(platformPlayer: fakePlatform);
      final _FakePlatformVideoController texture = _FakePlatformVideoController(
        player,
      );
      final _TrackingValueNotifier<PlatformVideoController?> textureNotifier =
          _TrackingValueNotifier<PlatformVideoController?>(texture);
      final _FakeHdrOutputChannel channel = _FakeHdrOutputChannel(
        display: hdrDisplay,
      );
      int compositorNotifyCount = 0;

      final VideoHdrOutputCoordinator coordinator = VideoHdrOutputCoordinator(
        textureListenableProvider: () => textureNotifier,
        hasUserTargetPeakOverride: () => false,
        applyMpvProperties: (_) async {},
        onCompositorActiveChanged: () => compositorNotifyCount++,
        channel: channel,
        isWindows: true,
        isApplePlatform: false,
        isAndroid: false,
      );

      coordinator.attachPlayer(player);
      expect(coordinator.hasVideoParamsSubscription, isTrue);
      expect(fakePlatform.hasVideoParamsListener, isTrue);
      expect(channel.onDisplayChanged, isNotNull);

      fakePlatform.emitVideoParams(hdrParams);
      await pumpEventQueue();
      await coordinator.debugEvalIdle;

      expect(coordinator.sourceIsHdr, isTrue);
      expect(coordinator.outputActive, isTrue);
      expect(coordinator.compositorActive.value, isTrue);
      expect(coordinator.displayInfo.value, hdrDisplay);
      expect(compositorNotifyCount, 1);
      expect(channel.setCalls, <(bool, double)>[(true, 240.0)]);
      expect(texture.hdrCalls, <(bool, double, double)>[(true, 240.0, 1000.0)]);

      coordinator.dispose();
      await pumpEventQueue();

      expect(coordinator.hasVideoParamsSubscription, isFalse);
      expect(coordinator.debugHasTextureReadyListener, isFalse);
      expect(fakePlatform.hasVideoParamsListener, isFalse);
      expect(textureNotifier.hasActiveListeners, isFalse);
      expect(channel.onDisplayChanged, isNull);
      expect(channel.setCalls.last, (false, kScRgbWhiteNits));

      // 幂等二次 dispose 与迟到事件均不抛错。
      coordinator.dispose();
      fakePlatform.emitVideoParams(sdrParams);
      await pumpEventQueue();
      textureNotifier.dispose();
      texture.dispose();
    });

    test('同 Player 换集（HDR -> SDR -> HDR）不重复订阅并正确进出合成器 HDR', () async {
      final _FakeHdrPlatformPlayer fakePlatform = _FakeHdrPlatformPlayer();
      final Player player = Player(platformPlayer: fakePlatform);
      final _FakePlatformVideoController texture = _FakePlatformVideoController(
        player,
      );
      final _TrackingValueNotifier<PlatformVideoController?> textureNotifier =
          _TrackingValueNotifier<PlatformVideoController?>(texture);
      final _FakeHdrOutputChannel channel = _FakeHdrOutputChannel(
        display: hdrDisplay,
      );

      final VideoHdrOutputCoordinator coordinator = VideoHdrOutputCoordinator(
        textureListenableProvider: () => textureNotifier,
        hasUserTargetPeakOverride: () => false,
        applyMpvProperties: (_) async {},
        channel: channel,
        isWindows: true,
        isApplePlatform: false,
        isAndroid: false,
      );
      addTearDown(() {
        coordinator.dispose();
        textureNotifier.dispose();
        texture.dispose();
      });

      coordinator.attachPlayer(player);
      fakePlatform.emitVideoParams(hdrParams);
      await pumpEventQueue();
      await coordinator.debugEvalIdle;
      expect(coordinator.outputActive, isTrue);

      // 换集复用同一 Player：再次 attachPlayer 不会重复挂订阅。
      coordinator.attachPlayer(player);
      expect(fakePlatform.hasVideoParamsListener, isTrue);
      fakePlatform.emitVideoParams(sdrParams);
      await pumpEventQueue();
      await coordinator.debugEvalIdle;
      expect(coordinator.sourceIsHdr, isFalse);
      expect(coordinator.outputActive, isFalse);
      expect(texture.hdrCalls.last.$1, isFalse);
      expect(channel.setCalls.last.$1, isFalse);

      // 再切回 HDR 剧集。
      fakePlatform.emitVideoParams(hdrParams);
      await pumpEventQueue();
      await coordinator.debugEvalIdle;
      expect(coordinator.sourceIsHdr, isTrue);
      expect(coordinator.outputActive, isTrue);
    });

    test('换新 Player（detach / 直接切换）：旧流立即取消、旧纹理拒绝不污染新 Player', () async {
      final _FakeHdrPlatformPlayer p1Platform = _FakeHdrPlatformPlayer();
      final Player p1 = Player(platformPlayer: p1Platform);
      final _FakePlatformVideoController tex1 = _FakePlatformVideoController(
        p1,
        acceptHdr: false,
      );
      final _TrackingValueNotifier<PlatformVideoController?> textureNotifier =
          _TrackingValueNotifier<PlatformVideoController?>(tex1);
      final _FakeHdrOutputChannel channel = _FakeHdrOutputChannel(
        display: hdrDisplay,
      );

      final VideoHdrOutputCoordinator coordinator = VideoHdrOutputCoordinator(
        textureListenableProvider: () => textureNotifier,
        hasUserTargetPeakOverride: () => false,
        applyMpvProperties: (_) async {},
        channel: channel,
        isWindows: true,
        isApplePlatform: false,
        isAndroid: false,
      );
      addTearDown(() {
        coordinator.dispose();
        textureNotifier.dispose();
        tex1.dispose();
      });

      // Player 1 的纹理拒绝 HDR：回退到 SDR，但引擎能力仍保持可用。
      coordinator.attachPlayer(p1);
      p1Platform.emitVideoParams(hdrParams);
      await pumpEventQueue();
      await coordinator.debugEvalIdle;
      expect(coordinator.outputActive, isFalse);
      expect(channel.setCalls.last.$1, isFalse);

      // 放句柄 / 换新 Player 2（纹理接受 HDR）：旧订阅归零，新 Player 重新尝试并成功。
      coordinator.detachPlayer();
      expect(p1Platform.hasVideoParamsListener, isFalse);
      expect(coordinator.hasVideoParamsSubscription, isFalse);

      final _FakeHdrPlatformPlayer p2Platform = _FakeHdrPlatformPlayer();
      final Player p2 = Player(platformPlayer: p2Platform);
      final _FakePlatformVideoController tex2 = _FakePlatformVideoController(
        p2,
        acceptHdr: true,
      );
      addTearDown(tex2.dispose);
      textureNotifier.value = tex2;

      coordinator.attachPlayer(p2);
      expect(p2Platform.hasVideoParamsListener, isTrue);
      p2Platform.emitVideoParams(hdrParams);
      await pumpEventQueue();
      await coordinator.debugEvalIdle;
      expect(coordinator.outputActive, isTrue);
      expect(tex2.hdrCalls, <(bool, double, double)>[(true, 240.0, 1000.0)]);

      // 不经 detachPlayer 直接切到 Player 3：旧 Player 2 订阅取消，新纹理同样收到 setHdrOutput。
      final _FakeHdrPlatformPlayer p3Platform = _FakeHdrPlatformPlayer();
      final Player p3 = Player(platformPlayer: p3Platform);
      final _FakePlatformVideoController tex3 = _FakePlatformVideoController(
        p3,
        acceptHdr: true,
      );
      addTearDown(tex3.dispose);
      textureNotifier.value = tex3;

      coordinator.attachPlayer(p3);
      await pumpEventQueue();
      await coordinator.debugEvalIdle;
      expect(p2Platform.hasVideoParamsListener, isFalse);
      expect(p3Platform.hasVideoParamsListener, isTrue);
      expect(coordinator.outputActive, isTrue);
      expect(tex3.hdrCalls, <(bool, double, double)>[(true, 240.0, 1000.0)]);
    });

    test('快速连续 seek / 参数抖动经串行链顺序收敛到最终状态', () async {
      final _FakeHdrPlatformPlayer fakePlatform = _FakeHdrPlatformPlayer();
      final Player player = Player(platformPlayer: fakePlatform);
      final _FakePlatformVideoController texture = _FakePlatformVideoController(
        player,
      );
      final _TrackingValueNotifier<PlatformVideoController?> textureNotifier =
          _TrackingValueNotifier<PlatformVideoController?>(texture);
      final Completer<HdrDisplayInfo> slowFirstRead =
          Completer<HdrDisplayInfo>();
      final _FakeHdrOutputChannel channel = _FakeHdrOutputChannel(
        display: hdrDisplay,
        pendingDisplayInfo: slowFirstRead,
      );

      final VideoHdrOutputCoordinator coordinator = VideoHdrOutputCoordinator(
        textureListenableProvider: () => textureNotifier,
        hasUserTargetPeakOverride: () => false,
        applyMpvProperties: (_) async {},
        channel: channel,
        isWindows: true,
        isApplePlatform: false,
        isAndroid: false,
      );
      addTearDown(() {
        coordinator.dispose();
        textureNotifier.dispose();
        texture.dispose();
      });

      coordinator.attachPlayer(player);
      // 模拟快速连续 seek 期间解码器反复重吐 video-params（含空快照与 SDR/HDR 交替）。
      for (int i = 0; i < 10; i++) {
        fakePlatform.emitVideoParams(hdrParams);
        fakePlatform.emitVideoParams(const VideoParams());
        fakePlatform.emitVideoParams(sdrParams);
      }
      fakePlatform.emitVideoParams(hdrParams);
      await pumpEventQueue();
      expect(channel.displayInfoCalls, 1, reason: '第一轮尚未返回前，后续重判排在串行链里不并发抢跑');

      slowFirstRead.complete(hdrDisplay);
      await pumpEventQueue();
      await coordinator.debugEvalIdle;
      expect(coordinator.sourceIsHdr, isTrue);
      expect(coordinator.outputActive, isTrue);
    });

    test('纹理晚到（awaitTexture）：就绪后自动进入并摘监听；未就绪前 detach/dispose 零残留监听', () async {
      final _FakeHdrPlatformPlayer fakePlatform = _FakeHdrPlatformPlayer();
      final Player player = Player(platformPlayer: fakePlatform);
      final _TrackingValueNotifier<PlatformVideoController?> textureNotifier =
          _TrackingValueNotifier<PlatformVideoController?>(null);
      final _FakeHdrOutputChannel channel = _FakeHdrOutputChannel(
        display: hdrDisplay,
      );

      final VideoHdrOutputCoordinator coordinator = VideoHdrOutputCoordinator(
        textureListenableProvider: () => textureNotifier,
        hasUserTargetPeakOverride: () => false,
        applyMpvProperties: (_) async {},
        channel: channel,
        isWindows: true,
        isApplePlatform: false,
        isAndroid: false,
      );

      coordinator.attachPlayer(player);
      fakePlatform.emitVideoParams(hdrParams);
      await pumpEventQueue();
      await coordinator.debugEvalIdle;

      expect(coordinator.outputActive, isFalse);
      expect(coordinator.debugHasTextureReadyListener, isTrue);
      expect(textureNotifier.hasActiveListeners, isTrue);
      expect(channel.setCalls.last.$1, isFalse);

      // 纹理随后建好：自动重判进入 HDR，同时把一次性监听摘干净。
      final _FakePlatformVideoController texture = _FakePlatformVideoController(
        player,
      );
      textureNotifier.value = texture;
      await pumpEventQueue();
      await coordinator.debugEvalIdle;

      expect(coordinator.outputActive, isTrue);
      expect(coordinator.debugHasTextureReadyListener, isFalse);
      expect(textureNotifier.hasActiveListeners, isFalse);

      // 再验证：切到新 Player 且纹理未就绪时直接 dispose，监听必须零残留。
      textureNotifier.value = null;
      final _FakeHdrPlatformPlayer p2Platform = _FakeHdrPlatformPlayer();
      final Player p2 = Player(platformPlayer: p2Platform);
      coordinator.attachPlayer(p2);
      await pumpEventQueue();
      await coordinator.debugEvalIdle;
      expect(coordinator.outputActive, isFalse);
      expect(coordinator.debugHasTextureReadyListener, isTrue);
      expect(textureNotifier.hasActiveListeners, isTrue);

      coordinator.dispose();
      await pumpEventQueue();
      expect(coordinator.debugHasTextureReadyListener, isFalse);
      expect(textureNotifier.hasActiveListeners, isFalse);
      expect(p2Platform.hasVideoParamsListener, isFalse);

      textureNotifier.dispose();
      texture.dispose();
    });

    test('engineUnsupported 只写一次进程级缓存并留在 SDR', () async {
      final _FakeHdrPlatformPlayer fakePlatform = _FakeHdrPlatformPlayer();
      final Player player = Player(platformPlayer: fakePlatform);
      final _FakePlatformVideoController texture = _FakePlatformVideoController(
        player,
      );
      final _TrackingValueNotifier<PlatformVideoController?> textureNotifier =
          _TrackingValueNotifier<PlatformVideoController?>(texture);
      final _FakeHdrOutputChannel channel = _FakeHdrOutputChannel(
        display: hdrDisplay,
        supported: true,
        engineAcceptsHdr: false,
      );

      final VideoHdrOutputCoordinator coordinator = VideoHdrOutputCoordinator(
        textureListenableProvider: () => textureNotifier,
        hasUserTargetPeakOverride: () => false,
        applyMpvProperties: (_) async {},
        channel: channel,
        isWindows: true,
        isApplePlatform: false,
        isAndroid: false,
      );
      addTearDown(() {
        coordinator.dispose();
        textureNotifier.dispose();
        texture.dispose();
      });

      coordinator.attachPlayer(player);
      fakePlatform.emitVideoParams(hdrParams);
      await pumpEventQueue();
      await coordinator.debugEvalIdle;
      expect(coordinator.outputActive, isFalse);
      expect(channel.supportedCalls, 1);
      final int setCallsAfterFirst = channel.setCalls.length;

      // 再次触发重判（显示器事件）：因进程级缓存已记 false，不再尝试开引擎交换链。
      channel.triggerDisplayChanged();
      await pumpEventQueue();
      await coordinator.debugEvalIdle;
      expect(channel.supportedCalls, 1);
      expect(channel.setCalls.length, setCallsAfterFirst);
    });

    test('多控制器所有权移交：旧控制器 dispose 不关闭新主人的引擎 HDR', () async {
      final _FakeHdrPlatformPlayer pA = _FakeHdrPlatformPlayer();
      final _FakeHdrPlatformPlayer pB = _FakeHdrPlatformPlayer();
      final Player playerA = Player(platformPlayer: pA);
      final Player playerB = Player(platformPlayer: pB);
      final _FakePlatformVideoController texA = _FakePlatformVideoController(
        playerA,
      );
      final _FakePlatformVideoController texB = _FakePlatformVideoController(
        playerB,
      );
      final _TrackingValueNotifier<PlatformVideoController?> notifA =
          _TrackingValueNotifier<PlatformVideoController?>(texA);
      final _TrackingValueNotifier<PlatformVideoController?> notifB =
          _TrackingValueNotifier<PlatformVideoController?>(texB);
      final _FakeHdrOutputChannel chA = _FakeHdrOutputChannel(
        display: hdrDisplay,
      );
      final _FakeHdrOutputChannel chB = _FakeHdrOutputChannel(
        display: hdrDisplay,
      );

      final VideoHdrOutputCoordinator a = VideoHdrOutputCoordinator(
        textureListenableProvider: () => notifA,
        hasUserTargetPeakOverride: () => false,
        applyMpvProperties: (_) async {},
        channel: chA,
        isWindows: true,
        isApplePlatform: false,
        isAndroid: false,
      );
      final VideoHdrOutputCoordinator b = VideoHdrOutputCoordinator(
        textureListenableProvider: () => notifB,
        hasUserTargetPeakOverride: () => false,
        applyMpvProperties: (_) async {},
        channel: chB,
        isWindows: true,
        isApplePlatform: false,
        isAndroid: false,
      );
      addTearDown(() {
        a.dispose();
        b.dispose();
        notifA.dispose();
        notifB.dispose();
        texA.dispose();
        texB.dispose();
      });

      a.attachPlayer(playerA);
      pA.emitVideoParams(hdrParams);
      await pumpEventQueue();
      await a.debugEvalIdle;
      expect(a.outputActive, isTrue);

      b.attachPlayer(playerB);
      pB.emitVideoParams(hdrParams);
      await pumpEventQueue();
      await b.debugEvalIdle;
      expect(b.outputActive, isTrue);
      expect(a.outputActive, isFalse, reason: 'B 接管所有权后 A 退位');

      final int aCallsBeforeDispose = chA.setCalls.length;
      a.dispose();
      await pumpEventQueue();
      expect(
        chA.setCalls.length,
        aCallsBeforeDispose,
        reason: 'A 已不是 owner，dispose 不得把 B 的引擎 HDR 关掉',
      );

      b.dispose();
      await pumpEventQueue();
      expect(chB.setCalls.last, (false, kScRgbWhiteNits));
    });

    test('进入 HDR 在途时被 dispose：回滚引擎交换链且不碰已销毁 Notifier', () async {
      final _FakeHdrPlatformPlayer fakePlatform = _FakeHdrPlatformPlayer();
      final Player player = Player(platformPlayer: fakePlatform);
      final _FakePlatformVideoController texture = _FakePlatformVideoController(
        player,
      );
      final _TrackingValueNotifier<PlatformVideoController?> textureNotifier =
          _TrackingValueNotifier<PlatformVideoController?>(texture);
      final Completer<bool> pendingSetHdr = Completer<bool>();
      final _FakeHdrOutputChannel channel = _FakeHdrOutputChannel(
        display: hdrDisplay,
        pendingSetCompositorHdr: pendingSetHdr,
      );

      final VideoHdrOutputCoordinator coordinator = VideoHdrOutputCoordinator(
        textureListenableProvider: () => textureNotifier,
        hasUserTargetPeakOverride: () => false,
        applyMpvProperties: (_) async {},
        channel: channel,
        isWindows: true,
        isApplePlatform: false,
        isAndroid: false,
      );
      addTearDown(() {
        textureNotifier.dispose();
        texture.dispose();
      });

      coordinator.attachPlayer(player);
      fakePlatform.emitVideoParams(hdrParams);
      await pumpEventQueue();
      expect(channel.setCalls, <(bool, double)>[(true, 240.0)]);

      coordinator.dispose();
      pendingSetHdr.complete(true);
      await pumpEventQueue();
      await coordinator.debugEvalIdle;

      expect(channel.setCalls.last, (false, kScRgbWhiteNits));
      expect(fakePlatform.hasVideoParamsListener, isFalse);
    });

    for (final String waitingOn in <String>['引擎', '纹理']) {
      test('两个控制器同时在途：等$waitingOn时被销毁的旧控制器不关掉新控制器的引擎 HDR', () async {
        final List<(bool, double)> engine = <(bool, double)>[];
        ({
          VideoHdrOutputCoordinator coordinator,
          _FakeHdrPlatformPlayer platform,
          Completer<bool> engineReply,
          Completer<bool> textureReply,
          Player player,
        })
        open() {
          final _FakeHdrPlatformPlayer platform = _FakeHdrPlatformPlayer();
          final Player player = Player(platformPlayer: platform);
          final Completer<bool> engineReply = Completer<bool>();
          final Completer<bool> textureReply = Completer<bool>();
          final _FakePlatformVideoController texture =
              _FakePlatformVideoController(player, pendingHdr: textureReply);
          final ValueNotifier<PlatformVideoController?> notifier =
              ValueNotifier<PlatformVideoController?>(texture);
          addTearDown(() {
            notifier.dispose();
            texture.dispose();
          });
          return (
            coordinator: VideoHdrOutputCoordinator(
              textureListenableProvider: () => notifier,
              hasUserTargetPeakOverride: () => false,
              applyMpvProperties: (_) async {},
              channel: _FakeHdrOutputChannel(
                display: hdrDisplay,
                pendingSetCompositorHdr: engineReply,
                sharedSetCalls: engine,
              ),
              isWindows: true,
              isApplePlatform: false,
              isAndroid: false,
            ),
            platform: platform,
            engineReply: engineReply,
            textureReply: textureReply,
            player: player,
          );
        }

        final a = open();
        a.coordinator.attachPlayer(a.player);
        a.platform.emitVideoParams(hdrParams);
        await pumpEventQueue();
        if (waitingOn == '纹理') {
          a.engineReply.complete(true);
          await pumpEventQueue();
        }

        final b = open();
        b.coordinator.attachPlayer(b.player);
        b.platform.emitVideoParams(hdrParams);
        await pumpEventQueue();
        b.engineReply.complete(true);
        await pumpEventQueue();

        a.coordinator.dispose();
        if (waitingOn == '引擎') a.engineReply.complete(true);
        a.textureReply.complete(true);
        await pumpEventQueue();
        b.textureReply.complete(true);
        await pumpEventQueue();
        await b.coordinator.debugEvalIdle;

        expect(b.coordinator.compositorActive.value, isTrue);
        expect(engine.map(((bool, double) c) => c.$1), everyElement(isTrue));
        b.coordinator.dispose();
        expect(engine.last.$1, isFalse);
      });
    }

    test('always 模式在 attachPlayer 前配置：SDR 片源也激活并在显示器变化时重下发亮度', () async {
      final _FakeHdrPlatformPlayer fakePlatform = _FakeHdrPlatformPlayer();
      final Player player = Player(platformPlayer: fakePlatform);
      final _FakePlatformVideoController texture = _FakePlatformVideoController(
        player,
      );
      final _TrackingValueNotifier<PlatformVideoController?> textureNotifier =
          _TrackingValueNotifier<PlatformVideoController?>(texture);
      final _FakeHdrOutputChannel channel = _FakeHdrOutputChannel(
        display: sdrDisplay,
      );

      final VideoHdrOutputCoordinator coordinator = VideoHdrOutputCoordinator(
        textureListenableProvider: () => textureNotifier,
        hasUserTargetPeakOverride: () => false,
        applyMpvProperties: (_) async {},
        channel: channel,
        isWindows: true,
        isApplePlatform: false,
        isAndroid: false,
      );
      addTearDown(() {
        coordinator.dispose();
        textureNotifier.dispose();
        texture.dispose();
      });

      coordinator.configureMode(VideoHdrOutputMode.always);
      coordinator.attachPlayer(player);
      fakePlatform.emitVideoParams(sdrParams);
      await pumpEventQueue();
      await coordinator.debugEvalIdle;
      expect(coordinator.outputActive, isTrue);
      expect(texture.hdrCalls.last, (
        true,
        kMpvReferenceWhiteNits,
        kMpvReferenceWhiteNits,
      ));

      // 用户打开 Windows HDR 并调高 SDR 内容亮度：onDisplayChanged 重下发目标。
      channel.display = hdrDisplay;
      channel.triggerDisplayChanged();
      await pumpEventQueue();
      await coordinator.debugEvalIdle;
      expect(coordinator.displayInfo.value, hdrDisplay);
      expect(texture.hdrCalls.last, (true, 240.0, 1000.0));
    });

    test(
      'Apple target-peak 同步遵守 rawConf 覆盖，并在 resetTargetPeakForNewLoad 后重发',
      () async {
        final _FakeHdrPlatformPlayer fakePlatform = _FakeHdrPlatformPlayer();
        final Player player = Player(platformPlayer: fakePlatform);
        final List<Map<String, String>> appliedProps = <Map<String, String>>[];
        bool userOverride = false;

        final VideoHdrOutputCoordinator coordinator = VideoHdrOutputCoordinator(
          textureListenableProvider: () => null,
          hasUserTargetPeakOverride: () => userOverride,
          applyMpvProperties: (Map<String, String> props) async {
            appliedProps.add(props);
          },
          isWindows: false,
          isApplePlatform: true,
          isAndroid: false,
        );
        addTearDown(coordinator.dispose);

        coordinator.attachPlayer(player);
        fakePlatform.emitVideoParams(hdrParams);
        await pumpEventQueue();
        expect(coordinator.appliedTargetPeakSourceHdr, isTrue);
        expect(appliedProps, hasLength(1));
        expect(appliedProps.single['target-peak'], isNot('auto'));

        // 新开片复位后，即便仍是 HDR 也会重新下发。
        coordinator.resetTargetPeakForNewLoad();
        expect(coordinator.appliedTargetPeakSourceHdr, isFalse);
        fakePlatform.emitVideoParams(hdrParams);
        await pumpEventQueue();
        expect(appliedProps, hasLength(2));

        // 用户 mpv.conf 显式写了 target-peak 时不再覆盖。
        userOverride = true;
        coordinator.resetTargetPeakForNewLoad();
        fakePlatform.emitVideoParams(hdrParams);
        await pumpEventQueue();
        expect(appliedProps, hasLength(2));
      },
    );

    test('Linux 杜比视界提示位同时认 colormatrix 与服务器元数据提示', () async {
      final _FakeHdrPlatformPlayer fakePlatform = _FakeHdrPlatformPlayer();
      final Player player = Player(platformPlayer: fakePlatform);
      final VideoHdrOutputCoordinator coordinator = VideoHdrOutputCoordinator(
        textureListenableProvider: () => null,
        hasUserTargetPeakOverride: () => false,
        applyMpvProperties: (_) async {},
        isWindows: false,
        isApplePlatform: false,
        isAndroid: false,
      );
      addTearDown(coordinator.dispose);

      coordinator.attachPlayer(player);
      fakePlatform.emitVideoParams(dvParams);
      await pumpEventQueue();
      expect(coordinator.dolbyVisionColorsUnsupportedNotifier.value, isTrue);

      fakePlatform.emitVideoParams(sdrParams);
      await pumpEventQueue();
      expect(coordinator.dolbyVisionColorsUnsupportedNotifier.value, isFalse);

      coordinator.setSourceDolbyVisionHint(true);
      fakePlatform.emitVideoParams(hdrParams);
      await pumpEventQueue();
      expect(coordinator.dolbyVisionColorsUnsupportedNotifier.value, isTrue);
    });

    test('反复打开与关闭 VideoPlayerController：每次 dispose 后零残留订阅', () async {
      for (int i = 0; i < 5; i++) {
        final _FakeHdrPlatformPlayer fakePlatform = _FakeHdrPlatformPlayer();
        final _FakeHdrOutputChannel channel = _FakeHdrOutputChannel(
          display: hdrDisplay,
        );
        final VideoPlayerController controller = VideoPlayerController()
          ..debugHdrOutputChannel = channel;
        controller.debugAttachPlaybackStreamsForTesting(
          Player(platformPlayer: fakePlatform),
        );
        expect(controller.debugHasHdrVideoParamsSubscription, isTrue);
        expect(fakePlatform.hasVideoParamsListener, isTrue);

        fakePlatform.emitVideoParams(hdrParams);
        await pumpEventQueue();
        expect(controller.debugHdrSourceIsHdr, isTrue);

        controller.dispose();
        await pumpEventQueue();
        expect(controller.debugHasHdrVideoParamsSubscription, isFalse);
        expect(fakePlatform.hasVideoParamsListener, isFalse);
        expect(channel.onDisplayChanged, isNull);
      }
    });
  });
}

class _FakeHdrPlatformPlayer extends PlatformPlayer {
  _FakeHdrPlatformPlayer() : super(configuration: const PlayerConfiguration());

  bool get hasVideoParamsListener =>
      // ignore: invalid_use_of_protected_member
      videoParamsController.hasListener;

  void emitVideoParams(VideoParams params) {
    state = state.copyWith(videoParams: params);
    // ignore: invalid_use_of_protected_member
    videoParamsController.add(params);
  }
}

class _FakePlatformVideoController extends PlatformVideoController {
  _FakePlatformVideoController(
    Player player, {
    this.acceptHdr = true,
    this.pendingHdr,
  }) : super(player, const VideoControllerConfiguration());

  final bool acceptHdr;
  final Completer<bool>? pendingHdr;
  final List<(bool, double, double)> hdrCalls = <(bool, double, double)>[];

  @override
  Future<void> setSize({int? width, int? height}) async {}

  @override
  Future<bool> setHdrOutput({
    required bool enabled,
    required double referenceWhiteNits,
    required double targetPeakNits,
  }) async {
    hdrCalls.add((enabled, referenceWhiteNits, targetPeakNits));
    if (enabled && pendingHdr != null) return pendingHdr!.future;
    return enabled && acceptHdr;
  }
}

class _TrackingValueNotifier<T> extends ValueNotifier<T> {
  _TrackingValueNotifier(super.value);

  bool get hasActiveListeners => hasListeners;
}

class _FakeHdrOutputChannel extends HdrOutputChannel {
  _FakeHdrOutputChannel({
    required this.display,
    this.supported = true,
    this.engineAcceptsHdr = true,
    this.pendingDisplayInfo,
    this.pendingSetCompositorHdr,
    List<(bool, double)>? sharedSetCalls,
  }) : setCalls = sharedSetCalls ?? <(bool, double)>[],
       super(isWindows: false);

  HdrDisplayInfo display;
  final bool supported;
  final bool engineAcceptsHdr;
  Completer<HdrDisplayInfo>? pendingDisplayInfo;
  Completer<bool>? pendingSetCompositorHdr;

  int displayInfoCalls = 0;
  int supportedCalls = 0;
  final List<(bool, double)> setCalls;

  void triggerDisplayChanged() {
    onDisplayChanged?.call();
  }

  @override
  Future<HdrDisplayInfo> displayInfo() async {
    displayInfoCalls++;
    final Completer<HdrDisplayInfo>? pending = pendingDisplayInfo;
    if (pending != null) {
      pendingDisplayInfo = null;
      return pending.future;
    }
    return display;
  }

  @override
  Future<bool> compositorHdrSupported() async {
    supportedCalls++;
    return supported;
  }

  @override
  Future<bool> setCompositorHdrOutput({
    required bool enabled,
    required double sdrWhiteNits,
  }) async {
    setCalls.add((enabled, sdrWhiteNits));
    final Completer<bool>? pending = pendingSetCompositorHdr;
    if (pending != null && enabled) {
      pendingSetCompositorHdr = null;
      return pending.future;
    }
    return enabled && engineAcceptsHdr;
  }
}

double _pow(double base, double exponent) =>
    math.pow(base, exponent).toDouble();

class _StatefulProbe extends StatefulWidget {
  const _StatefulProbe();

  @override
  State<_StatefulProbe> createState() => _StatefulProbeState();
}

class _StatefulProbeState extends State<_StatefulProbe> {
  @override
  Widget build(BuildContext context) => const SizedBox(width: 10, height: 10);
}
