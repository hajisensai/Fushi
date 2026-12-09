/// 按钮回调里「交给后台跑、失败记日志并提示用户」的小工具，从 `srs_providers.dart` 下沉出来的叶子：只依赖
/// 错误日志、提示出口与文案，让不该连到 AppModel 的 SRS UI 件（如字段 AI 入口）也能用，不经 Riverpod 装配进
/// 大 import 环。`srs_providers.dart` 原样再导出，老调用方不用改。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:fushi_engine/srs/srs_storage.dart'
    show SrsLegacyMainDatabasePending;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// [srsRunLogged] 失败时告诉用户的出口。生产是 [FushiToast.show]；测试经 [debugSrsActionFailureSink] 换成计数器
/// （widget 测试里 FushiToast 没有全局 navigatorKey，进不了树）。
typedef SrsActionFailureSink = void Function(String message);

void _toastSrsActionFailure(String message) =>
    FushiToast.show(msg: message, severity: ToastSeverity.error);

SrsActionFailureSink _srsActionFailureSink = _toastSrsActionFailure;

/// 测试注入点；传 null 复原生产出口。
@visibleForTesting
set debugSrsActionFailureSink(SrsActionFailureSink? sink) =>
    _srsActionFailureSink = sink ?? _toastSrsActionFailure;

/// [srsRunLogged] 失败提示的文案：复习库处在换代状态（旧主库待搬 / 要迁移……）时说状态本身，其余给「没成功」+ 原因
/// 首行（完整堆栈在错误日志里）。
String srsActionFailureMessage(Object error) {
  if (error is SrsLegacyMainDatabasePending) {
    return t.srs_gen4_legacy_main_db_import;
  }
  final String detail = '$error'.split('\n').first.trim();
  final String clipped = detail.length > 200
      ? '${detail.substring(0, 200)}…'
      : detail;
  return clipped.isEmpty
      ? t.srs_action_failed
      : '${t.srs_action_failed}\n$clipped';
}

/// 把一个 Future 交给后台跑，失败时记日志**并提示用户**（按钮回调里用）。
///
/// 只记日志不提示会让按钮「点了没反应」：复习库打不开时导入 / 迁移 / 导出一律静默失败（BUG-5834，反馈
/// 6Hgyqg-wwm）。[body] 自己已经就地报过错、不想再提示的，在里面接住异常别往外抛。
///
/// 用 `then(onError:)` 而不是 `catchError`：[body] 实际返回的可能是 `Future<bool>` 之类（`Future<void>`
/// 收得下任何 Future），`catchError` 的处理函数返回 null 时 Dart 会再抛一个「error handler must return a
/// value of the future's type」的未处理错误。
void srsRunLogged(String where, Future<void> Function() body) {
  unawaited(
    body().then<void>(
      (_) {},
      onError: (Object e, StackTrace stack) {
        ErrorLogService.instance.log(where, e, stack);
        _srsActionFailureSink(srsActionFailureMessage(e));
      },
    ),
  );
}
