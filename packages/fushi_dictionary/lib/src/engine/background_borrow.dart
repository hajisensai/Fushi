import 'dart:async';

/// 映射着词典文件的后台工作的账本（HBK-AUDIT-009）。只在词典引擎 isolate 里用。
///
/// 原生侧（`native/fushidicts/fushidicts_ffi.cpp`）的句柄带引用计数：
/// `fushidicts_retain` 借一个引用、`fushidicts_release` 还一个，`fushidicts_destroy`
/// 只是退役——最后一个引用归还时才真正销毁、解除文件映射。引擎 isolate 把句柄借给
/// 后台作业 isolate（语料入库）时登记在这里，维护扫描（redirect 标记 / 格式升级）
/// 同样登记。
///
/// 不变式：**「释放映射」要等在飞的全部归还**。Windows 上句柄销毁才解除
/// `MapViewOfFile`，删词典目录（BUG-1756）必须等最后一个借用还掉之后；
/// [BackgroundBorrowLedger.settled] 给出这个时刻。
class BackgroundBorrowLedger {
  final Set<Future<void>> _inFlight = <Future<void>>{};

  /// 当前未归还的借用数。
  int get inFlight => _inFlight.length;

  /// 登记一段不借查询句柄、但同样映射着词典文件的后台工作（如 redirect 标记迁移的
  /// 整本扫描）：[settled] 一并等它结束，「释放映射后再删 / 覆盖文件」照样成立。
  Future<T> track<T>(Future<T> work) {
    final Future<void> done = work.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _inFlight.add(done);
    done.whenComplete(() => _inFlight.remove(done));
    return work;
  }

  /// 此刻已登记的借用全部归还后完成（之后新登记的不等）。没有在飞借用时立即完成。
  Future<void> settled() async {
    if (_inFlight.isEmpty) return;
    await Future.wait<void>(_inFlight.toList());
  }
}
