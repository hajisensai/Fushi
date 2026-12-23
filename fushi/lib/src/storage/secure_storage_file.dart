import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';

/// 记住的压缩包密码在加密存储里的键前缀。
const String archivePasswordKeyPrefix = 'archive_password_v1_';

/// 用户「忘记全部密码」过（平台偏好，bool）；一旦置位不再清除。
const String archivePasswordsForgottenPrefKey = 'archive_passwords_forgotten';

/// 系统加密存储落盘文件的编解码。只有 Windows 有这样一个文件（见
/// [WindowsSecureStorageFile]）：macOS / iOS 用钥匙串、Linux 用 libsecret、Android 用自己的
/// 偏好文件，都不在平台 support 目录里，数据根迁移从来碰不到。
abstract interface class SecureStorageFileCodec {
  /// 解出全部键值；不是本机本用户加密的、或内容坏了为 null。绝不改动文件。
  Map<String, String>? decode(Uint8List bytes);

  Uint8List encode(Map<String, String> entries);

  /// 本平台的实现；没有这种文件的平台为 null。
  static SecureStorageFileCodec? forPlatform() =>
      Platform.isWindows ? const WindowsSecureStorageFile() : null;
}

/// `flutter_secure_storage.dat`（flutter_secure_storage_windows 4.1.0 的
/// `DpapiJsonFileMapStorage`）：整个文件是一段 DPAPI 密文，明文是一个
/// `{键: 值}` 的 JSON 对象。加密时没有附加熵、没有机器级标志，所以绑定的是**当前 Windows
/// 用户**：同一用户在本机总能解开，换了用户或重装了系统就解不开。
///
/// 仓内另一处 DPAPI（`native/fushi_music` 的 vault.rs）加了自己的附加熵，解不开也写不出这种
/// 文件，所以直接调系统的 crypt32。
///
/// 自己解而不经插件，是因为插件读到解不开的文件会**当场把它删掉**，而且只认平台目录里那
/// 一份。
final class WindowsSecureStorageFile implements SecureStorageFileCodec {
  const WindowsSecureStorageFile();

  @override
  Map<String, String>? decode(Uint8List bytes) {
    final Uint8List? plain = _crypt('CryptUnprotectData', bytes);
    if (plain == null) return null;
    try {
      final Object? json = jsonDecode(utf8.decode(plain));
      if (json is! Map<String, dynamic>) return null;
      final Map<String, String> entries = <String, String>{};
      for (final MapEntry<String, dynamic> e in json.entries) {
        final Object? value = e.value;
        // 插件只写字符串；有别的就不是它的格式，别丢下那几项去合并。
        if (value is! String) return null;
        entries[e.key] = value;
      }
      return entries;
    } on FormatException {
      return null;
    }
  }

  @override
  Uint8List encode(Map<String, String> entries) {
    final Uint8List? sealed = _crypt(
      'CryptProtectData',
      utf8.encode(jsonEncode(entries)),
    );
    if (sealed == null) {
      throw const FileSystemException('CryptProtectData failed');
    }
    return sealed;
  }

  static Uint8List? _crypt(String function, Uint8List input) =>
      using((Arena arena) {
        final int Function(
          Pointer<_DataBlob>,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          int,
          Pointer<_DataBlob>,
        )
        crypt = DynamicLibrary.open('crypt32.dll')
            .lookupFunction<
              Int32 Function(
                Pointer<_DataBlob>,
                Pointer<Void>,
                Pointer<Void>,
                Pointer<Void>,
                Pointer<Void>,
                Uint32,
                Pointer<_DataBlob>,
              ),
              int Function(
                Pointer<_DataBlob>,
                Pointer<Void>,
                Pointer<Void>,
                Pointer<Void>,
                Pointer<Void>,
                int,
                Pointer<_DataBlob>,
              )
            >(function);
        final Pointer<Void> Function(Pointer<Void>) localFree =
            DynamicLibrary.open('kernel32.dll').lookupFunction<
              Pointer<Void> Function(Pointer<Void>),
              Pointer<Void> Function(Pointer<Void>)
            >('LocalFree');
        final Pointer<Uint8> data = arena<Uint8>(input.length + 1);
        data.asTypedListOutOfLine(input.length).setAll(0, input);
        final Pointer<_DataBlob> source = arena<_DataBlob>();
        source.ref
          ..size = input.length
          ..data = data;
        final Pointer<_DataBlob> result = arena<_DataBlob>();
        // CRYPTPROTECT_UI_FORBIDDEN：启动途中绝不弹系统框。
        const int uiForbidden = 0x1;
        final int ok = crypt(
          source,
          nullptr,
          nullptr,
          nullptr,
          nullptr,
          uiForbidden,
          result,
        );
        data.asTypedListOutOfLine(input.length).fillRange(0, input.length, 0);
        if (ok == 0 || result.ref.data == nullptr) return null;
        final Uint8List view = result.ref.data.asTypedListOutOfLine(
          result.ref.size,
        );
        final Uint8List output = Uint8List.fromList(view);
        view.fillRange(0, view.length, 0);
        localFree(result.ref.data.cast());
        return output;
      });
}

/// Win32 `DATA_BLOB`。
final class _DataBlob extends Struct {
  @Uint32()
  external int size;
  external Pointer<Uint8> data;
}
