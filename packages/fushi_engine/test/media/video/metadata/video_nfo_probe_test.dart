// 批量 NFO 探测与逐条 stat（[VideoNfoReader.newestModifiedAt]）同一口径：名字对不对得上、
// 链接跟不跟随由文件系统判，列目录只用来跳过一个 .nfo 都没有的目录。
import 'dart:io';

import 'package:fushi_engine/media/library_scan/source_file_system.dart';
import 'package:fushi_engine/media/video/metadata/video_nfo_reader.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 列目录给出的名字与按路径能打开的名字写法不同的文件系统（macOS 默认卷：不分大小写，
/// NFC / NFD 互通）。磁盘上放的是候选写法的文件，列目录时换成 [listed] 里的写法。
final class _AliasingFs extends IOOverrides {
  _AliasingFs(this.listed);

  final Map<String, String> listed;

  @override
  Directory createDirectory(String path) =>
      _AliasingDirectory(super.createDirectory(path), listed);
}

class _AliasingDirectory implements Directory {
  _AliasingDirectory(this._real, this._listed);

  final Directory _real;
  final Map<String, String> _listed;

  @override
  String get path => _real.path;

  @override
  bool existsSync() => _real.existsSync();

  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) {
    if (_listed.isEmpty) throw FileSystemException('denied', path);
    return <FileSystemEntity>[
      for (final FileSystemEntity e in _real.listSync(followLinks: followLinks))
        if (_listed[p.basename(e.path)] case final String name)
          File(p.join(path, name))
        else
          e,
    ];
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory root;
  late String video;

  setUp(() {
    root = Directory.systemTemp.createTempSync('nfo_probe_');
    video = p.join(root.path, 'Show', '\u30ac.mkv'); // ガ，NFC
    File(video)
      ..createSync(recursive: true)
      ..writeAsBytesSync(const <int>[0]);
  });
  tearDown(() => root.deleteSync(recursive: true));

  ({List<int?> newestModifiedMs, List<String> existingNfoPaths}) probe({
    List<String>? known,
  }) => VideoNfoReader.probeWorksNfoStateSync(
    <({String sourceRoot, List<String> videoPaths})>[
      (sourceRoot: root.path, videoPaths: <String>[video]),
    ],
    knownExistingNfoPaths: known,
  );

  Future<void> expectSameAsStat({List<String>? known}) async {
    final DateTime? stat = await const VideoNfoReader().newestModifiedAt(
      sourceRoot: root.path,
      videoPaths: <String>[video],
    );
    expect(stat, isNotNull);
    expect(probe(known: known).newestModifiedMs, <int>[
      stat!.millisecondsSinceEpoch,
    ]);
  }

  test('NFO 是符号链接：列目录探测、扫描清单都跟随', () async {
    final File real = File(p.join(root.path, 'elsewhere.xml'))
      ..writeAsStringSync('<tvshow/>');
    final String link = p.join(root.path, 'Show', 'tvshow.nfo');
    Link(link).createSync(real.path);

    await expectSameAsStat();
    expect(probe().existingNfoPaths, <String>[link]);

    final List<String> scanned = <String>[
      for (final SourceFileEntry e
          in await const LocalSourceFileSystem().listFiles(
            root.path,
            recursive: true,
          ))
        if (e.path.endsWith('.nfo')) e.path,
    ];
    expect(scanned, <String>[link]);
    await expectSameAsStat(known: scanned);
  });

  test('扫描清单仍不收别的符号链接', () async {
    final File real = File(p.join(root.path, 'real.mkv'))
      ..writeAsBytesSync(const <int>[0]);
    Link(p.join(root.path, 'alias.mkv')).createSync(real.path);
    expect(
      (await const LocalSourceFileSystem().listFiles(
        root.path,
        recursive: true,
      )).map((SourceFileEntry e) => e.name),
      isNot(contains('alias.mkv')),
    );
  });

  for (final (String label, String candidate, String listed)
      in <(String, String, String)>[
        ('大小写', 'tvshow.nfo', 'TVShow.NFO'),
        ('Unicode 归一', '\u30ac.nfo', '\u30ab\u3099.nfo'),
      ]) {
    test('列出来的名字与候选$label写法不同：以能不能 stat 到为准', () async {
      final String path = p.join(root.path, 'Show', candidate);
      File(path).writeAsStringSync('<tvshow/>');
      await IOOverrides.runWithIOOverrides(
        expectSameAsStat,
        _AliasingFs(<String, String>{candidate: listed}),
      );
      await expectSameAsStat(
        known: <String>[p.join(root.path, 'Show', listed)],
      );
    });
  }

  test('目录列不出来证明不了没有 NFO', () async {
    File(
      p.join(root.path, 'Show', 'tvshow.nfo'),
    ).writeAsStringSync('<tvshow/>');
    await IOOverrides.runWithIOOverrides(
      expectSameAsStat,
      _AliasingFs(const <String, String>{}),
    );
  });

  test('同目录只有别的视频的 NFO：不算这部作品的', () {
    File(p.join(root.path, 'Show', 'Other.nfo')).writeAsStringSync('<movie/>');
    final result = probe();
    expect(result.newestModifiedMs, <int?>[null]);
    expect(result.existingNfoPaths, isEmpty);
  });
}
