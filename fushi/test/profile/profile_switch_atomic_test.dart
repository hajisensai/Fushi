import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/anki_settings_drift_store.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart';

import '../sync/temp_dir_cleanup.dart';

class _Store extends DriftAnkiSettingsStore {
  _Store(FushiDatabase db) : super(() => db);

  bool failAfterWrite = false;

  @override
  Future<void> write(String json) async {
    await super.write(json);
    if (failAfterWrite) throw StateError('interrupted after Anki write');
  }
}

class _Profiles extends ProfileRepository {
  _Profiles(super.db, super.anki);
  final List<int> snapshots = <int>[];
  Future<void> Function()? interruptAfterIdentity;

  @override
  Future<void> snapshotCurrentSettings(int profileId) {
    snapshots.add(profileId);
    return super.snapshotCurrentSettings(profileId);
  }

  @override
  Future<void> applyProfile(int profileId) async {
    final Future<void> Function()? interrupt = interruptAfterIdentity;
    if (interrupt != null) {
      expect(await getActiveProfileId(), profileId);
      await interrupt();
      throw StateError('interrupted after identity');
    }
    await super.applyProfile(profileId);
  }
}

class _Host {
  _Host(String path) : db = FushiDatabase(path);

  final FushiDatabase db;
  late final _Store store = _Store(db);
  late final AnkiConnectRepository anki = AnkiConnectRepository(
    settingsStore: store,
  );
  late final _Profiles profiles = _Profiles(db, anki);
  int applied = 0;
  late final ProfileViewModel vm = ProfileViewModel(profiles, () async {
    applied++;
  }, ProfileDraftCoordinator());

  bool disposed = false;
  bool closed = false;
  Future<void> open() async {
    addTearDown(close);
    await vm.loaded;
  }

  void disposeView() {
    if (disposed) return;
    disposed = true;
    vm.dispose();
  }

  Future<void> close() async {
    if (closed) return;
    closed = true;
    disposeView();
    await db.close();
  }

  Future<void> edit(String label, int order) async {
    await db.setPref('global_dict_css', label);
    await db.upsertDictionaryMeta(
      DictionaryMetadataCompanion(
        name: const Value('dict'),
        formatKey: const Value('yomitan'),
        type: const Value('term'),
        order: Value(order),
        metadataJson: const Value('{}'),
        hiddenLanguagesJson: const Value('[]'),
        collapsedLanguagesJson: const Value('[]'),
      ),
    );
    await anki.saveSettings(AnkiSettings(selectedDeckName: label));
  }

  Future<void> check(int id, String label, int order) async {
    expect(await profiles.getActiveProfileId(), id);
    expect(await db.getPref('global_dict_css'), label);
    expect((await db.getAllDictionaryMetadata()).single.order, order);
    expect((await anki.loadSettings()).selectedDeckName, label);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late String path;
  late _Host primary;
  late int a;
  late int b;
  setUp(() async {
    final Directory dir = await Directory.systemTemp.createTemp(
      'profile_switch_',
    );
    addTearDown(() => cleanupTempDir(dir));
    path = dir.path;
    primary = _Host(path);
    await primary.open();
    a = await primary.profiles.getActiveProfileId();
    await primary.edit('A', 1);
    await primary.vm.createProfile('Second');
    b = await primary.profiles.getActiveProfileId();
    await primary.edit('B', 2);
    await primary.vm.switchProfile(a);
    await primary.check(a, 'A', 1);
  });

  for (final bool afterAnki in <bool>[false, true]) {
    test(
      afterAnki ? '写完 Anki 后失败，重新开库仍整套保留 A' : '写完身份后中断，重新开库仍整套保留 A',
      () async {
        final int applied = primary.applied;
        final String? version = await primary.db.getPref(
          FushiDatabase.prefsVersionKey,
        );
        if (!afterAnki) {
          final _Host observer = _Host(path);
          await observer.open();
          // 写入身份的事务中断前，另一连接只能读到完整的旧配置。
          primary.profiles.interruptAfterIdentity = () =>
              observer.check(a, 'A', 1);
        }
        primary.store.failAfterWrite = afterAnki;
        await expectLater(primary.vm.switchProfile(b), throwsStateError);
        expect(primary.applied, applied);
        expect(primary.vm.debugState.activeProfileId, a);
        expect(primary.vm.debugState.pendingProfile, isNull);
        await primary.check(a, 'A', 1);
        await primary.close();
        final _Host reopened = _Host(path);
        await reopened.open();
        await reopened.check(a, 'A', 1);
        expect(
          await reopened.db.getPref(FushiDatabase.prefsVersionKey),
          version,
        );
        await reopened.vm.switchProfile(b);
        await reopened.check(b, 'B', 2);
      },
    );
  }

  test('跨进程刷新销毁旧弹窗时不做快照，切回 A 保留原设置', () async {
    final _Host popup = _Host(path);
    await popup.open();
    expect(popup.vm.debugState.activeProfileId, a);
    await primary.vm.switchProfile(b);
    await popup.check(b, 'B', 2);
    popup.profiles.snapshots.clear();
    popup.disposeView();
    expect(popup.profiles.snapshots, isEmpty);
    await primary.vm.switchProfile(a);
    await primary.check(a, 'A', 1);
  });

  test('另一个进程先切到 B，旧弹窗切回 A 时保存的仍是 B', () async {
    final _Host popup = _Host(path);
    await popup.open();
    await primary.vm.switchProfile(b);
    await primary.edit('B updated', 3);
    expect(popup.vm.debugState.activeProfileId, a);
    await popup.vm.switchProfile(a);
    await popup.check(a, 'A', 1);
    await popup.vm.switchProfile(b);
    await popup.check(b, 'B updated', 3);
  });
}
