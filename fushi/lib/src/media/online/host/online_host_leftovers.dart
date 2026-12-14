import 'dart:io';

import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 尽力删掉在线源宿主（Mihon / LNReader）安装、卸载、写盘过程中留下的残留文件
/// （暂存包、旧版备份、`.part` 临时文件、已卸插件的代码文件）。
///
/// 删不掉只留个残骸、记进错误日志，不抛。两类调用点都靠这一点：
/// - 失败路径的清理：抛出去会盖住调用方手上的真正错误（随后的 `rethrow`）。
/// - 落库之后的收尾：事务提交后扩展已经算装上 / 卸掉，收尾抛了会跳过后面必做的
///   步骤（运行时失效、reload、清除插件数据），调用方还会收到一个与库里事实相反的
///   「失败」。
///
/// 残骸各有下一次的清理点（启动时清暂存目录、下一次安装先删 `.previous` 等），
/// 由调用方保证；这里只负责「不抛、看得到」。
Future<void> deleteHostLeftover(File file, {required String context}) async {
  try {
    if (await file.exists()) await file.delete();
  } on FileSystemException catch (error, stack) {
    ErrorLogService.instance.log(
      'deleteHostLeftover($context, ${file.path})',
      error,
      stack,
    );
  }
}
