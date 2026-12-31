/// 整卷 OCR 任务失败 → 用户可读文案的唯一映射。
///
/// 向导、阅读器里的后台整卷任务都用它：外部 mokuro 与已配对主机的失败带机器可读
/// code（[MokuroRunnerException.code] / [MangaOcrRemoteException.code]），按 code
/// 映射成本地化句子；其余异常原样 `toString`（那串本身就是排查线索）。不靠异常的
/// `toString` 给用户看 code——`MangaOcrRemoteException(no_host)` 不是句子。
///
/// 只返回「原因」部分；调用方自己决定要不要加 `manga_ocr_wizard_failed` 前缀。
/// 纯文案映射，与设计系统无关。
library;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/external_mokuro_runner.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart'
    show
        SystemOcrUnavailableException,
        kSystemOcrLanguageUnavailableReason,
        kSystemOcrLanguageUnsupportedReason,
        kSystemOcrModelUnavailableReason;
import 'package:fushi/src/ocr/system_ocr_error_text.dart'
    show
        systemOcrLanguageUnavailableMessage,
        systemOcrLanguageUnsupportedMessage;
import 'package:fushi/src/sync/interconnect_manga_ocr_client.dart';

/// [error] → 本地化的失败原因。[language] 仅用于系统 OCR 缺语言包或当前系统不支持该语言时指出语言名。
String mangaOcrRunErrorMessage(
  Object error, {
  String? language,
}) => switch (error) {
  MokuroRunnerException() => _mokuroErrorMessage(error),
  MangaOcrRemoteException() => _remoteErrorMessage(error),
  SystemOcrUnavailableException(reason: kSystemOcrLanguageUnavailableReason) =>
    systemOcrLanguageUnavailableMessage(language),
  SystemOcrUnavailableException(reason: kSystemOcrLanguageUnsupportedReason) =>
    systemOcrLanguageUnsupportedMessage(language),
  SystemOcrUnavailableException(reason: kSystemOcrModelUnavailableReason) =>
    t.floating_ball_ocr_model_missing,
  _ => '$error',
};

String _mokuroErrorMessage(MokuroRunnerException e) => switch (e.code) {
  MokuroRunnerErrorCode.notFound => t.manga_ocr_mokuro_not_found,
  MokuroRunnerErrorCode.timeout => t.manga_ocr_mokuro_timeout,
  MokuroRunnerErrorCode.launchFailed => t.manga_ocr_mokuro_launch_failed,
  MokuroRunnerErrorCode.nonZeroExit => t.manga_ocr_mokuro_exit_code(
    code: e.exitCode ?? '?',
  ),
  MokuroRunnerErrorCode.noOutput => t.manga_ocr_mokuro_no_output,
};

String _remoteErrorMessage(MangaOcrRemoteException e) {
  switch (e.code) {
    case 'models_not_ready':
      return t.manga_remote_ocr_not_ready;
    case 'not_supported':
      return t.manga_remote_ocr_unsupported;
    case 'no_host':
    case 'auth':
      return t.manga_remote_ocr_no_host;
    case 'cancelled':
      return t.manga_remote_ocr_cancelled;
    case 'no_pages':
      return t.manga_ocr_wizard_no_images;
    default:
      final String? detail = e.detail;
      return detail == null || detail.isEmpty
          ? t.manga_remote_ocr_failed
          : detail;
  }
}
