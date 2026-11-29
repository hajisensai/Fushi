import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/prefs_core_access.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

/// 偏好只有一份进程内缓存、「整体换了一份」只有一个事件（架构重构 F2 / F4）。
///
/// 以前偏好仓库 / 主题 / 每个媒体源 / 阅读器设置各存一份整表副本，切 Profile、设置导入、
/// 弹窗热复用、作品会话进出各有一张「要刷新谁」的手写名单——漏一处就读到旧值（BUG-207、
/// BUG-5073、fiwDIpFep7、TODO-1077 都是这一类）。现在它们是 `PrefsCore` 上的视图，由偏好
/// 派生的进程状态登记成 `PrefMirror`。本文件钉住这个结构不被写回去：
///
/// * 行为：切一次配置只发一个事件，四个视图与登记的镜像全部跟上；
/// * 源码：`lib/` 里长不出第二份整表副本、绕开叠加层的读写、手写刷新名单。
///
/// Tests run with CWD = `fushi/`.
Iterable<File> _dartFiles(String root) => Directory(root)
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'));

String _rel(File f) => f.path.replaceAll('\\', '/');

/// 去掉整行注释后的源码（守卫只看代码，文档里可以提旧名字）。
String _code(File f) => f
    .readAsLinesSync()
    .where((String line) => !line.trimLeft().startsWith('//'))
    .join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => LocaleSettings.setLocale(AppLocale.en));

  group('行为：一个事件，所有视图与镜像都跟上', () {
    late FushiDatabase db;

    setUp(() {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      MediaSource.setDatabase(db);
    });

    tearDown(() async {
      await db.close();
    });

    /// 配置切换 / 设置导入 / 别的进程：绕开连接的偏好写入口，直接换 `preferences` 行。
    Future<void> replaceRows(Map<String, String> rows) async {
      for (final MapEntry<String, String> e in rows.entries) {
        await db.customStatement(
          'INSERT OR REPLACE INTO preferences (key, value) VALUES (?, ?)',
          <Object>[e.key, e.value],
        );
      }
    }

    test('四个视图读的是同一个 PrefsCore', () async {
      final PreferencesRepository repo = PreferencesRepository(db);
      addTearDown(repo.dispose);
      await repo.loadFromDb();
      final PreferencesRepository second = PreferencesRepository(db);
      addTearDown(second.dispose);
      expect(identical(repo.core, appPrefsCore(db)), isTrue);
      expect(identical(second.core, repo.core), isTrue);

      // 经任何一个视图写，其余视图当拍就读到——没有哪份副本要「记得刷新」。
      await ReaderFushiSource.instance.setPreference<int>(
        key: 'probe',
        value: 7,
      );
      expect(repo.getPref('src:reader_fushi:probe'), 7);
      expect(second.getPref('src:reader_fushi:probe'), 7);

      final ReaderSettings reader = ReaderSettings(db);
      await reader.setFontSize(31);
      expect(ReaderSettings(db).fontSize, 31);
      expect(
        ReaderFushiSource.instance.getPreference<Object?>(
          key: 'font_size',
          defaultValue: null,
        ),
        isNotNull,
      );
    });

    for (final PrefsSnapshotCause cause in PrefsSnapshotCause.baseReplacing) {
      test('整表被换（${cause.name}）：发一个事件，视图与登记的镜像全部换成新值', () async {
        final PreferencesRepository repo = PreferencesRepository(db);
        addTearDown(repo.dispose);
        await repo.loadFromDb();
        final ThemeNotifier theme = ThemeNotifier(db, () => const TextTheme());
        addTearDown(theme.dispose);
        await theme.refreshFromDb();
        final ReaderSettings reader = ReaderSettings(db);
        final ReaderFushiSource source = ReaderFushiSource.instance;

        await theme.setDesignSystem('material');
        await repo.setStatDayResetHour(0);
        await reader.setFontSize(20);
        await source.setPreference<bool>(
          key: 'hover_auto_lookup',
          value: false,
        );
        expect(FushiDatabase.statDayResetHour, 0);

        int repoNotified = 0;
        int themeNotified = 0;
        final List<PrefsSnapshotReplaced> events = <PrefsSnapshotReplaced>[];
        repo.addListener(() => repoNotified++);
        theme.addListener(() => themeNotified++);
        repo.core.addSnapshotListener(events.add);

        await replaceRows(<String, String>{
          'design_system': PrefCodec.encode('glass'),
          kStatDayResetHourPrefKey: PrefCodec.encode(4),
          'src:reader_fushi:font_size': PrefCodec.encode(28.0),
          'src:reader_fushi:hover_auto_lookup': PrefCodec.encode(true),
        });
        // 行换了、事件还没发：缓存按设计不知道（绕开写入口的批量替换必须发事件）。
        expect(theme.designSystem, 'material');

        // 调用方只做这一件事。
        await repo.refreshFromDb(cause);

        expect(events.single.cause, cause);
        expect(theme.designSystem, 'glass');
        expect(repo.statDayResetHour, 4);
        expect(FushiDatabase.statDayResetHour, 4, reason: '登记的镜像被重放');
        expect(reader.fontSize, 28);
        expect(source.hoverAutoLookup, isTrue);
        expect(repoNotified, greaterThan(0));
        expect(themeNotified, greaterThan(0));
        FushiDatabase.statDayResetHour = 0;
      });
    }

    test('按键订阅：只在这个键的生效值变了时通知', () async {
      final PreferencesRepository repo = PreferencesRepository(db);
      addTearDown(repo.dispose);
      await repo.loadFromDb();
      const PrefKey<int> hour = PrefKey<int>(
        kStatDayResetHourPrefKey,
        defaultValue: 0,
        policy: PrefPolicy.profile,
        kind: PrefKind.setting,
      );
      final ValueListenable<int> listenable = repo.listenable(hour);
      int notified = 0;
      void onChanged() => notified++;
      listenable.addListener(onChanged);

      await repo.setPref('some_other_key', 1);
      expect(notified, 0);
      await repo.setStatDayResetHour(3);
      expect(notified, 1);
      expect(listenable.value, 3);
      await repo.setStatDayResetHour(3);
      expect(notified, 1, reason: '写回同一个值不是变化');

      listenable.removeListener(onChanged);
      await repo.setStatDayResetHour(5);
      expect(notified, 1);
      FushiDatabase.statDayResetHour = 0;
    });
  });

  group('源码：结构不被写回去', () {
    test('连接上的 PrefsCore 只经 appPrefsCore 取（否则读写绕开作品叠加层）', () {
      final RegExp direct = RegExp(r'\.prefsCore\b');
      final List<String> offenders = <String>[
        for (final File f in _dartFiles('lib'))
          if (_rel(f) != 'lib/src/models/prefs_core_access.dart' &&
              direct.hasMatch(_code(f)))
            _rel(f),
      ];
      expect(
        offenders,
        isEmpty,
        reason:
            'app 代码不得直接取 db.prefsCore——那是没挂作品叠加层的裸缓存。'
            '用 appPrefsCore(db) / prefsRepo.core / prefProvider。',
      );
    });

    test('作品叠加层的读写分流只在 PrefsCore 里（没有第二处「这个键归不归会话管」）', () {
      final RegExp bypass = RegExp(
        r'WorkProfileScope\.instance\s*\.\s*(write|overlayRaw|covers|overlaySnapshot)\(',
      );
      final List<String> offenders = <String>[
        for (final File f in _dartFiles('lib'))
          if (bypass.hasMatch(_code(f))) _rel(f),
      ];
      expect(
        offenders,
        isEmpty,
        reason: '偏好的读写一律经 PrefsCore；自己问 WorkProfileScope 再分流，漏一处就读写错层。',
      );
    });

    test('没有第二份偏好整表副本', () {
      // 把整表读进成员字段当缓存的写法：`Map<String, …> _prefs / _prefCache / _preferences`。
      final RegExp mirrorField = RegExp(
        r'Map<String,\s*(dynamic|String|Object\?)>\s+_(prefs|prefCache|preferences)\b',
      );
      final List<String> offenders = <String>[
        for (final String root in <String>[
          'lib',
          '../packages/fushi_server/lib',
        ])
          for (final File f in _dartFiles(root))
            if (mirrorField.hasMatch(_code(f))) _rel(f),
      ];
      expect(
        offenders,
        isEmpty,
        reason:
            '偏好的进程内缓存只有 PrefsCore 一份。要读就读它（按键订阅用 '
            'addKeyListener / prefProvider），不要再存整表副本。',
      );
    });

    test('整表直读（getAllPrefs）只剩名单内的一次性消费方', () {
      // 这些都不是缓存：快照 / 备份 / 迁移 / 同步 / 事务内比较，读完即用。新增一处先想清楚
      // 是不是该读 PrefsCore；确实是一次性整表消费再加进名单。
      const Set<String> allowed = <String>{
        'lib/src/models/preferences_repository.dart',
        'lib/src/models/theme_notifier.dart',
        'lib/src/profile/extension_profile_adapter.dart',
        'lib/src/profile/profile_repository.dart',
        'lib/src/storage/data_root_migrator.dart',
        'lib/src/sync/backup_service.dart',
        'lib/src/sync/backup_service/path_rebase.part.dart',
        'lib/src/sync/backup_service/restore.part.dart',
        'lib/src/sync/sync_orchestrator/audiobooks.part.dart',
        'lib/src/sync/sync_orchestrator/videos.part.dart',
      };
      final Set<String> actual = <String>{
        for (final File f in _dartFiles('lib'))
          if (_code(f).contains('getAllPrefs()')) _rel(f),
      };
      expect(
        actual.difference(allowed),
        isEmpty,
        reason: '新的整表直读：偏好读 PrefsCore，不要自己扫表',
      );
      expect(
        allowed.difference(actual),
        isEmpty,
        reason: '名单里的文件已经不读整表了：从名单删掉（只减不增）',
      );
      // 偏好仓库与主题各自只剩维护性的整表扫描（事务内比较 / 按前缀清理），不是装载。
      expect(
        'getAllPrefs()'
            .allMatches(
              _code(File('lib/src/models/preferences_repository.dart')),
            )
            .length,
        1,
      );
      expect(
        'getAllPrefs()'
            .allMatches(_code(File('lib/src/models/theme_notifier.dart')))
            .length,
        2,
      );
      expect(
        _code(File('lib/src/media/media_source.dart')).contains('getAllPrefs'),
        isFalse,
      );
      expect(
        _code(
          File('lib/src/reader/reader_settings.dart'),
        ).contains('getAllPrefs'),
        isFalse,
      );
    });

    test('「偏好整体换了一份」没有手写刷新名单', () {
      final String app = _code(File('lib/src/models/app_model.dart'));
      // 入口就是发事件这一步。
      expect(
        RegExp(
          r'Future<void> refreshPrefCache\(\[\s*PrefsSnapshotCause cause = '
          r'PrefsSnapshotCause\.reload,\s*\]\) => prefsRepo\.refreshFromDb\(cause\);',
        ).hasMatch(app),
        isTrue,
        reason:
            'refreshPrefCache 只发事件；从偏好派生的状态在 _registerPrefMirrors '
            '（或各自的消费方）登记成 PrefMirror，不要往这里加「还要刷新谁」。',
      );
      expect(
        RegExp(
          r'Future<bool> refreshPrefCacheIfChanged\(\) =>\s*'
          r'prefsRepo\.refreshFromDbIfChanged\(\);',
        ).hasMatch(app),
        isTrue,
      );
      // 旧名单的入口都不在了。
      for (final String gone in <String>[
        'refreshPreferencesFromDb',
        '_reloadForWorkProfileScope',
        '_onWorkProfileScopeChanged',
        'onWorkProfileScopeChanged',
        '_applyStatDayResetHour',
        '_lastSeenPrefsVersion',
        'invalidateAnkiStateAfterPrefsChange',
        'notifyWorkProfileScopeChanged',
      ]) {
        final List<String> hits = <String>[
          for (final File f in _dartFiles('lib'))
            if (_code(f).contains(gone)) _rel(f),
        ];
        expect(hits, isEmpty, reason: '$gone 是已删除的手工刷新入口');
      }
      // 切配置：视图模型只发事件，不点名失效 Riverpod 状态。
      final String vm = _code(File('lib/src/profile/profile_view_model.dart'));
      expect(vm.contains('ref.invalidate('), isFalse);
      expect(
        vm.contains('refreshPrefCache(PrefsSnapshotCause.profileSwitch)'),
        isTrue,
      );
      // 设置同步导入同一条路。
      expect(
        'refreshPrefCache(PrefsSnapshotCause.settingsImport)'
            .allMatches(app)
            .length,
        2,
      );
    });

    test('根组件不订阅整个 AppModel；ref.watch(appProvider) 只减不增', () {
      final String main = _code(File('lib/main.dart'));
      expect(
        main.contains('ref.watch(appProvider)'),
        isFalse,
        reason:
            '根组件只 watch rootAppViewProvider，副作用走 ref.listen；'
            '订阅整个 AppModel = 任何一次偏好写入都重建整个 MaterialApp（BUG-1430）。',
      );
      expect(main.contains('ref.watch(rootAppViewProvider)'), isTrue);
      // 壳层副作用订阅一次（initState 里 listenManual），不在 build 里跑、也不在 build 里订阅。
      expect(
        main.contains('ref.listenManual<Object?>(rootShellInputsProvider'),
        isTrue,
      );
      expect(
        '_syncShellIntegrations()'.allMatches(main).length,
        2,
        reason: '只有定义与订阅回调两处；不要从 build 里直接调',
      );

      // 逐文件核对：这张表就是 F3 逐页迁移的待迁清单。
      final Map<String, int> actual = <String, int>{};
      for (final File f in _dartFiles('lib')) {
        final int n = 'ref.watch(appProvider)'.allMatches(_code(f)).length;
        if (n > 0) actual[_rel(f)] = n;
      }
      final List<String> grown = <String>[
        for (final MapEntry<String, int> e in actual.entries)
          if (e.value > (_kWholeAppModelWatches[e.key] ?? 0))
            '${e.key}: ${e.value} > ${_kWholeAppModelWatches[e.key] ?? 0}',
      ];
      expect(
        grown,
        isEmpty,
        reason:
            '新代码不要 ref.watch(appProvider)：读偏好用 prefProvider(key)，'
            '读别的状态用 appProvider.select(...)。',
      );
      final List<String> stale = <String>[
        for (final MapEntry<String, int> e in _kWholeAppModelWatches.entries)
          if ((actual[e.key] ?? 0) < e.value)
            '${e.key}: ${actual[e.key] ?? 0} < ${e.value}',
      ];
      expect(stale, isEmpty, reason: '迁走了几处就把清单里的数字同步调低 / 删行（只减不增）');
    });
  });
}

/// `lib/` 里不带 select 的 `ref.watch(appProvider)`：F3 逐页迁移的**待迁清单**（文件 → 处数，
/// 只减不增）。迁一处：读偏好改 `ref.watch(prefProvider(<PrefKey>))`，读别的状态改
/// `appProvider.select(...)`，只要句柄改 `ref.read(appProvider)`；然后把这里的数字调低 / 删行。
/// `base_page.dart` 那一处是 `BasePageState.appModel`——继承它的页面全部迁完才能改成 read，
/// 放在最后。清空后本表删除，换成「禁止不带 select 的 watch」的 lint。
const Map<String, int> _kWholeAppModelWatches = <String, int>{
  'lib/floating_dict_main.dart': 1,
  'lib/popup_main.dart': 2,
  'lib/src/anki/anki_view_model.dart': 1,
  'lib/src/floating_ball/app_floating_ball_host.dart': 1,
  'lib/src/media/audiobook/now_listening_mini_bar.dart': 1,
  'lib/src/media/manga/discovery/manga_discovery_page.dart': 1,
  'lib/src/media/manga/manga_ocr_settings_page.dart': 1,
  'lib/src/media/manga/online/mokuro_moe_catalog_page.dart': 1,
  'lib/src/media/manga/online/mokuro_moe_source_row.dart': 1,
  'lib/src/media/sources/reader_fushi_source.dart': 5,
  'lib/src/media/video/video_specs_providers.dart': 1,
  'lib/src/models/app_model.dart': 1,
  'lib/src/onboarding/recommended_pack_download_mini_bar.dart': 1,
  'lib/src/pages/base_page.dart': 1,
  'lib/src/pages/implementations/ai_provider_settings_section.dart': 1,
  'lib/src/pages/implementations/ai_web_knowledge_sites_section.dart': 1,
  'lib/src/pages/implementations/alist_site_settings_section.dart': 1,
  'lib/src/pages/implementations/anki_settings_page.dart': 1,
  'lib/src/pages/implementations/audiobookshelf_server_settings_section.dart':
      1,
  'lib/src/pages/implementations/browse/apple/apple_browse_layout.part.dart': 1,
  'lib/src/pages/implementations/browse_page.dart': 3,
  'lib/src/pages/implementations/browser_extension_page.dart': 1,
  'lib/src/pages/implementations/bt_site_settings_section.dart': 1,
  'lib/src/pages/implementations/discovery_source_settings_section.dart': 1,
  'lib/src/pages/implementations/download_location_section.dart': 1,
  'lib/src/pages/implementations/galgame_detail_page.dart': 1,
  'lib/src/pages/implementations/home_ai_agent_panel.dart': 3,
  'lib/src/pages/implementations/home_dashboard_page.dart': 1,
  'lib/src/pages/implementations/home_video_page.dart': 1,
  'lib/src/pages/implementations/kavita/kavita_server_settings_section.dart': 1,
  'lib/src/pages/implementations/module_settings_view.dart': 1,
  'lib/src/pages/implementations/music/apple/apple_music_recommend_layout.part.dart':
      1,
  'lib/src/pages/implementations/music/music_now_playing_bar.dart': 1,
  'lib/src/pages/implementations/music/music_plugin_pages.dart': 1,
  'lib/src/pages/implementations/opds_server_settings_section.dart': 1,
  'lib/src/pages/implementations/srs/srs_field_ai_action.dart': 1,
  'lib/src/pages/implementations/srs/srs_field_info_page.dart': 1,
  'lib/src/pages/implementations/srs/srs_history_page.dart': 2,
  'lib/src/pages/implementations/srs/srs_remote_review_page.dart': 1,
  'lib/src/pages/implementations/srs/srs_template_editor_page.dart': 2,
  'lib/src/pages/implementations/tag_filter_sheet.dart': 11,
  'lib/src/pages/implementations/torrent_settings_section.dart': 1,
  'lib/src/profile/profile_view_model.dart': 1,
  'lib/src/second_screen/panel/companion/companion_lookup_tab.dart': 1,
  'lib/src/second_screen/panel/companion_panel_app.dart': 1,
  'lib/src/second_screen/panel/game_stream_panel_app.dart': 1,
};
