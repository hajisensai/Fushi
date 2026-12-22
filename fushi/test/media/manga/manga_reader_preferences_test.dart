import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';

void main() {
  test('Mangatan controls round-trip and clamp untrusted persisted values', () {
    final MangaReaderPreferences value =
        MangaReaderPreferences.fromJson(<String, Object?>{
          'automaticBackground': true,
          'webtoonDoubleTapZoom': false,
          'showPageGaps': false,
          'autoScroll': true,
          'autoScrollSpeed': 999,
          'readerHideThreshold': -5,
          'einkMode': true,
          'lookupOnHover': true,
          'showOcrBoxes': true,
          'brightness': -500,
          'contrast': 900,
          'saturation': double.nan,
          'customColorFilter': true,
          'colorFilterColor': '#a0F15b',
          'colorFilterOpacity': 200,
          'ocrTrigger': 'manual',
          'parallelOcrTasks': 9,
        });
    expect(value.autoScrollSpeed, 200);
    expect(value.readerHideThreshold, 0);
    expect(value.brightness, -100);
    expect(value.contrast, 200);
    expect(value.saturation, 100);
    expect(value.colorFilterOpacity, 100);
    // 页级并发已随「边看边识别」移除：旧覆盖里残留的键只是死数据，读入即丢。
    expect(value.toJson().containsKey('parallelOcrTasks'), isFalse);
    expect(
      MangaReaderPreferences.fromJson(value.toJson()).toJson(),
      value.toJson(),
    );
    final MangaReaderPreferences resolved = value
        .copyWithJson(<String, Object?>{
          'colorFilterColor': '#fff;display:none',
          'ocrTrigger': 'eager',
          'autoScrollSpeed': double.infinity,
        });
    expect(resolved.colorFilterColor, '#a0F15b');
    expect(resolved.ocrTrigger, 'manual');
    expect(resolved.autoScrollSpeed, 200);
  });
  test('ocrTrigger=off：作品覆盖能停用文字识别，不影响全局默认（YFy_VDxXbL）', () {
    const MangaReaderPreferences global = MangaReaderPreferences();
    expect(global.ocrTrigger, 'automatic');
    expect(
      MangaReaderPreferences.resolve(global, <String, Object?>{
        'ocrTrigger': 'off',
      }).ocrTrigger,
      'off',
    );
    expect(
      MangaReaderPreferences.resolve(global, null).ocrTrigger,
      'automatic',
    );
  });

  test('spreadOffset：全局值是默认，本书覆盖（快捷设置「错开一页」）压过它', () {
    const MangaReaderPreferences global = MangaReaderPreferences();
    expect(global.spreadOffset, 1, reason: '默认 = 封面独占（日漫惯例）');
    expect(
      MangaReaderPreferences.resolve(global, <String, Object?>{
        'spreadOffset': 0,
      }).spreadOffset,
      0,
    );
    // 没覆盖 = 跟随全局（含全局之后的改动）。
    const MangaReaderPreferences zeroGlobal = MangaReaderPreferences(
      spreadOffset: 0,
    );
    expect(MangaReaderPreferences.resolve(zeroGlobal, null).spreadOffset, 0);
    // 越界 / 非数字钳回合法值，不落脏数据。
    expect(
      MangaReaderPreferences.fromJson(<String, Object?>{
        'spreadOffset': 7,
      }).spreadOffset,
      1,
    );
    expect(
      MangaReaderPreferences.fromJson(<String, Object?>{
        'spreadOffset': 'x',
      }).spreadOffset,
      1,
    );
  });

  test('sparse overrides inherit global values and reject bad wire types', () {
    const MangaReaderPreferences global = MangaReaderPreferences(
      mode: MangaReadingMode.webtoonGaps,
      scaleType: MangaScaleType.fitWidth,
      direction: 'ltr',
      showPageNumber: false,
    );
    final MangaReaderPreferences resolved =
        MangaReaderPreferences.resolve(global, <String, Object?>{
          'longStripSidePadding': 12,
          'showPageNumber': true,
          'scaleType': 'unknown',
          'direction': 42,
        });
    expect(resolved.mode, MangaReadingMode.webtoonGaps);
    expect(resolved.scaleType, MangaScaleType.fitWidth);
    expect(resolved.direction, 'ltr');
    expect(resolved.longStripSidePadding, 12);
    expect(resolved.showPageNumber, isTrue);
  });

  test('all six scale modes and old reading keys round-trip', () {
    for (final MangaScaleType scale in MangaScaleType.values) {
      final MangaReaderPreferences value = MangaReaderPreferences(
        scaleType: scale,
        mode: MangaReadingMode.pagedVertical,
      );
      final MangaReaderPreferences decoded = MangaReaderPreferences.fromJson(
        value.toJson(),
      );
      expect(decoded.scaleType, scale);
      expect(decoded.mode, MangaReadingMode.pagedVertical);
    }
    expect(
      MangaReadingModeSemantics.fromStorageKey('spread'),
      MangaReadingMode.spread,
    );
    expect(
      MangaReadingModeSemantics.fromStorageKey('webtoon'),
      MangaReadingMode.webtoon,
    );
  });

  test(
    'downloadAhead defaults on and legacy chapter keys still round-trip',
    () {
      expect(const MangaReaderPreferences().downloadAhead, isTrue);
      expect(
        MangaReaderPreferences.fromJson(
          const <String, Object?>{},
        ).downloadAhead,
        isTrue,
      );
      // skipFiltered / alwaysShowChapterTransition 已不在面板上，但旧覆盖 JSON
      // 里的值必须原样保留，不能被当成未知键丢掉。
      final MangaReaderPreferences resolved = MangaReaderPreferences.resolve(
        const MangaReaderPreferences(),
        <String, Object?>{
          'downloadAhead': false,
          'skipFiltered': false,
          'alwaysShowChapterTransition': false,
        },
      );
      expect(resolved.downloadAhead, isFalse);
      expect(resolved.skipFiltered, isFalse);
      expect(resolved.alwaysShowChapterTransition, isFalse);
      expect(
        MangaReaderPreferences.normalizedOverride(<String, Object?>{
          'downloadAhead': 'yes',
        }),
        isEmpty,
      );
    },
  );

  test('ocrProgressBadge：默认完整；完整 / 贴边 / 隐藏往返；非法值继承而不重置', () {
    expect(
      const MangaReaderPreferences().ocrProgressBadge,
      MangaOcrProgressBadgeStyle.full,
    );
    for (final MangaOcrProgressBadgeStyle style
        in MangaOcrProgressBadgeStyle.values) {
      final MangaReaderPreferences value = MangaReaderPreferences.fromJson(
        <String, Object?>{'ocrProgressBadge': style.key},
      );
      expect(value.ocrProgressBadge, style);
      expect(value.toJson()['ocrProgressBadge'], style.key);
    }
    const MangaReaderPreferences global = MangaReaderPreferences(
      ocrProgressBadge: MangaOcrProgressBadgeStyle.edge,
    );
    expect(
      MangaReaderPreferences.resolve(global, <String, Object?>{
        'ocrProgressBadge': 'hidden',
      }).ocrProgressBadge,
      MangaOcrProgressBadgeStyle.hidden,
    );
    expect(
      MangaReaderPreferences.resolve(global, <String, Object?>{
        'ocrProgressBadge': 'floating',
      }).ocrProgressBadge,
      MangaOcrProgressBadgeStyle.edge,
      reason: '非法值不覆盖全局',
    );
  });
  test('pageRotation：默认 0；四档往返；非法值回默认；本书覆盖压过全局', () {
    expect(const MangaReaderPreferences().pageRotation, '0');
    expect(const MangaReaderPreferences().pageQuarterTurns, 0);
    for (final String degrees in kMangaPageRotations) {
      final MangaReaderPreferences value = MangaReaderPreferences.fromJson(
        <String, Object?>{'pageRotation': degrees},
      );
      expect(value.pageRotation, degrees);
      expect(value.pageQuarterTurns, int.parse(degrees) ~/ 90);
      expect(value.toJson()['pageRotation'], degrees);
    }
    expect(
      MangaReaderPreferences.fromJson(<String, Object?>{
        'pageRotation': 45,
      }).pageRotation,
      '0',
    );
    expect(
      MangaReaderPreferences.resolve(
        const MangaReaderPreferences(pageRotation: '90'),
        <String, Object?>{'pageRotation': '270'},
      ).pageQuarterTurns,
      3,
    );
  });
}
