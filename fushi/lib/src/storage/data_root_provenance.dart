import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// 本机用过哪些自定义数据根（记各自的 support 目录）。存在平台目录的偏好文件里，不在数据根
/// 里：数据根自己说「我是你的」不算数。
///
/// 平台固定项（签名私钥、记住的密码……）只有旧版误搬过去的才该移回平台目录（BUG-6372）。
/// 而迁移的目标可以是一个本来就放着这些名字的目录——别人的数据根、别处拷来的备份；把里面的
/// 私钥、密码当成自己的收进来，等于让那个目录的主人替用户做主。所以分两类：
///
/// - **用过的**：升级到这一版时正在用的数据根。它是旧版迁移过去的，旧版拒绝任何已有数据的
///   目标，里面的固定项只能是本机搬去的；
/// - **来历不明的**：这一版起新选的目录。这一版不再把固定项搬进数据根，那里若有就不是本机
///   放的：只在迁移完成页列出，永远不导入，成为当前数据根之后也一样。
///
/// 更早用过、但已经迁走的没有记录可查，按来历不明处理。
class DataRootProvenance {
  const DataRootProvenance(this._prefs);

  static Future<DataRootProvenance> load() async =>
      DataRootProvenance(await SharedPreferences.getInstance());

  static const String usedPrefKey = 'data_root_used_support_roots';
  static const String unverifiedPrefKey = 'data_root_unverified_support_roots';

  final SharedPreferences _prefs;

  List<String> _paths(String key) => _prefs.getStringList(key) ?? <String>[];

  /// 两类合在一起；加密存储的旧文件可能留在其中任何一个里。
  List<String> get knownSupportRoots => <String>[
    ..._paths(usedPrefKey),
    ..._paths(unverifiedPrefKey),
  ];

  bool isUsed(String supportRoot) =>
      _paths(usedPrefKey).any((String e) => p.equals(e, supportRoot));

  bool isUnverified(String supportRoot) =>
      _paths(unverifiedPrefKey).any((String e) => p.equals(e, supportRoot));

  /// 启动时正在用它，而它不是来历不明的。
  Future<void> recordUsed(String supportRoot) =>
      _addIfUnknown(usedPrefKey, supportRoot);

  /// 就要把它提交成新的数据根；没用过就记成来历不明。必须先于写 `data_root`：反过来的话，
  /// 中间被杀，下次启动会把它当成旧版迁过去的。写不进去就抛，由迁移整次回滚。
  Future<void> adopt(String supportRoot) =>
      _addIfUnknown(unverifiedPrefKey, supportRoot);

  Future<void> _addIfUnknown(String key, String supportRoot) async {
    if (isUsed(supportRoot) || isUnverified(supportRoot)) return;
    if (!await _prefs.setStringList(key, <String>[
      ..._paths(key),
      supportRoot,
    ])) {
      throw Exception('cannot record data root $supportRoot');
    }
  }
}
