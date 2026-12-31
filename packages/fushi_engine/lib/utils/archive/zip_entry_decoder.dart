import 'dart:io' show ZLibDecoder;
import 'dart:typed_data';

/// zip 条目的唯一有界解压：压缩数据分块喂进来，解出来的数据分块交出去，边解边数。
///
/// 目录里声明的大小由打包的人写，可以谎报：几十 KB 的 deflate 数据能解出几 GB。所以上限按
/// **实际解出**的字节算，一越过声明大小就在那一片（zlib 一次最多吐几十 KB）中止，不等解完
/// 再核对；解完还要恰好等于声明大小（截断的 deflate 流 `dart:io` 不报错，只少给数据）。
///
/// 压缩方法不认识、数据损坏、大小不符都抛 [FormatException]。
class ZipEntryDecoder {
  ZipEntryDecoder({
    required this.name,
    required int method,
    required this.declaredSize,
    required void Function(List<int> chunk) onChunk,
  }) : _onChunk = onChunk {
    final _CountingSink plain = _CountingSink(_accept);
    _input = switch (method) {
      stored => plain,
      deflate => ZLibDecoder(raw: true).startChunkedConversion(plain),
      _ => throw FormatException(
        'zip entry $name: unsupported compression method $method',
      ),
    };
  }

  /// 一次解出整个条目；[data] 是它的全部压缩数据。只用于小条目。
  static Uint8List decode({
    required String name,
    required int method,
    required int declaredSize,
    required Uint8List data,
  }) {
    final BytesBuilder out = BytesBuilder(copy: false);
    ZipEntryDecoder(
        name: name,
        method: method,
        declaredSize: declaredSize,
        onChunk: out.add,
      )
      ..add(data)
      ..close();
    return out.takeBytes();
  }

  /// zip 压缩方法：原样存放。
  static const int stored = 0;

  /// zip 压缩方法：deflate。
  static const int deflate = 8;

  final String name;
  final int declaredSize;
  final void Function(List<int> chunk) _onChunk;
  late final Sink<List<int>> _input;
  int _produced = 0;

  /// 到目前为止解出的字节数。
  int get produced => _produced;

  /// 喂一块压缩数据；它解出的内容在返回前都已交给回调。
  void add(List<int> compressed) => _input.add(compressed);

  /// 压缩数据喂完：交出余下的内容并核对大小。
  void close() {
    _input.close();
    if (_produced != declaredSize) {
      throw FormatException(
        'zip entry $name: wrote $_produced bytes, header says $declaredSize',
      );
    }
  }

  void _accept(List<int> chunk) {
    if (chunk.isEmpty) return;
    // 先查再交：超出的那一片不进内存、不落盘。
    if (_produced + chunk.length > declaredSize) {
      throw FormatException(
        'zip entry $name: expands beyond its declared $declaredSize bytes',
      );
    }
    _onChunk(chunk);
    _produced += chunk.length;
  }
}

class _CountingSink implements Sink<List<int>> {
  _CountingSink(this._accept);

  final void Function(List<int> chunk) _accept;

  @override
  void add(List<int> data) => _accept(data);

  @override
  void close() {}
}
