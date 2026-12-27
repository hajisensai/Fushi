// TODO-1155：桌面隐藏「音量键」相关配置。VolumeKeyChannel 是 Android-only（桌面/iOS
// 无实现），故音量键翻页开关 / 音量键句子导航两项在非 Android 上无意义，必须隐藏。
// 渲染层 buildSectionRows 走 SettingsSection.visibleCopy(isVisible) 过滤，一处 visible
// 即同时隐藏主页设置页与阅读器快捷面板投影。
//
// 守卫：① 两项都带 visible 门控（非「总是显示」）；② 门控恰为 Platform.isAndroid（源码扫描）。
import 'package:analyzer/dart/ast/ast.dart' show Expression;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema_listening.dart';
import 'package:fushi/src/settings/settings_schema_manga.dart';
import 'package:fushi/src/settings/settings_schema_reading.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  SettingsItem itemById(SettingsDestination dest, String id) {
    final List<SettingsItem> matches = dest.sections
        .expand((SettingsSection s) => s.items)
        .where((SettingsItem i) => i.id == id)
        .toList(growable: false);
    expect(matches, hasLength(1), reason: 'exactly one item with id=$id');
    return matches.single;
  }

  group('音量键三项 desktop 门控（TODO-1155）', () {
    test('reading：音量键翻页开关带 visible 门控（非总是显示）', () {
      final SettingsDestination reading = buildReadingDestination();
      expect(
        itemById(reading, 'reading_controls.volume_page_turning').visible,
        isNotNull,
        reason: '音量键翻页开关必须平台门控，桌面不显示',
      );
    });

    test('listening：音量键句子导航项带 visible 门控（非总是显示）', () {
      // 该项住独立的「听书」分类（播放分区）。
      final SettingsDestination listening = buildListeningDestination();
      expect(
        itemById(listening, 'listening.volume_key_sentence_nav').visible,
        isNotNull,
        reason: '音量键句子导航必须平台门控，桌面不显示',
      );
    });

    test('manga：音量键翻页项带 visible 门控（非总是显示）', () {
      final SettingsDestination manga = buildMangaDestination();
      expect(
        itemById(manga, 'manga.volume_key_paging').visible,
        isNotNull,
        reason: '漫画音量键翻页开关必须平台门控，iOS/桌面不显示',
      );
    });
  });

  group('源码守卫：门控恰为 hostPlatform.isAndroid', () {
    void expectAndroidGate(DartSource ast, String id) {
      final List<Expression> matches =
          callsNamed(ast.unit, 'SettingsSwitchItem')
              .where(
                (Expression e) => sameCode(
                  namedArgumentsOf(e)['id']?.toSource() ?? '',
                  "'$id'",
                ),
              )
              .toList();
      expect(matches, hasLength(1), reason: '$id 必须存在');
      final String block = ast.code(matches.single);
      expect(
        block.contains('visible: (_) => hostPlatform.isAndroid'),
        isTrue,
        reason:
            '$id 的门控必须恰为 hostPlatform.isAndroid（VolumeKeyChannel Android-only）',
      );
    }

    test(
      'reading schema：翻页开关门控为 hostPlatform.isAndroid + 有 host_platform import',
      () {
        final DartSource ast = DartSource.library(
          'lib/src/settings/settings_schema_reading.dart',
        );
        expect(
          ast
              .code(ast.unit)
              .contains(
                "import 'package:fushi/src/platform/host_platform.dart'",
              ),
          isTrue,
          reason: 'reading schema 需 import host_platform 用 hostPlatform',
        );
        expectAndroidGate(ast, 'reading_controls.volume_page_turning');
      },
    );

    test('listening schema：句子导航门控为 hostPlatform.isAndroid', () {
      final DartSource ast = DartSource.library(
        'lib/src/settings/settings_schema_listening.dart',
      );
      expectAndroidGate(ast, 'listening.volume_key_sentence_nav');
    });

    test('manga schema：翻页开关门控为 hostPlatform.isAndroid', () {
      final DartSource ast = DartSource.library(
        'lib/src/settings/settings_schema_manga.dart',
      );
      expect(
        ast
            .code(ast.unit)
            .contains("import 'package:fushi/src/platform/host_platform.dart'"),
        isTrue,
      );
      expectAndroidGate(ast, 'manga.volume_key_paging');
    });
  });
}
