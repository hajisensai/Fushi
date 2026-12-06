import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle_system_font_fallback.dart';

const SubtitleFallbackFace _arial = SubtitleFallbackFace(
  family: 'Arial',
  win32Family: 'Arial',
  regularWeight: 400,
  boldWeight: 700,
);
const SubtitleFallbackFace _yu = SubtitleFallbackFace(
  family: 'Yu Gothic UI',
  win32Family: 'Yu Gothic UI Semibold',
  regularWeight: 600,
  boldWeight: 600,
);

void main() {
  test('channel payload parses; malformed payload is rejected', () {
    final SubtitleFallbackBatch? batch = SubtitleFallbackBatch.fromChannel(
      <Object?, Object?>{
        'faces': <Object?>[
          <Object?, Object?>{
            'family': 'Arial',
            'win32Family': 'Arial',
            'regularWeight': 400,
            'boldWeight': 700,
          },
        ],
        'faceIndexes': Int32List.fromList(<int>[0, -1]),
      },
    );
    expect(batch, isNotNull);
    expect(batch!.faces.single, _arial);
    expect(batch.faceIndexes, <int>[0, -1]);
    expect(SubtitleFallbackBatch.fromChannel(null), isNull);
    expect(
      SubtitleFallbackBatch.fromChannel(<Object?, Object?>{
        'faces': <Object?>[
          <Object?, Object?>{'family': 'Arial'},
        ],
        'faceIndexes': <int>[0],
      }),
      isNull,
    );
  });

  test('DirectWrite weights snap to FontWeight steps', () {
    const SubtitleFallbackFace odd = SubtitleFallbackFace(
      family: 'X',
      win32Family: 'X',
      regularWeight: 350,
      boldWeight: 950,
    );
    expect(odd.weightFor(FontWeight.normal), FontWeight.w400);
    expect(odd.weightFor(FontWeight.w600), FontWeight.w900);
  });

  test('inactive without a platform resolver', () {
    final SubtitleSystemFontFallback service = SubtitleSystemFontFallback();
    expect(service.isActive, isFalse);
    service.prefetchText('あ');
    expect(service.isResolved('あ'.runes.first), isFalse);
  });

  test(
    'batches unseen code points in first-seen order, once each, then bumps revision',
    () async {
      final List<List<int>> batches = <List<int>>[];
      final SubtitleSystemFontFallback service = SubtitleSystemFontFallback(
        resolver: (Int32List cps) async {
          batches.add(cps.toList());
          return SubtitleFallbackBatch(
            faces: const <SubtitleFallbackFace>[_arial, _yu],
            faceIndexes: <int>[for (final int cp in cps) cp < 0x80 ? 0 : 1],
          );
        },
      );
      int revisions = 0;
      service.revision.addListener(() => revisions++);

      service.prefetchText('かAか');
      service.request('A'.runes.first);
      service.prefetchText('Bか');
      await pumpEventQueue();

      expect(batches, <List<int>>[
        <int>[0x304B, 0x41, 0x42],
      ]);
      expect(revisions, 1);
      expect(service.faceFor(0x304B), _yu);
      expect(service.faceFor(0x41), _arial);

      // 已解析的不再问。
      service.prefetchText('かAB');
      await pumpEventQueue();
      expect(batches, hasLength(1));

      // 行盒基准：第一个落到非基底面的字；纯拉丁行用基底面；全未解析 null。
      expect(service.lineFaceFor('ABか'), _yu);
      expect(service.lineFaceFor('AB'), _arial);
      expect(service.lineFaceFor('漢'), isNull);
    },
  );

  test(
    'platform error marks the batch unresolvable instead of retrying',
    () async {
      int calls = 0;
      final SubtitleSystemFontFallback service = SubtitleSystemFontFallback(
        resolver: (Int32List cps) async {
          calls++;
          throw PlatformException(code: 'boom');
        },
      );
      service.prefetchText('あ');
      await pumpEventQueue();
      expect(service.isResolved('あ'.runes.first), isTrue);
      expect(service.faceFor('あ'.runes.first), isNull);
      service.request('あ'.runes.first);
      await pumpEventQueue();
      expect(calls, 1);
    },
  );
}
