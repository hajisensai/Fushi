import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

final class _TestSession with PrefOverlayRevision implements PrefsOverlay {
  final Map<String, String> values = <String, String>{};
  @override
  bool get isActive => true;
  @override
  bool covers(String key) => key == 'font';
  @override
  String? overlayRaw(String key) => values[key];
  @override
  Map<String, String> overlaySnapshot() => Map<String, String>.of(values);
  @override
  Future<void> write(String key, String? raw) async {
    advanceOverlayRevision();
    if (raw == null) {
      values.remove(key);
    } else {
      values[key] = raw;
    }
  }

  @override
  void addListener(void Function() listener) {}
  @override
  void removeListener(void Function() listener) {}
}

void main() {
  late FushiDatabase db;
  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
  });
  tearDown(() async => db.close());

  Future<Map<String, int?>> change() async {
    final Map<String, int?> versions = <String, int?>{};
    await db.capturePreferenceVersions(
      () => db.setPref('theme', 's:blue'),
      versions,
    );
    return (jsonDecode(jsonEncode(versions)) as Map).cast<String, int?>();
  }

  test('作品叠加层在写口检查版本，重复撤销和切换会话拒绝改写', () async {
    final _TestSession session = _TestSession();
    db.prefsCore.attachOverlay(session);
    final Map<String, int?> receipt = <String, int?>{};
    Future<bool> revert() async {
      await db.prefsCore.setRaw('font', 's:original');
      return true;
    }

    await db.capturePreferenceVersions(
      () => db.prefsCore.setRaw('font', 's:new'),
      receipt,
    );
    expect(await db.restorePreferenceVersions(receipt, revert), isTrue);
    expect(await db.restorePreferenceVersions(receipt, revert), isNull);
    expect(session.overlayRaw('font'), 's:original');
    final Map<String, int?> other = <String, int?>{};
    await db.capturePreferenceVersions(
      () => db.prefsCore.setRaw('font', 's:new'),
      other,
    );
    session.replaceOverlaySession();
    expect(await db.restorePreferenceVersions(other, revert), isNull);
    expect(session.overlayRaw('font'), 's:new');
    expect(await db.getPref('font'), isNull);
  });

  test('事务内直写的值回执可读，外部等到提交才可见', () async {
    final Completer<void> ready = Completer<void>();
    final Completer<void> finish = Completer<void>();
    final Future<void> saved = db.capturePreferenceVersions(() async {
      await db.setPref('theme', 's:blue');
      expect(db.prefsCore.getUntyped('theme'), 'blue');
      ready.complete();
      await finish.future;
    }, <String, int?>{});
    await ready.future;
    expect(db.prefsCore.getUntyped('theme'), isNull);
    finish.complete();
    await saved;
    expect(db.prefsCore.getUntyped('theme'), 'blue');
  });

  test('同值重写和删除后重建都不能复用旧回执，其他行无影响', () async {
    final Map<String, int?> versions = await change();
    await db.setPref('other', 's:unchanged');
    expect(
      await db.restorePreferenceVersions(versions, () async {
        await db.setPref('theme', 's:blue');
        return true;
      }),
      isTrue,
    );
    expect(
      await db.restorePreferenceVersions(versions, () async => true),
      isNull,
    );
    final Map<String, int?> second = await change();
    await db.deletePref('theme');
    await db.setPref('theme', 's:blue');
    expect(
      await db.restorePreferenceVersions(second, () async => true),
      isNull,
    );
    expect(await db.getPref('other'), 's:unchanged');
  });

  test('并发写在事务之后提交，不能被旧回执覆盖', () async {
    final Map<String, int?> versions = await change();
    final Completer<void> checked = Completer<void>();
    final Completer<void> finish = Completer<void>();
    final Future<bool?> restoring = db.restorePreferenceVersions(
      versions,
      () async {
        checked.complete();
        await finish.future;
        await db.setPref('theme', 's:before');
        return true;
      },
    );
    await checked.future;
    final Future<void> edit = db.setPref('theme', 's:manual');
    finish.complete();
    expect(await restoring, isTrue);
    await edit;
    expect(db.prefsCore.getUntyped('theme'), 'manual');
    expect(await db.getPref('theme'), 's:manual');
  });

  test('混入额外写入时整笔回滚，乐观写凭据也收回', () async {
    final Map<String, int?> versions = await change();
    expect(
      await db.restorePreferenceVersions(versions, () async {
        await db.prefsCore.setRaw('theme', 's:before');
        await db.prefsCore.setRaw('other', 'b:true');
        return true;
      }),
      isNull,
    );
    expect(db.prefsCore.getUntyped('theme'), 'blue');
    expect(db.prefsCore.getUntyped('other'), isNull);
    expect(await db.getPref('theme'), 's:blue');
    expect(await db.getPref('other'), isNull);
  });
}
