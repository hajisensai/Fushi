// 拍板 xermqKZnVP：合集「识别文字」的勾选面板与两条入口（整套 / 勾选）的行为。
//
// 全程焦点驱动（聚焦控件 + Enter，不点坐标），M3E 与 Cupertino 两套设计系统各跑
// 一遍：面板的外观全部来自公共组件，两套下都要能布局、能用键盘操作。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/manga_book_ocr.dart';
import 'package:fushi/src/media/manga/library/manga_ocr_volume_picker.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../helpers/focus_activate.dart';
import '../../helpers/memory_prefs.dart';
import '../../helpers/pump_real_until.dart';
import '../../helpers/test_platform_services.dart';

class _TestAppModel extends AppModel {
  _TestAppModel(this._db) : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  final FushiDatabase _db;

  @override
  FushiDatabase get database => _db;

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _TestPrefs ? prefsRepo : _TestPrefs(prefsRepo),
      );
}

/// 引擎偏好钉在内置引擎上：探测只问 fake 服务，不碰系统 OCR / 外部 CLI。
class _TestPrefs extends PreferencesRepository {
  _TestPrefs(super.base) : super.sharing();

  @override
  String get mangaOcrEnginePreference => MangaOcrEnginePreference.localOnnx.key;
}

class _FakeOcrService implements MangaOcrService {
  _FakeOcrService({this.ready = true});

  /// false = 模型没下载，内置引擎不可用（排队口返回 0）。
  final bool ready;
  int statusCalls = 0;

  @override
  bool get isSupportedPlatform => true;

  @override
  Future<MangaOcrModelStatus> modelStatus() async {
    statusCalls++;
    return MangaOcrModelStatus(
      detectorReady: ready,
      recognizerReady: ready,
      diskBytes: ready ? 1 : 0,
      totalBytes: 1,
    );
  }

  @override
  Stream<MangaOcrDownloadEvent> downloadModels() =>
      const Stream<MangaOcrDownloadEvent>.empty();

  @override
  Future<int> deleteModels() async => 0;

  @override
  Stream<MangaOcrVolumeEvent> ocrFolder({
    required String imageDirPath,
    String? volumeTitle,
    int startPage = 0,
  }) => const Stream<MangaOcrVolumeEvent>.empty();
}

/// 记下排进来的任务目录；真正排进去的换成一条不结束的事件流（不真跑识别）。
class _RecordingRegistry extends MangaOcrJobRegistry {
  final List<String> directories = <String>[];

  final StreamController<MangaOcrBackgroundEvent> _events =
      StreamController<MangaOcrBackgroundEvent>.broadcast();

  @override
  Future<MangaOcrRunningJob?> enqueue({
    required MangaOcrBackgroundJob job,
    required String mangaJsonPath,
  }) {
    directories.add(job.managedDirectory);
    return super.enqueue(
      job: MangaOcrBackgroundJob(
        bookKey: job.bookKey,
        managedDirectory: job.managedDirectory,
        engine: job.engine,
        events: _events.stream,
      ),
      mangaJsonPath: mangaJsonPath,
    );
  }
}

enum _Volume { pending, recognized, unreadable }

/// 本用例建过的注册表：用例结束后在真实时钟上取消排进去的任务（见 main 的 tearDown）。
final List<_RecordingRegistry> _registries = <_RecordingRegistry>[];

String _mangaJson({required bool recognized}) => jsonEncode(<String, Object?>{
  'pages': <Object?>[
    <String, Object?>{
      'url': 'images/page-000001.jpg',
      'width': 100,
      'height': 100,
      'blocks': recognized
          ? <Object?>[
              <String, Object?>{
                'box': <int>[0, 0, 10, 10],
                'vertical': true,
                'font_size': 12,
                'lines': <String>['テスト'],
              },
            ]
          : <Object?>[],
    },
  ],
});

class _Fixture {
  _Fixture(this.db, this.appModel, this.root, this.registry, this.service);

  final FushiDatabase db;
  final _TestAppModel appModel;
  final Directory root;
  final _RecordingRegistry registry;
  final _FakeOcrService service;

  /// 打开入口的按钮（测试自己的宿主控件）。
  final FocusNode openNode = FocusNode(debugLabel: 'open');

  /// 入口返回的任务数；null = 还没返回（面板还开着）。
  int? result;

  String dirOf(String bookKey) => p.join(root.path, bookKey);

  MangaOcrWizardEngines get engines => MangaOcrWizardEngines(
    service: service,
    initialEnginePreference: MangaOcrEnginePreference.localOnnx.key,
    initialLensLanguage: 'ja',
    lensLanguageSetter: (_) async {},
  );
}

Future<_Fixture> _setUp(
  WidgetTester tester,
  Map<String, _Volume> volumes, {
  bool engineReady = true,
}) async {
  tester.view.physicalSize = const Size(1000, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final Directory root = Directory.systemTemp.createTempSync(
    'manga_ocr_picker_',
  );
  addTearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });
  await tester.runAsync(() async {
    for (final MapEntry<String, _Volume> volume in volumes.entries) {
      final Directory dir = Directory(p.join(root.path, volume.key))
        ..createSync();
      File(p.join(dir.path, 'manga.json')).writeAsStringSync(
        volume.value == _Volume.unreadable
            ? '{not json'
            : _mangaJson(recognized: volume.value == _Volume.recognized),
      );
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: volume.key,
          title: 'title ${volume.key}',
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(dir.path),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 0,
          format: Value<String>(BookFormat.manga.dbValue),
        ),
      );
    }
  });
  final _Fixture f = _Fixture(
    db,
    _TestAppModel(db),
    root,
    _RecordingRegistry(),
    _FakeOcrService(ready: engineReady),
  );
  addTearDown(f.openNode.dispose);
  _registries.add(f.registry);
  return f;
}

ThemeData _theme({required bool glass}) => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
  textTheme: Typography.material2021().black,
  glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
  glassDesign: glass,
);

/// 宿主页：一颗按钮调合集「识别文字」的共享入口 [recognizeMangaTextForBooks]。
Widget _host(
  _Fixture f, {
  required bool glass,
  required List<String> bookKeys,
  required bool pickVolumes,
}) => ProviderScope(
  child: TranslationProvider(
    child: MaterialApp(
      theme: _theme(glass: glass),
      home: FushiGlassScope(
        child: Scaffold(
          body: Builder(
            builder: (BuildContext context) => Center(
              child: TextButton(
                focusNode: f.openNode,
                onPressed: () async {
                  f.result = await recognizeMangaTextForBooks(
                    context: context,
                    appModel: f.appModel,
                    registry: f.registry,
                    bookKeys: bookKeys,
                    pickVolumes: pickVolumes,
                    enginesOverride: f.engines,
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

const ValueKey<String> _allKey = ValueKey<String>('manga_ocr_picker_all');
const ValueKey<String> _startKey = ValueKey<String>('manga_ocr_picker_start');

Finder _tile(String bookKey) =>
    find.byKey(ValueKey<String>('manga_ocr_picker_volume_$bookKey'));

Future<void> _open(WidgetTester tester, _Fixture f, {Finder? until}) async {
  await pressEnterOn(tester, f.openNode);
  if (until != null) {
    // 状态在后台 isolate 上读：真异步，等面板出内容。
    await pumpRealUntil(
      tester,
      () => until.evaluate().isNotEmpty,
      what: 'picker shows $until',
    );
  }
  // 列表项的错峰入场走完。
  await tester.pump(const Duration(seconds: 1));
}

FushiCheckboxListTile _checkbox(WidgetTester tester, Finder finder) =>
    tester.widget<FushiCheckboxListTile>(finder);

bool _startEnabled(WidgetTester tester) =>
    focusNodesIn(tester, find.byKey(_startKey)).isNotEmpty;

void main() {
  late bool Function() originalShaderSupport;
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    originalShaderSupport = debugShaderFilterSupported;
    debugShaderFilterSupported = () => true;
  });
  tearDown(() async {
    debugShaderFilterSupported = originalShaderSupport;
    for (final _RecordingRegistry registry in _registries) {
      await registry.cancelAll();
    }
    _registries.clear();
  });

  for (final bool glass in <bool>[false, true]) {
    final String design = glass ? 'Cupertino' : 'M3E';

    group('勾选面板（$design）', () {
      const Map<String, _Volume> mixed = <String, _Volume>{
        'raw1': _Volume.pending,
        'done': _Volume.recognized,
        'raw2': _Volume.pending,
        'broken': _Volume.unreadable,
      };

      Future<_Fixture> openMixed(WidgetTester tester) async {
        final _Fixture f = await _setUp(tester, mixed);
        await tester.pumpWidget(
          _host(
            f,
            glass: glass,
            bookKeys: mixed.keys.toList(),
            pickVolumes: true,
          ),
        );
        await _open(tester, f, until: find.byKey(_allKey));
        return f;
      }

      testWidgets('默认勾上全部未识别的卷；已识别 / 没有可识别内容的卷只显示状态、勾不上', (
        WidgetTester tester,
      ) async {
        await openMixed(tester);
        expect(tester.takeException(), isNull);

        for (final String key in <String>['raw1', 'raw2']) {
          final FushiCheckboxListTile tile = _checkbox(tester, _tile(key));
          expect(tile.value, isTrue, reason: key);
          expect(tile.enabled, isTrue, reason: key);
        }
        for (final String key in <String>['done', 'broken']) {
          final FushiCheckboxListTile tile = _checkbox(tester, _tile(key));
          expect(tile.value, isFalse, reason: key);
          expect(tile.enabled, isFalse, reason: key);
        }
        expect(_checkbox(tester, find.byKey(_allKey)).value, isTrue);
        expect(find.text(t.manga_ocr_picker_status_pending), findsNWidgets(2));
        expect(find.text(t.manga_ocr_picker_status_done), findsOneWidget);
        expect(
          find.text(t.manga_ocr_picker_status_unavailable),
          findsOneWidget,
        );
        expect(find.text(t.manga_ocr_picker_start(count: 2)), findsOneWidget);

        // 键盘对着勾不上的卷怎么按都不改变勾选。
        await tryActivateByFocus(tester, _tile('done'));
        await tryActivateByFocus(tester, _tile('broken'));
        expect(_checkbox(tester, _tile('done')).value, isFalse);
        expect(_checkbox(tester, _tile('broken')).value, isFalse);
        expect(find.text(t.manga_ocr_picker_start(count: 2)), findsOneWidget);
      });

      testWidgets('取消一卷后确认：只排剩下勾中的卷，面板关闭并返回任务数', (WidgetTester tester) async {
        final _Fixture f = await openMixed(tester);

        await activateByFocus(tester, _tile('raw1'));
        expect(_checkbox(tester, _tile('raw1')).value, isFalse);
        expect(_checkbox(tester, _tile('raw2')).value, isTrue);
        expect(find.text(t.manga_ocr_picker_start(count: 1)), findsOneWidget);

        await activateByFocus(tester, find.byKey(_startKey));
        await pumpRealUntil(
          tester,
          () => f.result != null,
          what: 'picker returns after queueing',
        );
        await tester.pump(const Duration(seconds: 1));

        expect(f.result, 1);
        expect(f.registry.directories, <String>[f.dirOf('raw2')]);
        expect(find.byType(MangaOcrVolumePickerDialog), findsNothing);
      });

      testWidgets('全选行三态：全勾 → 部分 → 全勾 → 全不勾（确认钮禁用）', (
        WidgetTester tester,
      ) async {
        await openMixed(tester);
        final Finder all = find.byKey(_allKey);
        expect(_checkbox(tester, all).value, isTrue);

        await activateByFocus(tester, _tile('raw2'));
        expect(_checkbox(tester, all).value, isNull, reason: '部分勾选');

        await activateByFocus(tester, all);
        expect(_checkbox(tester, all).value, isTrue);
        expect(_checkbox(tester, _tile('raw1')).value, isTrue);
        expect(_checkbox(tester, _tile('raw2')).value, isTrue);
        // 全选只勾得上未识别的卷。
        expect(_checkbox(tester, _tile('done')).value, isFalse);
        expect(_checkbox(tester, _tile('broken')).value, isFalse);
        expect(_startEnabled(tester), isTrue);

        await activateByFocus(tester, all);
        expect(_checkbox(tester, all).value, isFalse);
        expect(_checkbox(tester, _tile('raw1')).value, isFalse);
        expect(_checkbox(tester, _tile('raw2')).value, isFalse);
        expect(find.text(t.manga_ocr_picker_start(count: 0)), findsOneWidget);
        expect(_startEnabled(tester), isFalse, reason: '什么都没勾时不能确认');
      });

      testWidgets('排不上（没有可用引擎）时面板不关，勾选原样保留', (WidgetTester tester) async {
        final _Fixture f = await _setUp(tester, mixed, engineReady: false);
        await tester.pumpWidget(
          _host(
            f,
            glass: glass,
            bookKeys: mixed.keys.toList(),
            pickVolumes: true,
          ),
        );
        await _open(tester, f, until: find.byKey(_allKey));

        await activateByFocus(tester, find.byKey(_startKey));
        // 探测过引擎、确认钮从「排队中」恢复可用 = 这次排队已经以 0 收场。
        await pumpRealUntil(
          tester,
          () => f.service.statusCalls > 0 && _startEnabled(tester),
          what: 'enqueue attempt finished with nothing queued',
          minRounds: 3,
        );

        expect(f.result, isNull, reason: '面板没有返回');
        expect(find.byType(MangaOcrVolumePickerDialog), findsOneWidget);
        expect(f.registry.directories, isEmpty);
        expect(_checkbox(tester, _tile('raw1')).value, isTrue);
        expect(_checkbox(tester, _tile('raw2')).value, isTrue);
      });

      testWidgets('全部已识别：只给说明，没有确认钮', (WidgetTester tester) async {
        const Map<String, _Volume> done = <String, _Volume>{
          'a': _Volume.recognized,
          'b': _Volume.recognized,
        };
        final _Fixture f = await _setUp(tester, done);
        await tester.pumpWidget(
          _host(
            f,
            glass: glass,
            bookKeys: done.keys.toList(),
            pickVolumes: true,
          ),
        );
        await _open(tester, f, until: find.text(t.manga_library_ocr_none));
        expect(find.byKey(_startKey), findsNothing);
        expect(find.byKey(_allKey), findsNothing);
      });

      testWidgets('三十卷的合集：面板不超出屏幕、列表可滚，确认后三十卷都排上', (WidgetTester tester) async {
        final Map<String, _Volume> many = <String, _Volume>{
          for (int i = 1; i <= 30; i++)
            'v${i.toString().padLeft(2, '0')}': _Volume.pending,
        };
        final _Fixture f = await _setUp(tester, many);
        await tester.pumpWidget(
          _host(
            f,
            glass: glass,
            bookKeys: many.keys.toList(),
            pickVolumes: true,
          ),
        );
        await _open(tester, f, until: find.byKey(_allKey));

        expect(tester.takeException(), isNull);
        final Rect dialog = tester.getRect(find.byType(FushiAlertDialog));
        expect(dialog.top, greaterThanOrEqualTo(0));
        expect(dialog.bottom, lessThanOrEqualTo(800));
        // 全选行与确认钮都在可见范围内（列表在两者之间收缩滚动）。
        expect(
          tester.getRect(find.byKey(_allKey)).top,
          greaterThan(dialog.top),
        );
        expect(
          tester.getRect(find.byKey(_startKey)).bottom,
          lessThanOrEqualTo(dialog.bottom),
        );
        expect(_tile('v01'), findsOneWidget);
        expect(find.text(t.manga_ocr_picker_start(count: 30)), findsOneWidget);

        await activateByFocus(tester, find.byKey(_startKey));
        await pumpRealUntil(
          tester,
          () => f.result != null,
          what: 'picker returns after queueing 30 volumes',
        );
        await tester.pump(const Duration(seconds: 1));
        expect(f.result, 30);
        expect(f.registry.directories, <String>[
          for (final String key in many.keys) f.dirOf(key),
        ]);
      });
    });
  }

  group('合集「识别全部卷的文字」（不弹面板）', () {
    testWidgets('只排整套里还没识别的卷；已识别 / 读不出 / 不在库的不排', (WidgetTester tester) async {
      final _Fixture f = await _setUp(tester, const <String, _Volume>{
        'raw1': _Volume.pending,
        'done': _Volume.recognized,
        'raw2': _Volume.pending,
        'broken': _Volume.unreadable,
      });
      await tester.pumpWidget(
        _host(
          f,
          glass: false,
          bookKeys: <String>['raw1', 'done', 'raw2', 'broken', 'gone', 'raw1'],
          pickVolumes: false,
        ),
      );
      await _open(tester, f);
      await pumpRealUntil(
        tester,
        () => f.result != null,
        what: 'whole-collection enqueue returns',
      );

      expect(f.result, 2);
      expect(f.registry.directories, <String>[
        f.dirOf('raw1'),
        f.dirOf('raw2'),
      ]);
      expect(find.byType(MangaOcrVolumePickerDialog), findsNothing);
    });

    testWidgets('整套都识别过：什么都不排', (WidgetTester tester) async {
      final _Fixture f = await _setUp(tester, const <String, _Volume>{
        'done': _Volume.recognized,
      });
      await tester.pumpWidget(
        _host(f, glass: false, bookKeys: <String>['done'], pickVolumes: false),
      );
      await _open(tester, f);
      await pumpRealUntil(
        tester,
        () => f.result != null,
        what: 'whole-collection enqueue returns',
      );
      expect(f.result, 0);
      expect(f.registry.directories, isEmpty);
    });
  });
}
