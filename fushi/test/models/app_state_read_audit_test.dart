/// 漏订审计（`app_state_read_audit.dart`）：build 里读了没声明的状态就红，回调里读不红。
library;

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/app_state_read_audit.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/prefs_core_access.dart';
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi/src/prefs/pref_providers.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';

const String _kRead = 'scope_audit_read';
const String _kOther = 'scope_audit_other';

final AppModelScope _declaresRead = AppModelScope.select(
  (AppModel model, PreferencesRepository prefs) => prefs.getPref(_kRead),
);
final AppModelScope _declaresOther = AppModelScope.select(
  (AppModel model, PreferencesRepository prefs) => prefs.getPref(_kOther),
);

typedef _Body = Widget Function(BuildContext context, AppModel model);

class _Page extends BasePage {
  const _Page(this.scope, this.body);

  final AppModelScope scope;
  final _Body body;

  @override
  BasePageState<_Page> createState() => _PageState();
}

class _PageState extends BasePageState<_Page> {
  @override
  AppModelScope get appModelScope => widget.scope;

  @override
  Widget build(BuildContext context) => widget.body(context, appModel);
}

/// 没有自己订阅的子组件。
class _PlainChild extends StatelessWidget {
  const _PlainChild(this.model);

  final AppModel model;

  @override
  Widget build(BuildContext context) =>
      Text('${model.prefsRepo.getPref(_kRead)}');
}

class _InitReader extends StatefulWidget {
  const _InitReader(this.model);

  final AppModel model;

  @override
  State<_InitReader> createState() => _InitReaderState();
}

class _InitReaderState extends State<_InitReader> {
  late final Object? _once;

  @override
  void initState() {
    super.initState();
    _once = widget.model.prefsRepo.getPref(_kRead);
  }

  @override
  Widget build(BuildContext context) => Text('$_once');
}

final Provider<Object?> _derived = Provider<Object?>(
  (Ref<Object?> ref) =>
      ref.watch(preferencesRepositoryProvider).getPref(_kRead),
);

void main() {
  late FushiDatabase db;
  late AppModel model;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    model = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wirePreferencesForTesting(prefs)
      ..forwardPreferenceChangesForTesting();
  });
  tearDown(() => db.close());

  Future<Object?> pump(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => model)],
        // 每次都从头挂：上一轮的订阅不带进来。
        child: MaterialApp(
          home: Material(
            child: KeyedSubtree(key: UniqueKey(), child: child),
          ),
        ),
      ),
    );
    return tester.takeException();
  }

  Object? read() => model.prefsRepo.getPref(_kRead);
  final Matcher undeclared = isA<UndeclaredAppStateRead>().having(
    (UndeclaredAppStateRead e) => e.key,
    'key',
    _kRead,
  );

  group('页面', () {
    testWidgets('build 里读了没声明的键：红，点名键与页面', (WidgetTester tester) async {
      final Object? error = await pump(
        tester,
        _Page(_declaresOther, (_, _) => Text('${read()}')),
      );
      expect(error, undeclared);
      expect('$error', allOf(contains('_Page'), contains(_kRead)));
    });

    testWidgets('只拿句柄的页面读状态：红', (WidgetTester tester) async {
      expect(
        await pump(
          tester,
          _Page(AppModelScope.handleOnly, (_, _) => Text('${read()}')),
        ),
        undeclared,
      );
    });

    testWidgets('声明了就绿；整体订阅也绿', (WidgetTester tester) async {
      for (final AppModelScope scope in <AppModelScope>[
        _declaresRead,
        AppModelScope.everything,
      ]) {
        expect(
          await pump(tester, _Page(scope, (_, _) => Text('${read()}'))),
          isNull,
        );
      }
    });

    testWidgets('LayoutBuilder / 列表的 builder 闭包、没订阅的子组件里读：红', (
      WidgetTester tester,
    ) async {
      final Map<String, _Body> bodies = <String, _Body>{
        'LayoutBuilder': (_, _) =>
            LayoutBuilder(builder: (_, _) => Text('${read()}')),
        '列表': (_, _) => ListView.builder(
          itemCount: 2,
          itemBuilder: (_, _) => Text('${read()}'),
        ),
        'Builder': (_, _) => Builder(builder: (_) => Text('${read()}')),
        '子组件': (_, AppModel m) => _PlainChild(m),
      };
      for (final MapEntry<String, _Body> e in bodies.entries) {
        expect(
          await pump(tester, _Page(_declaresOther, e.value)),
          undeclared,
          reason: e.key,
        );
        expect(
          await pump(tester, _Page(_declaresRead, e.value)),
          isNull,
          reason: '${e.key}（页面声明了）',
        );
      }
    });

    testWidgets('绕过仓库直写偏好缓存（媒体源的写法）：跟偏好走的页面换新值，按键筛的只认自己的键', (
      WidgetTester tester,
    ) async {
      final AppModelScope onlyRead = AppModelScope.following(
        prefChangesProvider((String key) => key == _kRead),
      );
      for (final (AppModelScope scope, bool followsOther)
          in <(AppModelScope, bool)>[
            (AppModelScope.anyPref, true),
            (onlyRead, false),
          ]) {
        int builds = 0;
        expect(
          await pump(
            tester,
            _Page(scope, (_, _) {
              builds++;
              return Text('v=${read()}');
            }),
          ),
          isNull,
        );
        final String next = followsOther ? 'one' : 'two';
        await model.prefsRepo.core.setEncoded(_kRead, next);
        await tester.pump();
        expect(find.text('v=$next'), findsOneWidget);
        final int before = builds;
        await model.prefsRepo.core.setEncoded(_kOther, next);
        await tester.pump();
        expect(builds > before, followsOther);
      }
    });

    testWidgets('之后的重建才读到：那时红', (WidgetTester tester) async {
      late StateSetter set;
      bool on = false;
      expect(
        await pump(
          tester,
          _Page(
            _declaresOther,
            (_, _) => StatefulBuilder(
              builder: (_, StateSetter s) {
                set = s;
                return Text(on ? '${read()}' : '');
              },
            ),
          ),
        ),
        isNull,
      );
      set(() => on = true);
      await tester.pump();
      expect(tester.takeException(), undeclared);
    });

    testWidgets('回调、initState、写明理由的一次性读取、按键监听的子组件：不红', (
      WidgetTester tester,
    ) async {
      Object? tapped;
      expect(
        await pump(
          tester,
          _Page(
            _declaresOther,
            (_, AppModel m) => Column(
              children: <Widget>[
                TextButton(
                  onPressed: () => tapped = read() ?? 'read',
                  child: const Text('tap'),
                ),
                _InitReader(m),
                LayoutBuilder(builder: (_, _) => _InitReader(m)),
                Text('${readWithoutSubscribing('test', read)}'),
                ListenableBuilder(
                  listenable: PrefKeysListenable(
                    m.prefsRepo.core,
                    const <String>{_kRead},
                  ),
                  builder: (_, _) => Text('${read()}'),
                ),
              ],
            ),
          ),
        ),
        isNull,
      );
      await tester.tap(find.text('tap'));
      await tester.pump();
      expect(tapped, 'read');
      expect(tester.takeException(), isNull);
    });
  });

  group('Consumer', () {
    Widget consumer(Object? Function(WidgetRef ref) body) =>
        Consumer(builder: (_, WidgetRef ref, _) => Text('${body(ref)}'));

    testWidgets('收窄了订阅又读别的键：红', (WidgetTester tester) async {
      final Map<String, Object? Function(WidgetRef)> bodies =
          <String, Object? Function(WidgetRef)>{
            'select 了别的': (WidgetRef ref) {
              ref.watch(
                preferencesRepositoryProvider.select(
                  (PreferencesRepository p) => p.getPref(_kOther),
                ),
              );
              return read();
            },
            '只取句柄': (WidgetRef ref) =>
                ref.watch(appProvider.notifier).prefsRepo.getPref(_kRead),
            '只订域服务': (WidgetRef ref) {
              ref.watch(discoveryHostProvider);
              return read();
            },
            'read(select) 不是订阅': (WidgetRef ref) {
              ref.watch(appProvider.notifier);
              return ref.read(
                appProvider.select((AppModel m) => m.prefsRepo.getPref(_kRead)),
              );
            },
          };
      for (final MapEntry<String, Object? Function(WidgetRef)> e
          in bodies.entries) {
        expect(
          await pump(tester, consumer(e.value)),
          undeclared,
          reason: e.key,
        );
      }
    });

    testWidgets('select 到的键、整体订偏好仓库、经别的 provider 拿值：不红', (
      WidgetTester tester,
    ) async {
      final Map<String, Object? Function(WidgetRef)> bodies =
          <String, Object? Function(WidgetRef)>{
            'select': (WidgetRef ref) {
              ref.watch(
                appProvider.select((AppModel m) => m.prefsRepo.getPref(_kRead)),
              );
              return read();
            },
            '整体订偏好仓库': (WidgetRef ref) =>
                ref.watch(preferencesRepositoryProvider).getPref(_kRead),
            '别的 provider': (WidgetRef ref) {
              ref.watch(appProvider.notifier);
              return ref.watch(_derived);
            },
          };
      for (final MapEntry<String, Object? Function(WidgetRef)> e
          in bodies.entries) {
        expect(await pump(tester, consumer(e.value)), isNull, reason: e.key);
      }
    });
  });
}
