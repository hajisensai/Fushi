// `server_config_file_test` 里要看权限位、链接与只读目录的那部分；单独成文件，跑在 POSIX 机器上。
@TestOn('!windows')
library;

import 'dart:io';

import 'package:fushi_server/src/config/server_config.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/config_tmp_overrides.dart';

/// `fushi_server.yaml`（含 admin_token / 密码 / AI key）的落盘：原子、收紧权限，并且不弄坏
/// 链接、单文件挂载、只读等现有部署（BUG-6859）。
void main() {
  late Directory tmp;
  late File file;
  late ServerConfig config;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_config_file_');
    file = File(p.join(tmp.path, 'etc', 'fushi_server.yaml'));
    config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(adminToken: 'new-secret');
  });
  tearDown(() async {
    Process.runSync('chmod', <String>['-R', 'u+rwX', tmp.path]);
    await tmp.delete(recursive: true);
  });

  void chmod(String mode, String path) =>
      expect(Process.runSync('chmod', <String>[mode, path]).exitCode, 0);
  String mode(File f) => (f.statSync().mode & 0x1ff).toRadixString(8);
  int inode(File f) => int.parse(
    '${Process.runSync('ls', <String>['-i', f.path]).stdout}'.trim().split(
      ' ',
    )[0],
  );
  void old([String text = 'old config\n']) => file
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);
  void expectSaved() {
    expect(file.readAsStringSync(), config.toYaml());
    expect(
      file.parent.listSync().where((FileSystemEntity e) => e.path != file.path),
      isEmpty,
      reason: '不留临时文件',
    );
  }

  test('新建是 0600；其他用户可读的旧文件收成 0600，写内容前就已收紧，且是整份替换', () async {
    final ConfigTmpOverrides spy = ConfigTmpOverrides();
    await IOOverrides.runWithIOOverrides(
      () => config.save(File(file.path)),
      spy,
    );
    expect(mode(file), '600');
    chmod('644', file.path);
    final int before = inode(file);
    await IOOverrides.runWithIOOverrides(
      () => config.save(File(file.path)),
      spy,
    );
    expect(mode(file), '600');
    expect(inode(file), isNot(before), reason: '就地写不是原子的');
    expect(spy.modesWhenWriting, <int>[0x180, 0x180]);
  });

  test('改名换不上去（Docker 只挂了这一个文件时报 EBUSY）：就地写同一个文件，也收紧', () async {
    old('x' * 100000);
    chmod('644', file.path);
    final int before = inode(file);
    await IOOverrides.runWithIOOverrides(
      () => config.save(File(file.path)),
      ConfigTmpOverrides(ConfigTmpFailure.rename),
    );
    expectSaved();
    expect(inode(file), before);
    expect(mode(file), '600');
  });

  test('0640（给了组、没给其他用户）是特意设的：保留', () async {
    old();
    chmod('640', file.path);
    await config.save(file);
    expectSaved();
    expect(mode(file), '640');
  });

  test('配置是符号链接：链接还在，写的是它指向的文件（含目标还不存在）', () async {
    final File real = File(p.join(tmp.path, 'real', 'config.yaml'));
    real.parent.createSync();
    file.parent.createSync();
    Link(file.path).createSync(real.path);
    for (int i = 0; i < 2; i++) {
      await config.save(file);
      expect(FileSystemEntity.isLinkSync(file.path), isTrue);
      expect(real.readAsStringSync(), config.toYaml());
      expect(mode(real), '600');
      expect(real.parent.listSync(), hasLength(1));
    }
  });

  test('硬链接：两个名字仍是同一个文件', () async {
    old();
    final File other = File(p.join(tmp.path, 'other.yaml'));
    expect(Process.runSync('ln', <String>[file.path, other.path]).exitCode, 0);
    await config.save(file);
    expectSaved();
    expect(other.readAsStringSync(), config.toYaml());
  });

  test('目录不可写、文件可写：存得进去；文件只读：仍然报错、不被换掉', () async {
    if ('${Process.runSync('id', <String>['-u']).stdout}'.trim() == '0') {
      markTestSkipped('root ignores permission bits');
      return;
    }
    old();
    chmod('555', file.parent.path);
    await config.save(file);
    expectSaved();
    chmod('755', file.parent.path);
    chmod('444', file.path);
    await expectLater(
      config.copyWith(adminToken: 'other').save(file),
      throwsA(isA<FileSystemException>()),
    );
    expectSaved();
    expect(mode(file), '444');
  });
}
