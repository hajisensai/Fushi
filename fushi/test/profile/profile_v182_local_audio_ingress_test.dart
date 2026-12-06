import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../helpers/fake_anki_repository.dart';
import '../helpers/test_storage_roots.dart';

/// 第 3 批 D2-app：旧版（schemaVersion < 183）导出的 Profile 文档里，本地发音库登记按 v182 语义
/// 记副本（support 顶层 / 别的设备的同名副本）。入站时与宿主步骤 `d2/layout_app`、旧包导入走同一条
/// 换算（`V182LocalAudioCopies`），落库的就是指库目录的逻辑路径；新版文档原样。
void main() {
  late Directory temp;
  late String support;
  late String libDir;
  late String external;
  late FushiDatabase db;
  late ProfileRepository repo;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('fushi-profile-v182-');
    support = p.join(temp.path, 'support');
    libDir = p.join(support, 'local_audio');
    external = p.join(temp.path, 'external');
    for (final String path in <String>[
      p.join(libDir, 'local_audio_1.db'),
      p.join(libDir, 'local_audio_2.db'),
      p.join(external, 'local_audio_9.db'),
    ]) {
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync('x');
    }
    registerTestStorageRoots(
      documents: p.join(temp.path, 'docs'),
      support: support,
    );
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = ProfileRepository(db, FakeAnkiRepository());
  });

  tearDown(() async {
    await db.close();
    restoreEmptyTestStorageRoots();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  String profileJson(int schemaVersion, Map<String, String> prefs) =>
      jsonEncode(<String, Object?>{
        'type': 'hibiki.profile',
        'formatVersion': 1,
        'schemaVersion': schemaVersion,
        'profileName': 'P$schemaVersion',
        'settings': <Map<String, String>>[
          for (final MapEntry<String, String> e in prefs.entries)
            <String, String>{
              'category': ProfileKeys.categoryPref,
              'key': e.key,
              'value': e.value,
            },
        ],
      });

  Future<Map<String, String>> importedPrefs(String json) async {
    final int id = await repo.importProfileFromJson(json);
    return <String, String>{
      for (final ProfileSettingRow r in await db.getProfileSettings(id))
        r.key: r.value,
    };
  }

  /// `s:<json 文本>`（清单）与 `j:<json>`（类型化配置）两种标签里的 `path`。
  List<Object?> paths(String raw) => <Object?>[
    for (final Object? e
        in jsonDecode(
              raw.startsWith('j:')
                  ? raw.substring(2)
                  : PrefCodec.decode<String>(raw, '[]'),
            )
            as List<Object?>)
      (e! as Map<String, Object?>)['path'],
  ];

  test('v182 文档：副本登记换成库目录逻辑路径，引用模式的外部文件原样，别的键不动；'
      '换算后的路径在本机解析得到文件', () async {
    final String v182Copy = p.join(support, 'local_audio_1.db');
    const String otherDevice = '/other/device/support/local_audio_2.db';
    final String reference = p.join(external, 'local_audio_9.db');
    final Map<String, String> kv = await importedPrefs(
      profileJson(182, <String, String>{
        'local_audio_dbs': PrefCodec.encode(
          jsonEncode(<Map<String, Object?>>[
            <String, Object?>{'path': v182Copy, 'displayName': 'a'},
            <String, Object?>{'path': otherDevice, 'displayName': 'b'},
            <String, Object?>{'path': reference, 'displayName': 'c'},
          ]),
        ),
        'audio_source_configs': PrefCodec.encode(<Map<String, Object?>>[
          <String, Object?>{'kind': 'fushiRemote', 'enabled': true},
          <String, Object?>{
            'kind': 'localAudio',
            'enabled': true,
            'path': v182Copy,
          },
        ]),
        'font_size': '24',
      }),
    );

    expect(paths(kv['local_audio_dbs']!), <String>[
      'fushi-root://support/local_audio/local_audio_1.db',
      'fushi-root://support/local_audio/local_audio_2.db',
      'fushi-ext:$reference',
    ]);
    expect(paths(kv['audio_source_configs']!), <Object?>[
      null,
      'fushi-root://support/local_audio/local_audio_1.db',
    ]);
    expect(kv['font_size'], '24');

    for (final Object? stored in paths(kv['local_audio_dbs']!)) {
      final String local = rootRegistry.resolve(
        StoredPath.parse(stored! as String),
      );
      expect(File(local).existsSync(), isTrue, reason: local);
    }
  });

  test('v183 文档原样入库（已是 v183 语义，不再换算）', () async {
    final String value = PrefCodec.encode(
      jsonEncode(<Map<String, Object?>>[
        <String, Object?>{
          'path': 'fushi-root://support/local_audio_1.db',
          'displayName': 'a',
        },
      ]),
    );
    final Map<String, String> kv = await importedPrefs(
      profileJson(kBatch3SchemaVersion, <String, String>{
        'local_audio_dbs': value,
      }),
    );
    expect(kv['local_audio_dbs'], value);
  });
}
