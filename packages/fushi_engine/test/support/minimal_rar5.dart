// 测试里现拼的最小 RAR5（Store 无压缩、UTF-8 条目名、带 CRC32）：给要自己定条目名 / 内容的
// 用例用（越界路径、页图包、一批书）。真实 RAR 打的包（压缩、固实、加密、分卷、RAR 3 / 4）在
// packages/fushi_compute/test/fixtures/archive/rar/。fushi/test 下的用例按相对路径 import 本文件。
import 'dart:convert';
import 'dart:typed_data';

/// [files]（条目名 → 内容，`/` 分隔，按给定顺序）打成一个未加密、不压缩的 RAR5。
Uint8List buildStoredRar5(Map<String, List<int>> files) {
  List<int> vint(int value) {
    final List<int> out = <int>[];
    int v = value;
    while (true) {
      final int byte = v & 0x7F;
      v >>= 7;
      if (v != 0) {
        out.add(byte | 0x80);
      } else {
        out.add(byte);
        break;
      }
    }
    return out;
  }

  List<int> u32le(int value) => <int>[
    value & 0xFF,
    (value >> 8) & 0xFF,
    (value >> 16) & 0xFF,
    (value >> 24) & 0xFF,
  ];

  List<int> block(
    int type,
    int flags,
    List<int> body, [
    List<int> data = const <int>[],
  ]) {
    final List<int> header = <int>[
      ...vint(type),
      ...vint(flags),
      if ((flags & 0x0002) != 0) ...vint(data.length),
      ...body,
    ];
    final List<int> sizePrefix = vint(header.length);
    final int crc = _crc32(<int>[...sizePrefix, ...header]);
    return <int>[...u32le(crc), ...sizePrefix, ...header, ...data];
  }

  return Uint8List.fromList(<int>[
    0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00, // RAR5 魔数
    ...block(1, 0, vint(0)), // 主归档头
    for (final MapEntry<String, List<int>> file in files.entries)
      ...block(2, 0x0002, <int>[
        ...vint(0x04), // 文件标志：含 CRC32
        ...vint(file.value.length), // 解压后大小
        ...vint(0x20), // Windows Archive 属性
        ...u32le(_crc32(file.value)),
        ...vint(0), // 压缩信息：v0 Store
        ...vint(0), // 宿主系统：Windows
        ...vint(utf8.encode(file.key).length),
        ...utf8.encode(file.key),
      ], file.value), // 文件头 + 数据
    ...block(5, 0, vint(0)), // 结束头
  ]);
}

int _crc32(List<int> bytes) {
  int crc = 0xFFFFFFFF;
  for (final int byte in bytes) {
    crc ^= byte;
    for (int i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
