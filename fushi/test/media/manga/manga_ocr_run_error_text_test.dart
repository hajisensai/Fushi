import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/external_mokuro_runner.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_run_error_text.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart';
import 'package:fushi/src/sync/interconnect_manga_ocr_client.dart';
import 'package:fushi/src/utils/components/content_language_picker.dart'
    show contentLanguageLabelOf;

/// 整卷 OCR 失败文案只有一份映射：向导与阅读器的后台任务都按 code 出本地化句子，
/// 不把 `MangaOcrRemoteException(no_host)` 这种 toString 给用户看。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('远程失败按 code 映射成本地化句子', () {
    expect(
      mangaOcrRunErrorMessage(const MangaOcrRemoteException('no_host')),
      t.manga_remote_ocr_no_host,
    );
    expect(
      mangaOcrRunErrorMessage(const MangaOcrRemoteException('auth')),
      t.manga_remote_ocr_no_host,
    );
    expect(
      mangaOcrRunErrorMessage(
        const MangaOcrRemoteException('models_not_ready'),
      ),
      t.manga_remote_ocr_not_ready,
    );
    expect(
      mangaOcrRunErrorMessage(const MangaOcrRemoteException('http')),
      t.manga_remote_ocr_failed,
    );
    expect(
      mangaOcrRunErrorMessage(const MangaOcrRemoteException('http', 'boom')),
      'boom',
    );
  });

  test('外部 mokuro 失败按 code 映射', () {
    expect(
      mangaOcrRunErrorMessage(
        const MokuroRunnerException(MokuroRunnerErrorCode.notFound),
      ),
      t.manga_ocr_mokuro_not_found,
    );
  });

  test('系统 OCR 缺语言包（Windows LANGUAGE_UNAVAILABLE）给 Windows 安装引导', () {
    LocaleSettings.setLocale(AppLocale.en);
    final String hiMsg = mangaOcrRunErrorMessage(
      const SystemOcrUnavailableException(kSystemOcrLanguageUnavailableReason),
      language: 'hi',
    );
    expect(hiMsg, contains('Windows'));
    expect(hiMsg, contains('Settings › Time & language › Language & region'));
    expect(hiMsg, contains(contentLanguageLabelOf('hi')));

    final String fallbackMsg = mangaOcrRunErrorMessage(
      const SystemOcrUnavailableException(kSystemOcrLanguageUnavailableReason),
    );
    expect(fallbackMsg, contains('Windows'));
    expect(fallbackMsg, contains(contentLanguageLabelOf('ja')));
  });

  test('系统 OCR 不支持该语言（Apple LANGUAGE_UNSUPPORTED）不提及 Windows', () {
    LocaleSettings.setLocale(AppLocale.en);
    final String hiMsg = mangaOcrRunErrorMessage(
      const SystemOcrUnavailableException(kSystemOcrLanguageUnsupportedReason),
      language: 'hi',
    );
    expect(hiMsg, isNot(contains('Windows')));
    expect(hiMsg, contains('OS version'));
    expect(hiMsg, contains('Switch OCR engine'));
    expect(hiMsg, contains(contentLanguageLabelOf('hi')));

    final String fallbackMsg = mangaOcrRunErrorMessage(
      const SystemOcrUnavailableException(kSystemOcrLanguageUnsupportedReason),
    );
    expect(fallbackMsg, isNot(contains('Windows')));
    expect(fallbackMsg, contains(contentLanguageLabelOf('ja')));
  });

  test('系统 OCR 模型未就绪映射为本地化提示（不泄漏原始异常）', () {
    expect(
      mangaOcrRunErrorMessage(
        const SystemOcrUnavailableException(kSystemOcrModelUnavailableReason),
        language: 'hi',
      ),
      t.floating_ball_ocr_model_missing,
    );
  });

  test('其余异常原样 toString（排查线索不抹掉）', () {
    expect(mangaOcrRunErrorMessage(StateError('x')), 'Bad state: x');
  });
}
