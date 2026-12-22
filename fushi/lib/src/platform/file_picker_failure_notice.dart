import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 系统文件 / 文件夹对话框出错时告诉用户（BUG-6284）。
///
/// 选择器出错以前只有两种结局：file_picker 抛出的异常落进调用方 `unawaited(...)` 起的
/// Future，只进错误日志；安卓 SAF 通道出错则直接当「取消」返回 null，连日志都没有。两种
/// 在界面上都是「点了没反应」（BUG-6283 就是这样被用户撞上的）。七十多个调用点逐个补
/// 提示既补不全、也拦不住新增的，所以收在选择器这一层一次：
///
/// - [reportFilePickerFailure] 是唯一的上报口：记错误日志、弹一条错误提示。安卓 SAF 通道
///   （`real_path_directory_picker.dart`）出错也走它。
/// - [FilePickerFailureNotice] 装在 [FilePicker.platform] 最外层：每次选择出错就上报一次，
///   然后按「没选到」返回 null。调用方对 null 早已有处理（与取消同一条路），不会再各自
///   弹第二条；已报过的失败也不再以异常的形式冒出去、在 Zone 里再记一遍。
///
/// 这是**平台实现的装饰层**，不是选择器调用点：每个方法都只把调用原样转给 [inner]，不改
/// 任何参数（见 `test/tools/file_picker_discipline_guard_test.dart` 的装饰层豁免），所有
/// 平台都装，不做平台分流。与设计系统无关：提示由 [FushiToast] 按当前设计系统画。
class FilePickerFailureNotice extends FilePicker {
  /// 包住平台注册的实现 [inner]（可能已被别的装饰层包过）。[onFailure] 默认是
  /// [reportFilePickerFailure]；测试注入假实现。
  FilePickerFailureNotice(this.inner, {FilePickerFailureReporter? onFailure})
    : _onFailure = onFailure ?? reportFilePickerFailure;

  /// 被包住的实现。
  final FilePicker inner;

  final FilePickerFailureReporter _onFailure;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    try {
      return await inner.pickFiles(
        dialogTitle: dialogTitle,
        initialDirectory: initialDirectory,
        type: type,
        allowedExtensions: allowedExtensions,
        onFileLoading: onFileLoading,
        allowCompression: allowCompression,
        compressionQuality: compressionQuality,
        allowMultiple: allowMultiple,
        withData: withData,
        withReadStream: withReadStream,
        lockParentWindow: lockParentWindow,
        readSequential: readSequential,
      );
    } catch (error, stack) {
      _onFailure('FilePicker.pickFiles', error, stack);
      return null;
    }
  }

  @override
  Future<bool?> clearTemporaryFiles() => inner.clearTemporaryFiles();

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
  }) async {
    try {
      return await inner.getDirectoryPath(
        dialogTitle: dialogTitle,
        lockParentWindow: lockParentWindow,
        initialDirectory: initialDirectory,
      );
    } catch (error, stack) {
      _onFailure('FilePicker.getDirectoryPath', error, stack);
      return null;
    }
  }

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    try {
      return await inner.saveFile(
        dialogTitle: dialogTitle,
        fileName: fileName,
        initialDirectory: initialDirectory,
        type: type,
        allowedExtensions: allowedExtensions,
        bytes: bytes,
        lockParentWindow: lockParentWindow,
      );
    } catch (error, stack) {
      _onFailure('FilePicker.saveFile', error, stack);
      return null;
    }
  }
}

/// 选择器失败的上报口：[source] 是哪个选择器（进错误日志），[error] / [stack] 是原始异常。
typedef FilePickerFailureReporter =
    void Function(String source, Object error, StackTrace stack);

/// 「已经有一个选择器开着」的原生错误码：安卓 SAF 通道（`MainActivity.java`）答 `BUSY`，
/// file_picker 的安卓端答 `already_active`。
///
/// 不含 file_picker iOS 端的 `multiple_request`：它会把先开的那次选择一并作废（选完也没有
/// 结果），用户确实需要知道，照常上报。
const Set<String> _pickerAlreadyOpenCodes = <String>{'BUSY', 'already_active'};

/// 记错误日志并弹一条错误提示：「文件选择窗口出错，详情见错误日志」。
///
/// 快速连点「选择」时，后一次请求会因为前一个选择器还开着被原生拒绝
/// （[_pickerAlreadyOpenCodes]）——选择器正常开着，什么都没坏，不上报。判断放在这个唯一上报口，
/// file_picker 与 SAF 通道一起管住。
void reportFilePickerFailure(String source, Object error, StackTrace stack) {
  if (error is PlatformException &&
      _pickerAlreadyOpenCodes.contains(error.code)) {
    return;
  }
  ErrorLogService.instance.log(source, error, stack);
  FushiToast.show(
    msg: t.file_picker_dialog_failed,
    severity: ToastSeverity.error,
  );
}

/// 把 [FilePicker.platform] 换成 [FilePickerFailureNotice]，所有平台都装；要在其它装饰层之后
/// 调用，好包在最外层、连它们抛出的也接住。幂等：已装过就不再套一层。
void installFilePickerFailureNotice() {
  final FilePicker current = FilePicker.platform;
  if (current is FilePickerFailureNotice) return;
  FilePicker.platform = FilePickerFailureNotice(current);
}
