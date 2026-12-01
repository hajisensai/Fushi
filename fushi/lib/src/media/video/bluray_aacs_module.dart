import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:fushi_engine/media/video/bluray/aacs_configuration.dart';
import 'package:fushi_engine/media/video/bluray/bluray_encryption.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';
import 'package:fushi_ffi_view/native_library_unavailable.dart';
import 'package:path/path.dart' as p;

/// The bundled `native/fushi_aacs` module that libbluray loads as libaacs.
///
/// libbluray reads every menu, IG and title stream of an AACS disc through
/// libaacs; Fushi's own decryptor (AacsMediaSession) only feeds titles it
/// opens itself. The module carries no key policy: the app registers the exact
/// disc-ID VUK resolved by [loadAacsConfiguration] before opening the disc.
abstract interface class BlurayAacsModule {
  /// [discId] is SHA-1(`AACS/Unit_Key_RO.inf`). A null [volumeUniqueKey]
  /// records the app's verdict that the disc's streams are already clear.
  void setDiscKey(Uint8List discId, Uint8List? volumeUniqueKey);
}

/// Bumped together with FUSHI_AACS_ABI_VERSION in native/fushi_aacs.
const int kFushiAacsAbiVersion = 1;

/// File name each platform's libbluray resolves (see native/fushi_aacs), keyed
/// by [Platform.operatingSystem]. Android ships an APK-safe name whose soname is
/// `libaacs.so.0`; loading it here first lets bionic satisfy libbluray's later
/// `dlopen("libaacs.so.0")`.
///
/// This is the registry's `fushi_aacs.platforms` (native/crates.json), entry
/// for entry — `native_crate_registry_guard_test.dart` compares the two. A
/// platform the registry does not list has no bundled module and never loads
/// one (Linux uses the system libmpv/libbluray and whatever libaacs that
/// system provides); a platform it does list requires it.
const Map<String, String> kFushiAacsLibraryNames = <String, String>{
  'windows': 'libaacs.dll',
  'macos': 'libaacs.dylib',
  'android': 'libfushi_aacs.so',
};

/// The bundled module's file name on this platform; null = not bundled here.
String? fushiAacsLibraryName() =>
    kFushiAacsLibraryNames[Platform.operatingSystem];

/// Whether this platform bundles the module (see [kFushiAacsLibraryNames]).
bool blurayAacsModuleBundled() => fushiAacsLibraryName() != null;

/// The bundled module could not be loaded: the file is missing or damaged, a
/// symbol is absent, or its ABI is not [kFushiAacsAbiVersion]. fushi_aacs is a
/// hard dependency wherever the registry lists it, so this is a packaging
/// defect to report, never "this platform has no module".
final class FushiAacsUnavailableError extends NativeLibraryUnavailableError {
  FushiAacsUnavailableError(this.library, this.reason);

  final String library;
  final String reason;

  @override
  String toString() =>
      'FushiAacsUnavailableError: cannot load $library (fushi_aacs): $reason';
}

BlurayAacsModule? _module;

/// The process-wide module. Call it only where [blurayAacsModuleBundled];
/// throws [FushiAacsUnavailableError] when the bundled library does not load.
BlurayAacsModule loadBlurayAacsModule() {
  final BlurayAacsModule? loaded = _module;
  if (loaded != null) return loaded;
  final String? name = fushiAacsLibraryName();
  if (name == null) {
    throw UnsupportedError(
      'fushi_aacs is not bundled on ${Platform.operatingSystem}',
    );
  }
  try {
    return _module = _FfiBlurayAacsModule(name, DynamicLibrary.open(name));
  } on ArgumentError catch (e) {
    // DynamicLibrary.open / lookupFunction: file or symbol not found.
    throw FushiAacsUnavailableError(name, '$e');
  }
}

typedef _SetDiscKeyNative = Int32 Function(Pointer<Uint8>, Pointer<Uint8>);
typedef _SetDiscKeyDart = int Function(Pointer<Uint8>, Pointer<Uint8>);

final class _FfiBlurayAacsModule implements BlurayAacsModule {
  _FfiBlurayAacsModule(String name, DynamicLibrary library)
    : _setDiscKey = library.lookupFunction<_SetDiscKeyNative, _SetDiscKeyDart>(
        'fushi_aacs_set_disc_key',
      ) {
    final int version = library
        .lookupFunction<Int32 Function(), int Function()>(
          'fushi_aacs_abi_version',
        )();
    if (version != kFushiAacsAbiVersion) {
      throw FushiAacsUnavailableError(
        name,
        'ABI $version != $kFushiAacsAbiVersion',
      );
    }
  }

  final _SetDiscKeyDart _setDiscKey;

  @override
  void setDiscKey(Uint8List discId, Uint8List? volumeUniqueKey) {
    if (discId.length != 20) throw ArgumentError.value(discId, 'discId');
    if (volumeUniqueKey != null && volumeUniqueKey.length != 16) {
      throw ArgumentError('volume unique key must be 16 bytes');
    }
    final Pointer<Uint8> id = calloc<Uint8>(20);
    final Pointer<Uint8> key = volumeUniqueKey == null
        ? nullptr
        : calloc<Uint8>(16);
    try {
      id.asTypedListOutOfLine(20).setAll(0, discId);
      if (volumeUniqueKey != null) {
        key.asTypedListOutOfLine(16).setAll(0, volumeUniqueKey);
      }
      _setDiscKey(id, key);
    } finally {
      if (key != nullptr) {
        key.asTypedListOutOfLine(16).fillRange(0, 16, 0);
        calloc.free(key);
      }
      calloc.free(id);
    }
  }
}

/// How an opened disc menu will satisfy libbluray's AACS requirement.
enum BlurayMenuAacsState {
  /// No `AACS/Unit_Key_RO.inf`: libbluray never loads libaacs.
  notProtected,

  /// The module holds this disc's VUK; menus and titles decrypt natively and
  /// the same KEYDB entry lets the shared FFmpeg backend extract titles.
  keyed,

  /// AACS metadata remains but every stream is already clear.
  clear,

  /// No bundled module on this platform; the system's libaacs (if any)
  /// decides, and a failure surfaces as a native open error.
  unmanaged,
}

typedef BlurayAacsConfigurationLoader =
    Future<({Uint8List unitKeyFile, Uint8List volumeUniqueKey})> Function(
      String discRoot,
    );

/// Registers [discRoot]'s key with the module before libbluray opens it.
///
/// Throws the [AacsConfigurationException] of the KEYDB lookup when the disc
/// has encrypted streams but no usable key, so the page reports the same
/// KEYDB guidance as title playback instead of opening a black menu.
Future<BlurayMenuAacsState> prepareBlurayMenuAacs(
  String discRoot, {
  bool Function() bundled = blurayAacsModuleBundled,
  BlurayAacsModule Function() module = loadBlurayAacsModule,
  BlurayAacsConfigurationLoader loadConfiguration = loadAacsConfiguration,
  Future<bool> Function(String streamPath) isEncryptedStream =
      isAacsEncryptedStreamFile,
}) async {
  final File unitFile = File(p.join(discRoot, 'AACS', 'Unit_Key_RO.inf'));
  if (!await unitFile.exists()) return BlurayMenuAacsState.notProtected;
  if (!bundled()) return BlurayMenuAacsState.unmanaged;
  final BlurayAacsModule native = module();
  try {
    final ({Uint8List unitKeyFile, Uint8List volumeUniqueKey}) configuration =
        await loadConfiguration(discRoot);
    native.setDiscKey(
      Uint8List.fromList(sha1.convert(configuration.unitKeyFile).bytes),
      configuration.volumeUniqueKey,
    );
    return BlurayMenuAacsState.keyed;
  } on AacsConfigurationException {
    if (await _hasEncryptedStream(discRoot, isEncryptedStream)) rethrow;
  }
  native.setDiscKey(
    Uint8List.fromList(sha1.convert(await unitFile.readAsBytes()).bytes),
    null,
  );
  return BlurayMenuAacsState.clear;
}

/// Remote disc (disc share over HTTP): the same key policy as
/// [prepareBlurayMenuAacs], with the disc's `AACS/Unit_Key_RO.inf` read from
/// the share and the KEYDB of **this** device.
///
/// The host only shares `AACS/` when the disc still has encrypted streams
/// ([sharedAacs]); a plain copy is shared without it, so libbluray never loads
/// libaacs and nothing needs registering. An encrypted disc without a usable
/// key throws the KEYDB guidance before libbluray opens it.
Future<BlurayMenuAacsState> prepareRemoteBlurayMenuAacs({
  required bool sharedAacs,
  required Future<Uint8List?> Function() readUnitKeyFile,
  bool Function() bundled = blurayAacsModuleBundled,
  BlurayAacsModule Function() module = loadBlurayAacsModule,
  Future<({Uint8List unitKeyFile, Uint8List volumeUniqueKey})> Function(
        Uint8List unitKeyFile,
      )
      loadConfiguration =
      loadAacsConfigurationForUnitKeyFile,
}) async {
  if (!sharedAacs) return BlurayMenuAacsState.notProtected;
  if (!bundled()) return BlurayMenuAacsState.unmanaged;
  final BlurayAacsModule native = module();
  final Uint8List? unitFile = await readUnitKeyFile();
  if (unitFile == null) {
    throw const AacsConfigurationException(
      AacsConfigurationError.unsupportedDisc,
    );
  }
  final ({Uint8List unitKeyFile, Uint8List volumeUniqueKey}) configuration =
      await loadConfiguration(unitFile);
  native.setDiscKey(
    Uint8List.fromList(sha1.convert(configuration.unitKeyFile).bytes),
    configuration.volumeUniqueKey,
  );
  return BlurayMenuAacsState.keyed;
}

/// Menus also read clips no title list references, so every stream counts.
Future<bool> _hasEncryptedStream(
  String discRoot,
  Future<bool> Function(String streamPath) isEncryptedStream,
) async {
  final Directory streams = Directory(p.join(discRoot, 'BDMV', 'STREAM'));
  if (!streams.existsSync()) return false;
  // listSync: an async directory stream never completes under fake-async
  // widget tests that reach this through the player page.
  for (final FileSystemEntity entity in streams.listSync()) {
    if (entity is File &&
        isBdavStreamPath(entity.path) &&
        await isEncryptedStream(entity.path)) {
      return true;
    }
  }
  return false;
}
