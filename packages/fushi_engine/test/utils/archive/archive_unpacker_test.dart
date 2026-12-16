// ArchiveUnpacker：导入链路唯一的解包点的口令流程，全部走真原生库。zip / 7z 用真 7-Zip 打包
// 的加密夹具（packages/fushi_compute/test/fixtures/archive，口令 `fushi-pw`）；RAR 用真 RAR
// 3.00 / 3.93 / 4.20 / 7.x 打的包（同目录 rar/，来源见那里的 README.md）与测试里现拼的
// 最小 RAR5（support/minimal_rar5.dart）。
import 'dart:convert';
import 'dart:io';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_engine/utils/archive/archive_unpacker.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/minimal_rar5.dart';

const String _fixtures = '../fushi_compute/test/fixtures/archive';
const String _password = 'fushi-pw';

String _fixture(String name) => p.join(_fixtures, name);

String _rar(String name) => p.join(_fixtures, 'rar', name);

/// 记录调用的口令来源：[answers] 依次作答（null = 取消）。
final class _ScriptedPasswords implements ArchivePasswordProvider {
  _ScriptedPasswords(this.answers, {Map<String, String>? saved})
    : saved = saved ?? <String, String>{};

  final List<ArchivePasswordAnswer?> answers;
  final Map<String, String> saved;
  final List<ArchivePasswordRequest> asked = <ArchivePasswordRequest>[];
  final List<String> forgotten = <String>[];

  @override
  Future<ArchivePasswordAnswer?> ask(ArchivePasswordRequest request) async {
    asked.add(request);
    return answers.isEmpty ? null : answers.removeAt(0);
  }

  @override
  Future<void> forget(String fingerprint) async {
    forgotten.add(fingerprint);
    saved.remove(fingerprint);
  }

  @override
  Future<void> remember(String fingerprint, String password) async =>
      saved[fingerprint] = password;

  @override
  Future<String?> remembered(String fingerprint) async => saved[fingerprint];
}

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('archive_unpacker_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  void expectPages(String dir) {
    for (final String page in <String>['001.png', '002.png', '003.png']) {
      expect(File(p.join(dir, '卷1', page)).existsSync(), isTrue, reason: page);
    }
  }

  /// 目标目录旁不留暂存目录。
  void expectNoStagingLeft() {
    expect(
      tmp.listSync().where(
        (FileSystemEntity e) => e.path.contains('.unpacking-'),
      ),
      isEmpty,
    );
  }

  test('未加密的 zip / 7z 不问口令', () async {
    final _ScriptedPasswords passwords = _ScriptedPasswords(
      <ArchivePasswordAnswer?>[],
    );
    for (final String name in <String>['plain.zip', 'plain.7z']) {
      final String out = p.join(tmp.path, name);
      final ArchiveUnpackResult result = await ArchiveUnpacker(
        passwords: passwords,
      ).extract(_fixture(name), intoDir: out);
      expect(result.encrypted, isFalse);
      expect(result.files, 4);
      expectPages(out);
    }
    expect(passwords.asked, isEmpty);
    expectNoStagingLeft();
  });

  /// 把夹具按字节切成 `<name>.001`、`.002`、`.003`（7-Zip「分卷」的切法）放进 [dir]。
  List<String> splitFixture(String name, Directory dir) {
    final List<int> bytes = File(_fixture(name)).readAsBytesSync();
    final int chunk = (bytes.length + 2) ~/ 3;
    return <String>[
      for (int i = 0; i * chunk < bytes.length; i++)
        (File(
              p.join(dir.path, '$name.${'${i + 1}'.padLeft(3, '0')}'),
            )..writeAsBytesSync(
              bytes.sublist(
                i * chunk,
                (i + 1) * chunk > bytes.length ? bytes.length : (i + 1) * chunk,
              ),
            ))
            .path,
    ];
  }

  test('分卷 7z：从第一卷解开，整包记住的口令通用；后续卷 / 缺卷报 missingVolume', () async {
    final Directory parts = Directory(p.join(tmp.path, 'parts'))..createSync();
    final List<String> volumes = splitFixture('content_encrypted.7z', parts);
    final String wholeFp = (await ArchiveUnpacker().probe(
      _fixture('content_encrypted.7z'),
    )).fingerprint;
    final _ScriptedPasswords passwords = _ScriptedPasswords(
      <ArchivePasswordAnswer?>[],
      saved: <String, String>{wholeFp: _password},
    );
    final String out = p.join(tmp.path, 'out');
    final ArchiveUnpackResult result = await ArchiveUnpacker(
      passwords: passwords,
    ).extract(volumes.first, intoDir: out);
    expect(result.encrypted, isTrue);
    expect(result.files, 4);
    expectPages(out);
    expect(passwords.asked, isEmpty);

    Future<void> expectMissing(String path) => expectLater(
      ArchiveUnpacker(
        passwords: passwords,
      ).extract(path, intoDir: p.join(tmp.path, 'bad')),
      throwsA(
        isA<ArchiveUnpackException>().having(
          (ArchiveUnpackException e) => e.failure,
          'failure',
          ArchiveUnpackFailure.missingVolume,
        ),
      ),
    );
    await expectMissing(volumes[1]);
    File(volumes.last).deleteSync();
    await expectMissing(volumes.first);
    expectNoStagingLeft();
  });

  for (final String name in <String>[
    'aes256.zip',
    'zipcrypto.zip',
    'content_encrypted.7z',
    'header_encrypted.7z',
  ]) {
    test('$name：错口令提示后重试，对了解开并按指纹记住', () async {
      final _ScriptedPasswords passwords =
          _ScriptedPasswords(<ArchivePasswordAnswer?>[
            const ArchivePasswordAnswer('nope', remember: true),
            const ArchivePasswordAnswer(_password, remember: true),
          ]);
      final String out = p.join(tmp.path, 'out');
      final ArchiveUnpackResult result = await ArchiveUnpacker(
        passwords: passwords,
      ).extract(_fixture(name), intoDir: out);

      expect(result.encrypted, isTrue);
      expectPages(out);
      expect(passwords.asked, hasLength(2));
      expect(passwords.asked[0].previousWrong, isFalse);
      expect(passwords.asked[1].previousWrong, isTrue);
      expect(passwords.asked[1].attempt, 1);
      // 错口令那次没被记住，记住的是解开的那个。
      expect(passwords.saved.values.single, _password);
      expect(passwords.saved.keys.single, passwords.asked[0].fingerprint);
      expectNoStagingLeft();

      // 第二次导入同一个包：直接用记住的口令，不再问。
      final _ScriptedPasswords again = _ScriptedPasswords(
        <ArchivePasswordAnswer?>[],
        saved: Map<String, String>.of(passwords.saved),
      );
      await ArchiveUnpacker(
        passwords: again,
      ).extract(_fixture(name), intoDir: p.join(tmp.path, 'again'));
      expect(again.asked, isEmpty);
    });
  }

  test('记住的口令失效：删掉它、带提示重问', () async {
    final String fingerprint = (await ArchiveUnpacker().probe(
      _fixture('aes256.zip'),
    )).fingerprint;
    final _ScriptedPasswords passwords = _ScriptedPasswords(
      <ArchivePasswordAnswer?>[const ArchivePasswordAnswer(_password)],
      saved: <String, String>{fingerprint: 'stale'},
    );
    await ArchiveUnpacker(
      passwords: passwords,
    ).extract(_fixture('aes256.zip'), intoDir: p.join(tmp.path, 'out'));
    expect(passwords.forgotten, <String>[fingerprint]);
    expect(passwords.asked.single.rememberedRejected, isTrue);
    // 这次没勾记住：不留旧口令也不存新口令。
    expect(passwords.saved, isEmpty);
  });

  test('用户取消 → passwordCancelled，目标目录不留半截文件', () async {
    final String out = p.join(tmp.path, 'out');
    await expectLater(
      ArchiveUnpacker(
        passwords: _ScriptedPasswords(<ArchivePasswordAnswer?>[
          const ArchivePasswordAnswer('nope'),
          null,
        ]),
      ).extract(_fixture('content_encrypted.7z'), intoDir: out),
      throwsA(
        isA<ArchiveUnpackException>().having(
          (ArchiveUnpackException e) => e.failure,
          'failure',
          ArchiveUnpackFailure.passwordCancelled,
        ),
      ),
    );
    expect(Directory(out).existsSync(), isFalse);
    expectNoStagingLeft();
  });

  test('没有口令来源 / 只用记住的口令 → passwordRequired，不问', () async {
    final _ScriptedPasswords inner = _ScriptedPasswords(
      <ArchivePasswordAnswer?>[const ArchivePasswordAnswer(_password)],
    );
    for (final ArchivePasswordProvider? provider in <ArchivePasswordProvider?>[
      null,
      StoredOnlyArchivePasswords(inner),
    ]) {
      await expectLater(
        ArchiveUnpacker(passwords: provider).extract(
          _fixture('header_encrypted.7z'),
          intoDir: p.join(tmp.path, 'out'),
        ),
        throwsA(
          isA<ArchiveUnpackException>().having(
            (ArchiveUnpackException e) => e.failure,
            'failure',
            ArchiveUnpackFailure.passwordRequired,
          ),
        ),
      );
    }
    expect(inner.asked, isEmpty);
  });

  test('只用记住的口令：记过就能解', () async {
    final String fingerprint = (await ArchiveUnpacker().probe(
      _fixture('header_encrypted.7z'),
    )).fingerprint;
    final _ScriptedPasswords inner = _ScriptedPasswords(
      <ArchivePasswordAnswer?>[],
      saved: <String, String>{fingerprint: _password},
    );
    final String out = p.join(tmp.path, 'out');
    await ArchiveUnpacker(
      passwords: StoredOnlyArchivePasswords(inner),
    ).extract(_fixture('header_encrypted.7z'), intoDir: out);
    expectPages(out);
  });

  test('并入已存在的目标目录（同名覆盖、其它文件保留）', () async {
    final Directory out = Directory(p.join(tmp.path, 'out'))..createSync();
    File(p.join(out.path, 'keep.txt')).writeAsStringSync('keep');
    Directory(p.join(out.path, '卷1')).createSync();
    File(p.join(out.path, '卷1', '001.png')).writeAsStringSync('old');
    await ArchiveUnpacker().extract(_fixture('plain.zip'), intoDir: out.path);
    expect(File(p.join(out.path, 'keep.txt')).readAsStringSync(), 'keep');
    expect(
      File(p.join(out.path, '卷1', '001.png')).readAsBytesSync().take(4),
      <int>[0x89, 0x50, 0x4E, 0x47],
    );
    expectNoStagingLeft();
  });

  group('RAR（原生库）', () {
    Matcher failsWith(ArchiveUnpackFailure failure) => throwsA(
      isA<ArchiveUnpackException>().having(
        (ArchiveUnpackException e) => e.failure,
        'failure',
        failure,
      ),
    );

    test('RAR 3（LZSS / PPMd / 固实）、RAR 5、RAR 7 明文包不问口令', () async {
      final _ScriptedPasswords passwords = _ScriptedPasswords(
        <ArchivePasswordAnswer?>[],
      );
      final Map<String, (int, String)> cases = <String, (int, String)>{
        'compressed_text_rar300.rar': (1, 'text.txt'),
        'ppmd_lorem_rar300.rar': (1, 'lorem_127k.txt'),
        'solid_rar300.rar': (3, 'bigtext_64k.bin'),
        'm3_default.rar': (1, 'bigtext_64k.bin'),
        'rar723_unix_defaults.rar': (2, 'first.txt'),
      };
      for (final MapEntry<String, (int, String)> c in cases.entries) {
        final String out = p.join(tmp.path, c.key);
        final ArchiveUnpackResult result = await ArchiveUnpacker(
          passwords: passwords,
        ).extract(_rar(c.key), intoDir: out);
        expect(result.encrypted, isFalse, reason: c.key);
        expect(result.files, c.value.$1, reason: c.key);
        expect(File(p.join(out, c.value.$2)).existsSync(), isTrue);
      }
      expect(
        File(
          p.join(tmp.path, 'solid_rar300.rar', 'hello.txt'),
        ).readAsStringSync(),
        'Hello, RAR 3.x fixture world.\n',
      );
      expect(passwords.asked, isEmpty);
      expectNoStagingLeft();
    });

    for (final (String name, String member, String text)
        in <(String, String, String)>[
          ('rar4_password.rar', 'file1.txt', 'file1\n'),
          ('rar4_header_encrypted.rar', 'file1.txt', 'file1\n'),
          ('password_aes.rar', 'hello.txt', 'Hello, RAR 5.0 fixture world.\n'),
          (
            'header_encrypted.rar',
            'hello.txt',
            'Hello, RAR 5.0 fixture world.\n',
          ),
        ]) {
      test('$name：错口令提示后重试，对了解开并按指纹记住', () async {
        final _ScriptedPasswords passwords =
            _ScriptedPasswords(<ArchivePasswordAnswer?>[
              const ArchivePasswordAnswer('wrong'),
              const ArchivePasswordAnswer('password', remember: true),
            ]);
        final String out = p.join(tmp.path, 'out');
        final ArchiveUnpackResult result = await ArchiveUnpacker(
          passwords: passwords,
        ).extract(_rar(name), intoDir: out);
        expect(result.encrypted, isTrue);
        expect(result.files, 1);
        expect(File(p.join(out, member)).readAsStringSync(), text);
        expect(
          passwords.asked.map((ArchivePasswordRequest r) => r.previousWrong),
          <bool>[false, true],
        );
        expect(passwords.saved.values.single, 'password');
        expectNoStagingLeft();

        // 记住的口令下次直接用，不再问。
        final _ScriptedPasswords again = _ScriptedPasswords(
          <ArchivePasswordAnswer?>[],
          saved: passwords.saved,
        );
        await ArchiveUnpacker(
          passwords: again,
        ).extract(_rar(name), intoDir: p.join(tmp.path, 'again'));
        expect(again.asked, isEmpty);
      });
    }

    test('加密 RAR 没有口令来源 → passwordRequired，用户取消 → passwordCancelled', () async {
      for (final String name in <String>[
        'rar4_password.rar',
        'header_encrypted.rar',
      ]) {
        await expectLater(
          ArchiveUnpacker(
            passwords: const StoredOnlyArchivePasswords(),
          ).extract(_rar(name), intoDir: p.join(tmp.path, 'out')),
          failsWith(ArchiveUnpackFailure.passwordRequired),
        );
        await expectLater(
          ArchiveUnpacker(
            passwords: _ScriptedPasswords(<ArchivePasswordAnswer?>[null]),
          ).extract(_rar(name), intoDir: p.join(tmp.path, 'out')),
          failsWith(ArchiveUnpackFailure.passwordCancelled),
        );
      }
      expect(Directory(p.join(tmp.path, 'out')).existsSync(), isFalse);
      expectNoStagingLeft();
    });

    test(
      'RAR 分卷（.partN.rar / .rar + .r00）：从第一卷解开；后续卷 / 缺卷报 missingVolume',
      () async {
        final Map<String, List<String>> sets = <String, List<String>>{
          'rar5': <String>[
            'multivol.part1.rar',
            'multivol.part2.rar',
            'multivol.part3.rar',
          ],
          'rar3-part': <String>[
            'multivol_newnaming_rar300.part01.rar',
            'multivol_newnaming_rar300.part02.rar',
          ],
          'rar3-old': <String>[
            'multivol_oldnaming_rar300.rar',
            'multivol_oldnaming_rar300.r00',
          ],
        };
        for (final MapEntry<String, List<String>> set in sets.entries) {
          final Directory src = Directory(p.join(tmp.path, set.key))
            ..createSync();
          for (final String name in set.value) {
            File(_rar(name)).copySync(p.join(src.path, name));
          }
          final String first = p.join(src.path, set.value.first);
          final String last = p.join(src.path, set.value.last);
          final ArchiveUnpackResult result = await ArchiveUnpacker().extract(
            first,
            intoDir: p.join(src.path, 'out'),
          );
          expect(result.files, 1, reason: set.key);
          await expectLater(
            ArchiveUnpacker().extract(last, intoDir: p.join(src.path, 'later')),
            failsWith(ArchiveUnpackFailure.missingVolume),
            reason: '${set.key} 给了后续卷',
          );
          File(last).deleteSync();
          await expectLater(
            ArchiveUnpacker().extract(first, intoDir: p.join(src.path, 'cut')),
            failsWith(ArchiveUnpackFailure.missingVolume),
            reason: '${set.key} 缺最后一卷',
          );
        }
      },
    );

    test('非 ASCII 路径照原样解出；只解指定扩展名；超限 → tooLarge', () async {
      final File rar = File(p.join(tmp.path, 'pages.rar'))
        ..writeAsBytesSync(
          buildStoredRar5(<String, List<int>>{
            '测试游戏/主程序.txt': utf8.encode('hello rar5'),
            '测试游戏/001.png': <int>[0x89, 0x50, 0x4E, 0x47],
            '测试游戏/002.png': <int>[0x89, 0x50, 0x4E, 0x47],
          }),
        );
      final ArchiveUnpacker unpacker = ArchiveUnpacker();
      expect(await unpacker.listEntryNames(rar.path), <String>[
        '测试游戏/主程序.txt',
        '测试游戏/001.png',
        '测试游戏/002.png',
      ]);
      final String all = p.join(tmp.path, 'all');
      expect((await unpacker.extract(rar.path, intoDir: all)).files, 3);
      expect(
        File(p.join(all, '测试游戏', '主程序.txt')).readAsStringSync(),
        'hello rar5',
      );
      final String pages = p.join(tmp.path, 'pages');
      final ArchiveUnpackResult onlyPages = await unpacker.extract(
        rar.path,
        intoDir: pages,
        includeExtensions: <String>{'.png'},
      );
      expect(onlyPages.files, 2);
      expect(File(p.join(pages, '测试游戏', '主程序.txt')).existsSync(), isFalse);
      await expectLater(
        unpacker.extract(
          rar.path,
          intoDir: p.join(tmp.path, 'big'),
          maxTotalBytes: 5,
        ),
        failsWith(ArchiveUnpackFailure.tooLarge),
      );
      await expectLater(
        unpacker.extract(
          rar.path,
          intoDir: p.join(tmp.path, 'many'),
          maxEntries: 2,
        ),
        failsWith(ArchiveUnpackFailure.tooLarge),
      );
      expectNoStagingLeft();
    });

    test('条目路径越界 / 绝对路径 / 备用流 → unsafeEntry，一个文件都不写', () async {
      for (final String evil in <String>[
        '../escape.png',
        'a/../../escape.png',
        '/abs/escape.png',
        'C:/escape.png',
        'page.png:stream',
      ]) {
        final File rar = File(p.join(tmp.path, 'unsafe.rar'))
          ..writeAsBytesSync(
            buildStoredRar5(<String, List<int>>{
              'ok.png': <int>[1, 2, 3],
              evil: <int>[4, 5, 6],
            }),
          );
        final String out = p.join(tmp.path, 'nested', 'out');
        await expectLater(
          ArchiveUnpacker().extract(rar.path, intoDir: out),
          failsWith(ArchiveUnpackFailure.unsafeEntry),
          reason: evil,
        );
        expect(Directory(out).existsSync(), isFalse, reason: evil);
        expect(
          File(p.join(tmp.path, 'nested', 'escape.png')).existsSync(),
          isFalse,
        );
        expect(File(p.join(tmp.path, 'escape.png')).existsSync(), isFalse);
      }
      expectNoStagingLeft();
    });

    test('链接 / 副本条目不写，普通文件照解', () async {
      final String out = p.join(tmp.path, 'links');
      final ArchiveUnpackResult result = await ArchiveUnpacker().extract(
        _rar('flat_links.rar'),
        intoDir: out,
      );
      expect(result.files, 2);
      expect(File(p.join(out, 'local.txt')).readAsStringSync(), 'local\n');
      expect(
        File(p.join(out, 'c', 'target.txt')).readAsStringSync(),
        'target\n',
      );
      expect(Directory(p.join(out, 'a')).existsSync(), isFalse);
      expect(Directory(p.join(out, 'b')).existsSync(), isFalse);
      await for (final FileSystemEntity entity in Directory(
        out,
      ).list(recursive: true, followLinks: false)) {
        expect(entity, isNot(isA<Link>()));
      }
    });

    test('声明 4 GiB 以上字典的包 → tooLarge（不照单分配）', () async {
      await expectLater(
        ArchiveUnpacker().extract(
          _rar('rar723_rar5_compat_solid.rar'),
          intoDir: p.join(tmp.path, 'dict'),
        ),
        failsWith(ArchiveUnpackFailure.tooLarge),
      );
      expectNoStagingLeft();
    });

    test('只有魔数的坏 RAR → corrupt；.rar 扩展名但不是压缩包 → unsupported', () async {
      final File cut = File(p.join(tmp.path, 'cut.rar'))
        ..writeAsBytesSync(<int>[
          0x52,
          0x61,
          0x72,
          0x21,
          0x1A,
          0x07,
          0x01,
          0x00,
        ]);
      await expectLater(
        ArchiveUnpacker().extract(cut.path, intoDir: p.join(tmp.path, 'out')),
        failsWith(ArchiveUnpackFailure.corrupt),
      );
      final File junk = File(p.join(tmp.path, 'junk.cbr'))
        ..writeAsStringSync('not an archive at all');
      await expectLater(
        ArchiveUnpacker().extract(junk.path, intoDir: p.join(tmp.path, 'out')),
        failsWith(ArchiveUnpackFailure.unsupported),
      );
    });

    test(
      'listEntryNames：列得出就给名字；条目表加密 / 坏包 / 不是压缩包 / 文件不存在 → null，不抛',
      () async {
        final ArchiveUnpacker unpacker = ArchiveUnpacker();
        expect(
          await unpacker.listEntryNames(_rar('solid_rar300.rar')),
          <String>['hello.txt', 'tiny.txt', 'bigtext_64k.bin'],
        );
        // RAR 4 的 Unicode 名（WinRAR 4.20 打的包）；条目内容加密不妨碍列名字。
        expect(
          await unpacker.listEntryNames(
            _rar('rar4_mixed_visible_names_password.rar'),
          ),
          <String>['1File.txt', '2中文.txt', '3Sec.txt'],
        );
        expect(
          await unpacker.listEntryNames(_rar('header_encrypted.rar')),
          isNull,
        );
        expect(
          await unpacker.listEntryNames(_rar('rar4_header_encrypted.rar')),
          isNull,
        );
        final File cut = File(p.join(tmp.path, 'cut.rar'))
          ..writeAsBytesSync(<int>[
            0x52,
            0x61,
            0x72,
            0x21,
            0x1A,
            0x07,
            0x01,
            0x00,
          ]);
        expect(await unpacker.listEntryNames(cut.path), isNull);
        final File junk = File(p.join(tmp.path, 'junk.rar'))
          ..writeAsStringSync('nope');
        expect(await unpacker.listEntryNames(junk.path), isNull);
        expect(
          await unpacker.listEntryNames(p.join(tmp.path, 'missing.rar')),
          isNull,
        );
      },
    );
  });

  group('软件包 / 进度 / 取消', () {
    test('进度：结束时报终值，总量来自条目表', () async {
      final List<ArchiveUnpackProgress> seen = <ArchiveUnpackProgress>[];
      final ArchiveUnpackResult result = await ArchiveUnpacker().extract(
        _fixture('plain.7z'),
        intoDir: p.join(tmp.path, 'out'),
        onProgress: seen.add,
      );
      expect(result.files, 4);
      expect(seen, isNotEmpty);
      expect(seen.last.files, 4);
      expect(seen.last.totalFiles, 4);
      expect(seen.last.bytes, seen.last.totalBytes);
      expect(seen.last.fraction, 1.0);
      expect(
        const ArchiveUnpackProgress(
          files: 0,
          bytes: 5,
          totalFiles: 0,
          totalBytes: 0,
        ).fraction,
        isNull,
        reason: '总量未知时不给比例',
      );
    });

    test('取消令牌已置位 → ArchiveUnpackCancelled，目标目录不留东西', () async {
      final ArchiveUnpackCancel cancel = ArchiveUnpackCancel()..cancel();
      final String out = p.join(tmp.path, 'out');
      await expectLater(
        ArchiveUnpacker().extract(
          _fixture('plain.zip'),
          intoDir: out,
          cancel: cancel,
        ),
        throwsA(isA<ArchiveUnpackCancelled>()),
      );
      expect(Directory(out).existsSync(), isFalse);
      expect(tmp.listSync(), isEmpty);
    });

    test('解到一半取消：原生库报已取消 → ArchiveUnpackCancelled，暂存目录清掉', () async {
      final ArchiveUnpackCancel cancel = ArchiveUnpackCancel();
      bool flagSet = false;
      final ArchiveUnpacker unpacker = ArchiveUnpacker(
        nativeExtract:
            (
              String archivePath,
              String destDir,
              ArchiveNativeExtractOptions options,
            ) async {
              File(p.join(destDir, 'half.bin')).writeAsStringSync('half');
              options.cancel!.listen(() => flagSet = true);
              cancel.cancel();
              throw const NativeCallCancelled(
                'ffc_archive_extract',
                FfiStatus.cancelled,
              );
            },
      );
      await expectLater(
        unpacker.extract(
          _fixture('plain.zip'),
          intoDir: p.join(tmp.path, 'out'),
          cancel: cancel,
        ),
        throwsA(isA<ArchiveUnpackCancelled>()),
      );
      expect(flagSet, isTrue);
      expect(tmp.listSync(), isEmpty);
    });

    test('上限与软件包开关原样传到原生解包', () async {
      ArchiveNativeExtractOptions? seen;
      final ArchiveUnpacker unpacker = ArchiveUnpacker(
        nativeExtract:
            (
              String archivePath,
              String destDir,
              ArchiveNativeExtractOptions options,
            ) async {
              seen = options;
              return const FfcArchiveExtractStats(files: 0, bytes: 0);
            },
      );
      await unpacker.extract(
        _fixture('plain.zip'),
        intoDir: p.join(tmp.path, 'a'),
      );
      expect(seen!.softwarePackage, isFalse, reason: '导入链路缺省不还原');
      expect((seen!.maxTotalBytes, seen!.maxEntries), (0, 0));
      const int sixteenGiB = 16 * 1024 * 1024 * 1024;
      await unpacker.extract(
        _fixture('plain.zip'),
        intoDir: p.join(tmp.path, 'b'),
        maxTotalBytes: sixteenGiB,
        maxEntries: 100000,
        softwarePackage: true,
      );
      expect(seen!.softwarePackage, isTrue);
      expect((seen!.maxTotalBytes, seen!.maxEntries), (sixteenGiB, 100000));
    });

    test('超过这一次给的上限 → tooLarge（真原生库）', () async {
      await expectLater(
        ArchiveUnpacker().extract(
          _fixture('software_package.zip'),
          intoDir: p.join(tmp.path, 'out'),
          maxTotalBytes: 4,
          softwarePackage: true,
        ),
        throwsA(
          isA<ArchiveUnpackException>().having(
            (ArchiveUnpackException e) => e.failure,
            'failure',
            ArchiveUnpackFailure.tooLarge,
          ),
        ),
      );
      expect(tmp.listSync(), isEmpty);
    });

    test('按软件包解并入已有目录：Unix 上可执行位与符号链接都在', () async {
      final String out = p.join(tmp.path, 'out');
      File(p.join(out, 'engine', 'lib', 'keep.txt'))
        ..createSync(recursive: true)
        ..writeAsStringSync('keep');
      final ArchiveUnpackResult result = await ArchiveUnpacker().extract(
        _fixture('software_package.zip'),
        intoDir: out,
        softwarePackage: true,
      );
      expect(
        File(p.join(out, 'engine', 'lib', 'keep.txt')).existsSync(),
        isTrue,
      );
      expect(File(p.join(out, 'engine', 'run')).existsSync(), isTrue);
      final String link = p.join(out, 'engine', 'lib', 'libfoo.so');
      if (Platform.isWindows) {
        // Windows 的包里没有这两样，原生库在 Windows 上也不还原。
        expect(result.files, 2);
        return;
      }
      expect(result.files, 3);
      expect(FileSystemEntity.isLinkSync(link), isTrue);
      expect(Link(link).targetSync(), 'libfoo.so.1');
      expect(
        File(p.join(out, 'engine', 'run')).statSync().mode & 0x49, // 0o111
        0x49,
      );
    });
  });

  test('不认识的格式 → unsupported', () async {
    final File junk = File(p.join(tmp.path, 'x.7z'))..writeAsStringSync('7z');
    await expectLater(
      ArchiveUnpacker().extract(junk.path, intoDir: p.join(tmp.path, 'out')),
      throwsA(
        isA<ArchiveUnpackException>().having(
          (ArchiveUnpackException e) => e.failure,
          'failure',
          ArchiveUnpackFailure.unsupported,
        ),
      ),
    );
  });
}
