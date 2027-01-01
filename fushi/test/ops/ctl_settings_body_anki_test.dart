import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show AdjacentStrings, SimpleStringLiteral;
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show MethodCall, MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/anki_settings_actions.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/anki/ankiconnect_port_repair.dart'
    show AnkiConnectPortWriteStatus;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_settings_body_anki.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/ctl_settings_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/settings_index.dart'
    show guardSettingsCliInput, isModelWritableSetting;
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_cli/fushi_cli.dart' show CtlCall, CtlFailure, CtlRoute;
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:material_ui/material_ui.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/test_platform_services.dart';

bool _isCardCreationId(String value) {
  const String prefix = 'card_creation.';
  if (!value.startsWith(prefix) || value.length == prefix.length) return false;
  for (int i = prefix.length; i < value.length; i++) {
    final int u = value.codeUnitAt(i);
    final bool ok =
        (u >= 0x61 && u <= 0x7A) ||
        (u >= 0x30 && u <= 0x39) ||
        u == 0x5F ||
        u == 0x2E;
    if (!ok) return false;
  }
  return true;
}

List<SettingsItem> _allItems() => <SettingsItem>[
  for (final CtlBodyPage page in buildCtlAnkiBodyPages()) ...page.items,
];

String _name(SettingsItem item) => item.id.substring(kCtlAnkiIdPrefix.length);

void main() {
  group('buildCtlAnkiBodyPages 声明的完整性', () {
    test('每页有面包屑与条目；id 全局唯一且都带 card_creation.anki.cli. 前缀', () {
      final List<CtlBodyPage> pages = buildCtlAnkiBodyPages();
      expect(pages, isNotEmpty);
      for (final CtlBodyPage page in pages) {
        expect(page.breadcrumb, isNotEmpty);
        expect(page.items, isNotEmpty, reason: page.breadcrumb);
      }
      final List<String> ids = <String>[
        for (final SettingsItem item in _allItems()) item.id,
      ];
      expect(ids.toSet().length, ids.length, reason: '存在重复 id');
      for (final String id in ids) {
        expect(id, startsWith('card_creation.anki.'));
        expect(id, startsWith(kCtlAnkiIdPrefix));
        expect(id, matches(RegExp(r'^[a-z0-9_.]+$')), reason: id);
      }
    });

    test('不与 schema 现有的 card_creation.* id 重复', () {
      final DartSource schema = DartSource.file(
        'lib/src/settings/settings_schema_card_creation.dart',
      );
      final Set<String> existing = <String>{
        for (final SimpleStringLiteral lit in nodesOf<SimpleStringLiteral>(
          schema.unit,
        ))
          if (lit.parent is! AdjacentStrings && _isCardCreationId(lit.value))
            lit.value,
        for (final AdjacentStrings lit in nodesOf<AdjacentStrings>(schema.unit))
          if (lit.stringValue case final String v when _isCardCreationId(v)) v,
      };
      expect(existing, isNotEmpty);
      for (final SettingsItem item in _allItems()) {
        expect(existing, isNot(contains(item.id)), reason: item.id);
      }
    });

    test('每个 SettingsActionItem 都声明了 cli；破坏性动作要求 confirm', () {
      final List<SettingsActionItem> actions = _allItems()
          .whereType<SettingsActionItem>()
          .toList();
      expect(actions, isNotEmpty);
      for (final SettingsActionItem action in actions) {
        final SettingsCliAction? cli = action.cli;
        expect(cli, isNotNull, reason: action.id);
        expect(
          cli!.run != null || cli.sameAsTap || cli.unsupportedHint != null,
          isTrue,
          reason: action.id,
        );
        if (action.destructive) {
          expect(cli.confirm, isTrue, reason: '${action.id} 是破坏性动作');
        }
      }
    });

    test('会改写 Anki 数据 / 卡片的动作都要 confirm；只读动作不强制', () {
      final Map<String, SettingsActionItem> byName =
          <String, SettingsActionItem>{
            for (final SettingsActionItem a
                in _allItems().whereType<SettingsActionItem>())
              _name(a): a,
          };
      for (final String name in <String>[
        'dedup_run',
        'lapis_restore',
        'lapis_restore_factory',
        'reposition',
        'reposition_undo',
        'video_template_restore',
      ]) {
        expect(byName[name], isNotNull, reason: name);
        expect(byName[name]!.cli!.confirm, isTrue, reason: name);
      }
      for (final String name in <String>[
        'fetch',
        'dedup_scan',
        'reposition_preview',
        'lapis_backup_list',
      ]) {
        expect(byName[name], isNotNull, reason: name);
        expect(byName[name]!.cli!.confirm, isFalse, reason: name);
      }
    });

    test('机密文本 secret:true；动作参数里没有 secret 参数', () {
      final SettingsTextItem apiKey = _allItems()
          .whereType<SettingsTextItem>()
          .singleWhere((SettingsTextItem i) => _name(i) == 'connect_api_key');
      expect(apiKey.secret, isTrue);
      for (final SettingsTextItem item
          in _allItems().whereType<SettingsTextItem>()) {
        if (item.id.contains('api_key') || item.id.contains('password')) {
          expect(item.secret, isTrue, reason: item.id);
        }
      }
      for (final SettingsActionItem action
          in _allItems().whereType<SettingsActionItem>()) {
        for (final SettingsCliParam p
            in action.cli?.params ?? const <SettingsCliParam>[]) {
          expect(p.secret, isFalse, reason: '${action.id}.${p.name}');
        }
      }
    });

    test('制卡时会自动启动的 Anki 程序位置：AI 助手写不进（BUG-6457）', () {
      final SettingsTextItem exe = _allItems()
          .whereType<SettingsTextItem>()
          .singleWhere(
            (SettingsTextItem i) => _name(i) == 'desktop_executable',
          );
      expect(isModelWritableSetting(exe.id, exe), isFalse);
    });

    test('自绘行恰好声明 cliValue 或 cliList 之一，并带搜索标题', () {
      final List<SettingsCustomItem> customs = _allItems()
          .whereType<SettingsCustomItem>()
          .toList();
      expect(customs, isNotEmpty);
      for (final SettingsCustomItem item in customs) {
        expect(
          (item.cliValue != null) != (item.cliList != null),
          isTrue,
          reason: item.id,
        );
        expect(item.searchTitle, isNotEmpty, reason: item.id);
      }
    });

    test('页面里用户能做的操作都有对应条目（覆盖清单）', () {
      final Set<String> names = <String>{
        for (final SettingsItem i in _allItems()) _name(i),
      };
      const List<String> expected = <String>[
        'connect_host',
        'connect_port',
        'connect_api_key',
        'connect_port_auto_fix',
        'connect_addon_install',
        'desktop_auto_launch',
        'desktop_executable',
        'desktop_executable_detect',
        'desktop_launch',
        'srs_mining_target',
        'srs_mining_background',
        'srs_auto_reposition',
        'batch_mining',
        'queue_undelivered_mines',
        'pending_mine_landing',
        'fetch',
        'create_lapis',
        'deck',
        'note_type',
        'reposition',
        'reposition_auto',
        'allow_duplicates',
        'duplicate_scope',
        'overwrite_scope',
        'compact_glossaries',
        'tags',
        'tag_include_hibiki',
        'tag_include_category',
        'tag_book_name',
        'tag_speech_subtitle',
        'speech_subtitle_tag',
        'tag_char_position',
        'lapis_font_scale',
        'lapis_apply',
        'lapis_backup',
        'lapis_restore',
        'lapis_restore_factory',
        'dedup_auto',
        'dedup_auto_delete',
        'dedup_scan',
        'dedup_run',
        // 「卡片媒体」页的行已是 schema 行（card_media_schema_test.dart），不在这里。
        'field_mappings',
        'video_template_apply',
      ];
      for (final String name in expected) {
        expect(names, contains(name));
      }
    });
  });

  // 视频模板服务改抛带码异常后，ctl / AI 通道必须仍回 409 + 整句文案（改之前是
  // StateError → guardSettingsCliInput → 409）；落成 500 internal + 码名就是回归。
  group('视频模板带码错误 → ctl 失败', () {
    Future<CtlFailure> failureOf(AnkiVideoTemplateException error) async {
      try {
        // 与真实路由同一层叠：config run 外面包着 guardSettingsCliInput。
        await guardSettingsCliInput<void>(
          () => guardCtlAnkiVideoTemplate<void>(() async => throw error),
        );
      } on CtlFailure catch (failure) {
        return failure;
      }
      fail('应当抛 CtlFailure');
    }

    test('除字段名不合法外的每个码都是 409 conflict，消息是整句文案而不是码名', () async {
      for (final AnkiVideoTemplateErrorCode code
          in AnkiVideoTemplateErrorCode.values) {
        if (code == AnkiVideoTemplateErrorCode.invalidField) continue;
        final CtlFailure failure = await failureOf(
          AnkiVideoTemplateException(
            code,
            cause: StateError('partial write'),
            rollbackCause: const AnkiVideoTemplateException(
              AnkiVideoTemplateErrorCode.rollbackRejected,
            ),
          ),
        );
        expect(failure.status, 409, reason: code.name);
        expect(failure.code, 'conflict', reason: code.name);
        expect(failure.message, isNotEmpty, reason: code.name);
        expect(
          failure.message,
          isNot(contains('AnkiVideoTemplateException')),
          reason: code.name,
        );
        expect(failure.message, isNot(contains(code.name)), reason: code.name);
      }
    });

    test('没映射句子音频：409 + 页面上那句提示', () async {
      final CtlFailure failure = await failureOf(
        const AnkiVideoTemplateException(
          AnkiVideoTemplateErrorCode.audioMappingRequired,
        ),
      );
      expect(failure.status, 409);
      expect(failure.message, t.anki_video_template_audio_required);
    });

    test('字段名不合法是调用方参数的问题：400 bad_request', () async {
      final CtlFailure failure = await failureOf(
        const AnkiVideoTemplateException(
          AnkiVideoTemplateErrorCode.invalidField,
        ),
      );
      expect(failure.status, 400);
      expect(failure.code, 'bad_request');
      expect(failure.message, t.anki_video_template_error_field_invalid);
    });

    test('不是带码异常的错误原样穿过，由外层照旧映射', () async {
      await expectLater(
        guardCtlAnkiVideoTemplate<void>(() async => throw StateError('x')),
        throwsStateError,
      );
      expect(await guardCtlAnkiVideoTemplate<int>(() async => 7), 7);
    });
  });

  group('Lapis 自定义区域 JSON', () {
    const String valid =
        '[{"id":"b1","anchor":"top","fields":["Sentence","Picture"]}]';

    test('解析后再编码保持语义不变', () {
      final List<LapisCustomBlock> blocks = parseCtlLapisBlocks(valid);
      expect(blocks, hasLength(1));
      expect(blocks.single.id, 'b1');
      expect(blocks.single.anchor, LapisBlockAnchor.top);
      expect(blocks.single.fields, <String>['Sentence', 'Picture']);
      expect(
        parseCtlLapisBlocks(encodeCtlLapisBlocks(blocks)).single.fields,
        blocks.single.fields,
      );
    });

    test('空串 = 清空全部区域', () {
      expect(parseCtlLapisBlocks('  '), isEmpty);
      expect(parseCtlLapisBlocks('[]'), isEmpty);
    });

    test('不合法输入整体拒绝，不静默丢弃', () {
      expect(() => parseCtlLapisBlocks('{}'), throwsFormatException);
      expect(() => parseCtlLapisBlocks('not json'), throwsFormatException);
      expect(
        () => parseCtlLapisBlocks('[{"id":"B 1","anchor":"top","fields":[]}]'),
        throwsFormatException,
      );
      expect(
        () =>
            parseCtlLapisBlocks('[{"id":"b1","anchor":"nowhere","fields":[]}]'),
        throwsFormatException,
      );
      expect(
        () => parseCtlLapisBlocks(
          '[{"id":"b1","anchor":"top","fields":[]},'
          '{"id":"b1","anchor":"bottom","fields":[]}]',
        ),
        throwsFormatException,
      );
    });
  });

  group('字段映射记录', () {
    const AnkiNoteType noteType = AnkiNoteType(
      id: 7,
      name: 'Lapis',
      fields: <String>['Expression', 'Sentence'],
    );
    final AnkiSettings settings = const AnkiSettings().copyWith(
      selectedNoteTypeId: 7,
      selectedNoteTypeName: 'Lapis',
      availableNoteTypes: const <AnkiNoteType>[noteType],
      fieldMappings: const <String, String>{'Expression': '{expression}'},
    );

    test('每个字段一条，未映射的 mapping 为空串', () {
      expect(ankiFieldMappingRecords(settings), <Map<String, Object?>>[
        <String, Object?>{'id': 'Expression', 'mapping': '{expression}'},
        <String, Object?>{'id': 'Sentence', 'mapping': ''},
      ]);
    });

    test('没选笔记类型时为空', () {
      expect(ankiFieldMappingRecords(const AnkiSettings()), isEmpty);
    });
  });

  group('与页面共用的文案映射', () {
    test('端口修复：没找到空闲端口 / 写入成功 / 插件配置缺失', () {
      expect(
        ankiPortRepairMessage(const AnkiPortRepairOutcome()),
        t.anki_connect_port_auto_fix_none,
      );
      expect(
        ankiPortRepairMessage(
          const AnkiPortRepairOutcome(
            port: 8800,
            status: AnkiConnectPortWriteStatus.updated,
          ),
        ),
        t.anki_connect_port_auto_fix_done(port: 8800),
      );
      expect(
        ankiPortRepairMessage(
          const AnkiPortRepairOutcome(
            port: 8800,
            status: AnkiConnectPortWriteStatus.addonNotFound,
          ),
        ),
        t.anki_connect_port_auto_fix_manual(port: 8800),
      );
    });

    test('启动 Anki 与代装插件的每个状态都有文案', () {
      for (final AnkiDesktopLaunchStatus status
          in AnkiDesktopLaunchStatus.values) {
        expect(
          ankiLaunchMessage(AnkiDesktopLaunchResult(status, detail: 'x')),
          isNotEmpty,
          reason: status.name,
        );
      }
      for (final AnkiAddonInstallStatus status
          in AnkiAddonInstallStatus.values) {
        expect(
          ankiAddonInstallMessage(AnkiAddonInstallResult(status, detail: 'x')),
          isNotEmpty,
          reason: status.name,
        );
      }
    });

    test('Lapis 备份：Anki 里没有 Lapis 时给「找不到」', () {
      expect(lapisBackupMessage(null), t.anki_lapis_not_found);
    });
  });

  group('BUG-6326：config run 透传嵌套 ok: false，Anki 动作失败不静默返回 0', () {
    testWidgets(
      'lapis_apply / lapis_backup / lapis_restore_factory / create_lapis / '
      'reposition 的失败 / 部分失败在嵌套 result 与顶层都标出来',
      (WidgetTester tester) async {
        final Directory tmpDir = Directory.systemTemp.createTempSync(
          'ctl_anki_body_test_',
        );
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              (MethodCall call) async => tmpDir.path,
            );
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel('plugins.flutter.io/path_provider'),
                null,
              );
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final FushiDatabase db = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        addTearDown(db.close);
        final PreferencesRepository prefs = PreferencesRepository(db);
        await tester.runAsync(prefs.loadFromDb);
        final DictionaryRepository dictRepo = DictionaryRepository(db);
        await tester.runAsync(dictRepo.loadFromDb);
        addTearDown(dictRepo.dispose);
        final AppModel appModel = AppModel(testPlatformServices())
          ..wireDatabaseForTesting(db, dictionaryRepository: dictRepo)
          ..wirePreferencesForTesting(prefs);
        // 预配一个已选牌组 + 笔记类型，使 Lapis / Reposition 面板可见。
        final _FailingAnkiRepo repo = _FailingAnkiRepo(
          const AnkiSettings(
            selectedDeckId: 1,
            selectedDeckName: 'Mining',
            selectedNoteTypeId: 2,
            selectedNoteTypeName: 'Lapis',
            availableDecks: <AnkiDeck>[AnkiDeck(id: 1, name: 'Mining')],
            availableNoteTypes: <AnkiNoteType>[
              AnkiNoteType(
                id: 2,
                name: 'Lapis',
                fields: <String>['Expression', 'FreqSort'],
              ),
            ],
            fieldMappings: <String, String>{
              'Expression': '{expression}',
              'FreqSort': '{frequency-harmonic-rank}',
            },
            repositionSource: AnkiRepositionSource.field,
          ),
        );
        final AnkiViewModel vm = AnkiViewModel(repo);
        late List<CtlRoute> routes;

        await tester.pumpWidget(
          ProviderScope(
            overrides: <Override>[
              appProvider.overrideWith((Ref ref) => appModel),
              ankiViewModelProvider.overrideWith((Ref ref) => vm),
            ],
            child: MaterialApp(
              navigatorKey: appModel.navigatorKey,
              home: Consumer(
                builder: (BuildContext context, WidgetRef ref, Widget? _) {
                  routes = buildSettingsCtlRoutes(
                    OpContext(ref: ref, focusMainWindow: () async {}),
                  );
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        Future<Map<String, Object?>> runAction(
          String suffix, {
          Map<String, Object?> body = const <String, Object?>{},
        }) async {
          final CtlRoute route = routes.singleWhere(
            (CtlRoute r) =>
                r.method == 'POST' &&
                r.pattern == '/api/admin/settings/:key/run',
          );
          final Object? raw = await tester.runAsync<Object?>(
            () => route.invoke(
              CtlCall(
                method: 'POST',
                path: '/api/admin/settings/$kCtlAnkiIdPrefix$suffix/run',
                params: <String, String>{'key': '$kCtlAnkiIdPrefix$suffix'},
                body: body,
              ),
            ),
          );
          return (raw! as Map<Object?, Object?>).cast<String, Object?>();
        }

        // 1. lapis_apply → notFound
        final Map<String, Object?> applyRes = await runAction('lapis_apply');
        expect(applyRes['ok'], isFalse);
        expect((applyRes['result']! as Map)['result'], 'notFound');
        expect((applyRes['result']! as Map)['ok'], isFalse);

        // 2. lapis_backup → outcome == null
        final Map<String, Object?> backupRes = await runAction('lapis_backup');
        expect(backupRes['ok'], isFalse);
        expect((backupRes['result']! as Map)['ok'], isFalse);

        // 3. lapis_restore_factory → notFound
        final Map<String, Object?> restoreRes = await runAction(
          'lapis_restore_factory',
          body: const <String, Object?>{'confirm': true},
        );
        expect(restoreRes['ok'], isFalse);
        expect((restoreRes['result']! as Map)['result'], 'notFound');
        expect((restoreRes['result']! as Map)['ok'], isFalse);

        // 4. create_lapis → failed
        final Map<String, Object?> createRes = await runAction('create_lapis');
        expect(createRes['ok'], isFalse);
        expect((createRes['result']! as Map)['outcome'], 'failed');
        expect((createRes['result']! as Map)['ok'], isFalse);

        // 5. reposition → 写成 1 张、失败 1 张：部分失败，不算整体失败
        final Map<String, Object?> repoRes = await runAction(
          'reposition',
          body: const <String, Object?>{
            'confirm': true,
            'args': <String, Object?>{'source': 'field'},
          },
        );
        expect(repoRes.containsKey('ok'), isFalse);
        expect(repoRes['partial'], isTrue);
        expect((repoRes['result']! as Map)['failed'], 1);
        expect((repoRes['result']! as Map)['partial'], isTrue);
      },
    );
  });
}

class _FailingAnkiRepo extends BaseAnkiRepository {
  _FailingAnkiRepo(this._settings);

  AnkiSettings _settings;

  @override
  bool get supportsNoteTypeEditing => true;

  @override
  bool get supportsDeckReposition => true;

  @override
  Future<AnkiSettings> loadSettings() async => _settings;

  @override
  Future<void> saveSettings(AnkiSettings settings) async {
    _settings = settings;
  }

  @override
  Future<AnkiFetchResult> fetchConfiguration() async =>
      const AnkiFetchResult.error('offline');

  @override
  Future<bool> createDeck(String name) async => false;

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async => false;

  @override
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(
    String modelName,
  ) async => null;

  @override
  Future<List<AnkiCardInfo>> listNewCards(String deckName) async =>
      <AnkiCardInfo>[
        AnkiCardInfo(
          cardId: 101,
          noteId: 1,
          ord: 0,
          deckName: 'Mining',
          modelName: 'Lapis',
          queue: 0,
          type: 0,
          due: 5,
          fields: <String, String>{'Expression': '猫', 'FreqSort': '10'},
        ),
        AnkiCardInfo(
          cardId: 102,
          noteId: 2,
          ord: 0,
          deckName: 'Mining',
          modelName: 'Lapis',
          queue: 0,
          type: 0,
          due: 1,
          fields: <String, String>{'Expression': '犬', 'FreqSort': '20'},
        ),
      ];

  @override
  Future<AnkiCardDueWriteResult> setNewCardPositions(
    List<AnkiCardDueUpdate> updates,
  ) async => const AnkiCardDueWriteResult(
    written: 1,
    failures: <int, String>{102: 'invalidState'},
  );

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async => const MineOutcome.notConfigured();

  @override
  Future<bool> isDuplicate(String expression, String reading) async => false;
}
