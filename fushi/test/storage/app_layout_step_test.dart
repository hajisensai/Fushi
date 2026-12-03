import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show QueryRow;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_layout_step.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../helpers/app_prefs_host_context.dart';
import '../helpers/test_storage_roots.dart';

/// v183 宿主步骤 `d2/layout_app`（第 3 批 D2-app，设计 §2.5 H1）：本地发音库副本收进
/// `<support>/local_audio/`、自选窗口图标收进 `<平台 support>/window_icons/`，偏好值在
/// `preferences` 与 `profile_settings` 两张表里同事务改；崩溃纪律按「冲突检查 → 账本事务
/// 改值 → 按磁盘现状改名」。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late Directory support;
  late Directory platformSupport;
  late Directory external;
  late FushiDatabase db;
  late int iconPrefRemovals;

  AppLayoutStep step() => AppLayoutStep(
    supportDirectory: support,
    platformSupportDirectory: platformSupport,
    removeRetiredIconPathPref: () async => iconPrefRemovals++,
  );

  File write(String path, String content) => File(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  String libraryCopy(String name) => p.join(support.path, 'local_audio', name);

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('fushi-layout-app-');
    support = Directory(p.join(temp.path, 'support'))..createSync();
    platformSupport = Directory(p.join(temp.path, 'platform'))..createSync();
    external = Directory(p.join(temp.path, 'external'))..createSync();
    registerTestStorageRoots(
      documents: p.join(temp.path, 'docs'),
      support: support.path,
    );
    addTearDown(restoreEmptyTestStorageRoots);
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(),
      hostContext: appPrefsTestHostContext(),
    );
    iconPrefRemovals = 0;
  });

  tearDown(() async {
    await db.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  /// v182 现场：两份复制模式的副本（一份带 WAL）、一份引用模式的用户文件（名字恰好像副本，
  /// BUG-3269）、一条别的设备带来的副本路径（本机有同名副本）、一条本机两处都没有的副本路径。
  Future<void> seedV182() async {
    write(p.join(support.path, 'local_audio_1.db'), 'one');
    write(p.join(support.path, 'local_audio_1.db-wal'), 'wal');
    write(p.join(support.path, 'local_audio_2.db'), 'two');
    write(p.join(external.path, 'local_audio_9.db'), 'user file');
    write(p.join(platformSupport.path, 'window_icon_custom.png'), 'custom');
    write(p.join(platformSupport.path, 'window_icon_default.png'), 'preset');
    await db.setPref(
      'local_audio_dbs',
      PrefCodec.encode(
        jsonEncode(<Map<String, Object?>>[
          <String, Object?>{
            'path': p.join(support.path, 'local_audio_1.db'),
            'displayName': 'one',
          },
          <String, Object?>{
            'path': p.join(external.path, 'local_audio_9.db'),
            'displayName': 'reference',
          },
          <String, Object?>{
            'path': '/other/device/support/local_audio_2.db',
            'displayName': 'foreign',
          },
          <String, Object?>{
            'path': '/other/device/support/local_audio_5.db',
            'displayName': 'missing',
          },
        ]),
      ),
    );
    await db.setPref(
      'audio_source_configs',
      PrefCodec.encode(
        jsonEncode(<Map<String, Object?>>[
          <String, Object?>{
            'kind': 'localAudio',
            'enabled': true,
            'label': 'one',
            'path': p.join(support.path, 'local_audio_1.db'),
          },
          <String, Object?>{
            'kind': 'remoteAudio',
            'enabled': true,
            'url': 'https://example.test/{term}',
          },
        ]),
      ),
    );
    await db.customStatement(
      'INSERT OR IGNORE INTO profiles (id, name, uid, created_at, updated_at) '
      "VALUES (77, 'Layout', '0193a000-0000-7000-8000-0000000000aa', 0, 0)",
    );
    const int profileId = 77;
    await db.customStatement(
      'INSERT INTO profile_settings (profile_id, category, key, value) '
      'VALUES (?, ?, ?, ?)',
      <Object?>[
        profileId,
        'pref',
        'local_audio_dbs',
        PrefCodec.encode(
          jsonEncode(<Map<String, Object?>>[
            <String, Object?>{
              'path': 'fushi-root://support/local_audio_2.db',
              'displayName': 'two',
            },
          ]),
        ),
      ],
    );
  }

  List<String> storedPaths(String? raw) {
    final List<dynamic> list =
        jsonDecode(PrefCodec.decode<String>(raw!, '')) as List<dynamic>;
    return <String>[
      for (final dynamic e in list)
        if ((e as Map<String, dynamic>)['path'] case final String path) path,
    ];
  }

  Future<void> runStep(AppLayoutStep s) async {
    await s.prepare();
    await db.transaction(() => s.apply(db));
    await s.finish();
  }

  test('副本与旁文件搬进库目录，两张表的路径值同事务改，引用模式与旧图标按规则处理', () async {
    await seedV182();

    await runStep(step());

    expect(File(libraryCopy('local_audio_1.db')).readAsStringSync(), 'one');
    expect(File(libraryCopy('local_audio_1.db-wal')).readAsStringSync(), 'wal');
    expect(File(libraryCopy('local_audio_2.db')).readAsStringSync(), 'two');
    expect(
      support.listSync().whereType<File>().map((File f) => p.basename(f.path)),
      isNot(contains(startsWith('local_audio_'))),
    );
    expect(storedPaths(await db.getPref('local_audio_dbs')), <String>[
      'fushi-root://support/local_audio/local_audio_1.db',
      'fushi-ext:${p.join(external.path, 'local_audio_9.db')}',
      'fushi-root://support/local_audio/local_audio_2.db',
      'fushi-root://support/local_audio/local_audio_5.db',
    ], reason: '引用模式的用户文件原样；本机有副本或两处都没有的副本路径指库目录');
    expect(storedPaths(await db.getPref('audio_source_configs')), <String>[
      'fushi-root://support/local_audio/local_audio_1.db',
    ]);
    final String profileValue = await db
        .customSelect(
          "SELECT value FROM profile_settings WHERE key = 'local_audio_dbs'",
        )
        .map((QueryRow r) => r.read<String>('value'))
        .getSingle();
    expect(storedPaths(profileValue), <String>[
      'fushi-root://support/local_audio/local_audio_2.db',
    ]);

    expect(
      File(
        p.join(platformSupport.path, 'window_icons', 'custom.png'),
      ).readAsStringSync(),
      'custom',
    );
    expect(
      platformSupport.listSync().whereType<File>(),
      isEmpty,
      reason: '旧落点的自选图标搬走、预设导出副本删掉',
    );
    expect(iconPrefRemovals, 1);
  });

  test('解不开的本地发音库登记行原样留着，计数进账本 detail', () async {
    await seedV182();
    await db.customStatement(
      'INSERT INTO profile_settings (profile_id, category, key, value) '
      "VALUES (77, 'pref', 'audio_source_configs', 'j:[not json')",
    );

    final AppLayoutStep s = step();
    await s.prepare();
    final Map<String, Object?> detail = await db.transaction(() => s.apply(db));
    await s.finish();

    final Map<String, Object?> localAudio =
        detail['localAudio']! as Map<String, Object?>;
    expect(localAudio['prefRowsRewritten'], 3);
    expect(localAudio['prefRowsUndecodable'], 1);
    expect(
      await db
          .customSelect(
            'SELECT value FROM profile_settings '
            "WHERE key = 'audio_source_configs'",
          )
          .map((QueryRow r) => r.read<String>('value'))
          .getSingle(),
      'j:[not json',
    );
  });

  test('账本提交后、改名前崩溃：库已指新位置，下次启动 finish 接着搬；再跑是空操作', () async {
    await seedV182();
    final AppLayoutStep first = step();
    await first.prepare();
    await db.transaction(() => first.apply(db));
    // 崩溃：finish 没跑，文件还在旧处。
    expect(File(p.join(support.path, 'local_audio_1.db')).existsSync(), isTrue);

    // 下次启动：执行器对已完成的步骤只调 finish。
    await step().finish();
    expect(File(libraryCopy('local_audio_1.db')).readAsStringSync(), 'one');
    expect(
      File(p.join(support.path, 'local_audio_1.db')).existsSync(),
      isFalse,
    );

    await step().finish();
    expect(File(libraryCopy('local_audio_1.db')).readAsStringSync(), 'one');
  });

  test('两处都有同名文件：内容相同的源删掉；内容不同的（含一样大的）两份都留下', () async {
    write(p.join(support.path, 'local_audio_1.db'), 'one');
    write(libraryCopy('local_audio_1.db'), 'one');
    write(p.join(support.path, 'local_audio_2.db'), 'two');
    write(libraryCopy('local_audio_2.db'), 'different');
    // SQLite 库与旁文件按页对齐，不同内容一样大很常见：只比长度会删掉其中一份。
    write(p.join(support.path, 'local_audio_3.db'), 'aaaa');
    write(libraryCopy('local_audio_3.db'), 'bbbb');

    await step().finish();

    expect(
      File(p.join(support.path, 'local_audio_1.db')).existsSync(),
      isFalse,
    );
    expect(File(p.join(support.path, 'local_audio_2.db')).existsSync(), isTrue);
    expect(
      File(libraryCopy('local_audio_2.db')).readAsStringSync(),
      'different',
    );
    expect(
      File(p.join(support.path, 'local_audio_3.db')).readAsStringSync(),
      'aaaa',
    );
    expect(File(libraryCopy('local_audio_3.db')).readAsStringSync(), 'bbbb');
  });

  test('首次执行遇到冲突（内容不同，哪怕一样大）：prepare 拒绝，库与文件都不动', () async {
    await seedV182();
    // 与 support 顶层的 'one' 一样大、内容不同。
    write(libraryCopy('local_audio_1.db'), 'two');
    final String? before = await db.getPref('local_audio_dbs');

    await expectLater(
      step().prepare(),
      throwsA(isA<AppLayoutConflictException>()),
    );

    expect(await db.getPref('local_audio_dbs'), before);
    expect(File(p.join(support.path, 'local_audio_1.db')).existsSync(), isTrue);
  });
}
