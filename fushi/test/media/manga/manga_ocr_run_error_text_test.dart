import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/external_mokuro_runner.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_run_error_text.dart';
import 'package:fushi/src/sync/interconnect_manga_ocr_client.dart';

/// 整卷 OCR 失败文案只有一份映射：向导与阅读器的后台任务都按 code 出本地化句子，
/// 不把 `MangaOcrRemoteException(no_host)` 这种 toString 给用户看。
void main() {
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

  test('其余异常原样 toString（排查线索不抹掉）', () {
    expect(mangaOcrRunErrorMessage(StateError('x')), 'Bad state: x');
  });
}
