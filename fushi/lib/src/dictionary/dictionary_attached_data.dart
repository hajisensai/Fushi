/// 词典的附属数据：DictionaryMeta 行与词典资源目录以外、按词典名存在本机的东西。
///
/// 现在只有词典自带脚本的 localStorage（[DictScriptStorage]）。以后再有按词典名落盘的东西，
/// 加在这里，不加在某一个删除入口里。
///
/// 删一本词典时清它的附属数据是「删词典」这件事本身的一部分，所以只有这一个实现，两条删除
/// 路径调的都是它：
///
///  - 本机删除（设置页、控制通道、存储用量页）走 `DictionaryMaintenanceService`；
///  - 本机当互联 host、对端删除走引擎的 `LocalDictionaryLibraryHost.deleteDictionary`，经
///    `LibraryHostDependencies.dictionaryDeletedCleanup` 接到 [DictionaryAttachedData.forget]
///    （`sync_host_assembly.dart`）。
///
/// 覆盖导入 / 更新词典不是删除，不调这里：用户在设置页选的东西跟着词典名留着。
library;

import 'package:fushi/src/dictionary/dict_script_storage.dart';

/// 词典附属数据的清理口。[instance] 是 app 进程用的那一个；测试自己给存储。
final class DictionaryAttachedData {
  const DictionaryAttachedData({required DictScriptStorage scriptStorage})
    : _scriptStorage = scriptStorage;

  static final DictionaryAttachedData instance = DictionaryAttachedData(
    scriptStorage: DictScriptStorage.instance,
  );

  final DictScriptStorage _scriptStorage;

  /// 词典 [dictionaryName] 已被删除：清掉它的全部附属数据。
  Future<void> forget(String dictionaryName) =>
      _scriptStorage.delete(dictionaryName);

  /// 全部词典已被清空：清掉所有词典的附属数据（含早先没清干净的残留）。
  Future<void> forgetAll() => _scriptStorage.deleteAll();
}
