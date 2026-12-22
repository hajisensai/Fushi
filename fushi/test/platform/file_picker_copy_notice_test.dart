// BUG-5967：安卓 / iOS 的 file_picker 选完文件要先把它复制进 app 缓存才返回（2.6 GB 的包
// 要几十秒），期间页面毫无反应。修法是在 FilePicker.platform 层接上插件本来就在报的复制
// 进度（onFileLoading：picking → done），复制期间弹「正在准备所选文件…」。这里钉住：复制
// 开始弹、结束收；取消（没有复制）不弹；插件出错没报 done 也收；调用方自己的回调照常收到；
// 其余参数原样透传；只包 FilePickerIO、重复装不会套两层；main() 装了它。
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/platform/mobile/file_picker_copy_notice.dart';

/// 假的平台实现：按 [statuses] 依次报复制进度，再返回 [result] 或抛 [error]。
class _ScriptedFilePicker extends FilePicker {
  _ScriptedFilePicker({
    this.statuses = const <FilePickerStatus>[],
    this.error,
    this.onStatusSent,
  });

  final List<FilePickerStatus> statuses;
  final Error? error;

  /// 每报一个状态后回调（让用例在「复制中」那一刻检查提示状态）。
  final void Function(FilePickerStatus status)? onStatusSent;

  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];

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
    calls.add(<String, Object?>{
      'dialogTitle': dialogTitle,
      'initialDirectory': initialDirectory,
      'type': type,
      'allowedExtensions': allowedExtensions,
      'allowCompression': allowCompression,
      'compressionQuality': compressionQuality,
      'allowMultiple': allowMultiple,
      'withData': withData,
      'withReadStream': withReadStream,
      'lockParentWindow': lockParentWindow,
      'readSequential': readSequential,
      'hasOnFileLoading': onFileLoading != null,
    });
    for (final FilePickerStatus status in statuses) {
      onFileLoading?.call(status);
      onStatusSent?.call(status);
    }
    final Error? error = this.error;
    if (error != null) throw error;
    return FilePickerResult(<PlatformFile>[
      PlatformFile(name: 'deck.apkg', size: 1, path: '/cache/deck.apkg'),
    ]);
  }

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
  }) async => '/dir';

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async => '/out';

  @override
  Future<bool?> clearTemporaryFiles() async => true;
}

/// 记录提示的弹出与收起次数。
class _NoticeLog {
  int shown = 0;
  int closed = 0;
  bool get visible => shown > closed;

  void Function() show() {
    shown++;
    return () => closed++;
  }
}

void main() {
  test('复制开始时弹提示、复制完收起，调用方自己的回调照常收到', () async {
    final _NoticeLog log = _NoticeLog();
    final List<bool> visibleWhileCopying = <bool>[];
    late final _ScriptedFilePicker inner;
    inner = _ScriptedFilePicker(
      statuses: const <FilePickerStatus>[
        FilePickerStatus.picking,
        FilePickerStatus.done,
      ],
      onStatusSent: (FilePickerStatus status) {
        if (status == FilePickerStatus.picking) {
          visibleWhileCopying.add(log.visible);
        }
      },
    );
    final FilePickerCopyNotice picker = FilePickerCopyNotice(
      inner,
      showNotice: log.show,
    );
    final List<FilePickerStatus> seen = <FilePickerStatus>[];

    final FilePickerResult? result = await picker.pickFiles(
      onFileLoading: seen.add,
    );

    expect(result!.files.single.path, '/cache/deck.apkg');
    expect(visibleWhileCopying, <bool>[true]);
    expect(log.shown, 1);
    expect(log.closed, 1);
    expect(seen, <FilePickerStatus>[
      FilePickerStatus.picking,
      FilePickerStatus.done,
    ]);
  });

  test('没有复制（用户取消 / 选的已是本地文件）就不弹', () async {
    final _NoticeLog log = _NoticeLog();
    final FilePickerCopyNotice picker = FilePickerCopyNotice(
      _ScriptedFilePicker(),
      showNotice: log.show,
    );

    await picker.pickFiles();

    expect(log.shown, 0);
    expect(log.closed, 0);
  });

  test('插件出错、没报 done 时也收起，错误照常抛给调用方', () async {
    final _NoticeLog log = _NoticeLog();
    final FilePickerCopyNotice picker = FilePickerCopyNotice(
      _ScriptedFilePicker(
        statuses: const <FilePickerStatus>[FilePickerStatus.picking],
        error: StateError('copy failed'),
      ),
      showNotice: log.show,
    );

    await expectLater(picker.pickFiles(), throwsStateError);

    expect(log.shown, 1);
    expect(log.closed, 1);
  });

  test('一次选择里重复报 picking 只弹一次', () async {
    final _NoticeLog log = _NoticeLog();
    final FilePickerCopyNotice picker = FilePickerCopyNotice(
      _ScriptedFilePicker(
        statuses: const <FilePickerStatus>[
          FilePickerStatus.picking,
          FilePickerStatus.picking,
          FilePickerStatus.done,
        ],
      ),
      showNotice: log.show,
    );

    await picker.pickFiles();

    expect(log.shown, 1);
    expect(log.closed, 1);
  });

  test('其余参数原样透传，并总是挂上 onFileLoading', () async {
    final _ScriptedFilePicker inner = _ScriptedFilePicker();
    final FilePickerCopyNotice picker = FilePickerCopyNotice(
      inner,
      showNotice: _NoticeLog().show,
    );

    await picker.pickFiles(
      dialogTitle: 'Pick',
      initialDirectory: '/start',
      type: FileType.custom,
      allowedExtensions: <String>['apkg'],
      allowCompression: false,
      compressionQuality: 70,
      allowMultiple: true,
      withData: true,
      withReadStream: true,
      lockParentWindow: true,
      readSequential: true,
    );
    expect(await picker.getDirectoryPath(), '/dir');
    expect(await picker.saveFile(fileName: 'x'), '/out');
    expect(await picker.clearTemporaryFiles(), isTrue);

    expect(inner.calls.single, <String, Object?>{
      'dialogTitle': 'Pick',
      'initialDirectory': '/start',
      'type': FileType.custom,
      'allowedExtensions': <String>['apkg'],
      'allowCompression': false,
      'compressionQuality': 70,
      'allowMultiple': true,
      'withData': true,
      'withReadStream': true,
      'lockParentWindow': true,
      'readSequential': true,
      'hasOnFileLoading': true,
    });
  });

  test('只包会复制进缓存的 FilePickerIO，且重复装不会套两层', () {
    final _ScriptedFilePicker desktop = _ScriptedFilePicker();
    FilePicker.platform = desktop;
    installFilePickerCopyNotice();
    expect(FilePicker.platform, same(desktop));

    final FilePickerIO mobile = FilePickerIO();
    FilePicker.platform = mobile;
    installFilePickerCopyNotice();
    final FilePicker installed = FilePicker.platform;
    expect(installed, isA<FilePickerCopyNotice>());
    expect((installed as FilePickerCopyNotice).inner, same(mobile));

    installFilePickerCopyNotice();
    expect(FilePicker.platform, same(installed));
  });

  test('生产入口 main() 装了它（源码守卫）', () {
    // main() 无法在 host 测试里跑；漏装 = 大文件复制期间页面又毫无反应。
    expect(
      File('lib/app_main.dart').readAsStringSync(),
      contains('installFilePickerCopyNotice();'),
    );
  });
}
