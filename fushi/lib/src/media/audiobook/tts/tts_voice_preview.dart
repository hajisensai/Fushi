import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/audiobook/tts/tts_ui_text.dart';
import 'package:fushi/src/media/playback/clip_audio_player.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_engine/tts/tts_audio_cache.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_reject_split.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';

/// 详情页和选择列表共用的试听。一次只保留一个合成请求和播放器，
/// 切换、退出或自然播完时归还缓存引用，不改当前预设。
class TtsVoicePreview {
  TtsCancelToken? _cancel;
  final ValueNotifier<Object?> _active = ValueNotifier<Object?>(null);
  bool _disposed = false;

  /// 正在合成 / 播放的那一项（[play] 的 id）；没有时为 null。
  ValueListenable<Object?> get active => _active;

  void stop() {
    _cancel?.cancel();
    _cancel = null;
    _active.value = null;
  }

  void dispose() {
    stop();
    _disposed = true;
    _active.dispose();
  }

  Future<void> play({
    required Object id,
    required TtsVoicePreset preset,
    required TtsServices services,
    required String text,
    required ValueChanged<String> onError,
    VoidCallback? onPlaying,
  }) async {
    if (_disposed) return;
    stop();
    final TtsCancelToken cancel = TtsCancelToken();
    _cancel = cancel;
    _active.value = id;
    try {
      final TtsProviderDescriptor? descriptor = services.productionDescriptor(
        preset.providerId,
      );
      if (descriptor == null || !descriptor.isAvailable) {
        onError(t.audiobook_tts_failure_unsupported);
        return;
      }
      if (descriptor.validate(preset).isNotEmpty || text.isEmpty) {
        onError(t.audiobook_tts_voice_incomplete_status);
        return;
      }
      final TtsAudioCache cache = await services.cache();
      cancel.throwIfCancelled();
      final String key = TtsAudioCache.keyFor(
        descriptor.audioIdentity(preset),
        text,
      );
      final TtsCachedAudio audio = await cache.obtain(key, (String out) async {
        cancel.throwIfCancelled();
        final TtsProvider provider = descriptor.create(preset, services.host);
        try {
          return await ttsSynthesizeSplittingOnReject(
            provider,
            text,
            outputPath: out,
            cancel: cancel,
          );
        } finally {
          await provider.dispose();
        }
      });
      cancel.throwIfCancelled();
      final ClipAudioPlayer player = ClipAudioPlayer();
      cache.pin(key);
      final Completer<void> ended = Completer<void>();
      void finish() {
        if (!ended.isCompleted) ended.complete();
      }

      final VoidCallback unsubscribe = cancel.onCancel(finish);
      StreamSubscription<PlayerState>? subscription;
      try {
        await player.setFilePath(audio.path);
        cancel.throwIfCancelled();
        subscription = player.playerStateStream.listen((PlayerState state) {
          if (state.processingState == ProcessingState.completed) finish();
        });
        onPlaying?.call();
        // 桌面 play() 在发出命令时就返回，不能据此判断播放结束。
        unawaited(
          player.play().catchError((Object error, StackTrace stack) {
            if (!ended.isCompleted) ended.completeError(error, stack);
          }),
        );
        await ended.future;
      } finally {
        unsubscribe();
        try {
          await subscription?.cancel();
          await player.dispose();
        } finally {
          cache.unpin(key);
        }
      }
    } on TtsFailure catch (failure) {
      if (!cancel.isCancelled) {
        onError(ttsFailureText(failure));
      }
    } on Object catch (e, stack) {
      // 引擎的失败都是 TtsFailure；到这里是播放器打不开、缓存读写出错这类本机问题，
      // 不能说成「语音服务返回的音频无效」，原因要进日志。
      if (!cancel.isCancelled) {
        ErrorLogService.instance.log('TtsVoicePreview.play', e, stack);
        onError(t.audiobook_studio_failure_internal);
      }
    } finally {
      if (identical(_cancel, cancel)) {
        _cancel = null;
        _active.value = null;
      }
    }
  }

  Widget button({
    required Object id,
    required TtsServices services,
    required TtsVoicePreset Function() preset,
    String Function(TtsVoicePreset)? sample,
  }) => ValueListenableBuilder<Object?>(
    valueListenable: _active,
    builder: (BuildContext context, Object? active, Widget? child) =>
        FushiIconButton(
          key: ValueKey<String>('tts-preview-$id'),
          tooltip: active == id ? t.stop : t.audiobook_tts_voice_test,
          icon: active == id ? FushiIcons.stop : FushiIcons.volumeUp,
          padTouchTarget: true,
          onTap: () {
            if (_disposed) return;
            if (active == id) {
              stop();
              return;
            }
            final TtsVoicePreset voice = preset();
            unawaited(
              play(
                id: id,
                preset: voice,
                services: services,
                text:
                    (sample?.call(voice) ??
                            ttsSampleTextFor(ttsPresetLanguage(voice)))
                        .trim(),
                onError: (String message) => FushiToast.show(msg: message),
              ),
            );
          },
        ),
  );
}

/// 制作台可能还列出本地声音包，按调用方展示的实际候选预览。
typedef TtsPreviewSource = ({
  TtsServices services,
  List<TtsVoicePreset> presets,
});

Widget? Function(String id) ttsPresetPreviewBuilder(
  TtsVoicePreview preview,
  TtsPreviewSource source,
) {
  final Map<String, TtsVoicePreset> byId = <String, TtsVoicePreset>{
    for (final TtsVoicePreset p in source.presets) p.id: p,
  };
  return (String id) {
    final TtsVoicePreset? preset = byId[id];
    return preset == null
        ? null
        : preview.button(
            id: id,
            services: source.services,
            preset: () => preset,
          );
  };
}
