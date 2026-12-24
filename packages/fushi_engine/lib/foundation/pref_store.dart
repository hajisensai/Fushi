/// 引擎读写偏好的窄接口。
///
/// app 的 `PreferencesRepository`（2900 行、依赖 material）只有 `getPref` /
/// `setPref` 两个方法被引擎用到（刮削配置、追番令牌与同步游标）。让它
/// `implements PrefStore`，引擎只认这个接口；无头服务端用自己的 `preferences`
/// 表实现。
///
/// 读具体类型一律走 [TypedPrefRead]（`prefOf` / `prefOrNull`）：偏好表的值来自编码层
/// （`PrefCodec`），也可能来自外部（设置同步导入、备份恢复、旧版本写的同名键），形状不保证
/// 是调用方要的类型。[PrefStore.getPref] 是给类型化读用的原始读，返回 `Object?`，调用方
/// 不在它上面 `as`（形状不符就是穿过错误边界的 `TypeError`，BUG-5657）。
library;

import 'package:fushi_core/fushi_core.dart' show PrefCodec, rawPrefAccess;

abstract interface class PrefStore {
  /// 原始读：编码层解码后的值，没存 = [defaultValue]（无标签旧值按 [defaultValue] 的类型
  /// 解析）。不做类型担保，读具体类型走 [TypedPrefRead]。键由调用方给，任何状态都能读到
  /// （[rawPrefAccess]）。
  @rawPrefAccess
  Object? getPref(String key, {Object? defaultValue});

  Future<void> setPref(String key, Object? value);
}

/// 背后是主库的偏好。主库以 `synchronous=NORMAL` 打开，[setPref] 返回不等于已落盘：先在
/// 偏好里放手、随后删掉它引用的文件时，删之前要 [flushCommitsToDisk]，否则断电后偏好退回到
/// 仍引用那个文件的状态，文件却已经没了。只实现 [PrefStore] 的（内存里的）没有落盘一说。
abstract interface class DurablePrefStore implements PrefStore {
  /// 见 `FushiDatabase.flushCommitsToDisk`。
  Future<void> flushCommitsToDisk();
}

/// 偏好的类型化读：存值的形状与读法不符时给默认值，永远不因存值失败（同
/// `PrefCodec.decode` 的契约）。
extension TypedPrefRead on PrefStore {
  /// [key] 的值按 [T] 读；没存 / 存的是显式 null / 形状不符 = [defaultValue]。
  @rawPrefAccess
  T prefOf<T extends Object>(String key, T defaultValue) => PrefCodec.typed<T>(
    getPref(key, defaultValue: defaultValue),
    defaultValue,
  );

  /// [key] 的值按 [T] 读，可空：没存 = [defaultValue]，存的是显式 null = null，形状不符 =
  /// [defaultValue]。
  @rawPrefAccess
  T? prefOrNull<T extends Object>(String key, {T? defaultValue}) =>
      PrefCodec.typedOrNull<T>(
        getPref(key, defaultValue: defaultValue),
        defaultValue: defaultValue,
      );
}
