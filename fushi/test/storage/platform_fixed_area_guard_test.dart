// tests-for-changes: fushi/lib/**
// tests-for-changes: fushi/pubspec.yaml
// tests-for-changes: pubspec.lock
// tests-for-changes: packages/fushi_core/lib/**
// tests-for-changes: packages/fushi_engine/lib/**

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:path/path.dart' as p;

import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';

/// BUG-6372 守卫：按平台目录读写的东西必须登记成平台固定区域。
///
/// 登记了就自动不随数据根搬走（`data_root_platform_fixed_test.dart` 逐个真搬一遍）；没登记
/// 的会被迁移当成数据搬走，读写方再也找不着。取平台目录有三条路，各守一条：
///  1. 本仓代码手拼：`storage_area_derivation_guard_test.dart` 的派生点清单；
///  2. 本仓代码取了平台目录再交给别处拼（词法守卫看不穿）：下面的取用文件清单；
///  3. 依赖的插件自己取平台目录写文件：下面按包列的清单。
void main() {
  /// 直接取平台目录的文件（只减不增）。新代码用
  /// `AppPaths.areaDirectory(AppStorageArea.x)`，不用取根。
  const Set<String> platformRootUsers = <String>{
    // 根本身的解析、迁移、恢复与诊断。
    'lib/src/diagnostics/storage_footprint_log.dart',
    'lib/src/storage/app_paths.dart',
    'lib/src/storage/installer_data_root_bootstrap.dart',
    'lib/src/storage/platform_fixed_restore.dart',
    'lib/src/storage/secure_storage_leftovers.dart',
    'lib/src/sync/sync_settings_schema/data_root.part.dart',
    // 布局升级步骤：收老版本散在顶层的窗口图标。
    'lib/src/models/app_model.dart',
    // 取根后用登记区域的 `pathUnder` / `topLevelName` 拼。
    'lib/src/anki/ankimobile_mined_ledger.dart',
    'lib/src/anki/mined_expression_cache.dart',
    'lib/src/creator/enhancements/camera_enhancement.dart',
    'lib/src/creator/enhancements/crop_image_enhancement.dart',
    'lib/src/creator/enhancements/pick_audio_enhancement.dart',
    'lib/src/creator/enhancements/pick_image_enhancement.dart',
    'lib/src/lookup/browser_extension_installer.dart',
    'lib/src/media/music/lyrics/visualizer/lyric_visualizer_assets.dart',
    'lib/src/media/music/music_lyrics_backdrop_image.dart',
    'lib/src/mining/galgame_hook_runtime_stage.dart',
    'lib/src/pages/implementations/crop_image_dialog_page.dart',
    'lib/src/platform/widget_cover_cache.dart',
    // 认旧版散在顶层的快捷方式图标。
    'lib/src/utils/misc/shortcut_icon_sync.dart',
  };

  /// 自己取平台目录的依赖包 → 它在那里写的文件归哪个区域（空 = 不写文件，只提供取目录的
  /// 接口）。新依赖出现在这里外面就红：看它写什么名字，登记进 [AppStorageArea]。
  const Map<String, List<AppStorageArea>> pluginFiles =
      <String, List<AppStorageArea>>{
        'path_provider': <AppStorageArea>[],
        'path_provider_android': <AppStorageArea>[],
        'path_provider_foundation': <AppStorageArea>[],
        'path_provider_linux': <AppStorageArea>[],
        'path_provider_platform_interface': <AppStorageArea>[],
        'path_provider_windows': <AppStorageArea>[],
        'shared_preferences_linux': <AppStorageArea>[
          AppStorageArea.sharedPreferences,
        ],
        'shared_preferences_windows': <AppStorageArea>[
          AppStorageArea.sharedPreferences,
        ],
        'flutter_secure_storage_windows': <AppStorageArea>[
          AppStorageArea.secureStorage,
        ],
        'flutter_cache_manager': <AppStorageArea>[
          AppStorageArea.cachedImageIndex,
        ],
      };

  final List<AppStorageArea> fixed = <AppStorageArea>[
    for (final AppStorageArea a in AppStorageArea.values)
      if (a.root == StorageRootId.platformSupport) a,
  ];

  test('平台 support 根声明为不随数据根走，下面的每个名字都认得出是平台固定项', () {
    expect(StorageRootId.platformSupport.migratesWithDataRoot, isFalse);
    expect(fixed.length, greaterThan(20));
    for (final AppStorageArea area in fixed) {
      for (final String name in area.topLevelNames) {
        expect(platformFixedAreaOf(name), area, reason: name);
      }
      for (final String pattern in area.looseNamePatterns) {
        expect('*'.allMatches(pattern), hasLength(1), reason: pattern);
        expect(
          platformFixedAreaOf(pattern.replaceFirst('*', 'x1')),
          area,
          reason: pattern,
        );
      }
    }
  });

  test('散在顶层的名字只对平台固定区域声明', () {
    for (final AppStorageArea area in AppStorageArea.values) {
      if (area.root == StorageRootId.platformSupport) continue;
      expect(area.looseNamePatterns, isEmpty, reason: area.id);
    }
  });

  test('随数据根走的 support 区域不会被认成平台固定项（两个根默认是同一个目录）', () {
    final List<StorageArea> movable = kAppStorageAreas
        .under(StorageRootId.support)
        .toList();
    expect(movable, isNotEmpty);
    for (final StorageArea area in movable) {
      for (final String name in area.topLevelNames) {
        expect(platformFixedAreaOf(name), isNull, reason: name);
      }
    }
    expect(platformFixedAreaOf('fushi.db'), isNull);
  });

  test('直接取平台目录的文件（只减不增）', () {
    final List<SourceFile> sources = dartSourcesUnder('lib');
    expectScanScale(
      sources.length,
      what: 'fushi/lib 下的 .dart',
      atLeast: 2500,
      measured: 3400,
    );
    final Set<String> actual = <String>{
      for (final SourceFile f in sources)
        if (f.masked.contains('platformSupportRootDirectory()'))
          p.posix.joinAll(p.split(f.path)),
    };
    expect(
      actual.difference(platformRootUsers),
      isEmpty,
      reason:
          '新的平台目录读写方：把目录登记进 AppStorageArea（root: platformSupport），用 '
          'AppPaths.areaDirectory 取。没登记的会被数据根迁移搬走，之后就找不着了',
    );
    expect(
      platformRootUsers.difference(actual),
      isEmpty,
      reason: '这些文件已经不直接取平台目录，把它们从清单里删掉',
    );
  });

  test('自己取平台目录的依赖包都登记了它写的文件', () {
    final File config = File('../.dart_tool/package_config.json');
    expect(config.existsSync(), isTrue, reason: '先跑 flutter pub get');
    final Map<String, dynamic> json =
        jsonDecode(config.readAsStringSync()) as Map<String, dynamic>;
    final String repo = p.canonicalize('..');
    final RegExp takesSupportDir = RegExp(
      r'\bgetApplicationSupport(?:Directory|Path)\s*\(',
    );
    int scanned = 0;
    final Set<String> actual = <String>{};
    for (final dynamic entry in json['packages'] as List<dynamic>) {
      final Map<String, dynamic> package = entry as Map<String, dynamic>;
      final String rootUri = package['rootUri'] as String;
      final String root = p.fromUri(
        config.absolute.uri.resolve(
          rootUri.endsWith('/') ? rootUri : '$rootUri/',
        ),
      );
      // 本仓自己的包归前两条守卫。
      if (p.isWithin(repo, p.canonicalize(root)) ||
          p.equals(repo, p.canonicalize(root))) {
        continue;
      }
      final Directory lib = Directory(p.join(root, 'lib'));
      if (!lib.existsSync()) continue;
      scanned++;
      for (final FileSystemEntity e in lib.listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        final String text = utf8.decode(
          e.readAsBytesSync(),
          allowMalformed: true,
        );
        if (takesSupportDir.hasMatch(text)) {
          actual.add(package['name'] as String);
          break;
        }
      }
    }
    expect(scanned, greaterThan(150));
    expect(
      actual.difference(pluginFiles.keys.toSet()),
      isEmpty,
      reason: '这些依赖自己往平台目录写文件：把文件名登记进 AppStorageArea，再填进这张表',
    );
    // 平台实现包随解析结果可能缺席，只要求「在的都登记了」；登记的区域必须真是平台固定的。
    for (final List<AppStorageArea> areas in pluginFiles.values) {
      expect(areas.every(fixed.contains), isTrue);
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
