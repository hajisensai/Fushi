import 'package:flutter/foundation.dart';

/// 进行中、退出会把它打断的长任务种类。
///
/// 只收「用户发起、写到一半被打断就要重来或留半成品」的任务；会自己接着跑的后台工作
/// （同步、下载、自动备份、来源重扫）不登记——为它们拦退出只会让用户天天被问。
enum UninterruptibleTaskKind {
  /// 复习：牌组包 / 时间线文件 / 制卡历史导入。
  deckImport(isImport: true),

  /// 词典导入（含更新时的重导：旧的已删、新的还没发布完的那一段）。
  dictionaryImport(isImport: true),

  /// 书 / 漫画 / 视频 / 有声书导入，其他阅读器的备份导入。
  libraryImport(isImport: true),

  /// 备份导入、还原点替换 / 补回、旧包迁移导入（关库换库的那一段）。
  backupRestore(isImport: false),

  /// 数据存储位置迁移。
  dataRootMigration(isImport: false),

  /// 复习库换代升级。
  srsUpgrade(isImport: false);

  const UninterruptibleTaskKind({required this.isImport});

  /// 用户管它叫「导入」：退出确认框据此说「继续导入」还是「继续等待」。
  final bool isImport;
}

/// 一项登记着的任务。按对象身份区分，同种类可以同时有好几项。
final class UninterruptibleTask {
  UninterruptibleTask._(this.kind, this.name);

  final UninterruptibleTaskKind kind;

  /// 给用户认的名字（牌组文件名）；null = 只说种类。
  final String? name;
}

/// 「进行中的不可中断任务」唯一登记点。退出确认（`user_exit_gate.dart`）只看这里：新加
/// 一种这样的长任务，在它的执行体外包一层 [run]（起止不在一个函数里的用 [begin] /
/// [end]），不去动退出链。
///
/// 与 `ExitFlushRegistry` 的分工：那边是「已经决定退出，临走前写什么」，这里是「要不要
/// 退出」。
class UninterruptibleTaskRegistry extends ChangeNotifier {
  UninterruptibleTaskRegistry();

  /// 进程级单例。
  static final UninterruptibleTaskRegistry instance =
      UninterruptibleTaskRegistry();

  final List<UninterruptibleTask> _active = <UninterruptibleTask>[];

  /// 登记着的任务，按开始顺序。
  List<UninterruptibleTask> get active =>
      List<UninterruptibleTask>.unmodifiable(_active);

  bool get hasActive => _active.isNotEmpty;

  UninterruptibleTask begin(UninterruptibleTaskKind kind, {String? name}) {
    final UninterruptibleTask task = UninterruptibleTask._(kind, name);
    _active.add(task);
    notifyListeners();
    return task;
  }

  /// 撤销登记；可重复调。
  void end(UninterruptibleTask task) {
    if (_active.remove(task)) notifyListeners();
  }

  /// 登记着跑完 [body]（成功、抛错都会撤销）。
  Future<T> run<T>(
    UninterruptibleTaskKind kind,
    Future<T> Function() body, {
    String? name,
  }) async {
    final UninterruptibleTask task = begin(kind, name: name);
    try {
      return await body();
    } finally {
      end(task);
    }
  }
}

/// 起止不在一个函数里的任务的登记位：反复 [begin] 只登记一项，[end] 可重复调。
class UninterruptibleTaskHold {
  UninterruptibleTaskHold(this.kind);

  final UninterruptibleTaskKind kind;
  UninterruptibleTask? _task;

  void begin() => _task ??= UninterruptibleTaskRegistry.instance.begin(kind);

  void end() {
    final UninterruptibleTask? task = _task;
    _task = null;
    if (task != null) UninterruptibleTaskRegistry.instance.end(task);
  }
}
