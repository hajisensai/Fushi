import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

/// 应用选中的本机字体。文件路径只留在宿主，不能来自 HTML、CSS 或脚本。
final class FlDeviceFont {
  const FlDeviceFont(this.file, {this.index = 0});
  final File file;
  final int index;
  String get name => file.uri.pathSegments.last;
  String get label => '$name  #$index';

  static const maxBytes = 48 << 20;
  static const maxTotal = 96 << 20;
  static const maxCount = 12;

  /// 只枚举应用可读目录，跳过链接。系统目录不含应用私有书库。
  static List<Directory> _roots() {
    if (Platform.isWindows) {
      final windows = Platform.environment['WINDIR'] ?? r'C:\Windows';
      final local = Platform.environment['LOCALAPPDATA'];
      return [
        Directory('$windows/Fonts'),
        if (local != null) Directory('$local/Microsoft/Windows/Fonts'),
      ];
    }
    if (Platform.isAndroid) {
      return [Directory('/system/fonts'), Directory('/product/fonts')];
    }
    if (Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      return [
        Directory('/System/Library/Fonts'),
        Directory('/Library/Fonts'),
        if (home != null) Directory('$home/Library/Fonts'),
      ];
    }
    if (Platform.isLinux) {
      final home = Platform.environment['HOME'];
      return [
        Directory('/usr/share/fonts'),
        Directory('/usr/local/share/fonts'),
        if (home != null) Directory('$home/.local/share/fonts'),
      ];
    }
    return [];
  }

  static int _count(Uint8List header) {
    if (header.length < 12) return 0;
    final data = ByteData.sublistView(header);
    switch (data.getUint32(0)) {
      case 0x74746366: // ttcf
        final n = data.getUint32(8);
        return n <= 256 ? n : 0;
      case 0x00010000:
      case 0x4f54544f: // OTTO
      case 0x74727565: // true
        return 1;
    }
    return 0;
  }

  /// 仅读 12 字节头，延后到用户选择后再加载文件。最终由 Rust 校验字体表。
  static Future<List<FlDeviceFont>> enumerate({List<Directory>? roots}) =>
      Isolate.run(() => _scan(roots));

  static Future<List<FlDeviceFont>> _scan(List<Directory>? roots) async {
    final result = <FlDeviceFont>[];
    final seen = <String>{};
    for (final dir in roots ?? _roots()) {
      if (!dir.isAbsolute) throw ArgumentError('字体目录须为绝对路径');
      try {
        await for (final entry in dir.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entry is! File ||
              !RegExp(
                r'\.(ttf|otf|ttc|otc)$',
                caseSensitive: false,
              ).hasMatch(entry.path) ||
              !seen.add(entry.path))
            continue;
          try {
            final file = await entry.open();
            try {
              if (await file.length() > maxBytes) continue;
              final count = _count(await file.read(12));
              for (var i = 0; i < count; i++) {
                result.add(FlDeviceFont(entry, index: i));
              }
            } finally {
              await file.close();
            }
          } on FileSystemException {
            // 目录与字体可读权限可能不同，继续枚举同目录的其他文件。
          }
        }
      } on FileSystemException {
        // 部分平台没有可读的补充目录。
      }
    }
    result.sort((a, b) {
      final name = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      if (name != 0) return name;
      final path = a.file.path.compareTo(b.file.path);
      return path == 0 ? a.index.compareTo(b.index) : path;
    });
    return List.unmodifiable(result);
  }

  /// 用户选中的字面优先；其余按阅读语言补齐常用的东亚与阿拉伯文字体。
  static List<FlDeviceFont> fallback(
    List<FlDeviceFont> catalog, {
    FlDeviceFont? selected,
    bool japaneseFirst = false,
  }) {
    final result = <FlDeviceFont>[if (selected != null) selected];
    final byName = <String, FlDeviceFont>{};
    for (final face in catalog) {
      byName.putIfAbsent(
        '${face.name.toLowerCase()}#${face.index}',
        () => face,
      );
    }
    void choose(List<String> names) {
      for (final name in names) {
        final candidate = byName[name];
        if (candidate == null) continue;
        if (result.any((f) => f.file.path == candidate.file.path)) {
          if (result.any(
            (f) =>
                f.file.path == candidate.file.path &&
                f.index == candidate.index,
          ))
            return;
          continue;
        }
        result.add(candidate);
        return;
      }
    }

    const jp = [
      'meiryo.ttc#0',
      'yugothm.ttc#0',
      'ヒラギノ角ゴシック w3.ttc#0',
      'notosanscjk-regular.ttc#0',
      'notosansjp-regular.ttf#0',
      'ipag.ttf#0',
    ];
    const zh = [
      'msyh.ttc#0',
      'pingfang.ttc#0',
      'notosanscjk-regular.ttc#2',
      'notosanssc-regular.ttf#0',
      'simsun.ttc#0',
      'wqy-zenhei.ttc#0',
    ];
    choose(japaneseFirst ? jp : zh);
    choose(japaneseFirst ? zh : jp);
    choose([
      'notonaskharabic-regular.ttf#0',
      'notosansarabic-regular.ttf#0',
      'notonaskharabic-variablefont_wght.ttf#0',
      'arial.ttf#0',
      'dejavusans.ttf#0',
      'geeza pro.ttc#0',
    ]);
    return List.unmodifiable(result);
  }

  Future<Uint8List> load(int remaining) async {
    if (!file.isAbsolute ||
        index < 0 ||
        await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file) {
      throw ArgumentError('无效设备字体');
    }
    final input = await file.open();
    try {
      final size = await input.length();
      if (size < 12 || size > maxBytes || size > remaining)
        throw const FormatException('设备字体大小超限');
      final bytes = await input.read(size);
      if (bytes.length != size || index >= _count(bytes))
        throw const FormatException('无效字体或字面索引');
      return bytes;
    } finally {
      await input.close();
    }
  }
}
