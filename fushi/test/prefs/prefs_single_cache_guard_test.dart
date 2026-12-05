// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/app_pref_mirrors.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/prefs_core_access.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_preferences.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/source_guard.dart';
import '../helpers/test_platform_services.dart';

/// 偏好只有一份进程内缓存、「整体换了一份」只有一个事件（架构重构 F2 / F4）。
///
/// 以前偏好仓库 / 主题 / 每个媒体源 / 阅读器设置各存一份整表副本，切 Profile、设置导入、
/// 弹窗热复用、作品会话进出各有一张「要刷新谁」的手写名单——漏一处就读到旧值（BUG-207、
/// BUG-5073、fiwDIpFep7、TODO-1077 都是这一类）。现在它们是 `PrefsCore` 上的视图，由偏好
/// 派生的进程状态登记成 `PrefMirror`。本文件钉住这个结构不被写回去：
///
/// * 行为：切一次配置只发一个事件，四个视图与登记的镜像全部跟上（含阅读器的字体目录、
///   `AppModel` 承载的每一份镜像）；没装载就读直接抛；
/// * 源码：视图类里长不出可以当副本用的 Map 字段、绕开叠加层的读写、手写刷新名单。
///   `preferences` 表本身（整表读入、不报告的直写、表变化订阅、`seedRows`）只经偏好入口，
///   由 lint `fushi_preferences_via_prefs_core` 按解析出的表访问器 / SQL 表名钉住
///   （`packages/fushi_lints/lib/src/ledger/preferences_via_prefs_core.dart`）。
///
/// Tests run with CWD = `fushi/`.
Iterable<File> _dartFiles(String root) => Directory(root)
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'));

String _rel(File f) => f.path.replaceAll('\\', '/');

/// 掩掉注释后的源码（守卫只看代码，文档里可以提旧名字）。
String _code(File f) => maskComments(f.readAsStringSync());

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

        await theme.designSystemPreference.setDesignSystem('material');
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
        expect(theme.designSystemPreference.designSystem, 'material');

        // 调用方只做这一件事。
        await repo.refreshFromDb(cause);

        expect(events.single.cause, cause);
        expect(theme.designSystemPreference.designSystem, 'glass');
        expect(repo.statDayResetHour, 4);
        expect(FushiDatabase.statDayResetHour, 4, reason: '登记的镜像被重放');
        expect(reader.fontSize, 28);
        expect(source.hoverAutoLookup, isTrue);
        expect(repoNotified, greaterThan(0));
        expect(themeNotified, greaterThan(0));
        FushiDatabase.statDayResetHour = 0;
      });
    }

    test('阅读器字体目录不留副本：读过补种的字体表之后换配置，读到与写下的都是新配置的', () async {
      List<Map<String, dynamic>> font(String name) => <Map<String, dynamic>>[
        <String, dynamic>{'name': name, 'path': '/fonts/$name.ttf'},
      ];
      List<String> names(List<Map<String, dynamic>> fonts) => <String>[
        for (final Map<String, dynamic> f in fonts) f['name'] as String,
      ];
      // 配置 B 的字体行：在另一条连接上照常保存出来。
      final FushiDatabase other = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(other.close);
      await appPrefsCore(other).load();
      final ReaderSettings otherReader = ReaderSettings(other);
      await otherReader.initialise();
      await otherReader.setCustomFonts(font('B'));
      final Map<String, String> rowsB = <String, String>{
        for (final MapEntry<String, String> e
            in (await other.getAllPrefs()).entries)
          if (e.key.startsWith('src:reader_fushi:') &&
              (e.key.contains('font_') || e.key.contains('_fonts')))
            e.key: e.value,
      };
      expect(rowsB, isNotEmpty);

      final PreferencesRepository repo = PreferencesRepository(db);
      addTearDown(repo.dispose);
      await repo.loadFromDb();
      final ReaderSettings live = ReaderSettings(db);
      await live.initialise();
      await live.setCustomFonts(font('A'));
      // 读一次界面 / 词典用途：没有自己的行，按正文字体表补。
      expect(names(live.dictionaryFonts), <String>['A']);
      expect(names(live.appUiFonts), <String>['A']);

      await replaceRows(rowsB);
      await repo.refreshFromDb(PrefsSnapshotCause.profileSwitch);

      expect(names(ReaderSettings(db).customFonts), <String>['B']);
      expect(names(live.customFonts), <String>['B'], reason: '活着的实例同样是新配置');
      expect(names(live.dictionaryFonts), <String>['B']);

      // 换完之后保存别的用途：不得把配置 A 的字体目录写进配置 B。
      await live.setFontsForTarget(FontTarget.videoSubtitle, font('V'));
      final String catalog = (await db.getPref(
        'src:reader_fushi:${ReaderSettings.fontCatalogKey}',
      ))!;
      expect(catalog.contains('/fonts/A.ttf'), isFalse);
      expect(catalog.contains('/fonts/B.ttf'), isTrue);
      expect(names(live.customFonts), <String>['B']);
      expect(names(live.videoSubtitleFonts), <String>['V']);
    });

    test('没装载偏好就读：直接抛，不拿默认值冒充用户设置', () async {
      final FushiDatabase cold = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(cold.close);
      await cold.customStatement(
        'INSERT INTO preferences (key, value) VALUES (?, ?)',
        <Object>['src:reader_fushi:font_size', PrefCodec.encode(28.0)],
      );
      final ReaderSettings reader = ReaderSettings(cold);
      expect(() => reader.fontSize, throwsA(isA<PrefsNotLoadedError>()));
      expect(
        () => PreferencesRepository(cold).statDayResetHour,
        throwsA(isA<PrefsNotLoadedError>()),
      );
      // 阅读器设置不自己装载、也不问「装载了没有」：装载由初始化路径负责。
      await expectLater(
        reader.initialise(),
        throwsA(isA<PrefsNotLoadedError>()),
      );
      await appPrefsCore(cold).load();
      await reader.initialise();
      expect(reader.fontSize, 28);
    });

    test('AppModel 的「偏好可读」只有一个判据：只收已装载的仓库，没装载就读抛', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final AppModel app = AppModel(testPlatformServices());
      // 没装载：读直接抛（不是默认值），也没有「装载了没有」可问。
      expect(() => app.prefsRepo, throwsA(isA<PrefsNotLoadedError>()));
      // 跨库转发（lint 按调用图派生、认得出对它的 try/catch；这里守运行期）：抛的仍是专用
      // 类型，没有哪一层把它转成「无设置」/ 默认值。
      expect(
        () => ReaderFushiSource.resolveEffectiveReaderSettings(app),
        throwsA(isA<PrefsNotLoadedError>()),
      );
      expect(
        () => app.prefsRepo.core.settled,
        throwsA(isA<PrefsNotLoadedError>()),
      );
      expect(
        () => app.prefsRepo.statDayResetHour,
        throwsA(isA<PrefsNotLoadedError>()),
      );
      expect(
        () => app.prefsRepo.mineToServer,
        throwsA(isA<PrefsNotLoadedError>()),
      );
      // 以前「装载前给默认值」的那批也一样抛（复审盘点删掉的分支：模块门控、下载、发现源、
      // 查词样式、音乐音效……拿默认值冒充用户设置是 BUG-207 一类）。
      expect(
        () => app.prefsRepo.moduleEnabled(ModuleId.video),
        throwsA(isA<PrefsNotLoadedError>()),
      );
      expect(
        () => app.prefsRepo.moduleOrder,
        throwsA(isA<PrefsNotLoadedError>()),
      );
      expect(
        () => app.prefsRepo.moduleSettingsSlot,
        throwsA(isA<PrefsNotLoadedError>()),
      );
      expect(
        () => app.prefsRepo.popupBottomDockedIn(ModuleId.video),
        throwsA(isA<PrefsNotLoadedError>()),
      );
      expect(
        () => app.prefsRepo.qbConnectionConfig,
        throwsA(isA<PrefsNotLoadedError>()),
      );
      expect(() => app.prefsRepo.btSites, throwsA(isA<PrefsNotLoadedError>()));
      expect(() => app.dictStyleRules, throwsA(isA<PrefsNotLoadedError>()));
      expect(
        () => app.effectiveLookupImeLanguage,
        throwsA(isA<PrefsNotLoadedError>()),
      );
      expect(
        () => app.musicHost.musicAudioEffects,
        throwsA(isA<PrefsNotLoadedError>()),
      );
      expect(
        () => app.musicHost.musicEqPreset,
        throwsA(isA<PrefsNotLoadedError>()),
      );
      // 制卡提示过滤同样直接读开关：AnkiMobile 回跳在初始化完成前只入队（main.dart），
      // 装载前不会有制卡结果提示。
      expect(
        () => app.prefsRepo.mineNoticeShown(MineToastStatus.added),
        throwsA(isA<PrefsNotLoadedError>()),
      );
      // 建了没装载的仓库交不进去——「门已放行、缓存还没装载」这一态不存在。
      final PreferencesRepository cold = PreferencesRepository(db);
      expect(
        () => app.wirePreferencesForTesting(cold),
        throwsA(isA<PrefsNotLoadedError>()),
      );
      expect(() => app.prefsRepo, throwsA(isA<PrefsNotLoadedError>()));
      // 偏好派生的快捷键注册表同样：装载前读就抛（不给空表、不回落平台默认）。
      expect(
        () => app.shortcutRegistry.bindingsFor(ShortcutAction.globalBack),
        throwsA(isA<PrefsNotLoadedError>()),
      );
      await db.setPref(
        kShortcutBindingsPrefKey,
        PrefCodec.encode(
          jsonEncode(<String, dynamic>{
            ShortcutAction.globalBack.key: <String, dynamic>{
              'keyboard': <String>['KeyG'],
              'gamepad': <String>[],
              'mouse': <String>[],
            },
          }),
        ),
      );
      await cold.loadFromDb();
      app.wirePreferencesForTesting(cold);
      expect(identical(app.prefsRepo.core, cold.core), isTrue);
      // 交出已装载的偏好时注册表随之装好，读的是库里的快照（不是默认）。
      expect(
        app.shortcutRegistry
            .bindingsFor(ShortcutAction.globalBack)
            .keyboardBindings
            .map((InputBinding b) => b.key),
        <LogicalKeyboardKey>[LogicalKeyboardKey.keyG],
      );
      expect(app.prefsRepo.mineNoticeShown(MineToastStatus.added), isTrue);
      expect(app.prefsRepo.statDayResetHour, 0);
    });

    test('AppModel 承载的镜像：登记表里每一份都按自己的来源重放，派生状态跟着换', () async {
      final PreferencesRepository repo = PreferencesRepository(db);
      addTearDown(repo.dispose);
      await repo.loadFromDb();
      final ReaderFushiSource source = ReaderFushiSource.instance;
      final FushiShortcutRegistry registry = FushiShortcutRegistry();
      final ValueNotifier<bool?> navRail = ValueNotifier<bool?>(null);
      addTearDown(navRail.dispose);
      final Map<AppPrefMirror, List<PrefsSnapshotCause?>> replays =
          <AppPrefMirror, List<PrefsSnapshotCause?>>{};

      // 与 AppModel._prefMirrorApply 同一批推导函数里能离开 AppModel 跑的两份用真的，
      // 其余只记重放。
      registerAppPrefMirrors(
        repo.core,
        dictionaryPopupProcess: false,
        applyOf: (AppPrefMirror mirror) => (PrefsSnapshotCause? cause) async {
          (replays[mirror] ??= <PrefsSnapshotCause?>[]).add(cause);
          switch (mirror) {
            case AppPrefMirror.shortcutsRegistry:
              loadShortcutRegistry(registry, repo.core, TargetPlatform.windows);
            case AppPrefMirror.navRailExpanded:
              navRail.value = repo.navRailExpanded;
            default:
          }
        },
      );
      final List<AppPrefMirror> mine = AppPrefMirror.forProcess(
        dictionaryPopupProcess: false,
      );
      expect(
        repo.core.mirrorNames,
        containsAllInOrder(<String>[
          for (final AppPrefMirror mirror in mine) mirror.mirrorName,
        ]),
      );

      // 另一份配置：自定义了快捷键、收起了导航栏。
      await replaceRows(<String, String>{
        'src:${source.uniqueKey}:shortcut_bindings_json': jsonEncode(
          <String, dynamic>{
            ShortcutAction.videoTogglePlayPause.key: <String, dynamic>{
              'keyboard': <String>['KeyG'],
              'gamepad': <String>[],
              'mouse': <String>[],
            },
          },
        ),
        'nav_rail_expanded': PrefCodec.encode('collapsed'),
      });
      await repo.refreshFromDb(PrefsSnapshotCause.profileSwitch);

      expect(
        registry.resolve(
          ShortcutSurface.video,
          KeyboardShortcutInput(
            LogicalKeyboardKey.keyG,
            modifiers: const <ModifierKey>{},
          ),
        ),
        ShortcutAction.videoTogglePlayPause,
        reason: '切配置后快捷键注册表按新配置重载',
      );
      expect(navRail.value, isFalse);
      for (final AppPrefMirror mirror in mine) {
        expect(
          replays[mirror] ?? const <PrefsSnapshotCause?>[],
          mirror.causes.contains(PrefsSnapshotCause.profileSwitch)
              ? <PrefsSnapshotCause?>[PrefsSnapshotCause.profileSwitch]
              : isEmpty,
          reason: mirror.mirrorName,
        );
      }

      // 别的进程改过（:popup 热复用）同一条管线。
      replays.clear();
      await repo.refreshFromDb(PrefsSnapshotCause.crossProcess);
      for (final AppPrefMirror mirror in mine) {
        expect(
          (replays[mirror] ?? const <PrefsSnapshotCause?>[]).length,
          mirror.causes.contains(PrefsSnapshotCause.crossProcess) ? 1 : 0,
          reason: mirror.mirrorName,
        );
      }
    });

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

    test('视图类里没有可以当偏好副本用的 Map 字段', () {
      // 五个视图（偏好仓库、主题、媒体源、阅读器设置、服务端）以前各存一份整表副本，字段
      // 名各不相同（_prefCache / _prefs / _preferences / _cache）。按字段名禁写不住，所以钉
      // 「这些文件里以 String 为键的私有 Map 字段只有名单上这几个」，名单上的都不是偏好值。
      final RegExp mapField = RegExp(
        r'^\s+(?:static\s+|late\s+|final\s+)*Map<String,[^;=()]*?\s(_\w+)\s*(?:=|;)',
        multiLine: true,
      );
      const Map<String, Set<String>> allowed = <String, Set<String>>{
        // 调用方显式换上的别的配置的快照（applyPrefsSnapshot），不跟 live 偏好走。
        'lib/src/reader/reader_settings.dart': <String>{'_detached'},
        'lib/src/media/media_source.dart': <String>{},
        'lib/src/models/preferences_repository.dart': <String>{},
        // 背景图文件是否存在的探测结果、旧主题键的替换表：都不是偏好行。
        'lib/src/models/theme_notifier.dart': <String>{
          '_pageBackdropImagePresence',
          '_legacyReplacementCache',
        },
        '../packages/fushi_server/lib/src/server_prefs.dart': <String>{},
      };
      for (final MapEntry<String, Set<String>> e in allowed.entries) {
        final Set<String> actual = <String>{
          for (final RegExpMatch m in mapField.allMatches(_code(File(e.key))))
            m.group(1)!,
        };
        expect(
          actual,
          e.value,
          reason:
              '${e.key}：偏好的进程内缓存只有 PrefsCore 一份。视图类里新增 Map 字段 = '
              '又一份会过期的副本；要读就读 PrefsCore（按键订阅用 addKeyListener / '
              'prefProvider）。删掉了名单上的字段就同步删名单。',
        );
      }
    });

    test('AppModel 承载的镜像登记齐全：登记表与期望名单逐项相同', () {
      // 删掉一份镜像（= 切 Profile / 弹窗热复用后那份状态不再跟上）必须同时改这里，
      // 不会悄悄发生。新增一份：加枚举值 + AppModel._prefMirrorApply 的分支 + 这里一行。
      String row(AppPrefMirror m) =>
          '${m.mirrorName} | ${m.host.name} | '
          '${(m.causes.map((PrefsSnapshotCause c) => c.name).toList()..sort()).join(',')}';
      const String base =
          'backupRestore,crossProcess,profileSwitch,reload,settingsImport';
      expect(AppPrefMirror.values.map(row).toList(), <String>[
        'shell.navRailExpanded | everyProcess | $base',
        'anki.backendSelection | everyProcess | $base',
        'shortcuts.registry | everyProcess | $base',
        'dictionary.metadataFollowsProfile | everyProcess | profileSwitch',
        'workSession.mirrorMainProcess | popupProcessOnly | crossProcess',
        'localAudio.nativeLibraryHandle | popupProcessOnly | crossProcess',
        'fonts.appFontChains | mainProcessOnly | $base,workOverlay',
        'dictionary.lookupViewLoadSet | everyProcess | workOverlay',
      ]);
      // AppModel 两个进程入口都经登记表登记，推导函数是穷尽 switch（少一个编不过）。
      final String app = _code(File('lib/src/models/app_model.dart'));
      expect(
        '_registerPrefMirrors(dictionaryPopupProcess: '.allMatches(app).length,
        2,
      );
      expect(
        app.contains(
          'AppPrefMirrorApply _prefMirrorApply(AppPrefMirror mirror) => '
          'switch (mirror) {',
        ),
        isTrue,
      );
      // 登记点只有这几处：登记表、偏好仓库（统计日界 / 弹幕配置）、主题、服务端。
      final Map<String, int> registrations = _scan(
        RegExp(r'\.registerMirror\('),
      );
      expect(registrations, <String, int>{
        'lib/src/models/app_pref_mirrors.dart': 1,
        'lib/src/models/preferences_repository.dart': 1,
        'lib/src/models/theme_notifier.dart': 1,
        '../packages/fushi_server/lib/src/server_prefs.dart': 1,
      });
      final String repo = _code(
        File('lib/src/models/preferences_repository.dart'),
      );
      for (final String name in <String>[
        "name: 'stats.dayBoundary'",
        "name: 'video.danmakuConfig'",
      ]) {
        expect(repo.contains(name), isTrue, reason: name);
      }
    });

    test('「偏好整体换了一份」没有手写刷新名单', () {
      final String app = _code(File('lib/src/models/app_model.dart'));
      // 入口就是发事件这一步（偏好仓库自己的 refreshFromDb；AppModel 上的
      // refreshPrefCache / refreshPrefCacheIfChanged 转发已删，调用方直接用仓库）。
      final String prefsRepoSrc = _code(
        File('lib/src/models/preferences_repository.dart'),
      );
      expect(
        RegExp(
          r'Future<void> refreshFromDb\(\[\s*PrefsSnapshotCause cause = '
          r'PrefsSnapshotCause\.reload,\s*\]\) => _load\(cause\);',
        ).hasMatch(prefsRepoSrc),
        isTrue,
        reason:
            'refreshFromDb 只重载并发事件；从偏好派生的状态在 _registerPrefMirrors '
            '（或各自的消费方）登记成 PrefMirror，不要往这里加「还要刷新谁」。',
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
        'refreshPrefCache',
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
        vm.contains('refreshFromDb(PrefsSnapshotCause.profileSwitch)'),
        isTrue,
      );
      // 设置同步导入同一条路。
      expect(
        'prefsRepo.refreshFromDb(PrefsSnapshotCause.settingsImport)'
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

/// 守卫扫描面：app 的 `lib/` 与每个包的 `lib/`（键是相对 `fushi/` 的路径）。
List<String> _scanRoots() => <String>[
  'lib',
  for (final FileSystemEntity e in Directory('../packages').listSync())
    if (e is Directory && Directory('${e.path}/lib').existsSync())
      '${_rel(File(e.path))}/lib',
]..sort();

/// 扫描面里每个文件命中 [pattern] 的次数（只看代码，不看整行注释）。
Map<String, int> _scan(RegExp pattern) {
  final Map<String, int> hits = <String, int>{};
  for (final String root in _scanRoots()) {
    for (final File f in _dartFiles(root)) {
      final int n = pattern.allMatches(_code(f)).length;
      if (n > 0) hits[_rel(f)] = n;
    }
  }
  return hits;
}

/// `lib/` 里不带 select 的 `ref.watch(appProvider)`：F3 逐页迁移的**待迁清单**（文件 → 处数，
/// 只减不增）。迁一处：读偏好改 `ref.watch(prefProvider(<PrefKey>))`，读别的状态改
/// `appProvider.select(...)`，只要句柄改 `ref.read(appProvider)`；然后把这里的数字调低 / 删行。
/// `base_page.dart` 那一处是 `BasePageState.appModel`——继承它的页面全部迁完才能改成 read，
/// 放在最后。清空后本表删除，换成「禁止不带 select 的 watch」的 lint。
const Map<String, int> _kWholeAppModelWatches = <String, int>{
  'lib/popup_main.dart': 1,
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
  'lib/src/pages/implementations/srs/srs_history_page.dart': 1,
  'lib/src/pages/implementations/srs/srs_remote_review_page.dart': 1,
  'lib/src/pages/implementations/srs/srs_template_editor_page.dart': 2,
  'lib/src/pages/implementations/tag_filter_sheet.dart': 11,
  'lib/src/pages/implementations/torrent_settings_section.dart': 1,
  'lib/src/profile/profile_view_model.dart': 1,
  'lib/src/second_screen/panel/companion/companion_lookup_tab.dart': 1,
  'lib/src/second_screen/panel/companion_panel_app.dart': 1,
  'lib/src/second_screen/panel/game_stream_panel_app.dart': 1,
};
