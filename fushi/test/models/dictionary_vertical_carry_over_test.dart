import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/dictionary_lookup_service.dart';
import 'package:fushi/src/models/dictionary_maintenance_service.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:path/path.dart' as p;

import '../helpers/memory_prefs.dart';

class _FakeRepo extends Fake implements DictionaryRepository {
  _FakeRepo(this.dictionaries);

  @override
  final List<Dictionary> dictionaries;
}

class _FakeLookup extends Fake implements DictionaryLookupService {}

class _FakeHost extends Fake implements DictionaryServicesHost {
  _FakeHost(this.dictRepo, this.prefsRepo, this.dictionaryResourceDirectory);

  @override
  final DictionaryRepository dictRepo;
  @override
  final PreferencesRepository prefsRepo;
  @override
  final Directory dictionaryResourceDirectory;
}

/// 旧版用户逐本设的「竖排」升级后不能丢：排向改成只看词典目录里的声明标记，存量词典没有
/// 这份标记，启动时按旧名单补上。
void main() {
  late Directory root;
  late PreferencesRepository prefs;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('fushi_vertical_carry_over');
    addTearDown(() => root.deleteSync(recursive: true));
    for (final String name in <String>['大辞林', '明鏡']) {
      Directory(p.join(root.path, name)).createSync();
    }
    prefs = await openMemoryPrefs();
  });

  bool marked(String name) =>
      File(p.join(root.path, name, kVerticalTextFlagFile)).existsSync();

  Future<void> carryOver() => DictionaryMaintenanceService(
    _FakeHost(
      _FakeRepo(<Dictionary>[
        for (final (int i, String name) in <String>['大辞林', '明鏡'].indexed)
          Dictionary(name: name, formatKey: 'mdict', order: i),
      ]),
      prefs,
      root,
    ),
    _FakeLookup(),
  ).carryOverVerticalDictionaries();

  test('旧名单里装着的词典补上竖排标记，别的不动，名单外的名字不碰', () async {
    await prefs.setPref(
      'dict_browse_vertical_dictionaries',
      '["大辞林","没装的","../外面"]',
    );
    await carryOver();
    expect(marked('大辞林'), isTrue);
    expect(marked('明鏡'), isFalse);
    expect(root.listSync(), hasLength(2));

    // 重导这本词典（目录换新）后再启动，照样接得上。
    File(p.join(root.path, '大辞林', kVerticalTextFlagFile)).deleteSync();
    await carryOver();
    expect(marked('大辞林'), isTrue);
  });

  test('旧总开关关着（当时一律横排显示）的不补；没设过 / 名单坏了也不补', () async {
    await carryOver();
    await prefs.setPref('dict_browse_vertical_dictionaries', '{坏');
    await carryOver();
    await prefs.setPref('dict_browse_vertical_dictionaries', '["大辞林"]');
    await prefs.setPref('dict_browse_vertical_enabled', false);
    await carryOver();
    expect(marked('大辞林'), isFalse);
  });

  test('启动时先补标记再装载词典：原生侧打开词典时只读一次标记', () {
    final String src = File('lib/src/models/app_model.dart').readAsStringSync();
    final int carry = src.indexOf('carryOverVerticalDictionaries()');
    final int load = src.indexOf(
      "_guardInitIo('rebuild-dict-paths', dictionaryLookup.scheduleEngine())",
    );
    expect(carry, greaterThan(0));
    expect(load, greaterThan(carry));
  });
}
