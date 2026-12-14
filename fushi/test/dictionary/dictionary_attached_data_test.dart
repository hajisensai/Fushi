/// 词典被删除后清它的附属数据（[DictionaryAttachedData]）是「删词典」这件事本身的一部分：
/// 本机删除与本机当互联 host、对端删除调同一个实现，两条路径行为一致。
///
/// 对端那条走真实的 [FushiSyncServer]（引擎的 `LocalDictionaryLibraryHost.deleteDictionary`），
/// 宿主依赖与 app 的接线（`sync_host_assembly.dart`）同一个调用；接线本身由下面的守卫锁住。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/dictionary/dict_script_storage.dart';
import 'package:fushi/src/dictionary/dictionary_attached_data.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:path/path.dart' as p;

import '../helpers/dart_decl_ast.dart' show DartSource;
import '../support/app_host_test_assembly.dart';

const String _token = 'token-attached';

Future<void> _seedDictionary(
  FushiDatabase db,
  Directory dictRoot,
  String name,
) async {
  await db.upsertDictionaryMeta(
    DictionaryMetadataCompanion.insert(
      name: name,
      formatKey: 'yomichan',
      order: 0,
      type: const Value<String>('term'),
      metadataJson: const Value<String>('{}'),
      hiddenLanguagesJson: const Value<String>('[]'),
      collapsedLanguagesJson: const Value<String>('[]'),
    ),
  );
  final Directory dir = Directory(p.join(dictRoot.path, name))
    ..createSync(recursive: true);
  File(p.join(dir.path, 'index.json')).writeAsStringSync('{}');
}

/// 对端按配对凭据（Basic）发的一条请求，回状态码。
Future<int> _peerRequest(
  FushiSyncServer server,
  String method,
  String path,
) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest req = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${server.port}$path'),
    );
    req.headers.set(
      'authorization',
      'Basic ${base64Encode(utf8.encode('hibiki:$_token'))}',
    );
    final HttpClientResponse res = await req.close();
    await res.drain<void>();
    return res.statusCode;
  } finally {
    client.close(force: true);
  }
}

void main() {
  late Directory work;
  late Directory dictRoot;
  late FushiDatabase db;
  late DictScriptStorage storage;
  late FushiSyncServer server;

  File storageFileOf(String dictionary) => File(
    p.join(
      work.path,
      'script_storage',
      '${sha256.convert(utf8.encode(dictionary))}.json',
    ),
  );

  setUp(() async {
    work = Directory.systemTemp.createTempSync('dict_attached_data_');
    dictRoot = Directory(p.join(work.path, 'dicts'))..createSync();
    db = FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
    storage = DictScriptStorage(
      directory: () async => Directory(p.join(work.path, 'script_storage')),
    );
    final DictionaryAttachedData attached = DictionaryAttachedData(
      scriptStorage: storage,
    );
    server = partialSyncServer(
      syncDataDir: p.join(work.path, 'sync_data'),
      port: 0,
      token: _token,
      libraryService: partialLibraryHost(
        database: () => db,
        dictionaryResourceRoot: dictRoot,
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
        // 与 app 的接线同一个调用（`sync_host_assembly.dart`，守卫见下）。
        dictionaryDeletedCleanup: attached.forget,
      ),
    );
    await server.start();
  });

  tearDown(() async {
    await server.stop();
    await db.close();
    if (work.existsSync()) work.deleteSync(recursive: true);
  });

  test('对端经互联删词典：这本词典的脚本设置文件不在了，别的词典的留着', () async {
    await _seedDictionary(db, dictRoot, 'OALD');
    await _seedDictionary(db, dictRoot, 'MALD');
    for (final String name in <String>['OALD', 'MALD']) {
      expect(
        await storage.apply(
          name,
          clear: false,
          changes: <DictScriptStorageChange>[(key: 'cfg', value: name)],
        ),
        isTrue,
      );
      expect(storageFileOf(name).existsSync(), isTrue);
    }

    final int status = await _peerRequest(
      server,
      'DELETE',
      '/api/library/dictionaries/OALD',
    );

    expect(status, inInclusiveRange(200, 299));
    expect(Directory(p.join(dictRoot.path, 'OALD')).existsSync(), isFalse);
    expect(storageFileOf('OALD').existsSync(), isFalse);
    expect(await storage.load('OALD'), isEmpty);
    expect(await storage.load('MALD'), <String, String>{'cfg': 'MALD'});
  });

  test('对端覆盖导入不是删除：不经清理口（只有删除调它）', () {
    final String dictionaries = File(
      '../packages/fushi_engine/lib/sync/local_library_host_service/'
      'dictionaries.part.dart',
    ).readAsStringSync();
    final int import = dictionaries.indexOf('Future<void> importDictionary(');
    final int delete = dictionaries.indexOf('Future<void> deleteDictionary(');
    expect(import, isNonNegative);
    expect(delete, isNonNegative);
    final String importBody = dictionaries.substring(import, delete);
    expect(importBody, isNot(contains('_deletedCleanup')));
  });

  group('接线守卫：两条删除路径调同一个实现', () {
    test(
      'app 当互联 host 接了 dictionaryDeletedCleanup，接的就是 DictionaryAttachedData.forget',
      () {
        final DartSource assembly = DartSource.library(
          'lib/src/sync/sync_host_assembly.dart',
        );
        final String slot = assembly.code(
          assembly.namedArgument('dictionaryDeletedCleanup'),
        );
        expect(
          slot,
          startsWith('HostProvided<LibraryDictionaryDeletedCleanup>('),
        );
        expect(slot, contains('DictionaryAttachedData.instance.forget'));
      },
    );

    test('本机删词典 / 清空全部词典也经 DictionaryAttachedData', () {
      final String maintenance = File(
        'lib/src/models/dictionary_maintenance_service.dart',
      ).readAsStringSync();
      expect(
        maintenance,
        contains('DictionaryAttachedData.instance.forget(dictionary.name)'),
      );
      expect(
        maintenance,
        contains('DictionaryAttachedData.instance.forgetAll()'),
      );
    });

    test('lib 里清词典附属数据只有 DictionaryAttachedData 一个口（不在某个删除入口里各写一份）', () {
      final List<String> offenders = <String>[];
      for (final File f
          in Directory('lib')
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart'))) {
        final String rel = p.relative(f.path).replaceAll('\\', '/');
        if (rel == 'lib/src/dictionary/dictionary_attached_data.dart' ||
            rel == 'lib/src/dictionary/dict_script_storage.dart') {
          continue;
        }
        final List<String> lines = f.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          final String line = lines[i];
          if (line.trimLeft().startsWith('//')) continue;
          if (line.contains('DictScriptStorage.instance')) {
            offenders.add('$rel:${i + 1}: ${line.trim()}');
          }
        }
      }
      expect(offenders, isEmpty);
    });
  });
}
