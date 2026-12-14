import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart' show PrefCodec;

/// 已迁移只读态（改名迁移计划 P1-4）的偏好键。持久化名，冻结不改。
///
/// 全部批次导出完成后置位，**每次启动都生效**，直到老版真被卸掉（用户可能在
/// 系统卸载框点「取消」，两版并存是常态而非瞬态）。置位后：
/// - 不自启互联/Yomitan 服务（与 Fushi 端口固定必冲突）；
/// - 不跑自动同步 / 词典自动更新 / 下载入库等后台写手；
/// - PROCESS_TEXT 系统取词入口已注销（`MigrationChannelHandler`）；
/// - 「重新导出」通道保留（Fushi 校验缺批时回头重传）。
///
/// 键只在本文件可见：存储只读的判据（`AppModel.storageReadonly`）与迁移页各走
/// [MigrationReadonlyPref] 的读写口，别处（尤其控制通道的处理器）拿不到这个键去绕过
/// 判据直读偏好。
const String _kMigrationReadonlyPrefKey = 'migration_readonly_v1';

/// 已迁移只读态偏好的唯一读写口。
///
/// 读它的只有两处：存储只读判据的来源（`AppModel` 初始化与 `storageReadonly`）和迁移
/// 页自己的进度显示。控制通道的处理器要知道「此刻能不能写」一律声明只读门
/// （`OpGates.writes`），`fushi_ops_gate_reads` 把本类的每个成员都算作只读状态的读取。
abstract final class MigrationReadonlyPref {
  /// 偏好里置没置位（不含包名门；包名门在判据里）。
  static bool read(PreferencesRepository prefs) =>
      prefs.getPref(_kMigrationReadonlyPrefKey) == true;

  /// 全部批次导出完成后置位（迁移页）。
  static Future<void> set(PreferencesRepository prefs) =>
      prefs.setPref(_kMigrationReadonlyPrefKey, true);

  /// 导入完成时直写落地库的那一条（清掉随迁移带来的老包只读标志），值已编码。
  static Map<String, String> clearedForDirectWrite() => <String, String>{
    _kMigrationReadonlyPrefKey: PrefCodec.encode(false),
  };
}
