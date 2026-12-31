import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/settings_flow_ops_content_language.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/settings_index.dart';
import 'package:fushi/src/settings/settings_schema_general.dart';
import 'package:fushi/src/settings/settings_schema_lookup.dart';
import 'package:fushi/src/settings/content_language_cli.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';

/// 默认内容语言 / 查词输入法语言：config get/set 写穿偏好，非法值 400。
void main() {
  late FushiDatabase db;
  late PreferencesRepository prefs;
  late AppModel appModel;
  late SettingsContext sc;

  // 值声明在拥有者行上（SettingsNavigationItem.cliValue），控制通道经设置索引
  // 读写；迁移前的旧键经 kSettingsIndexKeyAliases 解析到同一行。
  // 只索引这两行所在的分类：整棵树里别的分类的可见谓词会拉起读库的
  // provider，挂在 fake-async 里的查询让 tearDown 的 db.close() 永远等不到。
  SettingsIndexEntry entryOf(String key) => requireSettingsIndexEntry(
    buildSettingsIndex(
      sc,
      destinations: <SettingsDestination>[
        buildGeneralDestination(),
        buildLookupDestination(),
      ],
      bodyPages: const <CtlBodyPage>[],
    ),
    key,
  );
  SettingsCliValue valueOf(String key) => entryOf(key).cliValue!;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final Directory tempDir = Directory.systemTemp.createTempSync(
      'fushi_lang_cli_',
    );
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });
    appModel = AppModel(testPlatformServices())
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: tempDir)
      ..wireDatabaseForTesting(db);
  });

  tearDown(() => db.close());

  Future<void> pumpContext(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        // 生产里 SettingsContext 的 appModel 就是作用域里的 appProvider：两头一致，
        // 经 Provider 读域服务的设置项才和经 appModel 读的落在同一份偏好上。
        overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
        child: MaterialApp(
          home: Consumer(
            builder: (BuildContext context, WidgetRef ref, _) {
              sc = SettingsContext(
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

  test('parse: none/empty = unset, tags case-insensitive, unknown throws', () {
    expect(parseCtlContentLanguage(''), '');
    expect(parseCtlContentLanguage('NONE'), '');
    expect(parseCtlContentLanguage('zh-hans'), 'zh-Hans');
    expect(parseCtlContentLanguage('HI'), 'hi');
    expect(() => parseCtlContentLanguage('xx'), throwsArgumentError);
    expect(ctlContentLanguageOptions(), containsAll(<String>['ja', 'hi']));
    expect(ctlContentLanguageOptions().first, kCtlContentLanguageUnset);
  });

  testWidgets('default content language writes through', (
    WidgetTester tester,
  ) async {
    await pumpContext(tester);
    final SettingsIndexEntry row = entryOf('appearance.content_language');
    // 是设置行本身（带所属分类，伴屏 / 搜索同源），不是另登记的流程入口。
    expect(row.destinationId, SettingsDestinationId.general);
    expect(row.kind, 'value');
    expect(
      entryOf('appearance.content_language.cli.value').key,
      'appearance.content_language',
    );
    final SettingsCliValue cli = valueOf('appearance.content_language');
    expect(cli.read(sc), 'none');
    expect(cli.options!(sc), ctlContentLanguageOptions());
    await cli.write(sc, 'ja');
    expect(prefs.defaultContentLanguage, 'ja');
    expect(cli.read(sc), 'ja');
    await expectLater(cli.write(sc, 'klingon'), throwsArgumentError);
    expect(prefs.defaultContentLanguage, 'ja');
    await cli.write(sc, 'none');
    expect(prefs.defaultContentLanguage, '');
  });

  testWidgets('item content language: book / video write through', (
    WidgetTester tester,
  ) async {
    await pumpContext(tester);
    final SettingsCliAction cli =
        (defaultContentLanguageFlowOps().singleWhere(
                  (SettingsItem i) => i.id == kCtlItemLanguageId,
                )
                as SettingsActionItem)
            .cli!;
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'Bk',
        title: 'Bk',
        epubPath: '/Bk.epub',
        extractDir: rootRegistry.toStored('/Bk'),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1000,
      ),
    );
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'v1',
        title: 'V',
        videoPath: rootRegistry.toStored('/v.mp4'),
      ),
    );

    Future<Object?> run(Map<String, String> args) => cli.run!(sc, args);

    expect(await run(<String, String>{'key': 'book:Bk'}), <String, Object?>{
      'key': 'book:Bk',
      'language': 'auto',
    });
    await run(<String, String>{'key': 'book:Bk', 'language': 'zh-hant'});
    expect((await db.getEpubBook('Bk'))!.language, 'zh-Hant');
    await run(<String, String>{'key': 'book:Bk', 'language': 'auto'});
    expect((await db.getEpubBook('Bk'))!.language, isNull);

    await run(<String, String>{'key': 'video:v1', 'language': 'ja'});
    expect((await db.getVideoBookByBookUid('v1'))!.language, 'ja');

    // 整部作品：成员「自动」时报出继承值，成员列本身不动。
    final int cid = await db.createMediaCollection('S');
    await db.addToCollection(cid, MediaKind.epub, 'Bk');
    expect(
      await run(<String, String>{'key': 'collection:$cid', 'language': 'ko'}),
      <String, Object?>{'key': 'collection:$cid', 'language': 'ko'},
    );
    expect(await run(<String, String>{'key': 'book:Bk'}), <String, Object?>{
      'key': 'book:Bk',
      'language': 'auto',
      'inherited': 'ko',
    });
    await run(<String, String>{'key': 'collection:$cid', 'language': 'auto'});
    expect((await db.getMediaCollectionById(cid))!.contentLanguage, isNull);
    await expectLater(
      run(<String, String>{'key': 'collection:9999', 'language': 'ja'}),
      throwsArgumentError,
    );

    await expectLater(
      run(<String, String>{'key': 'book:Bk', 'language': 'none'}),
      throwsArgumentError,
    );
    await expectLater(
      run(<String, String>{'key': 'book:nope', 'language': 'ja'}),
      throwsArgumentError,
    );
    await expectLater(
      run(<String, String>{'key': 'game:g', 'language': 'ja'}),
      throwsArgumentError,
    );

    // 上锁 = 不存在：读写都是同一句话，也没写进去；解锁后照常。
    addTearDown(MediaLockSession.instance.resetForTest);
    await db.setMediaLocked(TagHostKind.epub, 'Bk', true);
    await db.setMediaLocked(TagHostKind.video, 'v1', true);
    await db.setMediaLocked(
      TagHostKind.collection,
      collectionTagEntryKey(cid),
      true,
    );
    final List<String> keys = <String>[
      'book:Bk',
      'video:v1',
      'collection:$cid',
    ];
    for (final String key in keys) {
      for (final String? language in <String?>[null, 'en']) {
        await expectLater(
          run(<String, String>{'key': key, 'language': ?language}),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => '${e.message}',
              'message',
              startsWith('没有'),
            ),
          ),
          reason: key,
        );
      }
    }
    expect((await db.getEpubBook('Bk'))!.language, isNull);
    MediaLockSession.instance.unlock();
    for (final String key in keys) {
      await run(<String, String>{'key': key, 'language': 'en'});
    }
    expect((await db.getEpubBook('Bk'))!.language, 'en');
  });

  testWidgets('lookup IME language writes through', (
    WidgetTester tester,
  ) async {
    await pumpContext(tester);
    expect(entryOf('lookup.ime_language.cli.value').key, 'lookup.ime_language');
    final SettingsCliValue cli = valueOf('lookup.ime_language');
    expect(cli.read(sc), 'none');
    // 写入会经 method channel 持久化给原生查词框：真异步，放 runAsync。
    await tester.runAsync(() async {
      await cli.write(sc, 'ko');
      expect(prefs.lookupImeLanguage, 'ko');
      expect(cli.read(sc), 'ko');
      await cli.write(sc, '');
      expect(prefs.lookupImeLanguage, '');
    });
  });
}
