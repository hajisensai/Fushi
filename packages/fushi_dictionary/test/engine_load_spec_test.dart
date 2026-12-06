import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';

/// 架构重构 J3：引擎装载集合是派生值 [EngineLoadSpec]；[FushiDicts.schedule] 只在它
/// 与引擎当前那份不等时排期。排期只登记、不装载（路径都是假的）。
void main() {
  EngineLoadSpec spec({
    List<String> term = const <String>['/d/A', '/d/B'],
    Map<String, String> languages = const <String, String>{'/d/A': 'ja'},
    Map<String, String> stamps = const <String, String>{
      '/d/A': 'blobs.bin:1:10',
      '/d/B': 'blobs.bin:2:20',
    },
  }) => EngineLoadSpec(
    termPaths: term,
    freqPaths: const <String>['/d/F'],
    termLanguages: languages,
    contentStamps: stamps,
  );

  group('EngineLoadSpec 相等', () {
    test('同内容相等、哈希相同（map 不看迭代顺序）', () {
      final EngineLoadSpec a = spec();
      final EngineLoadSpec b = spec(
        term: <String>['/d/A', '/d/B'],
        stamps: <String, String>{
          '/d/B': 'blobs.bin:2:20',
          '/d/A': 'blobs.bin:1:10',
        },
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a.dictionaryCount, 3);
    });

    test('桶内顺序、语言、内容版本任一不同就不等', () {
      final EngineLoadSpec a = spec();
      expect(a == spec(term: const <String>['/d/B', '/d/A']), isFalse);
      expect(
        a == spec(languages: const <String, String>{'/d/A': 'zh'}),
        isFalse,
      );
      // 同名词典重导入：路径不变、记录文件是新写的（BUG-171）。
      expect(
        a ==
            spec(
              stamps: const <String, String>{
                '/d/A': 'blobs.bin:9:10',
                '/d/B': 'blobs.bin:2:20',
              },
            ),
        isFalse,
      );
      expect(a == const EngineLoadSpec(), isFalse);
    });
  });

  group('FushiDicts.schedule', () {
    tearDown(FushiDicts.shutdown);

    test('与引擎当前那份（待装的 / 已装的）相等就不登记；不等才登记', () async {
      expect(await FushiDicts.schedule(spec()), isTrue);
      // 只登记、不装载：宿主看到的快照仍是「没装」（路径是假的，装了会抛）。
      expect(FushiDicts.snapshot.isLoaded, isFalse);
      // 「噪声」写入（纯显示写入、值没变的元数据）派生出同一份 spec：不动待办。
      expect(await FushiDicts.schedule(spec()), isFalse);
      expect(
        await FushiDicts.schedule(spec(term: const <String>['/d/B', '/d/A'])),
        isTrue,
      );
      // 内容版本不同（同名词典重导入）：照样登记。
      expect(
        await FushiDicts.schedule(
          spec(
            term: const <String>['/d/B', '/d/A'],
            stamps: const <String, String>{'/d/A': 'blobs.bin:9:9'},
          ),
        ),
        isTrue,
      );
    });
  });
}
