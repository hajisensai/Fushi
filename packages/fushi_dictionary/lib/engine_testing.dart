/// 词典引擎的**同步句柄封装**，只给测试用。
///
/// 生产代码里原生句柄由引擎 isolate 独占（`FushiDicts` 的命令），宿主 isolate 上
/// 不许出现同步的词典 FFI；`fushi/test/lookup/local_lookup_single_entry_guard_test.dart`
/// 守着：任何包的 `lib/` 都不得 import 本文件。
library;

import 'src/engine/engine_load_spec.dart';
import 'src/engine/fushidicts.dart';

export 'src/engine/fushidicts.dart' show FushiDictsEngine;

/// 测试进程里直接握着的一个引擎：验原生引擎本身的行为（查词、变形、排除集、格式
/// 升级后的结果……）时用，不经引擎 isolate。验「宿主 → 引擎 isolate」那条链（排期、
/// 装载时机、释放映射、命令往返）的测试用 `FushiDicts` 的命令，不用它。
abstract final class EngineUnderTest {
  static FushiDictsEngine? _engine;

  /// 当前装着的引擎；没装过就抛。
  static FushiDictsEngine get instance =>
      _engine ?? (throw StateError('EngineUnderTest.load 还没调过'));

  /// 销毁上一个（若有），按这几桶路径装一个新的。变形表用
  /// `FushiDicts.preloadTransformsFrom` 预载的那一份，联合过滤器缓存目录用
  /// `FushiDicts.unionFilterCacheDirectory`——与引擎 isolate 装载时同一套输入。
  static FushiDictsEngine load({
    List<String> termPaths = const <String>[],
    List<String> freqPaths = const <String>[],
    List<String> pitchPaths = const <String>[],
    List<String> kanjiPaths = const <String>[],
    Map<String, String> termLanguages = const <String, String>{},
  }) {
    dispose();
    return _engine = FushiDictsEngine.load(
      EngineLoadSpec(
        termPaths: termPaths,
        freqPaths: freqPaths,
        pitchPaths: pitchPaths,
        kanjiPaths: kanjiPaths,
        termLanguages: termLanguages,
      ),
      // 本文件只给测试 import（守卫见文件头）。
      // ignore: invalid_use_of_visible_for_testing_member
      transforms: FushiDicts.debugTransformJsons,
      unionFilterCacheDirectory: FushiDicts.unionFilterCacheDirectory,
    );
  }

  /// 销毁句柄（解除词典文件映射；Windows 上删测试目录之前必须先调）。
  static void dispose() {
    _engine?.dispose();
    _engine = null;
  }
}
