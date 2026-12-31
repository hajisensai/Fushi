import 'package:fushi_cli/fushi_cli.dart' show kOcrEngineKeys;
import 'package:fushi_engine/ocr/manga_ocr_engine_id.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart';
import 'package:test/test.dart';

/// 引擎身份的单一登记源（[MangaOcrEngineId]）：wire 名是冻结持久化名（偏好值、
/// manga.json 署名、CLI 值域），逐页缓存目录名口径也只在这里定义。
void main() {
  test('wire 名冻结：与历史字面量逐字相同', () {
    expect(
      <String, String>{
        for (final MangaOcrEngineId id in MangaOcrEngineId.values)
          id.name: id.wireName,
      },
      <String, String>{
        'localOnnx': 'local_onnx',
        'systemOcr': 'system_ocr',
        'googleLens': 'google_lens',
        'externalMokuro': 'external_mokuro',
        'pairedHost': 'paired_host',
      },
    );
  });

  test('CLI `ocr start --engine` 的值域与登记源逐项对齐', () {
    expect(kOcrEngineKeys, <String>[
      for (final MangaOcrEngineId id in MangaOcrEngineId.values) id.wireName,
    ]);
  });

  test('wire 名往返解析；不认识的值（含 auto）为 null', () {
    for (final MangaOcrEngineId id in MangaOcrEngineId.values) {
      expect(MangaOcrEngineId.fromWireName(id.wireName), id);
    }
    expect(MangaOcrEngineId.fromWireName('auto'), isNull);
    expect(MangaOcrEngineId.fromWireName('nope'), isNull);
  });

  test('逐页缓存目录名冻结：按语言定签名的前缀与本地签名基线', () {
    expect(
      MangaOcrEngineId.googleLens.languageSignature('ja'),
      'google-lens-v2-niratan-ja',
    );
    expect(
      MangaOcrEngineId.systemOcr.languageSignature('ja'),
      'system_ocr_v2_ja',
    );
    // All BCP-47 variants / casing map to the exact same canonical cache signature.
    for (final String variant in const <String>[
      'hi',
      'hi-IN',
      'hi-in',
      'HI_Deva',
    ]) {
      expect(
        MangaOcrEngineId.systemOcr.languageSignature(variant),
        'system_ocr_v2_hi',
        reason: 'systemOcr variant=$variant',
      );
      expect(
        MangaOcrEngineId.googleLens.languageSignature(variant),
        'google-lens-v2-niratan-hi',
        reason: 'googleLens variant=$variant',
      );
    }
    expect(
      MangaOcrEngineId.googleLens.languageSignature('zh-Hans'),
      'google-lens-v2-niratan-zh',
    );
    expect(
      MangaOcrEngineId.systemOcr.languageSignature('zh-Hant-TW'),
      'system_ocr_v2_zh',
    );
    expect(
      MangaOcrEngineId.systemOcr.languageSignature('ja-JP'),
      'system_ocr_v2_ja',
    );
    expect(
      MangaOcrEngineId.systemOcr.languageSignature('und'),
      'system_ocr_v2_ja',
    );
    expect(
      kLocalMangaOcrEngineSignature,
      startsWith(MangaOcrEngineId.localOnnx.signaturePrefix!),
    );
  });

  test('每个内置本地模型（含上一代）的缓存签名都落在本地 ONNX 的签名前缀下', () {
    final String prefix = MangaOcrEngineId.localOnnx.signaturePrefix!;
    for (final MangaOcrLocalModel model in MangaOcrLocalModel.values) {
      for (final MangaOcrModelGeneration? generation
          in <MangaOcrModelGeneration?>[
            model.generation,
            model.supersededGeneration,
          ]) {
        if (generation == null) continue;
        expect(
          generation.cacheSignature,
          startsWith(prefix),
          reason: '${model.name}: ${generation.cacheSignature}',
        );
      }
    }
  });

  test('走逐页流水线的引擎都登记了缓存格式与签名口径，前缀互不包含', () {
    final List<MangaOcrEngineId> perPage = <MangaOcrEngineId>[
      for (final MangaOcrEngineId id in MangaOcrEngineId.values)
        if (id.runsPerPage) id,
    ];
    expect(perPage, <MangaOcrEngineId>[
      MangaOcrEngineId.localOnnx,
      MangaOcrEngineId.systemOcr,
      MangaOcrEngineId.googleLens,
    ]);
    for (final MangaOcrEngineId a in perPage) {
      expect(a.signatureScope, isNotNull);
      for (final MangaOcrEngineId b in perPage) {
        if (a == b) continue;
        expect(
          a.signaturePrefix!.startsWith(b.signaturePrefix!),
          isFalse,
          reason: '${a.wireName} 的缓存目录会被 ${b.wireName} 认领',
        );
      }
    }
  });
}
