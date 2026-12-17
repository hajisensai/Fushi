import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_export_file.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late File target;
  const String srt = '1\n00:00:00,000 --> 00:00:01,000\n修正\n\n';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('studio_export_');
    target = File(p.join(dir.path, '外部.SRT'));
  });
  tearDown(() => dir.delete(recursive: true));

  test('另存不依赖覆盖授权，已有文件缺少授权或用户取消时保持原样', () async {
    expect(await writeSubtitleExport(target: target, srt: srt), isTrue);
    expect(await writeSubtitleExport(target: target, srt: 'other'), isFalse);
    expect(
      await writeSubtitleExport(
        target: target,
        srt: 'other',
        confirm: (String path, String backup) async => false,
      ),
      isFalse,
    );
    expect(await target.readAsString(), srt);
    expect(await dir.list().length, 1);
  });

  test('确认两次覆盖分别保留原始字节，不截断旧备份', () async {
    const List<int> original = <int>[0xff, 0xfe, 0x01, 0x00];
    await target.writeAsBytes(original);
    final List<File> backups = <File>[];
    Future<bool> approve(String path, String backup) async {
      expect(path, target.path);
      expect(p.dirname(backup), dir.path);
      expect(p.extension(backup), '.bak');
      expect(await File(backup).exists(), isFalse);
      backups.add(File(backup));
      return true;
    }

    expect(
      await writeSubtitleExport(target: target, srt: srt, confirm: approve),
      isTrue,
    );
    final String updated = srt.replaceAll('修正', '修改');
    expect(
      await writeSubtitleExport(target: target, srt: updated, confirm: approve),
      isTrue,
    );
    expect(await backups.first.readAsBytes(), original);
    expect(await backups.last.readAsString(), srt);
    expect(await target.readAsString(), updated);
  });

  test('确认期间原文件被改写时拒绝覆盖', () async {
    await target.writeAsString('before');
    await expectLater(
      writeSubtitleExport(
        target: target,
        srt: srt,
        confirm: (String path, String backup) async {
          await target.writeAsString('changed');
          return true;
        },
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(await target.readAsString(), 'changed');
  });

  test('备份位置被占用时原件和已有备份都不动', () async {
    await target.writeAsString('before');
    await expectLater(
      writeSubtitleExport(
        target: target,
        srt: srt,
        confirm: (String path, String backup) async {
          await File(backup).writeAsString('reserved');
          return true;
        },
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(await target.readAsString(), 'before');
    expect(
      await dir
          .list()
          .where((FileSystemEntity f) => f.path.endsWith('.bak'))
          .map((FileSystemEntity f) => File(f.path).readAsStringSync())
          .single,
      'reserved',
    );
  });

  test('不把空白或 SRT 文本写进其它格式', () async {
    await expectLater(
      writeSubtitleExport(target: target, srt: ' '),
      throwsFormatException,
    );
    await expectLater(
      writeSubtitleExport(
        target: File(p.join(dir.path, 'audio.flac')),
        srt: srt,
      ),
      throwsFormatException,
    );
    expect(await dir.list().isEmpty, isTrue);
  });
}
