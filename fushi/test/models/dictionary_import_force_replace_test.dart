import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/dictionary/dictionary_install.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:path/path.dart' as path;

import 'package:fushi/src/models/dictionary_import_manager.dart';
import 'package:fushi/src/models/dictionary_repository.dart';

/// TODO-609：force 重导决策——纯函数守卫。
///
/// 普通导入（force=false）：完全同名 → alreadyUpToDate（跳过，现有行为不破）。
/// 更新（force=true）：完全同名 → replaceExact（走现成 replaceOldVersion 链路：
/// 暂存旧目录 + 事务切换元数据 + 保留 order/hidden/collapsed + 重导带新 revision）。
/// 不同日期版本（base 名同、全名不同）→ replaceOldVersion（与 force 无关，旧行为）。
/// 全新词典 → newDictionary。
///
/// BUG-1595：更新入口显式替换目标（hasReplaceTarget / replaceTarget）——被点击的
/// 词典就是被替换的词典，新包 title 变化（标题携带版本号等，不匹配
/// findUpdatable 的 [YYYY-MM-DD] 尾缀）不再把「更新」误判成「追加」两版并存。
Dictionary _dict({
  required String name,
  int order = 0,
  List<String> hiddenLanguages = const <String>[],
  List<String> collapsedLanguages = const <String>[],
}) {
  return Dictionary(
    name: name,
    formatKey: 'yomichan',
    order: order,
    type: DictionaryType.term,
    metadata: const <String, String>{},
    hiddenLanguages: hiddenLanguages,
    collapsedLanguages: collapsedLanguages,
  );
}

/// 落盘屏障调到时先跑 [onFlush]（看那一刻文件还在不在，或让落盘失败）。
final class _FlushProbeDatabase extends FushiDatabase {
  _FlushProbeDatabase()
    : super.forTesting(DatabaseConnection(NativeDatabase.memory()));

  void Function()? onFlush;

  @override
  Future<void> flushCommitsToDisk() async => onFlush?.call();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  LocaleSettings.setLocale(AppLocale.en);
  group('DictionaryImportManager.decideUpdate', () {
    test('force=false + 完全同名 → alreadyUpToDate（跳过，不破旧行为）', () {
      expect(
        DictionaryImportManager.decideUpdate(
          hasExactName: true,
          hasUpdatableVersion: false,
          force: false,
        ),
        UpdateDecision.alreadyUpToDate,
      );
    });

    test('force=true + 完全同名 → replaceExact（强制重导）', () {
      expect(
        DictionaryImportManager.decideUpdate(
          hasExactName: true,
          hasUpdatableVersion: false,
          force: true,
        ),
        UpdateDecision.replaceExact,
      );
    });

    test('不同日期版本（base 同名）→ replaceOldVersion（与 force 无关）', () {
      expect(
        DictionaryImportManager.decideUpdate(
          hasExactName: false,
          hasUpdatableVersion: true,
          force: false,
        ),
        UpdateDecision.replaceOldVersion,
      );
      expect(
        DictionaryImportManager.decideUpdate(
          hasExactName: false,
          hasUpdatableVersion: true,
          force: true,
        ),
        UpdateDecision.replaceOldVersion,
      );
    });

    test('全新词典 → newDictionary', () {
      expect(
        DictionaryImportManager.decideUpdate(
          hasExactName: false,
          hasUpdatableVersion: false,
          force: false,
        ),
        UpdateDecision.newDictionary,
      );
    });

    test('BUG-1595: hasReplaceTarget 压过一切按 title 的判定 → 恒 replaceExact', () {
      // 用户症状原型：标题携带版本号（「V2026.08.11」→「V2026.08.13」），既不完全
      // 同名也不匹配日期尾缀 → 旧逻辑 newDictionary（追加两版并存）；显式目标下
      // 必须是 replaceExact（替换被点击的那本）。
      for (final bool exact in <bool>[false, true]) {
        for (final bool updatable in <bool>[false, true]) {
          for (final bool force in <bool>[false, true]) {
            expect(
              DictionaryImportManager.decideUpdate(
                hasExactName: exact,
                hasUpdatableVersion: updatable,
                force: force,
                hasReplaceTarget: true,
              ),
              UpdateDecision.replaceExact,
              reason: 'exact=$exact updatable=$updatable force=$force',
            );
          }
        }
      }
    });

    test('BUG-1595: hasReplaceTarget 默认 false → 旧决策完全不变', () {
      // 不传 hasReplaceTarget（普通导入/批量导入入口）与传 false 等价，四态语义
      // 由上面的既有用例锁定；这里锁「默认值就是 false」这个契约本身。
      expect(
        DictionaryImportManager.decideUpdate(
          hasExactName: false,
          hasUpdatableVersion: false,
          force: false,
        ),
        UpdateDecision.newDictionary,
      );
    });

    test('完全同名优先于不同版本（exact 命中即 exact 分支）', () {
      // force=false：精确同名优先 → alreadyUpToDate。
      expect(
        DictionaryImportManager.decideUpdate(
          hasExactName: true,
          hasUpdatableVersion: true,
          force: false,
        ),
        UpdateDecision.alreadyUpToDate,
      );
      // force=true：精确同名优先 → replaceExact。
      expect(
        DictionaryImportManager.decideUpdate(
          hasExactName: true,
          hasUpdatableVersion: true,
          force: true,
        ),
        UpdateDecision.replaceExact,
      );
    });
  });

  group('DictionaryImportManager.mergeSourceMetadata (W-2)', () {
    test('revision 永远取 index.json（override 的 revision 被忽略）', () {
      final Map<String, String> m = DictionaryImportManager.mergeSourceMetadata(
        <String, String>{'revision': 'pkg-2026-06-20'},
        <String, String>{'revision': 'stale-override', 'downloadUrl': 'u'},
      );
      expect(m['revision'], 'pkg-2026-06-20');
      expect(m['downloadUrl'], 'u');
    });

    test('override 的 isUpdatable 压过包内 index.json 的 false（修复二次更新缺口）', () {
      // 包内 index.json 不声明 isUpdatable → glaze 写回 false；更新链路传 'true'
      // 的 override 必须胜出，否则更新一次后丢失可更新性。
      final Map<String, String> m = DictionaryImportManager.mergeSourceMetadata(
        <String, String>{'revision': 'r2', 'isUpdatable': 'false'},
        <String, String>{
          'isUpdatable': 'true',
          'indexUrl': 'https://x/index.json',
          'downloadUrl': 'https://x/d.zip',
        },
      );
      expect(m['isUpdatable'], 'true');
      expect(m['indexUrl'], 'https://x/index.json');
      expect(m['downloadUrl'], 'https://x/d.zip');
      expect(m['revision'], 'r2');
    });

    test('override 缺某字段时回退包内 index.json', () {
      final Map<String, String> m = DictionaryImportManager.mergeSourceMetadata(
        <String, String>{
          'revision': 'r3',
          'isUpdatable': 'true',
          'indexUrl': 'pkg-index',
        },
        <String, String>{'downloadUrl': 'override-dl'},
      );
      // 包内声明的 isUpdatable/indexUrl 在 override 没覆盖时保留。
      expect(m['isUpdatable'], 'true');
      expect(m['indexUrl'], 'pkg-index');
      expect(m['downloadUrl'], 'override-dl');
    });

    test('sourceOverride 为 null → 等同包内 index.json', () {
      final Map<String, String> m = DictionaryImportManager.mergeSourceMetadata(
        <String, String>{'revision': 'r4', 'isUpdatable': 'true'},
        null,
      );
      expect(m, <String, String>{'revision': 'r4', 'isUpdatable': 'true'});
    });

    test('两者都空 → 空 Map（旧词典向后兼容）', () {
      expect(
        DictionaryImportManager.mergeSourceMetadata(
          const <String, String>{},
          null,
        ),
        isEmpty,
      );
    });
  });

  group('BUG-1595 / BUG-6083 / BUG-6086：词典发布事务', () {
    late Directory root;
    late _FlushProbeDatabase db;
    late DictionaryRepository repo;

    File entry(String name) => File(path.join(root.path, name, 'blobs.bin'));

    Future<Dictionary> seed(String name, int order) async {
      final Dictionary d = _dict(
        name: name,
        order: order,
        hiddenLanguages: <String>['en'],
        collapsedLanguages: <String>['zh'],
      );
      d.displayName = '我的 $name';
      await repo.persistDictionary(d);
      entry(name)
        ..createSync(recursive: true)
        ..writeAsStringSync(name);
      return d;
    }

    Future<void> install(
      String name, {
      Dictionary? target,
      bool force = false,
      bool broken = false,
    }) async {
      final ValueNotifier<String> message = ValueNotifier<String>('');
      addTearDown(message.dispose);
      await _Importer(
        dictRepo: repo,
        resourceDirectory: root,
        name: name,
        broken: broken,
      ).importFromFile(
        file: File(path.join(root.path, 'example.mdx')),
        progressNotifier: message,
        onImportSuccess: () {},
        lowMemoryMode: false,
        forceReplaceExisting: force,
        replaceTarget: target,
      );
    }

    Future<void> restart() async {
      repo.dispose();
      repo = DictionaryRepository(db);
      await repo.loadFromDb();
      await repo.recoverDictionaryInstall(root);
    }

    setUp(() async {
      root = Directory.systemTemp.createTempSync('dict_install_');
      db = _FlushProbeDatabase();
      repo = DictionaryRepository(db);
      await repo.loadFromDb();
    });

    tearDown(() async {
      repo.dispose();
      await db.close();
      root.deleteSync(recursive: true);
    });

    test('异名升级撞另一本：发布后只保留新本，继承被点击本的设置', () async {
      final Dictionary old = await seed('OALD V1', 3);
      await seed('OALD V2', 7);
      await install('OALD V2', target: old);
      await restart();
      final Dictionary current = repo.dictionaries.single;
      expect(current.name, 'OALD V2');
      expect(current.order, 3);
      expect(current.displayName, '我的 OALD V1');
      expect(current.hiddenLanguages, <String>['en']);
      expect(current.collapsedLanguages, <String>['zh']);
      expect(entry(old.name).existsSync(), isFalse);
      expect(entry(current.name).readAsStringSync(), 'new');
    });

    test('元数据先落盘再摘日志、删旧本；落盘失败旧本与日志都留着，重启收尾', () async {
      final Dictionary old = await seed('A 1', 3);
      Directory holding() => root.listSync().whereType<Directory>().singleWhere(
        (Directory d) =>
            File(path.join(d.path, 'old-1', 'blobs.bin')).existsSync(),
      );
      db.onFlush = () {
        holding();
        throw const FileSystemException('flush refused');
      };
      await expectLater(
        install('A 2', target: old),
        throwsA(predicate((Object? e) => '$e'.contains('flush refused'))),
      );
      final Directory kept = holding();

      db.onFlush = null;
      await restart();
      expect(repo.dictionaries.single.name, 'A 2');
      expect(entry('A 2').readAsStringSync(), 'new');
      expect(kept.existsSync(), isFalse);
    });

    test('同名强制替换、日期更新和旧目录缺失', () async {
      final Dictionary old = await seed('JMdict [2026-05-17]', 4);
      await install(old.name, force: true);
      await restart();
      expect(repo.dictionaries.single.displayName, '我的 JMdict [2026-05-17]');
      expect(entry(old.name).readAsStringSync(), 'new');
      await install('JMdict [2026-05-19]');
      await restart();
      expect(repo.dictionaries.single.displayName, '我的 JMdict [2026-05-17]');
      expect(repo.dictionaries.single.name, 'JMdict [2026-05-19]');
      expect(entry(old.name).existsSync(), isFalse);
      entry(repo.dictionaries.single.name).parent.deleteSync(recursive: true);
      await install('JMdict', target: repo.dictionaries.single);
      expect(repo.dictionaries.single.order, 4);
    });

    test('带前导空格的原生目录直接发布，重启和重导都不多套一层', () async {
      const String name = ' 辞書';
      await install(name);
      await restart();
      expect(repo.dictionaries.single.name, name);
      expect(entry(name).readAsStringSync(), 'new');
      await install(name, force: true);
      expect(
        File(path.join(root.path, name, 'key.index')).existsSync(),
        isTrue,
      );
      expect(repo.dictionaries.length, 1);
    });

    test('缺少索引不发布，原目录与行都保留', () async {
      final Dictionary old = await seed('A', 1);
      await expectLater(
        install('B', target: old, broken: true),
        throwsA(isA<DictionaryImportException>()),
      );
      expect(entry('A').readAsStringSync(), 'A');
      expect(repo.dictionaries.single.name, 'A');
    });

    for (final bool partial in <bool>[false, true]) {
      test('发布失败回滚，已有部分复制 = $partial', () async {
        await seed('A', 3);
        await seed('B', 7);
        await expectLater(
          repo.installDictionary(
            root: root,
            dictionary: _dict(name: 'B'),
            previous: 'A',
            publish: (Directory destination) async {
              expect(entry('A').existsSync(), isFalse);
              expect(destination.existsSync(), isFalse);
              if (partial) {
                entry('B')
                  ..createSync(recursive: true)
                  ..writeAsStringSync('partial');
              }
              throw const FileSystemException('publish failed');
            },
          ),
          throwsA(isA<FileSystemException>()),
        );
        await restart();
        expect(entry('A').readAsStringSync(), 'A');
        expect(entry('B').readAsStringSync(), 'B');
        expect(repo.dictionaries.map((Dictionary d) => d.order), <int>[3, 7]);
      });
    }

    test('事务中删除旧行后 upsert 失败，两行与两个目录都恢复', () async {
      final Dictionary old = await seed('A', 3);
      await seed('B', 7);
      await db.customStatement(
        "CREATE TRIGGER refuse_insert BEFORE INSERT ON dictionary_metadata BEGIN SELECT RAISE(ABORT,'injected'); END",
      );
      await expectLater(
        install('B', target: old),
        throwsA(isA<DictionaryImportException>()),
      );
      await restart();
      expect(entry('A').readAsStringSync(), 'A');
      expect(entry('B').readAsStringSync(), 'B');
      expect(repo.dictionaries.map((Dictionary d) => d.order), <int>[3, 7]);
    });

    for (final bool committed in <bool>[false, true]) {
      test('同名覆盖中断，重启按事务戳恢复，已提交 = $committed', () async {
        final Dictionary old = await seed('A', 3);
        final DictionaryInstall plan = await DictionaryInstall.prepare(
          root,
          'A',
          'A',
        );
        await plan.saveOriginals();
        entry('A')
          ..createSync(recursive: true)
          ..writeAsStringSync('new');
        if (committed) {
          await repo.persistDictionary(
            old.copyWith(
              metadata: <String, String>{
                DictionaryInstall.stampKey: plan.stamp,
              },
            ),
          );
        }
        await restart();
        await repo.recoverDictionaryInstall(root);
        expect(entry('A').readAsStringSync(), committed ? 'new' : 'A');
        expect(plan.holding.existsSync(), isFalse);
      });
    }

    test('安装日志损坏 / 暂存目录缺失：恢复不往外抛，导入带着原因被拒，修好后重试放行', () async {
      await seed('A', 3);
      final DictionaryInstall plan = await DictionaryInstall.prepare(
        root,
        'A',
        'A',
      );
      // 暂存目录被杀软 / 用户删掉。
      plan.holding.deleteSync(recursive: true);
      await restart();
      expect(repo.installRecoveryFailure.value, isA<FileSystemException>());
      await expectLater(
        install('A', force: true),
        throwsA(
          isA<DictionaryImportException>().having(
            (DictionaryImportException e) => e.cause,
            'cause',
            isA<DictionaryInstallRecoveryPending>(),
          ),
        ),
      );
      expect(entry('A').readAsStringSync(), 'A', reason: '没有叠第二份安装');

      // 日志写坏同样只登记失败。
      File(
        path.join(root.path, '.fushi-dict-install.json'),
      ).writeAsStringSync('{"stamp": 1');
      await restart();
      expect(repo.installRecoveryFailure.value, isA<FormatException>());

      // 用户把残留日志处理掉之后，管理页的重试清掉失败，导入恢复正常。
      File(path.join(root.path, '.fushi-dict-install.json')).deleteSync();
      await repo.retryDictionaryInstallRecovery(root);
      expect(repo.installRecoveryFailure.value, isNull);
      await install('A', force: true);
      expect(entry('A').readAsStringSync(), 'new');
    });
  });
}

class _Importer extends DictionaryImportManager {
  _Importer({
    required super.dictRepo,
    required super.resourceDirectory,
    required this.name,
    required this.broken,
  }) : super(formats: const <String, DictionaryFormat>{});

  final String name;
  final bool broken;

  @override
  Future<FushiImportResult> nativeImport({
    required String zipPath,
    required String outputDir,
    required String breadcrumbDir,
  }) async {
    final Directory dir = Directory(path.join(outputDir, name))..createSync();
    File(path.join(dir.path, 'index.json')).writeAsStringSync('{}');
    File(path.join(dir.path, 'blobs.bin')).writeAsStringSync('new');
    if (!broken) {
      File(path.join(dir.path, 'key.index')).writeAsStringSync('index');
    }
    return FushiImportResult(
      success: true,
      title: name,
      termCount: 1,
      metaCount: 0,
      freqCount: 0,
      pitchCount: 0,
      mediaCount: 0,
      kanjiCount: 0,
      detectedType: 'term',
      error: '',
    );
  }
}
