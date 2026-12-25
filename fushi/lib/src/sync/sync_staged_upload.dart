import 'dart:convert';

import 'package:crypto/crypto.dart' show sha1;
import 'package:flutter/foundation.dart' show debugPrint;

// SFTP / FTP 的「先传临时名、再改名」（BUG-6811）。
//
// 这两种协议的写入是逐块落到目标文件上的：直接写最终名，中途断线就在最终名下留半个
// 文件，而「有没有传过」是按名字判的，残缺文件从此被当成已上传。

final RegExp _stagedName = RegExp(r'^fushi_upload_[0-9a-f]{16}\.(part|old)$');

/// [name] 是不是没走完的上传留下的中间文件；列举远端文件时一律略过。
bool isStagedUploadName(String name) => _stagedName.hasMatch(name);

/// 本机往某个文件夹传 [name] 时用的临时名。
///
/// 按设备 + 目标名固定：移动端传到一半被杀很常见，重传会写回同一个临时文件，不会在
/// 用户的服务器上越积越多；不同设备同时传同一本书也不会写进同一个文件。只放摘要不放
/// 原名：书名可能已经贴着文件系统的文件名长度上限。
String stagedUploadName(String deviceId, String name) {
  final String digest = sha1
      .convert(utf8.encode('$deviceId\n$name'))
      .toString();
  return 'fushi_upload_${digest.substring(0, 16)}.part';
}

/// 上传会逐块落到目标文件上的后端（SFTP / FTP），所以要走本文件的「先传临时名、再改名」。
/// 其余后端的上传是整份提交的。旧版本留下的残缺包也只会出现在它们这里
/// （`sync_truncated_package.dart`）。
abstract interface class StagedUploadStore {}

/// 把传完的 [staged] 换成 [target]；false = 服务器拒绝改名（[target] 保持原样）。
///
/// SFTP v3 与部分 FTP 服务器不允许改名到已存在的文件，这时先把旧文件挪开再换上，
/// 换不上就挪回来——不先删旧文件，否则服务器不给改名时会丢掉唯一的一份。
///
/// [rename] 被服务器拒绝时返回 false；[remove] 对不存在的文件不报错。
Future<bool> publishStagedUpload({
  required String staged,
  required String target,
  required Future<bool> Function(String from, String to) rename,
  required Future<void> Function(String path) remove,
}) async {
  final String aside = staged.replaceFirst(RegExp(r'\.part$'), '.old');
  if (await rename(staged, target)) {
    // 上次在下面两次改名之间断了线的话，被挪开的旧文件还在；它不会被列举出来，不在这里
    // 删就一直占着用户的空间。新文件已经就位，删不掉不算这次上传失败。
    try {
      await remove(aside);
    } catch (e) {
      debugPrint('[sync] stale $aside left on the server: $e');
    }
    return true;
  }
  await remove(aside);
  if (!await rename(target, aside)) return false;
  if (await rename(staged, target)) {
    await remove(aside);
    return true;
  }
  await rename(aside, target);
  return false;
}
