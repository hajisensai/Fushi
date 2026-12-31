/// BUG-1121 守卫：漫画「导入」与「整卷 OCR」两道关卡的页图扩展名口径必须一致。
///
/// 历史：两表各自手写整表，OCR 侧比导入侧少 `.bmp` / `.gif`——导入能收的
/// bmp 漫画整卷 OCR 时 bmp 页被静默跳过、产物 manga.json 缺页无任何提示。
/// 现两表统一取漫画页图共享表 `kMangaPageImageExtensions`（media_extensions.dart，
/// = 图片扩展名基集 + `.avif` + 导入时转 PNG 的 `.tif` / `.tiff` / `.jxl`）。
library;

import 'package:test/test.dart';

import 'package:fushi_engine/media/book_archive/book_archive_import.dart';
import 'package:fushi_engine/media/manga/manga_importer.dart';
import 'package:fushi_engine/media/media_extensions.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';

void main() {
  group('漫画页图扩展名两道关卡口径一致（BUG-1121）', () {
    test('整卷 OCR 白名单与导入白名单完全一致', () {
      expect(
        kMangaOcrImageExtensions,
        equals(kMangaImageExtensions),
        reason:
            '导入能收的页图 OCR 必须能扫；两表漂移会让该格式页在整卷 OCR '
            '被静默跳过、产物缺页无提示（BUG-1121：bmp）',
      );
    });

    test('两道关卡都以漫画页图共享表为源，.bmp / .gif / .avif 不再缺席', () {
      expect(kMangaImageExtensions, equals(kMangaPageImageExtensions));
      expect(kMangaPageImageExtensions, containsAll(kImageExtensionsBase));
      expect(
        kMangaOcrImageExtensions,
        containsAll(<String>{'.bmp', '.gif', '.avif'}),
      );
    });

    test('能导入的页图要么直接能显示，要么导入时转码（反馈 KeGIyJaGBm）', () {
      const Set<String> displayable = <String>{
        ...kImageExtensionsBase,
        '.avif',
      };
      for (final String ext in kMangaImageExtensions) {
        expect(displayable, contains(mangaStoredPageExtension(ext)));
      }
      expect(mangaStoredPageExtension('.jxl'), '.png');
    });

    test('压缩包认页图用同一张表，不另抄一份', () {
      expect(kBookArchivePageImageExtensions, equals(kMangaImageExtensions));
    });

    test('TIFF 导入时转成 PNG 落盘，书目录里不出现 TIFF（反馈 Wn0wo9OTVe）', () {
      expect(
        kMangaPageImageExtensions,
        containsAll(kMangaImportTranscodedPageExtensions),
      );
      expect(mangaStoredPageExtension('.tif'), '.png');
      expect(mangaStoredPageExtension('.TIFF'), '.png');
      expect(mangaStoredPageExtension('.jpg'), '.jpg');
      for (final String ext in kMangaPageImageExtensions) {
        expect(
          kMangaImportTranscodedPageExtensions,
          isNot(contains(mangaStoredPageExtension(ext))),
          reason: '$ext 落盘后不能仍是要转码的格式',
        );
      }
    });
  });
}
