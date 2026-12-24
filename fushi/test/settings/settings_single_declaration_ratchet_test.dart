// tests-for-changes: fushi/lib/**

import 'dart:convert';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/settings_flow_ops.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_schema.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/settings_destination_body_scan.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';
import '../helpers/source_guard.dart';
import '../helpers/test_platform_services.dart';

/// 架构重构 O3「设置项只声明一次」的棘轮（审计发现
/// settings-body-escape-hatch-dual-declaration）。
///
/// 设置项的唯一声明形式是 schema item（`settings_schema_<域>.dart`）：设置页、
/// 设置搜索、`fushi_cli config`、伴屏都从同一棵树派生。还没迁完的旧形态只减不增
/// ——每迁完一页就把它从下面对应的清单里删掉（清单与现状必须**相等**：多了是新增
/// 旁路，少了是迁完没收紧棘轮）。
///
/// 计数不看文件名、不看字面写法（换文件名、tear-off、经 helper 透传都绕不过去）：
/// - 运行期：遍历 [buildSettingsSchema] 整棵树（含子页），按「分类 / 打开子页的
///   行 id 链」收集带 `body` 与 `bodySearchEntries` 的页；[buildCtlBodyPages] 的
///   页与条目数；`settings_flow_ops.dart` 登记表的每个拥有者与它的条目 id；流程
///   入口里带值读写（`cliValue`）的条目。
/// - 结构：lib/ 下全部 `CtlBodyPage(` 构造点；构造 `SettingsDestination` 的每种语法
///   入口（直接 / 命名构造、类体内 `: this(…)` 重定向、子类 `: super(…)`）上的
///   `body:` / `bodySearchEntries:` 实参，与 `withReplacedBody` 的每处调用和
///   tear-off（覆盖 schema 树之外独立推入的页与给现成 destination 换正文的写法），
///   按语法树认（settings_destination_body_scan.dart）；只有类自己的
///   `withReplacedBody` 方法体不算，类体里别的构造照数。
///
/// 剩余迁移登记在 BUG-5664。
void main() {
  late SettingsContext settings;

  Future<void> captureContext(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appProvider.overrideWith(
            (Ref ref) => AppModel(testPlatformServices()),
          ),
        ],
        child: MaterialApp(
          home: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? _) {
              settings = SettingsContext(
                context: context,
                ref: ref,
                readerSource: ReaderFushiSource.instance,
                refresh: () {},
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
  }

  /// schema 树里的每一页（键：分类 id，子页再接打开它的行 id 链）。
  Map<String, SettingsDestination> schemaPages() {
    final Map<String, SettingsDestination> pages =
        <String, SettingsDestination>{};
    void walk(SettingsDestination page, String key, int depth) {
      pages[key] = page;
      for (final SettingsSection section in page.sections) {
        for (final SettingsItem item in section.items) {
          final SettingsDestination Function()? subPage = item.subPage;
          if (subPage != null && depth < 3) {
            walk(subPage(), '$key/${item.id}', depth + 1);
          }
        }
      }
    }

    for (final SettingsDestination page in buildSettingsSchema(settings)) {
      walk(page, page.id.name, 0);
    }
    return pages;
  }

  String dump(Object value) =>
      const JsonEncoder.withIndent('  ').convert(value);

  testWidgets('schema 树里的 body 逃生口页只减不增', (WidgetTester tester) async {
    await captureContext(tester);
    final Set<String> actual = <String>{
      for (final MapEntry<String, SettingsDestination> e
          in schemaPages().entries)
        if (e.value.body != null) e.key,
    };
    expect(
      actual,
      _schemaBodyPages,
      reason: '$_shrinkHint\n现状：${dump(actual.toList()..sort())}',
    );
  });

  testWidgets('schema 树里的 bodySearchEntries 手工搜索登记只减不增', (
    WidgetTester tester,
  ) async {
    await captureContext(tester);
    final Map<String, int> actual = <String, int>{
      for (final MapEntry<String, SettingsDestination> e
          in schemaPages().entries)
        if (e.value.bodySearchEntries.isNotEmpty)
          e.key: e.value.bodySearchEntries.length,
    };
    expect(
      actual,
      _schemaBodySearchEntries,
      reason: '$_shrinkHint\n现状：${dump(actual)}',
    );
  });

  test('CtlBodyPage 的页与条目数只减不增', () {
    final Map<String, int> actual = <String, int>{
      for (final CtlBodyPage page in buildCtlBodyPages())
        page.breadcrumb: page.items.length,
    };
    expect(actual, _ctlBodyPages, reason: '$_shrinkHint\n现状：${dump(actual)}');
  });

  test('流程入口登记表与清单相等（新增入口必须显式改清单）', () {
    final Map<String, List<String>> actual = <String, List<String>>{
      for (final String owner in settingsFlowOpRowOwners)
        owner: <String>[
          for (final SettingsItem op in settingsRowFlowOps(owner)) op.id,
        ],
      for (final SettingsDestinationId owner in settingsFlowOpPageOwners)
        'page:${owner.name}': <String>[
          for (final SettingsItem op in settingsPageFlowOps(owner)) op.id,
        ],
    };
    expect(
      actual,
      _flowOps,
      reason:
          '流程入口只放对话框 / 编辑页 / 数据视图里的操作；能画成设置行的值'
          '写成 schema 行。确属流程入口再改本清单。\n现状：${dump(actual)}',
    );
  });

  test('流程入口不声明值读写（值归拥有者行，cliValue 只许白名单）', () {
    final Set<String> actual = <String>{
      for (final String owner in settingsFlowOpRowOwners)
        for (final SettingsItem op in settingsRowFlowOps(owner))
          if (op.cliValue != null) op.id,
      for (final SettingsDestinationId owner in settingsFlowOpPageOwners)
        for (final SettingsItem op in settingsPageFlowOps(owner))
          if (op.cliValue != null) op.id,
    };
    expect(
      actual,
      _flowOpValueWhitelist,
      reason:
          '能画成设置行的值在拥有者行上声明（SettingsNavigationItem / '
          'SettingsCustomItem 的 cliValue，选择器回调与 write 调同一个写入函数），'
          '不在流程入口里另写一份。白名单只收对话框 / 编辑器内部、行树里没有对应'
          '行的值。\n现状：${dump(actual.toList()..sort())}',
    );
  });

  test('lib/ 下 CtlBodyPage 构造点只减不增（不限文件名）', () {
    final Map<String, int> actual = <String, int>{};
    for (final SourceFile f in dartSourcesUnder('lib')) {
      final int n = identifierCall('CtlBodyPage').allMatches(f.masked).length;
      if (n > 0) actual[f.path.replaceFirst('lib/src/', '')] = n;
    }
    expect(
      actual,
      _ctlBodyPageCalls,
      reason: '$_shrinkHint\n现状：${dump(actual)}',
    );
  });

  group('结构判据自检（settings_destination_body_scan）', () {
    int bodies(String src) => settingsDestinationBodyArgCount(src, 'body');
    test('直接构造、const、命名构造器、withReplacedBody 换正文都数', () {
      expect(
        bodies('final d = SettingsDestination(id: x, body: (c) => w);'),
        1,
      );
      expect(bodies('const d = SettingsDestination(id: x, body: f);'), 1);
      expect(bodies('final d = SettingsDestination.page(id: x, body: f);'), 1);
      expect(bodies('final d = base.withReplacedBody((c) => w);'), 1);
      // 别的类的 copyWith(body: …) 不是设置逃生口（如反馈线程换正文）。
      expect(bodies('final t = thread.copyWith(seenAt: s, body: b);'), 0);
      expect(
        settingsDestinationBodyArgCount(
          'final d = SettingsDestination(bodySearchEntries: e, body: f);',
          'bodySearchEntries',
        ),
        1,
      );
    });
    test('只有类自己的 withReplacedBody 方法体不数；注释、字符串、别的调用不数', () {
      expect(
        bodies('''
class SettingsDestination {
  SettingsDestination withReplacedBody(Object body) =>
      SettingsDestination(id: id, body: body);
}
'''),
        0,
      );
      expect(
        bodies('// SettingsDestination(body: f)\nfinal s = "body: f";'),
        0,
      );
      expect(bodies('final p = Page(body: f);'), 0);
    });
    test('类体里另写转交 body 的副本方法照数（豁免不覆盖整个类体）', () {
      expect(
        bodies('''
class SettingsDestination {
  SettingsDestination withReplacedBody(Object body) =>
      SettingsDestination(id: id, body: body);
  SettingsDestination copyWith({Object? body}) =>
      SettingsDestination(id: id, body: body ?? this.body);
}
'''),
        1,
      );
      expect(
        bodies('''
class SettingsDestination {
  factory SettingsDestination.page(Object b) =>
      SettingsDestination(id: id, body: b);
  static final SettingsDestination empty = SettingsDestination(body: f);
}
'''),
        2,
      );
      // 别的类里同名方法不豁免。
      expect(
        bodies('''
class Other {
  SettingsDestination withReplacedBody(Object body) =>
      SettingsDestination(id: id, body: body);
}
'''),
        1,
      );
    });
    test('类体内 : this(…) 重定向构造、子类 : super(…) 都数', () {
      const String redirecting = '''
class SettingsDestination {
  const SettingsDestination({Object? id, Object? body, Object? bodySearchEntries});
  const SettingsDestination.quick(Object id)
      : this(id: id, body: _quickBody, bodySearchEntries: _e);
}
final d = SettingsDestination.quick(1);
''';
      expect(bodies(redirecting), 1);
      expect(
        settingsDestinationBodyArgCount(redirecting, 'bodySearchEntries'),
        1,
      );
      expect(
        bodies('''
class QuickDest extends SettingsDestination {
  const QuickDest() : super(id: x, body: _b, bodySearchEntries: _e);
}
'''),
        1,
      );
      // 别的类的重定向 / super 不数。
      expect(
        bodies('''
class Other extends Base {
  Other.a() : this(body: f);
  Other() : super(body: f);
}
'''),
        0,
      );
    });
    test('withReplacedBody 的 tear-off 也数；文档注释引用不数', () {
      expect(bodies('final swap = base.withReplacedBody; swap((c) => w);'), 1);
      expect(bodies('final swap = make().withReplacedBody;'), 1);
      expect(bodies('final swap = a.b.withReplacedBody;'), 1);
      expect(
        bodies('''
/// 见 [SettingsDestination.withReplacedBody]。
void f() {}
'''),
        0,
      );
    });
    test('别的类体内构造 SettingsDestination 照数（豁免只认类名本身）', () {
      expect(
        bodies('''
class Other {
  SettingsDestination make() => SettingsDestination(id: id, body: f);
}
'''),
        1,
      );
    });
  });

  test(
    'SettingsDestination 的 body / bodySearchEntries 实参只减不增（含 schema 外独立页）',
    () {
      Map<String, int> count(String label) {
        final Map<String, int> actual = <String, int>{};
        for (final SourceFile f in dartSourcesUnder('lib')) {
          final int n = settingsDestinationBodyArgCount(f.text, label);
          if (n > 0) actual[f.path.replaceFirst('lib/src/', '')] = n;
        }
        return actual;
      }

      final Map<String, int> body = count('body');
      final Map<String, int> entries = count('bodySearchEntries');
      expect(
        body,
        _destinationBodyArgs,
        reason: '$_shrinkHint\n现状：${dump(body)}',
      );
      expect(
        entries,
        _destinationBodySearchArgs,
        reason: '$_shrinkHint\n现状：${dump(entries)}',
      );
    },
  );

  test('settings/ 之外手搭 AdaptiveSettingsSection 的文件只减不增', () {
    final Set<String> actual = <String>{
      for (final SourceFile f in dartSourcesUnder('lib/src'))
        if (!f.path.startsWith('lib/src/settings/') &&
            !f.path.endsWith('utils/components/settings_shared.dart') &&
            containsIdentifierCall(f.masked, 'AdaptiveSettingsSection'))
          f.path.replaceFirst('lib/src/', ''),
    };
    expect(
      actual
          .difference(_schemaDerivedSettingsViews)
          .difference(_actionOnlySections),
      _handBuiltSettingsSections,
      reason: _shrinkHint,
    );
  });

  test('按 schema 树派生的设置视图：行只从 fushiSettingsTree 的节点生成', () {
    // 组合编辑页 / 作品生效值表不声明设置项：逐个叶子取 schema 树（`fushiSettingsTree`）
    // 的节点画值，分组用 AdaptiveSettingsSection 只是外观。它们不是逃生口，所以不进
    // [_handBuiltSettingsSections]；这里核对它们确实按树派生，不再派生就该回到上面的清单。
    for (final String path in _schemaDerivedSettingsViews) {
      final SourceFile f = dartSourcesUnder(
        'lib/src',
      ).firstWhere((SourceFile s) => s.path == 'lib/src/$path');
      expect(
        containsIdentifierCall(f.masked, 'AdaptiveSettingsSection'),
        isTrue,
        reason: '$path 不再手搭分组：从 _schemaDerivedSettingsViews 删掉',
      );
      expect(
        f.maskedCode.contains('fushiSettingsTree'),
        isTrue,
        reason: '$path 的行要从 fushiSettingsTree 派生',
      );
    }
  });

  test('只有动作与任务状态的分组：没有带值的控件', () {
    // 这些分组不声明设置项（没有值可读写、可搜索、可经 CLI 改），只借 AdaptiveSettingsSection 的外观放动作行
    // 与任务进度，schema 里没有对应的声明可迁。按「只许出现这几个公共组件」核对，不列禁用清单：加进任何带值的
    // 行 / 控件（开关、分段、选择、滑块、输入框……，含以后新增的）都会红，那一项要写进 schema。
    const Set<String> allowed = <String>{
      'AdaptiveSettingsSection',
      'AdaptiveSettingsRow',
      'AdaptiveSettingsNavigationRow',
      'FushiAnimatedSize',
      'FushiIconButton',
      'FushiInlineNotice',
      'FushiLinearProgressIndicator',
      // 不是组件：图标、动效时长与提示级别的取值。
      'FushiIcons',
      'FushiMotion',
      'FushiNoticeSeverity',
    };
    for (final String path in _actionOnlySections) {
      final CompilationUnit unit = dartSourcesUnder(
        'lib/src',
      ).firstWhere((SourceFile s) => s.path == 'lib/src/$path').unit;
      final Set<String> shared = <String>{
        ...identifiersIn(unit),
        for (final NamedType t in nodesOf<NamedType>(unit)) t.name.lexeme,
      }.where(_isSharedComponentName).toSet();
      expect(
        shared,
        contains('AdaptiveSettingsSection'),
        reason: '$path 不再手搭分组：从 _actionOnlySections 删掉',
      );
      expect(
        shared.difference(allowed),
        isEmpty,
        reason: '$path 里有带值的控件或没认过的组件：设置项写进 schema',
      );
    }
  });
}

const String _shrinkHint =
    '设置项只在 schema 里声明一次（架构重构 O3）：不要新增逃生口；迁完一页就从本'
    '守卫的清单里删掉它。';

/// schema 树里带 `body` 逃生口的页（键：分类，子页接打开它的行 id）。
const Set<String> _schemaBodyPages = <String>{
  'ai',
  'cardCreation',
  'cardCreation/card_creation.connection.open',
  'cardCreation/card_creation.fields.open',
  'cardCreation/card_creation.lapis.open',
  'cardCreation/card_creation.maintenance.open',
  'downloads',
  'downloads/downloads.advanced',
  'downloads/downloads.connection',
  'downloads/downloads.routing',
  'downloads/downloads.trackers',
  'manga/manga.ocr',
  'manga/manga.panel_model',
  'mediaTracking',
  'models/listening.asr_models',
  'models/models.ocr',
  'models/storage.ocr_models',
  'music/music.equalizer',
  'music/music.lyrics/music.lyrics_providers',
  'profiles',
  'services/services.alist_sites',
  'services/services.audiobookshelf_servers',
  'services/services.bt_sites',
  'services/services.discovery_sources',
  'services/services.jimaku',
  'services/services.kavita_servers',
  'services/services.media_server.jellyfin',
  'services/services.media_server.plex',
  'services/services.music_servers',
  'services/services.opds_servers',
  'services/services.opensubtitles',
  'services/services.subdl',
  'services/services.torznab',
  'storage',
};

/// schema 树里带手工 `bodySearchEntries` 的页 → 条目数。
const Map<String, int> _schemaBodySearchEntries = <String, int>{
  'ai': 2,
  // 31：#5054 加了「Anki 应用」行（card_creation.anki.app），Anki 分组仍是手搭 body。
  'cardCreation': 31,
  'cardCreation/card_creation.connection.open': 9,
  'cardCreation/card_creation.fields.open': 1,
  'cardCreation/card_creation.lapis.open': 6,
  'cardCreation/card_creation.maintenance.open': 4,
  'downloads': 9,
  'downloads/downloads.advanced': 18,
  'downloads/downloads.connection': 3,
  'downloads/downloads.routing': 2,
  'downloads/downloads.trackers': 2,
  'mediaTracking': 2,
  'music/music.equalizer': 11,
  'services/services.jimaku': 1,
  'services/services.music_servers': 2,
  'services/services.opensubtitles': 5,
  'services/services.subdl': 1,
  'storage': 4,
};

/// [buildCtlBodyPages] 的页（面包屑，测试语言英文）→ 条目数。
const Map<String, int> _ctlBodyPages = <String, int>{
  'Card creation › Anki › Anki': 8,
  'Card creation › Anki › AnkiConnect': 9,
  'Card creation › Anki › Deck': 14,
  'Card creation › Anki › Default tags': 6,
  'Card creation › Anki › Lapis card style': 9,
  'Card creation › Anki › Anki media storage optimization': 4,
  'Card creation › Anki › Field mappings': 3,
  'Anki sync (no Anki needed)': 7,
  'Downloads': 13,
  'Downloads › External qBittorrent': 4,
  'Downloads › Tracker subscription': 3,
  'Downloads › Engine and seeding': 18,
  'Online services › Jimaku': 2,
  'Online services › OpenSubtitles': 7,
  'Online services › SubDL': 2,
  'Online services › BT sites': 1,
  'Online services › Torznab indexers': 1,
  'Downloads › Completed downloads': 3,
  'Music › Audio effects': 23,
};

/// 流程入口登记表：拥有者行 id（分类写 `page:<id>`）→ 条目 id。
const Map<String, List<String>> _flowOps = <String, List<String>>{
  'system.check_update_now': <String>[
    'system.update.download',
    'system.update.cancel',
    'system.update.install',
  ],
  'sync.compare': <String>['sync.compare_apply'],
  'lookup.audio_sources': <String>[
    'lookup.audio_sources.items',
    'lookup.audio_sources.reset',
    'lookup.audio_sources.local_sources',
  ],
  'video.player.shaders': <String>[
    'video.player.shader_tier',
    'video.player.mpv_shader_dir',
    'video.player.shader_discover',
  ],
  'appearance.app_icon.cli.icon': <String>[
    'appearance.app_icon.cli.set_custom',
  ],
  'appearance.theme': <String>['appearance.custom_themes.cli.themes'],
  'appearance.font_catalog': <String>[
    'appearance.font_catalog.cli.fonts',
    'appearance.font_catalog.cli.target.appUi',
    'appearance.font_catalog.cli.target.body',
    'appearance.font_catalog.cli.target.dictionary',
    'appearance.font_catalog.cli.target.videoSubtitle',
    'appearance.font_catalog.cli.target.gameLookup',
    'appearance.font_catalog.cli.target.floatingLyric',
    'appearance.font_catalog.cli.target.srsCard',
    'appearance.font_catalog.cli.download',
    'appearance.font_catalog.cli.recommended',
    'appearance.font_catalog.cli.system_fonts',
  ],
  'appearance.content_language': <String>['library.content_language.cli.item'],
  'lookup.ime_language': <String>['lookup.ime_language.cli.check'],
  'lookup.custom_css': <String>['lookup.custom_css.cli.visual_rules'],
  'local_services.browser_extension': <String>[
    'lookup.browser_extension.cli.status',
    'lookup.browser_extension.cli.prepare',
    'lookup.browser_extension.cli.verify',
    'lookup.browser_extension.cli.open_test_page',
    'lookup.browser_extension.cli.open_extensions_page',
  ],
  'services.media_server.plex': <String>['services.media_server.plex.sign_in'],
  'services.discovery_sources': <String>[
    'services.discovery_sources.cli.sources',
  ],
  'services.opds_servers': <String>[
    'services.opds_servers.cli.servers',
    'services.opds_servers.cli.test',
  ],
  'services.alist_sites': <String>[
    'services.alist_sites.cli.sites',
    'services.alist_sites.cli.test',
  ],
  'services.audiobookshelf_servers': <String>[
    'services.audiobookshelf_servers.cli.servers',
    'services.audiobookshelf_servers.cli.sign_in',
    'services.audiobookshelf_servers.cli.sign_out',
    'services.audiobookshelf_servers.cli.test',
  ],
  'page:storage': <String>[
    'storage.cli.categories',
    'storage.cli.entries',
    'storage.cli.bundled',
  ],
  'page:mediaTracking': <String>[
    'media_tracking.cli.status',
    'media_tracking.cli.connect',
    'media_tracking.cli.sync_now',
    'media_tracking.cli.search',
    'media_tracking.cli.local_targets',
    'media_tracking.cli.mappings',
  ],
};

/// 流程入口里允许的值读写：只收对话框 / 编辑器内部、行树里没有对应行的值。
/// - 着色器管理视图里的画质档位与 mpv 着色器目录（播放页与设置共用的自绘面板）；
/// - 字体库编辑页里各用途的字体链（列表编辑器里的拖排结果）。
const Set<String> _flowOpValueWhitelist = <String>{
  'appearance.font_catalog.cli.target.appUi',
  'appearance.font_catalog.cli.target.body',
  'appearance.font_catalog.cli.target.dictionary',
  'appearance.font_catalog.cli.target.floatingLyric',
  'appearance.font_catalog.cli.target.gameLookup',
  'appearance.font_catalog.cli.target.srsCard',
  'appearance.font_catalog.cli.target.videoSubtitle',
  'video.player.mpv_shader_dir',
  'video.player.shader_tier',
};

/// lib/ 下 `CtlBodyPage(` 构造点（含类本身的构造器声明）。
const Map<String, int> _ctlBodyPageCalls = <String, int>{
  'ops/ctl_settings_body_anki.dart': 7,
  'ops/ctl_settings_body_anki_sync.dart': 1,
  'ops/ctl_settings_body_bt_sites.dart': 1,
  'ops/ctl_settings_body_download_resources.dart': 2,
  'ops/ctl_settings_body_downloads.dart': 4,
  'ops/ctl_settings_body_items.dart': 1,
  'ops/ctl_settings_body_music_effects.dart': 1,
  'ops/ctl_settings_body_video_providers.dart': 3,
};

/// 以 `SettingsDestination(` 实参身份出现的 `body:`（含 schema 树外独立推入的
/// 页；经 helper 透传的由上面的运行期清单逐页计）。
const Map<String, int> _destinationBodyArgs = <String, int>{
  'media/video/video_quick_settings_sheet.dart': 1,
  'pages/implementations/bt_site_settings_route.dart': 1,
  'pages/implementations/shortcut_settings_page.dart': 1,
  'pages/implementations/web_browser/web_browser_settings_page.dart': 1,
  'settings/settings_schema_ai.dart': 1,
  'settings/settings_schema_card_creation.dart': 2,
  'settings/settings_schema_downloads.dart': 3,
  'settings/settings_schema_manga.dart': 1,
  'settings/settings_schema_manga_ocr.dart': 1,
  'settings/settings_schema_models.dart': 2,
  'settings/settings_schema_music.dart': 1,
  'settings/settings_schema_music_lyrics.dart': 1,
  'settings/settings_schema_profiles.dart': 1,
  'settings/settings_schema_services.dart': 4,
  'settings/settings_schema_storage.dart': 1,
  'settings/settings_schema_tracking.dart': 1,
};

/// 以 `SettingsDestination(` 实参身份出现的 `bodySearchEntries:`。
const Map<String, int> _destinationBodySearchArgs = <String, int>{
  'settings/settings_schema_ai.dart': 1,
  'settings/settings_schema_card_creation.dart': 2,
  'settings/settings_schema_downloads.dart': 3,
  'settings/settings_schema_music.dart': 1,
  'settings/settings_schema_services.dart': 2,
  'settings/settings_schema_storage.dart': 1,
  'settings/settings_schema_tracking.dart': 1,
};

/// 按 schema 树派生行的设置视图（不声明设置项，见上面的测试）。
const Set<String> _schemaDerivedSettingsViews = <String>{
  'pages/implementations/combo_editor_page.dart',
  'profile/combo/work_combo_panel.dart',
};

/// 设计系统公共组件（`utils/components/`、`utils/adaptive/`）的名字：`Adaptive…` / `adaptive…` / `Fushi…`。
bool _isSharedComponentName(String name) =>
    name.startsWith('Adaptive') ||
    name.startsWith('adaptive') ||
    name.startsWith('Fushi');

/// 只有动作与任务状态、不声明设置项的分组（见上面的测试）。
const Set<String> _actionOnlySections = <String>{
  // 复习库安全重建（拍板 pr5320-ask2）：开始 / 取消 / 跟过去 / 换回，和进度、结果。
  'pages/implementations/srs/srs_rebuild_section.dart',
};

const Set<String> _handBuiltSettingsSections = <String>{
  'anki/sync_client/anki_sync_client_section.dart',
  // galgame 台词窗「样式方案」页（拍板台 OX0GaMWn7M）：列的是方案簿里的方案（启用 / 改名 /
  // 删除 / 把当前样式存成新方案），不是偏好行；各样式项本身仍在 schema（设置 › 游戏）里声明。
  'lookup/gal_hook_text_style_presets_page.dart',
  'lookup/gal_line_tts_settings_page.dart',
  'lookup/gal_line_tts_voice_overrides_page.dart',
  'media/audiobook/asr_transcribe_sheet.dart',
  // #5049 有声书文件顺序分段、#5060 M4B 导出分段：都嵌在有声书导入 / 制作台里，不是设置页。
  'media/audiobook/audiobook_file_order_section.dart',
  'media/audiobook/audiobook_import_dialog.dart',
  'media/audiobook/book_import_dialog.dart',
  'media/audiobook/reader_quick_settings_sheet.dart',
  'media/audiobook/tts/cast/cast_substitutions_page.dart',
  'media/audiobook/tts/gpt_sovits_local_page.dart',
  'media/audiobook/tts/irodori_local_page.dart',
  'media/audiobook/tts/irodori_voice_pack_page.dart',
  'media/audiobook/tts/studio/audiobook_m4b_export_section.dart',
  'media/audiobook/tts/studio/tts_cast_lines_page.dart',
  'media/audiobook/tts/studio/tts_studio_page.dart',
  'media/audiobook/tts/studio/tts_studio_rate_limit_panel.dart',
  'media/audiobook/tts/studio/tts_unvoiced_page.dart',
  'media/audiobook/tts/tts_text_rules_page.dart',
  'media/audiobook/tts/tts_voice_list_layout.dart',
  'media/audiobook/tts/tts_voice_settings_page.dart',
  'media/audiobook/tts/voicevox_local_page.dart',
  'media/import/apple/apple_import_layout.dart',
  'media/import/apple/apple_import_sources.dart',
  'media/import/import_dialog_blocks.dart',
  'media/manga/audio/manga_audio_script_page.dart',
  'media/manga/audio/manga_audio_studio_page.dart',
  'media/manga/audio/manga_audio_workbench_page.dart',
  'media/manga/discovery/apple/apple_manga_discovery.part.dart',
  'media/manga/reader/manga_reader_settings_panel_kit.dart',
  // 有声漫画包 / 有声书包的导出导入页共用的分组（从 manga_audio_package_page 抽出）。
  'media/package/media_package_page_parts.dart',
  'media/tracking/media_tracking_settings_body.dart',
  'media/tracking/plugin/tracking_plugins_section.dart',
  'media/tracking/tracking_sites_section.dart',
  'media/video/metadata/video_metadata_lock_dialog.dart',
  'media/video/video_web_playback_mode_panel.dart',
  'pages/implementations/ai_provider_settings_section.dart',
  'pages/implementations/ai_web_knowledge_sites_section.dart',
  'pages/implementations/anki_settings_page.dart',
  'pages/implementations/browse_page.dart',
  'pages/implementations/custom_fonts_page.dart',
  'pages/implementations/custom_theme_page.dart',
  'pages/implementations/dictionary_dialog_page.dart',
  'pages/implementations/dictionary_manager_panels.dart',
  'pages/implementations/discovery/apple/apple_media_discovery.part.dart',
  'pages/implementations/discovery/apple/apple_video_discovery.part.dart',
  'pages/implementations/download_location_section.dart',
  'pages/implementations/free_software_statement_page.dart',
  'pages/implementations/galgame_mining_overrides_section.dart',
  'pages/implementations/highlight_style_page.dart',
  'pages/implementations/library_filter_panel.dart',
  'pages/implementations/manual_download_task_dialog.dart',
  'pages/implementations/media_sources_view.dart',
  'pages/implementations/music/music_audio_effects_page.dart',
  'pages/implementations/music/music_lyrics_providers.dart',
  'pages/implementations/profile_management_page.dart',
  'pages/implementations/reader_history/dialogs.part.dart',
  'pages/implementations/shortcut_settings/shortcut_browser.part.dart',
  'pages/implementations/srs/srs_anki_migration_page.dart',
  'pages/implementations/srs/srs_anki_migration_setup_page.dart',
  'pages/implementations/srs/srs_card_appearance_page.dart',
  'pages/implementations/srs/srs_history_page.dart',
  'pages/implementations/srs/srs_review_gestures_page.dart',
  'pages/implementations/srs/srs_sync_devices_section.dart',
  'pages/implementations/status_monitor_page.dart',
  'pages/implementations/storage_usage_view.dart',
  'pages/implementations/torrent_settings_section.dart',
  'pages/implementations/video_download_resource_settings_section.dart',
  'pages/implementations/video_shader_dialog.dart',
  'srs/srs_custom_study_dialog.dart',
  'srs/srs_export_options_dialog.dart',
  'srs/srs_import_options_dialog.dart',
  'srs/srs_text_import_dialog.dart',
  'sync/interconnect_dictionary_lookup_section.dart',
  'utils/components/fushi_option_selection_page.dart',
};
