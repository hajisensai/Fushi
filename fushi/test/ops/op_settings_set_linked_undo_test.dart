import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi/src/settings/created_file_undo.dart';
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/ops/op_descriptions_settings.dart';
import 'package:fushi/src/ops/settings_index.dart';
import 'package:fushi_cli/fushi_cli.dart';

import '../helpers/test_platform_services.dart';

class _AppRef implements WidgetRef {
  _AppRef(this.model);
  final AppModel model;
  @override
  T read<T>(ProviderListenable<T> provider) {
    if (identical(provider, appProvider)) return model as T;
    if (identical(provider, preferencesRepositoryProvider)) {
      return model.prefsRepo as T;
    }
    throw UnsupportedError('Unexpected provider: $provider');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('ref is not used by the settings.set undo');
}

const String _theme = 'appearance.theme';
const String _backdrop = 'appearance.page_backdrop.follow_accent';
const String _icon = 'appearance.follow_app_icon_accent';

/// pr3775：`config set appearance.theme` 与设置页点色卡同一入口，会顺带关掉正在
/// 生效的取色开关。AI 写操作必须可撤销：settings.set 的撤销要把被关掉的开关一并写回，
/// 没被改动的联动项不碰。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FushiDatabase db;
  late AppModel model;
  late Map<String, Object?> store;
  late List<String> writes;
  late OpCatalog catalog;

  /// 与真实路由同形的假设置读写：写主题键时按 pickAppThemeKey 的语义关掉开着的取色。
  List<CtlRoute> routes() => <CtlRoute>[
    CtlRoute.get('/api/admin/settings/:key', (CtlCall call) async {
      final String key = call.params['key']!;
      return <String, Object?>{'key': key, 'value': store[key]};
    }),
    CtlRoute('PUT', '/api/admin/settings/:key', (CtlCall call) async {
      final String key = call.params['key']!;
      writes.add(key);
      store[key] = call.body['value'];
      if (key == _theme) {
        if (store[_backdrop] == true) store[_backdrop] = false;
        if (store[_icon] == true) store[_icon] = false;
      }
      await db.setPrefs(<String, String>{
        key: PrefCodec.encode(store[key]),
        if (key == _theme) _backdrop: PrefCodec.encode(store[_backdrop]),
      });
      return <String, Object?>{'key': key, 'value': store[key]};
    }),
  ];

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    model = AppModel(testPlatformServices())..wireDatabaseForTesting(db);
    addTearDown(db.close);
    store = <String, Object?>{
      _theme: 'm3-baseline',
      _backdrop: true,
      _icon: false,
    };
    writes = <String>[];
    final List<CtlRoute> rs = routes();
    catalog = OpCatalog.build(
      rs,
      describeSettingsOps(
        OpDescribeKit(OpContext(ref: _AppRef(model)), rs),
      ).where((OpDescription d) => d.id == 'settings.set'),
    );
  });

  Future<OpInvocation> set(String key, Object? value) =>
      OpInvoker(catalog).invoke(
        'settings.set',
        <String, Object?>{'key': key, 'value': value},
        caller: OpCaller.model,
        captureUndo: true,
      );

  Future<OpUndoOutcome> undo(OpInvocation invocation) {
    final Map<String, Object?> payload =
        jsonDecode(jsonEncode(invocation.undo!.storagePayload))
            as Map<String, Object?>;
    return catalog['settings.set']!.undo!.revert(payload);
  }

  test(
    'direct SQL writes are visible in the receipt but private until commit',
    () async {
      final Map<String, int?> versions = <String, int?>{};
      await db.capturePreferenceVersions(() async {
        await db.setPref(_theme, PrefCodec.encode('blue'));
        expect(db.prefsCore.getUntyped(_theme), 'blue');
        expect(
          db.prefsCore.effectiveSnapshot()[_theme],
          PrefCodec.encode('blue'),
        );
      }, versions);
      expect(db.prefsCore.getUntyped(_theme), 'blue');
    },
  );

  test('created files use a content digest, not size', () async {
    final Directory dir = await Directory.systemTemp.createTemp(
      'created_file_undo_',
    );
    addTearDown(() async {
      await dir.delete(recursive: true);
    });
    final File file = File('${dir.path}/test.lua');
    await file.writeAsString('aaaa');
    final String digest = sha256.convert(utf8.encode('aaaa')).toString();
    await file.writeAsString('bbbb');
    expect(await removeCreatedFileIfCurrent(file, digest), isFalse);
    expect(await file.readAsString(), 'bbbb');
    await file.writeAsString('aaaa');
    expect(await removeCreatedFileIfCurrent(file, digest), isTrue);
    expect(await file.exists(), isFalse);
  });

  test('theme declares the two accent toggles it may switch off', () {
    expect(settingsIndexLinkedKeys(_theme), <String>[_backdrop, _icon]);
    expect(settingsIndexLinkedKeys(_backdrop), isEmpty);
    // 联动键必须是真实存在的设置项，否则撤销读它时 400。
    final String backdropSchema = File(
      'lib/src/settings/settings_schema_page_backdrop.dart',
    ).readAsStringSync();
    final String appearanceSchema = File(
      'lib/src/settings/settings_schema_appearance.dart',
    ).readAsStringSync();
    expect(backdropSchema, contains("id: '$_backdrop'"));
    expect(appearanceSchema, contains("id: '$_icon'"));
  });

  test('undo restores the theme and the accent toggle it switched off, '
      'without touching untouched linked toggles', () async {
    final OpInvocation invocation = await set(_theme, 'm3-blue');
    expect(store[_theme], 'm3-blue');
    expect(store[_backdrop], isFalse);

    writes.clear();
    final OpUndoOutcome outcome = await undo(invocation);

    expect(outcome.status, OpUndoStatus.done);
    expect(store[_theme], 'm3-baseline');
    expect(store[_backdrop], isTrue);
    expect(store[_icon], isFalse);
    expect(writes, <String>[_theme, _backdrop]);
  });

  test('a later edit of either linked toggle prevents all writes', () async {
    final OpInvocation invocation = await set(_theme, 'm3-blue');
    store[_icon] = true;
    writes.clear();
    expect((await undo(invocation)).status, OpUndoStatus.superseded);
    expect(writes, isEmpty);
    expect(store[_theme], 'm3-blue');
    expect(store[_icon], isTrue);
  });

  test(
    'direct DB write wins even when the route still returns the old projection',
    () async {
      final OpInvocation invocation = await set(_theme, 'm3-blue');
      await db.setPref(_theme, PrefCodec.encode('manual'));
      writes.clear();
      expect((await undo(invocation)).status, OpUndoStatus.superseded);
      expect(writes, isEmpty);
      expect(await db.getPref(_theme), PrefCodec.encode('manual'));
    },
  );

  test(
    'delete and recreate at the original value supersedes the receipt',
    () async {
      final OpInvocation invocation = await set(_theme, 'm3-blue');
      await db.deletePref(_theme);
      await db.setPref(_theme, PrefCodec.encode('m3-blue'));
      writes.clear();
      expect((await undo(invocation)).status, OpUndoStatus.superseded);
      expect(writes, isEmpty);
    },
  );

  test(
    'an extra key written during restore rolls the whole transaction back',
    () async {
      final Map<String, int?> versions = <String, int?>{};
      await db.capturePreferenceVersions(
        () => db.setPref(_theme, 's:blue'),
        versions,
      );
      final bool? restored = await db.restorePreferenceVersions(
        versions,
        () async {
          await db.setPref(_theme, 's:original');
          await db.setPref(_icon, 'b:false');
          return true;
        },
      );
      expect(restored, isNull);
      expect(await db.getPref(_theme), 's:blue');
      expect(await db.getPref(_icon), isNull);
    },
  );

  test('theme changed again since: superseded, nothing written', () async {
    final OpInvocation invocation = await set(_theme, 'm3-blue');
    store[_theme] = 'm3-teal';

    writes.clear();
    expect((await undo(invocation)).status, OpUndoStatus.superseded);
    expect(writes, isEmpty);
    expect(store[_backdrop], isFalse);
  });

  test(
    'settings without linked keys use their own preference version',
    () async {
      final OpInvocation invocation = await set(_icon, true);
      expect(invocation.undo!.payload['linked'], isEmpty);
      expect((await undo(invocation)).status, OpUndoStatus.done);
      expect(store[_icon], isFalse);
    },
  );
}
