/// `--json` 的失败出口（BUG-5646）：每个命令模块失败时 stdout 都是
/// `{"ok":false,"exitCode":…,"error":…}`，原因同时在 stderr。
///
/// 复审抓到的漏网（subgen / ocr / audiobook / import 的 `--json` 失败 stdout 为空）根因是
/// json 位要每个模块自己接；现在只在分发处按命令链建一个 `CommandIo`，经
/// `CliContext.io` 传给模块。这里对那四个模块各走一条失败路径，再走一条
/// `withServerRuntime` 的前置失败（缺配置），证明它们拿到的都是带 json 位的那一个。
library;

import 'dart:convert';

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/commands/audiobook_commands.dart';
import 'package:fushi_server/src/commands/import_commands.dart';
import 'package:fushi_server/src/commands/ocr_commands.dart';
import 'package:fushi_server/src/commands/subgen_commands.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'command_harness.dart';

void main() {
  late CommandHarness h;

  setUp(() async => h = await CommandHarness.create());
  tearDown(() => h.dispose());

  /// stdout 必须正好是一份失败文档，退出码与 [code] 一致，原因也在 stderr。
  void expectJsonFailure(int code, {required String mentions}) {
    final Object? doc = jsonDecode(h.out.toString());
    expect(doc, isA<Map<Object?, Object?>>());
    final Map<Object?, Object?> map = doc! as Map<Object?, Object?>;
    expect(map['ok'], isFalse);
    expect(map['exitCode'], code);
    expect('${map['error']}', contains(mentions));
    expect(h.err.toString(), contains(mentions));
  }

  test('import：找不到输入 → 66，stdout {"ok":false}（逐个列出缺的路径）', () async {
    final String a = p.join(h.tmp.path, 'missing-a.epub');
    final String b = p.join(h.tmp.path, 'missing-b.epub');
    expect(
      await h.run(const ImportCommands(), <String>[
        'import',
        'epub',
        a,
        b,
        '--json',
      ]),
      kExitNoInput,
    );
    expectJsonFailure(kExitNoInput, mentions: a);
    expect(h.out.toString(), contains('missing-b.epub'));
  });

  test('audiobook align：找不到音频 → 66，stdout {"ok":false}', () async {
    final String audio = p.join(h.tmp.path, 'no-such-audio');
    expect(
      await h.run(const AudiobookCommands(), <String>[
        'audiobook',
        'align',
        'book-key',
        '--audio',
        audio,
        '--json',
      ]),
      kExitNoInput,
    );
    expectJsonFailure(kExitNoInput, mentions: audio);
  });

  test('ocr screen：找不到截图 → 66，stdout {"ok":false}', () async {
    final String image = p.join(h.tmp.path, 'no-such.png');
    expect(
      await h.run(const OcrCommands(), <String>[
        'ocr',
        'screen',
        image,
        '--json',
      ]),
      kExitNoInput,
    );
    expectJsonFailure(kExitNoInput, mentions: image);
  });

  test('ocr manga：库里没有这本书 → 66，stdout {"ok":false}', () async {
    expect(
      await h.run(const OcrCommands(), <String>[
        'ocr',
        'manga',
        'no-such-book',
        '--json',
      ]),
      kExitNoInput,
    );
    expectJsonFailure(kExitNoInput, mentions: 'no-such-book');
  });

  test('subgen：找不到输入 → 66，stdout {"ok":false}', () async {
    final String video = p.join(h.tmp.path, 'no-such.mkv');
    expect(
      await h.run(const SubgenModule(), <String>['subgen', video, '--json']),
      kExitNoInput,
    );
    expectJsonFailure(kExitNoInput, mentions: 'no-such.mkv');
  });

  test('withServerRuntime 的前置失败（缺配置）同样经 fail：66，stdout {"ok":false}', () async {
    final CommandHarness bare = await CommandHarness.create(withConfig: false);
    try {
      final String epub = p.join(bare.tmp.path, 'a.epub');
      writeTestEpub(epub, 'A');
      expect(
        await bare.run(const ImportCommands(), <String>[
          'import',
          'epub',
          epub,
          '--json',
        ]),
        kExitNoInput,
      );
      final Map<Object?, Object?> doc =
          jsonDecode(bare.out.toString()) as Map<Object?, Object?>;
      expect(doc['ok'], isFalse);
      expect(doc['exitCode'], kExitNoInput);
      expect('${doc['error']}', contains(bare.configFile.path));
    } finally {
      await bare.dispose();
    }
  });

  test('不带 --json 时失败只写 stderr，stdout 为空', () async {
    final String a = p.join(h.tmp.path, 'missing.epub');
    expect(
      await h.run(const ImportCommands(), <String>['import', 'epub', a]),
      kExitNoInput,
    );
    expect(h.out.toString(), isEmpty);
    expect(h.err.toString(), contains(a));
  });
}
