// ffc_archive_* 绑定：真 7-Zip 打包的加密夹具（test/fixtures/archive，生成见
// make_fixture_pages.py），口令一律 `fushi-pw`；RAR 夹具在 rar/（来源与口令见那里的 README.md）。
import 'dart:io';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_failures/fushi_failures.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const String _fixtures = 'test/fixtures/archive';
const String _password = 'fushi-pw';

String _fixture(String name) => p.join(_fixtures, name);

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('ffc_archive_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('探测：格式、加密方式、条目数与指纹', () {
    final Map<String, (FfcArchiveFormat, FfcArchiveEncryption, int)> cases =
        <String, (FfcArchiveFormat, FfcArchiveEncryption, int)>{
          'plain.zip': (FfcArchiveFormat.zip, FfcArchiveEncryption.none, 4),
          'aes256.zip': (FfcArchiveFormat.zip, FfcArchiveEncryption.entries, 4),
          'zipcrypto.zip': (
            FfcArchiveFormat.zip,
            FfcArchiveEncryption.entries,
            4,
          ),
          'plain.7z': (FfcArchiveFormat.sevenZip, FfcArchiveEncryption.none, 4),
          'content_encrypted.7z': (
            FfcArchiveFormat.sevenZip,
            FfcArchiveEncryption.entries,
            4,
          ),
          'header_encrypted.7z': (
            FfcArchiveFormat.sevenZip,
            FfcArchiveEncryption.headers,
            0,
          ),
        };
    final Set<String> fingerprints = <String>{};
    for (final MapEntry<String, (FfcArchiveFormat, FfcArchiveEncryption, int)> c
        in cases.entries) {
      final FfcArchiveInfo info = ffcArchiveProbeSync(_fixture(c.key));
      expect(info.format, c.value.$1, reason: c.key);
      expect(info.encryption, c.value.$2, reason: c.key);
      expect(info.entryCount, c.value.$3, reason: c.key);
      expect(info.fingerprint, matches(RegExp(r'^[0-9a-f]{64}$')));
      fingerprints.add(info.fingerprint);
    }
    expect(fingerprints, hasLength(cases.length));
    expect(
      ffcArchiveProbeSync(_fixture('aes256.zip')).fingerprint,
      ffcArchiveProbeSync(_fixture('aes256.zip')).fingerprint,
    );
  });

  for (final String name in <String>[
    'aes256.zip',
    'zipcrypto.zip',
    'content_encrypted.7z',
    'header_encrypted.7z',
  ]) {
    test('$name：无口令 → 要口令；错口令 → 口令错；对口令 → 解出', () {
      NativeError? error;
      FfcArchiveFailure failureOf(String? password) {
        try {
          ffcArchiveExtractSync(
            _fixture(name),
            p.join(tmp.path, 'bad'),
            password: password,
          );
        } on FfcArchiveException catch (e) {
          error = e.error;
          return e.failure;
        }
        fail('$name 应当失败');
      }

      expect(failureOf(null), FfcArchiveFailure.passwordRequired);
      expect(error?.kind, 'archive_password_required');
      expect(failureOf('not-it'), FfcArchiveFailure.wrongPassword);
      // 失败原因经 ffc_last_error 带回来：kind 由码派生，同一个码永远是同一个 kind。
      expect(error?.kind, 'archive_wrong_password');

      final String out = p.join(tmp.path, 'ok');
      final FfcArchiveExtractStats stats = ffcArchiveExtractSync(
        _fixture(name),
        out,
        password: _password,
        includeExtensions: <String>{'.png'},
      );
      expect(stats.files, 3);
      for (final String page in <String>['001.png', '002.png', '003.png']) {
        final List<int> bytes = File(p.join(out, '卷1', page)).readAsBytesSync();
        expect(bytes.take(4), <int>[0x89, 0x50, 0x4E, 0x47]);
      }
      expect(File(p.join(out, '卷1', '读我.txt')).existsSync(), isFalse);
    });
  }

  group('RAR（真 RAR 3 / 4 / 5 / 7 打的夹具，test/fixtures/archive/rar）', () {
    String rar(String name) => p.join(_fixtures, 'rar', name);

    test('探测：格式、加密方式、条目数', () {
      final Map<String, (FfcArchiveEncryption, int)> cases =
          <String, (FfcArchiveEncryption, int)>{
            'solid_rar300.rar': (FfcArchiveEncryption.none, 3),
            'rar723_unix_defaults.rar': (FfcArchiveEncryption.none, 2),
            'multivol.part1.rar': (FfcArchiveEncryption.none, 1),
            'rar4_password.rar': (FfcArchiveEncryption.entries, 1),
            'password_aes.rar': (FfcArchiveEncryption.entries, 1),
            'rar4_header_encrypted.rar': (FfcArchiveEncryption.headers, 0),
            'header_encrypted.rar': (FfcArchiveEncryption.headers, 0),
          };
      for (final MapEntry<String, (FfcArchiveEncryption, int)> c
          in cases.entries) {
        final FfcArchiveInfo info = ffcArchiveProbeSync(rar(c.key));
        expect(info.format, FfcArchiveFormat.rar, reason: c.key);
        expect(info.encryption, c.value.$1, reason: c.key);
        expect(info.entryCount, c.value.$2, reason: c.key);
      }
    });

    for (final String name in <String>[
      'rar4_password.rar',
      'rar4_header_encrypted.rar',
      'password_aes.rar',
      'header_encrypted.rar',
    ]) {
      test('$name：无口令 → 要口令；错口令 → 口令错；对口令 → 解出', () {
        FfcArchiveFailure failureOf(String? password) {
          try {
            ffcArchiveExtractSync(
              rar(name),
              p.join(tmp.path, 'bad'),
              password: password,
            );
          } on FfcArchiveException catch (e) {
            return e.failure;
          }
          fail('$name 应当失败');
        }

        expect(failureOf(null), FfcArchiveFailure.passwordRequired);
        expect(failureOf('not-it'), FfcArchiveFailure.wrongPassword);
        final FfcArchiveExtractStats stats = ffcArchiveExtractSync(
          rar(name),
          p.join(tmp.path, 'ok'),
          password: 'password',
        );
        expect(stats.files, 1);
      });
    }

    test('固实包只解指定扩展名；分卷从第一卷解开、给后续卷报 missingVolume', () {
      final String out = p.join(tmp.path, 'solid');
      final FfcArchiveExtractStats stats = ffcArchiveExtractSync(
        rar('solid_rar300.rar'),
        out,
        includeExtensions: <String>{'.bin'},
      );
      expect((stats.files, stats.bytes), (1, 65536));
      expect(File(p.join(out, 'hello.txt')).existsSync(), isFalse);

      expect(
        ffcArchiveExtractSync(
          rar('multivol.part1.rar'),
          p.join(tmp.path, 'vol'),
        ).bytes,
        4096,
      );
      expect(
        () => ffcArchiveExtractSync(
          rar('multivol.part2.rar'),
          p.join(tmp.path, 'vol2'),
        ),
        throwsA(
          isA<FfcArchiveException>().having(
            (FfcArchiveException e) => e.failure,
            'failure',
            FfcArchiveFailure.missingVolume,
          ),
        ),
      );
    });

    test('声明 4 GiB 以上字典 → tooLarge，原因里带 rar 解析器的原文', () {
      expect(
        () => ffcArchiveExtractSync(
          rar('rar723_rar5_compat_solid.rar'),
          p.join(tmp.path, 'dict'),
        ),
        throwsA(
          isA<FfcArchiveException>()
              .having(
                (FfcArchiveException e) => e.failure,
                'failure',
                FfcArchiveFailure.tooLarge,
              )
              .having(
                (FfcArchiveException e) => e.error?.message,
                'error.message',
                contains('dictionary'),
              ),
        ),
      );
    });
  });

  test('列条目名：zip / 7z / rar 都列得出（不含目录），条目表加密 → passwordRequired', () {
    expect(
      ffcArchiveEntryNamesSync(_fixture('plain.zip'))..sort(),
      ffcArchiveEntryNamesSync(_fixture('plain.7z'))..sort(),
    );
    expect(ffcArchiveEntryNamesSync(_fixture('plain.zip')), hasLength(4));
    expect(
      ffcArchiveEntryNamesSync(
        p.join(_fixtures, 'rar', 'rar4_mixed_visible_names_password.rar'),
      ),
      <String>['1File.txt', '2中文.txt', '3Sec.txt'],
    );
    // 链接 / 副本条目不算文件。
    expect(
      ffcArchiveEntryNamesSync(p.join(_fixtures, 'rar', 'flat_links.rar')),
      <String>['c/target.txt', 'local.txt'],
    );
    for (final String locked in <String>[
      _fixture('header_encrypted.7z'),
      p.join(_fixtures, 'rar', 'header_encrypted.rar'),
    ]) {
      expect(
        () => ffcArchiveEntryNamesSync(locked),
        throwsA(
          isA<FfcArchiveException>().having(
            (FfcArchiveException e) => e.failure,
            'failure',
            FfcArchiveFailure.passwordRequired,
          ),
        ),
        reason: locked,
      );
    }
    final File junk = File(p.join(tmp.path, 'junk.rar'))
      ..writeAsStringSync('not an archive');
    expect(
      () => ffcArchiveEntryNamesSync(junk.path),
      throwsA(
        isA<FfcArchiveException>().having(
          (FfcArchiveException e) => e.failure,
          'failure',
          FfcArchiveFailure.unsupported,
        ),
      ),
    );
  });

  test('条目表坏的 7z：corrupt，原因里带 7z 解析器的原文', () {
    final File bad = File(p.join(tmp.path, 'broken.7z'))
      ..writeAsBytesSync(<int>[
        0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0x00, 0x04, //
        ...List<int>.filled(56, 0x5A),
      ]);
    expect(
      () => ffcArchiveProbeSync(bad.path),
      throwsA(
        isA<FfcArchiveException>()
            .having(
              (FfcArchiveException e) => e.failure,
              'failure',
              FfcArchiveFailure.corrupt,
            )
            .having(
              (FfcArchiveException e) => e.error?.kind,
              'error.kind',
              'bad_input',
            )
            .having(
              (FfcArchiveException e) => e.error?.message,
              'error.message',
              startsWith('7z: '),
            ),
      ),
    );
  });

  test('上限按实际写出量强制', () {
    expect(
      () => ffcArchiveExtractSync(
        _fixture('plain.7z'),
        tmp.path,
        maxTotalBytes: 10,
      ),
      throwsA(
        isA<FfcArchiveException>().having(
          (FfcArchiveException e) => e.failure,
          'failure',
          FfcArchiveFailure.tooLarge,
        ),
      ),
    );
  });

  test('进度出口：原生侧边解边写，结束时等于统计', () {
    final FfcArchiveProgress progress = FfcArchiveProgress.create();
    expect((progress.files, progress.bytes), (0, 0));
    final FfcArchiveExtractStats stats = ffcArchiveExtractSync(
      _fixture('plain.7z'),
      p.join(tmp.path, 'progress'),
      // 另一个 isolate 按地址包一层再传给解包，这里走同一条路。
      progress: FfcArchiveProgress.attach(progress.address),
    );
    expect(stats.files, 4);
    expect((progress.files, progress.bytes), (stats.files, stats.bytes));
    progress.dispose();
    progress.dispose();
    expect(() => progress.files, throwsA(isA<InvariantError>()));
    expect(() => FfcArchiveProgress.attach(0), throwsA(isA<ContractError>()));
  });

  test('取消标志已置位 → NativeCallCancelled', () {
    final FfcCancelFlag cancel = FfcCancelFlag.create()..cancel();
    addTearDown(cancel.dispose);
    expect(
      () => ffcArchiveExtractSync(
        _fixture('plain.zip'),
        p.join(tmp.path, 'cancelled'),
        cancel: cancel,
      ),
      throwsA(isA<NativeCallCancelled>()),
    );
  });

  group('软件包（software_package.zip：可执行文件 + 普通文件 + 相对符号链接）', () {
    final String package = _fixture('software_package.zip');

    test('导入链路的缺省：跳过符号链接、不写权限位', () {
      final String out = p.join(tmp.path, 'import');
      final FfcArchiveExtractStats stats = ffcArchiveExtractSync(package, out);
      expect(stats.files, 2);
      expect(File(p.join(out, 'engine', 'run')).existsSync(), isTrue);
      expect(
        FileSystemEntity.typeSync(
          p.join(out, 'engine', 'lib', 'libfoo.so'),
          followLinks: false,
        ),
        FileSystemEntityType.notFound,
      );
      if (!Platform.isWindows) {
        expect(
          File(p.join(out, 'engine', 'run')).statSync().mode & 0x49, // 0o111
          0,
          reason: '不可信的包不还原可执行位',
        );
      }
    });

    test('按软件包解：Unix 上还原可执行位与符号链接，Windows 上两样都没有', () {
      final String out = p.join(tmp.path, 'software');
      final FfcArchiveExtractStats stats = ffcArchiveExtractSync(
        package,
        out,
        restoreUnixMode: true,
        restoreSymlinks: true,
      );
      final String link = p.join(out, 'engine', 'lib', 'libfoo.so');
      if (Platform.isWindows) {
        expect(stats.files, 2);
        expect(
          FileSystemEntity.typeSync(link, followLinks: false),
          FileSystemEntityType.notFound,
        );
        return;
      }
      expect(stats.files, 3);
      expect(
        File(p.join(out, 'engine', 'run')).statSync().mode & 0x1ff, // 0o777
        0x1ed, // 0o755
      );
      expect(
        File(p.join(out, 'engine', 'lib', 'libfoo.so.1')).statSync().mode &
            0x1ff,
        0x1a4, // 0o644
      );
      expect(FileSystemEntity.isLinkSync(link), isTrue);
      expect(Link(link).targetSync(), 'libfoo.so.1');
      expect(File(link).readAsStringSync(), 'elf');
    });
  });
}
