import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/torrent_settings_section.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';
import '../helpers/memory_prefs.dart';
import '../support/fake_qb_connection_config_pref.dart';

// BUG-1858 守卫：设置页里**只有一条**输入框宽度规则——与普通设置行共用同一条
// 16px 左右基线，正文吃满剩下的宽度。
//
// 此前同一个设置分区里并存三种宽度：下载设置的输入框自己缩到 480，整段又收进
// 560（BUG-1084/BUG-1278 的居中限宽），而其余分类的设置行（`SettingsTextItem`）
// 照旧撑满 pane。用户 2026-08-25 实报「这里和别的输入框宽度不一样」并拍板统一成
// 撑满，两层限宽随之删除。本守卫钉住：内容容器与每一个输入框都吃满 pane 宽减去
// 两边各 16px，且左边缘落在同一条基线上。
class _TestAppModel extends AppModel {
  _TestAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  @override
  Locale get appLocale => const Locale('en', 'US');

  @override
  PackageInfo get packageInfo => PackageInfo(
    appName: 'Fushi',
    packageName: 'jp.fushi.test',
    version: '1.0.0',
    buildNumber: '1',
  );

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _TestAppModelPrefs
            ? prefsRepo
            : _TestAppModelPrefs(prefsRepo),
      );
}

/// [_TestAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _TestAppModelPrefs extends PreferencesRepository
    with FakeQbConnectionConfigPref {
  _TestAppModelPrefs(super.base) : super.sharing();

  // prefs 未初始化的裸 AppModel：把本组件 build 路径读到的两个 pref-backed
  // getter 换成常量默认（qb 未配置 → 桌面解析成内置引擎，字段最全）。
  @override
  QbConnectionConfig? get fakeQbConnectionConfig => null;
}

Future<Widget> _harness(
  WidgetTester tester, {
  required double paneWidth,
}) async {
  final FushiDatabase db = FushiDatabase.forTesting(
    DatabaseConnection(NativeDatabase.memory()),
  );
  final ThemeNotifier themeNotifier = ThemeNotifier(db, () => const TextTheme())
    ..loadFromPrefsSnapshot(<String, String>{
      'design_system': PrefCodec.encode('material'),
      'app_theme_key': PrefCodec.encode('system-theme'),
      'brightness_mode': PrefCodec.encode('system'),
      'custom_theme_seed': PrefCodec.encode(0xFF1F4959),
    });
  final AppModel appModel = _TestAppModel()..themeNotifier = themeNotifier;
  // 页面读模块可见性等偏好：生产只在初始化完成后可达，那时偏好已装载。
  await wireMemoryPrefs(appModel, tester: tester, db: db);
  addTearDown(() async {
    themeNotifier.dispose();
    await db.close();
  });

  return ProviderScope(
    overrides: <Override>[appProvider.overrideWith((Ref ref) => appModel)],
    child: MaterialApp(
      theme: ThemeData(
        useMaterial3: true,
        platform: TargetPlatform.android,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF386A58)),
      ),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: paneWidth,
            child: SingleChildScrollView(child: const TorrentSettingsSection()),
          ),
        ),
      ),
    ),
  );
}

const double _kRowInset = 16;

void main() {
  /// 一个 pane 宽度下的完整不变量：下载设置由真正的设置分组组成（2026-10 起，
  /// 不再是一整块缩进 16 的表单），内容容器吃满 pane；分组里每一行自己承接
  /// 16px 行内边距，于是每个输入框与分段控件都落在同一条 16px 基线上、宽度都是
  /// `paneWidth - 2 * 16`，开关行不越过内容容器右边界。
  Future<void> expectSingleBaseline(
    WidgetTester tester, {
    required double paneWidth,
  }) async {
    final double expectedWidth = paneWidth - 2 * _kRowInset;

    final Finder content = find.byKey(
      const ValueKey<String>('torrent-settings-content'),
    );
    expect(content, findsOneWidget);
    expect(
      tester.getSize(content).width,
      moreOrLessEquals(paneWidth, epsilon: 1.0),
      reason: 'BUG-1858: 正文吃满内容区，不再收进 560',
    );
    final double contentLeft = tester.getTopLeft(content).dx;
    // 行文字 / 控件的左基线：分组行的 16px 内边距（与普通设置行同一条）。
    final double rowBaseline = contentLeft + _kRowInset;

    // 下载引擎是一组单选卡：整组吃满正文，与分组卡同一条左边缘。
    final Finder backends = find.byKey(
      const ValueKey<String>('downloads.backend.embedded'),
    );
    expect(backends, findsOneWidget);
    expect(
      tester.getTopLeft(backends).dx,
      lessThanOrEqualTo(rowBaseline + 1),
      reason: 'BUG-1278: 单选卡不比设置行缩进更多',
    );

    final Finder switches = find.byType(AdaptiveSettingsSwitchRow);
    expect(switches, findsWidgets);
    for (final Element element in switches.evaluate()) {
      expect(
        tester.getSize(find.byWidget(element.widget)).width,
        lessThanOrEqualTo(paneWidth + 1),
        reason: '开关行不越过正文右边界',
      );
    }

    final Finder fields = find.byType(TextFormField);
    expect(
      fields,
      findsWidgets,
      reason: 'embedded backend must render its input fields',
    );
    final double right = contentLeft + paneWidth - _kRowInset;
    int fullWidth = 0;
    for (final Element element in fields.evaluate()) {
      // 2026-12-25 下载设置定稿：数字（端口 / 限速 / 连接数）是行尾同宽的短输入框，
      // 与开关共用右边界；网址、文件夹等文字输入框仍独占一行吃满。
      final Rect rect = tester.getRect(find.byWidget(element.widget));
      expect(
        rect.right,
        moreOrLessEquals(right, epsilon: 1.0),
        reason: 'BUG-1858: 输入框与开关 / 分段按钮共用同一条右边界',
      );
      if ((rect.width - kTorrentNumberFieldWidth).abs() <= 1) continue;
      fullWidth++;
      expect(
        rect.width,
        moreOrLessEquals(expectedWidth, epsilon: 1.0),
        reason: 'BUG-1858: 文字输入框吃满正文，不自设宽度',
      );
      expect(
        tester.getTopLeft(find.byWidget(element.widget)).dx,
        moreOrLessEquals(rowBaseline, epsilon: 1.0),
        reason: 'BUG-1278: 输入框与普通设置行同一条 16px 基线',
      );
    }
    expect(fullWidth, greaterThan(0), reason: 'Tracker 订阅地址必须是整行输入框');
    expect(tester.takeException(), isNull);
  }

  testWidgets('wide pane: one baseline, fields fill the content area', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(2600, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const double paneWidth = 2400;
    await tester.pumpWidget(await _harness(tester, paneWidth: paneWidth));
    await tester.pumpAndSettle();

    await expectSingleBaseline(tester, paneWidth: paneWidth);
  });

  testWidgets('narrow pane: same rule, no extra cap kicks in', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const double paneWidth = 400;
    await tester.pumpWidget(await _harness(tester, paneWidth: paneWidth));
    await tester.pumpAndSettle();

    await expectSingleBaseline(tester, paneWidth: paneWidth);
  });
}
