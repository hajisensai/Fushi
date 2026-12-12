// ArchiveUnpacker：导入链路唯一的解包点的口令流程。zip / 7z 用真 7-Zip 打包的加密夹具
// （packages/fushi_compute/test/fixtures/archive，口令 `fushi-pw`）走真原生库；RAR 走注入的
// 假 7-Zip 进程。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/utils/archive/archive_unpacker.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const String _fixtures = '../fushi_compute/test/fixtures/archive';
const String _password = 'fushi-pw';

String _fixture(String name) => p.join(_fixtures, name);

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

Future<void> main() async {
  final String? realSevenZip = await SevenZipLocator().find();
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

  group('RAR（7-Zip 命令行）', () {
    late File rar;
    setUp(() {
      rar = File(p.join(tmp.path, 'book.rar'))
        ..writeAsBytesSync(<int>[0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0]);
    });

    const String listing =
        'Path = book.rar\n'
        'Type = Rar5\n\n'
        '----------\n'
        'Path = pages\\001.png\n'
        'Folder = -\n'
        'Size = 3\n'
        'Attributes = A\n'
        'Alternate Stream = -\n'
        'Encrypted = +\n'
        'Symbolic Link = \n'
        'Hard Link = \n'
        'Copy Link = \n';

    // 两种口令通道：标准输入（Windows 缺省，口令不进命令行）与 `-p`（类 Unix）。
    for (final bool viaStdin in <bool>[true, false]) {
      final String mode = viaStdin ? '标准输入' : '-p';

      /// 这次调用给 7-Zip 的口令（没给返回 null）。
      String? passwordOf(List<String> args, String? stdin) {
        if (viaStdin) {
          expect(
            args.where((String a) => a.startsWith('-p')),
            isEmpty,
            reason: '口令经标准输入时命令行里不能出现 -p',
          );
          expect(stdin, isNotNull);
          expect(stdin, endsWith('\n'));
          final String line = stdin!.substring(0, stdin.length - 1);
          return line.isEmpty ? null : line;
        }
        expect(stdin, isNull);
        final String flag = args.firstWhere((String a) => a.startsWith('-p'));
        return flag == '-p-' ? null : flag.substring(2);
      }

      test('条目表加密：问口令，错了重问，口令经$mode传给 7-Zip', () async {
        final List<List<String>> calls = <List<String>>[];
        final List<String?> given = <String?>[];
        final ArchiveUnpacker unpacker = ArchiveUnpacker(
          sevenZipOverride: 'fake-7z',
          passwordViaStdin: viaStdin,
          passwords: _ScriptedPasswords(<ArchivePasswordAnswer?>[
            const ArchivePasswordAnswer('nope'),
            const ArchivePasswordAnswer(_password),
          ]),
          runProcess: (String exe, List<String> args, {String? stdin}) async {
            calls.add(args);
            final String? password = passwordOf(args, stdin);
            given.add(password);
            // 包名前有 `--`：`-` 开头的包名不会被当成开关。
            expect(args[args.length - 2], '--');
            expect(args.last, rar.path);
            if (args.first == 'l') {
              return password == _password
                  ? ProcessResult(1, 0, listing, '')
                  : ProcessResult(
                      1,
                      2,
                      '',
                      'ERROR: book.rar : Can not open encrypted archive. Wrong password?',
                    );
            }
            final String outDir = args
                .firstWhere((String a) => a.startsWith('-o'))
                .substring(2);
            File(p.join(outDir, 'pages', '001.png'))
              ..createSync(recursive: true)
              ..writeAsStringSync('png');
            return ProcessResult(1, 0, '', '');
          },
        );
        final String out = p.join(tmp.path, 'out');
        final ArchiveUnpackResult result = await unpacker.extract(
          rar.path,
          intoDir: out,
          includeExtensions: <String>{'.png'},
        );
        expect(result.files, 1);
        expect(File(p.join(out, 'pages', '001.png')).existsSync(), isTrue);
        expect(calls.map((List<String> c) => c.first), <String>[
          'l', // 不带口令：列不出
          'l', // 错口令
          'l', // 对口令
          'x',
        ]);
        expect(given, <String?>[null, 'nope', _password, _password]);
        expect(calls.last, contains('-ir!*.png'));
      });

      test('条目内容加密（$mode）：清单不带口令就能读，解压报口令错就重问', () async {
        int extractCalls = 0;
        final _ScriptedPasswords passwords =
            _ScriptedPasswords(<ArchivePasswordAnswer?>[
              const ArchivePasswordAnswer('nope'),
              const ArchivePasswordAnswer(_password),
            ]);
        final ArchiveUnpacker unpacker = ArchiveUnpacker(
          sevenZipOverride: 'fake-7z',
          passwordViaStdin: viaStdin,
          passwords: passwords,
          runProcess: (String exe, List<String> args, {String? stdin}) async {
            final String? password = passwordOf(args, stdin);
            if (args.first == 'l') return ProcessResult(1, 0, listing, '');
            extractCalls++;
            if (password != _password) {
              return ProcessResult(
                1,
                2,
                'ERROR: Wrong password : pages\\001.png',
                '',
              );
            }
            final String outDir = args
                .firstWhere((String a) => a.startsWith('-o'))
                .substring(2);
            File(p.join(outDir, '001.png')).writeAsStringSync('png');
            return ProcessResult(1, 0, '', '');
          },
        );
        await unpacker.extract(rar.path, intoDir: p.join(tmp.path, 'out'));
        expect(extractCalls, 2);
        expect(
          passwords.asked.map((ArchivePasswordRequest r) => r.attempt),
          <int>[0, 1],
        );
        expectNoStagingLeft();
      });
    }

    test('找不到 7-Zip → toolMissing', () async {
      await expectLater(
        ArchiveUnpacker(
          sevenZipOverride: '',
        ).extract(rar.path, intoDir: p.join(tmp.path, 'out')),
        throwsA(
          isA<ArchiveUnpackException>().having(
            (ArchiveUnpackException e) => e.failure,
            'failure',
            ArchiveUnpackFailure.toolMissing,
          ),
        ),
      );
    });

    test('RAR5 空 Symbolic Link / Hard Link 放行，非空符号链接、备用流与越界硬链接拒收', () async {
      ArchiveUnpacker unpackerWithListing(String listOutput) => ArchiveUnpacker(
        sevenZipOverride: 'fake-7z',
        runProcess: (String exe, List<String> args, {String? stdin}) async {
          if (args.first == 'l') return ProcessResult(1, 0, listOutput, '');
          final String outDir = args
              .firstWhere((String a) => a.startsWith('-o'))
              .substring(2);
          File(p.join(outDir, 'game', 'game.exe'))
            ..createSync(recursive: true)
            ..writeAsStringSync('mz');
          return ProcessResult(1, 0, '', '');
        },
      );

      const String safeListing =
          'Path = game.rar\nType = Rar5\n\n----------\n'
          'Path = game\\game.exe\nFolder = -\nSize = 2\nAttributes = A\n'
          'Alternate Stream = -\nEncrypted = -\n'
          'Symbolic Link = \nHard Link = \nCopy Link = \n\n'
          'Path = game\\dup.exe\nFolder = -\nSize = 2\nAttributes = A\n'
          'Alternate Stream = -\nEncrypted = -\n'
          'Symbolic Link = \nHard Link = game\\game.exe\nCopy Link = \n';
      final String out = p.join(tmp.path, 'safe_out');
      final ArchiveUnpackResult result = await unpackerWithListing(
        safeListing,
      ).extract(rar.path, intoDir: out);
      expect(result.files, 1);
      expect(File(p.join(out, 'game', 'game.exe')).existsSync(), isTrue);

      for (final String unsafeField in <String>[
        'Symbolic Link = ..\\secret.txt',
        'Alternate Stream = +',
        'Hard Link = ..\\outside.txt',
        'Copy Link = /etc/passwd',
      ]) {
        final String badListing =
            'Path = bad.rar\nType = Rar5\n\n----------\n'
            'Path = game\\bad.exe\nFolder = -\nSize = 2\nAttributes = A\n'
            'Alternate Stream = -\nEncrypted = -\n'
            'Symbolic Link = \nHard Link = \nCopy Link = \n'
            '$unsafeField\n';
        await expectLater(
          unpackerWithListing(
            badListing,
          ).extract(rar.path, intoDir: p.join(tmp.path, 'bad_out')),
          throwsA(
            isA<ArchiveUnpackException>().having(
              (ArchiveUnpackException e) => e.failure,
              'failure',
              ArchiveUnpackFailure.unsafeEntry,
            ),
          ),
          reason: unsafeField,
        );
      }
      expectNoStagingLeft();
    });

    test('解包恒带 -smemx2g（不再按失败去掉开关）', () async {
      final List<List<String>> extractArgs = <List<String>>[];
      const String plainListing =
          'Path = book.rar\nType = Rar5\n\n----------\n'
          'Path = pages\\001.png\nFolder = -\nSize = 3\nAttributes = A\n'
          'Alternate Stream = -\nEncrypted = -\n'
          'Symbolic Link = \nHard Link = \nCopy Link = \n';
      final ArchiveUnpacker unpacker = ArchiveUnpacker(
        sevenZipOverride: 'new-7z',
        runProcess: (String exe, List<String> args, {String? stdin}) async {
          if (args.first == 'l') {
            return ProcessResult(1, 0, plainListing, '');
          }
          extractArgs.add(args);
          final String outDir = args
              .firstWhere((String a) => a.startsWith('-o'))
              .substring(2);
          File(p.join(outDir, 'pages', '001.png'))
            ..createSync(recursive: true)
            ..writeAsStringSync('png');
          return ProcessResult(1, 0, '', '');
        },
      );
      final ArchiveUnpackResult r = await unpacker.extract(
        rar.path,
        intoDir: p.join(tmp.path, 'out1'),
      );
      expect(r.files, 1);
      expect(extractArgs, hasLength(1));
      expect(extractArgs.single, contains('-smemx2g'));
      expectNoStagingLeft();
    });

    test('7-Zip 版本过旧（22.01）→ 候选被跳过，解包给出「版本过旧」而非 toolMissing', () async {
      final List<String> calls = <String>[];
      final ArchiveUnpacker unpacker = ArchiveUnpacker(
        runProcess: (String exe, List<String> args, {String? stdin}) async {
          calls.add('$exe ${args.join(' ')}'.trim());
          if (exe == 'where' || exe == 'which') {
            return ProcessResult(1, 0, '/fake/${args.single}\n', '');
          }
          if (args.isEmpty) {
            return ProcessResult(
              1,
              0,
              '\n7-Zip [64] 22.01 : Copyright (c) 1999-2022 Igor Pavlov\n',
              '',
            );
          }
          fail('过旧的 7-Zip 不应被用来列目录 / 解包：$exe $args');
        },
      );
      await expectLater(
        unpacker.extract(rar.path, intoDir: p.join(tmp.path, 'out_old')),
        throwsA(
          isA<ArchiveUnpackException>()
              .having(
                (ArchiveUnpackException e) => e.failure,
                'failure',
                ArchiveUnpackFailure.toolOutdated,
              )
              .having(
                (ArchiveUnpackException e) => e.detail,
                'detail',
                allOf(contains('版本过旧'), contains('22.01')),
              ),
        ),
      );
      expect(unpacker.sevenZipLocator.rejectedVersion, '22.01');
    });

    test(
      '真实 7-Zip 解包 RAR5（含非 ASCII 路径与真实空 Symbolic Link 输出）',
      skip: realSevenZip == null
          ? '本机没有 ≥${kMinSevenZipVersion} 的 7-Zip'
          : false,
      () async {
        final String sevenZip = realSevenZip!;
        final File realRar = File(p.join(tmp.path, 'real_rar5.rar'))
          ..writeAsBytesSync(
            _buildMinimalRar5('测试游戏/主程序.txt', utf8.encode('hello rar5')),
          );
        final ArchiveUnpacker unpacker = ArchiveUnpacker(
          sevenZipOverride: sevenZip,
        );
        final List<String>? names = await unpacker.listEntryNamesWithCli(
          realRar.path,
        );
        expect(names, isNotNull);
        expect(names!.single.replaceAll('\\', '/'), '测试游戏/主程序.txt');

        final String out = p.join(tmp.path, 'real_out');
        final ArchiveUnpackResult result = await unpacker.extract(
          realRar.path,
          intoDir: out,
        );
        expect(result.encrypted, isFalse);
        expect(result.files, 1);
        expect(
          File(p.join(out, '测试游戏', '主程序.txt')).readAsStringSync(),
          'hello rar5',
        );
        expectNoStagingLeft();
      },
    );
  });

  group('SevenZipLocator 版本门', () {
    SevenZipLocator locatorWith(Map<String, String> bannerByExe) =>
        SevenZipLocator(
          runProcess: (String exe, List<String> args, {String? stdin}) async {
            if (exe == 'where' || exe == 'which') {
              final String name = args.single;
              return bannerByExe.containsKey('/fake/$name')
                  ? ProcessResult(1, 0, '/fake/$name\n', '')
                  : ProcessResult(1, 1, '', '');
            }
            return ProcessResult(1, 0, bannerByExe[exe] ?? '', '');
          },
        );

    test('banner 解析：各发行形态', () {
      expect(
        SevenZipVersion.parseBanner('7-Zip 24.08 (x64) : Copyright'),
        isA<SevenZipVersion>().having(
          (SevenZipVersion v) => '$v',
          'v',
          '24.08',
        ),
      );
      expect(
        '${SevenZipVersion.parseBanner('7-Zip (z) 23.01 (x64)')}',
        '23.01',
      );
      expect(
        '${SevenZipVersion.parseBanner('7-Zip [64] 16.02 : Copyright')}',
        '16.02',
      );
      expect(SevenZipVersion.parseBanner('not a banner'), isNull);
    });

    test('最低版本是 24.03：23.01 / 24.01 过旧，24.03 起放行', () {
      expect(
        SevenZipVersion(23, 1).compareTo(kMinSevenZipVersion),
        lessThan(0),
      );
      expect(
        SevenZipVersion(24, 1).compareTo(kMinSevenZipVersion),
        lessThan(0),
      );
      expect(SevenZipVersion(24, 3).compareTo(kMinSevenZipVersion), 0);
      expect(
        SevenZipVersion(26, 2).compareTo(kMinSevenZipVersion),
        greaterThan(0),
      );
    });

    test('旧版跳过、新版通过；旧版排在前面时落到后面的新版', () async {
      final SevenZipLocator locator = locatorWith(<String, String>{
        '/fake/7z': '7-Zip 22.01 (x64)',
        '/fake/7za': '7-Zip (a) 24.08 (x64)',
      });
      expect(await locator.find(), '/fake/7za');
    });

    test('全部过旧 → find 为 null 并记下被拒版本', () async {
      final SevenZipLocator locator = locatorWith(<String, String>{
        '/fake/7z': '7-Zip 23.01 (x64)',
      });
      expect(await locator.find(), isNull);
      expect(locator.rejectedVersion, '23.01');
    });

    test('新版 → 通过且无被拒版本', () async {
      final SevenZipLocator locator = locatorWith(<String, String>{
        '/fake/7z': '7-Zip 24.03 (x64)',
      });
      expect(await locator.find(), '/fake/7z');
      expect(locator.rejectedVersion, isNull);
    });
  });

  test('runArchiveProcess 按调用方声明的编码解码输出（不依赖真实 7-Zip）', () async {
    final String script = p.join(tmp.path, 'emit_utf8.dart');
    File(script).writeAsStringSync(
      "import 'dart:io';\n"
      'void main() => stdout.add(<int>[0xE6, 0xB5, 0x8B, 0xE8, 0xAF, 0x95]);\n',
    );
    final ProcessResult utf8Result = await runSevenZipProcess(
      Platform.resolvedExecutable,
      <String>[script],
    );
    expect(utf8Result.exitCode, 0);
    expect(utf8Result.stdout, '测试');
    final ProcessResult viaStdin = await runArchiveProcess(
      Platform.resolvedExecutable,
      <String>[script],
      stdin: '',
      outputEncoding: const Utf8Codec(allowMalformed: true),
    );
    expect(viaStdin.stdout, '测试');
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

/// 构造一个最小合法 RAR5（Store 无压缩，单文件，UTF-8 条目名），用于端到端验证真实 7-Zip 输出。
Uint8List _buildMinimalRar5(String entryName, List<int> content) {
  List<int> vint(int value) {
    final List<int> out = <int>[];
    int v = value;
    while (true) {
      final int byte = v & 0x7F;
      v >>= 7;
      if (v != 0) {
        out.add(byte | 0x80);
      } else {
        out.add(byte);
        break;
      }
    }
    return out;
  }

  List<int> u32le(int value) => <int>[
    value & 0xFF,
    (value >> 8) & 0xFF,
    (value >> 16) & 0xFF,
    (value >> 24) & 0xFF,
  ];

  List<int> block(
    int type,
    int flags,
    List<int> body, [
    List<int> data = const <int>[],
  ]) {
    final List<int> header = <int>[
      ...vint(type),
      ...vint(flags),
      if ((flags & 0x0002) != 0) ...vint(data.length),
      ...body,
    ];
    final List<int> sizePrefix = vint(header.length);
    final int crc = _crc32(<int>[...sizePrefix, ...header]);
    return <int>[...u32le(crc), ...sizePrefix, ...header, ...data];
  }

  final List<int> nameBytes = utf8.encode(entryName);
  final List<int> fileBody = <int>[
    ...vint(0x04), // 文件标志：含 CRC32
    ...vint(content.length), // 解压后大小
    ...vint(0x20), // Windows Archive 属性
    ...u32le(_crc32(content)),
    ...vint(0), // 压缩信息：v0 Store
    ...vint(0), // 宿主系统：Windows
    ...vint(nameBytes.length),
    ...nameBytes,
  ];
  return Uint8List.fromList(<int>[
    0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00, // RAR5 魔数
    ...block(1, 0, vint(0)), // 主归档头
    ...block(2, 0x0002, fileBody, content), // 文件头 + 数据
    ...block(5, 0, vint(0)), // 结束头
  ]);
}

int _crc32(List<int> bytes) {
  int crc = 0xFFFFFFFF;
  for (final int byte in bytes) {
    crc ^= byte;
    for (int i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
