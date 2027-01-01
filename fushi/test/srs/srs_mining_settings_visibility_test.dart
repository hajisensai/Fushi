// 制卡设置：挖词目标 = Fushi 复习时，只作用于 Anki 发送链路的项（AnkiConnect、Anki
// 牌组 / 笔记类型、Lapis、批量制卡、跨设备中转、查重范围……）不显示也搜不到，
// 换成 Fushi 复习的牌组 / 笔记类型；目标切回 Anki 时一切照旧。切换即时生效。
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/anki_view_model.dart'
    show pendingMineCountProvider;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/platform/platform_providers.dart'
    show platformServicesProvider;
import 'package:fushi/src/pages/implementations/anki_settings_page.dart'
    show AnkiSectionRow;
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema_card_creation.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi/src/models/module_id.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';

class _TargetAppModel extends AppModel {
  _TargetAppModel({this.srsModuleOn = true}) : super(testPlatformServices()) {
    wireMemoryHost(this, _testHost);
  }

  final bool srsModuleOn;
  SrsMiningTarget _target = SrsMiningTarget.anki;

  @override
  ModuleVisibility get moduleVisibility =>
      ModuleVisibility(<ModuleId>{if (srsModuleOn) ModuleId.srs});

  void switchTo(SrsMiningTarget target) {
    _target = target;
    notifyListeners();
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _TargetAppModelPrefs
            ? prefsRepo
            : _TargetAppModelPrefs(prefsRepo, this),
      );
}

/// [_TargetAppModel] 覆写的偏好成员，其余读写落到当下接着的那份偏好上。
class _TargetAppModelPrefs extends PreferencesRepository {
  _TargetAppModelPrefs(super.base, this._app) : super.sharing();

  final _TargetAppModel _app;

  @override
  SrsMiningTarget get srsMiningTarget => _app._target;
}

/// 只作用于 Anki 的正文条目（目标 = Fushi 复习时必须不可见）。
const List<String> _ankiOnlyEntries = <String>[
  'card_creation.anki.profile',
  'card_creation.anki.fetch',
  'card_creation.anki.create_lapis',
  'card_creation.anki.batch_mining',
  'card_creation.anki.queue_undelivered_mines',
  'card_creation.anki.pending_mine_landing',
  'card_creation.anki.pending_mines',
  'card_creation.anki.deck',
  'card_creation.anki.note_type',
  'card_creation.anki.duplicate_scope',
  'card_creation.anki.backup_import',
];

/// 只作用于 Anki 的子页入口（目标 = Fushi 复习时必须不可见）。
const List<String> _ankiOnlyNavItems = <String>[
  'card_creation.connection.open',
  'card_creation.fields.open',
  'card_creation.lapis.open',
  'card_creation.maintenance.open',
];

/// 不依赖 Anki 连接状态、在 Anki 目标下恒可见的条目（判 Anki 侧「照旧」）。
const List<String> _ankiUnconditional = <String>[
  'card_creation.anki.profile',
  'card_creation.anki.fetch',
  'card_creation.anki.create_lapis',
  'card_creation.anki.batch_mining',
  'card_creation.anki.queue_undelivered_mines',
  'card_creation.anki.pending_mine_landing',
  'card_creation.anki.pending_mines',
];

/// SRS 制卡同样复用的卡片内容类设置：两种目标下都可见。
const List<String> _sharedEntries = <String>[
  'card_creation.anki.tags',
  'card_creation.anki.tag_include_hibiki',
  'card_creation.anki.tag_include_category',
  'card_creation.anki.tag_book_name',
  'card_creation.anki.tag_speech_subtitle',
  'card_creation.anki.speech_subtitle_tag',
];

const List<String> _srsEntries = <String>[
  'card_creation.srs.deck',
  'card_creation.srs.note_type',
  // 反馈 Rl00Di264R：复习目标的「后台制卡」。
  'card_creation.srs.background_mining',
];

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
late MemoryHost _testHost;

void main() {
  setUp(() async => _testHost = await openMemoryHost());
  TestWidgetsFlutterBinding.ensureInitialized();

  late SettingsDestination dest;
  setUpAll(() => dest = buildCardCreationDestination());

  SettingsBodySearchEntry entry(String id) => dest.bodySearchEntries
      .singleWhere((SettingsBodySearchEntry e) => e.id == id);

  /// schema 声明项（子页入口与 [SettingsItem]）是否可见：所在分组与项本身都可见。
  bool navVisible(SettingsContext c, String id) {
    for (final SettingsSection s in dest.sections) {
      for (final SettingsItem i in s.items) {
        if (i.id == id) return s.isVisible(c) && i.isVisible(c);
      }
    }
    throw StateError('no nav item $id');
  }

  testWidgets('目标 = Fushi 复习时 Anki 专属项隐藏，切回 Anki 即时恢复', (
    WidgetTester tester,
  ) async {
    final _TargetAppModel app = _TargetAppModel();
    late SettingsContext ctx;
    int builds = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
        child: Consumer(
          builder: (BuildContext context, WidgetRef ref, Widget? _) {
            builds++;
            // 与 BasePage.appModel 一样 watch appProvider：目标一改宿主就重建。
            ref.watch(appProvider);
            ctx = SettingsContext(
              context: context,
              ref: ref,
              readerSource: ReaderFushiSource.instance,
              refresh: () {},
            );
            return const SizedBox();
          },
        ),
      ),
    );

    // Anki 目标：Anki 侧照旧，SRS 两行不出现。
    for (final String id in _ankiUnconditional) {
      expect(entry(id).isVisible(ctx), isTrue, reason: id);
    }
    expect(navVisible(ctx, 'card_creation.connection.open'), isTrue);
    for (final String id in _srsEntries) {
      expect(entry(id).isVisible(ctx), isFalse, reason: id);
    }
    expect(navVisible(ctx, 'card_creation.srs.auto_reposition'), isFalse);
    for (final String id in _sharedEntries) {
      expect(entry(id).isVisible(ctx), isTrue, reason: id);
    }

    // 切到 Fushi 复习：宿主即时重建，Anki 专属项全部隐藏。
    final int before = builds;
    app.switchTo(SrsMiningTarget.srs);
    await tester.pump();
    expect(builds, greaterThan(before), reason: '目标切换后设置页要即时刷新');
    for (final String id in _ankiOnlyEntries) {
      expect(entry(id).isVisible(ctx), isFalse, reason: id);
    }
    for (final String id in _ankiOnlyNavItems) {
      expect(navVisible(ctx, id), isFalse, reason: id);
    }
    for (final String id in <String>[
      ..._srsEntries,
      ..._sharedEntries,
      'card_creation.anki.srs_mining_target',
      // SRS 制卡同样读它们；不再要求 Anki 已连上。
      'card_creation.anki.allow_duplicates',
      'card_creation.anki.compact_glossaries',
      'card_creation.anki.overwrite_scope',
      // 新卡按词频重排：复习层自己读写新卡位置，挪进「Fushi 复习」分组。
      'card_creation.anki.reposition',
    ]) {
      expect(entry(id).isVisible(ctx), isTrue, reason: id);
    }
    // 卡型：两种挖词目标都生效（复习按内置 / 自建类型的开关字段设）。它是 schema 声明项
    // （cardCreationCardTypeItem），不是正文搜索条目，按分组里的项判可见。
    expect(navVisible(ctx, 'card_creation.anki.card_type'), isTrue);
    expect(navVisible(ctx, 'card_creation.srs.auto_reposition'), isTrue);
    // Anki 的「制卡后自动重排」不管复习的卡：复习有自己的开关。
    expect(entry('card_creation.anki.reposition_auto').isVisible(ctx), isFalse);
    expect(navVisible(ctx, 'card_creation.media.open'), isTrue);

    // 切回 Anki：恢复。
    app.switchTo(SrsMiningTarget.anki);
    await tester.pump();
    for (final String id in _ankiUnconditional) {
      expect(entry(id).isVisible(ctx), isTrue, reason: id);
    }
    expect(navVisible(ctx, 'card_creation.connection.open'), isTrue);
    for (final String id in _srsEntries) {
      expect(entry(id).isVisible(ctx), isFalse, reason: id);
    }
    expect(navVisible(ctx, 'card_creation.srs.auto_reposition'), isFalse);
  });

  testWidgets('复习模块关着：目标偏好即使是 Fushi 复习也不影响 Anki 项', (
    WidgetTester tester,
  ) async {
    final _TargetAppModel app = _TargetAppModel(srsModuleOn: false)
      ..switchTo(SrsMiningTarget.srs);
    late SettingsContext ctx;
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
        child: Consumer(
          builder: (BuildContext context, WidgetRef ref, Widget? _) {
            ctx = SettingsContext(
              context: context,
              ref: ref,
              readerSource: ReaderFushiSource.instance,
              refresh: () {},
            );
            return const SizedBox();
          },
        ),
      ),
    );
    for (final String id in _ankiUnconditional) {
      expect(entry(id).isVisible(ctx), isTrue, reason: id);
    }
    for (final String id in _srsEntries) {
      expect(entry(id).isVisible(ctx), isFalse, reason: id);
    }
    expect(navVisible(ctx, 'card_creation.srs.auto_reposition'), isFalse);
  });

  // #ZWr6B6u_RM：空的「待发卡片」行不能以零尺寸行混进分段分组当组尾——入不入列由
  // 分组按张数决定。
  for (final int pending in <int>[0, 3]) {
    testWidgets('待发卡片行只在会用到 / 有卡时入列（pending=$pending）', (
      WidgetTester tester,
    ) async {
      final _TargetAppModel app = _TargetAppModel();
      late SettingsContext ctx;
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appProvider.overrideWith((Ref ref) => app),
            platformServicesProvider.overrideWithValue(testPlatformServices()),
            pendingMineCountProvider.overrideWith(
              (Ref ref) => Stream<int>.value(pending),
            ),
          ],
          child: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? _) {
              ref.watch(pendingMineCountProvider);
              ctx = SettingsContext(
                context: context,
                ref: ref,
                readerSource: ReaderFushiSource.instance,
                refresh: () {},
              );
              return const SizedBox();
            },
          ),
        ),
      );
      await tester.pump();
      final List<AnkiSectionRow> rows = ankiDeliveryRowsFor(ctx);
      // 默认批量制卡与「连不上时暂存」都关着：只有队列里真有卡才露出。
      expect(rows.contains(AnkiSectionRow.pendingMines), pending > 0);
      expect(
        rows.last,
        pending > 0
            ? AnkiSectionRow.pendingMines
            : AnkiSectionRow.pendingLanding,
        reason: '分组末行必须是真画出来的那一行',
      );
    });
  }
}
