import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_cache_recovery.dart';
import 'package:fushi_engine/ocr/manga_ocr_engine_id.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_cache_store.dart';
import 'package:fushi_engine/ocr/ocr_types.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temporary;
  late List<MangaOcrPageFile> pages;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('manga-cache-recovery-');
    final Directory images = Directory(p.join(temporary.path, 'images'));
    await images.create();
    for (int index = 0; index < 3; index++) {
      await File(
        p.join(images.path, 'page_$index.jpg'),
      ).writeAsBytes(<int>[index, 1, 2, 3], flush: true);
    }
    pages = enumerateMangaPages(temporary);
  });

  tearDown(() async {
    await temporary.delete(recursive: true);
  });

  test(
    'recovers partial local and Lens pages without replacing formal OCR',
    () async {
      final MangaOcrFilePageCache local = _localCache(temporary, pages);
      await local.fill(0, () async => _localResult(pageIndex: 0, text: '本地'));

      final MangaOcrImagePageCache lens = _lensCache(temporary);
      await lens.fill(1, () async => _page(pages[1].relativeUrl, 'Lens'));

      final MokuroPayload formal = MokuroPayload(
        images: <MokuroImage>[
          _page(pages[0].relativeUrl, ''),
          _page(pages[1].relativeUrl, ''),
          _page(pages[2].relativeUrl, '正式'),
        ],
      );
      final MangaOcrCacheRecovery recovery = await recoverCachedMangaOcr(
        managedDirectory: temporary.path,
        mangaJsonPath: _mangaJson(temporary),
        basePayload: formal,
        localEngineSignature: kLocalMangaOcrEngineSignature,
      );

      expect(recovery.recoveredPageIndices, <int>[0, 1]);
      expect(recovery.payload.images[0].blocks.single.lines, <String>['本地']);
      expect(recovery.payload.images[1].blocks.single.lines, <String>['Lens']);
      expect(recovery.payload.images[2].blocks.single.lines, <String>['正式']);
    },
  );

  test(
    'uses newest valid engine cache and ignores stale fingerprints',
    () async {
      final MangaOcrImagePageCache lens = _lensCache(temporary);
      await lens.fill(0, () async => _page(pages[0].relativeUrl, '旧 Lens'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final MangaOcrFilePageCache local = _localCache(temporary, pages);
      await local.fill(0, () async => _localResult(pageIndex: 0, text: '新本地'));
      await local.fill(1, () async => _localResult(pageIndex: 1, text: '即将失效'));
      await pages[1].file.writeAsBytes(<int>[9, 9, 9], flush: true);

      final MangaOcrCacheRecovery recovery = await recoverCachedMangaOcr(
        managedDirectory: temporary.path,
        mangaJsonPath: _mangaJson(temporary),
        basePayload: MokuroPayload(
          images: <MokuroImage>[
            for (final MangaOcrPageFile page in pages)
              _page(page.relativeUrl, ''),
          ],
        ),
        localEngineSignature: kLocalMangaOcrEngineSignature,
      );

      expect(recovery.recoveredPageIndices, <int>[0]);
      expect(recovery.payload.images[0].blocks.single.lines, <String>['新本地']);
      expect(recovery.payload.images[1].blocks, isEmpty);
    },
  );

  // 本地服务报不出签名时，本地逐页缓存不参与恢复：不再按默认模型猜一个签名
  // （猜出的签名漏了读法开关 / 自定义模型，会把别的模型的结果冒充当前模型的）。
  // 按语言定签名的引擎照常恢复。
  test(
    'without a local engine signature only language caches recover',
    () async {
      final MangaOcrFilePageCache local = _localCache(temporary, pages);
      await local.fill(0, () async => _localResult(pageIndex: 0, text: '本地'));
      final MangaOcrImagePageCache lens = _lensCache(temporary);
      await lens.fill(1, () async => _page(pages[1].relativeUrl, 'Lens'));

      final MangaOcrCacheRecovery recovery = await recoverCachedMangaOcr(
        managedDirectory: temporary.path,
        mangaJsonPath: _mangaJson(temporary),
        basePayload: MokuroPayload(
          images: <MokuroImage>[
            for (final MangaOcrPageFile page in pages)
              _page(page.relativeUrl, ''),
          ],
        ),
      );

      expect(recovery.recoveredPageIndices, <int>[1]);
      expect(recovery.payload.images[0].blocks, isEmpty);
      expect(recovery.payload.images[1].blocks.single.lines, <String>['Lens']);
    },
  );

  // BUG-1173：本地缓存目录名带模型内容指纹。换模型后签名变，旧模型产出的页缓存
  // 不得再被恢复回来冒充当前模型的结果。
  test(
    'local cache from a different model signature is not recovered',
    () async {
      const String oldSignature = '$kLocalMangaOcrEngineSignature-aaaaaaaaaaaa';
      final MangaOcrFilePageCache stale = _localCache(
        temporary,
        pages,
        signature: oldSignature,
      );
      await stale.fill(0, () async => _localResult(pageIndex: 0, text: '旧模型'));

      final MangaOcrCacheRecovery recovery = await recoverCachedMangaOcr(
        managedDirectory: temporary.path,
        mangaJsonPath: _mangaJson(temporary),
        basePayload: MokuroPayload(
          images: <MokuroImage>[
            for (final MangaOcrPageFile page in pages)
              _page(page.relativeUrl, ''),
          ],
        ),
        localEngineSignature: '$kLocalMangaOcrEngineSignature-bbbbbbbbbbbb',
      );

      expect(recovery.recoveredPageIndices, isEmpty);
      expect(recovery.payload.images[0].blocks, isEmpty);

      // 同签名时同一份缓存必须能恢复（证明上面为空不是因为缓存没写成功）。
      final MangaOcrCacheRecovery sameModel = await recoverCachedMangaOcr(
        managedDirectory: temporary.path,
        mangaJsonPath: _mangaJson(temporary),
        basePayload: MokuroPayload(
          images: <MokuroImage>[
            for (final MangaOcrPageFile page in pages)
              _page(page.relativeUrl, ''),
          ],
        ),
        localEngineSignature: oldSignature,
      );
      expect(sameModel.recoveredPageIndices, <int>[0]);
      expect(sameModel.payload.images[0].blocks.single.lines, <String>['旧模型']);
    },
  );

  // BUG-4827：系统 OCR 与 Lens 同格式同根写逐页缓存，被杀进程 / 取消后重开书
  // 只能靠这份缓存读回已识别的页。
  test('recovers pages cached by a system OCR run', () async {
    final MangaOcrImagePageCache system = _pageJsonCache(
      temporary,
      MangaOcrEngineId.systemOcr.languageSignature('ja'),
    );
    await system.fill(1, () async => _page(pages[1].relativeUrl, 'システム'));

    final MangaOcrCacheRecovery recovery = await recoverCachedMangaOcr(
      managedDirectory: temporary.path,
      mangaJsonPath: _mangaJson(temporary),
      basePayload: MokuroPayload(
        images: <MokuroImage>[
          for (final MangaOcrPageFile page in pages)
            _page(page.relativeUrl, ''),
        ],
      ),
      localEngineSignature: kLocalMangaOcrEngineSignature,
    );

    expect(recovery.recoveredPageIndices, <int>[1]);
    expect(recovery.payload.images[1].blocks.single.lines, <String>['システム']);
  });

  // 前缀带版本：v1 是 BUG-2767 换签名作废的旧结果，不得被恢复回来。
  test('retired system OCR v1 cache is not recovered', () async {
    for (final String retired in <String>[
      'system_ocr_ja',
      'system_ocr_v1_ja',
    ]) {
      await _pageJsonCache(
        temporary,
        retired,
      ).fill(0, () async => _page(pages[0].relativeUrl, '旧版'));
    }

    final MangaOcrCacheRecovery recovery = await recoverCachedMangaOcr(
      managedDirectory: temporary.path,
      mangaJsonPath: _mangaJson(temporary),
      basePayload: MokuroPayload(
        images: <MokuroImage>[
          for (final MangaOcrPageFile page in pages)
            _page(page.relativeUrl, ''),
        ],
      ),
      localEngineSignature: kLocalMangaOcrEngineSignature,
    );

    expect(recovery.recoveredPageIndices, isEmpty);
  });

  test('cache directories are claimed from the engine registry', () {
    // 重开书恢复按引擎登记源认领目录，不再手维护前缀表（BUG-4827）：每个按语言定
    // 签名的逐页引擎都被认领，本地模型只认当前签名（由调用方精确比对）。
    for (final MangaOcrEngineId engine in MangaOcrEngineId.values) {
      if (engine.signatureScope != MangaOcrSignatureScope.language) continue;
      expect(
        MangaOcrEngineId.ownerOfLanguageCacheDirectory(
          engine.languageSignature('zh'),
        ),
        engine,
      );
    }
    expect(
      MangaOcrEngineId.ownerOfLanguageCacheDirectory(
        kLocalMangaOcrEngineSignature,
      ),
      isNull,
      reason: '本地模型是另一种缓存格式、只认当前已安装模型的签名',
    );
    expect(
      MangaOcrEngineId.ownerOfLanguageCacheDirectory('system_ocr_v1_ja'),
      isNull,
      reason: '换签名作废的旧版本目录不被认领',
    );
  });

  test('recovers pages cached by a non-Japanese Lens run', () async {
    final MangaOcrImagePageCache lens = _lensCache(temporary, language: 'en');
    await lens.fill(0, () async => _page(pages[0].relativeUrl, 'Hello world'));

    final MokuroPayload formal = MokuroPayload(
      images: <MokuroImage>[
        _page(pages[0].relativeUrl, ''),
        _page(pages[1].relativeUrl, ''),
        _page(pages[2].relativeUrl, '正式'),
      ],
    );
    final MangaOcrCacheRecovery recovery = await recoverCachedMangaOcr(
      managedDirectory: temporary.path,
      mangaJsonPath: _mangaJson(temporary),
      basePayload: formal,
      localEngineSignature: kLocalMangaOcrEngineSignature,
    );

    expect(recovery.recoveredPageIndices, <int>[0]);
    expect(
      recovery.payload.images.first.blocks.single.lines.single,
      'Hello world',
    );
  });
  // 拍板 design-nmv-ocr-cache-rule（方案 b）：先用系统 OCR 跑过一部分、后来换
  // Lens 整卷跑完并把某页判无字，重开书时这页不得被过期的系统 OCR 结果填回来。
  group(
    'formal volume result gates which page caches may refill empty pages',
    () {
      final DateTime formalAt = DateTime.utc(2026, 11, 20, 12);

      Future<void> touch(String signature, int pageIndex, DateTime at) => File(
        p.join(
          temporary.path,
          kMangaOcrOutDirName,
          kMangaOcrPagesCacheDirName,
          signature,
          '${pageIndex.toString().padLeft(6, '0')}.json',
        ),
      ).setLastModified(at);

      MokuroPayload formalPayload(
        String engine,
        String signature, {
        DateTime? at,
      }) => MokuroPayload(
        images: <MokuroImage>[
          for (final MangaOcrPageFile page in pages)
            _page(page.relativeUrl, ''),
        ],
        ocr: MangaOcrMetadata(
          engine: engine,
          engineSignature: signature,
          schemaVersion: 1,
          completedAt: at,
        ),
      );

      test('older cache from another engine is not recovered', () async {
        final String system = MangaOcrEngineId.systemOcr.languageSignature(
          'ja',
        );
        await _pageJsonCache(
          temporary,
          system,
        ).fill(0, () async => _page(pages[0].relativeUrl, '過期システム'));
        await touch(system, 0, formalAt.subtract(const Duration(hours: 1)));

        final MangaOcrCacheRecovery recovery = await recoverCachedMangaOcr(
          managedDirectory: temporary.path,
          mangaJsonPath: _mangaJson(temporary),
          basePayload: formalPayload(
            'google_lens',
            MangaOcrEngineId.googleLens.languageSignature('ja'),
            at: formalAt,
          ),
          localEngineSignature: kLocalMangaOcrEngineSignature,
        );

        expect(recovery.recoveredPageIndices, isEmpty);
        expect(recovery.payload.images[0].blocks, isEmpty);
      });

      test(
        'same-engine cache is recovered even if older than the volume',
        () async {
          final String lens = MangaOcrEngineId.googleLens.languageSignature(
            'ja',
          );
          await _pageJsonCache(
            temporary,
            lens,
          ).fill(0, () async => _page(pages[0].relativeUrl, '同引擎'));
          await touch(lens, 0, formalAt.subtract(const Duration(hours: 1)));

          final MangaOcrCacheRecovery recovery = await recoverCachedMangaOcr(
            managedDirectory: temporary.path,
            mangaJsonPath: _mangaJson(temporary),
            basePayload: formalPayload('google_lens', lens, at: formalAt),
            localEngineSignature: kLocalMangaOcrEngineSignature,
          );

          expect(recovery.recoveredPageIndices, <int>[0]);
          expect(recovery.payload.images[0].blocks.single.lines, <String>[
            '同引擎',
          ]);
        },
      );

      test('another engine run after the volume is recovered', () async {
        final String system = MangaOcrEngineId.systemOcr.languageSignature(
          'ja',
        );
        await _pageJsonCache(
          temporary,
          system,
        ).fill(1, () async => _page(pages[1].relativeUrl, '後発システム'));
        await touch(system, 1, formalAt.add(const Duration(hours: 1)));
        // 本地模型缓存也走同一判据：比整卷早的不收。
        final MangaOcrFilePageCache local = _localCache(temporary, pages);
        await local.fill(
          2,
          () async => _localResult(pageIndex: 2, text: '旧本地'),
        );
        await File(
          p.join(
            local.directory.path,
            ocrPageCacheFileName(pages[2].relativeUrl),
          ),
        ).setLastModified(formalAt.subtract(const Duration(hours: 1)));

        final MangaOcrCacheRecovery recovery = await recoverCachedMangaOcr(
          managedDirectory: temporary.path,
          mangaJsonPath: _mangaJson(temporary),
          basePayload: formalPayload(
            'google_lens',
            MangaOcrEngineId.googleLens.languageSignature('ja'),
            at: formalAt,
          ),
          localEngineSignature: kLocalMangaOcrEngineSignature,
        );

        expect(recovery.recoveredPageIndices, <int>[1]);
        expect(recovery.payload.images[1].blocks.single.lines, <String>[
          '後発システム',
        ]);
        expect(recovery.payload.images[2].blocks, isEmpty);
      });

      test(
        'legacy volume without completedAt falls back to manga.json mtime',
        () async {
          final String system = MangaOcrEngineId.systemOcr.languageSignature(
            'ja',
          );
          final MangaOcrImagePageCache cache = _pageJsonCache(
            temporary,
            system,
          );
          await cache.fill(0, () async => _page(pages[0].relativeUrl, '過期'));
          await cache.fill(1, () async => _page(pages[1].relativeUrl, '後発'));
          await touch(system, 0, formalAt.subtract(const Duration(hours: 1)));
          await touch(system, 1, formalAt.add(const Duration(hours: 1)));
          final File mangaJson = File(_mangaJson(temporary));
          await mangaJson.writeAsString('{}', flush: true);
          await mangaJson.setLastModified(formalAt);

          final MangaOcrCacheRecovery recovery = await recoverCachedMangaOcr(
            managedDirectory: temporary.path,
            mangaJsonPath: mangaJson.path,
            basePayload: formalPayload(
              'google_lens',
              MangaOcrEngineId.googleLens.languageSignature('ja'),
            ),
            localEngineSignature: kLocalMangaOcrEngineSignature,
          );

          expect(recovery.recoveredPageIndices, <int>[1]);
          expect(recovery.payload.images[0].blocks, isEmpty);
        },
      );

      test('completedAt survives the manga.json round trip', () {
        final MokuroPayload parsed = parseMangaJson(
          jsonEncode(
            mangaPayloadToJson(
              formalPayload('system_ocr', 'system_ocr_v2_ja', at: formalAt),
            ),
          ),
        );
        expect(parsed.ocr?.completedAt, formalAt);
        expect(
          parseMangaJson(
            jsonEncode(
              mangaPayloadToJson(
                formalPayload('system_ocr', 'system_ocr_v2_ja'),
              ),
            ),
          ).ocr?.completedAt,
          isNull,
        );
      });
    },
  );
}

String _mangaJson(Directory root) => p.join(root.path, 'manga.json');

MangaOcrFilePageCache _localCache(
  Directory root,
  List<MangaOcrPageFile> pages, {
  String signature = kLocalMangaOcrEngineSignature,
}) => MangaOcrFilePageCache(
  cacheDir: Directory(
    p.join(
      root.path,
      kMangaOcrOutDirName,
      kMangaOcrPagesCacheDirName,
      signature,
    ),
  ),
  pages: pages,
);

MangaOcrImagePageCache _lensCache(Directory root, {String language = 'ja'}) =>
    _pageJsonCache(
      root,
      MangaOcrEngineId.googleLens.languageSignature(language),
    );

MangaOcrImagePageCache _pageJsonCache(Directory root, String signature) =>
    MangaOcrImagePageCache(
      directory: Directory(
        p.join(
          root.path,
          kMangaOcrOutDirName,
          kMangaOcrPagesCacheDirName,
          signature,
        ),
      ),
      pages: enumerateMangaPages(root),
    );

OcrPageResult _localResult({required int pageIndex, required String text}) =>
    OcrPageResult(
      pageIndex: pageIndex,
      imageWidth: 100,
      imageHeight: 200,
      blocks: <OcrBlock>[
        OcrBlock(
          box: const OcrRect(left: 10, top: 20, right: 40, bottom: 60),
          vertical: false,
          lines: <String>[text],
          score: 0.9,
          insideBubble: false,
        ),
      ],
    );

MokuroImage _page(String url, String text) => MokuroImage(
  url: url,
  size: const MokuroSize(100, 200),
  blocks: text.isEmpty
      ? const <MokuroBlock>[]
      : <MokuroBlock>[
          MokuroBlock(
            rectangle: const MokuroRect.fromLTWH(10, 20, 30, 40),
            isVertical: false,
            fontSize: 12,
            zIndex: 0,
            lines: <String>[text],
          ),
        ],
);
