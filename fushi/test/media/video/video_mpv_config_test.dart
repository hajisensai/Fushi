import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_mpv_config.dart';
import 'package:fushi_engine/media/video/bluray/bluray_source.dart'
    show BlurayEdlSegment, buildBlurayEdlUri;

void main() {
  group('parseMpvConf', () {
    test('parses key=value, ignores comments/blank', () {
      final Map<String, String> m = parseMpvConf('''
# comment
hwdec=auto-safe

scale=ewa_lanczossharp
keep-open=yes
''');
      expect(m['hwdec'], 'auto-safe');
      expect(m['scale'], 'ewa_lanczossharp');
      expect(m['keep-open'], 'yes');
      expect(m.containsKey('# comment'), isFalse);
    });

    test('bare flag -> yes', () {
      final Map<String, String> m = parseMpvConf('save-position-on-quit');
      expect(m['save-position-on-quit'], 'yes');
    });

    test('strips wrapping quotes', () {
      final Map<String, String> m = parseMpvConf('screenshot-dir="~/Pictures"');
      expect(m['screenshot-dir'], '~/Pictures');
    });
  });

  group('buildMpvProperties', () {
    test('defaults enable conservative built-in image enhancement', () {
      // isAndroid/isWindows:false 钉非 Android 非 Windows：hwdec 透传 auto-safe
      // （Android 改写见 resolvePlatformHwdec 组；Windows 改写见 BUG-1639 守卫）。
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults,
        isAndroid: false,
        isWindows: false,
      );
      expect(m['hwdec'], 'auto-safe');
      expect(VideoMpvConfig.defaults.highQuality, isTrue);
      expect(VideoMpvConfig.decode('').highQuality, isTrue);
      expect(m['scale'], 'ewa_lanczossharp');
      expect(m['cscale'], 'ewa_lanczossharp');
      expect(m['dscale'], 'mitchell');
      expect(m['deband'], 'no');
      expect(m['dither-depth'], 'no');
      expect(m['brightness'], '0');
      expect(m['contrast'], '0');
      expect(m['saturation'], '0');
      expect(m['gamma'], '0');
      expect(m['hue'], '0');
      expect(m['video-rotate'], '0');
      expect(m['loop-file'], 'no');
      // 新增结构化项的中性默认（= mpv 默认，视觉等价）。
      // sigmoid 上采样默认关（BUG-538：mpv 默认 yes 但性能占用偏大，本 app 默认 no）。
      expect(m['sigmoid-upscaling'], 'no');
      expect(VideoMpvConfig.defaults.sigmoidUpscaling, isFalse);
      expect(VideoMpvConfig.decode('').sigmoidUpscaling, isFalse);
      expect(m['correct-downscaling'], 'no');
      expect(m['panscan'], '0.0');
      expect(m['audio-delay'], '0.0');
      expect(m['audio-pitch-correction'], 'yes'); // mpv 默认 yes
      // BUG-798：auto-safe 下发标准布局白名单（而非透传源布局），绕开含 FLC 的奇异
      // 布局做输出目标时 libswresample 无法初始化 → 无声。末位 stereo 永远兜底。
      expect(m['audio-channels'], '7.1,5.1,stereo');
      expect(m['audio-normalize-downmix'], 'no');
      // 杜比 / DTS 直通默认关，且关着也要显式下发空串（= mpv 默认，全部本地解码），
      // 运行时关掉开关才能真的撤回直通。
      expect(VideoMpvConfig.defaults.audioPassthrough, isFalse);
      expect(m['audio-spdif'], '');
    });

    test('audio group passes through', () {
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults.copyWith(
          audioDelayMs: 250,
          audioPitchCorrection: false,
          audioChannels: 'stereo',
          normalizeDownmix: true,
          audioPassthrough: true,
        ),
      );
      expect(m['audio-delay'], '0.25'); // 250ms = 0.25s
      expect(m['audio-spdif'], 'ac3,eac3,truehd,dts-hd');
      expect(m['audio-pitch-correction'], 'no');
      expect(m['audio-channels'], 'stereo');
      expect(m['audio-normalize-downmix'], 'yes');
    });

    // 直通时 mpv 手里是压缩码流：软件音量 / 静音不作用（ao.c process_plane 不认 spdif
    // 格式），倍速只能插 drop 整帧丢弃 / 重复。所以倍速 ≠ 1、音量未满、静音时必须改回
    // 本地解码，而不是让这些操作静默失效或断续。
    group('resolveAudioSpdif (passthrough vs. speed / volume)', () {
      test('off stays off regardless of speed / volume', () {
        expect(resolveAudioSpdif(passthrough: false), '');
        expect(
          resolveAudioSpdif(
            passthrough: false,
            playbackSpeed: 1.0,
            outputVolume: 100,
          ),
          '',
        );
      });

      test('on at 1x and full volume passes through', () {
        expect(resolveAudioSpdif(passthrough: true), kAudioPassthroughCodecs);
        expect(
          resolveAudioSpdif(
            passthrough: true,
            playbackSpeed: 1.0,
            outputVolume: 100,
          ),
          kAudioPassthroughCodecs,
        );
      });

      test('speed other than 1x falls back to local decode', () {
        for (final double speed in <double>[0.5, 0.75, 1.25, 1.5, 2.0, 3.0]) {
          expect(
            resolveAudioSpdif(passthrough: true, playbackSpeed: speed),
            '',
            reason: 'speed $speed',
          );
        }
      });

      test('volume below 100 or muted (0) falls back to local decode', () {
        expect(resolveAudioSpdif(passthrough: true, outputVolume: 99.0), '');
        expect(resolveAudioSpdif(passthrough: true, outputVolume: 50.0), '');
        expect(resolveAudioSpdif(passthrough: true, outputVolume: 0.0), '');
      });

      // W-qZRr3lwK：音量放大（> 100%）同样是按采样乘增益，压缩码流放大不了。
      test('boosted volume above 100 falls back to local decode', () {
        expect(resolveAudioSpdif(passthrough: true, outputVolume: 150.0), '');
        expect(resolveAudioSpdif(passthrough: true, outputVolume: 200.0), '');
      });

      test('buildMpvProperties applies the same rule', () {
        final VideoMpvConfig on = VideoMpvConfig.defaults.copyWith(
          audioPassthrough: true,
        );
        expect(buildMpvProperties(on)['audio-spdif'], kAudioPassthroughCodecs);
        expect(buildMpvProperties(on, playbackSpeed: 1.5)['audio-spdif'], '');
        expect(buildMpvProperties(on, outputVolume: 0)['audio-spdif'], '');
        expect(
          buildMpvProperties(
            on,
            playbackSpeed: 1.0,
            outputVolume: 100,
          )['audio-spdif'],
          kAudioPassthroughCodecs,
        );
      });

      // 接线守卫：倍速 / 音量 / 静音三个入口都要重新判定直通，开片与运行时改配置
      // 都要把当前倍速与可听音量带进去，否则上面的规则只在设置页生效。
      test(
        'VideoPlayerController re-evaluates spdif on speed / volume / mute',
        () {
          final String src = File(
            'lib/src/media/video/video_player_controller.dart',
          ).readAsStringSync();
          String body(String signature) {
            final int start = src.indexOf(signature);
            expect(start, isNonNegative, reason: signature);
            final int end = src.indexOf('\n  }\n', start);
            return src.substring(start, end);
          }

          expect(
            body('Future<void> setSpeed(double rate)'),
            contains('_syncAudioSpdif()'),
          );
          expect(
            body('Future<void> setVolume(double value)'),
            contains('_syncAudioSpdif()'),
          );
          expect(
            body('Future<double> toggleMute()'),
            contains('_syncAudioSpdif()'),
          );
          expect(
            body('Future<void> applyMpvConfig(VideoMpvConfig config)'),
            contains('outputVolume: _outputVolume'),
          );
          expect(
            RegExp(
              r'applyMpvConfigToPlayer\(\s*player,\s*effectiveMpvConfig,\s*'
              r'playbackSpeed: initialSpeed,',
            ).hasMatch(src),
            isTrue,
          );
        },
      );
    });

    // BUG-798：特殊多声道布局（6.1 FL+FR+FC+LFE+BL+BR+FLC）无声——auto-safe 透传源布局
    // 令 libswresample 无法为含 FLC 的输出布局建矩阵。修复=auto-safe 解析成标准布局白名单。
    group('resolveAudioChannels (BUG-798 exotic layout silence)', () {
      test('auto-safe -> standard layout whitelist (never exotic output)', () {
        // 白名单只含标准布局（无 FLC/FRC），高→低有序，末位 stereo 永远兜底。
        expect(resolveAudioChannels('auto-safe'), '7.1,5.1,stereo');
      });

      test('whitelist ends with stereo so audio never falls silent', () {
        final String wl = resolveAudioChannels('auto-safe');
        expect(wl.split(',').last, 'stereo');
        // 白名单不含任何带 FLC/FRC 的奇异输出布局。
        expect(wl.toLowerCase().contains('flc'), isFalse);
        expect(wl.toLowerCase().contains('frc'), isFalse);
      });

      test('explicit stereo / mono pass through unchanged', () {
        expect(resolveAudioChannels('stereo'), 'stereo');
        expect(resolveAudioChannels('mono'), 'mono');
      });

      test(
        'buildMpvProperties keeps explicit stereo (user forced downmix)',
        () {
          final Map<String, String> m = buildMpvProperties(
            VideoMpvConfig.defaults.copyWith(audioChannels: 'stereo'),
            isAndroid: false,
          );
          expect(m['audio-channels'], 'stereo');
        },
      );
    });

    test('hwdec value passes through (non-Android, non-Windows)', () {
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults.copyWith(hwdec: 'auto-safe'),
        isAndroid: false,
        isWindows: false,
      );
      expect(m['hwdec'], 'auto-safe');
    });

    test('highQuality on -> high-quality scale chain', () {
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults.copyWith(highQuality: true),
      );
      expect(m['scale'], 'ewa_lanczossharp');
      expect(m['cscale'], 'ewa_lanczossharp');
      expect(m['dscale'], 'mitchell');
    });

    test(
      'toggles off -> explicit mpv defaults (so runtime switch-off resets)',
      () {
        final Map<String, String> m = buildMpvProperties(
          VideoMpvConfig.defaults.copyWith(highQuality: false, deband: false),
        );
        expect(m['scale'], 'bilinear');
        expect(m['deband'], 'no');
      },
    );

    test('interpolation on -> interpolation+video-sync+tscale', () {
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults.copyWith(interpolation: true),
      );
      expect(m['interpolation'], 'yes');
      expect(m['video-sync'], 'display-resample');
      expect(m['tscale'], 'oversample');
    });

    test('color equalizer + geometry pass through', () {
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults.copyWith(
          brightness: 10,
          contrast: -5,
          saturation: 20,
          videoRotate: 90,
          videoZoom: 0.5,
          aspectOverride: '16:9',
        ),
      );
      expect(m['brightness'], '10');
      expect(m['contrast'], '-5');
      expect(m['saturation'], '20');
      expect(m['video-rotate'], '90');
      expect(m['video-zoom'], '0.5');
      expect(m['video-aspect-override'], '16:9');
    });

    test('raw overrides toggle-derived', () {
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults.copyWith(
          hwdec: 'auto-safe',
          rawConf: 'hwdec=no',
        ),
      );
      expect(m['hwdec'], 'no'); // raw 优先
    });
  });

  group('resolvePlatformHwdec (BUG-465 Android HEVC surface-null)', () {
    // 根因：media_kit Android 纹理渲染（vo=gpu/gpu-context=android，无直渲 surface），
    // 而 auto-safe/auto 在 Android 选 surface-直渲 mediacodec → Both surface and
    // native_window are NULL。修复=Android 改写成 copy 变体。
    test('Android: auto-safe -> auto-copy', () {
      expect(resolvePlatformHwdec('auto-safe', isAndroid: true), 'auto-copy');
    });
    test('Android: auto -> auto-copy', () {
      expect(resolvePlatformHwdec('auto', isAndroid: true), 'auto-copy');
    });
    test('Android: no (software) passes through', () {
      expect(resolvePlatformHwdec('no', isAndroid: true), 'no');
    });
    test('Android: auto-copy (already copy) passes through', () {
      expect(resolvePlatformHwdec('auto-copy', isAndroid: true), 'auto-copy');
    });
    test('non-Android: every value passes through unchanged', () {
      expect(
        resolvePlatformHwdec('auto-safe', isAndroid: false, isWindows: false),
        'auto-safe',
      );
      expect(
        resolvePlatformHwdec('auto', isAndroid: false, isWindows: false),
        'auto',
      );
      expect(
        resolvePlatformHwdec('no', isAndroid: false, isWindows: false),
        'no',
      );
      expect(
        resolvePlatformHwdec('auto-copy', isAndroid: false, isWindows: false),
        'auto-copy',
      );
    });
    test('buildMpvProperties on Android downs auto-safe to copy variant', () {
      // 守卫：下发到 libmpv 的 hwdec 在 Android 必为 copy 变体，不被回退成 surface-直渲。
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults, // 默认 hwdec=auto-safe
        isAndroid: true,
      );
      expect(m['hwdec'], 'auto-copy');
    });
    test('buildMpvProperties keeps explicit no (software) on Android', () {
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults.copyWith(hwdec: 'no'),
        isAndroid: true,
      );
      expect(m['hwdec'], 'no');
    });
  });

  group('resolveScaleProperties (TODO-1196 移动端 HEVC 缩放闪烁降级)', () {
    // 根因：桌面 ewa_lanczossharp（EWA polar 多抽头）缩放画质最好但每帧极重；realme8 等
    // 移动中端 GPU + media_kit 纹理管线扛不住 → 掉帧/GL 表面重建 → 闪烁（用户 BUG-465 亲测）。
    // 修复=移动端即便 highQuality 开也回落轻量可分离 spline36，桌面保持 ewa 不降级。
    test('mobile highQuality: 回落轻量 spline36，绝不下发 ewa_lanczossharp', () {
      final Map<String, String> m = resolveScaleProperties(
        true,
        isMobile: true,
      );
      expect(m['scale'], 'spline36');
      expect(m['cscale'], 'spline36');
      // 关键守卫：移动端绝不下发重 EWA polar 缩放（闪烁根因）。
      expect(m['scale'], isNot('ewa_lanczossharp'));
      expect(m['cscale'], isNot('ewa_lanczossharp'));
      expect(m['dscale'], 'mitchell');
      expect(m['scale-antiring'], '0');
      expect(m['cscale-antiring'], '0');
    });
    test('desktop highQuality: 保持高画质 ewa_lanczossharp（桌面画质不降级）', () {
      final Map<String, String> m = resolveScaleProperties(
        true,
        isMobile: false,
      );
      expect(m['scale'], 'ewa_lanczossharp');
      expect(m['cscale'], 'ewa_lanczossharp');
      expect(m['dscale'], 'mitchell');
      expect(m['scale-antiring'], '0.7');
      expect(m['cscale-antiring'], '0.7');
    });
    test('highQuality off: 两端一致回落 mpv 默认 bilinear（运行时可复位）', () {
      for (final bool mobile in <bool>[true, false]) {
        final Map<String, String> m = resolveScaleProperties(
          false,
          isMobile: mobile,
        );
        expect(m['scale'], 'bilinear', reason: 'mobile=$mobile');
        expect(m['cscale'], 'bilinear', reason: 'mobile=$mobile');
        expect(m['dscale'], 'bilinear', reason: 'mobile=$mobile');
      }
    });
    test('buildMpvProperties(isMobile:true) 默认高画质下不下发 ewa_lanczossharp', () {
      // 端到端守卫：移动端默认配置（highQuality=true）下发到 libmpv 的 scale 必为轻量链。
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults,
        isMobile: true,
      );
      expect(m['scale'], 'spline36');
      expect(m['cscale'], 'spline36');
      expect(m['scale'], isNot('ewa_lanczossharp'));
    });
    test('buildMpvProperties(isMobile:false) 桌面默认高画质仍下发 ewa_lanczossharp', () {
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults,
        isMobile: false,
      );
      expect(m['scale'], 'ewa_lanczossharp');
      expect(m['cscale'], 'ewa_lanczossharp');
    });
    test('用户仍可手动开高画质：开关语义不变（只改移动端实际下发的滤镜）', () {
      // 移动端只改实际下发滤镜，不删/不翻转 highQuality 开关；语义保留 true。
      expect(VideoMpvConfig.defaults.highQuality, isTrue);
      final VideoMpvConfig on = VideoMpvConfig.defaults.copyWith(
        highQuality: true,
      );
      expect(on.highQuality, isTrue);
      expect(
        resolveScaleProperties(on.highQuality, isMobile: true)['scale'],
        'spline36',
      );
    });
  });

  group('resolveAndroidPixelFormatProperties '
      '(TODO-1196 / BUG-465 Mali-G76 10-bit GL 纹理 OOM)', () {
    // 根因：media_kit Android 纹理渲染（vo=gpu/opengl-es）下，10-bit 帧需 16-bit 纹理格式，
    // Mali-G76 GL ES 驱动分配时 OUT_OF_MEMORY → 帧上不了屏（blank）/ 偶发成功交替（闪烁）。
    // 软解与 copy 硬解的公共下游都是这段 10-bit GL 上屏 → hwdec 改写救不了，必须 VO 前降位。
    // 修复=Android 无条件下发 vf=format=yuv420p，让 GL 路径只见 8-bit。
    test('Android: 下发 vf=format=yuv420p（VO 前把 10-bit 降 8-bit）', () {
      final Map<String, String> m = resolveAndroidPixelFormatProperties(
        isAndroid: true,
      );
      expect(m['vf'], 'format=yuv420p');
      // 只发 vf 这一个 key，不碰画质/解码/几何等属性。
      expect(m.keys.toSet(), <String>{'vf'});
    });
    test('non-Android: 不下发 vf（桌面/iOS 零行为变化）', () {
      final Map<String, String> m = resolveAndroidPixelFormatProperties(
        isAndroid: false,
      );
      expect(m.containsKey('vf'), isFalse);
      expect(m.isEmpty, isTrue);
    });
    test('buildMpvProperties(isAndroid:true) 端到端下发 vf 降位', () {
      // 端到端守卫：Android 下发到 libmpv 的属性必含 vf=format=yuv420p，10-bit 不进 GL。
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults,
        isAndroid: true,
      );
      expect(m['vf'], 'format=yuv420p');
    });
    test('buildMpvProperties(isAndroid:false) 桌面不下发 vf', () {
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults,
        isAndroid: false,
      );
      expect(m.containsKey('vf'), isFalse);
    });
    test('rawConf 的 vf 覆盖默认降位（高级逃生口，raw 最后合并优先）', () {
      // 用户经 rawConf 显式指定 vf 时，raw 优先——保留高级逃生口。
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults.copyWith(rawConf: 'vf=format=yuv444p16'),
        isAndroid: true,
      );
      expect(m['vf'], 'format=yuv444p16');
    });
  });

  group('resolveTextureColorTargetProperties (BUG-2861 mac 视频发灰)', () {
    // 根因：Flutter macOS 合成面固定 sRGB、外部纹理按原值采样；mpv target-trc=auto 对
    // SDR 片源不换 gamma，BT.1886 值被按 sRGB 解释 → 暗部抬亮发灰。修复=Apple 两端把输出
    // 目标钉成 sRGB（IINA 按图层色彩空间做色彩管理的同一思路）。
    test('Apple（macOS / iOS）: 输出目标钉成 BT.709 + sRGB', () {
      expect(
        resolveTextureColorTargetProperties(isApplePlatform: true),
        <String, String>{'target-prim': 'bt.709', 'target-trc': 'srgb'},
      );
    });
    test('非 Apple: 不下发（Windows / Android 零行为变化）', () {
      expect(
        resolveTextureColorTargetProperties(isApplePlatform: false),
        isEmpty,
      );
    });
    test('buildMpvProperties 端到端：Apple 下发、其它平台不下发', () {
      final Map<String, String> mac = buildMpvProperties(
        VideoMpvConfig.defaults,
        isApplePlatform: true,
      );
      expect(mac['target-trc'], 'srgb');
      expect(mac['target-prim'], 'bt.709');
      final Map<String, String> other = buildMpvProperties(
        VideoMpvConfig.defaults,
        isApplePlatform: false,
      );
      expect(other.containsKey('target-trc'), isFalse);
      expect(other.containsKey('target-prim'), isFalse);
    });
    test('rawConf 仍可覆盖输出目标（高级逃生口）', () {
      final Map<String, String> m = buildMpvProperties(
        VideoMpvConfig.defaults.copyWith(rawConf: 'target-trc=gamma2.2'),
        isApplePlatform: true,
      );
      expect(m['target-trc'], 'gamma2.2');
    });
  });

  // W-qZRr3lwK：音量上限 100 / 150 / 200（mpv `volume-max`）。
  group('volumeMax (W-qZRr3lwK)', () {
    test('defaults to 100 and is sent to mpv as volume-max', () {
      expect(VideoMpvConfig.defaults.volumeMax, 100);
      expect(buildMpvProperties(VideoMpvConfig.defaults)['volume-max'], '100');
      expect(
        buildMpvProperties(
          VideoMpvConfig.defaults.copyWith(volumeMax: 200),
        )['volume-max'],
        '200',
      );
    });

    test('round-trips and rejects values outside the whitelist', () {
      for (final int max in kVideoVolumeMaxValues) {
        final VideoMpvConfig decoded = VideoMpvConfig.decode(
          VideoMpvConfig.encode(
            VideoMpvConfig.defaults.copyWith(volumeMax: max),
          ),
        );
        expect(decoded.volumeMax, max);
      }
      expect(VideoMpvConfig.decode('{"volumeMax": 1000}').volumeMax, 100);
      expect(VideoMpvConfig.decode('{"volumeMax": "200"}').volumeMax, 100);
      expect(VideoMpvConfig.decode('{"hwdec": "no"}').volumeMax, 100);
    });
  });

  group('encode/decode', () {
    test('round-trips all fields', () {
      final VideoMpvConfig c = VideoMpvConfig.defaults.copyWith(
        hwdec: 'auto-copy',
        highQuality: true,
        deband: true,
        dither: true,
        interpolation: true,
        deinterlace: true,
        videoRotate: 180,
        videoZoom: -0.5,
        aspectOverride: '4:3',
        brightness: 5,
        contrast: 6,
        saturation: 7,
        gamma: 8,
        hue: 9,
        sigmoidUpscaling: false,
        correctDownscaling: true,
        panscan: 0.3,
        audioDelayMs: -150,
        audioPitchCorrection: false,
        audioChannels: 'mono',
        normalizeDownmix: true,
        audioPassthrough: true,
        loopFile: true,
        rawConf: 'vo=gpu-next',
      );
      final VideoMpvConfig back = VideoMpvConfig.decode(
        VideoMpvConfig.encode(c),
      );
      expect(back.hwdec, 'auto-copy');
      expect(back.highQuality, isTrue);
      expect(back.deinterlace, isTrue);
      expect(back.videoRotate, 180);
      expect(back.videoZoom, -0.5);
      expect(back.aspectOverride, '4:3');
      expect(back.brightness, 5);
      expect(back.hue, 9);
      expect(back.sigmoidUpscaling, isFalse);
      expect(back.correctDownscaling, isTrue);
      expect(back.panscan, 0.3);
      expect(back.audioDelayMs, -150);
      expect(back.audioPitchCorrection, isFalse);
      expect(back.audioChannels, 'mono');
      expect(back.normalizeDownmix, isTrue);
      expect(back.audioPassthrough, isTrue);
      expect(back.loopFile, isTrue);
      expect(back.rawConf, 'vo=gpu-next');
    });

    test('decode empty/garbage -> defaults', () {
      expect(VideoMpvConfig.decode('').hwdec, 'auto-safe');
      expect(VideoMpvConfig.decode('').highQuality, isTrue);
      expect(VideoMpvConfig.decode('garbage').rawConf, '');
      expect(VideoMpvConfig.decode('garbage').brightness, 0);
    });

    test('legacy config missing image enhancement migrates to new default', () {
      final VideoMpvConfig c = VideoMpvConfig.decode('{"hwdec":"auto-safe"}');
      expect(c.highQuality, isTrue);
    });

    test('legacy config missing sigmoid key migrates to off (BUG-538)', () {
      // 无 sigmoidUpscaling 键的旧配置（该键存在前存的）迁移到默认关，不再残留旧默认开。
      final VideoMpvConfig c = VideoMpvConfig.decode('{"hwdec":"auto-safe"}');
      expect(c.sigmoidUpscaling, isFalse);
      expect(buildMpvProperties(c)['sigmoid-upscaling'], 'no');
    });

    test('explicit sigmoid on round-trips + emits yes (BUG-538)', () {
      // 用户手动开 sigmoid：显式 true 必须存得住、下发 yes（默认关不影响可选开启）。
      final VideoMpvConfig c = VideoMpvConfig.decode(
        VideoMpvConfig.encode(
          VideoMpvConfig.defaults.copyWith(sigmoidUpscaling: true),
        ),
      );
      expect(c.sigmoidUpscaling, isTrue);
      expect(buildMpvProperties(c)['sigmoid-upscaling'], 'yes');
    });

    test('decode invalid hwdec falls back to automatic safe detection', () {
      final VideoMpvConfig c = VideoMpvConfig.decode('{"hwdec":"bad"}');
      expect(c.hwdec, 'auto-safe');
    });

    test('legacy default hwdec=no migrates to automatic safe detection', () {
      final VideoMpvConfig c = VideoMpvConfig.decode('{"hwdec":"no"}');
      expect(c.hwdec, 'auto-safe');
    });

    test('encoded explicit hwdec off remains off', () {
      final VideoMpvConfig c = VideoMpvConfig.decode(
        VideoMpvConfig.encode(VideoMpvConfig.defaults.copyWith(hwdec: 'no')),
      );
      expect(c.hwdec, 'no');
    });

    test('encoded explicit image enhancement off remains off', () {
      final VideoMpvConfig c = VideoMpvConfig.decode(
        VideoMpvConfig.encode(
          VideoMpvConfig.defaults.copyWith(highQuality: false),
        ),
      );
      expect(c.highQuality, isFalse);
      expect(buildMpvProperties(c)['scale'], 'bilinear');
    });

    test('decode clamps out-of-range color/rotate', () {
      final VideoMpvConfig c = VideoMpvConfig.decode(
        '{"brightness":999,"contrast":-999,"videoRotate":45,"videoZoom":99}',
      );
      expect(c.brightness, lessThanOrEqualTo(100));
      expect(c.contrast, greaterThanOrEqualTo(-100));
      expect(<int>[0, 90, 180, 270].contains(c.videoRotate), isTrue);
      expect(c.videoZoom, lessThanOrEqualTo(2.0));
    });
  });

  group('isNetworkStreamUri (TODO-033 #1)', () {
    test('http(s) stream URIs are network streams', () {
      expect(
        isNetworkStreamUri(
          'http://192.168.1.34:19632/api/library/videos/'
          'video%2Ffilm/stream?token=abc',
        ),
        isTrue,
      );
      expect(isNetworkStreamUri('https://host/clip.mkv'), isTrue);
      // 大小写无关（Uri.scheme 归一化，再保险小写比较）。
      expect(isNetworkStreamUri('HTTP://host/clip.mkv'), isTrue);
    });

    test('local file URIs / bare paths are NOT network streams', () {
      // mediaUriForVideoPath 对本地文件产出的就是 file:// URI。
      expect(isNetworkStreamUri('file:///home/u/clip.mkv'), isFalse);
      expect(isNetworkStreamUri('file://C:/videos/clip.mp4'), isFalse);
      // 其它非网络 scheme 也不注入。
      expect(isNetworkStreamUri('content://media/external/video/1'), isFalse);
      expect(isNetworkStreamUri(''), isFalse);
    });

    test('edl:// is judged by its segments (BUG-3236)', () {
      // 互联 host 的蓝光标题：段是 host 的 http 流 → 要网络缓存 / 超时调优。
      expect(
        isNetworkStreamUri(
          buildBlurayEdlUri(<BlurayEdlSegment>[
            (
              source: 'http://h:1/api/library/videos/d/bdclip.m2ts?token=t&n=0',
              inTimeTicks: 468000,
              durationTicks: 54000,
            ),
          ]),
        ),
        isTrue,
      );
      // 本地未加密盘：段是本地路径。
      expect(
        isNetworkStreamUri(
          buildBlurayEdlUri(<BlurayEdlSegment>[
            (
              source: r'D:\Disc\BDMV\STREAM\00001.m2ts',
              inTimeTicks: 0,
              durationTicks: 45000,
            ),
          ]),
        ),
        isFalse,
      );
    });
  });

  group('buildSubtitleSuppressionProperties (TODO-080/092, BUG-190)', () {
    test('emits exactly sub-auto=no + sub-visibility=no', () {
      final Map<String, String> m = buildSubtitleSuppressionProperties();
      // 禁止 libmpv 自动重选字幕轨（根治异步轨就绪后的自动重选竞态）。
      expect(m['sub-auto'], 'no');
      // 即便某轨仍被选中也不渲染画面字幕（字幕走可点 overlay）。
      expect(m['sub-visibility'], 'no');
      // 只发这两个 key，不碰画质/解码/几何/网络等属性。
      expect(m.keys.toSet(), <String>{'sub-auto', 'sub-visibility'});
    });
  });

  group('buildGraphicSubtitleVisibilityProperties (BUG-190 图形 PGS 例外)', () {
    test('reopens only sub-visibility=yes, never touches sub-auto', () {
      final Map<String, String> m = buildGraphicSubtitleVisibilityProperties();
      // 图形轨走 libmpv 画面渲染：重新打开可见性。
      expect(m['sub-visibility'], 'yes');
      // sub-auto 必须保持「不自动选」——轨由代码显式 setSubtitleTrack 选定，
      // 这里若重发 sub-auto 会让 mpv 又自动选轨，破坏抑制。
      expect(m.containsKey('sub-auto'), isFalse);
      // 只发 sub-visibility 这一个 key。
      expect(m.keys.toSet(), <String>{'sub-visibility'});
    });
  });

  group('图形字幕 seek 预读（BUG-3104）', () {
    test('Matroska：开字幕预读、不加解码提前量（只多读数据不多解码）', () {
      final Map<String, String> m = buildGraphicSubtitleSeekPrerollProperties(
        matroska: true,
      );
      expect(m['demuxer-mkv-subtitle-preroll'], 'yes');
      expect(m['demuxer-mkv-subtitle-preroll-secs'], '10');
      expect(m['hr-seek-demuxer-offset'], '0');
    });

    test('m2ts / ts 等：mpv 没有字幕预读，只能让精确 seek 提前解复用', () {
      final Map<String, String> m = buildGraphicSubtitleSeekPrerollProperties(
        matroska: false,
      );
      expect(m['hr-seek-demuxer-offset'], '$kGraphicSubtitleSeekOffsetSeconds');
      expect(kGraphicSubtitleSeekOffsetSeconds, greaterThanOrEqualTo(5));
    });

    test('离开图形字幕：还原成 mpv 默认值，键集合与开启时一致', () {
      final Map<String, String> reset =
          buildDefaultSubtitleSeekPrerollProperties();
      expect(reset, <String, String>{
        'demuxer-mkv-subtitle-preroll': 'index',
        'demuxer-mkv-subtitle-preroll-secs': '1',
        'hr-seek-demuxer-offset': '0',
      });
      expect(
        reset.keys.toSet(),
        buildGraphicSubtitleSeekPrerollProperties(matroska: false).keys.toSet(),
      );
    });

    test('file-format 判 Matroska', () {
      expect(isMatroskaFileFormat('mkv'), isTrue);
      expect(isMatroskaFileFormat('matroska,webm'), isTrue);
      expect(isMatroskaFileFormat('mpegts'), isFalse);
      expect(isMatroskaFileFormat(null), isFalse);
    });

    test('控制器接线：选图形轨开预读、关字幕 / 换片还原', () {
      final String src = File(
        'lib/src/media/video/video_player_controller.dart',
      ).readAsStringSync();
      final int select = src.indexOf(
        // BUG-3276 起签名多了命名参数 timingInput，只锚方法名。
        'Future<bool> selectEmbeddedGraphicTrack(',
      );
      final String selectBody = src.substring(
        select,
        src.indexOf('\n  }\n', select),
      );
      expect(
        selectBody.contains('buildGraphicSubtitleSeekPrerollProperties('),
        isTrue,
      );
      final int off = src.indexOf(
        'Future<void> selectSubtitleTrack(SubtitleTrack track)',
      );
      final String offBody = src.substring(off, src.indexOf('\n  }\n', off));
      expect(
        offBody.contains('buildDefaultSubtitleSeekPrerollProperties()'),
        isTrue,
      );
      expect(
        'buildDefaultSubtitleSeekPrerollProperties()'.allMatches(src).length,
        greaterThanOrEqualTo(2),
        reason: 'load 换片也要还原，不把上一段图形字幕的预读带到新片',
      );
    });
  });

  group('buildSubtitleDelayProperty (BUG-301 图形字幕调轴)', () {
    test('positive delay -> sub-delay seconds, same sign (no flip)', () {
      // _delayMs 正＝字幕延后，mpv sub-delay 正＝字幕延后，同向不翻符号。
      final Map<String, String> m = buildSubtitleDelayProperty(1500);
      expect(m['sub-delay'], '1.5');
      expect(m.keys.toSet(), <String>{'sub-delay'});
    });

    test('negative delay -> negative sub-delay seconds', () {
      final Map<String, String> m = buildSubtitleDelayProperty(-2000);
      expect(m['sub-delay'], '-2.0');
    });

    test('zero delay -> sub-delay 0 (复位)', () {
      // 非图形模式 setDelayMs 用它显式复位，防上一段图形轨的 sub-delay 残留。
      final Map<String, String> m = buildSubtitleDelayProperty(0);
      expect(m['sub-delay'], '0.0');
    });

    test('only sub-delay key (不碰画质/抑制属性)', () {
      final Map<String, String> m = buildSubtitleDelayProperty(500);
      expect(m.containsKey('sub-visibility'), isFalse);
      expect(m.containsKey('sub-auto'), isFalse);
      expect(m.containsKey('audio-delay'), isFalse);
    });
  });

  group('buildNetworkCacheProperties (TODO-033 #1)', () {
    test('desktop emits conservative network cache/readahead tuning', () {
      final Map<String, String> m = buildNetworkCacheProperties(
        isMobile: false,
      );
      // 流缓存显式开启。
      expect(m['cache'], 'yes');
      // 内存缓存：media_kit 的 cache-on-disk=yes 没有 cache-dir，开流必报错（BUG-4121）。
      expect(m['cache-on-disk'], 'no');
      // 预读时长目标（受字节上限封顶）。
      expect(m['cache-secs'], '30');
      // 字节上限是缓存真实约束：128MiB（> media_kit 默认 32MiB）。
      expect(m['demuxer-max-bytes'], '${128 * 1024 * 1024}');
      // 向后缓冲（回退 seek 不重拉），取前向一半。
      expect(m['demuxer-max-back-bytes'], '${64 * 1024 * 1024}');
      // 容忍 WiFi 抖动：放宽 media_kit 默认 5s 超时到 30s。
      expect(m['network-timeout'], '30');
      // FFmpeg http 断流重连选项（只重连 5xx，不重连 4xx）。
      expect(m['stream-lavf-o'], kMpvNetworkStreamLavfOptions);
      expect(m['stream-lavf-o'], contains('reconnect=1'));
      expect(m['stream-lavf-o'], contains('reconnect_streamed=1'));
      expect(m['stream-lavf-o'], contains('reconnect_on_network_error=1'));
      expect(m['stream-lavf-o'], contains('reconnect_on_http_error=5xx'));
      expect(m['stream-lavf-o'], isNot(contains('4xx')));
    });

    test('mobile halves the demuxer buffers (iOS jetsam headroom)', () {
      // iOS/Android 远端播放：128+64MiB demuxer 缓冲叠上解码 surface / 封面
      // ImageCache 后贴着 jetsam 线走（Jellyfin/Emby iOS 闪退），移动端降档。
      final Map<String, String> m = buildNetworkCacheProperties(isMobile: true);
      expect(m['cache'], 'yes');
      expect(m['cache-on-disk'], 'no');
      expect(m['cache-secs'], '20');
      expect(m['demuxer-max-bytes'], '${32 * 1024 * 1024}');
      expect(m['demuxer-max-back-bytes'], '${16 * 1024 * 1024}');
      // 超时容忍与桌面同：抖动判据不随内存分档变。
      expect(m['network-timeout'], '30');
      // 键集合两档完全一致，只有值分档。
      expect(
        m.keys.toSet(),
        buildNetworkCacheProperties(isMobile: false).keys.toSet(),
      );
    });

    test('default platform judgement follows Platform.isAndroid/isIOS', () {
      final bool hostIsMobile = Platform.isAndroid || Platform.isIOS;
      expect(
        buildNetworkCacheProperties(),
        buildNetworkCacheProperties(isMobile: hostIsMobile),
      );
    });

    test('byte caps stay bounded on both tiers (no runaway memory)', () {
      for (final bool mobile in <bool>[false, true]) {
        final Map<String, String> m = buildNetworkCacheProperties(
          isMobile: mobile,
        );
        final int fwd = int.parse(m['demuxer-max-bytes']!);
        final int back = int.parse(m['demuxer-max-back-bytes']!);
        // 上界守卫：单段会话总缓冲 <= 256MiB，避免大码率流爆内存。
        expect(
          fwd,
          lessThanOrEqualTo(256 * 1024 * 1024),
          reason: 'mobile=$mobile',
        );
        expect(back, lessThanOrEqualTo(fwd), reason: 'mobile=$mobile');
        // 下界守卫：不得低于 media_kit 默认 32MiB，否则调优反而缩水。
        expect(
          fwd,
          greaterThanOrEqualTo(32 * 1024 * 1024),
          reason: 'mobile=$mobile',
        );
      }
      // 移动端严格小于桌面：分档不是摆设。
      expect(
        int.parse(
          buildNetworkCacheProperties(isMobile: true)['demuxer-max-bytes']!,
        ),
        lessThan(
          int.parse(
            buildNetworkCacheProperties(isMobile: false)['demuxer-max-bytes']!,
          ),
        ),
      );
    });

    test('only network-relevant keys are emitted (no codec/scale knobs)', () {
      final Map<String, String> m = buildNetworkCacheProperties(
        isMobile: false,
      );
      // 不碰画质/解码/几何属性——那些归 buildMpvProperties 管。
      expect(m.containsKey('scale'), isFalse);
      expect(m.containsKey('hwdec'), isFalse);
      expect(m.containsKey('video-rotate'), isFalse);
      // 全是网络缓存与重连族属性。
      expect(m.keys.toSet(), <String>{
        'cache',
        'cache-on-disk',
        'cache-secs',
        'demuxer-max-bytes',
        'demuxer-max-back-bytes',
        'network-timeout',
        'stream-lavf-o',
      });
    });
  });

  group('Apple HDR 映射白点 target-peak（iOS HDR 片比系统播放器暗）', () {
    test('Apple + HDR 片源：100 尼特落到 SDR 白', () {
      expect(
        resolveTextureHdrTargetPeakProperties(
          sourceHdr: true,
          isApplePlatform: true,
        ),
        <String, String>{'target-peak': '100'},
      );
    });
    test('Apple + SDR 片源：回到 auto（否则 SDR 也被色调映射提亮）', () {
      expect(
        resolveTextureHdrTargetPeakProperties(
          sourceHdr: false,
          isApplePlatform: true,
        ),
        <String, String>{'target-peak': 'auto'},
      );
    });
    test('非 Apple：不下发', () {
      expect(
        resolveTextureHdrTargetPeakProperties(
          sourceHdr: true,
          isApplePlatform: false,
        ),
        isEmpty,
      );
    });
    test('buildMpvProperties 端到端：开片默认按 SDR、HDR 时 100、rawConf 可覆盖', () {
      expect(
        buildMpvProperties(
          VideoMpvConfig.defaults,
          isApplePlatform: true,
        )['target-peak'],
        'auto',
      );
      expect(
        buildMpvProperties(
          VideoMpvConfig.defaults,
          isApplePlatform: true,
          sourceHdr: true,
        )['target-peak'],
        '100',
      );
      expect(
        buildMpvProperties(
          VideoMpvConfig.defaults,
          isApplePlatform: false,
          sourceHdr: true,
        ).containsKey('target-peak'),
        isFalse,
      );
      expect(
        buildMpvProperties(
          VideoMpvConfig.defaults.copyWith(rawConf: 'target-peak=203'),
          isApplePlatform: true,
          sourceHdr: true,
        )['target-peak'],
        '203',
      );
    });
  });
}
