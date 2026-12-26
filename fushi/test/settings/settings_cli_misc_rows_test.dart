import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ai/ai_srs_field_actions.dart';
import 'package:fushi/src/ai/ai_srs_field_assistant.dart';
import 'package:fushi/src/ai/ai_srs_field_reply.dart';
import 'package:fushi/src/anki/ankidroid_app_cli.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_control_layout.dart';
import 'package:fushi/src/media/video/video_remote_control_layout.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_settings_credential_endpoints.dart'
    show CtlSettingRow, ctlSettingRows;
import 'package:fushi/src/ops/ctl_settings_routes.dart';
import 'package:fushi/src/settings/ai_field_prompt_variants_cli.dart';
import 'package:fushi/src/settings/popup_header_buttons_cli.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema_listening.dart';
import 'package:fushi/src/settings/settings_schema_video.dart';
import 'package:fushi/src/settings/study_goals_cli.dart';
import 'package:fushi/src/stats/study_goal_record.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

/// BUG-6161 misc 块：分散自绘行的控制通道入口（列表增删改、布局 JSON、AnkiDroid
/// 包选择、userOnly 列表写入门、按参数确认）。
void main() {
  late FushiDatabase db;
  late PreferencesRepository prefs;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
  });

  tearDown(() => db.close());

  group('查词弹窗按钮 card_creation.popup_buttons.list', () {
    test('ls 按显示顺序列出内置按钮；set 改显隐 / 位置', () async {
      final List<Map<String, Object?>> before = listPopupHeaderButtonsForCli(
        prefs,
      );
      expect(before.first['id'], PopupHeaderButton.audio.wire);
      expect(before.first['kind'], 'builtin');

      await updatePopupHeaderButtonForCli(prefs, 'favorite', <String, String>{
        'hidden': 'true',
        'position': '0',
      });
      expect(prefs.popupHeaderButtons.order.first, 'favorite');
      expect(prefs.popupHeaderButtons.isHidden('favorite'), isTrue);

      await updatePopupHeaderButtonForCli(prefs, 'replay', <String, String>{
        'tier': 'pinned',
      });
      expect(
        prefs.popupHeaderButtons.tierOf('replay'),
        PopupHeaderButtonTier.pinned,
      );
      expect(
        listPopupHeaderButtonsForCli(
          prefs,
        ).singleWhere((Map<String, Object?> r) => r['id'] == 'replay')['tier'],
        'pinned',
      );
      for (final Map<String, String> bad in <Map<String, String>>[
        <String, String>{'tier': 'sideways'},
        <String, String>{'tier': 'more'},
      ]) {
        expect(
          () => updatePopupHeaderButtonForCli(prefs, 'mine', bad),
          throwsArgumentError,
          reason: '制卡固定显示，不分档',
        );
      }
    });

    test('add 新建制卡按钮；set 改方案字段；rm 只删制卡按钮', () async {
      final Map<String, Object?> created =
          await addPopupMiningSchemeForCli(prefs, <String, String>{
            'label': '假名',
            'deck': 'Kana',
            'field_templates': '{"Reading": "{reading}", "Image": ""}',
            'omit_audio': 'true',
            'open_advanced': 'true',
          });
      final String id = created['id']! as String;
      expect(id, startsWith(kPopupMiningSchemeSlotPrefix));
      final PopupMiningScheme scheme = prefs.popupHeaderButtons.schemeById(
        id.substring(kPopupMiningSchemeSlotPrefix.length),
      )!;
      expect(scheme.deckName, 'Kana');
      expect(scheme.fieldTemplates, <String, String>{
        'Reading': '{reading}',
        'Image': '',
      });
      expect(scheme.omitAudio, isTrue);
      expect(scheme.openAdvanced, isTrue);

      await updatePopupHeaderButtonForCli(prefs, id, <String, String>{
        'deck': '',
        'label': '读音',
      });
      final PopupMiningScheme edited = prefs.popupHeaderButtons.schemeById(
        scheme.id,
      )!;
      expect(edited.deckName, isNull);
      expect(edited.label, '读音');

      expect(
        () => updatePopupHeaderButtonForCli(prefs, 'audio', <String, String>{
          'label': 'x',
        }),
        throwsArgumentError,
      );
      expect(
        () => removePopupMiningSchemeForCli(prefs, 'audio'),
        throwsArgumentError,
      );
      await removePopupMiningSchemeForCli(prefs, id);
      expect(prefs.popupHeaderButtons.order, isNot(contains(id)));
      expect(
        () => addPopupMiningSchemeForCli(prefs, <String, String>{
          'label': 'x',
          'field_templates': '[1]',
        }),
        throwsFormatException,
      );
    });
  });

  group('学习目标 study_goals.list', () {
    test('增改删与重排走偏好同一组方法；非法值给 ArgumentError', () async {
      await prefs.setStudyGoals(const <StudyGoal>[]);
      final Map<String, Object?> a = await addStudyGoalForCli(
        prefs,
        <String, String>{
          'metric': 'reading',
          'target': '30',
          'language': 'ja',
          'days': '1,2,3',
        },
      );
      final Map<String, Object?> b = await addStudyGoalForCli(
        prefs,
        <String, String>{'metric': 'reviews', 'target': '100'},
      );
      expect(a['language'], 'ja');
      expect(a['days'], '1,2,3');
      expect(b['language'], 'all');

      final Map<String, Object?> moved = await updateStudyGoalForCli(
        prefs,
        b['id']! as String,
        <String, String>{'position': '0', 'period': 'weekly', 'target': '500'},
      );
      expect(moved['position'], 0);
      expect(prefs.studyGoals.first.period, StudyGoalPeriod.weekly);
      expect(prefs.studyGoals.first.target, 500);

      expect(
        () => addStudyGoalForCli(prefs, <String, String>{
          'metric': 'reviews',
          'target': '1',
          'language': 'ja',
        }),
        throwsArgumentError,
      );
      expect(
        () => addStudyGoalForCli(prefs, <String, String>{
          'metric': 'nope',
          'target': '1',
        }),
        throwsArgumentError,
      );
      expect(
        () => updateStudyGoalForCli(prefs, a['id']! as String, <String, String>{
          'days': '8',
        }),
        throwsArgumentError,
      );

      await removeStudyGoalForCli(prefs, a['id']! as String);
      expect(listStudyGoalsForCli(prefs).single['id'], b['id']);
      expect(
        () => removeStudyGoalForCli(prefs, 'missing'),
        throwsArgumentError,
      );
    });
  });

  group('卡片字段 AI 提示词变体 ai.field_prompt.variants', () {
    test('add 缺省复制该任务当前提示词；set 改名撞名被拒；rm', () async {
      final Map<String, Object?> created = await addAiFieldPromptVariantForCli(
        prefs,
        <String, String>{'task': 'define', 'name': 'Short'},
      );
      final String id = created['id']! as String;
      expect(
        created['template'],
        prefs.aiFieldActions
            .promptFor(const AiSrsFieldAction(AiSrsFieldTask.define))
            .template,
      );
      final Map<String, Object?> other = await addAiFieldPromptVariantForCli(
        prefs,
        <String, String>{'task': 'define', 'template': 'Explain {term}'},
      );
      expect(other['name'], isNotEmpty);

      await updateAiFieldPromptVariantForCli(prefs, id, <String, String>{
        'template': 'Define {term} briefly',
        'mode': 'plain',
      });
      final AiSrsFieldVariant v = prefs.aiFieldActions.variant(id)!;
      expect(v.prompt.template, 'Define {term} briefly');
      expect(v.prompt.mode, AiSrsFieldResponseMode.plain);

      expect(
        () => updateAiFieldPromptVariantForCli(
          prefs,
          other['id']! as String,
          <String, String>{'name': 'short'},
        ),
        throwsArgumentError,
      );
      expect(
        () => updateAiFieldPromptVariantForCli(prefs, id, <String, String>{
          'template': '  ',
        }),
        throwsArgumentError,
      );
      expect(
        () => updateAiFieldPromptVariantForCli(prefs, id, <String, String>{
          'task': 'translate',
        }),
        throwsArgumentError,
      );

      await removeAiFieldPromptVariantForCli(prefs, id);
      expect(
        listAiFieldPromptVariantsForCli(
          prefs,
        ).map((Map<String, Object?> r) => r['id']),
        <Object?>[other['id']],
      );
    });

    test('userOnly 列表：模型的增改删被拒，用户与非 userOnly 行放行', () {
      final SettingsCustomItem userOnly = SettingsCustomItem.rows(
        id: 'ai.field_prompt.variants',
        userOnly: true,
        rowsBuilder: (_) => const <Widget>[],
      );
      final SettingsCustomItem open = SettingsCustomItem.rows(
        id: 'x.list',
        rowsBuilder: (_) => const <Widget>[],
      );
      CtlCall call({required bool fromModel}) => CtlCall(
        method: 'POST',
        path: '/api/admin/settings/:key/items',
        fromModel: fromModel,
      );
      expect(
        () => refuseModelUserOnlyListWrite(
          call(fromModel: true),
          key: userOnly.id,
          title: 'variants',
          item: userOnly,
        ),
        throwsA(isA<CtlFailure>()),
      );
      refuseModelUserOnlyListWrite(
        call(fromModel: false),
        key: userOnly.id,
        title: 'variants',
        item: userOnly,
      );
      refuseModelUserOnlyListWrite(
        call(fromModel: true),
        key: open.id,
        title: 'x',
        item: open,
      );
    });
  });

  // BUG-6457：脚本随播放器执行，AI 不能经「给列表加一条」悄悄导入。
  test('mpv Lua 脚本列表：AI 助手只能列出', () {
    final SettingsItem scripts = ctlSettingRows()
        .map((CtlSettingRow r) => r.item)
        .firstWhere(
          (SettingsItem i) => i.id == 'video.player.mpv_lua_scripts_list',
        );
    expect(isModelWritableSetting(scripts.id, scripts), isFalse);
  });

  group('按钮布局 JSON', () {
    test('歌词模式：wide / compact 任一段；坏结构给 FormatException', () {
      final String wide = LyricsControlLayout.defaults.encode();
      final ({LyricsControlLayout? wide, LyricsControlLayout? compact}) parsed =
          parseLyricsControlLayoutCli('{"wide": $wide}');
      expect(parsed.wide, LyricsControlLayout.defaults);
      expect(parsed.compact, isNull);
      expect(() => parseLyricsControlLayoutCli('[]'), throwsFormatException);
      expect(
        () => parseLyricsControlLayoutCli('{"wide": {"slots": {}}}'),
        throwsFormatException,
      );
      expect(() => parseLyricsControlLayoutCli('nope'), throwsFormatException);
    });

    test('遥控器：config get 的输出原样写回；坏结构给 FormatException', () {
      final String raw = VideoRemoteControlLayout.defaults.encode();
      expect(
        parseVideoRemoteControlLayoutCli(raw),
        VideoRemoteControlLayout.defaults,
      );
      expect(
        () => parseVideoRemoteControlLayoutCli('{"version": 1}'),
        throwsFormatException,
      );
      expect(
        () => parseVideoRemoteControlLayoutCli('x'),
        throwsFormatException,
      );
    });
  });

  group('AnkiDroid 应用 card_creation.anki.rows', () {
    const AnkiDroidApps installed = AnkiDroidApps(
      apps: <AnkiDroidApp>[
        AnkiDroidApp(
          packageName: 'com.ichi2.anki',
          label: 'AnkiDroid',
          granted: true,
        ),
        AnkiDroidApp(
          packageName: 'com.ichi2.anki.a',
          label: 'Parallel',
          granted: false,
        ),
      ],
      activePackage: 'com.ichi2.anki',
    );

    Future<Map<String, Object?>> run(
      String? app, {
      bool isAndroid = true,
      bool useAnkiConnect = false,
      List<String?>? chosen,
      bool accept = true,
    }) => ankiDroidAppForCli(
      isAndroid: isAndroid,
      useAnkiConnect: useAnkiConnect,
      listApps: () async => installed,
      choose: (String? p) async {
        chosen?.add(p);
        return accept;
      },
      app: app,
    );

    test('不给 app 只列出；给已装包名 / auto 走 choose；未装给 ArgumentError', () async {
      final List<String?> chosen = <String?>[];
      final Map<String, Object?> listed = await run(null, chosen: chosen);
      expect(listed['options'], <String>[
        'auto',
        'com.ichi2.anki',
        'com.ichi2.anki.a',
      ]);
      expect(chosen, isEmpty);

      await run('com.ichi2.anki.a', chosen: chosen);
      expect(chosen, <String?>['com.ichi2.anki.a']);
      // 当前就是自动（preferred 为 null）：选 auto 不再调 native。
      final Map<String, Object?> same = await run('auto', chosen: chosen);
      expect(same['changed'], isFalse);
      expect(chosen, hasLength(1));

      expect(() => run('com.example.none'), throwsArgumentError);
    });

    test('非 Android / 走 AnkiConnect / native 拒绝都给 StateError', () async {
      expect(() => run(null, isAndroid: false), throwsStateError);
      expect(() => run(null, useAnkiConnect: true), throwsStateError);
      expect(() => run('com.ichi2.anki', accept: false), throwsStateError);
    });
  });

  test('confirmWhen：只有命中的参数组合才要确认，与 confirm 取或', () {
    final SettingsCliAction partial = SettingsCliAction(
      run: (_, _) async => null,
      confirmWhen: (Map<String, String> args) => args['op'] == 'delete',
    );
    expect(
      partial.needsConfirm(const <String, String>{'op': 'delete'}),
      isTrue,
    );
    expect(
      partial.needsConfirm(const <String, String>{'op': 'status'}),
      isFalse,
    );
    final SettingsCliAction always = SettingsCliAction(
      run: (_, _) async => null,
      confirm: true,
    );
    expect(always.needsConfirm(const <String, String>{}), isTrue);
  });
}
