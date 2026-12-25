import 'dart:io';

import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/config/server_config_file.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/config_tmp_overrides.dart';

/// `fushi_server.yaml`（含 admin_token / 密码 / AI key）的落盘：原子、收紧权限，并且不弄坏
/// 链接、单文件挂载、只读等现有部署（BUG-6492）。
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
    if (!Platform.isWindows) {
      Process.runSync('chmod', <String>['-R', 'u+rwX', tmp.path]);
    }
    await tmp.delete(recursive: true);
  });

  void chmod(String mode, String path) =>
      expect(Process.runSync('chmod', <String>[mode, path]).exitCode, 0);
  String mode(File f) => (f.statSync().mode & 0x1ff).toRadixString(8);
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

  test('新建与覆盖都写对内容，不留临时文件；旧内容更长也不残留', () async {
    await config.save(file);
    expectSaved();
    old('x' * 100000);
    await config.save(file);
    expectSaved();
  });

  test('并发保存：都成功，最后一次为准', () async {
    await Future.wait(<Future<void>>[
      for (int i = 0; i < 8; i++)
        config.copyWith(adminToken: 'secret-$i').save(file),
      config.save(file),
    ]);
    expectSaved();
  });

  test('写到一半失败（盘满）：报错，原文件一字不动，不留临时文件', () async {
    old();
    await expectLater(
      IOOverrides.runWithIOOverrides(
        () => config.save(File(file.path)),
        ConfigTmpOverrides(ConfigTmpFailure.write),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(file.readAsStringSync(), 'old config\n');
    expect(file.parent.listSync(), hasLength(1));
  });

  for (final ConfigTmpFailure step in <ConfigTmpFailure>[
    ConfigTmpFailure.create,
    if (!Platform.isWindows) ConfigTmpFailure.rename,
  ]) {
    test('替换不了（${step.name} 失败，如目录不可写 / 单文件挂载）：就地写，照样存得进去', () async {
      old('x' * 100000);
      if (!Platform.isWindows) chmod('644', file.path);
      await IOOverrides.runWithIOOverrides(
        () => config.save(File(file.path)),
        ConfigTmpOverrides(step),
      );
      expectSaved();
      if (!Platform.isWindows) expect(mode(file), '600');
    });
  }

  test('服务用另一个账户读配置、或设了 ACL 时不收紧', () {
    bool restrict(String line, int? serviceUid) => shouldRestrictServerConfig(
      parsePosixOwnership(line)!,
      serviceUid: serviceUid,
    );
    const String tail = ' 1 0 0 12 Dec 25 10:00 /etc/fushi_server.yaml';
    expect(restrict('-rw-r--r--$tail', 0), isTrue);
    expect(restrict('-rw-r--r--.$tail', 0), isTrue, reason: 'SELinux 标记');
    expect(restrict('-rw-r--r--$tail', 1000), isFalse);
    expect(restrict('-rw-r--r--$tail', null), isFalse);
    expect(restrict('-rw-r--r--+$tail', 0), isFalse);
    expect(restrict('-rw-r-----$tail', 0), isFalse);
    expect(parsePosixOwnership('ls: cannot access'), isNull);
  });

  test('Windows：替换后保留文件自己的 ACL', () async {
    old();
    expect(
      Process.runSync('icacls', <String>[
        file.path,
        '/inheritance:r',
        '/grant',
        '${Platform.environment['USERNAME']}:F',
      ]).exitCode,
      0,
    );
    String acl() => '${Process.runSync('icacls', <String>[file.path]).stdout}';
    final String before = acl();
    await config.save(file);
    expectSaved();
    expect(acl(), before);
  }, skip: Platform.isWindows ? null : 'Windows ACL');
}
