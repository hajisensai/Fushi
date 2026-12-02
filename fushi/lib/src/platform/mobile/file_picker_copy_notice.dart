import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 安卓 / iOS 上文件选择器复制选中文件期间给出「正在准备所选文件…」（BUG-5815）。
///
/// file_picker 的移动端实现（[FilePickerIO]）选完文件后要先把它**复制进 app 缓存**
/// 才返回路径：一个 2.6 GB 的牌组包在模拟器上要 25 秒，期间选择器已关、页面原样不动，
/// 看起来就是「点了没反应」，用户会再点一次或以为坏了。插件其实一直在报这段复制的
/// 起止（`onFileLoading`：picking → done），只是二十几个调用点没有一个接。
///
/// 所以修在 [FilePicker.platform] 这一层装一次（同 Windows 的 `WindowsOwnedFilePicker`）：
/// 每次 `pickFiles` 都挂上 `onFileLoading`，复制开始时弹 [FushiToast.showOngoing]，复制完 /
/// 选择结束（含取消与出错）时收起；调用方自己传的 `onFileLoading` 照常收到每个状态。现有和
/// 以后新增的调用点都不用改。
///
/// 这是**平台实现的装饰层**，不是选择器调用点：每个方法都只把调用原样转给 [inner]，唯一改动
/// 的参数是 `onFileLoading`（见 `test/tools/file_picker_discipline_guard_test.dart` 的装饰层
/// 豁免）。装不装只看注册的实现是不是 [FilePickerIO]（复制进缓存、会报复制进度的那一个），
/// 不做平台分流。
class FilePickerCopyNotice extends FilePicker {
  /// 包住平台注册的实现 [inner]。[showNotice] 弹出进行中的提示并返回收起函数，默认是
  /// [FushiToast.showOngoing]；测试注入假实现。
  FilePickerCopyNotice(this.inner, {void Function() Function()? showNotice})
    : _showNotice = showNotice ?? _showToast;

  /// 被包住的平台实现（生产上是 file_picker 的 [FilePickerIO]）。
  final FilePicker inner;

  final void Function() Function() _showNotice;

  static void Function() _showToast() =>
      FushiToast.showOngoing(msg: t.file_picker_copy_in_progress).close;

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
    void Function()? close;
    void onStatus(FilePickerStatus status) {
      onFileLoading?.call(status);
      switch (status) {
        case FilePickerStatus.picking:
          close ??= _showNotice();
        case FilePickerStatus.done:
          close?.call();
          close = null;
      }
    }

    try {
      return await inner.pickFiles(
        dialogTitle: dialogTitle,
        initialDirectory: initialDirectory,
        type: type,
        allowedExtensions: allowedExtensions,
        onFileLoading: onStatus,
        allowCompression: allowCompression,
        compressionQuality: compressionQuality,
        allowMultiple: allowMultiple,
        withData: withData,
        withReadStream: withReadStream,
        lockParentWindow: lockParentWindow,
        readSequential: readSequential,
      );
    } finally {
      // 没收到 done（插件报错、调用被打断）也不能让提示一直挂着。
      close?.call();
    }
  }

  @override
  Future<bool?> clearTemporaryFiles() => inner.clearTemporaryFiles();

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
  }) => inner.getDirectoryPath(
    dialogTitle: dialogTitle,
    lockParentWindow: lockParentWindow,
    initialDirectory: initialDirectory,
  );

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) => inner.saveFile(
    dialogTitle: dialogTitle,
    fileName: fileName,
    initialDirectory: initialDirectory,
    type: type,
    allowedExtensions: allowedExtensions,
    bytes: bytes,
    lockParentWindow: lockParentWindow,
  );
}

/// 注册的实现是 [FilePickerIO]（安卓 / iOS：复制进缓存、报复制进度）时把 [FilePicker.platform]
/// 换成 [FilePickerCopyNotice]；其它实现不动。幂等：已装过就不再套一层。
void installFilePickerCopyNotice() {
  final FilePicker current = FilePicker.platform;
  if (current is! FilePickerIO) return;
  FilePicker.platform = FilePickerCopyNotice(current);
}
