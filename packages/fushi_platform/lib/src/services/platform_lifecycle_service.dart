abstract class PlatformLifecycleService {
  Future<void> restartApp();
  Future<void> exitApp();
  Future<void> moveTaskToBack();
  bool get supportsRestart;

  /// 结束本 app 里除当前进程以外、开着同一个库的进程（Android 的 `:popup` /
  /// `:second_screen`），**返回前它们已经退出**、持着的文件锁已被内核放掉。换库前由
  /// fushi_core 的 `runDatabaseSwap` 调用（主进程登记，见 `registerDatabaseHolderEviction`）。
  /// 只有一个进程的平台什么都不做。
  Future<void> stopDatabaseHolderProcesses();
}
