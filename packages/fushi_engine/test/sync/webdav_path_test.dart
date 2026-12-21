import 'package:fushi_engine/sync/device_backup_scope.dart';
import 'package:fushi_engine/sync/webdav_path.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  final p.Context win = p.Context(style: p.Style.windows);
  WebDavPath? resolve(String path) =>
      WebDavPath.resolve(r'C:\Sync', path, context: win);

  test('规范路径保留大小写与百分号原文，授权与占用统计共享目录身份', () {
    final WebDavPath target = resolve('/Fushi-data/__BACKUPS__/aB/Re%3Aゼロ/')!;
    expect(target.fsPath, r'C:\Sync\Fushi-data\__BACKUPS__\aB\Re%3Aゼロ');
    final DeviceBackupSlot slot =
        classifyDeviceBackupWrite(target.segments) as DeviceBackupSlot;
    expect(slot.deviceKey, 'aB');
    expect(slot.slotRelative, target.segments.take(3));
    expect(resolve('/')!.segments, isEmpty);
    expect(resolve('/folder/.hidden')!.segments.last, '.hidden');
  });

  test('所有目录层级和文件名遵循同一套 Windows 文件名约束', () {
    for (final String name in <String>[
      'item.',
      'item ',
      'x:y',
      'NUL.txt',
      'com¹',
      r'a\b',
      'AUX .png',
      'a\x00b',
      '.',
      '..',
    ]) {
      expect(resolve('/$name/leaf'), isNull, reason: name);
      expect(resolve('/folder/$name'), isNull, reason: name);
    }
  });

  test('目录边界不依赖宿主系统，POSIX 可表示的名字保留原样', () {
    final p.Context posix = p.Context(style: p.Style.posix);
    WebDavPath? unix(String path) =>
        WebDavPath.resolve('/srv', path, context: posix);
    for (final String path in <String>[
      'relative',
      '//root',
      '/a/../b',
      '/a\x00',
    ]) {
      expect(unix(path), isNull);
      expect(resolve(path), isNull);
    }
    expect(unix('/file:1.')!.fsPath, '/srv/file:1.');
  });
}
