import 'dart:io';

import 'package:fushi_engine/storage/path_containment.dart';
import 'package:path/path.dart' as p;

/// 一个已经过 [EpubExtractRoot.resolve] 越界校验、落在解压根之内的盘上绝对路径
/// （**保留大小写**的 normalize 形式）。
///
/// 只能由 [EpubExtractRoot] 造出来：资源服务、章节 HTML 的 LRU 缓存键、章号反查表、
/// 图片查看器、合集卷插图都只接这个类型，于是「自己拼 `p.join` + 自己判越界」写不进
/// 这些消费方——BUG-1218 的「三方 2:1 不一致」（一处用 canonicalize 建键，LRU 永不
/// 命中、大小写敏感平台 404）在类型上就排除了。
extension type const EpubResolvedPath._(String path) implements Object {
  File get file => File(path);
}

/// EPUB 解压根目录，以及书内 href → 盘上路径的**唯一**越界判断。
///
/// 规则（BUG-1218 / TODO-739 定下的那一条）：
/// - 边界校验用 `p.canonicalize`：大小写不敏感平台上整体小写化，`../` 逃逸判定不会被
///   大小写差异绕过；
/// - 返回的真实路径用 `p.normalize`：同样折叠 `.` / `..` 段，但**保留大小写**——拿
///   canonicalize 的结果去读文件，`OEBPS/Dick_x.htm` 会被折成 `oebps/dick_x.htm`，
///   Android / Linux 上整本章节静默 404。
///
/// 书里的引用（manifest / spine / TOC / 正文里的 src、zip 条目名）都是不可信数据，
/// 越出根目录的一律得 null。解析器、阅读器资源服务、图片查看器、合集卷、漫画导入、
/// 网文插图落盘都走这里；边界判断本身经 `PathContainment`（storage/path_containment.dart）。
/// 架构守卫 `fushi/test/reader/epub_path_resolution_guard_test.dart` 在书 / 漫画模块以及
/// 任何摸到书解压树的文件里禁止路径判别原语本身（`startsWith` / `indexOf` / `isWithin` /
/// `relative` / `..` 段 / 动态正则…，不论值从哪来），非包含用途逐条登记。
final class EpubExtractRoot {
  EpubExtractRoot(String directory)
    : directory = p.normalize(directory),
      _root = PathContainment.local(directory);

  /// 解压根（normalize 形式，保留大小写）。
  final String directory;

  /// 越界判据用的根（canonicalize 一次，解压几千个条目时不重复算）。
  final PathContainment _root;

  /// [href] 对应的根内盘上路径；落到根之外（含根本身）为 null。[href] 相对 [from]
  /// 拼接（OPF 目录、章节所在目录…，与 [directory] 同一参照系），缺省相对解压根。
  ///
  /// 不做 href 归一化（`#fragment` / `?query` / 前导 `/`）：那是 href 的语义，调用方
  /// 需要时先过 `normalizeHref`；URL 路径解码后的文件名可能真的含 `#`。
  EpubResolvedPath? resolve(String href, {String? from}) {
    final String joined = p.join(from ?? directory, href);
    if (!_root.contains(joined)) return null;
    return EpubResolvedPath._(p.normalize(joined));
  }

  /// [path] 是否严格落在根之内（不含根本身）。
  bool contains(String path) => _root.contains(path);

  /// [path] 相对解压根、正斜杠的形式（大小写保留）。这就是解析器资源表
  /// （`EpubBook.resources`）的键的构造方式，资源服务按它回查 OPF 声明的 media-type。
  String relativeHref(EpubResolvedPath path) =>
      _root.segmentsOf(path.path)!.join('/');
}
