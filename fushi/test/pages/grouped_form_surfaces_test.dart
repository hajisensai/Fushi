/// 没有自己页面测试的分组表单：每个都真挂载一次、把折叠的字段展开，确认同一组字段
/// 落在一张分组卡里、不溢出，且改动照旧回传。
library;

import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/asr_local_model_dialog.dart';
import 'package:fushi/src/media/privacy/media_lock_dialogs.dart';
import 'package:fushi/src/media/tracking/plugin/plugin_tracking_provider.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugin_login_dialog.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugin_manager.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugin_models.dart';
import 'package:fushi/src/media/tracking/tracking_token_paste_button.dart';
import 'package:fushi/src/media/video/metadata/video_metadata_edit_dialog.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/music_host.dart';
import 'package:fushi/src/pages/implementations/music/music_plugin_login.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/kavita/kavita_server_settings_section.dart';
import 'package:fushi/src/pages/implementations/lyrics_dialog_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_fushi_block_layout_panel.dart';
import 'package:fushi/src/utils/components/fushi_form_dialog.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_asr_core/asr_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_manual_edit.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';

Future<void> _pump(WidgetTester tester, Widget body, {AppModel? app}) async {
  tester.view.physicalSize = const Size(390, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        if (app != null) appProvider.overrideWith((_) => app),
      ],
      child: TranslationProvider(
        child: MaterialApp(home: Scaffold(body: body)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// 只答登录流程用到的几个方法；真的 provider 要一整个装好的插件运行时。
class _TrackingProvider extends Fake implements PluginTrackingProvider {
  @override
  String get displayName => '示例站';

  @override
  Future<List<TrackingPluginLoginMethod>> loginMethods() async =>
      const <TrackingPluginLoginMethod>[
        TrackingPluginLoginMethod(id: 'token', label: '令牌'),
      ];

  @override
  Future<TrackingPluginLoginChallenge> beginLogin(String method) async =>
      const TrackingPluginLoginChallenge(
        state: TrackingPluginLoginState.pending,
        fields: <TrackingPluginLoginField>[
          TrackingPluginLoginField(id: 'user', label: '用户名'),
          TrackingPluginLoginField(id: 'token', label: '令牌', secret: true),
        ],
      );
}

class _TrackingManager extends Fake implements TrackingPluginManager {}

class _MusicSource extends Fake implements MusicPluginSource {
  @override
  Future<List<MusicPluginLoginMethod>> loginMethods(String platform) async =>
      const <MusicPluginLoginMethod>[
        MusicPluginLoginMethod(
          id: 'form',
          type: MusicPluginLoginType.form,
          label: '表单',
        ),
      ];

  @override
  Future<MusicPluginLoginChallenge> loginBegin(
    String method,
    String platform,
  ) async => const MusicPluginLoginChallenge(
    state: MusicPluginLoginState.pending,
    fields: <MusicPluginLoginField>[
      MusicPluginLoginField(id: 'phone', label: '手机号'),
      MusicPluginLoginField(id: 'cookie', label: 'Cookie', multiline: true),
    ],
  );
}

class _MusicManager extends Fake implements MusicPluginManager {
  @override
  Stream<void> get changes => const Stream<void>.empty();

  @override
  bool isLocked(String id) => false;

  @override
  MusicPluginSource source(String id) => _MusicSource();
}

class _MusicHost extends Fake implements MusicHost {
  @override
  final MusicPluginManager musicPluginManager = _MusicManager();
}

class _MusicApp extends Fake implements AppModel {
  @override
  final MusicHost musicHost = _MusicHost();
}

Finder _fieldsIn(Finder group) =>
    find.descendant(of: group, matching: find.byType(EditableText));

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('歌词手动搜索：标题 / 艺人一组', (WidgetTester tester) async {
    (String, String)? searched;
    await _pump(
      tester,
      LyricsDialogPage(
        title: '曲名',
        artist: '歌手',
        onSearch: (String a, String b) => searched = (a, b),
      ),
      app: AppModel(testPlatformServices()),
    );
    expect(tester.takeException(), isNull);
    expect(_fieldsIn(find.byType(SettingsFieldGroup)), findsNWidgets(2));
    await tester.enterText(find.byType(EditableText).first, '新曲名');
    await tester.tap(find.text(t.dialog_search));
    await tester.pumpAndSettle();
    expect(searched, ('新曲名', '歌手'));
  });

  testWidgets('多字段输入对话框：字段一组、按顺序返回、校验错误留在行里', (WidgetTester tester) async {
    List<String>? result;
    await _pump(
      tester,
      Builder(
        builder: (BuildContext context) => TextButton(
          onPressed: () async {
            result = await showFushiFormDialog(
              context: context,
              title: '编辑书签',
              message: '说明',
              fields: <FushiFormField>[
                const FushiFormField(label: '标题', initialValue: 'a'),
                FushiFormField(
                  label: '地址',
                  initialValue: 'bad',
                  validator: (String v) => v.startsWith('http') ? null : '地址不对',
                ),
              ],
              confirmLabel: '确定',
            );
          },
          child: const Text('打开'),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(_fieldsIn(find.byType(SettingsFieldGroup)), findsNWidgets(2));
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(find.text('地址不对'), findsOneWidget);
    await tester.enterText(find.byType(EditableText).last, 'https://x');
    await tester.pump();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result, <String>['a', 'https://x']);
  });

  testWidgets('视频作品资料：七个字段一组，改动照旧返回', (WidgetTester tester) async {
    VideoWorkManualEdit? result;
    await _pump(
      tester,
      Builder(
        builder: (BuildContext context) => TextButton(
          onPressed: () async {
            result = await showAppDialog<VideoWorkManualEdit>(
              context: context,
              builder: (_) => const VideoWorkManualEditDialog(
                initial: VideoWorkManualEdit(title: '旧名', year: 2020),
              ),
            );
          },
          child: const Text('打开'),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(_fieldsIn(find.byType(SettingsFieldGroup)), findsNWidgets(7));
    await tester.enterText(find.byType(EditableText).first, '新名');
    await tester.pump();
    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();
    expect(result?.title, '新名');
    expect(result?.year, 2020);
  });

  testWidgets('设置作品口令：两次口令一组，不一致时就地报错', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    await _pump(
      tester,
      Builder(
        builder: (BuildContext context) => TextButton(
          onPressed: () => changeMediaLockPasscode(context, db),
          child: const Text('打开'),
        ),
      ),
    );
    await tester.runAsync(() async {
      await tester.tap(find.text('打开'));
      for (int i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
        if (find.byType(SettingsFieldGroup).evaluate().isNotEmpty) break;
      }
    });
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final Finder fields = _fieldsIn(find.byType(SettingsFieldGroup));
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.first, '12345678');
    await tester.enterText(fields.last, '87654321');
    await tester.tap(find.text(t.media_lock_passcode_save_action));
    await tester.pumpAndSettle();
    expect(find.text(t.media_lock_passcode_mismatch), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(db.close);
  });

  testWidgets('追番插件登录：字段一组，每行带自己的粘贴按钮', (WidgetTester tester) async {
    await _pump(
      tester,
      TrackingPluginLoginDialog(
        provider: _TrackingProvider(),
        manager: _TrackingManager(),
      ),
    );
    expect(tester.takeException(), isNull);
    final Finder group = find.byType(SettingsFieldGroup);
    expect(_fieldsIn(group), findsNWidgets(2));
    expect(
      find.descendant(
        of: group,
        matching: find.byType(TrackingTokenPasteButton),
      ),
      findsNWidgets(2),
    );
  });

  testWidgets('音乐插件登录：表单字段一组', (WidgetTester tester) async {
    await _pump(
      tester,
      MusicPluginLoginPage(
        appModel: _MusicApp(),
        manifest: MusicPluginManifest.fromJson(const <String, Object?>{
          'id': 'demo',
          'name': '示例',
          'version': '1.0.0',
          'api': 1,
        }),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(_fieldsIn(find.byType(SettingsFieldGroup)), findsNWidgets(2));
  });

  testWidgets('手动指定识别模型：高级参数一组（空白符 + 两个选择行）', (WidgetTester tester) async {
    await _pump(
      tester,
      const AsrLocalModelDialog(language: AsrLanguage.japanese),
    );
    await tester.tap(find.text(t.audiobook_transcribe_model_custom_advanced));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final Finder group = find.byType(SettingsFieldGroup);
    expect(group, findsOneWidget);
    for (final String text in <String>[
      t.audiobook_transcribe_model_custom_blank_hint,
      t.audiobook_transcribe_model_custom_context,
      t.audiobook_transcribe_model_custom_index,
      'int32',
    ]) {
      expect(
        find.descendant(of: group, matching: find.text(text)),
        findsOneWidget,
        reason: text,
      );
    }
    await tester.tap(find.text('int32'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('区块布局：选项 / 字段 / HTML 区块展开后是标题行下的一组行', (
    WidgetTester tester,
  ) async {
    String? emitted;
    await _pump(
      tester,
      SingleChildScrollView(
        child: SrsFushiBlockLayoutPanel(
          side: FushiCardSide.back,
          template: fushiCardTemplateFor(FushiCardSide.back, <FushiCardItem>[
            for (final FushiCardBlock b in FushiCardBlock.values)
              FushiCardBlockItem(b),
            FushiCardFieldItem(field: 'Meaning', title: '释义'),
            const FushiCardHtmlItem('<p>x</p>'),
          ]),
          cssDefault: true,
          fieldNames: const <String>['Meaning', 'Expression'],
          onChanged: (String v) => emitted = v,
        ),
      ),
    );
    final Finder edits = find.byTooltip(t.srs_fushi_block_edit);
    final int count = edits.evaluate().length;
    expect(count, greaterThanOrEqualTo(3));
    for (int i = 0; i < count; i++) {
      await tester.ensureVisible(edits.at(i));
      await tester.pumpAndSettle();
      await tester.tap(edits.at(i));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    expect(find.byType(SettingsGroupRows), findsNWidgets(count));
    final Finder title = find.byWidgetPredicate((Widget w) {
      final Key? key = w.key;
      return key is ValueKey<String> &&
          key.value.startsWith('srs-fushi-layout-') &&
          key.value.endsWith('-title');
    });
    await tester.ensureVisible(title);
    await tester.enterText(
      find.descendant(of: title, matching: find.byType(EditableText)),
      '新标题',
    );
    await tester.pumpAndSettle();
    expect(emitted, contains('新标题'));
  });

  group('Kavita 服务器', () {
    late Directory dir;
    setUpAll(() {
      dir = Directory.systemTemp.createTempSync('fushi_kavita_form');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async => dir.path,
      );
    });
    tearDownAll(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    testWidgets('新增服务器：开关与地址 / 密钥一组，铺满分段卡', (WidgetTester tester) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      final PreferencesRepository prefs = PreferencesRepository(db);
      await tester.runAsync(prefs.loadFromDb);
      final AppModel app = AppModel(testPlatformServices())
        ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: dir);
      await _pump(
        tester,
        const SingleChildScrollView(child: KavitaServerSettingsSection()),
        app: app,
      );
      await tester.tap(find.byKey(const ValueKey<String>('kavita-server-add')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final Finder rows = find.byType(SettingsGroupRows);
      expect(_fieldsIn(rows), findsNWidgets(3));
      expect(
        tester.getSize(rows).width,
        closeTo(
          tester
              .getSize(
                find.byKey(const ValueKey<String>('kavita-server-0-row')),
              )
              .width,
          1,
        ),
      );
      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey<String>('kavita-server-0-url')),
          matching: find.byType(EditableText),
        ),
        'https://kavita.example',
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.runAsync(db.close);
    });
  });
}
