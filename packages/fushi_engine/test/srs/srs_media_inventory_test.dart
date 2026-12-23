// 复习媒体的只读盘点（srs_media_inventory.dart）：真的内核库 + 临时媒体目录，逐类核对归属，并核对一个文件都没动。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_engine/srs/srs_backup_bundle.dart';
import 'package:fushi_engine/srs/srs_backup_merge.dart' show SrsBackupProfile;
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_inventory.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/srs_fake_engine.dart';
import 'support/srs_test_storage.dart';

const String kProfile = '01928c3e-0000-7000-8000-0000000000e7';

/// 内容寻址名：[c] 重复 40 次。
String _name(String c, [String ext = 'png']) => '${c * 40}.$ext';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory tmp;
  late Directory media;
  int t = DateTime.utc(2026, 12, 20, 9).millisecondsSinceEpoch;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('srs_media_inventory_');
    media = Directory(p.join(tmp.path, 'media'))..createSync();
  });
  tearDown(() async {
    try {
      await tmp.delete(recursive: true);
    } on FileSystemException {
      // 句柄滞后（Windows）：留给系统清理。
    }
  });

  Future<(SrsStorage, SrsDbStore)> open() async {
    final SrsStorage storage = await openTestSrsStorage();
    return (
      storage,
      await SrsDbStore.open(
        core: storage.core,
        profileUid: kProfile,
        deviceId: 'dev',
        engine: const SrsFakeEngine(),
        trustedClock: SrsTrustedClock(
          wallClockMs: () => t,
          bootClockMs: () => t,
        ),
      ),
    );
  }

  Future<String> addNote(SrsDbStore s, String text, String sentence) {
    t += 1000;
    return s.createNote(
      noteTypeId: s.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(s.profileUid, 'Expression'): text,
        srsLapisFieldId(s.profileUid, 'Sentence'): sentence,
      },
    );
  }

  /// 旧文件（过了宽限期），大小 [bytes]。
  void put(
    String name, {
    int bytes = 10,
    Duration age = const Duration(days: 9),
  }) {
    File(p.join(media.path, name))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(bytes, 1))
      ..setLastModifiedSync(DateTime.now().subtract(age));
  }

  List<String> names(Iterable<SrsMediaInventoryFile> files) => <String>[
    for (final SrsMediaInventoryFile f in files) f.name,
  ];

  test('在用、已删笔记、修改历史、队列、草稿、缓存、不确定、未引用、缺失各归各类，一个文件都不动', () async {
    final (_, SrsDbStore s) = await open();
    await addNote(s, '猫', '<img src="${_name('a')}"><img src="${_name('0')}">');
    final String gone = await addNote(s, '犬', '<img src="${_name('b')}">');
    await s.deleteNote(gone);
    // 改掉的旧值；写法是纯文本里一个文件名（模板再包 <img>），不是标签引用。
    final String edited = await addNote(s, '鳥', _name('c'));
    t += 1000;
    await s.updateNote(
      edited,
      fieldsById: <String, String>{
        srsLapisFieldId(s.profileUid, 'Sentence'): '',
      },
    );
    final Directory queue = Directory(p.join(tmp.path, 'queue'))..createSync();
    File(p.join(queue.path, 'x.json')).writeAsStringSync(
      jsonEncode(<String, String>{'cover': r'C:\m\' + _name('d')}),
    );
    final Directory drafts = Directory(p.join(tmp.path, 'drafts', 'n1'))
      ..createSync(recursive: true);
    File(p.join(drafts.path, 'draft.json')).writeAsStringSync(
      jsonEncode(<String, String>{'f': '[sound:${_name('e', 'mp3')}]'}),
    );

    put(_name('a').toUpperCase().replaceAll('.PNG', '.png'), bytes: 7);
    put(_name('b'));
    put(_name('c'));
    put(_name('d'));
    put(_name('e', 'mp3'));
    put(_name('f'), bytes: 30);
    put(_name('1', 'mp3'), bytes: 50);
    put('_fushi_style_${'2' * 40}.css', bytes: 5);
    put('_fushi_tts_${'3' * 40}.wav');
    put('holiday.jpg');
    put(p.join('sub', _name('4')));
    put(_name('5'), age: const Duration(hours: 1));
    final List<FileSystemEntity> before = media.listSync(recursive: true);

    final SrsMediaInventory v = await srsTakeMediaInventory(
      s,
      media,
      cachePrefixes: const <String>['_fushi_tts_'],
      sources: <SrsMediaSource>[
        SrsMediaJsonDirectorySource(
          SrsMediaKeeper.syncQueue,
          'queue',
          queue.path,
        ),
        SrsMediaJsonDirectorySource(
          SrsMediaKeeper.draft,
          'drafts',
          p.join(tmp.path, 'drafts'),
        ),
        SrsMediaJsonDirectorySource(
          SrsMediaKeeper.draft,
          'none',
          p.join(tmp.path, 'not-there'),
        ),
      ],
    );

    expect(v.unreadable, isEmpty);
    expect((v.used.files, v.used.bytes), (1, 7), reason: '大小写不同也是同一个文件');
    expect(v.cache.files, 1);
    expect(
      <SrsMediaKeeper, int>{
        for (final MapEntry<SrsMediaKeeper, SrsMediaTally> e in v.kept.entries)
          e.key: e.value.files,
      },
      <SrsMediaKeeper, int>{
        SrsMediaKeeper.deletedNote: 1,
        SrsMediaKeeper.history: 1,
        SrsMediaKeeper.syncQueue: 1,
        SrsMediaKeeper.draft: 1,
        SrsMediaKeeper.restorePoint: 0,
      },
    );
    expect(names(v.unreferenced), <String>[
      _name('1', 'mp3'),
      _name('f'),
      '_fushi_style_${'2' * 40}.css',
    ], reason: '从大到小');
    expect(SrsMediaInventory.bytesOf(v.unreferenced), 85);
    expect(
      <String, SrsMediaDoubt>{
        for (final (SrsMediaInventoryFile f, SrsMediaDoubt d) in v.uncertain)
          f.name: d,
      },
      <String, SrsMediaDoubt>{
        'holiday.jpg': SrsMediaDoubt.unrecognizedName,
        p.join('sub', _name('4')): SrsMediaDoubt.unrecognizedName,
        _name('5'): SrsMediaDoubt.recent,
      },
    );
    expect(v.missing, <String>[_name('0')]);
    expect(v.total.files, 12);
    expect(media.listSync(recursive: true).length, before.length);
  });

  test('还原点里的快照与整包备份提到的文件不算候选', () async {
    final (SrsStorage oldLib, SrsDbStore old) = await open();
    await addNote(old, '魚', '<img src="${_name('a')}">');
    final String shot = p.join(tmp.path, 'srs4.db');
    oldLib.core.snapshotInto(shot, stripDeviceLocal: false);

    final (SrsStorage zipLib, SrsDbStore zipped) = await open();
    await addNote(zipped, '貝', '<img src="${_name('b')}">');
    final Directory out = Directory(p.join(tmp.path, 'out'))..createSync();
    await srsExportBackupStreams(
      core: zipLib.core,
      profiles: const <SrsBackupProfile>[
        SrsBackupProfile(uid: kProfile, name: 'p'),
      ],
      outDir: out.path,
      nowMs: t,
    );
    final Archive zip = Archive();
    for (final FileSystemEntity e in out.listSync(recursive: true)) {
      if (e is! File) continue;
      final List<int> b = e.readAsBytesSync();
      zip.addFile(ArchiveFile('srs/${p.basename(e.path)}', b.length, b));
    }
    expect(zip.files.map((ArchiveFile f) => f.name), contains('srs/0.bin'));
    final String archive = p.join(tmp.path, 'backup.zip');
    File(archive).writeAsBytesSync(ZipEncoder().encode(zip)!);

    final (_, SrsDbStore s) = await open();
    put(_name('a'));
    put(_name('b'));
    put(_name('c'));
    final Directory scratch = Directory(p.join(tmp.path, 'scratch'))
      ..createSync();
    final SrsMediaInventory v = await srsTakeMediaInventory(
      s,
      media,
      sources: <SrsMediaSource>[
        SrsMediaSnapshotSource('snapshot', shot),
        SrsMediaArchiveSource('archive', archive, scratch),
      ],
    );
    expect(v.unreadable, isEmpty);
    expect(v.kept[SrsMediaKeeper.restorePoint]!.files, 2);
    expect(names(v.unreferenced), <String>[_name('c')]);
    expect(scratch.listSync(), isEmpty, reason: '解出来的临时文件清掉');
    expect(File('$shot-wal').existsSync(), isFalse);
  });

  test('有一个来源读不了：没有候选，全部列为不确定，并点名是哪个', () async {
    final (_, SrsDbStore s) = await open();
    put(_name('a'));
    final File junk = File(p.join(tmp.path, 'junk'))
      ..writeAsStringSync('not a library');
    for (final SrsMediaSource bad in <SrsMediaSource>[
      SrsMediaSnapshotSource('bad', junk.path),
      SrsMediaSnapshotSource('bad', p.join(tmp.path, 'missing.db')),
      SrsMediaArchiveSource('bad', junk.path, tmp),
    ]) {
      final SrsMediaInventory v = await srsTakeMediaInventory(
        s,
        media,
        sources: <SrsMediaSource>[bad],
      );
      expect(v.unreferenced, isEmpty);
      expect(v.uncertain.single.$2, SrsMediaDoubt.unreadableSource);
      expect(v.unreadable.single.label, 'bad');
    }
  });

  test('媒体目录还没建：空结果', () async {
    final (_, SrsDbStore s) = await open();
    final SrsMediaInventory v = await srsTakeMediaInventory(
      s,
      Directory(p.join(tmp.path, 'none')),
    );
    expect(v.total.files, 0);
    expect(v.unreferenced, isEmpty);
  });
}
