// BUG-6364：系统文件 / 文件夹对话框出错时界面毫无反应——file_picker 抛的异常只落进
// 调用方 unawaited 的 Future、进错误日志；安卓 SAF 通道出错直接当取消。修法是在
// FilePicker.platform 最外层装 FilePickerFailureNotice，出错经唯一上报口记日志、提示
// 用户，再按「没选到」返回 null。这里钉住：三个选择方法出错各上报一次、返回 null；
// 正常结果与取消原样返回、不上报；参数原样透传；重复装不套两层、包在其它装饰层外面；
// main() 在其它两层之后装它；安卓 SAF 两处 catch 都经同一上报口。
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/platform/file_picker_failure_notice.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 假的平台实现：返回 [result]（选择方法按各自类型取用），或在 [error] 非空时抛出。
class _ScriptedFilePicker extends FilePicker {
  _ScriptedFilePicker({this.error, this.path});

  final Object? error;

  /// 选中的路径；null = 用户取消。
  final String? path;

  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];

  void _throwScripted() {
    final Object? scripted = error;
    if (scripted == null) return;
    Error.throwWithStackTrace(scripted, StackTrace.current);
  }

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
      'method': 'pickFiles',
      'dialogTitle': dialogTitle,
      'initialDirectory': initialDirectory,
      'type': type,
      'allowedExtensions': allowedExtensions,
      'onFileLoading': onFileLoading,
      'allowMultiple': allowMultiple,
      'lockParentWindow': lockParentWindow,
    });
    _throwScripted();
    final String? picked = path;
    return picked == null
        ? null
        : FilePickerResult(<PlatformFile>[
            PlatformFile(name: 'a.txt', size: 1, path: picked),
          ]);
  }

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
  }) async {
    calls.add(<String, Object?>{
      'method': 'getDirectoryPath',
      'dialogTitle': dialogTitle,
      'lockParentWindow': lockParentWindow,
      'initialDirectory': initialDirectory,
    });
    _throwScripted();
    return path;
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
    calls.add(<String, Object?>{
      'method': 'saveFile',
      'dialogTitle': dialogTitle,
      'fileName': fileName,
      'initialDirectory': initialDirectory,
      'bytes': bytes,
      'lockParentWindow': lockParentWindow,
    });
    _throwScripted();
    return path;
  }

  @override
  Future<bool?> clearTemporaryFiles() async => true;
}

/// 记下每次上报（不弹真提示、不写真日志）。
class _Reports {
  final List<({String source, Object error})> entries =
      <({String source, Object error})>[];

  void call(String source, Object error, StackTrace stack) =>
      entries.add((source: source, error: error));
}

void main() {
  final Exception boom = Exception('0x80070002');

  group('a failing dialog is reported once and reads as "nothing picked"', () {
    test('getDirectoryPath', () async {
      final _Reports reports = _Reports();
      final FilePickerFailureNotice picker = FilePickerFailureNotice(
        _ScriptedFilePicker(error: boom),
        onFailure: reports.call,
      );
      expect(await picker.getDirectoryPath(initialDirectory: r'C:\x'), isNull);
      expect(reports.entries, hasLength(1));
      expect(reports.entries.single.source, 'FilePicker.getDirectoryPath');
      expect(reports.entries.single.error, same(boom));
    });

    test('pickFiles', () async {
      final _Reports reports = _Reports();
      final FilePickerFailureNotice picker = FilePickerFailureNotice(
        _ScriptedFilePicker(error: boom),
        onFailure: reports.call,
      );
      expect(await picker.pickFiles(), isNull);
      expect(reports.entries.map((e) => e.source), <String>[
        'FilePicker.pickFiles',
      ]);
    });

    test('saveFile (also reserved characters in the suggested name)', () async {
      final _Reports reports = _Reports();
      final Object badName = Exception(
        'Reserved characters may not be used in file names.',
      );
      final FilePickerFailureNotice picker = FilePickerFailureNotice(
        _ScriptedFilePicker(error: badName),
        onFailure: reports.call,
      );
      expect(await picker.saveFile(fileName: 'a:b'), isNull);
      expect(reports.entries.single.source, 'FilePicker.saveFile');
      expect(reports.entries.single.error, same(badName));
    });

    test('Errors are reported too, not only Exceptions', () async {
      final _Reports reports = _Reports();
      final FilePickerFailureNotice picker = FilePickerFailureNotice(
        _ScriptedFilePicker(error: StateError('dialog gone')),
        onFailure: reports.call,
      );
      expect(await picker.getDirectoryPath(), isNull);
      expect(reports.entries, hasLength(1));
    });
  });

  group('a second tap while a picker is already open is not a failure', () {
    // 原生只容一个选择器在途，后来的那次请求以这两个错误码收场；先开的选择器还好好的。
    List<String> loggedSources(String source) => <String>[
      for (final ErrorLogEntry e in ErrorLogService.instance.entries)
        if (e.source == source) e.source,
    ];

    for (final String code in <String>['BUSY', 'already_active']) {
      test('$code: nothing reported, reads as "nothing picked"', () async {
        final int before = loggedSources('FilePicker.pickFiles').length;
        final FilePickerFailureNotice picker = FilePickerFailureNotice(
          _ScriptedFilePicker(error: PlatformException(code: code)),
        );
        expect(await picker.pickFiles(), isNull);
        expect(loggedSources('FilePicker.pickFiles'), hasLength(before));
      });
    }

    test('any other platform error is still reported', () async {
      final int before = loggedSources('FilePicker.pickFiles').length;
      final FilePickerFailureNotice picker = FilePickerFailureNotice(
        _ScriptedFilePicker(error: PlatformException(code: 'NO_PICKER')),
      );
      expect(await picker.pickFiles(), isNull);
      expect(loggedSources('FilePicker.pickFiles'), hasLength(before + 1));
    });

    test('the codes match what the native SAF channel answers', () {
      final String java = File(
        'android/app/src/main/java/app/fushi/reader/MainActivity.java',
      ).readAsStringSync();
      for (final String method in <String>[
        'pickRealDirectory',
        'pickRealFile',
      ]) {
        final int at = java.indexOf('case "$method"');
        expect(at, greaterThan(0));
        final int error = java.indexOf('result.error("', at);
        expect(java.startsWith('result.error("BUSY"', error), isTrue);
      }
    });
  });

  test(
    'a pick and a cancel pass through untouched, nothing reported',
    () async {
      final _Reports reports = _Reports();
      final FilePickerFailureNotice picked = FilePickerFailureNotice(
        _ScriptedFilePicker(path: r'D:\books'),
        onFailure: reports.call,
      );
      expect(await picked.getDirectoryPath(), r'D:\books');
      expect(await picked.saveFile(), r'D:\books');
      expect((await picked.pickFiles())!.files.single.path, r'D:\books');

      final FilePickerFailureNotice cancelled = FilePickerFailureNotice(
        _ScriptedFilePicker(),
        onFailure: reports.call,
      );
      expect(await cancelled.getDirectoryPath(), isNull);
      expect(await cancelled.pickFiles(), isNull);
      expect(await cancelled.saveFile(), isNull);
      expect(reports.entries, isEmpty);
    },
  );

  test('every argument is forwarded as given', () async {
    final _ScriptedFilePicker inner = _ScriptedFilePicker(path: 'x');
    final FilePickerFailureNotice picker = FilePickerFailureNotice(
      inner,
      onFailure: _Reports().call,
    );
    void onLoading(FilePickerStatus _) {}
    final Uint8List bytes = Uint8List.fromList(<int>[1, 2]);

    await picker.pickFiles(
      dialogTitle: 'T',
      initialDirectory: 'I',
      type: FileType.custom,
      allowedExtensions: <String>['srt'],
      onFileLoading: onLoading,
      allowMultiple: true,
      lockParentWindow: true,
    );
    await picker.getDirectoryPath(
      dialogTitle: 'T',
      lockParentWindow: true,
      initialDirectory: 'I',
    );
    await picker.saveFile(
      dialogTitle: 'T',
      fileName: 'f.txt',
      initialDirectory: 'I',
      bytes: bytes,
      lockParentWindow: true,
    );

    expect(inner.calls[0], <String, Object?>{
      'method': 'pickFiles',
      'dialogTitle': 'T',
      'initialDirectory': 'I',
      'type': FileType.custom,
      'allowedExtensions': <String>['srt'],
      'onFileLoading': onLoading,
      'allowMultiple': true,
      'lockParentWindow': true,
    });
    expect(inner.calls[1], <String, Object?>{
      'method': 'getDirectoryPath',
      'dialogTitle': 'T',
      'lockParentWindow': true,
      'initialDirectory': 'I',
    });
    expect(inner.calls[2], <String, Object?>{
      'method': 'saveFile',
      'dialogTitle': 'T',
      'fileName': 'f.txt',
      'initialDirectory': 'I',
      'bytes': bytes,
      'lockParentWindow': true,
    });
  });

  test('installs once, outside the decorators already installed', () {
    final _ScriptedFilePicker inner = _ScriptedFilePicker();
    FilePicker.platform = inner;

    installFilePickerFailureNotice();
    final FilePicker installed = FilePicker.platform;
    expect(installed, isA<FilePickerFailureNotice>());
    expect((installed as FilePickerFailureNotice).inner, same(inner));

    installFilePickerFailureNotice();
    expect(FilePicker.platform, same(installed));
  });

  test(
    'main() installs it after the other picker decorators (source guard)',
    () {
      final String main = File('lib/app_main.dart').readAsStringSync();
      final int owned = main.indexOf('installWindowsOwnedFilePicker();');
      final int copy = main.indexOf('installFilePickerCopyNotice();');
      final int failure = main.indexOf('installFilePickerFailureNotice();');
      expect(failure, greaterThan(0), reason: 'main() must install it');
      expect(
        failure,
        greaterThan(owned),
        reason: 'outermost: after the owner fix',
      );
      expect(
        failure,
        greaterThan(copy),
        reason: 'outermost: after copy notice',
      );
    },
  );

  test('Android SAF channel failures go through the same reporter', () {
    final String src = File(
      'lib/src/media/import/real_path_directory_picker.dart',
    ).readAsStringSync();
    // 通道出错的每个 catch 都必须上报，不能再静默当取消。
    final RegExp silent = RegExp(
      r'on (PlatformException|MissingPluginException)\s*\{\s*return null;',
    );
    expect(silent.hasMatch(src), isFalse);
    expect(
      RegExp(r"reportFilePickerFailure\('SAF\.").allMatches(src).length,
      4,
    );
  });
}
