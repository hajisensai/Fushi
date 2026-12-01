import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';

void main() {
  test('manga reader sidecar parser tolerates malformed fields', () {
    final parsed = parseMangaReaderSidecar(<String, Object?>{
      'overrides': <String, Object?>{'mode': 'pagedVertical', 'gap': null},
      'updatedAt': '42',
      'deleted': false,
    });
    // 覆写表规范化成 JSON 对象文本（空值键剔除），不以原始 Map 带出形状边界。
    expect(jsonDecode(parsed.overridesJson), <String, Object?>{
      'mode': 'pagedVertical',
    });
    expect(parsed.updatedAt, 42);
    expect(parsed.deleted, isFalse);
    expect(parseMangaReaderSidecar(null).updatedAt, -1);
    expect(parseMangaReaderSidecar(null).overridesJson, '{}');
  });

  test('RemoteBookInfo wire round-trips sparse override and tombstone', () {
    const RemoteBookInfo source = RemoteBookInfo(
      title: 'Manga',
      hasContent: false,
      format: 'manga',
      mangaReaderOverridesJson: '{"mode":"longStripGaps"}',
      mangaReaderOverrideUpdatedAt: 99,
      mangaReaderOverrideDeleted: true,
    );
    final RemoteBookInfo copy = RemoteBookInfo.fromJson(source.toJson());
    expect(copy.mangaReaderOverridesJson, '{"mode":"longStripGaps"}');
    expect(source.toJson()['mangaReaderOverrides'], <String, Object?>{
      'mode': 'longStripGaps',
    });
    expect(copy.mangaReaderOverrideUpdatedAt, 99);
    expect(copy.mangaReaderOverrideDeleted, isTrue);
  });
}
