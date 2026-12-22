/// 制作任务结束时的提示（小说整本 / 漫画整卷 / 漫画补回都走这里）：失败（含因某个声音
/// 一直失败而停下、旧成品照旧）或「完成但成品里有静音占位」时弹一条带书名、状态与
/// 最主要失败原因的提示；干净完成与取消不打扰。文案判据在
/// [ttsRenderJobOutcomeNotice]，这里只把它挂到全应用唯一的制作队列上
/// （[ttsRenderJobFinishedHook]），用户不在制作台 / 工作台时也看得见。
library;

import 'package:fushi_engine/tts/render/tts_render_queue.dart';

import 'package:fushi/src/media/audiobook/tts/irodori_voice_packs.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_text.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 根组件启动时调一次。[prefs] 取当前的偏好仓库（`preferencesRepositoryProvider`；弹
/// 提示那一刻才取，声音改过名也显示新名字）。
void registerTtsRenderJobNotices({
  required PreferencesRepository Function() prefs,
}) {
  ttsRenderJobFinishedHook = (AudioProductionHost host, TtsRenderJob job) =>
      _showTtsRenderJobNotice(host, job, prefs());
}

/// [job] 刚结束：要提示就弹一条（见库注释）。
void _showTtsRenderJobNotice(
  AudioProductionHost host,
  TtsRenderJob job,
  PreferencesRepository prefs,
) {
  final ({String message, bool error})? notice = ttsRenderJobOutcomeNotice(
    job,
    ttsVoiceLabeler(ttsProductionPresets(TtsServices.of(prefs), host)),
  );
  if (notice == null) return;
  FushiToast.show(
    msg: notice.message,
    toastLength: Toast.LENGTH_LONG,
    severity: notice.error ? ToastSeverity.error : ToastSeverity.warning,
  );
}
