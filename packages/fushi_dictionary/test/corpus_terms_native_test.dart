import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';

/// 「我库里的例句」的词元来源（[FushiDicts.runWithCorpusTerms]）在真原生库上的端到端：
/// 引擎 isolate 借出句柄、专门的语料 isolate 带库路径重建绑定、作业闭包只拿到词元函数、
/// 一次 FFI 处理一整批句子，返回原生线格式。原生语义（词典形 / UTF-16 / 拉丁词跳过）由
/// ctest `corpus_terms_ffi_test` 钉；这一组补上 Dart 封送与借用这段。
///
/// fushidicts_ffi 动态库是硬依赖（native/crates.json：host_test_lib），缺库这一组直接失败、不 skip：
/// 加载器按 `FUSHI_DICTS_LIB` → 本仓 `native/fushidicts/prebuilt/<平台>/` 的顺序找
/// （`tool/native_libs.ps1` / `tool/bootstrap.sh` / dist worker / CI 的 host-test-libs 备）。
List<List<(int, int, String)>> decode(Uint8List bytes, int sentences) {
  final ByteData d = ByteData.sublistView(bytes);
  int at = 0;
  int u32() {
    final int v = d.getUint32(at, Endian.little);
    at += 4;
    return v;
  }

  final List<List<(int, int, String)>> out = <List<(int, int, String)>>[];
  for (int s = 0; s < sentences; s++) {
    final int n = u32();
    final List<(int, int, String)> tokens = <(int, int, String)>[];
    for (int i = 0; i < n; i++) {
      final int start = u32();
      final int len = u32();
      final int bytesLen = u32();
      tokens.add((
        start,
        len,
        utf8.decode(Uint8List.sublistView(bytes, at, at + bytesLen)),
      ));
      at += bytesLen;
    }
    out.add(tokens);
  }
  expect(at, bytes.length);
  return out;
}

void main() {
  group('语料词元（真原生库）', () {
    late Directory root;

    setUpAll(() async {
      await FushiDicts.preloadTransformsFrom(
        (String key) => File('../../fushi/$key').readAsString(),
      );
      root = Directory.systemTemp.createTempSync('fushi_corpus_terms');
      final Archive archive = Archive();
      void add(String name, String content) {
        final List<int> bytes = utf8.encode(content);
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
      }

      add('index.json', '{"title":"CorpusTerms","format":3,"revision":"1"}');
      add(
        'term_bank_1.json',
        jsonEncode(<Object>[
          <Object>[
            '食べる',
            'たべる',
            '',
            'v1',
            0,
            <String>['eat'],
            0,
            '',
          ],
          <Object>[
            '猫',
            'ねこ',
            '',
            '',
            0,
            <String>['cat'],
            0,
            '',
          ],
          <Object>[
            'go',
            '',
            '',
            'v',
            0,
            <String>['move'],
            0,
            '',
          ],
          <Object>[
            'see',
            '',
            '',
            'v',
            0,
            <String>['perceive'],
            0,
            '',
          ],
          <Object>[
            'saw',
            '',
            '',
            'n',
            0,
            <String>['cutting tool'],
            0,
            '',
          ],
        ]),
      );
      final File zip = File('${root.path}/d.zip')
        ..writeAsBytesSync(ZipEncoder().encode(archive)!);
      final FushiImportResult imported = await FushiDicts.importDictionary(
        zip.path,
        '${root.path}/out',
      );
      expect(imported.success, isTrue, reason: imported.error);
      unawaited(
        FushiDicts.schedule(
          EngineLoadSpec(
            termPaths: <String>['${root.path}/out/${imported.title}'],
          ),
        ),
      );
    });

    tearDownAll(() async {
      await FushiDicts.shutdown();
      root.deleteSync(recursive: true);
    });

    test('后台批量：词典形 + UTF-16 区间，日英同一条路径', () async {
      final Uint8List? bytes = await FushiDicts.runWithCorpusTerms<Uint8List>(
        (FushiCorpusTermsFn terms) =>
            terms(<String>['猫が食べた', 'We went home', '']),
      );
      expect(FushiDicts.snapshot.termDictionaryPaths, hasLength(1));
      expect(bytes, isNotNull);
      final List<List<(int, int, String)>> tokens = decode(bytes!, 3);
      expect(tokens[0], <(int, int, String)>[(0, 1, '猫'), (2, 3, '食べる')]);
      expect(tokens[1], <(int, int, String)>[(3, 4, 'go')]);
      expect(tokens[2], isEmpty);
    });

    test('查词弹窗变形匹配（lemmaTokensFor）：同一条原生路径，took/went → 原形', () async {
      final List<List<LemmaToken>>? tokens = await lemmaTokensFor(<String>[
        'went',
        '食べた',
        '',
      ]);
      expect(tokens, isNotNull);
      expect(tokens!, hasLength(3));
      expect(tokens[0].single.start, 0);
      expect(tokens[0].single.length, 4);
      expect(tokens[0].single.lemmas, <String>['go']);
      expect(tokens[1].single.start, 0);
      expect(tokens[1].single.length, 3);
      expect(tokens[1].single.lemmas.first, '食べる');
      expect(tokens[2], isEmpty);
    });

    test('歧义词形给出全部候选原形：saw → {saw, see}（BUG-6226）', () async {
      final List<List<LemmaToken>>? tokens = await lemmaTokensFor(<String>[
        'I saw it',
      ]);
      expect(tokens, isNotNull);
      final LemmaToken saw = tokens!.single.single;
      expect((saw.start, saw.length), (2, 3));
      expect(saw.lemmas, containsAll(<String>['saw', 'see']));
      expect(saw.lemmas.toSet(), hasLength(saw.lemmas.length));
      // 「我库里的例句」的倒排键（fushidicts_corpus_terms）契约不变：一个词元一个原形。
      final Uint8List? bytes = await FushiDicts.runWithCorpusTerms<Uint8List>(
        (FushiCorpusTermsFn terms) => terms(<String>['I saw it']),
      );
      final List<(int, int, String)> single = decode(bytes!, 1).single;
      expect(single, hasLength(1));
      expect(single.single.$1, 2);
      expect(<String>['saw', 'see'], contains(single.single.$3));
    });

    test('引擎里没装任何集合：不跑作业，返回 null', () async {
      await FushiDicts.withMappingsReleased(() async {
        bool ran = false;
        final int? out = await FushiDicts.runWithCorpusTerms<int>((
          FushiCorpusTermsFn terms,
        ) {
          ran = true;
          return 1;
        });
        expect(out, isNull);
        expect(ran, isFalse);
      });
    });
  });
}
