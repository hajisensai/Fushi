/// 书籍导入认的「EPUB 容器」单一登记源：哪些文件最后都落成一棵解开的 EPUB 目录树。
///
/// `.epub` 是 zip 容器；Kindle 的 `.mobi` / `.azw` / `.azw3` 是另一种容器，由原生库
/// （`ffc_kindle_*`）展开成同样的目录树。展开之后走的是同一条管线（[EpubParser] 解析、
/// 纯图判漫画、就地转漫画、同步打包），所以各入口（文件选择器、拖放、来源扫描、压缩包成员、
/// 发现页下载、服务端 `import`、系统打开方式）一律从这里取扩展名，不各自手写 `== '.epub'`。
/// 守卫：`fushi/test/media/import/book_format_whitelist_sync_guard_test.dart`。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:path/path.dart' as p;

/// Kindle 电子书扩展名（带点、小写）。KFX（`.kfx` / `.azw8`）与印刷复刻版（`.azw4`）解析不了，
/// 不收。
const Set<String> kKindleBookExtensions = <String>{'.mobi', '.azw', '.azw3'};

/// 按「一本 EPUB」导入的扩展名（带点、小写）。
const Set<String> kEpubContainerExtensions = <String>{
  '.epub',
  ...kKindleBookExtensions,
};

/// [path] 按扩展名是不是一本 EPUB 容器的书。
bool isEpubContainerPath(String path) =>
    kEpubContainerExtensions.contains(p.extension(path).toLowerCase());

/// 容器的真实种类：由内容决定，扩展名只在内容认不出时参考。
enum EpubContainerKind { zip, kindle }

/// Palm 数据库头的长度：类型 + 创建者在偏移 60 的 8 字节。
const int _kPalmHeaderLength = 68;

/// 同 [kEpubContainerExtensions]，不带点（文件选择器、拖放、扫描白名单用这种写法）。
final Set<String> kEpubContainerExtensionsNoDot = Set<String>.unmodifiable(
  <String>{
    for (final String extension in kEpubContainerExtensions)
      extension.substring(1),
  },
);

/// 看 [filePath] 的开头定容器种类（同步读几十个字节）。
///
/// 只信内容：改名成 `.azw3` 的 EPUB 仍按 zip 读；互联推来的 Kindle 书落盘临时名恒是 `.epub`，
/// 仍按 Kindle 读。两边都认不出时按扩展名（坏的 `.mobi` 报 Kindle 的错，坏的 `.epub` 报 zip 的错）。
EpubContainerKind epubContainerKindSync(String filePath) {
  final RandomAccessFile file = File(filePath).openSync();
  final Uint8List head;
  try {
    head = file.readSync(_kPalmHeaderLength);
  } finally {
    file.closeSync();
  }
  // 先认 Palm：它的开头 32 字节是库名（取自书名），书名以 `PK` 开头的 Kindle 书也有 zip 的魔数。
  if (head.length == _kPalmHeaderLength) {
    final String type = latin1.decode(Uint8List.sublistView(head, 60));
    if (type == 'BOOKMOBI' || type == 'TEXtREAd') {
      return EpubContainerKind.kindle;
    }
  }
  if (head.length >= 2 && head[0] == 0x50 && head[1] == 0x4B) {
    return EpubContainerKind.zip;
  }
  return kKindleBookExtensions.contains(p.extension(filePath).toLowerCase())
      ? EpubContainerKind.kindle
      : EpubContainerKind.zip;
}

/// Kindle 书完好但打不开的原因。
enum KindleBookRejection {
  /// 有加密（DRM）。不解密。
  encrypted,

  /// KFX / Topaz / 印刷复刻版，或根本不是 Kindle 书。
  unsupported,
}

/// Kindle 书完好但打不开：有加密，或是解析不了的别种 Kindle 格式。坏文件不在这里，统一是
/// `EpubArchiveCorruptException`；超出上限是 `ZipExtractionLimitException`。
///
/// 只带枚举与字符串，可原样穿过 `Isolate.run` 的边界。
class KindleBookRejectedException extends FormatException {
  KindleBookRejectedException(this.rejection, String fileName)
    : super(switch (rejection) {
        KindleBookRejection.encrypted =>
          '$fileName is encrypted (DRM) and cannot be opened',
        KindleBookRejection.unsupported =>
          '$fileName is not a supported Kindle book (KFX, Topaz and Print Replica are not supported)',
      });

  final KindleBookRejection rejection;

  @override
  String toString() => 'KindleBookRejectedException: $message';
}

/// 纯转发到原生库，集中在这里是为了把「展开 / 只看头部」两处的失败按同一口径换算。
T kindleCall<T>(
  String filePath, {
  required T Function() action,
  required Exception Function(String message) corrupt,
  required Exception Function(String message) tooLarge,
}) {
  try {
    return action();
  } on FfcKindleException catch (e) {
    final String name = p.basename(filePath);
    throw switch (e.failure) {
      FfcKindleFailure.encrypted => KindleBookRejectedException(
        KindleBookRejection.encrypted,
        name,
      ),
      FfcKindleFailure.unsupported => KindleBookRejectedException(
        KindleBookRejection.unsupported,
        name,
      ),
      FfcKindleFailure.corrupt => corrupt(
        '$name: ${e.error ?? e.failure.name}',
      ),
      FfcKindleFailure.tooLarge => tooLarge(
        '$name: ${e.error ?? e.failure.name}',
      ),
    };
  }
}

/// [filePath] 若是打不开的 Kindle 书，返回原因；不是 Kindle 书或打得开都返回 null。只读头部。
///
/// 给「这个文件不是漫画」之类的分流点用：有加密的书在定性探测里只是一句「不是」，不问一声
/// 用户就看不到真正的原因。
KindleBookRejectedException? kindleBookRejectionSync(String filePath) {
  if (epubContainerKindSync(filePath) != EpubContainerKind.kindle) return null;
  try {
    kindleCall(
      filePath,
      action: () => ffcKindleInspectSync(filePath),
      corrupt: FormatException.new,
      tooLarge: FormatException.new,
    );
    return null;
  } on KindleBookRejectedException catch (e) {
    return e;
  } on FormatException {
    // 坏文件不归这里说：导入那一步按「文件损坏」报。
    return null;
  }
}

/// 在后台 isolate 里跑 [kindleBookRejectionSync]。闭包放在只收路径的函数里：写在调用点会连同那边
/// 的数据库 / 界面状态一起捕获，送不进 isolate。
Future<KindleBookRejectedException?> kindleBookRejection(String filePath) =>
    runIsolateWithRoots(() => kindleBookRejectionSync(filePath));
