/// `manga.json` 的字节级读写：不把整卷拆成对象图。
///
/// 几百页的卷有几 MB。后台 isolate 与 UI isolate 同属一个 isolate 组、共用一个堆：整份
/// `jsonDecode` / `jsonEncode` 造出的几十万个短命对象会逼出整组停顿的回收，UI 照样卡
/// 十几到几十毫秒，把活挪进后台并不能躲开。所以这里只扫字节、记下每一页在文件里的
/// 起止，要用的页才解码，没动的页原字节写回；整卷要解码 / 编码时也是一页一页来，临时
/// 对象当页就死。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha1;
import 'package:fushi_core/fushi_core.dart' show parseUntrusted;

import 'package:fushi_engine/media/manga/mokuro_payload.dart';

final Converter<List<int>, Object?> _decoder = utf8.decoder.fuse(json.decoder);
final JsonUtf8Encoder _encoder = JsonUtf8Encoder();

/// `manga.json` 里的一页：原字节加上不解码就能知道的几项。
final class MangaJsonPage {
  const MangaJsonPage._(
    this.bytes, {
    required this.url,
    required this.hasBlocks,
    required this.hasPdfTextLayer,
  });

  factory MangaJsonPage.encode(MokuroImage page) => MangaJsonPage._(
    Uint8List.fromList(_encoder.convert(mangaPageToJson(page))),
    url: normalizeMangaUrl(page.url),
    hasBlocks: page.blocks.isNotEmpty,
    hasPdfTextLayer: page.blocks.any((MokuroBlock b) => b.pdfTextLayer),
  );

  /// 已经是文件写法的一页（[mangaPageSignature]）。
  factory MangaJsonPage.ofSignature(String signature) =>
      MangaJsonDocument.scan(utf8.encode('{"pages":[$signature]}')).rawPage(0);

  final Uint8List bytes;
  final String url;
  final bool hasBlocks;
  final bool hasPdfTextLayer;
}

/// 一页的内容签名 = 它在 `manga.json` 里的文本（url + 尺寸 + 全部块）：判断「盘上这页
/// 是不是我们手里那份」。字符串在 isolate 之间传引用不拷贝，也直接当待写内容用。
String mangaPageSignature(MokuroImage page) =>
    jsonEncode(mangaPageToJson(page));

/// [mangaPageSignature] 的反向：从一页的签名读回那一页。
MokuroImage mangaPageOfSignature(String signature) =>
    MangaJsonDocument.scan(utf8.encode('{"pages":[$signature]}')).page(0);

/// 一页内容的短指纹（[mangaPageSignature] 的摘要）：操作把它交给调用方，提交时带回来核对
/// 「我看的还是这一版」。
String mangaPageRevision(MokuroImage page) => sha1
    .convert(utf8.encode(mangaPageSignature(page)))
    .toString()
    .substring(0, 16);

/// 一份 `manga.json`（UTF-8 字节）与它的页索引。
final class MangaJsonDocument {
  MangaJsonDocument._(
    this.bytes, {
    required Uint32List starts,
    required Uint32List ends,
    required this.urls,
    required Uint8List flags,
    required this.ocr,
    required this.pdfTextLayerVersion,
  }) : _starts = starts,
       _ends = ends,
       _flags = flags;

  /// 扫一遍 [bytes]。顶层 / 页表 / 页对象这三层的语法不对时抛 [FormatException]；页里
  /// 更深的内容到解码那一页时才验。顶层不是对象、`pages` 不是数组都按「没有页」处理，
  /// 与 [parseMangaJson] 相同。
  factory MangaJsonDocument.scan(Uint8List bytes) =>
      _Scanner(bytes, urlKey: 'url').document();

  /// 外部 mokuro CLI 的 `.mokuro`（[parseMokuro] 的口径）转成 `manga.json`，逐页转。
  factory MangaJsonDocument.fromMokuro(Uint8List bytes) {
    final MangaJsonDocument source = _Scanner(
      bytes,
      urlKey: 'img_path',
    ).document();
    return MangaJsonDocument.build(
      ocr: null,
      pdfTextLayerVersion: null,
      pages: <MangaJsonPage>[
        for (int i = 0; i < source.pageCount; i++)
          MangaJsonPage.encode(source._decode(i, mokuroPageFromJson)),
      ],
    );
  }

  /// 由各页拼出整份，写法与 `jsonEncode(mangaPayloadToJson(…))` 逐字节相同。
  factory MangaJsonDocument.build({
    required MangaOcrMetadata? ocr,
    required int? pdfTextLayerVersion,
    required List<MangaJsonPage> pages,
  }) {
    final List<int> empty = _encoder.convert(
      mangaPayloadToJson(
        MokuroPayload(
          images: const <MokuroImage>[],
          ocr: ocr,
          pdfTextLayerVersion: pdfTextLayerVersion,
        ),
      ),
    );
    // 空页表的写法以 `"pages":[]}` 结尾：各页插进方括号之间。
    final int head = empty.length - 2;
    int length = empty.length + (pages.isEmpty ? 0 : pages.length - 1);
    for (final MangaJsonPage page in pages) {
      length += page.bytes.length;
    }
    final Uint8List out = Uint8List(length)..setRange(0, head, empty);
    final Uint32List starts = Uint32List(pages.length);
    final Uint32List ends = Uint32List(pages.length);
    final Uint8List flags = Uint8List(pages.length);
    int at = head;
    for (int i = 0; i < pages.length; i++) {
      final MangaJsonPage page = pages[i];
      if (i > 0) out[at++] = _comma;
      starts[i] = at;
      out.setRange(at, at += page.bytes.length, page.bytes);
      ends[i] = at;
      flags[i] =
          (page.hasBlocks ? _hasBlocksFlag : 0) |
          (page.hasPdfTextLayer ? _pdfTextLayerFlag : 0);
    }
    out.setRange(at, length, empty, head);
    return MangaJsonDocument._(
      out,
      starts: starts,
      ends: ends,
      urls: <String>[for (final MangaJsonPage page in pages) page.url],
      flags: flags,
      ocr: ocr,
      pdfTextLayerVersion: pdfTextLayerVersion,
    );
  }

  /// 整份文件内容。
  final Uint8List bytes;

  /// 各页的 url（已归一，与 [MokuroImage.url] 相同）。
  final List<String> urls;
  final MangaOcrMetadata? ocr;
  final int? pdfTextLayerVersion;
  final Uint32List _starts;
  final Uint32List _ends;
  final Uint8List _flags;

  int get pageCount => urls.length;

  /// 第 [index] 页有没有文字块。
  bool hasBlocks(int index) => _flags[index] & _hasBlocksFlag != 0;

  /// 每一页都有文字块（没有页时为 false）。
  bool get everyPageHasBlocks =>
      pageCount > 0 && _flags.every((int flags) => flags & _hasBlocksFlag != 0);

  /// 第 [index] 页有没有来自 PDF 文字层的块。
  bool hasPdfTextLayer(int index) => _flags[index] & _pdfTextLayerFlag != 0;

  MangaJsonPage rawPage(int index) => MangaJsonPage._(
    Uint8List.sublistView(bytes, _starts[index], _ends[index]),
    url: urls[index],
    hasBlocks: hasBlocks(index),
    hasPdfTextLayer: hasPdfTextLayer(index),
  );

  /// 解码第 [index] 页。
  MokuroImage page(int index) => _decode(index, mangaPageFromJson);

  MokuroImage _decode(
    int index,
    MokuroImage Function(Map<dynamic, dynamic> raw) page,
  ) => parseUntrusted(
    'manga.json',
    _decoder.convert(
      Uint8List.sublistView(bytes, _starts[index], _ends[index]),
    ),
    (Object? decoded) => page(decoded! as Map<dynamic, dynamic>),
  );

  /// 整卷对象（逐页解码）。
  MokuroPayload toPayload() => MokuroPayload(
    images: <MokuroImage>[for (int i = 0; i < pageCount; i++) page(i)],
    ocr: ocr,
    pdfTextLayerVersion: pdfTextLayerVersion,
  );

  /// 把 [replacements]（页序号 → 新的一页）换进去后的整份字节；其余部分逐字节不动。
  Uint8List bytesWithPages(Map<int, MangaJsonPage> replacements) {
    final List<int> order = replacements.keys.toList()..sort();
    final BytesBuilder out = BytesBuilder(copy: false);
    int from = 0;
    for (final int index in order) {
      out
        ..add(Uint8List.sublistView(bytes, from, _starts[index]))
        ..add(replacements[index]!.bytes);
      from = _ends[index];
    }
    out.add(Uint8List.sublistView(bytes, from));
    return out.takeBytes();
  }
}

const int _hasBlocksFlag = 1;
const int _pdfTextLayerFlag = 2;

const int _quote = 0x22;
const int _backslash = 0x5C;
const int _comma = 0x2C;
const int _colon = 0x3A;
const int _openBrace = 0x7B;
const int _closeBrace = 0x7D;
const int _openBracket = 0x5B;
const int _closeBracket = 0x5D;

/// 只认顶层对象、`pages` 数组、页对象三层结构；更深的值整段跳过。
final class _Scanner {
  _Scanner(this._bytes, {required this.urlKey});

  final Uint8List _bytes;

  /// 页对象里记 url 的键。
  final String urlKey;

  /// 刚跳过的那段值里出现过 `pdf_text_layer` 键。
  bool _sawTextLayer = false;

  /// 当前位置。
  int _at = 0;

  MangaJsonDocument document() {
    // File.readAsString 同样丢掉开头的 BOM。
    if (_bytes.length >= 3 &&
        _bytes[0] == 0xEF &&
        _bytes[1] == 0xBB &&
        _bytes[2] == 0xBF) {
      _at = 3;
    }
    List<int> starts = <int>[];
    List<int> ends = <int>[];
    List<int> flags = <int>[];
    List<String> urls = <String>[];
    void onPage() {
      if (_peek() != _openBrace) {
        _decode();
        return;
      }
      final int start = _at;
      Object? url;
      int flag = 0;
      _members((String member) {
        if (member == urlKey) {
          url = _decode();
        } else if (member == 'blocks') {
          flag = _skipBlocks();
        } else {
          _skipValue();
        }
      });
      starts.add(start);
      ends.add(_at);
      flags.add(flag);
      urls.add(
        parseUntrusted(
          'manga.json',
          url,
          (Object? raw) => normalizeMangaUrl((raw as String?) ?? ''),
        ),
      );
    }

    final Map<String, Object?> head = <String, Object?>{};
    if (_peek() == _openBrace) {
      _members((String key) {
        if (key != 'pages') {
          head[key] = _decode();
          return;
        }
        // 同名键后者生效，与 jsonDecode 相同。
        starts = <int>[];
        ends = <int>[];
        flags = <int>[];
        urls = <String>[];
        if (_peek() == _openBracket) {
          _elements(onPage);
        } else {
          _decode();
        }
      });
    } else {
      _decode();
    }
    if (_skipSpace()) _fail();
    // 署名与版本字段经同一个解析器读，规则只有一份。
    final MokuroPayload parsed = parseMangaJson(
      jsonEncode(<String, Object?>{...head, 'pages': const <Object?>[]}),
    );
    return MangaJsonDocument._(
      _bytes,
      starts: Uint32List.fromList(starts),
      ends: Uint32List.fromList(ends),
      urls: urls,
      flags: Uint8List.fromList(flags),
      ocr: parsed.ocr,
      pdfTextLayerVersion: parsed.pdfTextLayerVersion,
    );
  }

  /// 跳过 `blocks`，返回这页的标志位。
  int _skipBlocks() {
    int flag = 0;
    if (_peek() == _openBracket) {
      final int start = _at++;
      if (_peek() == _openBrace) flag |= _hasBlocksFlag;
      _at = start;
    }
    _sawTextLayer = false;
    _skipValue();
    if (_sawTextLayer) flag |= _pdfTextLayerFlag;
    return flag;
  }

  Never _fail() =>
      throw FormatException('Malformed manga.json', _bytes.length, _at);

  /// 跳过空白；还有内容返回 true。
  bool _skipSpace() {
    while (_at < _bytes.length) {
      final int c = _bytes[_at];
      if (c != 0x20 && c != 0x0A && c != 0x0D && c != 0x09) return true;
      _at++;
    }
    return false;
  }

  int _peek() {
    if (!_skipSpace()) _fail();
    return _bytes[_at];
  }

  void _expect(int c) {
    if (_peek() != c) _fail();
    _at++;
  }

  /// 站在 `{` 上：逐个成员停在值的开头调 [onMember]（它必须读掉这个值），最后停在 `}` 后。
  void _members(void Function(String key) onMember) {
    _expect(_openBrace);
    if (_peek() == _closeBrace) {
      _at++;
      return;
    }
    while (true) {
      if (_peek() != _quote) _fail();
      final Object? key = _decode();
      if (key is! String) _fail();
      _expect(_colon);
      _peek();
      onMember(key);
      if (_peek() == _closeBrace) {
        _at++;
        return;
      }
      _expect(_comma);
    }
  }

  /// 站在 `[` 上：逐个元素调 [onElement]，规矩同 [_members]。
  void _elements(void Function() onElement) {
    _expect(_openBracket);
    if (_peek() == _closeBracket) {
      _at++;
      return;
    }
    while (true) {
      _peek();
      onElement();
      if (_peek() == _closeBracket) {
        _at++;
        return;
      }
      _expect(_comma);
    }
  }

  /// 读掉并解码一个值。
  Object? _decode() {
    _peek();
    final int start = _at;
    _skipValue();
    return _decoder.convert(Uint8List.sublistView(_bytes, start, _at));
  }

  /// 跳过一个值：字符串、整个对象 / 数组，或一段标量。
  void _skipValue() {
    final int first = _peek();
    if (first == _quote) {
      _skipString();
      return;
    }
    final Uint8List bytes = _bytes;
    final int length = bytes.length;
    if (first == _openBrace || first == _openBracket) {
      int depth = 0;
      while (_at < length) {
        final int c = bytes[_at];
        if (c == _quote) {
          _skipString();
          continue;
        }
        _at++;
        if (c == _openBrace || c == _openBracket) {
          depth++;
        } else if (c == _closeBrace || c == _closeBracket) {
          if (--depth == 0) return;
        }
      }
      _fail();
    }
    final int start = _at;
    while (_at < length) {
      final int c = bytes[_at];
      if (c == _comma || c == _closeBrace || c == _closeBracket || c <= 0x20) {
        break;
      }
      _at++;
    }
    if (_at == start) _fail();
  }

  void _skipString() {
    final Uint8List bytes = _bytes;
    final int length = bytes.length;
    int at = _at + 1;
    while (at < length) {
      final int c = bytes[at];
      if (c == _quote) {
        if (at - _at == _textLayerKey.length + 1) _matchTextLayer(_at + 1);
        _at = at + 1;
        return;
      }
      at += c == _backslash ? 2 : 1;
    }
    _fail();
  }

  void _matchTextLayer(int start) {
    for (int i = 0; i < _textLayerKey.length; i++) {
      if (_bytes[start + i] != _textLayerKey[i]) return;
    }
    _sawTextLayer = true;
  }
}

final Uint8List _textLayerKey = ascii.encode('pdf_text_layer');
