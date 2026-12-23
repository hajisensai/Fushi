import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha1;
import 'package:flutter/foundation.dart' show Uint8List, debugPrint;
import 'package:flutter/services.dart' show PlatformException;
import 'package:path/path.dart' as p;
import 'package:fushi_compute/fushi_compute.dart'
    show FfcDecodedImage, FfcInterpolation, FushiComputeImage;
import 'package:fushi_platform/fushi_channels.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// TODO-901：Windows 桌面换图标后，把桌面 / 开始菜单的快捷方式（.lnk）图标同步成
/// 用户当前选的图。纯 Dart 侧负责 PNG → 多尺寸 .ico 编码 + 落盘（带内容哈希文件
/// 名绕 explorer 图标缓存），再经 `app.fushi/window` channel 的 `setShortcutIcon`
/// 让原生侧 IShellLink 改写 .lnk 的 IconLocation。
///
/// 仅 Windows 有意义；其它平台 [syncWindowsShortcutIcons] 直接 no-op。
///
/// 失败（编码失败 / channel 未实现 / 找不到 .lnk）一律降级为静默 debugPrint，不抛
/// 错、不影响已经成功应用的运行时窗口图标（`setWindowIcon`）。

/// 多尺寸 .ico 包含的方形边长（资源管理器在不同视图 / DPI 取不同尺寸；缺 256 在大
/// 图标视图会糊或回退到 exe 嵌入图标）。
const List<int> kShortcutIcoSizes = <int>[16, 32, 48, 256];

/// 把源 PNG（或任意 image 库可解码的图片字节）编码成单个**多尺寸** .ico 字节。
///
/// 解码源图 → 对 [kShortcutIcoSizes] 每个边长 `copyResize` 出一帧 → 用
/// `IcoEncoder().encodeImages(...)`（**不是**顶层 `encodeIco` 单尺寸）打包成一个
/// 含 4 个目录项的 .ico。源图大于 256 不是问题（会被 resize 下来），但绝不能把
/// >256 的原图直接喂 encoder（库内部 `width > 256` 会 throw）。
///
/// 解码失败返回 null（调用方据此降级，不写文件、不调 channel）。
Uint8List? buildMultiSizeIco(Uint8List sourceBytes) {
  final FushiComputeImage ops = FushiComputeImage.instance;
  final FfcDecodedImage? decoded = ops.decode(sourceBytes);
  if (decoded == null) {
    return null;
  }
  // 每个尺寸在 Rust 侧按面积平均缩放后直接编成 PNG 帧（Vista+ 的 .ico 支持 PNG 帧）。
  // 手写 ICO 容器（ICONDIR 头 + 16 字节目录项 + 帧数据）。
  final List<Uint8List> frames = <Uint8List>[];
  for (final int size in kShortcutIcoSizes) {
    final Uint8List pixels = ops.resize(
      decoded.pixels,
      stride: decoded.width * decoded.channels,
      channels: decoded.channels,
      cropX: 0,
      cropY: 0,
      cropWidth: decoded.width,
      cropHeight: decoded.height,
      dstWidth: size,
      dstHeight: size,
      interpolation: FfcInterpolation.average,
    );
    final Uint8List? png = ops.rawToPng(
      pixels,
      width: size,
      height: size,
      channels: decoded.channels,
    );
    if (png == null) return null;
    frames.add(png);
  }

  const int kHeaderSize = 6;
  const int kEntrySize = 16;
  final int count = frames.length;
  int offset = kHeaderSize + count * kEntrySize;

  final BytesBuilder body = BytesBuilder();
  final ByteData header = ByteData(kHeaderSize + count * kEntrySize);
  header.setUint16(0, 0, Endian.little); // reserved
  header.setUint16(2, 1, Endian.little); // type: 1 = icon
  header.setUint16(4, count, Endian.little); // image count
  for (int i = 0; i < count; i++) {
    final int size = kShortcutIcoSizes[i];
    // ICO 规范：256 在单字节宽/高里存 0。
    final int dim = size >= 256 ? 0 : size;
    final int entry = kHeaderSize + i * kEntrySize;
    header.setUint8(entry, dim); // width
    header.setUint8(entry + 1, dim); // height
    header.setUint8(entry + 2, 0); // color count (0 = >=256 colors)
    header.setUint8(entry + 3, 0); // reserved
    header.setUint16(entry + 4, 0, Endian.little); // color planes (PNG: 0)
    header.setUint16(entry + 6, 32, Endian.little); // bits per pixel
    header.setUint32(entry + 8, frames[i].length, Endian.little); // data size
    header.setUint32(entry + 12, offset, Endian.little); // data offset
    offset += frames[i].length;
  }
  body.add(header.buffer.asUint8List());
  for (final Uint8List frame in frames) {
    body.add(frame);
  }
  return body.toBytes();
}

/// 由**源图字节**派生的稳定 .ico 文件名（前 16 位十六进制即可避撞，足够区分换图）。
///
/// 文件名带哈希是为了让 IconLocation 指向「新路径」从而绕过 explorer 对同名
/// 文件的图标缓存（见 plan §5）。按源图而不是按编码产物取名：编码是源图的确定性
/// 函数，同一源图 ⇒ 同一产物，所以「文件已在」就等于「产物已是最新」，冷启动
/// 不必再解码 + 4 次缩放 + 4 次 PNG 编码才能知道名字（那一步曾在 runApp 之前
/// 同步占 UI isolate ~0.2 s，每次启动都付）。尺寸表折进哈希，改 [kShortcutIcoSizes]
/// 后旧文件自然失效。纯函数，便于单测。
String shortcutIcoFileName(Uint8List sourceBytes) {
  final List<int> salt = utf8.encode('ico:${kShortcutIcoSizes.join(',')}:');
  final String digest = sha1.convert(<int>[...salt, ...sourceBytes]).toString();
  return 'shortcut_icon_${digest.substring(0, 16)}.ico';
}

/// 确保平台 support 目录下有 [sourceBytes] 对应的多尺寸 .ico，返回绝对路径；
/// 源图解码失败返回 null。
///
/// 落点是登记区域 [AppStorageArea.shortcutIcons]。文件已在就直接复用（见
/// [shortcutIcoFileName]）——包括旧版放在平台目录顶层的那份：快捷方式正指着它，不为挪
/// 地方重写。否则在后台 isolate 编码后写入，写之前清掉两处其它旧哈希的文件（哈希命名会
/// 留旧文件，避免目录膨胀）。
Future<String?> ensureShortcutIcoFile(Uint8List sourceBytes) async {
  final Directory dir = await AppPaths.areaDirectory(
    AppStorageArea.shortcutIcons,
  );
  final String name = shortcutIcoFileName(sourceBytes);
  final List<File> existing = <File>[
    ...await _shortcutIcoFilesIn(dir),
    ...await _shortcutIcoFilesIn(await AppPaths.platformSupportRootDirectory()),
  ];
  for (final File file in existing) {
    if (p.basename(file.path) == name && await file.length() > 0) {
      return file.path;
    }
  }
  final Uint8List? icoBytes = await runIsolateWithRoots(
    () => buildMultiSizeIco(sourceBytes),
  );
  if (icoBytes == null) return null;
  for (final File file in existing) {
    try {
      await file.delete();
    } on FileSystemException {
      // 被占用 / 已删，忽略。
    }
  }
  await dir.create(recursive: true);
  final File dest = File(p.join(dir.path, name));
  await dest.writeAsBytes(icoBytes, flush: true);
  return dest.path;
}

final RegExp _shortcutIcoName = RegExp(r'^shortcut_icon_.*\.ico$');

/// [dir] 顶层的 `shortcut_icon_*.ico`；目录不存在 / 列不了为空（不阻断写入）。
Future<List<File>> _shortcutIcoFilesIn(Directory dir) async {
  try {
    if (!await dir.exists()) return const <File>[];
    return <File>[
      await for (final FileSystemEntity e in dir.list(followLinks: false))
        if (e is File && _shortcutIcoName.hasMatch(p.basename(e.path))) e,
    ];
  } on FileSystemException {
    return const <File>[];
  }
}

const FushiContractChannel<FushiWindowMethod> _windowChannel =
    FushiChannels.window;

/// 换图标后同步桌面 / 开始菜单快捷方式图标（仅 Windows，其它平台 no-op）。
///
/// [sourceBytes] 是用户当前图标的原始图片字节（preset 走 `rootBundle.load`，custom
/// 走文件读字节）。流程：确保多尺寸 .ico 已落盘（按源图哈希复用）→ 经 channel
/// 让原生改 .lnk（原生侧 IconLocation 已是目标时不重写、不通知 shell）。
///
/// 任一步运行期失败只 debugPrint 降级（与现有「换图标」体感一致，不弹错误 toast）；
/// 原生库加载失败（硬依赖，是 [Error]）原样上抛。
Future<void> syncWindowsShortcutIcons(Uint8List sourceBytes) async {
  if (!FushiWindowMethods.setShortcutIcon.isSupported) {
    return;
  }
  try {
    final String? icoPath = await ensureShortcutIcoFile(sourceBytes);
    if (icoPath == null) {
      debugPrint('syncWindowsShortcutIcons: 源图解码失败，跳过 .lnk 同步');
      return;
    }
    // 注意：入参 key 是 'iconPath'（与 setWindowIcon 的 'path' 不同，别混）。
    await _windowChannel.invoke<bool>(
      FushiWindowMethods.setShortcutIcon,
      <String, String>{'iconPath': icoPath},
    );
  } on PlatformException catch (e) {
    debugPrint('syncWindowsShortcutIcons: 原生改 .lnk 失败：$e');
  } on Exception catch (e) {
    debugPrint('syncWindowsShortcutIcons: 同步快捷方式图标异常：$e');
  }
}
