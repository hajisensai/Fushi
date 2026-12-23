import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/data_root_migrator.dart';
import 'package:path/path.dart' as p;

/// BUG-6372 / BUG-6373：平台固定的东西不随数据根搬走，默认位置来回迁都行。

/// 每一类平台固定项在平台目录里的真实落点（写入方用的名字，照抄写入方，不从登记表派生：
/// 这里要验的正是登记表认不认得全）。
const Map<String, String> _fixedFiles = <String, String>{
  'shared_preferences.json': '{"k":1}',
  'shared_preferences.json.bak': '{"k":0}',
  'fushi-browser-extension/manifest.json': 'manifest',
  'fushi-browser-extension/js/background.js': 'background',
  'hibiki-browser-extension/manifest.json': 'legacy manifest',
  'fushi-browser-extension.crx': 'crx',
  'browser_extension_crx.key': 'k123456789012345678901234567890z',
  'window_icons/custom.png': 'icon',
  'window_icon_custom.png': 'v182 icon',
  'shortcut_icon_0123456789abcdef.ico': 'ico',
  'music_lyrics_backdrop/bg.jpg': 'backdrop',
  'visualizer_assets/pack/a.png': 'asset',
  'ankimobile_imported_expressions.json': '[]',
  'anki_mined_expression_cache/deck.json': 'mined',
  'logs/error_log.txt': 'log',
  'voice_hook_runtime/v1/hook.dll': 'dll',
  'widget_covers/c.png': 'cover',
  'updates/setup.exe': 'setup',
  'srs_starter_packs/n5.apkg': 'apkg',
  'camera/a.jpg': 'camera',
  'copyCrop/a.jpg': 'copyCrop',
  'crop/a.jpg': 'crop',
  'audioRecorder/a.mp3': 'picked',
  'imagePicker/a.jpg': 'picked',
  'audio/audioRecorder/1/audio.m4a': 'recorded',
  'audio_sentence/audioRecorder/1/audio.m4a': 'recorded',
  // 插件直接写在平台目录里的（依赖源码里的名字）。
  'flutter_secure_storage.dat': 'secrets',
  'vault.secure': 'old secret',
  'libCachedImageData.json': 'image cache index',
};

const Map<String, String> _supportData = <String, String>{
  'fushi.db': 'main database',
  'gpt_sovits/model.bin': 'model',
};

const Map<String, String> _documentsData = <String, String>{
  'fushi_books/B/a.html': 'book',
  'audiobooks/a.mp3': 'audio',
};

void _writeAll(Directory root, Map<String, String> files) {
  files.forEach((String rel, String text) {
    File(p.joinAll(<String>[root.path, ...rel.split('/')]))
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  });
}

void _expectAll(Directory root, Map<String, String> files, String reason) {
  final List<String> problems = <String>[
    for (final MapEntry<String, String> e in files.entries)
      if (_read(root, e.key) != e.value) '${e.key}: ${_read(root, e.key)}',
  ];
  expect(problems, isEmpty, reason: '$reason（${root.path}）');
}

String? _read(Directory root, String rel) {
  final File file = File(p.joinAll(<String>[root.path, ...rel.split('/')]));
  return file.existsSync() ? file.readAsStringSync() : null;
}

void main() {
  late Directory tmp;
  late Directory platform;
  late Directory defaultDocs;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_fixed_');
    platform = Directory(p.join(tmp.path, 'platform'));
    defaultDocs = Directory(p.join(tmp.path, 'Documents', 'Fushi', 'data'));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  DataRootMigrationTarget defaultTarget() =>
      DataRootMigrationTarget.defaultLocation(
        pickedPath: defaultDocs.path,
        defaultDocumentsRoot: defaultDocs.path,
        platformSupportRoot: platform.path,
      );

  Future<void> migrate(
    (Directory, Directory) from,
    DataRootMigrationTarget target, {
    required bool copy,
    bool failCommit = false,
    List<String>? kept,
  }) =>
      DataRootMigrator(
        testHooks: DataRootMigratorTestHooks(forceCopyFallback: copy),
      ).migrate(
        DataRootMigrationRequest(
          oldDocumentsRoot: from.$1,
          oldSupportRoot: from.$2,
          target: target,
          documentsTopLevelIncludeNames: null,
          onKeptInOldLocation: (List<String> paths) async =>
              kept?.addAll(paths),
          commitLocation: (DataRootMigrationTarget _) async {
            if (failCommit) throw StateError('commit failed');
          },
        ),
      );

  for (final bool copy in <bool>[false, true]) {
    final String mode = copy ? '跨盘复制' : '同盘改名';

    test('$mode：默认 → 自定义 → 默认来回两趟，平台固定项一直在平台目录', () async {
      _writeAll(platform, <String, String>{..._fixedFiles, ..._supportData});
      _writeAll(defaultDocs, _documentsData);
      final Map<String, String> fixed = Map<String, String>.of(_fixedFiles);
      for (int round = 1; round <= 2; round++) {
        final DataRootMigrationTarget custom =
            DataRootMigrationTarget.customRoot(p.join(tmp.path, 'picked'));
        final List<String> kept = <String>[];
        await migrate((defaultDocs, platform), custom, copy: copy, kept: kept);
        _expectAll(platform, fixed, '第 $round 趟迁出后');
        _expectAll(custom.supportRoot, _supportData, '第 $round 趟迁出后');
        _expectAll(custom.documentsRoot, _documentsData, '第 $round 趟迁出后');
        expect(kept, isEmpty);
        expect(
          <String>{
            for (final FileSystemEntity e in Directory(
              p.join(tmp.path, 'picked', 'support'),
            ).listSync())
              p.basename(e.path),
          },
          <String>{'fushi.db', 'gpt_sovits'},
          reason: '平台固定项不该出现在新数据根里',
        );

        // 重启后 app 照常往平台目录写。
        fixed['logs/error_log.txt'] = 'log of round $round';
        fixed['logs/round$round.txt'] = 'new log';
        fixed['widget_covers/r$round.png'] = 'new cover';
        _writeAll(platform, fixed);

        await migrate(
          (custom.documentsRoot, custom.supportRoot),
          defaultTarget(),
          copy: copy,
          kept: kept,
        );
        _expectAll(platform, <String, String>{
          ...fixed,
          ..._supportData,
        }, '第 $round 趟迁回后');
        _expectAll(defaultDocs, _documentsData, '第 $round 趟迁回后');
        expect(kept, isEmpty);
        expect(custom.supportRoot.existsSync(), isFalse);
        expect(custom.documentsRoot.existsSync(), isFalse);
      }
    });

    test('$mode：迁出 / 迁回失败回滚都不碰平台固定项', () async {
      _writeAll(platform, <String, String>{..._fixedFiles, ..._supportData});
      _writeAll(defaultDocs, _documentsData);
      final DataRootMigrationTarget custom = DataRootMigrationTarget.customRoot(
        p.join(tmp.path, 'picked'),
      );
      await expectLater(
        migrate((defaultDocs, platform), custom, copy: copy, failCommit: true),
        throwsA(isA<DataRootMigrationException>()),
      );
      _expectAll(platform, <String, String>{
        ..._fixedFiles,
        ..._supportData,
      }, '迁出回滚后');

      await migrate((defaultDocs, platform), custom, copy: copy);
      _writeAll(platform, <String, String>{'logs/new.txt': 'after restart'});
      await expectLater(
        migrate(
          (custom.documentsRoot, custom.supportRoot),
          defaultTarget(),
          copy: copy,
          failCommit: true,
        ),
        throwsA(
          isA<DataRootMigrationException>().having(
            (DataRootMigrationException e) => e.message,
            'message',
            contains('已回滚到旧根'),
          ),
        ),
      );
      _expectAll(platform, <String, String>{
        ..._fixedFiles,
        'logs/new.txt': 'after restart',
      }, '迁回回滚后');
      expect(_read(platform, 'fushi.db'), isNull);
      _expectAll(custom.supportRoot, _supportData, '迁回回滚后');
    });
  }

  test('默认位置里除平台固定项之外还有别的数据：照旧拒绝覆盖', () async {
    final DataRootMigrationTarget custom = DataRootMigrationTarget.customRoot(
      p.join(tmp.path, 'picked'),
    );
    _writeAll(custom.supportRoot, _supportData);
    _writeAll(custom.documentsRoot, _documentsData);
    _writeAll(platform, <String, String>{
      'logs/error_log.txt': 'log',
      'fushi.db': 'someone else',
    });
    await expectLater(
      migrate(
        (custom.documentsRoot, custom.supportRoot),
        defaultTarget(),
        copy: false,
      ),
      throwsA(
        isA<DataRootMigrationException>().having(
          (DataRootMigrationException e) => e.message,
          'message',
          contains('拒绝覆盖'),
        ),
      ),
    );
    expect(_read(platform, 'fushi.db'), 'someone else');
  });

  test('登记表里每个平台固定区域（现名、旧名）都不随数据根搬走', () async {
    final Map<String, String> files = <String, String>{
      for (final StorageArea area in kAppStorageAreas.under(
        StorageRootId.platformSupport,
      ))
        for (final String name in area.topLevelNames) name: area.id,
    };
    expect(files.length, greaterThan(20));
    _writeAll(platform, <String, String>{...files, ..._supportData});
    _writeAll(defaultDocs, _documentsData);
    final DataRootMigrationTarget custom = DataRootMigrationTarget.customRoot(
      p.join(tmp.path, 'picked'),
    );
    await migrate((defaultDocs, platform), custom, copy: false);
    _expectAll(platform, files, '登记为平台固定的区域');
    _expectAll(custom.supportRoot, _supportData, '数据照搬');
  });

  group('同盘改名搬走的链接', () {
    void link(String path, String target) {
      Directory(p.dirname(path)).createSync(recursive: true);
      Link(path).createSync(target);
    }

    late DataRootMigrationTarget custom;
    late String oldBooks;
    late String newBooks;
    late Directory outside;
    setUp(() {
      _writeAll(platform, <String, String>{
        ..._supportData,
        'logs/error_log.txt': 'log',
      });
      _writeAll(defaultDocs, _documentsData);
      // 比默认位置浅一层：相对链接照抄必断。
      custom = DataRootMigrationTarget.customRoot(p.join(tmp.path, 'picked'));
      oldBooks = p.join(defaultDocs.path, 'fushi_books');
      newBooks = p.join(custom.documentsRoot.path, 'fushi_books');
      outside = Directory(p.join(tmp.path, 'outside'))..createSync();
      File(p.join(outside.path, 'x.txt')).writeAsStringSync('outside');
      link(p.join(oldBooks, 'aa_abs_inside'), p.join(oldBooks, 'B'));
      link(p.join(oldBooks, 'aa_chain'), p.join(oldBooks, 'zz_second'));
      link(p.join(oldBooks, 'zz_second'), p.join(oldBooks, 'B'));
      link(p.join(oldBooks, 'abs_outside'), outside.path);
      link(
        p.join(oldBooks, 'rel_outside'),
        p.relative(outside.path, from: oldBooks),
      );
      link(p.join(oldBooks, 'rel_inside'), 'B');
      link(
        p.join(oldBooks, 'abs_file'),
        p.join(defaultDocs.path, 'audiobooks', 'a.mp3'),
      );
      // 指向没搬走的平台固定项、指向另一个根里搬走的内容。
      link(
        p.join(oldBooks, 'rel_logs'),
        p.relative(p.join(platform.path, 'logs'), from: oldBooks),
      );
      link(
        p.join(platform.path, 'gpt_sovits', 'to_book'),
        p.join(oldBooks, 'B'),
      );
      link(p.join(platform.path, 'top_link'), p.join(oldBooks, 'B'));
    });

    String through(List<String> parts) =>
        File(p.joinAll(parts)).readAsStringSync();

    void expectReadable(String books, Directory support) {
      expect(through(<String>[books, 'aa_abs_inside', 'a.html']), 'book');
      expect(through(<String>[books, 'aa_chain', 'a.html']), 'book');
      expect(through(<String>[books, 'abs_outside', 'x.txt']), 'outside');
      expect(through(<String>[books, 'rel_outside', 'x.txt']), 'outside');
      expect(through(<String>[books, 'rel_inside', 'a.html']), 'book');
      expect(through(<String>[books, 'abs_file']), 'audio');
      expect(through(<String>[books, 'rel_logs', 'error_log.txt']), 'log');
      expect(
        through(<String>[support.path, 'gpt_sovits', 'to_book', 'a.html']),
        'book',
      );
      expect(through(<String>[support.path, 'top_link', 'a.html']), 'book');
    }

    Map<String, String> linksUnder(String root) => <String, String>{
      for (final FileSystemEntity e in Directory(
        root,
      ).listSync(recursive: true, followLinks: false))
        if (e is Link) p.relative(e.path, from: tmp.path): e.targetSync(),
    };

    test('提交后每条都还指得到原来那样东西', () async {
      await migrate((defaultDocs, platform), custom, copy: false);
      expectReadable(newBooks, custom.supportRoot);
      expect(Link(p.join(newBooks, 'rel_inside')).targetSync(), 'B');
      expect(linksUnder(p.join(tmp.path, 'picked', 'documents')), hasLength(8));
      expect(linksUnder(p.join(tmp.path, 'picked', 'support')), hasLength(2));
    });

    test('提交失败：链接照原样搬回，目标逐字不变', () async {
      final Map<String, String> before = linksUnder(tmp.path);
      await expectLater(
        migrate((defaultDocs, platform), custom, copy: false, failCommit: true),
        throwsA(
          isA<DataRootMigrationException>().having(
            (DataRootMigrationException e) => e.message,
            'message',
            contains('已回滚到旧根'),
          ),
        ),
      );
      expect(linksUnder(tmp.path), before);
      expectReadable(oldBooks, platform);
    });

    test('有一条改不了：迁移照样成功，那条原样留着并告诉用户', () async {
      final List<String> broken = <String>[];
      final String bad = p.join(newBooks, 'aa_abs_inside');
      await DataRootMigrator(
        testHooks: DataRootMigratorTestHooks(
          onStep: (DataRootMigrationStep step, String path) {
            if (step == DataRootMigrationStep.rewriteLink && path == bad) {
              throw FileSystemException(
                'no symlink privilege',
                path,
                const OSError('A required privilege is not held', 1314),
              );
            }
          },
        ),
      ).migrate(
        DataRootMigrationRequest(
          oldDocumentsRoot: defaultDocs,
          oldSupportRoot: platform,
          target: custom,
          documentsTopLevelIncludeNames: null,
          onBrokenLinks: (List<String> links) async => broken.addAll(links),
          commitLocation: (DataRootMigrationTarget _) async {},
        ),
      );
      expect(broken, <String>['$bad → ${p.join(oldBooks, 'B')}']);
      expect(Link(bad).targetSync(), p.join(oldBooks, 'B'));
      expect(through(<String>[newBooks, 'aa_chain', 'a.html']), 'book');
      expect(linksUnder(p.join(tmp.path, 'picked', 'documents')), hasLength(8));
    });

    test('回滚时链接一次换不回会再试；始终换不回就报出原来那条在哪', () async {
      final Map<String, String> before = linksUnder(tmp.path);
      Future<DataRootMigrationException> run(
        bool Function(DataRootMigrationStep step, int n, String path) fails, {
        required int passes,
      }) async {
        final Map<DataRootMigrationStep, int> counts =
            <DataRootMigrationStep, int>{};
        try {
          await DataRootMigrator(
            testHooks: DataRootMigratorTestHooks(
              rollbackPasses: passes,
              onStep: (DataRootMigrationStep step, String path) {
                final int n = counts[step] = (counts[step] ?? 0) + 1;
                if (fails(step, n, path)) {
                  throw FileSystemException(
                    'injected',
                    path,
                    const OSError('injected', 2),
                  );
                }
              },
            ),
          ).migrate(
            DataRootMigrationRequest(
              oldDocumentsRoot: defaultDocs,
              oldSupportRoot: platform,
              target: custom,
              documentsTopLevelIncludeNames: null,
              commitLocation: (DataRootMigrationTarget _) async =>
                  throw StateError('commit failed'),
            ),
          );
        } on DataRootMigrationException catch (e) {
          return e;
        }
        fail('should have failed');
      }

      // 整批改名搬不回、只能逐项搬回，链接照样还原。
      DataRootMigrationException error = await run(
        (DataRootMigrationStep step, int n, String path) =>
            step == DataRootMigrationStep.restoreRename,
        passes: 1,
      );
      expect(error.retained, isEmpty);
      expect(linksUnder(tmp.path), before);

      for (int k = 1; k <= 7; k++) {
        error = await run(
          (DataRootMigrationStep step, int n, String path) =>
              step == DataRootMigrationStep.restoreLink && n == k,
          passes: 1,
        );
        expect(error.retained, isEmpty, reason: '第 $k 条');
        expect(linksUnder(tmp.path), before, reason: '第 $k 条');
      }

      // 一直换不回：目录里的、和搬移单位本身就是链接的，都报出原来那条在哪。
      for (final String stuck in <String>[
        p.join(oldBooks, 'aa_abs_inside'),
        p.join(platform.path, 'top_link'),
      ]) {
        error = await run(
          (DataRootMigrationStep step, int n, String path) =>
              step == DataRootMigrationStep.restoreLink && path == stuck,
          passes: 2,
        );
        final DataRootRetainedMove kept = error.retained.single;
        expect(kept.to, stuck);
        expect(
          Link(kept.from).targetSync(),
          before[p.relative(stuck, from: tmp.path)],
        );
        // 换回去再测下一条。
        Link(stuck).deleteSync();
        Link(kept.from).renameSync(stuck);
        final Directory picked = Directory(p.join(tmp.path, 'picked'));
        if (picked.existsSync()) picked.deleteSync(recursive: true);
        expect(linksUnder(tmp.path), before);
      }
    });
  });
}
