/// 给外部看的内容指纹里，认「没给出去的原文」的那一种。
///
/// 外部 AI 读到的文字过了用户的换词表（`SettingMap`），指纹却要认换词之前的原文变没变。原文
/// 直接哈希等于把它交了出去：离线逐个猜词再比对就能还原。这里用本机随机生成的密钥做
/// HMAC-SHA256，没有密钥就无从核对猜测。
///
/// 密钥只存在 support 根的一个文件里（[EngineStorageArea.privateFingerprintKey]），重启后同一
/// 段文字还是同一个指纹；不进 app 自己的备份 / 同步、不进 Android 系统备份、不进日志与返回值。
/// 丢了只是以前给出去的指纹作废，对方重读一次即可。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/utils/misc/atomic_text_file.dart';
import 'package:meta/meta.dart';

class PrivateFingerprint {
  /// 用给定的密钥；生产一律走 [load]。
  @visibleForTesting
  PrivateFingerprint.withKey(List<int> key) : _hmac = Hmac(sha256, key);

  final Hmac _hmac;

  static const int _keyBytes = 32;

  /// 密钥文件路径 → 读好的那一份（每个进程只读一次，同时来的共用同一次）。
  static final Map<String, Future<PrivateFingerprint>> _loaded =
      <String, Future<PrivateFingerprint>>{};

  /// 本机的那一把；第一次用时生成。
  static Future<PrivateFingerprint> load() async {
    final File file = File(
      EngineStorageArea.privateFingerprintKey.pathUnder(
        (await enginePaths.supportRootDirectory()).path,
      ),
    );
    return _loaded[file.path] ??= _open(file);
  }

  /// 忘掉读好的，像刚启动一样。
  @visibleForTesting
  static void debugForget() => _loaded.clear();

  static Future<PrivateFingerprint> _open(File file) async {
    final Random random = Random.secure();
    final Uint8List fresh = Uint8List.fromList(<int>[
      for (int i = 0; i < _keyBytes; i++) random.nextInt(256),
    ]);
    try {
      if (await file.exists()) {
        final List<int> saved = await file.readAsBytes();
        if (saved.length == _keyBytes) return PrivateFingerprint.withKey(saved);
      }
      await file.parent.create(recursive: true);
      await writeBytesAtomically(file, fresh);
    } on FileSystemException catch (error, stack) {
      // 读不出或存不下：这次运行内仍然一致，重启后指纹作废、对方重读。
      engineLog.log('PrivateFingerprint.load', error, stack);
    }
    return PrivateFingerprint.withKey(fresh);
  }

  /// [text] 的指纹，[length] 个十六进制字符。
  String of(String text, {int length = 16}) =>
      _hmac.convert(utf8.encode(text)).toString().substring(0, length);
}
