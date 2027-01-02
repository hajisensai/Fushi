import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';

void main() {
  test('English furigana labels describe the actual display modes', () {
    final strings = AppLocale.en.translations;
    expect(strings.reader_furigana_mode, 'Furigana display');
    expect(strings.reader_furigana_off, 'Show');
    expect(strings.reader_furigana_toggle, 'On tap');
    expect(strings.reader_furigana_hidden, 'Hidden');
    expect(strings.reader_furigana_dimmed, 'Dimmed');
  });

  group('Chinese reader settings labels', () {
    test('uses compact labels for furigana modes', () {
      final strings = AppLocale.zhCn.translations;

      expect(strings.reader_furigana_off, '显示');
      expect(strings.reader_furigana_toggle, '点击显示');
      expect(strings.reader_furigana_hidden, '隐藏');
      expect(strings.reader_furigana_dimmed, '淡显');
      expect(strings.reader_furigana_mode_hint, '');
    });

    test('makes arrow reverse keyboard-specific', () {
      final strings = AppLocale.zhCn.translations;

      expect(strings.reverse_arrow_page_turn, '反转键盘左右键翻页方向');
    });
  });

  group('Chinese video clip export labels', () {
    test('uses clip export wording consistently', () {
      final strings = AppLocale.zhCn.translations;
      final String formerPixelCaptureTerm = String.fromCharCodes(<int>[
        0x5f55,
        0x5c4f,
      ]);

      expect(strings.video_clip_export, '片段导出');
      expect(strings.video_clip_export_start, '开始片段导出');
      expect(strings.video_clip_export_stop, '停止并导出片段');
      expect(strings.video_clip_exporting, '正在导出片段…');
      expect(
        strings.video_clip_export_remote_download_required,
        contains('下载到本机'),
      );
      expect(
        strings.video_clip_export,
        isNot(contains(formerPixelCaptureTerm)),
      );
      expect(
        strings.video_clip_export_start,
        isNot(contains(formerPixelCaptureTerm)),
      );
      expect(
        strings.video_clip_export_stop,
        isNot(contains(formerPixelCaptureTerm)),
      );
    });
  });

  group('video scrape cleanup labels', () {
    // BUG-4640：slang.yaml 关了 flat_map，`strings['key']` 已不存在，只断言生成的 getter。
    test('direct getters are available in every locale', () {
      for (final AppLocale locale in AppLocale.values) {
        final strings = locale.translations;
        expect(
          strings.video_source_scrape_clear_all,
          isNotEmpty,
          reason: '${locale.name} direct getter',
        );
        expect(
          strings.video_source_scrape_clear_all_in_progress,
          isNotEmpty,
          reason: '${locale.name} in-progress getter',
        );
      }
      expect(
        AppLocale.zhCn.translations.video_source_scrape_clear_all,
        '清理全部刮削记录',
      );
    });
  });
}
