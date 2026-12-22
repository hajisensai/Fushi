import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
// The Windows overlay is Fushi's own patch (ci/patches/hosted/file_picker-*).
// ignore: implementation_imports
import 'package:file_picker/src/windows/file_picker_windows.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// `HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)`（用户错误日志里的 0x80070002），按有符号 32 位读。
const int _kFileNotFound = -0x7FF8FFFE;
const int _kSOk = 0;

/// `IID_IShellItem` = {43826D1E-E718-42EE-BC55-A1E261C37BFE}。
final class _Guid extends Struct {
  @Uint32()
  external int data1;
  @Uint16()
  external int data2;
  @Uint16()
  external int data3;
  @Array<Uint8>(8)
  external Array<Uint8> data4;
}

typedef _ParseNative =
    Int32 Function(
      Pointer<Utf16>,
      Pointer<Void>,
      Pointer<_Guid>,
      Pointer<Pointer<Void>>,
    );
typedef _Parse =
    int Function(
      Pointer<Utf16>,
      Pointer<Void>,
      Pointer<_Guid>,
      Pointer<Pointer<Void>>,
    );
typedef _ReleaseNative = Uint32 Function(Pointer<Void>);
typedef _Release = int Function(Pointer<Void>);

/// 与补丁里 `_showDirectoryDialog` 同一调用：`SHCreateItemFromParsingName(path)`，返回 HRESULT；
/// 成功拿到的 `IShellItem` 立刻 `Release`。
int _parseAsShellItem(String path) {
  final _Parse parse = DynamicLibrary.open(
    'shell32.dll',
  ).lookupFunction<_ParseNative, _Parse>('SHCreateItemFromParsingName');
  final Pointer<Utf16> folder = path.toNativeUtf16();
  final Pointer<_Guid> iid = calloc<_Guid>();
  final Pointer<Pointer<Void>> item = calloc<Pointer<Void>>();
  try {
    iid.ref
      ..data1 = 0x43826D1E
      ..data2 = 0xE718
      ..data3 = 0x42EE;
    const List<int> tail = <int>[
      0xBC,
      0x55,
      0xA1,
      0xE2,
      0x61,
      0xC3,
      0x7B,
      0xFE,
    ];
    for (int i = 0; i < tail.length; i++) {
      iid.ref.data4[i] = tail[i];
    }
    final int hr = parse(folder, nullptr, iid, item);
    if (hr >= 0 && item.value != nullptr) {
      // IUnknown::Release 在 vtable 第 2 格。
      final Pointer<Pointer<IntPtr>> vtable = item.value.cast();
      final _Release release =
          Pointer<NativeFunction<_ReleaseNative>>.fromAddress(
            vtable.value[2],
          ).asFunction<_Release>();
      release(item.value);
    }
    return hr;
  } finally {
    calloc.free(item);
    calloc.free(iid);
    calloc.free(folder);
  }
}

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('fushi_dialog_start_');
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  String? startFolder(String? requested) =>
      FilePickerWindows.dialogStartFolder(requested);

  test('no request or a blank one lets Windows choose', () {
    expect(startFolder(null), isNull);
    expect(startFolder(''), isNull);
    expect(startFolder('   '), isNull);
  });

  test('an existing folder is used as is', () {
    expect(startFolder(root.path), p.normalize(root.absolute.path));
  });

  test('a folder that is created only after the pick starts at its parent', () {
    final String missing = p.join(root.path, 'irodori_tts');
    expect(startFolder(missing), p.normalize(root.absolute.path));
  });

  test('several missing levels fall back to the nearest existing ancestor', () {
    final Directory existing = Directory(p.join(root.path, 'a'))..createSync();
    final String missing = p.join(existing.path, 'b', 'c', 'd');
    expect(startFolder(missing), p.normalize(existing.absolute.path));
  });

  // 真 COM 层：原样传不存在的目录就是用户日志里的 0x80070002；退到上级后 Windows 认得。
  test('Windows parses the fallback folder where the raw path fails', () {
    final String missing = p.join(root.path, 'irodori_tts');
    expect(_parseAsShellItem(missing), _kFileNotFound);
    expect(_parseAsShellItem(startFolder(missing)!), _kSOk);
  }, testOn: 'windows');

  test('a file in the way is not a folder to start in', () {
    final File file = File(p.join(root.path, 'not_a_dir'))
      ..writeAsStringSync('x');
    expect(
      startFolder(p.join(file.path, 'child')),
      p.normalize(root.absolute.path),
    );
  });
}
