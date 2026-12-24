import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi/src/pages/implementations/media_library_shell.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show FushiShellTitleScope;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/section_tab_order.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';

/// 宿主页只声明别的状态（书架页就是这样），页签顺序的订阅由读它的组件自己挂。
final AppModelScope _hostScope = AppModelScope.select(
  (AppModel model, PreferencesRepository prefs) => prefs.getPref('unrelated'),
);

class _HostPage extends BasePage {
  const _HostPage();

  @override
  BasePageState<_HostPage> createState() => _HostPageState();
}

class _HostPageState extends BasePageState<_HostPage> {
  @override
  AppModelScope get appModelScope => _hostScope;

  MediaLibraryViewSpec _view(MediaLibraryViewKind kind, String label) =>
      MediaLibraryViewSpec(
        kind: kind,
        label: label,
        builder: (BuildContext context, Widget navigation) =>
            Center(child: Text('body-$label')),
      );

  @override
  Widget build(BuildContext context) {
    watchAppModelScope();
    return MediaLibraryShell(
      focusIdPrefix: 'book-library-view',
      views: <MediaLibraryViewSpec>[
        _view(MediaLibraryViewKind.library, 'Shelf'),
        _view(MediaLibraryViewKind.mediaServers, 'Servers'),
        _view(MediaLibraryViewKind.onlineSources, 'Sources'),
        _view(MediaLibraryViewKind.extensions, 'Extensions'),
        _view(MediaLibraryViewKind.sources, 'Import'),
      ],
    );
  }
}

/// BUG-6419：库页外壳读「页签顺序」必须自己订阅——漏订审计不报错，别处改了顺序
/// （同步、切设备）画面当场跟着变。宿主页（书 / 漫画 / 视频 / 游戏 / 音乐）都不必声明。
void main() {
  for (final bool glass in <bool>[true, false]) {
    testWidgets('${glass ? 'Apple' : 'M3E'}：页签顺序自带订阅，写入后当场重排', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final PreferencesRepository prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      final AppModel model = AppModel(testPlatformServices())
        ..wireDatabaseForTesting(db)
        ..wirePreferencesForTesting(prefs)
        ..forwardPreferenceChangesForTesting();
      final PrefsSectionTabOrderStore store = PrefsSectionTabOrderStore(prefs);
      sectionTabOrderAppFallback = (BuildContext _) => store;
      addTearDown(() => sectionTabOrderAppFallback = null);
      tester.view.physicalSize = const Size(420, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        TranslationProvider(
          child: ProviderScope(
            overrides: <Override>[appProvider.overrideWith((Ref ref) => model)],
            child: MaterialApp(
              theme: buildFushiThemeData(
                scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
                textTheme: Typography.material2021().black,
                glassDesign: glass,
              ),
              home: const FushiGlassScope(
                child: Scaffold(
                  body: FushiShellTitleScope(
                    title: 'Books',
                    child: _HostPage(),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      double left(String label) => tester.getTopLeft(find.text(label).last).dx;
      expect(left('Shelf'), lessThan(left('Servers')));

      await store.write('book-library-view-library', <String>[
        MediaLibraryViewKind.mediaServers.toString(),
        MediaLibraryViewKind.library.toString(),
      ]);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(left('Servers'), lessThan(left('Shelf')));
    });
  }
}
