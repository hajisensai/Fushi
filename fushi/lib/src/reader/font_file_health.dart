import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/models/font_decoder.dart';
import 'package:fushi/src/pages/implementations/font_preview/font_file_metadata.dart'
    show readFontFamilyNameSync;
import 'package:fushi_compute/fushi_compute.dart'
    show FushiFont, NativeLibraryUnavailableError;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:path/path.dart' as p;

/// 字体文件的容器格式（按文件头魔数判，不按扩展名）。
enum FontContainer { sfnt, collection, woff, woff2 }

/// 字体文件为什么不能用。
enum FontFileProblem {
  /// 文件不在（被删 / 路径失效 / 是目录）。
  missing,

  /// 不是字体容器（扩展名不认识，或文件头不是 sfnt / TTC / WOFF / WOFF2）。
  unsupportedFormat,

  /// 是字体容器，但结构坏了（截断、表越界、缺必需表、解压失败……）。
  undecodable,
}

/// 「这个字体文件能不能用」的**唯一**判据（BUG-6230）。
///
/// 以前这件事有四份各说各话的实现：字体库 / app 界面走 `AppFontLoader`（真去
/// `FontLoader` 注册，失败才显示「无法加载」），阅读器 / 词典 / 复习卡面的 CSS 生成器
/// 只看路径在不在白名单，三个 WebView 字体拦截器只看前 4 字节魔数。于是同一个坏文件
/// 在字体库里显示「无法加载」，阅读器却照样为它写 `@font-face`——Chromium 的 OTS 拒掉
/// 之后字体链静默掉到下一位（用户的中文字体去画日文书），或一个魔数对、表坏了的文件
/// 渲染出错字。
///
/// 判据按 Chromium OTS（Blink 用它净化所有 Web 字体）的拒绝条件写，且只取 OTS **也会**
/// 拒的条件（OTS 宽松处一律跟 OTS，不能拒掉 Chromium 与 Skia 都收的字体——界面字体也
/// 走这份判定）；逐条对照见 BUG-6230 记录：表目录在文件内、
/// 表不越界 / 不重叠 / 4 字节对齐 / 非空，必需表 `cmap head hhea hmtx maxp name OS/2
/// post` 齐全，且有字形数据（`glyf`+`loca`、`CFF `、`CFF2`，或位图 `CBDT`+`CBLC` /
/// `EBDT`+`EBLC`），几张必需小表的长度与互相引用的计数自洽。TTC 每张子字体都查；
/// WOFF / WOFF2 同步只查容器头与表目录，完整解码（WOFF2 走原生 Brotli）由
/// [verify] / [loadSfnt] 在后台 isolate 做，结果回写同一份缓存。
///
/// 缓存键是规范化路径，按 (size, mtime) 失效：文件被原地覆盖时自动重查。
@immutable
final class FontFileHealth {
  const FontFileHealth._({
    required this.path,
    this.problem,
    this.reason,
    this.container,
    this.size = -1,
    this.mtimeUs = -1,
    this.faceFamily,
    this.verified = false,
  });

  /// 规范化后的绝对路径。
  final String path;

  /// null = 能用。
  final FontFileProblem? problem;

  /// 不能用时的具体原因（英文诊断串，进日志 / 拦截器拒绝理由，不直接给用户看）。
  final String? reason;

  final FontContainer? container;
  final int size;
  final int mtimeUs;

  /// 第 0 张字面在 `name` 表里声明的家族名（nameID 16 优先，其次 1）；读不出（WOFF2、
  /// 没有 name 记录）为 null。只用于判断「同名条目是不是同一家族的不同字重」。
  final String? faceFamily;

  /// 容器已完整解码并按 sfnt 校验过（sfnt / TTC 同步检查即完整；WOFF / WOFF2 要等
  /// [verify] / [loadSfnt]）。
  final bool verified;

  bool get isOk => problem == null;

  /// 内容版本串（`<mtimeUs>-<size>`）：字体 URL 带上它，文件一变 URL 就变，响应才能放心
  /// 长缓存。
  String get version => '$mtimeUs-$size';

  /// 这个文件在引擎 / CSS 里注册用的家族名：显示名 + 文件身份（规范路径、大小、mtime）
  /// 的短哈希。见 [fontEntryFamilyName]。
  String familyNameFor(String displayName) {
    final String base = normalizeFontDisplayName(displayName);
    return '$base #${_fnv1a32('$path\u0000$size\u0000$mtimeUs')}';
  }

  FontFileHealth _withProblem(FontFileProblem problem, String reason) =>
      FontFileHealth._(
        path: path,
        problem: problem,
        reason: reason,
        container: container,
        size: size,
        mtimeUs: mtimeUs,
        faceFamily: faceFamily,
        verified: true,
      );

  FontFileHealth _asVerified() => FontFileHealth._(
    path: path,
    problem: problem,
    reason: reason,
    container: container,
    size: size,
    mtimeUs: mtimeUs,
    faceFamily: faceFamily,
    verified: true,
  );

  @override
  String toString() => isOk
      ? 'FontFileHealth(ok, $path)'
      : 'FontFileHealth(${problem!.name}: $reason, $path)';

  // ── 缓存与入口 ─────────────────────────────────────────────────────────

  static final Map<String, FontFileHealth> _cache = <String, FontFileHealth>{};
  static final Map<String, Future<FontFileHealth>> _verifying =
      <String, Future<FontFileHealth>>{};

  /// 某个已缓存文件的判定**变了**（后台完整解码 / 引擎注册失败把「能用」改成「不能
  /// 用」或反之）时 +1。产出字体 CSS 的 memo 把它并进键，变了就重建。
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// 同步判定（热路径可用：一次 stat，缓存未命中时只随机读表头、表目录与几张必需小表，
  /// 几 KB，不整读文件）。
  static FontFileHealth of(String path) {
    final String canonical = p.canonicalize(path);
    final FileStat stat;
    try {
      stat = FileStat.statSync(canonical);
    } on FileSystemException catch (e) {
      return FontFileHealth._(
        path: canonical,
        problem: FontFileProblem.missing,
        reason: 'stat failed: ${e.message}',
      );
    }
    if (stat.type != FileSystemEntityType.file) {
      // 不在也记进缓存：字体库 [peek] 据此显示「文件不存在」。下次 [of] 照样先 stat，
      // 文件回来了自然重查。
      final FontFileHealth missing = FontFileHealth._(
        path: canonical,
        problem: FontFileProblem.missing,
        reason: stat.type == FileSystemEntityType.notFound
            ? 'file not found'
            : 'not a regular file',
      );
      _store(missing);
      return missing;
    }
    final int mtimeUs = stat.modified.microsecondsSinceEpoch;
    final FontFileHealth? cached = _cache[canonical];
    if (cached != null &&
        cached.size == stat.size &&
        cached.mtimeUs == mtimeUs) {
      return cached;
    }
    final FontFileHealth? fresh = _inspectFile(canonical, stat.size, mtimeUs);
    // 读文件本身失败（被独占 / 权限）是瞬时状态：不进缓存，下次再查。
    if (fresh == null) {
      return FontFileHealth._(
        path: canonical,
        problem: FontFileProblem.undecodable,
        reason: 'file could not be read',
        size: stat.size,
        mtimeUs: mtimeUs,
      );
    }
    _store(fresh);
    return fresh;
  }

  /// 只看缓存、不碰磁盘（UI 显示原因用）。
  static FontFileHealth? peek(String path) => _cache[p.canonicalize(path)];

  /// 完整判定：WOFF / WOFF2 在后台 isolate 解码并按 sfnt 校验，结果回写缓存。
  static Future<FontFileHealth> verify(String path) {
    final FontFileHealth quick = of(path);
    if (!quick.isOk || quick.verified) {
      return Future<FontFileHealth>.value(quick);
    }
    final Future<FontFileHealth>? running = _verifying[quick.path];
    if (running != null) return running;
    // whenComplete 的回调用块体：`remove` 返回的正是这个 job，表达式体会让 job 等自己。
    final Future<FontFileHealth> job = _loadVerified(quick, keepBytes: false)
        .then((({FontFileHealth health, Uint8List? sfnt}) r) => r.health)
        .whenComplete(() {
          _verifying.remove(quick.path);
        });
    _verifying[quick.path] = job;
    return job;
  }

  /// 把 [paths] 全部 [verify] 一遍（字体设置载入时预热，让同步消费端拿到完整结论）。
  static Future<void> warm(Iterable<String> paths) async {
    await Future.wait<FontFileHealth>(<Future<FontFileHealth>>[
      for (final String path in paths.toSet()) verify(path),
    ]);
  }

  /// 判定并读出引擎可加载的 sfnt 字节（WOFF / WOFF2 已解码）；不能用时 sfnt 为 null。
  /// `AppFontLoader` 用它：解码与判定只做一次。
  static Future<({FontFileHealth health, Uint8List? sfnt})> loadSfnt(
    String path,
  ) async {
    final FontFileHealth quick = of(path);
    if (!quick.isOk) return (health: quick, sfnt: null);
    return _loadVerified(quick, keepBytes: true);
  }

  /// 引擎注册（`FontLoader.load`）失败：把这个文件记成坏的，其余消费端（CSS、拦截器、
  /// 字体库徽标）随之一致地排除它。
  static void markUndecodable(FontFileHealth health, String reason) {
    final FontFileHealth? current = _cache[health.path];
    if (current == null ||
        current.size != health.size ||
        current.mtimeUs != health.mtimeUs) {
      return;
    }
    _store(current._withProblem(FontFileProblem.undecodable, reason));
  }

  @visibleForTesting
  static void resetForTesting() {
    _cache.clear();
    _verifying.clear();
  }

  static void _store(FontFileHealth next) {
    final FontFileHealth? previous = _cache[next.path];
    _cache[next.path] = next;
    if (previous != null && previous.isOk != next.isOk) revision.value++;
  }

  static Future<({FontFileHealth health, Uint8List? sfnt})> _loadVerified(
    FontFileHealth quick, {
    required bool keepBytes,
  }) async {
    final Uint8List bytes;
    try {
      bytes = await File(quick.path).readAsBytes();
    } on FileSystemException catch (e) {
      return (
        health: quick._withProblem(
          FontFileProblem.undecodable,
          'read failed: ${e.message}',
        ),
        sfnt: null,
      );
    }
    final FontContainer container = quick.container!;
    if (container == FontContainer.sfnt ||
        container == FontContainer.collection) {
      // 同步检查已经是完整检查；这里只防「判定之后、读之前文件被换掉」。
      final String? reason = checkFontBytes(bytes);
      if (reason != null) {
        final FontFileHealth bad = quick._withProblem(
          FontFileProblem.undecodable,
          reason,
        );
        if (bytes.length == quick.size) _store(bad);
        return (health: bad, sfnt: null);
      }
      return (health: quick, sfnt: keepBytes ? bytes : null);
    }
    // WOFF2 走原生 fushi_compute（CJK 字体也要几十毫秒），WOFF 是 zlib：都放后台
    // isolate，别占 UI isolate。
    final ({String? reason, Uint8List? sfnt}) decoded =
        await runIsolateWithRoots(
          () => _decodeAndCheck(bytes, container, keepBytes: keepBytes),
        );
    final FontFileHealth result = decoded.reason == null
        ? quick._asVerified()
        : quick._withProblem(FontFileProblem.undecodable, decoded.reason!);
    final FontFileHealth? current = _cache[quick.path];
    if (current != null &&
        current.size == quick.size &&
        current.mtimeUs == quick.mtimeUs) {
      _store(result);
    }
    return (health: result, sfnt: decoded.sfnt);
  }

  static ({String? reason, Uint8List? sfnt}) _decodeAndCheck(
    Uint8List bytes,
    FontContainer container, {
    required bool keepBytes,
  }) {
    final Uint8List? sfnt;
    try {
      sfnt = container == FontContainer.woff2
          ? FushiFont.instance.woff2ToSfnt(bytes)
          : FontDecoder.woffToSfnt(bytes);
    } on NativeLibraryUnavailableError {
      // fushi_compute 是硬依赖：加载不了是部署缺陷，不并进「这份字体坏了」。
      rethrow;
    } catch (e) {
      return (reason: '${container.name} decode failed: $e', sfnt: null);
    }
    if (sfnt == null) {
      return (reason: '${container.name} decode failed', sfnt: null);
    }
    final String? reason = checkFontBytes(sfnt);
    if (reason != null) {
      return (reason: 'decoded ${container.name}: $reason', sfnt: null);
    }
    return (reason: null, sfnt: keepBytes ? sfnt : null);
  }

  /// 读文件判定；读本身失败返回 null（调用方不缓存）。
  static FontFileHealth? _inspectFile(String path, int size, int mtimeUs) {
    FontFileHealth result({
      FontFileProblem? problem,
      String? reason,
      FontContainer? container,
      String? faceFamily,
      bool verified = false,
    }) => FontFileHealth._(
      path: path,
      problem: problem,
      reason: reason,
      container: container,
      size: size,
      mtimeUs: mtimeUs,
      faceFamily: faceFamily,
      verified: verified,
    );

    if (!kFontFileExtensions.contains(p.extension(path).toLowerCase())) {
      return result(
        problem: FontFileProblem.unsupportedFormat,
        reason: 'unsupported file extension',
        verified: true,
      );
    }
    if (size <= 0) {
      return result(
        problem: FontFileProblem.undecodable,
        reason: 'empty file',
        verified: true,
      );
    }
    RandomAccessFile? raf;
    try {
      raf = File(path).openSync();
      final _FileSource source = _FileSource(raf, size);
      final ByteData? head = source.view(0, 4);
      final FontContainer? container = head == null
          ? null
          : fontContainerOfSignature(head.getUint32(0));
      if (container == null) {
        return result(
          problem: FontFileProblem.unsupportedFormat,
          reason: 'not a font file',
          verified: true,
        );
      }
      final String? reason = _checkContainer(source, container);
      if (reason != null) {
        return result(
          problem: FontFileProblem.undecodable,
          reason: reason,
          container: container,
          verified: true,
        );
      }
      return result(
        container: container,
        faceFamily: container == FontContainer.woff2
            ? null
            : readFontFamilyNameSync(path),
        verified:
            container == FontContainer.sfnt ||
            container == FontContainer.collection,
      );
    } on FileSystemException {
      return null;
    } finally {
      raf?.closeSync();
    }
  }
}

/// 导入 / 下载落地时 [FontFileHealth] 判定不能用的字体文件：不进字体库（BUG-6230）。
///
/// [fileName] 是用户看到的文件名（选的文件 / 包内条目 / 下载 URL 的末段）；界面按
/// [problem] 显示本地化原因，[reason] 只进日志。
final class FontFileRejectedException implements Exception {
  const FontFileRejectedException({
    required this.fileName,
    required this.problem,
    this.reason,
  });

  final String fileName;
  final FontFileProblem problem;
  final String? reason;

  @override
  String toString() =>
      'FontFileRejectedException($fileName: ${problem.name}'
      '${reason == null ? '' : ', $reason'})';
}

/// 字体库接受的文件扩展名（小写带点）。
const Set<String> kFontFileExtensions = <String>{
  '.ttf',
  '.otf',
  '.ttc',
  '.woff',
  '.woff2',
};

/// 字体库条目显示名 → 规范形态（下划线当空格、去首尾空白）。所有「按名字」的比较与
/// 系统字体的家族名都用它。
String normalizeFontDisplayName(String name) =>
    name.replaceAll('_', ' ').trim();

/// 字体库条目在 Flutter 引擎（`FontLoader`）与 WebView CSS 里注册 / 声明用的家族名——
/// **唯一**的派生函数（BUG-6231）。
///
/// - 系统字体（[file] 为 null）：平台按家族名解析，只能用显示名。
/// - 导入文件：显示名 + 文件身份短哈希（[FontFileHealth.familyNameFor]）。显示名只是
///   给人看的标签，可以重名：删掉再导入同名的另一个文件、两个 `name` 表家族相同的字体、
///   按 URL 下载时选了已有的名字……`FontLoader` 不能卸载家族，以显示名为键时第二个
///   文件被当成「已注册」直接跳过，界面一直画第一个文件的字形；CSS 里两个不相干的文件
///   被合成一个家族，Chromium 混着取字形。
///
/// 显示名为空时返回 null。
String? fontEntryFamilyName({
  required String name,
  required FontFileHealth? file,
}) {
  final String base = normalizeFontDisplayName(name);
  if (base.isEmpty) return null;
  return file == null ? base : file.familyNameFor(base);
}

/// 文件头 4 字节 → 容器格式；不是字体返回 null。
FontContainer? fontContainerOfSignature(int signature) => switch (signature) {
  0x00010000 || _tagOtto || _tagTrue => FontContainer.sfnt,
  _tagTtcf => FontContainer.collection,
  _tagWoff => FontContainer.woff,
  _tagWoff2 => FontContainer.woff2,
  _ => null,
};

/// 内存里的字体字节的结构检查（sfnt / TTC 完整检查；WOFF / WOFF2 只查容器头与表目录）。
/// 能用返回 null，否则返回原因。
String? checkFontBytes(Uint8List bytes) {
  final _MemorySource source = _MemorySource(bytes);
  final ByteData? head = source.view(0, 4);
  final FontContainer? container = head == null
      ? null
      : fontContainerOfSignature(head.getUint32(0));
  if (container == null) return 'not a font file';
  return _checkContainer(source, container);
}

// ── 结构检查（按 Chromium OTS 的拒绝条件） ───────────────────────────────

const int _tagOtto = 0x4F54544F; // 'OTTO'
const int _tagTrue = 0x74727565; // 'true'
const int _tagTtcf = 0x74746366; // 'ttcf'
const int _tagWoff = 0x774F4646; // 'wOFF'
const int _tagWoff2 = 0x774F4632; // 'wOF2'

const int _tagCmap = 0x636D6170;
const int _tagHead = 0x68656164;
const int _tagHhea = 0x68686561;
const int _tagHmtx = 0x686D7478;
const int _tagMaxp = 0x6D617870;
const int _tagName = 0x6E616D65;
const int _tagOs2 = 0x4F532F32;
const int _tagPost = 0x706F7374;
const int _tagGlyf = 0x676C7966;
const int _tagLoca = 0x6C6F6361;
const int _tagCff = 0x43464620;
const int _tagCff2 = 0x43464632;
const int _tagCbdt = 0x43424454;
const int _tagCblc = 0x43424C43;
const int _tagEbdt = 0x45424454;
const int _tagEblc = 0x45424C43;

/// OTS 的必需表（`supported_tables` 里 required = true 的那些）。
const List<int> _requiredTables = <int>[
  _tagMaxp,
  _tagHead,
  _tagOs2,
  _tagCmap,
  _tagHhea,
  _tagHmtx,
  _tagName,
  _tagPost,
];

/// WOFF2 表目录的已知 tag 索引（WOFF2 规范 Table 1）。
const List<int> _woff2KnownTags = <int>[
  _tagCmap, _tagHead, _tagHhea, _tagHmtx, _tagMaxp, _tagName, _tagOs2, //
  _tagPost, 0x63767420, 0x6670676D, _tagGlyf, _tagLoca, 0x70726570, //
  _tagCff, 0x564F5247, _tagEbdt, _tagEblc, 0x67617370, 0x68646D78, //
  0x6B65726E, 0x4C545348, 0x50434C54, 0x56444D58, 0x76686561, 0x766D7478, //
  0x42415345, 0x47444546, 0x47504F53, 0x47535542, 0x45425343, 0x4A535446, //
  0x4D415448, _tagCbdt, _tagCblc, 0x434F4C52, 0x4350414C, 0x53564720, //
  0x73626978, 0x61636E74, 0x61766172, 0x62646174, 0x626C6F63, 0x62736C6E, //
  0x63766172, 0x66647363, 0x66656174, 0x666D7478, 0x66766172, 0x67766172, //
  0x68737479, 0x6A757374, 0x6C636172, 0x6D6F7274, 0x6D6F7278, 0x6F706264, //
  0x70726F70, 0x7472616B, 0x5A617066, 0x53696C66, 0x476C6174, 0x476C6F63, //
  0x46656174, 0x53696C6C, //
];

String _tagName4(int tag) => String.fromCharCodes(<int>[
  (tag >> 24) & 0xFF,
  (tag >> 16) & 0xFF,
  (tag >> 8) & 0xFF,
  tag & 0xFF,
]);

/// 随机读的字节源：文件（只读用到的片段）或内存。
abstract interface class _ByteSource {
  int get length;

  /// [offset, offset+len) 整段在源内时返回视图，否则 null。
  ByteData? view(int offset, int len);
}

final class _MemorySource implements _ByteSource {
  _MemorySource(this.bytes);

  final Uint8List bytes;

  @override
  int get length => bytes.length;

  @override
  ByteData? view(int offset, int len) {
    if (offset < 0 || len < 0 || offset + len > bytes.length) return null;
    return ByteData.sublistView(bytes, offset, offset + len);
  }
}

final class _FileSource implements _ByteSource {
  _FileSource(this.raf, this.length);

  final RandomAccessFile raf;

  @override
  final int length;

  @override
  ByteData? view(int offset, int len) {
    if (offset < 0 || len < 0 || offset + len > length) return null;
    raf.setPositionSync(offset);
    final Uint8List data = raf.readSync(len);
    if (data.length < len) return null;
    return ByteData.sublistView(data);
  }
}

String? _checkContainer(_ByteSource source, FontContainer container) =>
    switch (container) {
      FontContainer.sfnt => _checkSfnt(source, 0),
      FontContainer.collection => _checkCollection(source),
      FontContainer.woff => _checkWoff(source),
      FontContainer.woff2 => _checkWoff2(source),
    };

String? _checkCollection(_ByteSource s) {
  final ByteData? h = s.view(0, 12);
  if (h == null) return 'truncated TTC header';
  final int version = h.getUint32(4);
  if (version != 0x00010000 && version != 0x00020000) {
    return 'invalid TTC version';
  }
  final int numFonts = h.getUint32(8);
  if (numFonts < 1 || numFonts > 0x10000) return 'invalid TTC font count';
  final ByteData? offsets = s.view(12, numFonts * 4);
  if (offsets == null) return 'truncated TTC offset table';
  for (int i = 0; i < numFonts; i++) {
    final String? reason = _checkSfnt(s, offsets.getUint32(i * 4));
    if (reason != null) return 'TTC face $i: $reason';
  }
  return null;
}

/// 一张 sfnt 字面（[at] 是表目录在源内的偏移；表偏移相对整个源）。
String? _checkSfnt(_ByteSource s, int at) {
  final ByteData? h = s.view(at, 12);
  if (h == null) return 'truncated sfnt header';
  final int version = h.getUint32(0);
  if (version != 0x00010000 && version != _tagOtto && version != _tagTrue) {
    return 'invalid sfnt version';
  }
  final int numTables = h.getUint16(4);
  if (numTables < 1 || numTables >= 4096) return 'invalid table count';
  final ByteData? dir = s.view(at + 12, numTables * 16);
  if (dir == null) return 'truncated table directory';

  final Map<int, (int, int)> tables = <int, (int, int)>{};
  final List<(int, int)> ranges = <(int, int)>[];
  for (int i = 0; i < numTables; i++) {
    final int rec = i * 16;
    final int tag = dir.getUint32(rec);
    final int offset = dir.getUint32(rec + 8);
    final int length = dir.getUint32(rec + 12);
    final String name = _tagName4(tag);
    if (offset >= s.length) return 'table $name offset beyond end of file';
    if (length == 0) return 'zero-length table $name';
    if (offset + length > s.length) return 'table $name overruns end of file';
    if (offset & 3 != 0) return 'misaligned table $name';
    // 重复 tag：OTS 只对「目录没按 tag 排序」记警告（ots.cc ProcessGeneric），按 tag
    // 建表时后一条覆盖前一条；真正拒的是下面的区间重叠（同一区间的重复条目算重叠）。
    ranges.add((offset, length));
    tables[tag] = (offset, length);
  }
  ranges.sort(((int, int) a, (int, int) b) => a.$1.compareTo(b.$1));
  for (int i = 1; i < ranges.length; i++) {
    if (ranges[i].$1 < ranges[i - 1].$1 + ranges[i - 1].$2) {
      return 'overlapping tables';
    }
  }
  return _checkRequiredTags(tables.keys.toSet()) ?? _checkCoreTables(s, tables);
}

String? _checkRequiredTags(Set<int> tags) {
  for (final int tag in _requiredTables) {
    if (!tags.contains(tag)) return 'missing required table ${_tagName4(tag)}';
  }
  final bool outlines =
      (tags.contains(_tagGlyf) && tags.contains(_tagLoca)) ||
      tags.contains(_tagCff) ||
      tags.contains(_tagCff2) ||
      (tags.contains(_tagCbdt) && tags.contains(_tagCblc)) ||
      (tags.contains(_tagEbdt) && tags.contains(_tagEblc));
  return outlines ? null : 'no glyph data table';
}

/// 必需小表的长度与互相引用的计数（OTS 解析这几张表时的拒绝条件）。
String? _checkCoreTables(_ByteSource s, Map<int, (int, int)> tables) {
  ByteData? table(int tag, int minLength) {
    final (int, int) loc = tables[tag]!;
    if (loc.$2 < minLength) return null;
    return s.view(loc.$1, minLength);
  }

  final ByteData? head = table(_tagHead, 54);
  if (head == null || head.getUint32(12) != 0x5F0F3CF5) {
    return 'invalid head table';
  }
  final ByteData? hhea = table(_tagHhea, 36);
  if (hhea == null) return 'hhea table too short';
  final ByteData? maxp = table(_tagMaxp, 6);
  if (maxp == null) return 'maxp table too short';
  final int numGlyphs = maxp.getUint16(4);
  if (numGlyphs == 0) return 'font has no glyphs';
  final int numHMetrics = hhea.getUint16(34);
  if (numHMetrics == 0 || numHMetrics > numGlyphs) {
    return 'invalid hhea.numberOfHMetrics';
  }
  final int hmtxNeeded = 4 * numHMetrics + 2 * (numGlyphs - numHMetrics);
  if (tables[_tagHmtx]!.$2 < hmtxNeeded) return 'hmtx table too short';

  final bool cff = tables.containsKey(_tagCff) || tables.containsKey(_tagCff2);
  if (!cff && tables.containsKey(_tagGlyf) && tables.containsKey(_tagLoca)) {
    // OTS maxp.cc：0.5 版只有 numGlyphs；其余任何版本号（含非 1.0 的怪版本，OTS 只记
    // 警告）都按 1.0 读 13 个字段，读满 32 字节即 version_1。glyf 字体要求 version_1
    // （ots.cc「wrong maxp version for glyph data」）。
    if (maxp.getUint32(0) == 0x00005000 || tables[_tagMaxp]!.$2 < 32) {
      return 'maxp version does not match glyf outlines';
    }
    final int locaFormat = head.getInt16(50);
    final int entrySize = switch (locaFormat) {
      0 => 2,
      1 => 4,
      _ => 0,
    };
    if (entrySize == 0) return 'invalid head.indexToLocFormat';
    if (tables[_tagLoca]!.$2 < (numGlyphs + 1) * entrySize) {
      return 'loca table too short';
    }
  }

  // OTS os2.cc：任何版本都要读到 usWinDescent（78 字节）才算读完基本字段，Apple 旧规范
  // 的 68 字节 0 版 OS/2 在 OTS 里同样被拒（「Error reading more basic table fields」）。
  if (tables[_tagOs2]!.$2 < 78) return 'OS/2 table too short';
  // OTS post.cc：版本号 + 28 字节头（italicAngle … maxMemType1）。
  if (tables[_tagPost]!.$2 < 32) return 'post table too short';

  final (int, int) cmapLoc = tables[_tagCmap]!;
  final ByteData? cmapHead = table(_tagCmap, 4);
  if (cmapHead == null) return 'cmap table too short';
  final int subtables = cmapHead.getUint16(2);
  if (subtables == 0) return 'cmap has no subtables';
  if (4 + subtables * 8 > cmapLoc.$2) return 'cmap records overrun table';
  final ByteData? records = s.view(cmapLoc.$1 + 4, subtables * 8);
  if (records == null) return 'cmap records overrun table';
  for (int i = 0; i < subtables; i++) {
    if (records.getUint32(i * 8 + 4) + 2 > cmapLoc.$2) {
      return 'cmap subtable outside table';
    }
  }

  final (int, int) nameLoc = tables[_tagName]!;
  final ByteData? nameHead = table(_tagName, 6);
  if (nameHead == null) return 'name table too short';
  if (6 + nameHead.getUint16(2) * 12 > nameLoc.$2) {
    return 'name records overrun table';
  }
  return null;
}

String? _checkWoff(_ByteSource s) {
  final ByteData? h = s.view(0, 44);
  if (h == null) return 'truncated WOFF header';
  if (h.getUint32(8) != s.length) return 'WOFF length mismatch';
  // OTS ProcessWOFF 只拒 0 张表（sfnt 的 4096 上限不适用于 WOFF）。
  final int numTables = h.getUint16(12);
  if (numTables < 1) return 'invalid table count';
  if (h.getUint16(14) != 0) return 'invalid WOFF reserved field';
  final ByteData? dir = s.view(44, numTables * 20);
  if (dir == null) return 'truncated WOFF table directory';
  final Set<int> tags = <int>{};
  for (int i = 0; i < numTables; i++) {
    final int rec = i * 20;
    final int tag = dir.getUint32(rec);
    final int offset = dir.getUint32(rec + 4);
    final int compLength = dir.getUint32(rec + 8);
    final int origLength = dir.getUint32(rec + 12);
    final String name = _tagName4(tag);
    if (compLength == 0 || origLength == 0) return 'zero-length table $name';
    if (compLength > origLength) return 'table $name has invalid lengths';
    if (offset + compLength > s.length) {
      return 'table $name overruns end of file';
    }
    if (offset & 3 != 0) return 'misaligned table $name';
    tags.add(tag);
  }
  return _checkRequiredTags(tags);
}

String? _checkWoff2(_ByteSource s) {
  final ByteData? h = s.view(0, 48);
  if (h == null) return 'truncated WOFF2 header';
  if (h.getUint32(8) != s.length) return 'WOFF2 length mismatch';
  final int flavor = h.getUint32(4);
  // woff2_dec.cc ReadWOFF2Header：只拒 0 张表，reserved 字段不读（跳过），与 WOFF 1
  // 不同。
  final int numTables = h.getUint16(12);
  if (numTables < 1) return 'invalid table count';
  final int totalCompressed = h.getUint32(20);
  if (totalCompressed == 0) return 'empty WOFF2 compressed stream';

  int cursor = 48;
  int? byte() {
    final ByteData? b = s.view(cursor, 1);
    if (b == null) return null;
    cursor++;
    return b.getUint8(0);
  }

  int? base128() {
    int value = 0;
    for (int i = 0; i < 5; i++) {
      final int? b = byte();
      if (b == null) return null;
      if (i == 0 && b == 0x80) return null; // 不允许前导零
      if (value & 0xFE000000 != 0) return null; // 溢出 32 位
      value = (value << 7) | (b & 0x7F);
      if (b & 0x80 == 0) return value;
    }
    return null;
  }

  final Set<int> tags = <int>{};
  for (int i = 0; i < numTables; i++) {
    final int? flags = byte();
    if (flags == null) return 'truncated WOFF2 table directory';
    final int tagIndex = flags & 0x3F;
    final int tag;
    if (tagIndex == 63) {
      final ByteData? explicit = s.view(cursor, 4);
      if (explicit == null) return 'truncated WOFF2 table directory';
      cursor += 4;
      tag = explicit.getUint32(0);
    } else {
      if (tagIndex >= _woff2KnownTags.length) return 'invalid WOFF2 table tag';
      tag = _woff2KnownTags[tagIndex];
    }
    final int transform = (flags >> 6) & 0x3;
    final int? origLength = base128();
    if (origLength == null) return 'invalid WOFF2 table length';
    final bool transformed = (tag == _tagGlyf || tag == _tagLoca)
        ? transform == 0
        : transform != 0;
    if (transformed && base128() == null) {
      return 'invalid WOFF2 transform length';
    }
    tags.add(tag);
  }
  if (flavor == _tagTtcf) {
    // 集合目录（每张子字体的表索引）跟在表目录后面；交给完整解码判定。
    return null;
  }
  if (cursor + totalCompressed > s.length) {
    return 'WOFF2 compressed stream overruns file';
  }
  return _checkRequiredTags(tags);
}

String _fnv1a32(String input) {
  int hash = 0x811C9DC5;
  for (final int unit in input.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}
