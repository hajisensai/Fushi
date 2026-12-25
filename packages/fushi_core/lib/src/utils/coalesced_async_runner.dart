import 'dart:async';

/// 把重复触发的异步动作收成「最多一轮在跑 + 至多一轮待补」，且**不丢触发**。
///
/// 唤醒 / 刷新 / 合并预览这类入口共用的唯一实现。手写的
/// `if (_running) return; _running = true; _drain().whenComplete(...)` 会丢掉运行
/// 期间到来的触发：动作可能已经读过状态（查库落空、取完快照），那次触发带来的变化
/// 要等下一次触发才有人看（BUG-6824）。这里的语义：
///
/// - 空闲时触发 → 立即跑一轮；
/// - 在跑时触发（无论多少次）→ 本轮结束后再补一轮，补跑重新读最新状态；
/// - 同一时刻只有一轮，补跑只由新的触发引起，没有触发就停，不空转；
/// - 某一轮抛错不影响已登记的补跑；整串跑完后，等待方收到第一个错误，之后照常可触发；
/// - 判定「没有待补的」与转为空闲之间没有异步间隙，触发不会落在缝里。
///
/// 停止由动作自己判断：宿主停下后，动作开头见到停止标志直接返回，待补的那一轮就是
/// 空跑。动作内部不能 `await` 自己的 [trigger]（会等自己结束）。
///
/// 每轮要传不同参数、或要作废在途那一轮的读取，用 app 侧的 `CoalescedRereader`。
class CoalescedAsyncRunner<T> {
  CoalescedAsyncRunner(this._action);

  final Future<T> Function() _action;

  /// 当前这一串（含补跑）的完成信号；null = 空闲。
  Completer<T>? _current;
  bool _again = false;
  bool _followUp = false;

  /// 正在执行的是补跑（由上一轮在跑时来的触发引起），不是新的一串的第一轮。给「每轮有
  /// 一份额度」的动作用：补跑只看期间的新变化，不接着花下一份。
  bool get isFollowUp => _followUp;

  /// 是否有一轮正在执行（含即将补跑的那一轮）。
  bool get isRunning => _current != null;

  /// 当前这一串（含补跑）的完成；空闲时为 null。
  Future<T>? get running => _current?.future;

  /// 触发一轮。返回的 Future 在**包含这次触发的那一轮**跑完、整串转为空闲后完成，
  /// 值是最后一轮的结果。
  Future<T> trigger() {
    final Completer<T>? current = _current;
    if (current != null) {
      _again = true;
      return current.future;
    }
    final Completer<T> chain = Completer<T>();
    _current = chain;
    unawaited(_drive(chain));
    return chain.future;
  }

  Future<void> _drive(Completer<T> chain) async {
    late T last;
    Object? firstError;
    StackTrace? firstStack;
    do {
      _followUp = _again;
      _again = false;
      try {
        last = await _action();
      } on Object catch (error, stack) {
        if (firstError == null) {
          firstError = error;
          firstStack = stack;
        }
      }
    } while (_again);
    // 先转空闲再放行：等待方恢复后发起的触发必须开新的一串。
    _current = null;
    _followUp = false;
    final Object? error = firstError;
    if (error != null) {
      chain.completeError(error, firstStack);
    } else {
      chain.complete(last);
    }
  }
}
