// BUG-5995 守卫：下载失败的展示点必须走 `describeDownloadFailure`，不手写 `'$error'`。
//
// 握手 / 连接 / 超时异常的文本不含请求地址；下载器层把来源挂在异常上，只有
// `describeDownloadFailure` 读得出。新写的「xxx 下载失败」提示点若自己拼异常文本，
// 用户与日志又会看不出是哪个主机失败。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 带异常文本的下载失败提示键（i18n 参数名 error / reason / message）。
final RegExp _rawErrorIntoDownloadMessage = RegExp(
  r'(asr_models_download_failed|manga_panel_model_download_failed|'
  r"audiobook_transcribe_gpu_failed)\(\s*(error|reason): '\$(error|e)'\s*,?\s*\)",
);

void main() {
  test('下载失败提示不直接拼原始异常文本', () {
    final List<String> offenders = <String>[];
    for (final Directory root in <Directory>[
      Directory('lib'),
      Directory('../packages/fushi_engine/lib'),
    ]) {
      for (final FileSystemEntity e in root.listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        if (e.path.endsWith('strings.g.dart')) continue;
        if (_rawErrorIntoDownloadMessage.hasMatch(e.readAsStringSync())) {
          offenders.add(e.path);
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '用 describeDownloadFailure(error)（fushi_engine/utils/net/'
          'download_failure.dart），见 BUG-5995',
    );
  });

  test('下载器与模型资产调度层确实用了 describeDownloadFailure', () {
    for (final String path in <String>[
      '../packages/fushi_engine/lib/utils/misc/resumable_downloader.dart',
      '../packages/fushi_engine/lib/model_assets/model_asset_manager.dart',
      'lib/src/media/audiobook/asr_models_settings_section.dart',
      'lib/src/media/manga/manga_panel_model_settings.dart',
    ]) {
      final String text = File(path).readAsStringSync();
      expect(
        text.contains('describeDownloadFailure') ||
            text.contains('tagDownloadFailure'),
        isTrue,
        reason: path,
      );
    }
  });
}
