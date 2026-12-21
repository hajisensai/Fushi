import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki_core.dart';

/// Anki 媒体暂存目录是多写者共享的（同一次制卡的单词 / 句子音频、app 与 fushi_server、
/// 多个进程），[writeAnkiMediaStagingFile] 是它的唯一写入口：同名并发写都要成功、
/// 落位的文件是完整的一份、不留临时名，已存在的同名文件被原子替换。
void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fushi_anki_staging_');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  List<String> entries() =>
      dir
          .listSync()
          .map((FileSystemEntity e) => e.uri.pathSegments.last)
          .toList()
        ..sort();

  test('同名并发写（字节 / 拷贝混着来）全部成功，只留下完整的一份', () async {
    final List<int> bytes = List<int>.generate(256 * 1024, (int i) => i % 251);
    final Directory srcDir = Directory.systemTemp.createTempSync('fushi_src_');
    addTearDown(() => srcDir.deleteSync(recursive: true));
    final File source = File('${srcDir.path}/src.bin')..writeAsBytesSync(bytes);

    final List<File> written = await Future.wait(<Future<File>>[
      for (int i = 0; i < 8; i++)
        i.isEven
            ? writeAnkiMediaStagingFile(
                'fushi_audio_x.mp3',
                bytes: bytes,
                dir: dir,
              )
            : writeAnkiMediaStagingFile(
                'fushi_audio_x.mp3',
                copyFrom: source,
                dir: dir,
              ),
    ]);

    expect(written.map((File f) => f.path).toSet(), <String>{
      '${dir.path}${Platform.pathSeparator}fushi_audio_x.mp3',
    });
    expect(entries(), <String>['fushi_audio_x.mp3']);
    expect(written.first.readAsBytesSync(), bytes);
  });

  test('目标已存在时原子替换（Windows 上原地 copy 会撞「已存在」失败）', () async {
    File('${dir.path}/fushi_audio_y.mp3').writeAsBytesSync(<int>[1, 2, 3]);
    final File source = File('${dir.path}/src.bin')
      ..writeAsBytesSync(<int>[9, 8, 7, 6]);

    final File out = await writeAnkiMediaStagingFile(
      'fushi_audio_y.mp3',
      copyFrom: source,
      dir: dir,
    );

    expect(out.readAsBytesSync(), <int>[9, 8, 7, 6]);
    expect(entries(), <String>['fushi_audio_y.mp3', 'src.bin']);
  });

  test('目标已是这份内容且正被读方打开着：不再替换，直接返回', () async {
    // Windows 上改名替换一个被打开着的目标会 ACCESS_DENIED（读方：AnkiDroid 经
    // FileProvider、AnkiConnect 上传）；同内容本来就不用再写。
    final List<int> bytes = <int>[4, 5, 6, 7];
    final File existing = File('${dir.path}/fushi_audio_open.mp3')
      ..writeAsBytesSync(bytes);
    final RandomAccessFile reader = existing.openSync();
    addTearDown(reader.closeSync);

    final File out = await writeAnkiMediaStagingFile(
      'fushi_audio_open.mp3',
      bytes: bytes,
      dir: dir,
    );

    expect(
      out.path,
      '${dir.path}${Platform.pathSeparator}fushi_audio_open.mp3',
    );
    expect(out.readAsBytesSync(), bytes);
    expect(entries(), <String>['fushi_audio_open.mp3']);
  });

  test('同名不同内容的并发写按调用顺序落位，最后一次的内容留下', () async {
    final List<File> written = await Future.wait(<Future<File>>[
      for (int i = 0; i < 6; i++)
        writeAnkiMediaStagingFile(
          'fushi_dict_x.png',
          bytes: List<int>.filled(64 * 1024 + i, i),
          dir: dir,
        ),
    ]);

    expect(written.map((File f) => f.path).toSet(), hasLength(1));
    expect(entries(), <String>['fushi_dict_x.png']);
    expect(written.first.readAsBytesSync(), List<int>.filled(64 * 1024 + 5, 5));
  });

  test('写失败照常抛出，不留临时名', () async {
    await expectLater(
      writeAnkiMediaStagingFile(
        'fushi_audio_z.mp3',
        copyFrom: File('${dir.path}/missing.bin'),
        dir: dir,
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(entries(), isEmpty);
  });

  test('名字只能是单个文件名', () async {
    for (final String bad in <String>['', '.', '..', 'a/b.mp3', r'a\b.mp3']) {
      await expectLater(
        writeAnkiMediaStagingFile(bad, bytes: <int>[1], dir: dir),
        throwsFormatException,
        reason: bad,
      );
    }
  });
}
