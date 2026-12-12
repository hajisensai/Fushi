import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:fushi_ffi_view/fushi_ffi_view.dart';

import '../fushi_compute_library.dart';
import '../native_scratch.dart';
import 'chapter_text_map.dart';

typedef _ChapterC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Uint32,
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _ChapterDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _CssC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Uint32,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _CssDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );

/// 阅读器章节 HTML / 书内 CSS 下发前清洗链的原生实现
/// （`native/fushi_compute/src/parse/sanitize.rs` 的 `ffc_parse_sanitize_chapter` /
/// `ffc_parse_sanitize_css`）。
///
/// 这是该清洗链**唯一**的运行时实现：没有 Dart 回退。原生库或符号缺失时 [instance]
/// 抛 [NativeLibraryUnavailableError]。
///
/// 输入是磁盘上的原始字节（宽松 UTF-8 解码在原生侧做，规则同 Dart
/// `utf8.decode(allowMalformed: true)`），输出是最终下发给 WebView 的 UTF-8 字节；整条链只跨
/// 一次 FFI 边界。每个 isolate 各持一份实例。
final class ReaderSanitizeNative implements Finalizable {
  ReaderSanitizeNative._(this._chapter, this._css, this._freeBytes);

  /// 自闭合非 void 元素展开成成对标签（BUG-079 / BUG-737）。
  static const int stepXhtml = 1;

  /// 去掉正文 `<img>` 的 `loading` 属性（连原书自带的 lazy 一起），插图一律 eager。
  static const int stepStripImageLoading = 2;

  /// 合并前导插图插到 `<body…>` 之后（插图串为空时是空操作）。
  static const int stepBodyImages = 4;

  /// 阅读器 head 注入（`<head…>` 后 / `</head>` 前）。
  static const int stepReaderHead = 8;

  /// 下发 HTML 文档时保留已有 doctype，缺失则补 HTML5 声明。
  static const int stepDocument = 0x10;

  /// 输入是 Dart `String` 编出来的 UTF-8（已解码文本）而不是磁盘字节：开头的 U+FEFF 是
  /// 正文的一部分、不当 BOM 去掉（磁盘字节按 `utf8.decode` 的规则去掉开头一个 BOM）。
  static const int inputIsText = 0x100;

  /// 同一次调用里再从**输出的** HTML 生成 [ChapterTextMap]（与下发给 WebView 的 DOM 同源）。
  /// 只由 [chapterHtml] 的 `withTextMap` 置上，调用方不直接传。
  static const int _wantTextMap = 0x200;

  final NativeFn<_ChapterDart> _chapter;
  final NativeFn<_CssDart> _css;
  final void Function(Pointer<Uint8>, int) _freeBytes;

  /// 固定输出槽：outPtr（指针）+ outLen（size_t）+ mapPtr（指针）+ mapLen（size_t）。
  final NativeScratch _slots = NativeScratch.fixed(32);
  Pointer<Pointer<Uint8>> get _outPtr => _slots.pointer.cast<Pointer<Uint8>>();
  Pointer<Size> get _outLen => (_slots.pointer + 8).cast<Size>();
  Pointer<Pointer<Uint8>> get _mapPtr =>
      (_slots.pointer + 16).cast<Pointer<Uint8>>();
  Pointer<Size> get _mapLen => (_slots.pointer + 24).cast<Size>();

  static ReaderSanitizeNative? _instance;

  /// 本 isolate 的实例（首次访问时加载并 lookup 符号）。
  static ReaderSanitizeNative get instance => _instance ??= _load();

  static ReaderSanitizeNative _load() {
    final FushiCompute compute = FushiCompute.require();
    // 符号经 NativeFn 声明（名字写成字面量）：`tool/native_crates.py` 从这些声明派生产物必须导出的符号集。
    try {
      return ReaderSanitizeNative._(
        NativeFn(
          'ffc_parse_sanitize_chapter',
          (String s) => compute.library.lookupFunction<_ChapterC, _ChapterDart>(
            s,
            isLeaf: true,
          ),
        ),
        NativeFn(
          'ffc_parse_sanitize_css',
          (String s) =>
              compute.library.lookupFunction<_CssC, _CssDart>(s, isLeaf: true),
        ),
        compute.freeBytes,
      );
    } on ArgumentError catch (e) {
      throw compute.missingSymbols('parse', e.message ?? e);
    }
  }

  /// 复用的原生输入暂存区（FFI 不能借用 Dart 堆上的 `Uint8List`：`.address` 只对
  /// `@Native` 叶子函数可用，本库走 `DynamicLibrary`）。按需倍增，随 isolate 存活、退出时由
  /// [NativeScratch] 的 finalizer 释放。
  final NativeScratch _scratch = NativeScratch();

  Pointer<Uint8> _reserve(int length) => _scratch.reserve(length);

  /// 章节 HTML 链：按 [steps]（`step*` 位或，可另或上 [inputIsText]）依次处理 [input]。
  /// [images] / [headStart] / [headEnd] 是已编码的 UTF-8 串。`</head>` 早于 `<head…>` 结束时
  /// 抛 [FormatException]。四段输入一次拷进同一块暂存区再过界。
  ///
  /// [withTextMap] 为 true 时同一次调用里再从输出 HTML 建 [ChapterTextMap]（输出解析不了——
  /// `package:html` 会抛异常的输入——时为 null）；为 false 时 `textMap` 恒为 null。
  ({Uint8List html, ChapterTextMap? textMap}) chapterHtml(
    Uint8List input, {
    required int steps,
    Uint8List? images,
    Uint8List? headStart,
    Uint8List? headEnd,
    bool withTextMap = false,
  }) {
    final int imagesLen = images?.length ?? 0;
    final int headStartLen = headStart?.length ?? 0;
    final int headEndLen = headEnd?.length ?? 0;
    final int imagesAt = input.length;
    final int headStartAt = imagesAt + imagesLen;
    final int headEndAt = headStartAt + headStartLen;
    final int total = headEndAt + headEndLen;
    final Pointer<Uint8> base = _reserve(total);
    final Uint8List view = base.asTypedListOutOfLine(total);
    view.setRange(0, imagesAt, input);
    if (images != null) view.setRange(imagesAt, headStartAt, images);
    if (headStart != null) view.setRange(headStartAt, headEndAt, headStart);
    if (headEnd != null) view.setRange(headEndAt, total, headEnd);
    final NativeCallException? failed = FushiCompute.require().calls.failure(
      _chapter,
      (f) => f(
        base,
        input.length,
        withTextMap ? steps | _wantTextMap : steps,
        base + imagesAt,
        imagesLen,
        base + headStartAt,
        headStartLen,
        base + headEndAt,
        headEndLen,
        _outPtr,
        _outLen,
        _mapPtr,
        _mapLen,
      ),
    );
    if (failed != null) {
      // 原生侧返回 `badInput`：`</head>` 出现在 `<head…>` 结束之前。章节 HTML 来自书文件（运行期
      // 数据），按输入被拒收抛 [FormatException]（带上原生给的原因）。
      if (failed is NativeInputRejected) {
        throw FormatException(
          failed.explain('</head> precedes the end of the <head> open tag'),
        );
      }
      throw failed;
    }
    // 两块原生缓冲先都拷进 Dart（[_takeBytes] 在 finally 里释放），再解码映射表：解码抛异常
    // 时 HTML 缓冲也已释放，不泄漏。
    final Uint8List html = _takeBytes(_outPtr, _outLen);
    final Uint8List? textMapBytes = withTextMap && _mapLen.value != 0
        ? _takeBytes(_mapPtr, _mapLen)
        : null;
    return (
      html: html,
      textMap: textMapBytes == null
          ? null
          : ChapterTextMap.decode(textMapBytes),
    );
  }

  /// 一章的 [ChapterTextMap]，章节还没下发过时用（有声书跨章换算、TTS 朗读计划、后台
  /// 重定位、字幕书正文重建时的锚点迁移）。[chapterHtml] 是已解码的章节文本，和下发链一样
  /// 先处理文档声明及 XHTML 自闭合展开，再建表。其余几步不产生文本节点，
  /// 映射表与下发出去的那份逐项相同（Rust 侧 `text_map_comes_from_the_served_html` 钉住）。
  /// 输出解析不了时返回 null。app 的 `ReaderResourceSanitizer.chapterTextMap` 委托这里，
  /// 引擎（无 Flutter）直接调本方法，口径只有这一份。
  ChapterTextMap? chapterTextMapOfText(String chapterHtml) => this
      .chapterHtml(
        chapterHtml.isEmpty ? Uint8List(0) : utf8.encode(chapterHtml),
        steps: stepXhtml | stepDocument | inputIsText,
        withTextMap: true,
      )
      .textMap;

  /// 书内 CSS 链：宽松解码后改写 `-epub-*` 前缀属性。[flags] 只认 [inputIsText]。
  Uint8List css(Uint8List input, {int flags = 0}) {
    final Pointer<Uint8> base = _reserve(input.length);
    base.asTypedListOutOfLine(input.length).setAll(0, input);
    FushiCompute.require().calls.check(
      _css,
      (f) => f(base, input.length, flags, _outPtr, _outLen),
    );
    return _takeBytes(_outPtr, _outLen);
  }

  Uint8List _takeBytes(Pointer<Pointer<Uint8>> slot, Pointer<Size> lenSlot) {
    final Pointer<Uint8> ptr = slot.value;
    final int len = lenSlot.value;
    try {
      return Uint8List.fromList(ptr.asTypedListOutOfLine(len));
    } finally {
      _freeBytes(ptr, len);
    }
  }
}
